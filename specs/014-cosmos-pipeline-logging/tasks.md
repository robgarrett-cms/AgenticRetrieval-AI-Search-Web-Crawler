# Tasks: Cosmos DB Pipeline Logging

**Input**: Design documents from `/specs/014-cosmos-pipeline-logging/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

## Format: `[ID] [P?] [Story?] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to

---

## Phase 1: Setup

**Purpose**: New dependency and config file updates

- [x] T001 Add `azure-cosmos>=4.7.0` to requirements.txt
- [x] T002 [P] Add `COSMOS_ENDPOINT`, `COSMOS_DATABASE_NAME`, and `COSMOS_LOG_BLOB_CONTAINER` entries to local.settings.sample.json

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Data models, Cosmos service, and logging infrastructure that ALL user stories depend on

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [x] T003 Create Pydantic log models in models/log_models.py
- [x] T004 Update models/__init__.py to export new log models from models/log_models.py
- [x] T005 Add `run_id: str = ""` field to `UrlQueueMessage` in models/crawl_models.py (FR-004)
- [x] T006 Create `CosmosLogService` class in services/cosmos_service.py
- [x] T007 Add `write_log_blob(container_name: str, blob_name: str, content: str)` function to services/blob_service.py for Tier 2 blob fallback (FR-015).
- [x] T008 Update services/log_config.py — add `threading.local()` storage for `run_id`
- [x] T009 Add `extract_trace_context(context)` helper function to function_app.py

**Checkpoint**: Foundation ready — `CosmosLogService`, log models, trace helpers, and thread-local injection all exist

---

## Phase 3: User Story 6 — Infrastructure Provisioning (Priority: P2, but must deploy first)

**Goal**: Provision Cosmos DB account, database, containers, RBAC, and Blob fallback container via Bicep

**Independent Test**: Run `deploy.ps1` against a resource group. Verify Cosmos DB account, containers, RBAC, Function App settings, and Blob container exist.

- [x] T010 [US6] Create deploy/infra/modules/cosmosdb.bicep
- [x] T011 [US6] Update deploy/infra/main.bicep
- [x] T012 [P] [US6] Update deploy/infra/modules/rbac.bicep
- [x] T013 [P] [US6] Update deploy/infra/modules/functionapp.bicep
- [x] T014 [P] [US6] Update deploy/infra/modules/storage.bicep

**Checkpoint**: `az bicep build --file deploy/infra/main.bicep` compiles clean. Deployment creates all resources.

---

## Phase 4: User Story 1 — Trace a Crawl Run End-to-End (Priority: P1) 🎯 MVP

**Goal**: Generate `run_id` per domain, log run summaries and per-URL fetch/indexing status to Cosmos DB

**Independent Test**: POST `/api/crawl`, query `ingestion-logs` by `run_id`, verify run_summary + url_status documents

### Implementation

- [x] T015 [US1] Update managers/domain_crawl_manager.py — run_crawl
- [x] T016 [US1] Update managers/domain_crawl_manager.py — crawl_domain
- [x] T017 [US1] Update managers/url_processing_manager.py
- [x] T018 [US1] Update services/blob_service.py write_markdown_blob
- [x] T019 [US1] Update function_app.py process_single_url_trigger
- [x] T020 [US1] Update function_app.py markdown_to_search_index
- [x] T021 [US1] Update managers/search_indexing_manager.py
- [x] T022 [US1] Update function_app.py domain_crawl

**Checkpoint**: Crawl run produces `run_summary` + `url_status` docs in `ingestion-logs` container, correlatable by `run_id`

---

## Phase 5: User Story 2 — Trace a Query Request (Priority: P1)

**Goal**: Log every search query (question, answer, references, activity, timing) to `query-logs`

**Independent Test**: POST `/api/search`, query `query-logs`, verify document with full payload

- [x] T023 [US2] Update function_app.py search_query

**Checkpoint**: Every search query (success or failure) produces a `query-logs` document

---

## Phase 6: User Story 3 — Non-Blocking Logging (Priority: P1)

**Goal**: Verify all logging calls are non-blocking

**Independent Test**: Call `log_run_started()` 1000 times, verify average <1ms per call

> Architecture satisfied by T006. One validation task.

- [ ] T027 [US3] Validate non-blocking: write a manual or scripted test that calls `CosmosLogService.log_run_started()` 1000 times in a loop, measures wall-clock time, and asserts average < 1ms per call (SC-003).

**Checkpoint**: Non-blocking guarantee verified

---

## Phase 7: User Story 4 — Guaranteed Log Delivery (Priority: P1)

