# Research: Performance & Scalability Improvements

**Feature**: `006-perf-scale-improvements`  
**Date**: 2026-03-20  
**Status**: Complete (post-implementation documentation)

## Research Task 1: Queue Fan-Out Pattern for Azure Functions

**Question**: How to process 1,000 URLs without exceeding Azure Functions timeout limits?

**Decision**: Azure Storage Queue fan-out — `UrlToMarkdown` enqueues one message per URL, `ProcessSingleUrl` queue trigger processes each independently.

**Rationale**: 
- Azure Functions Flex Consumption plan has configurable timeout but sequential processing of 1,000 URLs (at ~3s/URL average) would take ~50 minutes regardless of timeout.
- Storage Queue trigger auto-scales across instances (up to 100 on Flex Consumption) providing true horizontal parallelism.
- Storage Queue is already provisioned (same storage account as `AzureWebJobsStorage`) — zero additional infrastructure cost.
- Queue messages have built-in retry semantics (`maxDequeueCount`) and poison queue dead-lettering — no custom retry code needed for URL processing.

**Alternatives considered**:
- **Durable Functions fan-out/fan-in**: More complex orchestration model; adds `azure-functions-durable` dependency; overkill for independent URL processing with no aggregation step needed.
- **Service Bus Queue**: Richer features (sessions, dead-letter policies, message scheduling) but higher cost and unnecessary for this use case.
- **Async/concurrent processing within single invocation**: `asyncio` + `httpx.AsyncClient` could process URLs concurrently within one invocation, but still bounded by single-instance memory and function timeout. Doesn't provide horizontal scaling.
- **Azure Container Apps Jobs**: Event-driven but requires containerization and separate deployment model; overengineered for this use case.

---

## Research Task 2: Thread-Safety for Resource Provisioning in Azure Functions Python

**Question**: How to prevent 150 concurrent blob triggers from making 450+ redundant API calls to create the search index?

**Decision**: Double-checked locking pattern using `threading.Lock` around the `_resources_verified` module-level flag.

**Rationale**:
- Azure Functions Python v2 runs in a single process with multiple threads (one per concurrent invocation on the same instance).
- A bare boolean flag (`_resources_verified = False`) is not sufficient — the GIL protects boolean read/write but is released during I/O (the Azure Search API calls between checking and setting the flag).
- Double-checked locking (check flag → acquire lock → check flag again → proceed) minimizes lock contention: after the first thread completes provisioning, all subsequent threads skip immediately on the first check without ever acquiring the lock.
- `threading.Lock` is the correct primitive (not `asyncio.Lock`) because Azure Functions Python v2 uses sync threads, not an async event loop.

**Alternatives considered**:
- **`functools.lru_cache`**: Works for caching pure function results but doesn't apply to side-effecting provisioning calls.
- **File-based lock**: Works across processes but adds I/O overhead and doesn't work on Azure Functions' read-only filesystem.
- **Distributed lock (Redis/Blob lease)**: Would work across instances but is overkill — each instance only needs within-process thread safety. Cross-instance idempotency is handled by `create_or_update` (idempotent API).

---

## Research Task 3: Azure OpenAI Rate Limit Protection

**Question**: How to prevent AOAI throttling (429) when 150 concurrent indexing triggers each make GPT + embedding API calls?

**Decision**: Two-layer approach — (1) `host.json` `maxDegreeOfParallelism: 5` limits concurrent blob triggers per instance, (2) `tenacity` retry with exponential backoff (2–60s, 5 attempts) on all AOAI calls.

**Rationale**:
- Default AOAI limits: ~120K TPM, ~720 RPM. Each document uses ~20K TPM (embedding + GPT enrichment). At 5 concurrent, that's ~100K TPM — within limits.
- `host.json` concurrency cap is the first line of defense, reducing the blast radius at the source.
- `tenacity` retry is the second line — handles transient 429s that slip through (e.g., when multiple instances are active).
- Exponential backoff with jitter prevents thundering herd after a 429.

