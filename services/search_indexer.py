import base64
import hashlib
import logging
import math
import os

from azure.core.exceptions import HttpResponseError
from azure.identity import DefaultAzureCredential
from azure.search.documents import SearchIndexingBufferedSender
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()

# Each doc with two 3072-dim float vectors ≈ 50KB; 100 docs ≈ 5MB (well under 16MB limit)
_PUSH_BATCH_SIZE = 100


def generate_document_id(source_url: str, chunk_index: int) -> str:
    """Generate a deterministic document ID from source URL and chunk index."""
    raw = f"{source_url}:{chunk_index}"
    hash_bytes = hashlib.sha256(raw.encode()).digest()
    return base64.urlsafe_b64encode(hash_bytes).decode("ascii")[:44]


@retry(
    stop=stop_after_attempt(3),
    wait=wait_exponential(multiplier=1, min=2, max=30),
    retry=retry_if_exception_type(HttpResponseError),
    before_sleep=lambda rs: logger.warning("Document push retrying (attempt %d)", rs.attempt_number),
)
def _push_batch(batch: list[dict], endpoint: str, index_name: str) -> tuple[int, int]:
    """Push a single batch of documents with retry on transient errors."""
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
        on_error=on_error,
    ) as sender:
        sender.merge_or_upload_documents(documents=batch)

    success_count = len(batch) - failure_count
    return success_count, failure_count


def push_documents(documents: list[dict]) -> tuple[int, int]:
    """Push documents to Azure AI Search index using upsert (merge_or_upload).

    Splits into batches of 100 to respect payload size limits.
    Returns (success_count, failure_count).
    """
    endpoint = os.environ["SEARCH_ENDPOINT"]
    index_name = os.environ["SEARCH_INDEX_NAME"]

    if not documents:
        return 0, 0

    total_batches = math.ceil(len(documents) / _PUSH_BATCH_SIZE)
    total_success = 0
    total_failure = 0

    for i in range(total_batches):
        start = i * _PUSH_BATCH_SIZE
        end = start + _PUSH_BATCH_SIZE
        batch = documents[start:end]

        success, failure = _push_batch(batch, endpoint, index_name)
        total_success += success
        total_failure += failure

    logger.info(
        "Documents pushed to index",
        extra={"indexed_count": total_success, "failed_count": total_failure, "batch_count": total_batches},
    )
    return total_success, total_failure
