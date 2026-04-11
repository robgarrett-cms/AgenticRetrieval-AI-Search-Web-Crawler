# Research: Crawl Queue Fan-Out Refactor

**Feature**: 012-crawl-queue-fanout  
**Date**: 2026-04-10

## Research Task 1: Azure Storage Queue — Enqueue with QueueClient

**Question**: How to enqueue messages to Azure Storage Queue using `azure-storage-queue` SDK with Managed Identity?

**Decision**: Use `QueueClient` with `DefaultAzureCredential`. Messages are JSON-serialized, then base64-encoded (Azure Functions queue trigger expects base64). Cache the `QueueClient` at module level per Constitution Principle X.

**Rationale**: The `azure-storage-queue` SDK is already in `requirements.txt`. `QueueClient` supports both connection-string and token-credential auth. Base64 encoding is required because the Azure Functions queue trigger auto-decodes base64 when reading messages.

**Key implementation detail**:
```python
from azure.storage.queue import QueueClient
import base64, json

client = QueueClient(queue_url, credential=credential, queue_name=queue_name)
payload = json.dumps({"url": url, "domain": domain})
encoded = base64.b64encode(payload.encode()).decode()
client.send_message(encoded)
```

**Alternatives considered**:
- `QueueServiceClient` — heavier; we only need one queue. `QueueClient` is simpler.
- Direct REST API — unnecessary; SDK handles auth, retries, and encoding.

## Research Task 2: Queue Endpoint Construction

**Question**: How to construct the queue URL for `QueueClient` when using `STORAGE_QUEUE_ENDPOINT` or `STORAGE_ACCOUNT_NAME`?

**Decision**: Use `STORAGE_QUEUE_ENDPOINT` env var (already provisioned by Bicep) or fall back to constructing from `STORAGE_ACCOUNT_NAME`. Same pattern as `_get_blob_service_client()` in `blob_service.py`.

**Rationale**: The Bicep deployment already outputs `storageQueueEndpoint` and the function app has access to it. This avoids hardcoding `.queue.core.windows.net` which would break in Azure Government.

## Research Task 3: BFS Discovery Timeout Implementation

**Question**: How to implement BFS discovery timeout without blocking the event loop?

**Decision**: Use `time.monotonic()` — record start time before BFS loop, check elapsed time at the top of each iteration. If elapsed exceeds `CRAWL_DISCOVERY_TIMEOUT_SECONDS`, break out of the loop and mark crawl as capped.

**Rationale**: `time.monotonic()` is not affected by system clock adjustments. The check adds negligible overhead (one comparison per iteration). No need for `asyncio` or threading — BFS is synchronous and timeout is checked cooperatively between URL fetches.

**Alternatives considered**:
- `signal.alarm()` — POSIX-only, not Windows-compatible, causes issues in threaded Azure Functions.
- `threading.Timer` — adds complexity; cooperative check in the loop is simpler and deterministic.

## Research Task 4: Queue Message Format

**Question**: What should the queue message schema be to satisfy FR-010?

**Decision**: Use a Pydantic model `UrlQueueMessage` with fields: `url` (str), `domain` (str). The `domain` field is needed for blob name generation (via `url_to_blob_name()` which uses the domain as a prefix). No other metadata needed — the worker derives everything else from the URL.

**Rationale**: Minimal message keeps queue payload small. The worker already has access to all services (blob, hash, search index) via environment variables. The `domain` field is included because the worker needs it for stale-cleanup-unrelated blob naming consistency, and it avoids re-parsing the URL in the worker.

**Alternatives considered**:
- Include `seed_url` and `max_depth` — unnecessary; the worker doesn't do BFS.
- Include `blob_name` pre-computed — derivable from URL; adding it would be redundant.

## Research Task 5: Race Conditions in Parallel Queue Workers

**Question**: Can parallel queue workers cause race conditions when deleting index entries for different URLs?

**Decision**: No race condition. Each worker's `delete_documents_by_url()` call filters by `source_url eq '{specific_url}'` — workers processing different URLs touch disjoint sets of index documents. For duplicate messages (same URL), the hash check provides idempotency: the second worker finds the hash unchanged and skips.

**Rationale**: The `source_url` field is unique per URL in the index. The OData filter ensures each delete operation is scoped to a single URL's documents. Parallel workers operating on different URLs are inherently isolated.

**Alternatives considered**:
- Distributed lock per URL — unnecessary overhead for a non-existent race condition.
- Sequential processing only — defeats the purpose of fan-out.

## Research Task 6: Existing ProcessSingleUrl Trigger Payload Compatibility

**Question**: The existing `ProcessSingleUrl` trigger expects `{"url": "...", "source_blob_name": "..."}`. The new message format uses `{"url": "...", "domain": "..."}`. How to handle the transition?

**Decision**: Update the trigger payload parsing to use the new schema. The `source_blob_name` field was a legacy artifact from the `.txt` file upload workflow and is no longer meaningful. Replace with `domain` field. The `url_processing_manager.process_single_url()` function signature changes to accept `url` and `domain` instead of `url` and `source_blob_name`.

**Rationale**: Clean break — there are no in-flight messages from the old format since the queue-based workflow hasn't been actively used by the domain crawl feature. Any stale messages from external sources will fail to parse and go to the poison queue.
