"""Enrichment service — generate document summary and extract keywords via Azure OpenAI."""

import json
import logging
import os

import tiktoken
from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from openai import APITimeoutError, AzureOpenAI, RateLimitError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from models.search_models import DocumentEnrichment
from prompts.enrichment import ENRICHMENT_SYSTEM
from services.embedding_service import generate_embeddings

logger = logging.getLogger(__name__)


_credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(
    _credential,
    os.environ.get("AOAI_TOKEN_SCOPE", "https://cognitiveservices.azure.com/.default"),
)
_client: AzureOpenAI | None = None


def _get_client() -> AzureOpenAI:
    global _client
    if _client is None:
        _client = AzureOpenAI(
            azure_endpoint=os.environ["AOAI_ENDPOINT"],
            azure_ad_token_provider=_token_provider,
            api_version="2024-06-01",
        )
    return _client


def _truncate_by_tokens(content: str, max_tokens: int = 28000) -> str:
    """Truncate content to fit within a token budget using tiktoken."""
    encoding = tiktoken.get_encoding("cl100k_base")
    tokens = encoding.encode(content)
    if len(tokens) <= max_tokens:
        return content
    return encoding.decode(tokens[:max_tokens])


@retry(
    stop=stop_after_attempt(5),
    wait=wait_exponential(multiplier=1, min=2, max=60),
    retry=retry_if_exception_type((RateLimitError, APITimeoutError)),
    before_sleep=lambda rs: logger.warning("Enrichment GPT call retrying (attempt %d)", rs.attempt_number),
)
def enrich_document(content: str) -> DocumentEnrichment:
    """Generate a summary and extract keywords from markdown content, plus summary embedding."""
    deployment = os.environ["AOAI_GPT_DEPLOYMENT"]
    client = _get_client()

    truncated = _truncate_by_tokens(content)

    response = client.chat.completions.create(
        model=deployment,
        messages=[
            {"role": "system", "content": ENRICHMENT_SYSTEM},
            {"role": "user", "content": truncated},
        ],
        temperature=0.0,
    )

    raw = (response.choices[0].message.content or "").strip()
    # Strip markdown code fences if present
    if raw.startswith("```"):
        raw = raw.split("\n", 1)[1] if "\n" in raw else raw[3:]
        if raw.endswith("```"):
            raw = raw[:-3].strip()

    parsed = json.loads(raw)
    summary = parsed.get("summary", content[:500])
    keywords = parsed.get("keywords", [])

    # Generate embedding for the summary
    summary_embeddings = generate_embeddings([summary])
    summary_embedding = summary_embeddings[0]

    logger.info(
        "Document enriched",
        extra={"summary_length": len(summary), "keyword_count": len(keywords)},
    )

    return DocumentEnrichment(
        summary=summary,
        keywords=keywords,
        summary_embedding=summary_embedding,
    )
