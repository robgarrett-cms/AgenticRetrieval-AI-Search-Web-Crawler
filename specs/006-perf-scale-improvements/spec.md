# Feature Specification: Performance & Scalability Improvements

**Feature Branch**: `006-perf-scale-improvements`  
**Created**: 2026-03-20  
**Status**: Draft  
**Input**: User description: "Performance and scalability improvements for queue fan-out and thread-safe resource provisioning"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Process 1,000 URLs Without Timeout (Priority: P1)

A system operator uploads a `.txt` file containing 1,000 URLs to the `url-input` container. The system parses the file, fans out work across auto-scaled function instances, and produces 1,000 markdown files in the `markdown-output` container — without any single function invocation timing out.

**Why this priority**: The previous sequential processing model cannot handle more than ~10 URLs on a Consumption plan (5-minute timeout). This is the primary scalability blocker.

**Independent Test**: Upload a `.txt` file with 1,000 valid URLs. Verify that `UrlToMarkdown` completes in under 10 seconds (just parsing + enqueueing). Verify that all 1,000 markdown blobs appear in `markdown-output` within a reasonable time, with each processed by an independent `ProcessSingleUrl` invocation.

**Acceptance Scenarios**:

1. **Given** a `.txt` file with 1,000 valid URLs is uploaded to `url-input`, **When** the `UrlToMarkdown` function triggers, **Then** it enqueues 1,000 messages to the `url-processing` Storage Queue and completes within 10 seconds.
2. **Given** 1,000 messages are in the `url-processing` queue, **When** the `ProcessSingleUrl` queue trigger processes them, **Then** each URL is fetched, converted, and stored independently as a `.md` blob with `source_url` metadata.
3. **Given** a URL fetch fails (timeout, 404, content too large), **When** the `ProcessSingleUrl` function raises an error, **Then** the message is retried up to 3 times before being moved to the `url-processing-poison` queue.

---

### User Story 2 - 150 Concurrent Markdown-to-Index Triggers Without Resource Provisioning Failure (Priority: P1)

