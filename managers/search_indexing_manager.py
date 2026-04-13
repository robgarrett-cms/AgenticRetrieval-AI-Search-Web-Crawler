"""Search Indexing Manager — orchestrates the Markdown→Search Index workflow."""

import logging
import time

from azure.core.exceptions import HttpResponseError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from models import IndexingResult
from services.blob_service import read_blob_metadata
from services.chunking_service import chunk_markdown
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

    # Generate document-level enrichments (summary + keywords + summary embedding)
    enrich_start = time.time()
    try:
        enrichment = enrich_document(content)
        enrich_time = round(time.time() - enrich_start, 2)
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
    except Exception as exc:
        enrich_time = round(time.time() - enrich_start, 2)
        step_logs["enrichment"] = {"status": "failed", "processing_time_s": enrich_time, "error": str(exc)}
        logger.error(
            "Document enrichment failed — aborting indexing",
            exc_info=True,
            extra={"source_file_name": source_file_name, "error": str(exc), "error_type": type(exc).__name__},
        )
        # Return a partial result so the caller can still log the failure with step details
        return _build_result(source_file_name, start_time, 0, 0, 0, step_logs)

    # Chunk the markdown
    chunk_start = time.time()
    chunks = chunk_markdown(content, source_url, source_file_name)
    chunk_time = round(time.time() - chunk_start, 2)
    total_tokens = sum(c.token_count for c in chunks)
    if not chunks:
        step_logs["chunking"] = {"status": "failed", "processing_time_s": chunk_time, "chunk_count": 0, "error": "No chunks produced"}
        logger.warning("No chunks produced from markdown", extra={"source_file_name": source_file_name})
        return _build_result(source_file_name, start_time, 0, 0, 0, step_logs)
    step_logs["chunking"] = {"status": "success", "processing_time_s": chunk_time, "chunk_count": len(chunks), "total_tokens": total_tokens}

    # Generate chunk embeddings
    embed_start = time.time()
    try:
        chunk_texts = [c.chunk_text for c in chunks]
        embeddings = generate_embeddings(chunk_texts)
        embed_time = round(time.time() - embed_start, 2)
        batch_count = (len(chunk_texts) + 15) // 16  # 16 per batch
        step_logs["embedding"] = {"status": "success", "processing_time_s": embed_time, "chunk_count": len(embeddings), "batch_count": batch_count}
    except Exception as exc:
        embed_time = round(time.time() - embed_start, 2)
        step_logs["embedding"] = {"status": "failed", "processing_time_s": embed_time, "error": str(exc)}
        logger.error(
            "Embedding generation failed — aborting indexing",
            exc_info=True,
            extra={"source_file_name": source_file_name, "error": str(exc), "error_type": type(exc).__name__},
        )
        return _build_result(source_file_name, start_time, len(chunks), 0, 0, step_logs)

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
            "summary_embedding": enrichment.summary_embedding,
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
