"""Search Indexing Manager — orchestrates the Markdown→Search Index workflow."""

import logging
import time
from concurrent.futures import ThreadPoolExecutor

from azure.core.exceptions import HttpResponseError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from models import IndexingResult
from services.blob_service import read_blob_metadata
from services.chunking_service import chunk_markdown
from services.circuit_breaker import CircuitBreakerOpen
from services.embedding_service import generate_embeddings
from services.enrichment_service import enrich_document
from services.search_indexer import generate_document_id, push_documents
from services.search_setup import ensure_search_resources

logger = logging.getLogger(__name__)


@retry(
    stop=stop_after_attempt(3),
    wait=wait_exponential(multiplier=1, min=1, max=10),
    retry=retry_if_exception_type(HttpResponseError),
    before_sleep=lambda rs: logger.warning("ensure_search_resources retrying (attempt %d)", rs.attempt_number),
)
def _ensure_search_resources_with_retry() -> None:
    """Wrapper around ensure_search_resources with retry for transient Azure Search errors."""
    ensure_search_resources()


def _build_result(source_file_name: str, start_time: float, total_chunks: int, indexed_count: int, failed_count: int, step_logs: dict) -> IndexingResult:
    """Build an IndexingResult with step_logs attached for partial failures."""
    processing_time = round(time.time() - start_time, 2)
    result = IndexingResult(
        source_file_name=source_file_name,
        total_chunks=total_chunks,
        indexed_count=indexed_count,
        failed_count=failed_count,
        processing_time_seconds=processing_time,
        step_logs=step_logs,
    )
    return result


