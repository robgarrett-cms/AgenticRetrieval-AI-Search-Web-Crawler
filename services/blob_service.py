import base64
import json
import logging
import os

from azure.identity import DefaultAzureCredential
from azure.storage.blob import BlobClient, BlobServiceClient, ContentSettings
from azure.storage.queue import QueueClient

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_blob_service_client: BlobServiceClient | None = None


def _get_blob_service_client() -> BlobServiceClient:
    global _blob_service_client
    if _blob_service_client is None:
        account_name = os.environ["STORAGE_ACCOUNT_NAME"]
        account_url = f"https://{account_name}.blob.core.windows.net"
        _blob_service_client = BlobServiceClient(account_url, credential=_credential)
    return _blob_service_client


def read_input_blob(blob_url: str) -> str:
    """Download and return the text content of an input blob."""
    blob_client = BlobClient.from_blob_url(blob_url, credential=_credential)
    downloader = blob_client.download_blob(encoding="utf-8")
    content = downloader.readall()
    logger.info(
        "Input blob read successfully",
        extra={"blob_url": blob_url, "content_length": len(content)},
    )
    return content


def write_markdown_blob(blob_name: str, content: str, source_url: str) -> None:
    """Upload markdown content to the output container with source_url metadata."""
    container_name = os.environ["OUTPUT_CONTAINER_NAME"]
    blob_service_client = _get_blob_service_client()
    blob_client = blob_service_client.get_blob_client(
        container=container_name, blob=blob_name
    )
    blob_client.upload_blob(
        content,
        overwrite=True,
        content_settings=ContentSettings(
            content_type="text/markdown; charset=utf-8"
        ),
        metadata={"source_url": source_url},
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


def enqueue_url_messages(urls: list[dict]) -> int:
    """Enqueue one message per URL to the url-processing queue.

    Each dict must have keys: url, source_blob_name, line_number.
    Messages are base64-encoded for Azure Storage Queue compatibility.
    Returns the number of messages successfully enqueued.
    """
    account_name = os.environ["STORAGE_ACCOUNT_NAME"]
    queue_name = os.environ.get("URL_QUEUE_NAME", "url-processing")
    account_url = f"https://{account_name}.queue.core.windows.net"

    queue_client = QueueClient(
        account_url=account_url,
        queue_name=queue_name,
        credential=_credential,
    )

    # Ensure the queue exists (idempotent)
    try:
        queue_client.create_queue()
    except Exception:
        pass  # Queue already exists — expected

    enqueued = 0
    for url_msg in urls:
        raw = json.dumps(url_msg)
        encoded = base64.b64encode(raw.encode("utf-8")).decode("ascii")
        queue_client.send_message(encoded)
        enqueued += 1

    logger.info(
        "URL messages enqueued",
        extra={"enqueued_count": enqueued, "queue_name": queue_name},
    )
    return enqueued
