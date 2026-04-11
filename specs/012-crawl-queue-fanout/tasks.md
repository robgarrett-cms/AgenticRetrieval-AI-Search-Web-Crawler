# Tasks: Crawl Queue Fan-Out Refactor

**Input**: Design documents from `/specs/012-crawl-queue-fanout/`
**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, contracts/

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

---

## Phase 1: Setup

**Purpose**: Create the new queue service and update models needed by all user stories.

- [x] T001 Create `services/queue_service.py` with cached `QueueClient` at module level (thread-safe, lazy-initialized via double-checked locking, using `DefaultAzureCredential` and `STORAGE_QUEUE_ENDPOINT`/`STORAGE_ACCOUNT_NAME` + `URL_QUEUE_NAME` env vars)
- [x] T002 Implement `enqueue_url_messages(messages: list[UrlQueueMessage]) -> int` in `services/queue_service.py` — for each message: serialize to JSON → base64 encode → `send_message()`, return count of successfully enqueued messages, log with structured `extra` dict
- [x] T003 [P] Add `UrlQueueMessage` Pydantic model to `models/crawl_models.py` with fields: `url` (str, required), `domain` (str, required) per contract in `specs/012-crawl-queue-fanout/contracts/queue-message.md`
- [x] T004 [P] Add `urls_enqueued` (int, default 0) and `discovery_timed_out` (bool, default False) fields to `DomainCrawlResult` in `models/crawl_models.py`
- [x] T005 Update `CRAWL_MAX_URLS` default from 100 to 300 in `managers/domain_crawl_manager.py` `parse_crawl_config()` function

**Checkpoint**: Queue service and models are ready for use by all user stories

---

## Phase 2: User Story 1 — Fast Crawl Endpoint with Queue Fan-Out (Priority: P1) 🎯 MVP

**Goal**: `/api/crawl` performs BFS discovery only, enqueues URLs to queue, returns immediately.

**Independent Test**: Call `/api/crawl` → verify response returns in seconds, queue messages appear, all URLs eventually processed into blobs.

- [x] T006 [US1] Refactor `crawl_domain()` in `managers/domain_crawl_manager.py` — remove all inline URL processing (markdown conversion, hash check, blob write, delete-if-changed). Keep BFS loop that fetches HTML and discovers links only. Collect all discovered URLs into a list.
- [x] T007 [US1] Add discovery timeout to BFS loop in `crawl_domain()` in `managers/domain_crawl_manager.py` — read `CRAWL_DISCOVERY_TIMEOUT_SECONDS` from env (default 300), use `time.monotonic()` to check elapsed time at top of each iteration, break and mark `discovery_timed_out=True` + `crawl_was_capped=True` if exceeded
- [x] T008 [US1] Add enqueue step to `crawl_domain()` in `managers/domain_crawl_manager.py` — after BFS completes, build `list[UrlQueueMessage]` from discovered URLs, call `enqueue_url_messages()`, set `result.urls_enqueued` to returned count
- [x] T009 [US1] Add import of `enqueue_url_messages` from `services.queue_service` and `UrlQueueMessage` from `models.crawl_models` in `managers/domain_crawl_manager.py`
- [x] T010 [US1] Remove `time.sleep(config.delay_seconds)` from BFS loop in `crawl_domain()` in `managers/domain_crawl_manager.py` — crawl delay no longer needed at discovery level (FR-011)
- [x] T011 [US1] Update "Domain crawl completed" log entry in `crawl_domain()` in `managers/domain_crawl_manager.py` — include `urls_enqueued`, `discovery_timed_out` in `extra` dict
- [x] T012 [US1] Replace `process_single_url()` in `managers/url_processing_manager.py` — new pipeline: fetch HTML → convert to markdown → compute content hash → get stored hash → if unchanged skip → if changed call `_purge_url_data()` (from feature 011) → write new blob with content_hash metadata
- [x] T013 [US1] Add imports in `managers/url_processing_manager.py` — `delete_documents_by_url` from `services.search_indexer`, `compute_content_hash`/`get_stored_hash` from `services.content_hash_service`, `delete_markdown_blob` from `services.blob_service`
- [x] T014 [US1] Update `ProcessSingleUrl` trigger in `function_app.py` — update payload parsing to read `url` and `domain` fields (instead of `url` and `source_blob_name`), pass both to `process_single_url(url, domain)`
- [x] T015 [US1] Update `run_crawl()` return dict in `managers/domain_crawl_manager.py` — ensure `urls_enqueued` and `discovery_timed_out` are included in the per-domain result via `model_dump()`

**Checkpoint**: Crawl endpoint returns immediately after BFS + enqueue; queue workers process URLs independently

---

## Phase 3: User Story 2 — Stale Cleanup After Discovery (Priority: P2)

**Goal**: Stale cleanup runs within the crawl endpoint after BFS completes and after all URLs are enqueued.

**Independent Test**: Index 10 URLs → remove 3 from domain → re-crawl → verify 3 stale blobs + index entries deleted.

