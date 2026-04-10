"""URL Processing Manager — handles single-URL processing.

Single-URL: fetch, convert, and store a single URL (used by ProcessSingleUrl queue trigger).
"""

import logging
import time

import httpx

from models import MarkdownResult, ProcessingError
from services.blob_service import write_markdown_blob
from services.markdown_converter import convert_html_to_markdown, url_to_blob_name
from services.web_crawler import ContentTooLargeError, fetch_url

logger = logging.getLogger(__name__)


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
