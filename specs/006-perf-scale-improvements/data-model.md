# Data Model: Performance & Scalability Improvements

**Feature**: `006-perf-scale-improvements`  
**Date**: 2026-03-20

## Entities

### URL Queue Message

A lightweight JSON payload enqueued to the `url-processing` Storage Queue by `UrlToMarkdown`, consumed by `ProcessSingleUrl`.

| Field | Type | Description |
|---|---|---|
| `url` | `string` | The full URL to fetch and convert (e.g., `https://example.com/page`) |
| `source_blob_name` | `string` | Name of the `.txt` file that contained this URL (for traceability) |
| `line_number` | `int` | Line number in the source `.txt` file where this URL appeared |

**Serialization**: JSON → base64-encoded string (Azure Storage Queue requirement).  
**Size constraint**: Must be < 64KB (Storage Queue message limit). A typical message is ~150 bytes.  
**Lifecycle**: Created by `enqueue_url_messages()` → consumed by `ProcessSingleUrl` → deleted on success or moved to poison queue after 3 failures.

### Poison Queue Message

Same schema as URL Queue Message. Automatically routed to `url-processing-poison` queue by the Azure Functions runtime when `dequeueCount` exceeds `maxDequeueCount` (3).

**No additional fields** — the Azure Functions runtime does not add metadata to poison messages. The original message body is preserved.

## State Transitions

### URL Queue Message Lifecycle

```text
UrlToMarkdown parses .txt
        │
        ▼
  ┌─────────────┐
  │  Enqueued    │  (url-processing queue)
  └──────┬──────┘
         │
    ProcessSingleUrl dequeues
         │
    ┌────┴────┐
    │         │
  Success   Failure
    │         │
    ▼         ▼
 ┌──────┐  ┌───────────┐
 │Delete│  │Invisible   │  (visibilityTimeout: 60s)
 │      │  │then retry  │
 └──────┘  └──────┬────┘
                  │
              dequeueCount < 3?
              ┌───┴───┐
             Yes      No
              │        │
              ▼        ▼
         ┌────────┐  ┌────────────┐
         │Re-enq  │  │Poison queue│
         │(retry) │  │(dead letter)│
         └────────┘  └────────────┘
```

### Resource Provisioning State (per process)

```text
Process starts
      │
      ▼
_resources_verified = False
      │
      ▼ (first invocation)
  Acquire threading.Lock
      │
      ▼
  Check _resources_verified again
      │
 Still False → call Azure Search APIs
      │
  _index_exists? ──No──► create_or_update_index
       │
      Yes
       │
  _knowledge_source_exists? ──No──► create_or_update_knowledge_source
       │
      Yes
       │
  _knowledge_base_exists? ──No──► create_or_update_knowledge_base
       │
      ▼
  _resources_verified = True
      │
  Release Lock
      │
      ▼ (all subsequent invocations)
  _resources_verified == True → return immediately (no lock, no API calls)
```

## Relationships

- A single `.txt` upload produces N **URL Queue Messages** (one per URL line).
- Each **URL Queue Message** produces exactly one `.md` blob (on success) or one **Poison Queue Message** (after 3 failures).
- Each `.md` blob triggers one `MarkdownToSearchIndex` invocation.
- The **Thread Lock** and **_resources_verified flag** are per-process singletons — not per-invocation, not cross-instance.

## Validation Rules

| Entity | Rule | Enforced By |
|---|---|---|
| URL Queue Message | `url` must be a valid HTTP/HTTPS URL | `parse_url_file()` validates before enqueueing |
| URL Queue Message | JSON payload must be < 64KB | Inherent (URLs are short strings) |
| URL Queue Message | `line_number` must be ≥ 1 | `UrlEntry` Pydantic model validation |
| Embedding Batch | Max 16 texts per API call | `_EMBEDDING_BATCH_SIZE = 16` constant |
| Document Push Batch | Max 100 documents per API call | `_PUSH_BATCH_SIZE = 100` constant |
| Content Truncation | Max 28,000 tokens for GPT enrichment | `_truncate_by_tokens()` using tiktoken |
