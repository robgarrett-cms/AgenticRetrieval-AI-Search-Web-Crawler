"""Enrichment service — generate document summary and extract keywords via Azure OpenAI."""

import json
import logging
import os

from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from openai import AzureOpenAI

from models.search_models import DocumentEnrichment
from prompts.enrichment import ENRICHMENT_SYSTEM
from services.embedding_service import generate_embeddings

logger = logging.getLogger(__name__)


_credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(
    _credential, "https://cognitiveservices.azure.com/.default"
)


def _get_client() -> AzureOpenAI:
    return AzureOpenAI(
        azure_endpoint=os.environ["AOAI_ENDPOINT"],
        azure_ad_token_provider=_token_provider,
        api_version="2024-06-01",
    )


def enrich_document(content: str) -> DocumentEnrichment:
    """Generate a summary and extract keywords from markdown content, plus summary embedding."""
    deployment = os.environ["AOAI_GPT_DEPLOYMENT"]
    client = _get_client()

    # Truncate content if very long (GPT context window)
    max_chars = 30000
    truncated = content[:max_chars] if len(content) > max_chars else content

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
