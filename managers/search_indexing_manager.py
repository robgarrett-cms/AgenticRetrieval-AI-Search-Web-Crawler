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


def process_markdown_to_index(content: str, source_file_name: str) -> IndexingResult | None:
    """Enrich, chunk, embed, and push markdown to search index.

    Returns an IndexingResult, or None if there was nothing to index.
    """
    start_time = time.time()

    if not content.strip():
        logger.warning("Empty markdown file — nothing to index", extra={"source_file_name": source_file_name})
        return None

    source_url = read_blob_metadata(source_file_name)["source_url"]

    # Generate document-level enrichments (summary + keywords + summary embedding)
    try:
        enrichment = enrich_document(content)
    except Exception as exc:
        logger.error(
            "Document enrichment failed — aborting indexing",
            exc_info=True,
            extra={"source_file_name": source_file_name, "error": str(exc), "error_type": type(exc).__name__},
        )
        return None

    # Chunk the markdown
    chunks = chunk_markdown(content, source_url, source_file_name)
    if not chunks:
        logger.warning("No chunks produced from markdown", extra={"source_file_name": source_file_name})
        return None

    # Generate chunk embeddings
    try:
        chunk_texts = [c.chunk_text for c in chunks]
        embeddings = generate_embeddings(chunk_texts)
    except Exception as exc:
        logger.error(
            "Embedding generation failed — aborting indexing",
            exc_info=True,
            extra={"source_file_name": source_file_name, "error": str(exc), "error_type": type(exc).__name__},
        )
        return None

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

    indexed_count, failed_count = push_documents(documents)

    processing_time = round(time.time() - start_time, 2)
    indexing_result = IndexingResult(
        source_file_name=source_file_name,
        total_chunks=len(chunks),
        indexed_count=indexed_count,
        failed_count=failed_count,
        processing_time_seconds=processing_time,
    )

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
