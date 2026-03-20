"""URL Processing Manager — orchestrates the URL→Markdown workflow.

Supports two modes:
  1. Fan-out: parse a .txt file and enqueue one message per URL (used by UrlToMarkdown).
  2. Single-URL: fetch, convert, and store a single URL (used by ProcessSingleUrl queue trigger).
"""

import logging
import time

import httpx

from models import MarkdownResult, ProcessingError, ProcessingResult
from services.blob_service import enqueue_url_messages, write_markdown_blob
from services.markdown_converter import convert_html_to_markdown, url_to_blob_name
from services.url_parser import parse_url_file
from services.web_crawler import ContentTooLargeError, fetch_url

logger = logging.getLogger(__name__)


def enqueue_urls(content: str, source_blob_name: str) -> int:
    """Parse URLs from file content and enqueue one message per URL.

    Returns the number of messages enqueued.
    """
    url_file_input = parse_url_file(content, source_blob_name)

    if not url_file_input.urls:
        logger.warning("No valid URLs found to enqueue", extra={"source_blob_name": source_blob_name})
        return 0

    messages = [
        {
            "url": str(entry.url),
            "source_blob_name": source_blob_name,
            "line_number": entry.line_number,
        }
        for entry in url_file_input.urls
    ]

    enqueued = enqueue_url_messages(messages)

    logger.info(
        "URLs parsed and enqueued",
        extra={
            "source_blob_name": source_blob_name,
            "total_urls": len(url_file_input.urls),
            "skipped_lines": len(url_file_input.skipped_lines),
            "enqueued_count": enqueued,
        },
    )
    return enqueued


def process_single_url(url_str: str, source_blob_name: str) -> MarkdownResult | ProcessingError:
    """Fetch a single URL, convert to markdown, and store the result.

    Returns MarkdownResult on success, ProcessingError on failure.
    Raises nothing — all exceptions are caught and returned as ProcessingError.
    """
    start_time = time.time()
    logger.info("URL processing started", extra={"url": url_str, "source_blob_name": source_blob_name})

    try:
        html = fetch_url(url_str)
        markdown_content, page_title = convert_html_to_markdown(html)
        output_blob_name = url_to_blob_name(url_str)
        write_markdown_blob(output_blob_name, markdown_content, source_url=url_str)

        processing_time = round(time.time() - start_time, 2)
        result = MarkdownResult(
            source_url=url_str,
            output_blob_name=output_blob_name,
            content_length=len(markdown_content.encode("utf-8")),
            title=page_title,
        )
        logger.info(
            "URL processed successfully",
            extra={"url": url_str, "output_blob_name": output_blob_name, "content_length": result.content_length, "processing_time_seconds": processing_time},
        )
        return result

    except httpx.TimeoutException:
        error = ProcessingError(source_url=url_str, error_type="timeout", error_message=f"Request timed out for {url_str}")
        logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except httpx.HTTPStatusError as exc:
        error = ProcessingError(source_url=url_str, error_type="fetch_error", error_message=str(exc), http_status_code=exc.response.status_code)
        logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except ContentTooLargeError as exc:
        error = ProcessingError(source_url=url_str, error_type="content_too_large", error_message=str(exc))
        logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except Exception as exc:
        error = ProcessingError(source_url=url_str, error_type="fetch_error", error_message=str(exc))
        logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error


def process_url_file(content: str, source_blob_name: str) -> ProcessingResult:
    """Parse URLs from file content, fetch each, convert to markdown, store results.

    Legacy entry point — processes URLs sequentially in-process.
    For production scale, use enqueue_urls() + ProcessSingleUrl queue trigger instead.
    """
    start_time = time.time()

    url_file_input = parse_url_file(content, source_blob_name)

    if not url_file_input.urls and not url_file_input.skipped_lines:
        logger.warning("Empty file — no URLs found", extra={"source_blob_name": source_blob_name})
        return ProcessingResult(
            source_blob_name=source_blob_name,
            total_urls=0,
            successful=[],
            failed=[],
            skipped_lines=[],
            processing_time_seconds=0.0,
        )

    successful: list[MarkdownResult] = []
    failed: list[ProcessingError] = []

    for url_entry in url_file_input.urls:
        result = process_single_url(str(url_entry.url), source_blob_name)
        if isinstance(result, MarkdownResult):
            successful.append(result)
        else:
            failed.append(result)

    processing_time = round(time.time() - start_time, 2)
    processing_result = ProcessingResult(
        source_blob_name=source_blob_name,
        total_urls=len(url_file_input.urls),
        successful=successful,
        failed=failed,
        skipped_lines=url_file_input.skipped_lines,
        processing_time_seconds=processing_time,
    )

    logger.info(
        "Processing complete",
        extra={
            "source_blob_name": processing_result.source_blob_name,
            "total_urls": processing_result.total_urls,
            "successful_count": len(processing_result.successful),
            "failed_count": len(processing_result.failed),
            "processing_time_seconds": processing_result.processing_time_seconds,
        },
    )
    return processing_result
