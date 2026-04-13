"""URL Processing Manager -- processes a single URL from the queue.

Pipeline: fetch HTML -> convert to markdown -> content hash check ->
delete-if-changed -> store blob.  The blob write triggers the
MarkdownToSearchIndex indexing pipeline via Event Grid.
"""

import logging
import time

import httpx

from managers.purge_helpers import purge_url_data
from models import MarkdownResult, ProcessingError
from services.blob_service import write_markdown_blob
from services.content_hash_service import compute_content_hash, get_stored_hash
from services.markdown_converter import convert_html_to_markdown, url_to_blob_name
from services.web_crawler import ContentTooLargeError, NonHtmlContentError, fetch_url

logger = logging.getLogger(__name__)


def process_single_url(url_str: str, domain: str, run_id: str = "") -> MarkdownResult | ProcessingError:
    """Fetch a URL, convert to markdown, check content hash, and store.

    Applies the delete-first strategy: if the URL was previously processed
    and its content has changed, all search index entries and the old blob
    are deleted before the new blob is stored.

    Returns MarkdownResult on success (new or changed content stored),
    MarkdownResult with ``skipped=True`` if content is unchanged,
    or ProcessingError on failure.
    Raises nothing -- all exceptions are caught and returned as ProcessingError.
    """
    start_time = time.time()
    logger.info("URL processing started", extra={"url": url_str, "domain": domain})

    try:
        html = fetch_url(url_str)
        markdown_content, page_title = convert_html_to_markdown(html)
        blob_name = url_to_blob_name(url_str)

        # Content hash check
        new_hash = compute_content_hash(markdown_content)
        old_hash = get_stored_hash(blob_name)

        if old_hash == new_hash:
            processing_time = round(time.time() - start_time, 2)
            logger.info(
                "URL skipped -- content unchanged",
                extra={"url": url_str, "blob_name": blob_name, "content_hash": new_hash, "processing_time_seconds": processing_time},
            )
            return MarkdownResult(
                source_url=url_str,
                output_blob_name=blob_name,
                content_length=0,
                title=page_title,
                skipped=True,
            )

        # Delete-first: remove old index entries + blob if content changed
        index_deleted = 0
        if old_hash is not None:
            index_deleted, _ = purge_url_data(url_str, blob_name)

        # Store new blob (triggers MarkdownToSearchIndex via Event Grid)
        write_markdown_blob(blob_name, markdown_content, source_url=url_str, content_hash=new_hash, run_id=run_id)

        processing_time = round(time.time() - start_time, 2)
        result = MarkdownResult(
            source_url=url_str,
            output_blob_name=blob_name,
            content_length=len(markdown_content.encode("utf-8")),
            title=page_title,
        )
        logger.info(
            "URL processed successfully",
            extra={
                "url": url_str,
                "output_blob_name": blob_name,
                "content_length": result.content_length,
                "old_hash": old_hash,
                "new_hash": new_hash,
                "index_deleted": index_deleted,
                "processing_time_seconds": processing_time,
            },
        )
        return result

    except httpx.TimeoutException:
        error = ProcessingError(source_url=url_str, error_type="timeout", error_message=f"Request timed out for {url_str}")
        logger.error("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except httpx.HTTPStatusError as exc:
        error = ProcessingError(source_url=url_str, error_type="fetch_error", error_message=str(exc), http_status_code=exc.response.status_code)
        logger.error("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except ContentTooLargeError as exc:
        error = ProcessingError(source_url=url_str, error_type="content_too_large", error_message=str(exc))
        logger.error("URL processing failed", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error

    except NonHtmlContentError as exc:
        error = ProcessingError(source_url=url_str, error_type="non_html_content", error_message=str(exc))
        logger.error("URL processing skipped -- non-HTML content", extra={"url": url_str, "content_type": exc.content_type})
        return error

    except (OSError, ValueError) as exc:
        error = ProcessingError(source_url=url_str, error_type="unexpected_error", error_message=str(exc))
        logger.error("URL processing failed -- unexpected", extra={"url": url_str, "error_type": error.error_type, "error_message": error.error_message})
        return error
