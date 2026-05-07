# Tasks: Performance & Scalability Improvements

**Input**: Design documents from `/specs/006-perf-scale-improvements/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: Not requested in feature specification — test tasks omitted.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Add new dependencies and configuration required by all subsequent phases.

- [ ] T001 Add `azure-storage-queue==12.12.0` and `tenacity>=8.2.0` to requirements.txt
- [ ] T002 [P] Add `URL_QUEUE_NAME` setting to local.settings.sample.json with default value `url-processing`
- [ ] T003 [P] Add queue extension config to host.json: `extensions.queues.batchSize=1`, `extensions.queues.newBatchThreshold=0`, `extensions.queues.maxDequeueCount=3`, `extensions.queues.visibilityTimeout="00:01:00"`
- [ ] T004 [P] Add blob extension config to host.json: `extensions.blobs.maxDegreeOfParallelism=5`

**Checkpoint**: Dependencies installed, configuration in place. All user stories can now proceed.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Client caching and queue helper that multiple user stories depend on.

**⚠️ CRITICAL**: US1 requires the queue helper; US2/US3/US6 require cached clients. Complete before user stories.

- [ ] T005 Cache `BlobServiceClient` at module level in services/blob_service.py — change `_get_blob_service_client()` to use a global `_blob_service_client` variable, instantiate on first call
- [ ] T006 [P] Add `enqueue_url_messages()` function to services/blob_service.py — accept list of dicts (url, source_blob_name, line_number), base64-encode JSON, send via `QueueClient` with `DefaultAzureCredential`, auto-create queue idempotently
- [ ] T007 [P] Add imports for `base64`, `json`, `QueueClient` to services/blob_service.py
- [ ] T008 [P] Update services/__init__.py to export `enqueue_url_messages`

**Checkpoint**: Foundation ready — queue helper and cached blob client available.

---

## Phase 3: User Story 1 - Process 1,000 URLs Without Timeout (Priority: P1) 🎯 MVP

**Goal**: Replace sequential URL processing with queue-based fan-out: `UrlToMarkdown` enqueues, `ProcessSingleUrl` processes one URL each.

**Independent Test**: Upload a `.txt` with 10 URLs → verify `UrlToMarkdown` completes in <1s, 10 queue messages created, 10 `.md` blobs appear.

### Implementation for User Story 1

- [ ] T009 [US1] Add `enqueue_urls()` function to managers/url_processing_manager.py — parse `.txt` via `parse_url_file()`, build message list, call `enqueue_url_messages()`, return count
- [ ] T010 [US1] Extract `process_single_url()` function from the `for` loop body in managers/url_processing_manager.py — accept `url_str` and `source_blob_name`, return `MarkdownResult | ProcessingError`, catch all exception types (timeout, HTTP, content-too-large, generic)
- [ ] T011 [US1] Refactor `process_url_file()` in managers/url_processing_manager.py to call `process_single_url()` in its loop (keep as legacy/test entry point)
- [ ] T012 [US1] Refactor `url_to_markdown()` in function_app.py — replace `process_url_file()` call with `enqueue_urls()` call; add structured log for enqueued count
- [ ] T013 [US1] Add `ProcessSingleUrl` queue-triggered function to function_app.py — `@app.queue_trigger(queue_name="%URL_QUEUE_NAME%")`, decode message (base64 then JSON fallback), call `process_single_url()`, raise `RuntimeError` on failure for retry
- [ ] T014 [US1] Update imports in function_app.py — add `base64`, `ProcessingError`; change `process_url_file` import to `enqueue_urls, process_single_url`
- [ ] T015 [US1] Update managers/__init__.py to export `enqueue_urls` and `process_single_url`

**Checkpoint**: URL fan-out working. `UrlToMarkdown` enqueues in <10s for 1,000 URLs; `ProcessSingleUrl` processes each independently; failed URLs retry 3× then poison queue.

---

## Phase 4: User Story 2 - Thread-Safe Resource Provisioning (Priority: P1)

**Goal**: Prevent 150 concurrent `MarkdownToSearchIndex` triggers from making 450+ redundant API calls to Azure Search.

**Independent Test**: Trigger 150 `.md` blobs → verify in logs `create_or_update_index` called at most once.

### Implementation for User Story 2

- [ ] T016 [US2] Add `import threading` and module-level `_lock = threading.Lock()` to services/search_setup.py
- [ ] T017 [US2] Add double-checked locking to `ensure_search_resources()` in services/search_setup.py — fast path check `_resources_verified` before lock, re-check inside `with _lock:`, indent entire function body inside the lock block
- [ ] T018 [P] [US2] Fix `_knowledge_source_exists()` in services/search_setup.py — change `except (ResourceNotFoundError, Exception)` to `except ResourceNotFoundError`
- [ ] T019 [P] [US2] Fix `_knowledge_base_exists()` in services/search_setup.py — change `except (ResourceNotFoundError, Exception)` to `except ResourceNotFoundError`
- [ ] T020 [US2] Cache `SearchIndexClient` at module level in services/search_setup.py — add `_index_client` global, instantiate on first call in `_get_index_client()`

**Checkpoint**: Resource provisioning is thread-safe. 150 concurrent triggers produce exactly 1 set of API calls + 149 fast-path returns.

---

## Phase 5: User Story 3 - Azure OpenAI Rate-Limit Protection (Priority: P1)

**Goal**: Cap concurrency and add retry with backoff to all Azure OpenAI API calls.

**Independent Test**: Trigger 50 markdown files → verify no unhandled `RateLimitError` in logs; all files indexed (with retries logged).

### Implementation for User Story 3

- [ ] T021 [US3] Add tenacity retry decorator to `enrich_document()` in services/enrichment_service.py — `@retry(stop=stop_after_attempt(5), wait=wait_exponential(min=2, max=60), retry=retry_if_exception_type((RateLimitError, APITimeoutError)))`, add `before_sleep` logging callback
- [ ] T022 [US3] Add imports for `RateLimitError`, `APITimeoutError` from `openai` and `retry`, `stop_after_attempt`, `wait_exponential`, `retry_if_exception_type` from `tenacity` to services/enrichment_service.py
- [ ] T023 [P] [US3] Cache `AzureOpenAI` client at module level in services/enrichment_service.py — add `_client` global, instantiate on first call in `_get_client()`
- [ ] T024 [P] [US3] Add tenacity retry decorator to `_embed_batch()` in services/embedding_service.py — same pattern as T021
- [ ] T025 [P] [US3] Cache `AzureOpenAI` client at module level in services/embedding_service.py — add `_client` global, instantiate on first call in `_get_client()`
- [ ] T026 [US3] Add `_ensure_search_resources_with_retry()` wrapper in managers/search_indexing_manager.py — tenacity retry on `HttpResponseError` (3 attempts, 1-10s backoff), call `ensure_search_resources()` inside
- [ ] T027 [US3] Replace `ensure_search_resources()` call with `_ensure_search_resources_with_retry()` in managers/search_indexing_manager.py

**Checkpoint**: All AOAI and Search provisioning calls protected by retry. Blob trigger concurrency capped at 5 per instance (from Phase 1 T004).

---

## Phase 6: User Story 4 - Correct Upsert and Error Tracking (Priority: P2)

**Goal**: Fix search indexer to use merge-or-upload semantics with properly wired error callback and document batching.

**Independent Test**: Index a file, re-index it → document count unchanged. Push malformed doc → `failure_count > 0`.

### Implementation for User Story 4

> **Note (perf/singleton-clients-and-warmup)**: Tasks below originally targeted `SearchIndexingBufferedSender` with an `on_error` callback. The implementation later switched to the cached `SearchClient.merge_or_upload_documents` directly (eliminates per-batch thread-pool spin-up). T028/T030 retained for history; their effective implementation is in `_push_batch(batch)` using `_get_search_client()`.

- [x] T028 [US4] ~~Wire `on_error` callback to `SearchIndexingBufferedSender`~~ → Superseded: derive `failure_count` from `not r.succeeded` over the `IndexingResult` list returned by `SearchClient.merge_or_upload_documents`
- [x] T029 [US4] Change `sender.upload_documents()` to `sender.merge_or_upload_documents()` in services/search_indexer.py
- [x] T030 [US4] Add `_PUSH_BATCH_SIZE = 100` constant and `_push_batch(batch)` helper in services/search_indexer.py — uses the cached `SearchClient` singleton (`_get_search_client()`); calls `client.merge_or_upload_documents(documents=batch)`
- [x] T031 [US4] Add tenacity retry decorator to `_push_batch()` in services/search_indexer.py — retry on transient `HttpResponseError` (429/5xx) (3 attempts, 2-30s backoff)
- [x] T032 [US4] Refactor `push_documents()` in services/search_indexer.py — split documents into batches of 100, call `_push_batch()` per batch, aggregate success/failure counts

**Checkpoint**: Document push uses correct upsert method, error tracking works, payloads batched at 100 docs.

---

## Phase 7: User Story 5 - Batched Embedding Generation (Priority: P2)

**Goal**: Split embedding generation into batches of 16 to respect OpenAI API limits.

**Independent Test**: Index a document with 50 chunks → logs show 4 embedding API calls, not 1.

### Implementation for User Story 5

- [ ] T033 [US5] Add `_EMBEDDING_BATCH_SIZE = 16` constant to services/embedding_service.py
- [ ] T034 [US5] Extract `_embed_batch()` helper in services/embedding_service.py — accept `texts` list and `deployment` string, call `client.embeddings.create()`, return list of embedding vectors
- [ ] T035 [US5] Refactor `generate_embeddings()` in services/embedding_service.py — split `texts` into batches of 16 using `math.ceil()`, call `_embed_batch()` per batch, aggregate results, log batch count

**Checkpoint**: Embedding generation works for documents of any size. 50-chunk doc → 4 API calls.

---

## Phase 8: User Story 6 - Token-Based Truncation (Priority: P3)

**Goal**: Replace character-based content truncation with token-based truncation using tiktoken.

**Independent Test**: Enrich a document >28K tokens → verify truncation at exact token boundary (not mid-character).

### Implementation for User Story 6

- [ ] T036 [US6] Add `_truncate_by_tokens()` helper to services/enrichment_service.py — accept content string and max_tokens (default 28000), use `tiktoken.get_encoding("cl100k_base")` to encode/decode
- [ ] T037 [US6] Replace `content[:max_chars]` truncation with `_truncate_by_tokens(content)` call in `enrich_document()` in services/enrichment_service.py
- [ ] T038 [P] [US6] Add `import tiktoken` to services/enrichment_service.py

**Checkpoint**: GPT enrichment uses precise token truncation.

---

## Phase 9: Polish & Documentation

**Purpose**: Update documentation and exports to reflect all changes.

- [ ] T039 Update architecture diagram in docs/architecture.md to show queue fan-out pattern (UrlToMarkdown → Storage Queue → ProcessSingleUrl)
- [ ] T040 [P] Update Stage 1 data flow table in docs/architecture.md to reflect 7-step queue-based flow
- [ ] T041 [P] Update Key Design Decisions in docs/architecture.md — add queue fan-out, concurrency controls, retry, thread-safety, batching, poison queue, client caching
- [ ] T042 [P] Update local.settings.json example in docs/local-development-and-deployment.md to include `URL_QUEUE_NAME`
- [ ] T043 [P] Update function list output in docs/local-development-and-deployment.md from 3 to 4 functions
- [ ] T044 [P] Update deployment settings command in docs/local-development-and-deployment.md to include `URL_QUEUE_NAME`
- [ ] T045 Update Overview in README.md — change from 3 to 4 functions, describe ProcessSingleUrl
- [ ] T046 [P] Update Features list in README.md — add queue fan-out, retry, thread-safety, batched APIs, poison queue
- [ ] T047 [P] Update Project Structure in README.md — 4 functions, updated service descriptions
- [ ] T048 [P] Update Configuration table in README.md — add `URL_QUEUE_NAME` and `REASONING_EFFORT`

**Checkpoint**: All documentation matches the implemented code.

---

## Dependencies

```text
Phase 1 (Setup)
  └──► Phase 2 (Foundational: client cache + queue helper)
         ├──► Phase 3 (US1: Queue fan-out) ──► Phase 9 (Docs)
         ├──► Phase 4 (US2: Thread-safe lock) ──► Phase 5 (US3: Retry/backoff)
         ├──► Phase 6 (US4: Upsert fix)
         ├──► Phase 7 (US5: Embedding batch)
         └──► Phase 8 (US6: Token truncation)
