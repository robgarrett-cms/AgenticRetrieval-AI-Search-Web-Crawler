# Research: Orphaned Search Index Chunk Cleanup

**Feature**: 011-orphan-chunk-cleanup  
**Date**: 2026-04-10

## Research Task 1: Azure AI Search — Delete documents by filter

**Question**: How to delete all index documents matching a `source_url` filter using the `azure-search-documents` Python SDK?

**Decision**: Use `SearchClient` with a two-step approach: (1) query with `filter` and `select` to retrieve document IDs matching the `source_url`, then (2) call `delete_documents()` with those IDs.

**Rationale**: The `azure-search-documents` SDK does not support a "delete by query" operation directly. The standard pattern is to find matching document IDs via `search()` with an OData filter, then pass those IDs to `delete_documents()`. The `source_url` field is already `filterable=True` in the index schema, so OData filter `source_url eq 'https://...'` works directly.

**Alternatives considered**:
- `IndexDocumentsBatch.delete()` via `SearchIndexingBufferedSender` — works but adds the buffered sender overhead for a simple delete; `SearchClient.delete_documents()` is simpler.
- Predict document IDs using `generate_document_id(url, i)` for i=0..N — requires knowing the old chunk count, which is not stored anywhere. Would need to iterate until 404, which is fragile and wasteful.

**Key implementation detail**:
```python
from azure.search.documents import SearchClient

client = SearchClient(endpoint, index_name, credential)
results = client.search(
    search_text="*",
    filter=f"source_url eq '{source_url}'",
    select=["id"],
    top=1000,  # safety cap
)
doc_ids = [{"id": r["id"]} for r in results]
if doc_ids:
    client.delete_documents(documents=doc_ids)
```

## Research Task 2: SearchClient thread-safety and caching

**Question**: Is `SearchClient` thread-safe and suitable for module-level caching (per Constitution Principle X)?

**Decision**: Yes — `SearchClient` is thread-safe. Cache at module level in `search_indexer.py` alongside the existing `SearchIndexingBufferedSender` usage.

**Rationale**: The Azure SDK documentation confirms `SearchClient` instances are thread-safe and designed for reuse. Creating a new client per invocation violates Constitution Principle X (Client Caching). The existing `search_indexer.py` already caches `DefaultAzureCredential` at module level; add `SearchClient` similarly.

**Alternatives considered**:
- Per-invocation creation — violates Principle X, wastes cold-start latency.
- Using `SearchIndexingBufferedSender` for deletes — overkill for delete operations; `SearchClient.delete_documents()` is more direct.

## Research Task 3: Deletion ordering — index first, then blob

**Question**: What is the safest order for deleting old data when content changes?

**Decision**: Delete search index entries first, then delete the blob. (Confirmed in spec clarification session.)

**Rationale**: If a crash occurs after index deletion but before blob deletion, the orphan blob (with no search results) is benign and will be reprocessed on the next crawl (content hash check will re-detect). The reverse (blob first, then index) would leave stale search results pointing to a non-existent blob — a worse failure mode.

**Alternatives considered**:
- Blob first, then index — stale results point to missing blob; worse UX.
- Parallel deletion — faster but more complex error handling; marginal benefit for the small number of deletes.

## Research Task 4: Retry strategy for delete operations

**Question**: Should delete operations use the same retry pattern as push operations?

**Decision**: Yes — use `tenacity` retry with exponential backoff for `HttpResponseError`, consistent with existing `_push_batch()` in `search_indexer.py` (Constitution Principle VIII).

**Rationale**: Azure AI Search can return transient 429 or 5xx errors on any operation, including deletes. The existing retry pattern in `search_indexer.py` is well-tested. Reuse the same parameters (3 attempts, exponential backoff 2–30s).

**Alternatives considered**:
- No retry — risks transient failures leaving orphaned chunks permanently.
- Different retry parameters — unnecessary complexity; the existing parameters are proven.

## Research Task 5: OData filter escaping for source_url

**Question**: Do source URLs need special escaping in OData filters?

**Decision**: Yes — single quotes in URLs must be escaped by doubling them (`'` → `''`). Use a helper or Python string replacement.

**Rationale**: OData string literals are delimited by single quotes. URLs rarely contain single quotes, but for safety the filter string should escape them. Example: `f"source_url eq '{source_url.replace(chr(39), chr(39)+chr(39))}'"`.

**Alternatives considered**:
- No escaping — unsafe if any URL contains a single quote (OData injection risk).
- URL-encode the value — OData filters use their own escaping, not URL encoding.
