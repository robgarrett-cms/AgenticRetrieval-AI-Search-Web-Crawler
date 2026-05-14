import logging
import os
import threading

from azure.identity import DefaultAzureCredential
from azure.storage.blob import BlobServiceClient, ContentSettings

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_blob_service_client: BlobServiceClient | None = None
_blob_lock = threading.Lock()


def _get_blob_service_client() -> BlobServiceClient:
    global _blob_service_client
    if _blob_service_client is None:
        with _blob_lock:
            if _blob_service_client is None:
                account_name = os.environ["STORAGE_ACCOUNT_NAME"]
                account_url = os.environ.get(
                    "STORAGE_BLOB_ENDPOINT",
                    f"https://{account_name}.blob.core.windows.net",
                )
                _blob_service_client = BlobServiceClient(account_url, credential=_credential)
    return _blob_service_client


def write_markdown_blob(blob_name: str, content: str, source_url: str, content_hash: str = "", run_id: str = "") -> None:
    """Upload markdown content to the output container with source_url metadata."""
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    metadata = {"source_url": source_url}
    if content_hash:
        metadata["content_hash"] = content_hash
    if run_id:
        metadata["run_id"] = run_id

    blob_client.upload_blob(
        content,
        overwrite=True,
        content_settings=ContentSettings(
            content_type="text/markdown; charset=utf-8"
        ),
        metadata=metadata,
    )
    logger.info(
        "Markdown blob written",
        extra={"blob_name": blob_name, "content_length": len(content), "source_url": source_url},
    )


def read_blob_metadata(blob_name: str) -> dict[str, str]:
    """Read metadata from a blob in the output container."""
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    properties = blob_client.get_blob_properties()
    metadata = properties.metadata or {}
    logger.info(
        "Blob metadata read",
        extra={"blob_name": blob_name, "metadata_keys": list(metadata.keys())},
    )
    return metadata


def clear_blob_content_hash(blob_name: str) -> None:
    """Remove ``content_hash`` from a blob's metadata.

    Called when indexing of the blob fails so the next crawl run sees no
    stored hash, re-fetches the source URL, re-writes the blob, and re-triggers
    indexing. Without this, a transient failure (e.g. AOAI rate limit) leaves
    the URL permanently absent from the search index because subsequent crawls
    skip on hash-match. Other metadata (``source_url``, ``run_id``) is preserved.

    Best-effort: logs and swallows errors so indexing-error reporting is not
    masked by metadata-update failures.
    """
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    try:
        properties = blob_client.get_blob_properties()
        metadata = dict(properties.metadata or {})
        if "content_hash" not in metadata:
            return
        metadata.pop("content_hash", None)
        blob_client.set_blob_metadata(metadata=metadata)
        logger.info(
            "Cleared blob content_hash to force re-index on next crawl",
            extra={"blob_name": blob_name, "remaining_metadata_keys": list(metadata.keys())},
        )
    except Exception as exc:  # noqa: BLE001
        # Never let metadata-clear errors mask the underlying indexing failure.
        logger.warning(
            "Failed to clear blob content_hash",
            extra={"blob_name": blob_name, "error": str(exc), "error_type": type(exc).__name__},
        )


def delete_markdown_blob(blob_name: str) -> None:
    """Delete a blob from the output container."""
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    blob_client.delete_blob()
    logger.info("Markdown blob deleted", extra={"blob_name": blob_name})


def list_blobs_by_prefix(prefix: str) -> list[str]:
    """List blob names in the output container matching *prefix*."""
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    container_client = blob_service_client.get_container_client(container_name)

    blob_names: list[str] = []
    for blob in container_client.list_blobs(name_starts_with=prefix):
        blob_names.append(blob.name)

    logger.info(
        "Blobs listed by prefix",
        extra={"prefix": prefix, "count": len(blob_names)},
    )
    return blob_names


def write_log_blob(container_name: str, blob_name: str, content: str) -> None:
    """Write a JSON log payload to the specified container (Tier 2 fallback).

    Used by :class:`services.cosmos_service.CosmosLogService` when Cosmos DB
    writes fail.  The blob path follows
    ``{container}/{YYYY-MM-DD}/{uuid}.json``.
    """
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    blob_client.upload_blob(
        content,
        overwrite=True,
        content_settings=ContentSettings(content_type="application/json; charset=utf-8"),
    )
    logger.info(
        "Log blob written (Tier 2 fallback)",
        extra={"container": container_name, "blob_name": blob_name, "content_length": len(content)},
    )