```

### Parallel Execution Opportunities

| Parallel Group | Tasks | Reason |
|---|---|---|
| Setup config | T002, T003, T004 | Different files (local.settings, host.json) |
| Foundational | T006, T007, T008 | Same file but independent functions/imports |
| US2 exception fixes | T018, T019 | Independent functions in same file |
| US3 enrichment + embedding | T023, T024, T025 | Different files (enrichment_service.py, embedding_service.py) |
| US6 truncation + import | T036, T038 | Independent changes in same file |
| Docs updates | T040–T048 | Different files (architecture.md, local-dev.md, README.md) |

## Implementation Strategy

- **MVP**: Phase 1 + Phase 2 + Phase 3 (US1) — queue fan-out alone unblocks 1,000-URL processing
- **Incremental delivery**: Each user story phase delivers independently testable value
- **Total tasks**: 48
- **Tasks per user story**: US1=7, US2=5, US3=7, US4=5, US5=3, US6=3
- **Setup/foundational**: 8
- **Documentation**: 10
- **Parallel opportunities**: 6 groups identified

## Format Validation

All 48 tasks follow the required checklist format:
- ✅ Every task starts with `- [ ]`
- ✅ Every task has a sequential ID (T001–T048)
- ✅ `[P]` marker present only on parallelizable tasks
- ✅ `[US*]` label present on all user story phase tasks; absent on setup, foundational, and polish tasks
- ✅ Every task includes a file path or specific action
