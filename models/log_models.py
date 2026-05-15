"""Pydantic models for pipeline logging to Cosmos DB.

Contains models for ingestion run summaries, per-URL fetch/indexing status,
and search query logs. No ``azure.functions`` imports (FR-031).
"""

from __future__ import annotations

import hashlib
from datetime import datetime, timezone

from pydantic import BaseModel, Field


def generate_url_status_id(run_id: str, url: str) -> str:
    """Deterministic document id: ``{run_id}_{encoded_url}``.

    Uses URL-safe base64 encoding of the URL for human-readability
    while staying within Cosmos DB id constraints (max 255 chars).
    Falls back to sha256 hash if the encoded form is too long.
    """
    import base64
    encoded = base64.urlsafe_b64encode(url.encode()).decode().rstrip("=")
    candidate = f"{run_id}_{encoded}"
    if len(candidate) <= 255:
        return candidate
    # Fallback for very long URLs
    url_hash = hashlib.sha256(url.encode()).hexdigest()[:24]
    return f"{run_id}_{url_hash}"


# ---------------------------------------------------------------------------
# Ingestion logging — run summary
# ---------------------------------------------------------------------------


class CrawlConfigLog(BaseModel):
    """Crawl configuration snapshot stored in a run summary."""

    max_depth: int = 0
    max_urls: int = 0
    discovery_timeout: int = 0


class RunSummaryLog(BaseModel):
    """A single domain crawl execution — one per domain per crawl request."""

    id: str = ""
    run_id: str = ""
    type: str = "run_summary"
    invocation_id: str = ""
    trace_parent: str = ""
    started_at: str = ""
    completed_at: str | None = None
    status: str = "started"
    seed_url: str = ""
    domain: str = ""
    config: CrawlConfigLog = Field(default_factory=CrawlConfigLog)
    discovered_urls: list[str] = Field(default_factory=list)
    urls_discovered: int = 0
    urls_enqueued: int = 0
    urls_skipped_non_html: int = 0
    urls_filtered_depth: int = 0
    urls_skipped_out_of_scope: int = 0
    pages_deleted_stale: int = 0
    index_documents_deleted: int = 0
    discovery_timed_out: bool = False
    crawl_was_capped: bool = False

    # --- Pipeline progress counters (atomically incremented by triggers) ---
    urls_fetch_success: int = 0
    urls_fetch_skipped: int = 0
    urls_fetch_failed: int = 0
    urls_indexed: int = 0
    urls_index_failed: int = 0
    total_chunks: int = 0
    total_index_docs: int = 0
    total_index_failed_docs: int = 0

    # --- Search index metrics (set by last blob trigger) ---
    search_doc_count: int = 0

    # --- Schedule metadata (Feature 015) ---
    trigger_type: str = "manual"
    schedule_expression: str = ""


# ---------------------------------------------------------------------------
# Ingestion logging — per-URL fetch status
# ---------------------------------------------------------------------------


class FetchErrorLog(BaseModel):
    """Error details captured during URL fetch."""

    type: str = ""
    message: str = ""


class UrlFetchLog(BaseModel):
    """Fetch outcome for a single URL — written by the queue trigger."""

    status: str = "success"
    started_at: str = ""
    completed_at: str = ""
    content_length: int | None = None
    markdown_length: int | None = None
    title: str | None = None
    old_hash: str | None = None
    new_hash: str | None = None
    content_changed: bool = True
    processing_time_s: float = 0.0
    error: FetchErrorLog | None = None
    invocation_id: str = ""
    trace_parent: str = ""


# ---------------------------------------------------------------------------
# Ingestion logging — per-URL indexing status
# ---------------------------------------------------------------------------


class EnrichmentStepLog(BaseModel):
    """Enrichment sub-step timing and outcome."""

    status: str = "success"  # success | failed | circuit_open
    started_at: str = ""
    completed_at: str = ""
    processing_time_s: float = 0.0
    summary_length: int = 0
    keyword_count: int = 0
    proposition_count: int = 0
    entity_org_count: int = 0
    entity_program_count: int = 0
    entity_date_count: int = 0
    error: str | None = None
    # Populated when status == "circuit_open" (AOAI 429 burst back-off)
    circuit: str | None = None
    retry_after_s: float | None = None


class ChunkingStepLog(BaseModel):
    """Chunking sub-step timing and outcome."""

    status: str = "success"
    started_at: str = ""
    completed_at: str = ""
    processing_time_s: float = 0.0
    chunk_count: int = 0
    total_tokens: int = 0
    error: str | None = None


class EmbeddingStepLog(BaseModel):
    """Embedding sub-step timing and outcome."""

    status: str = "success"  # success | failed | circuit_open
    started_at: str = ""
    completed_at: str = ""
    processing_time_s: float = 0.0
    chunk_count: int = 0
    batch_count: int = 0
    error: str | None = None
    # Populated when status == "circuit_open" (AOAI 429 burst back-off)
    circuit: str | None = None
    retry_after_s: float | None = None


class PushStepLog(BaseModel):
    """Document push sub-step timing and outcome."""

    status: str = "success"
    started_at: str = ""
    completed_at: str = ""
    processing_time_s: float = 0.0
    indexed_count: int = 0
    failed_count: int = 0
    error: str | None = None


class UrlIndexingLog(BaseModel):
    """Indexing outcome for a single URL — written by the blob trigger."""

    status: str = "success"
    started_at: str = ""
    completed_at: str = ""
    chunk_count: int = 0
    total_tokens: int = 0
    indexed_count: int = 0
    failed_count: int = 0
    keyword_count: int = 0
    proposition_count: int = 0
    processing_time_s: float = 0.0
    error: str | None = None
    invocation_id: str = ""
    trace_parent: str = ""
    enrichment: EnrichmentStepLog | None = None
    chunking: ChunkingStepLog | None = None
    embedding: EmbeddingStepLog | None = None
    push: PushStepLog | None = None


# ---------------------------------------------------------------------------
# Ingestion logging — full URL status document
# ---------------------------------------------------------------------------


class UrlStatusLog(BaseModel):
    """Lifecycle of a single URL within a crawl run."""

    id: str = ""
    run_id: str = ""
    type: str = "url_status"
    url: str = ""
    blob_name: str | None = None
    domain: str = ""
    current_status: str = "queued"
    created_at: str = Field(
        default_factory=lambda: datetime.now(timezone.utc).isoformat()
    )
    fetch: UrlFetchLog | None = None
    indexing: UrlIndexingLog | None = None


# ---------------------------------------------------------------------------
# Query logging
# ---------------------------------------------------------------------------


class QueryLog(BaseModel):
    """A single search query execution."""

    id: str = ""
    invocation_id: str = ""
    trace_parent: str = ""
    timestamp: str = Field(
        default_factory=lambda: datetime.now(timezone.utc).isoformat()
    )
    question: str = ""
    answer: str = ""
    references: list[dict] = Field(default_factory=list)
    activity: list[dict] = Field(default_factory=list)
    response_time_s: float = 0.0
    status: str = "success"
    error: str | None = None
