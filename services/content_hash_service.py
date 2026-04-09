import hashlib
import logging

from azure.core.exceptions import ResourceNotFoundError

from services.blob_service import read_blob_metadata

logger = logging.getLogger(__name__)


def compute_content_hash(markdown_content: str) -> str:
    """Return the SHA-256 hex digest of *markdown_content*."""
    return hashlib.sha256(markdown_content.encode("utf-8")).hexdigest()


def get_stored_hash(blob_name: str) -> str | None:
    """Read the ``content_hash`` metadata value for *blob_name*.

    Returns ``None`` when the blob does not exist or has no hash stored.
    """
    try:
        metadata = read_blob_metadata(blob_name)
        return metadata.get("content_hash")
    except ResourceNotFoundError:
        return None
