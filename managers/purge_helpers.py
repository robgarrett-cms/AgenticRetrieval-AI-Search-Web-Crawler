"""Shared purge helper -- deletes search index entries then blob for a URL.

Extracted to avoid circular imports between managers that both need
this delete-first orchestration logic.
"""

import logging

from azure.core.exceptions import AzureError

from services.blob_service import delete_markdown_blob
from services.search_indexer import delete_documents_by_url

logger = logging.getLogger(__name__)


def purge_url_data(source_url: str, blob_name: str) -> tuple[int, int]:
    """Delete search index entries then blob for a URL (safe crash-recovery order).

    Returns ``(index_deleted, index_failed)``.  Errors are logged but never
    raised -- callers always proceed to the next step.
    """
    index_deleted = 0
    index_failed = 0
    try:
        index_deleted, index_failed = delete_documents_by_url(source_url)
    except AzureError as exc:
        logger.error(
            "Index deletion failed -- proceeding with blob delete",
            extra={"source_url": source_url, "blob_name": blob_name, "error": str(exc)},
        )
    try:
        delete_markdown_blob(blob_name)
    except AzureError as exc:
        logger.warning(
            "Blob deletion failed -- will overwrite",
            extra={"source_url": source_url, "blob_name": blob_name, "error": str(exc)},
        )
    return index_deleted, index_failed
