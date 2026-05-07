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
from services.circuit_breaker import circuit_breaker

logger = logging.getLogger(__name__)


_credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(
    _credential,
    os.environ.get("AOAI_TOKEN_SCOPE", "https://cognitiveservices.azure.com/.default"),
)
_client: AzureOpenAI | None = None

_cb = circuit_breaker("openai-gpt", failure_threshold=5, cooldown_seconds=60)

# Cache tiktoken encoder at module load — used on every enrichment call.
_ENCODING = tiktoken.get_encoding("cl100k_base")


def _get_client() -> AzureOpenAI:
    global _client
    if _client is None:
        # max_retries=0: tenacity owns retries; SDK's default 2 would compound
        # our 8-attempt loop into up to 24 actual calls per failure.
        # timeout=120s: enrichment GPT call can take ~30-60s on large docs.
        _client = AzureOpenAI(
            azure_endpoint=os.environ["AOAI_ENDPOINT"],
            azure_ad_token_provider=_token_provider,
            api_version="2024-06-01",
            max_retries=0,
            timeout=120.0,
        )
    return _client


def _truncate_by_tokens(content: str, max_tokens: int = 28000) -> str:
    """Truncate content to fit within a token budget using tiktoken."""
    tokens = _ENCODING.encode(content)
    if len(tokens) <= max_tokens:
        return content
    return _ENCODING.decode(tokens[:max_tokens])


@_cb
@retry(
    stop=stop_after_attempt(8),
    wait=wait_exponential(multiplier=2, min=4, max=120),
    retry=retry_if_exception_type((RateLimitError, APITimeoutError, json.JSONDecodeError)),
    before_sleep=lambda rs: logger.warning("Enrichment GPT call retrying (attempt %d): %s", rs.attempt_number, rs.outcome.exception()),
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
    propositions = parsed.get("propositions", [])

    # Parse entities with graceful defaults
    entities = parsed.get("entities", {})
    entities_organizations = entities.get("organizations", [])
    entities_programs = entities.get("programs", [])
    entities_dates = entities.get("dates", [])
    entities_locations = entities.get("locations", [])
    entities_regulations = entities.get("regulations", [])

    # Concatenate narrative + propositions for richer summary text.
    # NOTE: We intentionally do NOT generate a separate summary_embedding any more —
    # the Knowledge Source only declares text search_fields, and AI Search
    # vectorizes the user question once and matches against the chunk-level
    # `page_embedding` field. A document-level summary_embedding was duplicated
    # across every chunk and added redundant vector-match cost on every query
    # without contributing recall. Saves one AOAI call per document at index time.
    if propositions:
        combined_summary = summary + "\n\nKey Facts:\n" + "\n".join(propositions)
    else:
        combined_summary = summary

    logger.info(
        "Document enriched",
        extra={
            "summary_length": len(combined_summary),
            "keyword_count": len(keywords),
            "proposition_count": len(propositions),
            "entity_org_count": len(entities_organizations),
            "entity_program_count": len(entities_programs),
            "entity_date_count": len(entities_dates),
        },
    )

    return DocumentEnrichment(
        summary=combined_summary,
        keywords=keywords,
        propositions=propositions,
        entities_organizations=entities_organizations,
        entities_programs=entities_programs,
        entities_dates=entities_dates,
        entities_locations=entities_locations,
        entities_regulations=entities_regulations,
    )