When 150 markdown blobs land in the `markdown-output` container simultaneously, the `MarkdownToSearchIndex` function triggers 150 times. The search index, knowledge source, and knowledge base are created exactly once (if they don't exist), without redundant API calls or race conditions. No function invocation fails due to Azure Search API throttling on resource provisioning calls.

**Why this priority**: Without thread-safe provisioning, 150 concurrent triggers make 450+ redundant API calls to Azure Search, triggering 429 errors and causing invocations to fail silently (due to broad exception swallowing).

**Independent Test**: Deploy and trigger 150 `.md` blobs simultaneously. Verify in logs that `_index_exists` / `create_or_update_index` is called at most once. Verify no 429 errors in Application Insights.

**Acceptance Scenarios**:

1. **Given** the search index does not exist, **When** 150 `MarkdownToSearchIndex` functions trigger simultaneously, **Then** only one thread creates the index, knowledge source, and knowledge base; all other threads wait and skip creation.
2. **Given** the search index already exists, **When** subsequent `MarkdownToSearchIndex` functions trigger, **Then** zero API calls are made to check or create resources (cached flag returns immediately).
3. **Given** a transient Azure Search API error (429, 5xx) occurs during resource provisioning, **When** the provisioning call fails, **Then** it is retried with exponential backoff (up to 3 attempts) before the function fails.

---

### User Story 3 - Azure OpenAI Calls Do Not Exceed Rate Limits Under Load (Priority: P1)

When multiple `MarkdownToSearchIndex` functions run concurrently, the total number of Azure OpenAI API calls (GPT enrichment + embedding generation) stays within the default rate limits (120K TPM / 720 RPM). Transient 429 errors from Azure OpenAI are retried automatically with exponential backoff.

**Why this priority**: Without rate-limit protection, 150 concurrent indexing triggers fire 150 simultaneous GPT + embedding calls, guaranteed to exceed default AOAI limits and cause mass failures.

**Independent Test**: Trigger 50 markdown files simultaneously. Verify in logs that no unhandled `RateLimitError` occurs. Verify all files are eventually indexed (with some retries logged).

**Acceptance Scenarios**:

1. **Given** `host.json` caps blob trigger parallelism at 5 per instance, **When** 150 markdown blobs arrive, **Then** at most 5 files are processed concurrently per instance, keeping AOAI calls within rate limits.
2. **Given** an Azure OpenAI embedding call returns a 429 (rate limit), **When** the call fails, **Then** the system retries with exponential backoff (2–60 seconds) up to 5 attempts.
3. **Given** an Azure OpenAI GPT enrichment call returns a 429 or timeout, **When** the call fails, **Then** the system retries with exponential backoff up to 5 attempts.

---

### User Story 4 - Search Index Documents Are Correctly Upserted and Error-Tracked (Priority: P2)

When documents are pushed to the Azure AI Search index, they use merge-or-upload (upsert) semantics so re-indexing the same file overwrites previous chunks. Failures during document push are tracked accurately and logged.

**Why this priority**: The previous code used `upload_documents` (not upsert) and had a dead `on_error` callback, meaning error tracking was broken and re-indexing could fail silently.

**Independent Test**: Index a markdown file, then re-index the same file. Verify the document count in the index does not double. Intentionally push a malformed document and verify the failure count is non-zero.

**Acceptance Scenarios**:

1. **Given** a markdown file was previously indexed, **When** the same file is re-indexed, **Then** existing chunks are updated (not duplicated) using merge-or-upload semantics.
2. **Given** a document push fails, **When** the `on_error` callback fires, **Then** the failure is counted and logged with the error message.
3. **Given** a large document produces 250 chunks, **When** documents are pushed, **Then** they are sent in batches of 100 (3 batches) to stay within Azure Search's payload size limits.

---

### User Story 5 - Embedding Generation Handles Large Documents Efficiently (Priority: P2)

When a markdown document produces many chunks (e.g., 50+), the embedding generation service splits them into batches of 16 (the OpenAI API limit per request), processes each batch sequentially with retry, and aggregates the results.

**Why this priority**: The previous code sent all chunks in a single API call, which would fail for large documents exceeding the OpenAI per-request batch limit.

**Independent Test**: Index a large markdown file that produces 50 chunks. Verify in logs that the embedding service makes 4 API calls (`ceil(50/16)`), not 1.

**Acceptance Scenarios**:

1. **Given** a markdown file produces 50 chunks, **When** embeddings are generated, **Then** the system makes 4 API calls (batches of 16, 16, 16, 2).
2. **Given** an embedding batch call fails with a transient error, **When** the retry policy fires, **Then** the batch is retried up to 5 times with exponential backoff.

---

### User Story 6 - Reduced Cold Start Latency and Memory Usage (Priority: P3)

Azure SDK clients (BlobServiceClient, SearchIndexClient, AzureOpenAI) are instantiated once per process lifetime and reused across invocations, reducing cold start overhead and avoiding unnecessary memory allocations and token credential negotiations.

**Why this priority**: Client caching is a cost/performance optimization — not a correctness fix. The system works without it, but wastes resources.

**Independent Test**: Trigger 10 `MarkdownToSearchIndex` invocations. Verify in logs (or via profiling) that `AzureOpenAI` and `BlobServiceClient` constructors are called only once, not 10 times.

**Acceptance Scenarios**:

1. **Given** the function app has been running, **When** a second `MarkdownToSearchIndex` invocation starts, **Then** it reuses the cached `AzureOpenAI`, `BlobServiceClient`, and `SearchIndexClient` instances.
2. **Given** the content truncation for GPT enrichment, **When** a document exceeds 28,000 tokens, **Then** it is truncated precisely at the token boundary (using tiktoken), not at a character boundary.

---

### Edge Cases

- What happens when the `url-processing` queue does not exist yet? The system creates it idempotently on first use.
- What happens when a URL message is dequeued 3 times and still fails? It is moved to the `url-processing-poison` queue by the Azure Functions runtime for manual inspection.
- What happens when Azure Search returns a 429 during index creation? The provisioning call retries with exponential backoff up to 3 times.
- What happens when all 5 retry attempts for an AOAI call are exhausted? The enrichment/embedding fails, the function logs the error, and the document is not indexed (no partial index corruption).
- What happens when two function instances both start for the first time? Each instance independently acquires the lock and checks resource existence — the first creates resources, the second verifies they exist and skips.
- What happens when a queue message body is not base64-encoded? The function falls back to parsing it as raw JSON.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The `UrlToMarkdown` function MUST parse the `.txt` file and enqueue one message per URL to a Storage Queue instead of processing URLs sequentially.
- **FR-002**: A new `ProcessSingleUrl` queue-triggered function MUST process one URL per invocation: fetch, convert to markdown, and write the `.md` blob with `source_url` metadata.
- **FR-003**: Failed URL processing MUST be retried up to 3 times (via `maxDequeueCount`); after 3 failures, the message MUST be moved to a poison queue.
- **FR-004**: The `ensure_search_resources()` function MUST use a thread-safe locking mechanism to prevent redundant resource provisioning when called concurrently.
- **FR-005**: The `_knowledge_source_exists` and `_knowledge_base_exists` functions MUST only catch `ResourceNotFoundError`, not all exceptions.
- **FR-006**: All Azure OpenAI API calls (GPT enrichment, embedding generation) MUST retry on `RateLimitError` and `APITimeoutError` with exponential backoff. The Azure OpenAI SDK clients MUST be constructed with `max_retries=0` (tenacity is the sole retry owner; SDK-level retries would compound with tenacity into 15-24 actual API calls per failure). Embedding clients MUST set an explicit `timeout=60.0`; enrichment clients MUST set `timeout=120.0`.
- **FR-007**: The `ensure_search_resources()` call MUST retry on transient `HttpResponseError` from Azure Search.
- **FR-008**: Embedding generation MUST batch texts into groups of 16 before sending to the API. Batches MUST be dispatched concurrently via a thread pool (default 4 workers, configurable via `EMBEDDING_PARALLELISM` env var). Order of returned embeddings MUST align positionally with input texts.
- **FR-009**: Document push to Azure AI Search MUST use `merge_or_upload_documents` (upsert semantics), not `upload_documents`.
- **FR-010**: Document push MUST go through the **module-level cached `SearchClient` singleton** (not a per-batch `SearchIndexingBufferedSender`). Failure counts MUST be derived from the `IndexingResult` list returned by `merge_or_upload_documents` (count entries where `not r.succeeded`).
- **FR-011**: Document push MUST batch documents into groups of 100 to stay within Azure Search payload limits.
- **FR-012**: All Azure SDK clients MUST be constructed once per worker process and cached at module level via thread-safe double-checked locking, per the Azure Functions [Static clients](https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients) guidance. The cached singletons are: `KnowledgeBaseRetrievalClient` (search query), `SearchClient` (push/query/delete), `SearchIndexClient` (resource provisioning), `BlobServiceClient`, `QueueClient`, `AzureOpenAI` (embeddings), `AzureOpenAI` (enrichment), `CosmosClient`, and `httpx.Client` (web crawl).
- **FR-013**: Content truncation for GPT enrichment MUST use token-based measurement (tiktoken, `cl100k_base` encoder cached at module load), not character-based.
- **FR-014**: `host.json` MUST cap blob trigger parallelism (`maxDegreeOfParallelism: 2`) and queue trigger batch size (`batchSize: 2`) to keep AOAI calls within rate limits.
- **FR-015**: The indexing pipeline MUST chunk first (local CPU; fast), then run document-level enrichment (`enrich_document`) and chunk embedding (`generate_embeddings`) **concurrently** via a 2-worker `ThreadPoolExecutor`. Both branches MUST succeed before document push; if either fails, the function MUST abort with structured step-log telemetry.
- **FR-016**: Storage Queue sends in `enqueue_url_messages` MUST run sequentially below 32 messages (avoid thread-pool overhead) and in parallel above (default 8 workers, configurable via `QUEUE_SEND_PARALLELISM` env var).

### Key Entities

- **URL Queue Message**: A JSON payload with keys `url`, `source_blob_name`, `line_number`; base64-encoded for Azure Storage Queue compatibility; the unit of work for `ProcessSingleUrl`.
- **Poison Queue Message**: A URL message that failed processing 3 times; automatically moved to `url-processing-poison` by the Azure Functions runtime.
- **Thread Lock**: A `threading.Lock` protecting the `_resources_verified` flag in `search_setup.py`; ensures only one thread performs resource provisioning.

## Assumptions

- The Azure Functions Flex Consumption plan is the target hosting plan, supporting up to 100 concurrent instances.
- Default Azure OpenAI rate limits are ~120K TPM and ~720 RPM for the embedding and GPT deployments.
- Azure Storage Queue is provisioned in the same storage account used by `AzureWebJobsStorage`.
- The `url-processing` queue is auto-created by the `enqueue_url_messages` function if it does not exist.
- The Azure Functions runtime handles poison queue routing automatically when `maxDequeueCount` is exceeded.
- `tenacity` library is used for retry logic; it is added as a dependency.
- `azure-storage-queue` library is added as a dependency for queue operations.
- The OpenAI Python SDK's `AzureOpenAI` client is thread-safe and can be cached at module level.
- `BlobServiceClient` and `SearchIndexClient` from Azure SDKs are thread-safe and can be cached at module level.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A `.txt` file with 1,000 URLs is fully processed (all markdown blobs created) without any function invocation timing out.
- **SC-002**: When 150 markdown files trigger simultaneously, the search index is created exactly once with zero redundant provisioning API calls.
- **SC-003**: Under load (50+ concurrent indexing triggers), no unhandled `RateLimitError` or `APITimeoutError` exceptions occur — all are retried and resolved.
- **SC-004**: Re-indexing the same markdown file does not produce duplicate documents in the search index.
- **SC-005**: Document push failure count is accurately tracked (non-zero when push errors occur).
- **SC-006**: Embedding API calls use batches of 16; a 50-chunk document generates 4 API calls, not 1.
- **SC-007**: The `UrlToMarkdown` function completes in under 10 seconds for a 1,000-URL file (parse + enqueue only).