def process_markdown_to_index(content: str, source_file_name: str, run_id: str = "") -> IndexingResult | None:
    """Enrich, chunk, embed, and push markdown to search index.

    Returns an IndexingResult (with step_logs dict), or None if there was nothing to index.
    """
    start_time = time.time()

    if not content.strip():
        logger.warning("Empty markdown file — nothing to index", extra={"source_file_name": source_file_name})
        return None

    source_url = read_blob_metadata(source_file_name)["source_url"]

    step_logs: dict = {}

    # ── Step 1: Chunk (local CPU, fast) ──
    # Done first because both enrichment and embedding can be kicked off in
    # parallel after this — enrichment doesn't need chunks (uses raw content),
    # but we want chunk_texts ready so embedding can start immediately.
    chunk_start = time.time()
    chunks = chunk_markdown(content, source_url, source_file_name)
    chunk_time = round(time.time() - chunk_start, 2)
    total_tokens = sum(c.token_count for c in chunks)
    if not chunks:
        step_logs["chunking"] = {"status": "failed", "processing_time_s": chunk_time, "chunk_count": 0, "error": "No chunks produced"}
        logger.warning("No chunks produced from markdown", extra={"source_file_name": source_file_name})
        return _build_result(source_file_name, start_time, 0, 0, 0, step_logs)
    step_logs["chunking"] = {"status": "success", "processing_time_s": chunk_time, "chunk_count": len(chunks), "total_tokens": total_tokens}

    chunk_texts = [c.chunk_text for c in chunks]

    # ── Step 2: Run enrichment + chunk embedding in parallel ──
    # Both are independent I/O-bound calls to Azure OpenAI; running them
    # concurrently saves ~the smaller of the two on every indexed page
    # (typically ~1-3s of embedding time on top of ~5-15s of enrichment).
    enrich_start = embed_start = time.time()
    enrichment = None
    embeddings: list[list[float]] = []
    enrich_exc: Exception | None = None
    embed_exc: Exception | None = None

    with ThreadPoolExecutor(max_workers=2, thread_name_prefix="indexing") as pool:
        enrich_future = pool.submit(enrich_document, content)
        embed_future = pool.submit(generate_embeddings, chunk_texts)

        try:
            enrichment = enrich_future.result()
        except Exception as exc:  # noqa: BLE001
            enrich_exc = exc
        try:
            embeddings = embed_future.result()
        except Exception as exc:  # noqa: BLE001
            embed_exc = exc

    enrich_time = round(time.time() - enrich_start, 2)
    embed_time = round(time.time() - embed_start, 2)

    # Record enrichment step status
    if enrich_exc is None and enrichment is not None:
        step_logs["enrichment"] = {
            "status": "success",
            "processing_time_s": enrich_time,
            "summary_length": len(enrichment.summary),
            "keyword_count": len(enrichment.keywords),
            "proposition_count": len(enrichment.propositions),
            "entity_org_count": len(enrichment.entities_organizations),
            "entity_program_count": len(enrichment.entities_programs),
            "entity_date_count": len(enrichment.entities_dates),
        }
    else:
        # Distinguish circuit-breaker-open (transient burst back-off) from a
        # true error so downstream log analysis can tell "rate-limited burst"
        # apart from a genuine failure.
        if isinstance(enrich_exc, CircuitBreakerOpen):
            step_logs["enrichment"] = {
                "status": "circuit_open",
                "processing_time_s": enrich_time,
                "circuit": enrich_exc.name,
                "retry_after_s": round(enrich_exc.remaining_seconds, 1),
                "error": str(enrich_exc),
            }
            logger.warning(
                "Document enrichment skipped — circuit breaker OPEN",
                extra={"source_file_name": source_file_name, "circuit": enrich_exc.name, "retry_after_s": enrich_exc.remaining_seconds},
            )
        else:
            step_logs["enrichment"] = {"status": "failed", "processing_time_s": enrich_time, "error": str(enrich_exc)}
            logger.error(
                "Document enrichment failed — aborting indexing",
                exc_info=enrich_exc,
                extra={"source_file_name": source_file_name, "error": str(enrich_exc), "error_type": type(enrich_exc).__name__ if enrich_exc else ""},
            )

    # Record embedding step status
    if embed_exc is None:
        batch_count = (len(chunk_texts) + 15) // 16  # 16 per batch
        step_logs["embedding"] = {"status": "success", "processing_time_s": embed_time, "chunk_count": len(embeddings), "batch_count": batch_count}
    else:
        if isinstance(embed_exc, CircuitBreakerOpen):
            step_logs["embedding"] = {
                "status": "circuit_open",
                "processing_time_s": embed_time,
                "circuit": embed_exc.name,
                "retry_after_s": round(embed_exc.remaining_seconds, 1),
                "error": str(embed_exc),
            }
            logger.warning(
                "Embedding generation skipped — circuit breaker OPEN",
                extra={"source_file_name": source_file_name, "circuit": embed_exc.name, "retry_after_s": embed_exc.remaining_seconds},
            )
        else:
            step_logs["embedding"] = {"status": "failed", "processing_time_s": embed_time, "error": str(embed_exc)}
            logger.error(
                "Embedding generation failed — aborting indexing",
                exc_info=embed_exc,
                extra={"source_file_name": source_file_name, "error": str(embed_exc), "error_type": type(embed_exc).__name__},
            )

    # If either parallel step failed, abort with whatever step_logs we collected.
    # Report ``failed_count = len(chunks)`` (instead of 0) so the function-app
    # caller correctly classifies this as a failure rather than "success with
    # 0 docs indexed" -- which previously caused failed URLs to be marked
    # ``current_status = indexed`` and skipped on subsequent crawls.
    if enrich_exc is not None:
        return _build_result(source_file_name, start_time, len(chunks), 0, len(chunks), step_logs)
    if embed_exc is not None:
        return _build_result(source_file_name, start_time, len(chunks), 0, len(chunks), step_logs)

    # Ensure search resources exist (thread-safe, with retry for transient errors)
    _ensure_search_resources_with_retry()

    # Build search documents — attach enrichments to every chunk
    documents = []
    for chunk, embedding in zip(chunks, embeddings):
        doc_id = generate_document_id(chunk.source_url, chunk.chunk_index)
        documents.append({
            "id": doc_id,
            "page_chunk": chunk.chunk_text,
            "page_embedding": embedding,
            "summary": enrichment.summary,
            "keywords": enrichment.keywords,
            "source_url": chunk.source_url,
            "source_file_name": chunk.source_file_name,
            "chunk_index": chunk.chunk_index,
            "entities_organizations": enrichment.entities_organizations,
            "entities_programs": enrichment.entities_programs,
            "entities_dates": enrichment.entities_dates,
            "entities_locations": enrichment.entities_locations,
            "entities_regulations": enrichment.entities_regulations,
            "relationships": enrichment.propositions,
        })

    push_start = time.time()
    indexed_count, failed_count = push_documents(documents)
    push_time = round(time.time() - push_start, 2)
    push_status = "success" if failed_count == 0 else "partial"
    step_logs["push"] = {"status": push_status, "processing_time_s": push_time, "indexed_count": indexed_count, "failed_count": failed_count}

    processing_time = round(time.time() - start_time, 2)
    indexing_result = IndexingResult(
        source_file_name=source_file_name,
        total_chunks=len(chunks),
        indexed_count=indexed_count,
        failed_count=failed_count,
        processing_time_seconds=processing_time,
        step_logs=step_logs,
    )
    indexing_result.step_logs = step_logs

    logger.info(
        "Indexing complete",
        extra={
            "source_file_name": indexing_result.source_file_name,
            "source_url": source_url,
            "total_chunks": indexing_result.total_chunks,
            "indexed_count": indexing_result.indexed_count,
            "failed_count": indexing_result.failed_count,
            "processing_time_seconds": indexing_result.processing_time_seconds,
        },
    )
    return indexing_result
