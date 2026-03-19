import base64
import hashlib
import logging
import os

from azure.identity import DefaultAzureCredential
from azure.search.documents import SearchIndexingBufferedSender

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()


def generate_document_id(source_url: str, chunk_index: int) -> str:
    """Generate a deterministic document ID from source URL and chunk index."""
    raw = f"{source_url}:{chunk_index}"
    hash_bytes = hashlib.sha256(raw.encode()).digest()
    return base64.urlsafe_b64encode(hash_bytes).decode("ascii")[:44]


def push_documents(documents: list[dict]) -> tuple[int, int]:
    """Push documents to Azure AI Search index using upsert (merge_or_upload).

    Returns (success_count, failure_count).
    """
    endpoint = os.environ["SEARCH_ENDPOINT"]
    index_name = os.environ["SEARCH_INDEX_NAME"]

    success_count = 0
    failure_count = 0

    def on_error(error):
        nonlocal failure_count
        failure_count += 1
        logger.warning(
            "Document push failed",
            extra={"error_message": str(error)},
        )

    with SearchIndexingBufferedSender(
        endpoint=endpoint,
        index_name=index_name,
        credential=_credential,
    ) as sender:
        sender.upload_documents(documents=documents)

    success_count = len(documents) - failure_count

    logger.info(
        "Documents pushed to index",
        extra={"indexed_count": success_count, "failed_count": failure_count},
    )
    return success_count, failure_count