- [x] T016 [US2] Verify `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` is called after the enqueue step (not during BFS loop) — it should already be positioned correctly from the refactor in T006/T008 but confirm ordering: BFS → enqueue → stale cleanup → return
- [x] T017 [US2] Ensure `cleanup_stale_blobs()` is skipped when `discovery_timed_out` is True in `managers/domain_crawl_manager.py` — the existing `crawl_was_capped` guard already covers max URL cap; add timeout-triggered capping to the same guard
- [x] T018 [US2] Update crawl response to include `pages_deleted_stale` and `index_documents_deleted` in `managers/domain_crawl_manager.py` per contract in `specs/012-crawl-queue-fanout/contracts/crawl-response.md`

**Checkpoint**: Stale content is cleaned within the crawl endpoint response cycle

---

## Phase 4: User Story 3 — Queue Worker Parallel Processing (Priority: P3)

**Goal**: Queue workers process URLs in parallel, controlled by `host.json` settings. Idempotent via hash check.

**Independent Test**: Enqueue 50 URLs → verify parallel processing via overlapping log timestamps.

- [x] T019 [US3] Review `host.json` queue trigger settings — verify `batchSize` and `maxDequeueCount` are set for reasonable parallel throughput (suggest `batchSize: 4` for moderate parallelism, `maxDequeueCount: 5` for retries)
- [x] T020 [US3] Add structured logging in `process_single_url()` in `managers/url_processing_manager.py` — log URL, domain, processing outcome (new/changed/unchanged/error), content hash, processing time using `extra` dict
- [x] T021 [US3] Ensure `process_single_url()` in `managers/url_processing_manager.py` returns a result type that allows the `ProcessSingleUrl` trigger in `function_app.py` to raise on failure (so the message stays in the queue for retry) or complete silently on success/skip

**Checkpoint**: Parallel processing works with idempotent retry behavior

---

## Phase 5: Polish & Cross-Cutting Concerns

**Purpose**: Error handling, edge case hardening, configuration.

- [x] T022 [P] Add graceful error handling in enqueue step of `crawl_domain()` in `managers/domain_crawl_manager.py` — if `enqueue_url_messages()` fails for some messages, log the error, set `urls_enqueued` to the partial count, continue to stale cleanup
- [x] T023 [P] Add `CRAWL_DISCOVERY_TIMEOUT_SECONDS` to `local.settings.sample.json` with default value `300`
- [x] T024 [P] Update `CRAWL_MAX_URLS` default from `100` to `300` in `local.settings.sample.json`
- [x] T025 [P] Update `CRAWL_MAX_URLS` Bicep parameter default from `100` to `300` in `deploy/infra/main.bicep` and `deploy/infra/main.bicepparam`
- [x] T026 [P] Add `CRAWL_DISCOVERY_TIMEOUT_SECONDS` app setting to `deploy/infra/modules/functionapp.bicep` with default value `300`
- [x] T027 [P] Remove `CRAWL_DELAY_SECONDS` references from `managers/domain_crawl_manager.py` `parse_crawl_config()` — no longer used at crawl endpoint level (FR-011). Keep in `local.settings.sample.json` for documentation but mark as deprecated.
- [x] T028 [P] Update `docs/architecture.md` — update Event-Driven Data Flow Stage 1 to reflect BFS discovery + enqueue pattern instead of inline processing

---

## Dependencies

```
T001 → T002 (QueueClient must exist before enqueue function)
T003, T004 → T008 (models must exist before crawl manager uses them)
T001..T005 → T006..T015 (setup complete before US1 tasks)
T006 → T007, T008, T010, T011 (BFS refactor first, then timeout/enqueue/delay-removal/logging)
T012 → T013, T014 (url_processing_manager rewrite first, then imports and trigger update)
T006..T015 → T016..T018 (US1 complete before stale cleanup verification)
T012..T014 → T019..T021 (queue worker complete before parallel tuning)
T006..T021 → T022..T028 (core features before polish)
```

### Parallel Execution Opportunities

**Within Phase 1**: T003 and T004 can run in parallel (different sections of same file, no overlap).

**Within Phase 2**: After T006, tasks T007/T008/T010/T011 can run in parallel (different parts of `crawl_domain`). T012/T013 can run in parallel with T006-T011 (different file: `url_processing_manager.py`).

**Within Phase 5**: T022–T028 can all run in parallel (different files).

## Implementation Strategy

1. **MVP (Phase 1 + Phase 2)**: Queue service + models + refactored crawl manager + replaced URL processing manager. This delivers the full fan-out pattern end-to-end.
2. **Increment 2 (Phase 3)**: Stale cleanup verification — mostly confirming existing code is positioned correctly after the refactor.
3. **Increment 3 (Phase 4 + Phase 5)**: Parallel tuning, logging polish, configuration updates, documentation.

**Total tasks**: 28
**Tasks per user story**:
- Setup: 5 (T001–T005)
- US1 (P1): 10 (T006–T015)
- US2 (P2): 3 (T016–T018)
- US3 (P3): 3 (T019–T021)
- Polish: 7 (T022–T028)

**Parallel opportunities**: T003/T004, T007/T008/T010/T011, T012–T014 ∥ T006–T011, T022–T028
