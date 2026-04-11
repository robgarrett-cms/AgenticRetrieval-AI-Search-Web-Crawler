# Data Model: Orphaned Search Index Chunk Cleanup

**Feature**: 011-orphan-chunk-cleanup  
**Date**: 2026-04-10

## Existing Entities (no changes)

### Search Index Document

The search index schema is **unchanged** by this feature. The existing `source_url` field (`Edm.String`, `filterable=True`) is used to find and delete documents.

| Field | Type | Filterable | Key | Purpose in this feature |
|-------|------|-----------|-----|------------------------|
| `id` | Edm.String | Yes | Yes | Document identifier for delete operations |
| `source_url` | Edm.String | Yes | No | Filter target — find all chunks for a URL |
| `page_chunk` | Edm.String | No | No | (unchanged) |
| `page_embedding` | Collection(Edm.Single) | No | No | (unchanged) |
| `summary` | Edm.String | No | No | (unchanged) |
| `summary_embedding` | Collection(Edm.Single) | No | No | (unchanged) |
| `keywords` | Collection(Edm.String) | Yes | No | (unchanged) |
| `source_file_name` | Edm.String | Yes | No | (unchanged) |
| `chunk_index` | Edm.Int32 | Yes | No | (unchanged) |

### Blob Metadata

Existing blob metadata is **unchanged**:

| Metadata Key | Purpose in this feature |
|---|---|
| `source_url` | Identifies which URL the blob belongs to |
| `content_hash` | SHA-256 hash for content change detection |

## New Function Signature

### `delete_documents_by_url(source_url: str) -> tuple[int, int]`

**Location**: `services/search_indexer.py`

**Purpose**: Query the search index for all documents matching the given `source_url`, then delete them.

**Parameters**:
- `source_url` (str): The URL whose index documents should be deleted.

**Returns**: `(deleted_count, failed_count)` — number of documents successfully deleted and number where deletion failed.

**Behavior**:
1. Query index: `filter="source_url eq '{escaped_url}'"`, `select=["id"]`, `top=1000`
2. If no results, return `(0, 0)` (first-time URL — nothing to delete)
3. Call `SearchClient.delete_documents()` with collected IDs
4. Log source_url, deleted_count, failed_count
5. Return counts

**Retry**: Decorated with `@retry` (3 attempts, exponential backoff 2–30s) for `HttpResponseError`.

## Modified Flows

### Content-Change Flow (domain_crawl_manager.py → crawl_domain)

**Current**: hash mismatch → `write_markdown_blob()` (overwrite) → blob trigger → indexing pipeline (upsert)

**New**: hash mismatch → `delete_documents_by_url(source_url)` → `delete_markdown_blob(blob_name)` → `write_markdown_blob()` → blob trigger → indexing pipeline

**Sequence**:
1. Compute new hash, compare with stored hash
2. If mismatch: delete index entries first (`delete_documents_by_url`)
3. Then delete blob (`delete_markdown_blob`)
4. Then store new blob (`write_markdown_blob`)
5. Blob trigger fires → existing indexing pipeline runs from scratch

### Stale-Cleanup Flow (domain_crawl_manager.py → cleanup_stale_blobs)

**Current**: `delete_markdown_blob(blob_name)` only

**New**: `delete_documents_by_url(source_url)` → `delete_markdown_blob(blob_name)`

**Sequence** (for each stale blob):
1. Reconstruct source_url from blob metadata
2. Delete index entries (`delete_documents_by_url`)
3. Delete blob (`delete_markdown_blob`)

## State Transitions

```
URL State Diagram (per crawl cycle):

  [Not Crawled] ──(first discovery)──→ [Fetched] ──(store blob)──→ [Indexed]
       │                                    │
       │                              (content unchanged)
       │                                    │
       │                              [Skipped - no action]
       │
  [Previously Indexed] ──(content changed)──→ [Delete Index + Blob] ──→ [Re-Fetched] ──→ [Re-Indexed]
       │
  [Previously Indexed] ──(no longer discovered)──→ [Delete Index + Blob] ──→ [Removed]
```
