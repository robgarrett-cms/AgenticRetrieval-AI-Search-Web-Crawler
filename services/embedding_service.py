import logging
import math
import os
from concurrent.futures import ThreadPoolExecutor

from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from openai import APITimeoutError, AzureOpenAI, RateLimitError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from services.circuit_breaker import circuit_breaker

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(
    _credential,
    os.environ.get("AOAI_TOKEN_SCOPE", "https://cognitiveservices.azure.com/.default"),
)
_client: AzureOpenAI | None = None

# OpenAI embeddings API supports up to 16 items per request
_EMBEDDING_BATCH_SIZE = 16

# Number of embedding batches to run concurrently. Embeddings are I/O-bound
# (a single HTTPS POST to AOAI) so threads are effective; tenacity + the
# circuit breaker still serialize on rate-limit errors.
_EMBEDDING_PARALLELISM = int(os.environ.get("EMBEDDING_PARALLELISM", "4"))

_cb = circuit_breaker("openai-embedding", failure_threshold=5, cooldown_seconds=60)


def _get_client() -> AzureOpenAI:
    global _client
    if _client is None:
        # max_retries=0: tenacity owns retries; SDK's default 2 retries would
        # compound our 5-attempt loop into up to 15 actual calls per failure.
        # timeout=60s: embeddings should never legitimately take longer.
        _client = AzureOpenAI(
            azure_endpoint=os.environ["AOAI_ENDPOINT"],
            azure_ad_token_provider=_token_provider,
            api_version="2024-06-01",
            max_retries=0,
            timeout=60.0,
        )
    return _client


@_cb
@retry(
    stop=stop_after_attempt(5),
    wait=wait_exponential(multiplier=1, min=2, max=60),
    retry=retry_if_exception_type((RateLimitError, APITimeoutError)),
    before_sleep=lambda rs: logger.warning("Embedding call retrying (attempt %d)", rs.attempt_number),
)
def _embed_batch(texts: list[str], deployment: str) -> list[list[float]]:
    """Generate embeddings for a single batch (max 16 items)."""
    client = _get_client()
    response = client.embeddings.create(input=texts, model=deployment)
    return [item.embedding for item in response.data]


def generate_embeddings(texts: list[str]) -> list[list[float]]:
    """Generate vector embeddings for a list of texts using Azure OpenAI.

    Splits into batches of 16 to respect API limits. Batches are dispatched
    in parallel (``EMBEDDING_PARALLELISM`` workers, default 4) and reassembled
    in original order to preserve chunk-to-embedding alignment.
    Retries on rate-limit / timeout via tenacity inside ``_embed_batch``.
    """
    deployment = os.environ["AOAI_EMBEDDING_DEPLOYMENT"]

    if not texts:
        return []

    total_batches = math.ceil(len(texts) / _EMBEDDING_BATCH_SIZE)
    batches = [
        texts[i * _EMBEDDING_BATCH_SIZE : (i + 1) * _EMBEDDING_BATCH_SIZE]
        for i in range(total_batches)
    ]

    # Single-batch fast path — avoid thread-pool overhead.
    if total_batches == 1:
        all_embeddings = _embed_batch(batches[0], deployment)
    else:
        # ThreadPoolExecutor.map preserves input order, so the flattened
        # result still aligns positionally with the input texts.
        max_workers = min(_EMBEDDING_PARALLELISM, total_batches)
        with ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="embed") as pool:
            batch_results = list(pool.map(lambda b: _embed_batch(b, deployment), batches))
        all_embeddings = [emb for batch in batch_results for emb in batch]

    logger.info(
        "Embeddings generated",
        extra={
            "chunk_count": len(all_embeddings),
            "batch_count": total_batches,
            "parallelism": min(_EMBEDDING_PARALLELISM, total_batches),
        },
    )
    return all_embeddings