**Alternatives considered**:
- **Azure AOAI provisioned throughput (PTU)**: Eliminates rate limits entirely but has fixed cost ($$$). Not justified for a proof-of-concept.
- **Custom token-bucket rate limiter**: More precise control but adds complexity and state management. `host.json` concurrency cap achieves the same effect more simply.
- **Queue-based backpressure for indexing**: Enqueue markdown processing to a queue (like URLs). Would work but changes the `MarkdownToSearchIndex` trigger from Event Grid to queue, which the user explicitly wanted to preserve.

---

## Research Task 4: Azure Search Document Push Best Practices

**Question**: What are the correct semantics and payload limits for pushing documents to Azure AI Search?

**Decision**: Use the **cached `SearchClient.merge_or_upload_documents`** (upsert) instead of `upload_documents`, batched in groups of 100. Iterate the returned per-document results to count failures.

> **Update (perf/singleton-clients-and-warmup, 2026-05)**: The original decision used `SearchIndexingBufferedSender` with an `on_error` callback. The buffered sender is designed for streaming over time and spins up its own thread-pool + buffering machinery per `with` block. Because we already pre-batch to 100-doc groups, opening a fresh sender per batch is pure overhead. Switched to `client.merge_or_upload_documents(documents=batch)` on the **module-level cached `SearchClient`** singleton — eliminates per-batch thread-pool startup and TLS handshake (~100–300 ms saved per indexed page). Failure count is derived from `not r.succeeded` over the returned `IndexingResult` list. The `summary_embedding` field was also removed in the same change-set.

**Rationale**:
- `merge_or_upload_documents` provides true upsert: creates new documents, updates existing ones. `upload_documents` only creates — it will fail or overwrite depending on SDK version, and doesn't merge fields.
- Azure Search has a 16MB request payload limit. Each document with one 3072-dim float vector (`page_embedding`) is ~25KB. Batch of 100 ≈ 2.5MB, well under the limit. (Was ~5MB when `summary_embedding` was also present.)
- The cached `SearchClient` singleton preserves the HTTPS connection pool and bearer-token cache across batches and across function invocations — see Functions [Static clients](https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients) guidance.

**Alternatives considered**:
- **Batch size of 1000**: Azure Search allows up to 1000 documents per batch, but at 25KB/doc = 25MB — exceeds the 16MB limit.
- **`SearchIndexingBufferedSender`**: Original choice. Suited for long-running streaming scenarios; overkill for one-shot pre-chunked batches and was creating a new thread pool per `with` block.

---

## Research Task 5: OpenAI Embedding API Batch Limits

**Question**: What is the maximum batch size for the OpenAI embeddings API, and how should large chunk lists be handled?

**Decision**: Batch into groups of 16 texts per API call, process sequentially with retry.

**Rationale**:
- The Azure OpenAI embeddings API has a per-request input limit. While the exact limit depends on deployment configuration, 16 items per request is a safe and widely-used batch size that stays well within token limits for text-embedding-3-large (8191 tokens/item × 16 = ~131K tokens).
- Sequential batch processing (not parallel) is intentional — it prevents exceeding TPM limits when combined with the `host.json` concurrency cap.

**Alternatives considered**:
- **Single call with all texts**: Works for small documents but fails for large ones (50+ chunks exceeding token limits).
- **Parallel batch calls**: Faster but multiplies TPM consumption, defeating the rate-limit protection.

---

## Research Task 6: Client Caching in Azure Functions Python

**Question**: Is it safe to cache `AzureOpenAI`, `BlobServiceClient`, and `SearchIndexClient` at module level across invocations?

**Decision**: Yes — cache all three clients at module level using a global variable pattern.

**Rationale**:
- The OpenAI Python SDK documents `AzureOpenAI` as thread-safe and recommends reusing clients.
- `BlobServiceClient` from `azure-storage-blob` uses connection pooling internally and is designed for reuse.
- `SearchIndexClient` from `azure-search-documents` is thread-safe and connection-pooled.
- `DefaultAzureCredential` handles token refresh internally — cached credentials don't expire.
- Module-level globals persist across invocations within the same process (Azure Functions Python worker reuses the process for warm starts).

**Alternatives considered**:
- **Per-invocation instantiation**: Simpler but wastes ~50–200ms per invocation on client initialization and credential negotiation.
- **Dependency injection container**: Would be more testable but adds framework overhead against the constitution's "Minimal Dependencies" principle.
