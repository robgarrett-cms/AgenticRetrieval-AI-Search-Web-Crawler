import base64
import hashlib
import logging
import math
import os
import threading

from azure.core.exceptions import AzureError, HttpResponseError
from azure.identity import DefaultAzureCredential
from azure.search.documents import SearchClient
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()

# Each doc with two 3072-dim float vectors ≈ 50KB; 100 docs ≈ 5MB (well under 16MB limit)
_PUSH_BATCH_SIZE = 100

# Cached SearchClient for query/upload/delete operations (thread-safe, lazy-initialized).
# Reusing this client preserves the HTTPS connection pool to *.search.windows.net
# and the cached bearer token — eliminating per-batch TLS + token-fetch overhead.
_search_client: SearchClient | None = None
_search_client_lock = threading.Lock()


def _get_search_client() -> SearchClient:
    """Return a cached SearchClient instance (thread-safe, lazy init)."""
    global _search_client
    if _search_client is None:
        with _search_client_lock:
            if _search_client is None:
                _search_client = SearchClient(
                    endpoint=os.environ["SEARCH_ENDPOINT"],
                    index_name=os.environ["SEARCH_INDEX_NAME"],
                    credential=_credential,
                )
    return _search_client


def generate_document_id(source_url: str, chunk_index: int) -> str:
    """Generate a deterministic document ID from source URL and chunk index.

    Azure AI Search document keys must not start with ``_``.  Base64url encoding
    can produce leading underscores, so we prefix with ``d`` (deterministic,
    safe) to guarantee compliance.
    """
    raw = f"{source_url}:{chunk_index}"
    hash_bytes = hashlib.sha256(raw.encode()).digest()
    return "d" + base64.urlsafe_b64encode(hash_bytes).decode("ascii")[:43]


def _is_transient_search_error(exc: BaseException) -> bool:
    """Return True for transient Search errors (429, 5xx) that should be retried."""
    if isinstance(exc, HttpResponseError):
        return exc.status_code == 429 or (exc.status_code is not None and exc.status_code >= 500)
    return False


@retry(
    stop=stop_after_attempt(3),
    wait=wait_exponential(multiplier=1, min=2, max=30),
    retry=_is_transient_search_error,
    before_sleep=lambda rs: logger.warning("Document push retrying (attempt %d)", rs.attempt_number),
)
def _push_batch(batch: list[dict]) -> tuple[int, int]:
    """Push a single batch of documents using the cached SearchClient.

    Uses ``merge_or_upload_documents`` directly on the cached SearchClient
    instead of spinning up a per-batch ``SearchIndexingBufferedSender``
    (which has its own thread-pool + buffering machinery — overkill for
    one-shot pre-chunked batches).
    """
    client = _get_search_client()
    results = client.merge_or_upload_documents(documents=batch)

    failure_count = 0
    for r in results:
        if not r.succeeded:
            failure_count += 1
            logger.warning(
                "Document push failed",
                extra={"key": getattr(r, "key", None), "error_message": getattr(r, "error_message", "")},
            )
    success_count = len(batch) - failure_count
    return success_count, failure_count


def push_documents(documents: list[dict]) -> tuple[int, int]:
    """Push documents to Azure AI Search index using upsert (merge_or_upload).

    Splits into batches of 100 to respect payload size limits.
    Returns (success_count, failure_count).
    """
    if not documents:
        return 0, 0

    total_batches = math.ceil(len(documents) / _PUSH_BATCH_SIZE)
    total_success = 0
    total_failure = 0

    for i in range(total_batches):
        start = i * _PUSH_BATCH_SIZE
        end = start + _PUSH_BATCH_SIZE
        batch = documents[start:end]

        success, failure = _push_batch(batch)
        total_success += success
        total_failure += failure

    logger.info(
        "Documents pushed to index",
        extra={"indexed_count": total_success, "failed_count": total_failure, "batch_count": total_batches},
    )
    return total_success, total_failure


@retry(
    stop=stop_after_attempt(3),
    wait=wait_exponential(multiplier=1, min=2, max=30),
    retry=retry_if_exception_type(HttpResponseError),
    before_sleep=lambda rs: logger.warning("Index delete retrying (attempt %d)", rs.attempt_number),
)
def delete_documents_by_url(source_url: str) -> tuple[int, int]:
    """Delete all search index documents matching the given source_url.

    Queries the index with an OData filter on the ``source_url`` field,
    collects all matching document IDs, then batch-deletes them.

    Returns ``(deleted_count, failed_count)``.  Returns ``(0, 0)`` when
    no documents exist for the URL (first-time indexing).
    """
    client = _get_search_client()

    # Escape single quotes for OData filter safety
    escaped_url = source_url.replace("'", "''")
    odata_filter = f"source_url eq '{escaped_url}'"

    results = client.search(
        search_text="*",
        filter=odata_filter,
        select=["id"],
    )
    doc_ids = [{"id": r["id"]} for r in results]

    if not doc_ids:
        logger.info(
            "No index documents found for URL — skipping delete",
            extra={"source_url": source_url},
        )
        return 0, 0

    try:
        delete_results = client.delete_documents(documents=doc_ids)
        failed_count = sum(1 for r in delete_results if not r.succeeded)
    except HttpResponseError:
        raise
    except AzureError as exc:
        logger.error(
            "Index document deletion failed",
            extra={"source_url": source_url, "doc_count": len(doc_ids), "error": str(exc)},
        )
        return 0, len(doc_ids)

    deleted_count = len(doc_ids) - failed_count

    if failed_count > 0:
        logger.warning(
            "Index document deletion partially failed",
            extra={"source_url": source_url, "deleted_count": deleted_count, "failed_count": failed_count},
        )
    else:
        logger.info(
            "Index documents deleted",
            extra={"source_url": source_url, "deleted_count": deleted_count, "failed_count": failed_count},
        )

    return deleted_count, failed_count
