import logging
import os

from azure.identity import DefaultAzureCredential
from azure.storage.blob import BlobClient, BlobServiceClient, ContentSettings

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()


def _get_blob_service_client() -> BlobServiceClient:
    account_name = os.environ["STORAGE_ACCOUNT_NAME"]
    account_url = f"https://{account_name}.blob.core.windows.net"
    return BlobServiceClient(account_url, credential=_credential)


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


def write_markdown_blob(blob_name: str, content: str) -> None:
    """Upload markdown content to the output container."""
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
    )
    logger.info(
        "Markdown blob written",
        extra={"blob_name": blob_name, "content_length": len(content)},
    )
