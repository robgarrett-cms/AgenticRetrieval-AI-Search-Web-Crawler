"""URL Processing Manager — orchestrates the URL→Markdown workflow."""

import logging
import time

import httpx

from models import MarkdownResult, ProcessingError, ProcessingResult
from services.blob_service import write_markdown_blob
from services.markdown_converter import convert_html_to_markdown, url_to_blob_name
from services.url_parser import parse_url_file
from services.web_crawler import ContentTooLargeError, fetch_url

logger = logging.getLogger(__name__)


def process_url_file(content: str, source_blob_name: str) -> ProcessingResult:
    """Parse URLs from file content, fetch each, convert to markdown, store results.

    Returns a ProcessingResult summarizing all outcomes.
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
        url_str = str(url_entry.url)
        logger.info("URL processing started", extra={"url": url_str, "line_number": url_entry.line_number})

        try:
            html = fetch_url(url_str)
            markdown_content, page_title = convert_html_to_markdown(html)
            output_blob_name = url_to_blob_name(url_str)
            write_markdown_blob(output_blob_name, markdown_content, source_url=url_str)

            result = MarkdownResult(
                source_url=url_entry.url,
                output_blob_name=output_blob_name,
                content_length=len(markdown_content.encode("utf-8")),
                title=page_title,
            )
            successful.append(result)
            logger.info(
                "URL processed successfully",
                extra={"url": url_str, "output_blob_name": output_blob_name, "content_length": result.content_length},
            )

        except httpx.TimeoutException:
            error = ProcessingError(source_url=url_entry.url, error_type="timeout", error_message=f"Request timed out for {url_str}")
            failed.append(error)
            logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})

        except httpx.HTTPStatusError as exc:
            error = ProcessingError(source_url=url_entry.url, error_type="fetch_error", error_message=str(exc), http_status_code=exc.response.status_code)
            failed.append(error)
            logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message, "http_status_code": error.http_status_code})

        except ContentTooLargeError as exc:
            error = ProcessingError(source_url=url_entry.url, error_type="content_too_large", error_message=str(exc))
            failed.append(error)
            logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})

        except Exception as exc:
            error = ProcessingError(source_url=url_entry.url, error_type="fetch_error", error_message=str(exc))
            failed.append(error)
            logger.warning("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})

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
