# Data Model: Cosmos DB Pipeline Logging

**Feature**: 014-cosmos-pipeline-logging | **Date**: 2026-04-12

## Entities

### RunSummaryLog

Represents a single domain crawl execution. One document per domain per crawl request.

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `id` | string | yes | Same as `run_id`. Enables point reads. |
| `run_id` | string | yes | UUID generated per domain. **Partition key**. |
| `type` | string | yes | Discriminator: `"run_summary"` |
| `invocation_id` | string | yes | From `func.Context.invocation_id` of the HTTP trigger |
| `trace_parent` | string | yes | W3C traceparent from `func.Context.trace_context` |
| `started_at` | string (ISO 8601) | yes | When the crawl started |
| `completed_at` | string (ISO 8601) | no | Set when crawl completes (null while in progress) |
| `status` | string | yes | `"started"`, `"completed"`, or `"failed"` |
| `seed_url` | string | yes | The seed URL for this domain crawl |
| `domain` | string | yes | Extracted domain from seed URL |
| `config` | object | yes | `{ max_depth, max_urls, discovery_timeout }` |
| `discovered_urls` | list[string] | yes | Full list of URLs found during BFS (up to max_urls) |
| `urls_discovered` | int | yes | Count of URLs discovered |
| `urls_enqueued` | int | yes | Count of URLs sent to the processing queue |
| `urls_skipped_non_html` | int | yes | Count of non-HTML URLs skipped |
| `urls_filtered_depth` | int | yes | Count filtered by depth limit |
| `urls_skipped_out_of_scope` | int | yes | Count outside domain scope |
| `pages_deleted_stale` | int | yes | Stale blobs cleaned up |
| `index_documents_deleted` | int | yes | Stale index docs cleaned up |
| `discovery_timed_out` | bool | yes | Whether BFS hit the timeout |
| `crawl_was_capped` | bool | yes | Whether max_urls cap was reached |
| `urls_fetch_success` | int | yes | Atomically incremented by queue trigger on fetch success |
| `urls_fetch_skipped` | int | yes | Atomically incremented by queue trigger on content unchanged |
| `urls_fetch_failed` | int | yes | Atomically incremented by queue trigger on fetch error |
| `urls_indexed` | int | yes | Atomically incremented by blob trigger on indexing success |
| `urls_index_failed` | int | yes | Atomically incremented by blob trigger on indexing failure |
| `total_chunks` | int | yes | Atomically incremented by blob trigger (chunk count per URL) |
| `total_index_docs` | int | yes | Atomically incremented by blob trigger (indexed count per URL) |
| `total_index_failed_docs` | int | yes | Atomically incremented by blob trigger (failed count per URL) |
| `search_doc_count` | int | yes | Set by blob trigger from `SearchIndexClient.get_index_statistics()` |

**Container**: `ingestion-logs` | **Partition Key**: `/run_id`

**Lifecycle**: Created at crawl start (status=started). Updated at crawl end via upsert (status=completed/failed, metrics set). Counter fields (`urls_fetch_*`, `urls_indexed`, `total_chunks`, etc.) are atomically incremented by queue and blob triggers using Cosmos `incr` patch operations. `search_doc_count` is set (not incremented) by the last blob trigger.

---

### UrlStatusLog

Represents the lifecycle of a single URL within a crawl run. Two sub-objects (`fetch` and `indexing`) are written by different pipeline stages at different times.

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `id` | string | yes | `{run_id}_{base64url(url)}` — human-readable, deterministic. Falls back to `{run_id}_{sha256(url)[:24]}` if >255 chars. |
| `run_id` | string | yes | Parent run UUID. **Partition key**. |
| `type` | string | yes | Discriminator: `"url_status"` |
| `url` | string | yes | The URL being processed |
| `blob_name` | string | no | Output blob name (set after fetch) |
| `domain` | string | yes | Domain of the URL |
| `current_status` | string | yes | Overall status: `"queued"`, `"fetched"`, `"skipped"`, `"indexed"`, `"failed"` |
| `created_at` | string (ISO 8601) | yes | When the document was first created |

**Sub-object: `fetch`** (written by queue trigger)

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `status` | string | yes | `"success"`, `"skipped"`, or `"failed"` |
| `started_at` | string (ISO 8601) | yes | When fetch started |
| `completed_at` | string (ISO 8601) | yes | When fetch completed |
| `content_length` | int | no | HTML content size in bytes |
| `markdown_length` | int | no | Markdown output size in bytes |
| `title` | string | no | Page title extracted from HTML |
| `old_hash` | string | no | Previous content hash (null for new pages) |
| `new_hash` | string | no | Current content hash |
| `content_changed` | bool | yes | Whether content differs from stored version |
| `processing_time_s` | float | yes | Seconds elapsed |
| `error` | object | no | `{ type, message }` or null on success/skip |
| `invocation_id` | string | yes | From queue trigger's `func.Context` |
| `trace_parent` | string | yes | From queue trigger's `func.Context` |

