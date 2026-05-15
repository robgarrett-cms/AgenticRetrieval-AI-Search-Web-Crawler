import logging
import math
import os
from concurrent.futures import ThreadPoolExecutor

import tiktoken
from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from openai import APITimeoutError, AzureOpenAI, RateLimitError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from services.circuit_breaker import circuit_breaker
from services.rate_limiter import semaphore, token_bucket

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

# ── Admission control (defense-in-depth ahead of the circuit breaker) ──
# Semaphore: hard cap on concurrent in-flight embedding HTTPS calls process-wide.
# Token bucket: rate limit at AOAI's per-minute TPM quota. Defaults sized for
#   text-embedding-3-large @ 594K TPM in DataZoneStandard:
#     refill = 594_000 / 60 * 0.80  ≈ 7920 tokens/sec  (80 % safety margin)
#     capacity = 15_000              (≈2 s burst headroom for batches up to 16x ~1K)
_aoai_embed_sem = semaphore(
    "aoai-embed-concurrency",
    value=int(os.environ.get("EMBEDDING_CONCURRENCY", "6")),
)
_aoai_embed_bucket = token_bucket(
    "aoai-embed-tpm",
    capacity=float(os.environ.get("EMBEDDING_BUCKET_CAPACITY", "15000")),
    refill_per_sec=float(os.environ.get("EMBEDDING_BUCKET_REFILL_PER_SEC", "7920")),
)

# Tokenizer used to estimate per-batch token cost for the bucket.
_ENCODING = tiktoken.get_encoding("cl100k_base")

# Circuit breaker thresholds tuned for AOAI 429 bursts:
# - failure_threshold=8: opens only after sustained 429s (admission control
#   above should keep us well below this in steady state).
# - cooldown_seconds=45: faster recovery than the previous 90s so a burst
#   doesn't lock the breaker for the whole crawl window.
_cb = circuit_breaker(
    "openai-embedding",
    failure_threshold=int(os.environ.get("EMBEDDING_CB_THRESHOLD", "8")),
    cooldown_seconds=float(os.environ.get("EMBEDDING_CB_COOLDOWN", "45")),
)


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


@retry(
    stop=stop_after_attempt(5),
    wait=wait_exponential(multiplier=1, min=2, max=60),
    retry=retry_if_exception_type((RateLimitError, APITimeoutError)),
    before_sleep=lambda rs: logger.warning("Embedding call retrying (attempt %d)", rs.attempt_number),
)
def _embed_batch(texts: list[str], deployment: str) -> list[list[float]]:
    """Generate embeddings for a single batch (max 16 items).

    Admission control happens in this order:
      1. ``_aoai_embed_bucket.consume(token_cost)`` — blocks until our token-
         budget allows the call (paces TPM).
      2. ``_aoai_embed_sem`` — caps concurrent in-flight calls.
      3. ``_cb.guard()`` — fail-fast if the breaker is already OPEN, and
         record success/failure of the call.

    Tenacity sits outside so an individual 429 retries on its own back-off,
    but the bucket/semaphore should make 429s rare in steady state.
    """
    client = _get_client()
    # Token-cost estimate for the bucket — cheap (cl100k_base is fast).
    cost = sum(len(_ENCODING.encode(t)) for t in texts)
    _aoai_embed_bucket.consume(cost)
    with _aoai_embed_sem:
        with _cb.guard():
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