**Goal**: Verify three-tier fallback and belt-and-suspenders pattern

**Independent Test**: Mock Cosmos 503 → verify blob fallback; mock both fail → verify console output

> Architecture satisfied by T006 + T007. One validation task.

- [ ] T028 [US4] Validate three-tier fallback: (a) set `COSMOS_ENDPOINT` to invalid URL, trigger a crawl, verify JSON blobs appear in `pipeline-logs` Blob container (Tier 2); (b) also make Blob Storage unreachable, verify full JSON payloads appear in console output via `logger.error` (Tier 3); (c) verify `LOG_ENQUEUED` compact records appear in console for every log call (SC-004).

**Checkpoint**: Three-tier guarantee verified — zero data loss under Cosmos + Blob failure

---

## Phase 8: User Story 5 — Distributed Trace Correlation (Priority: P2)

**Goal**: `invocation_id` and `trace_parent` populated in all log docs; `run_id` auto-injected in console logs

**Independent Test**: Query `url_status` by `run_id`, verify `fetch.invocation_id` ≠ `indexing.invocation_id`; check console logs include `run_id`

> Architecture satisfied by T003, T008, T009, T019, T020, T022, T023. One validation task.

- [ ] T029 [US5] Validate distributed trace correlation: trigger a crawl of ≥2 URLs; (a) query `ingestion-logs` by `run_id` — verify `run_summary` has non-empty `invocation_id` and `trace_parent`; (b) for each `url_status`, verify `fetch.invocation_id` ≠ `indexing.invocation_id` (different Function invocations) but both share the same `run_id`; (c) inspect console logs — verify every line from managers/services includes `run_id` automatically (SC-005).

**Checkpoint**: All 3 correlation dimensions verified in Cosmos docs and console logs

---

## Phase 9: Polish & Cross-Cutting Concerns

**Purpose**: Final validation and cleanup

- [x] T024 [P] Run `ruff check .` and fix any lint errors in new/modified files
- [x] T025 [P] Run `pytest` and verify all existing tests pass with no modifications (SC-006)
- [x] T026 Run quickstart.md validation — verify local dev workflow with and without Cosmos endpoint configured (FR-033)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: No dependencies — start immediately
- **Phase 2 (Foundational)**: Depends on Phase 1 — BLOCKS all user stories
- **Phase 3 (US6 - Infra)**: Can run in parallel with Phase 2 (Bicep files are independent of Python code)
- **Phase 4 (US1 - Crawl Logging)**: Depends on Phase 2 completion
- **Phase 5 (US2 - Query Logging)**: Depends on Phase 2 completion; can run in parallel with Phase 4
- **Phase 6-8 (US3/4/5)**: Validation only — satisfied by implementation in Phases 2-5
- **Phase 9 (Polish)**: Depends on all previous phases

### Within Phase 2 (Foundational)

- T003 (log models) before T004 (exports) and T006 (cosmos service)
- T005 (crawl_models run_id) independent of T003
- T006 (cosmos service) depends on T003 (models) and T007 (blob fallback)
- T007 (write_log_blob) independent of T003
- T008 (log_config) independent of T003-T007
- T009 (extract_trace_context) independent of T003-T008

### Within Phase 4 (US1 - Crawl Logging)

- T015/T016 (domain_crawl_manager) before T022 (function_app domain_crawl)
- T017 (url_processing_manager) and T018 (blob_service metadata) before T019 (function_app queue trigger)
- T021 (search_indexing_manager) before T020 (function_app blob trigger)
- T019 and T020 can run in parallel (different trigger functions)

### Parallel Opportunities per Phase

**Phase 2**: T003 + T005 + T007 + T008 + T009 can all start in parallel (different files)
**Phase 3**: T010 first, then T011, then T012 + T013 + T014 in parallel (different Bicep files)
**Phase 4**: T015/T016 + T017/T018 + T021 in parallel (different manager/service files); T019 + T020 in parallel after their deps

---

## Summary

| Metric | Count |
|--------|-------|
| Total tasks | 29 |
| Tasks per story | US1: 8, US2: 1, US3: 1, US4: 1, US5: 1, US6: 5 |
| Foundational tasks | 7 |
| Setup tasks | 2 |
| Polish tasks | 3 |
| Parallel opportunities | 15 tasks marked [P] or independently executable |
| New files created | 3 (cosmosdb.bicep, log_models.py, cosmos_service.py) |
| Files modified | 13 |
| MVP scope | Phase 1 + Phase 2 + Phase 4 (US1) = 17 tasks |
