import logging
import math
import os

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

_cb = circuit_breaker("openai-embedding", failure_threshold=5, cooldown_seconds=60)


def _get_client() -> AzureOpenAI:
    global _client
    if _client is None:
        _client = AzureOpenAI(
            azure_endpoint=os.environ["AOAI_ENDPOINT"],
            azure_ad_token_provider=_token_provider,
            api_version="2024-06-01",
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

    Splits into batches of 16 to respect API limits and retries on rate-limit errors.
    """
    deployment = os.environ["AOAI_EMBEDDING_DEPLOYMENT"]

    if not texts:
        return []

    total_batches = math.ceil(len(texts) / _EMBEDDING_BATCH_SIZE)
    all_embeddings: list[list[float]] = []

    for i in range(total_batches):
        start = i * _EMBEDDING_BATCH_SIZE
        end = start + _EMBEDDING_BATCH_SIZE
        batch = texts[start:end]
        batch_embeddings = _embed_batch(batch, deployment)
        all_embeddings.extend(batch_embeddings)

    logger.info("Embeddings generated", extra={"chunk_count": len(all_embeddings), "batch_count": total_batches})
    return all_embeddings
