# Data Model: Crawl Queue Fan-Out Refactor

**Feature**: 012-crawl-queue-fanout  
**Date**: 2026-04-10

## New Entities

### UrlQueueMessage (Pydantic model)

**Location**: `models/crawl_models.py`

Queue message payload enqueued by the crawl endpoint and consumed by `ProcessSingleUrl`.

| Field | Type | Required | Purpose |
|-------|------|----------|---------|
| `url` | str | Yes | The URL to fetch, convert, hash-check, and store |
| `domain` | str | Yes | The seed domain (used for blob naming consistency) |

**Serialization**: JSON → base64-encoded string (Azure Functions queue trigger convention).

### DomainCrawlResult (modified)

**Location**: `models/crawl_models.py`

Add `urls_enqueued` field to track how many URLs were sent to the queue, plus filter counts for observability.

| Field (new) | Type | Default | Purpose |
|-------------|------|---------|---------|
| `urls_enqueued` | int | 0 | Count of URLs enqueued to `url-processing` queue |
| `urls_skipped_non_html` | int | 0 | Count of URLs filtered out by non-HTML extension (.pdf, .mp3, .aspx, etc.) |
| `urls_filtered_depth` | int | 0 | Count of URLs excluded by path depth filter |
| `discovery_timed_out` | bool | False | Whether BFS discovery was stopped by timeout |

Existing fields unchanged: `domain`, `seed_url`, `pages_discovered`, `pages_processed`, `pages_skipped_unchanged`, `pages_skipped_error`, `pages_deleted_stale`, `index_documents_deleted`, `urls_skipped_out_of_scope`.

**Note**: `pages_processed`, `pages_skipped_unchanged` are no longer populated by the crawl endpoint (these happen in queue workers). `pages_skipped_error` counts BFS fetch failures. The crawl response focuses on `pages_discovered`, `urls_enqueued`, filter counts, and `discovery_timed_out`.

## New Classes

### `DiscoveryResult` (Plain class in `services/link_discovery_service.py`)

Returned by `discover_links()` with link URLs and filter counts.

| Field | Type | Purpose |
|-------|------|---------|
| `urls` | list[str] | Discovered same-domain URLs that passed all filters |
| `skipped_non_html` | int | URLs with non-HTML file extensions (filtered out) |
| `filtered_depth` | int | URLs exceeding path depth limit (filtered out) |

### `NonHtmlContentError` (Exception in `services/web_crawler.py`)

Raised during URL fetch when the HTTP response `Content-Type` header does not contain `text/html`. This is a safety net for extensionless URLs that serve PDFs, images, or other binary content. Caught by both BFS discovery and queue workers.

## New Service Function

### `enqueue_url_messages(messages: list[UrlQueueMessage]) -> int`

**Location**: `services/queue_service.py`

**Purpose**: Batch-enqueue URL messages to the `url-processing` queue.

**Parameters**:
- `messages` (list[UrlQueueMessage]): URLs to enqueue.

**Returns**: Count of messages successfully enqueued.

**Behavior**:
1. Get cached `QueueClient` (lazy init with `DefaultAzureCredential`)
2. For each message: serialize to JSON → base64 encode → `send_message()`
3. Log enqueued count
4. Return count

## Modified Flows

### Crawl Endpoint Flow (domain_crawl_manager.py)

**Current**: BFS loop → fetch HTML → convert → hash check → delete-if-changed → store blob → discover links → stale cleanup → return stats

**New**: BFS loop → fetch HTML → discover links only → collect URLs → enqueue all → stale cleanup → return stats

```
POST /api/crawl
  │
  ├─ parse_crawl_config()
  │
  ├─ For each domain config:
  │    ├─ BFS discovery (fetch HTML for link extraction only)
  │    │   ├─ Check depth limit
  │    │   ├─ Check max URL limit
  │    │   ├─ Check discovery timeout
  │    │   └─ Extract same-domain links → add to BFS queue
  │    │
  │    ├─ Enqueue all discovered URLs to url-processing queue
  │    │
  │    └─ Stale cleanup (if not capped/timed out)
  │         ├─ Delete index entries (via delete_documents_by_url)
  │         └─ Delete stale blobs
  │
  └─ Return JSON: { urls_discovered, urls_enqueued, stale_deleted, capped, timed_out }
```

### Queue Worker Flow (url_processing_manager.py — REPLACED)

**Current**: fetch → convert → store (no hash check, no delete-if-changed)

**New**: fetch → convert → hash check → delete-if-changed → store

```
ProcessSingleUrl (queue trigger)
  │
  ├─ Parse message: { url, domain }
  │
  ├─ Fetch HTML
  ├─ Convert to markdown
  ├─ Compute content hash
  ├─ Get stored hash from blob metadata
  │
  ├─ If hash matches → skip (log, exit)
  │
  ├─ If hash mismatch + old_hash exists:
  │    ├─ Delete index entries (delete_documents_by_url)
  │    └─ Delete blob (delete_markdown_blob)
  │
  ├─ Write new blob (write_markdown_blob with content_hash)
  │
  └─ Blob trigger fires → MarkdownToSearchIndex (unchanged)
```

## State Transitions

```
URL Lifecycle (per crawl cycle):

  [Discovered by BFS] ──(enqueue)──→ [In Queue]
       │                                  │
       │                           (queue worker picks up)
       │                                  │
       │                    ┌─────────────┴──────────────┐
       │                    │                            │
       │              [First Time]                 [Previously Indexed]
       │                    │                            │
       │              (no deletion)              (hash check)
       │                    │                     /           \
       │                    │               (unchanged)    (changed)
       │                    │                    │              │
       │                    │               [Skipped]    [Delete Index+Blob]
       │                    │                                  │
       │                    └──────── [Store New Blob] ────────┘
       │                                     │
       │                              [Blob Trigger → Indexed]
       │
  [Not Discovered] ──(stale cleanup in crawl endpoint)──→ [Delete Index+Blob] → [Removed]
```