**Sub-object: `indexing`** (written by blob trigger, patched onto existing doc)

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `status` | string | yes | `"success"` or `"failed"` |
| `started_at` | string (ISO 8601) | yes | When indexing started |
| `completed_at` | string (ISO 8601) | yes | When indexing completed |
| `chunk_count` | int | yes | Number of chunks produced |
| `total_tokens` | int | yes | Total tokens across all chunks |
| `indexed_count` | int | yes | Documents successfully pushed to search index |
| `failed_count` | int | yes | Documents that failed to push |
| `keyword_count` | int | yes | Keywords extracted by enrichment |
| `proposition_count` | int | yes | Propositions extracted by enrichment |
| `processing_time_s` | float | yes | Seconds elapsed |
| `error` | string | no | Error message or null on success |
| `invocation_id` | string | yes | From blob trigger's `func.Context` |
| `trace_parent` | string | yes | From blob trigger's `func.Context` |
| `enrichment` | EnrichmentStepLog | no | Enrichment sub-step: status, timing, summary_length, keyword/proposition/entity counts |
| `chunking` | ChunkingStepLog | no | Chunking sub-step: status, timing, chunk_count, total_tokens |
| `embedding` | EmbeddingStepLog | no | Embedding sub-step: status, timing, chunk_count, batch_count |
| `push` | PushStepLog | no | Push sub-step: status, timing, indexed_count, failed_count |

**Container**: `ingestion-logs` | **Partition Key**: `/run_id`

**Lifecycle**: Created by queue trigger (upsert with `fetch` section). Patched by blob trigger (adds `indexing` section). If patch finds no doc (404), falls back to upsert with full document. Skipped URLs get `fetch.status=skipped`, `content_changed=false`, and no `indexing` section.

---

### QueryLog

Represents a single search query execution.

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `id` | string | yes | UUID — unique per query |
| `invocation_id` | string | yes | From search HTTP trigger's `func.Context` |
| `trace_parent` | string | yes | W3C traceparent |
| `timestamp` | string (ISO 8601) | yes | When the query was received |
| `question` | string | yes | The user's question |
| `answer` | string | yes | The synthesized answer (or empty on failure) |
| `references` | list[object] | yes | Full reference objects from agentic retrieval |
| `activity` | list[object] | yes | Full activity/reasoning trace |
| `response_time_s` | float | yes | Seconds from request to response |
| `status` | string | yes | `"success"` or `"failed"` |
| `error` | string | no | Error message or null on success |

**Container**: `query-logs` | **Partition Key**: `/id`

**Lifecycle**: Created once per query (upsert). Both success and failure paths produce a document.

---

### _LogItem (internal, not persisted)

Internal dataclass for the in-process queue. Not stored in Cosmos DB.

| Field | Type | Description |
|-------|------|-------------|
| `container` | string | `"ingestion"` or `"query"` |
| `document` | dict | Serialized Pydantic model (`model_dump()`) |
| `operation` | string | `"upsert"` or `"patch"` |
| `partition_key` | string | `run_id` or `id` depending on container |
| `invocation_id` | string | For setting Functions TLS on background thread |
| `patch_operations` | list | Patch ops for `patch_item` calls (empty for upserts) |

**Frozen dataclass** — immutable after creation.

---

## Relationships

```
RunSummaryLog (1) ←── run_id ──→ (N) UrlStatusLog
  │                                      │
  │ run_id in queue message               │ run_id in blob metadata
  │                                      │
  └── DomainCrawl HTTP trigger            ├── ProcessSingleUrl queue trigger (writes fetch)
                                          └── MarkdownToSearchIndex blob trigger (writes indexing)

QueryLog — independent, no relationship to ingestion entities
```

## Validation Rules

- `run_id`: MUST be a valid UUID v4 string
- `url_status.id`: MUST be `{run_id}_{base64url(url)}` — deterministic, human-readable, with sha256 fallback for URLs > 255 chars
- `status` fields: MUST be one of the defined enum values
- `discovered_urls` list: maximum 300 entries (enforced by crawl config `max_urls`)
- Timestamps: MUST be ISO 8601 format with timezone (UTC)
- `invocation_id`: MUST be non-empty when `func.Context` is available (empty string in tests)

## State Transitions

### RunSummaryLog.status
```
started → completed  (normal flow)
started → failed     (crawl error)
```

### UrlStatusLog.current_status
```
queued → fetched → indexed   (normal flow — content changed)
queued → skipped             (content unchanged — no indexing)
queued → failed              (fetch or indexing error)
```

**Note**: `current_status` is set by the LAST operation that wrote to the document. The queue trigger sets it based on `fetch.status` (`success`→`fetched`, `skipped`→`skipped`, `failed`→`failed`). The blob trigger overwrites it to `indexed` (on success) or `failed` (on error). Skipped URLs never receive an `indexing` section, so `current_status` stays `skipped`.
