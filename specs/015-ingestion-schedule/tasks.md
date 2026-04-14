# Tasks: Scheduled Ingestion via Timer Function

**Input**: Design documents from `/specs/015-ingestion-schedule/`
**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, quickstart.md

**Tests**: Not requested in the feature specification — test tasks omitted.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2)
- Include exact file paths in descriptions

## Phase 1: Setup (Configuration)

**Purpose**: Add the new application setting required by the timer trigger

- [X] T001 Add `INGESTION_SCHEDULE` setting with default value `0 0 */6 * * *` to local.settings.sample.json

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Data model extension and concurrency guard service method that MUST be complete before user story implementation

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T002 [P] Add `trigger_type: str = "manual"` and `schedule_expression: str = ""` fields to `RunSummaryLog` model in models/log_models.py
- [X] T003 [P] Add `has_active_crawl_run()` synchronous class method to `CosmosLogService` in services/cosmos_service.py — query `ingestion-logs` container for `type = "run_summary" AND status = "started"` using parameterized cross-partition query with `TOP 1`, tenacity retry (3 attempts, exponential backoff), fail-open on Cosmos outage or missing config
- [X] T004 Add `trigger_type: str = "manual"` and `schedule_expression: str = ""` parameters to both `crawl_domain()` and `run_crawl()` in managers/domain_crawl_manager.py — `crawl_domain()` passes values to `RunSummaryLog(trigger_type=trigger_type, schedule_expression=schedule_expression)` in the `log_run_started()` call; `run_crawl()` passes both through to `crawl_domain()`

**Checkpoint**: Foundation ready — `RunSummaryLog` has `trigger_type` and `schedule_expression`, `has_active_crawl_run()` is available, `run_crawl`/`crawl_domain` accept both new params. User story implementation can now begin.

---

## Phase 3: User Story 1 — Automated Scheduled Re-Crawl and Re-Index (Priority: P1) 🎯 MVP

**Goal**: Timer trigger fires on schedule, checks concurrency guard, calls existing crawl pipeline

**Independent Test**: Configure `INGESTION_SCHEDULE` to a near-future time, verify crawl executes and produces blobs + search index docs + Cosmos pipeline logs identical to a manual `/api/crawl` call

### Implementation for User Story 1

- [X] T005 [US1] Add `ScheduledIngestion` timer-triggered function to function_app.py — use `@app.function_name("ScheduledIngestion")` and `@app.timer_trigger(arg_name="mytimer", schedule="%INGESTION_SCHEDULE%")`, log `past_due` warning if `mytimer.past_due`, read `INGESTION_SCHEDULE` from `os.environ` for the `schedule_expression` value, call `CosmosLogService.has_active_crawl_run()` to check concurrency guard, if active run found log warning with `run_id`/`domain` and return early, otherwise call `parse_crawl_config(None)` then `run_crawl(configs, trigger_type="scheduled", schedule_expression=schedule_expr)`, wrap in try/except with structured error logging
- [X] T006 [US1] Add concurrency guard call to existing `DomainCrawl` function in function_app.py — before the `run_crawl()` call, invoke `CosmosLogService.has_active_crawl_run()` and return HTTP 409 with `run_id`/`domain` of active run if guard triggers, preserving existing behavior when no active run is found

**Checkpoint**: Timer trigger fires on schedule, reuses existing crawl pipeline, concurrency guard protects all four trigger combinations (timer↔timer, timer↔manual, manual↔timer, manual↔manual). User Story 1 is fully functional.

---

## Phase 4: User Story 2 — Schedule Run Observability (Priority: P2)

**Goal**: Operators can distinguish scheduled vs. manual runs in Cosmos DB pipeline logs

**Independent Test**: Trigger a scheduled run, query Cosmos DB `ingestion-logs` for `RunSummaryLog` documents, verify `trigger_type: "scheduled"` and `schedule_expression` are present

### Implementation for User Story 2

- [X] T007 [US2] Verify `trigger_type` and `schedule_expression` fields appear in Cosmos DB documents by running a manual crawl via `/api/crawl` and confirming the `RunSummaryLog` document contains `trigger_type: "manual"` and `schedule_expression: ""`, then triggering a scheduled run and confirming `trigger_type: "scheduled"` and `schedule_expression` matches the configured cron — this is a manual verification step against the changes from T002–T005

**Checkpoint**: All scheduled runs include `trigger_type: "scheduled"` and the cron expression in Cosmos DB logs. Operators can query by `trigger_type` to distinguish run sources.

---

## Phase 5: Polish & Cross-Cutting Concerns

**Purpose**: Documentation and validation

- [X] T008 [P] Update docs/local-development-and-deployment.md with `INGESTION_SCHEDULE` setting documentation — describe format (6-field NCRONTAB), common examples, and default value
- [X] T009 [P] Update docs/azure-deployment.md to include `INGESTION_SCHEDULE` in the list of required app settings for deployed function apps
- [X] T010 Run quickstart.md validation — follow specs/015-ingestion-schedule/quickstart.md end-to-end to confirm the scheduled ingestion feature works as documented

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Phase 1 — BLOCKS all user stories
  - T002, T003 can run in parallel (different files)
  - T004 depends on T002 (uses `trigger_type` and `schedule_expression` on `RunSummaryLog`)
- **User Story 1 (Phase 3)**: Depends on Phase 2 completion
  - T005 depends on T003 (uses `has_active_crawl_run`) and T004 (uses `run_crawl(trigger_type=..., schedule_expression=...)`)
  - T006 depends on T003 (uses `has_active_crawl_run`)
  - T005 and T006 can run in parallel (different functions in same file, no cross-dependency)
- **User Story 2 (Phase 4)**: Depends on T005 (needs scheduled run to verify)
- **Polish (Phase 5)**: Depends on all user stories being complete
  - T008, T009 can run in parallel (different files)

### Parallel Opportunities

```
Phase 2 (parallel group 1):
  T002 (models/log_models.py) ║ T003 (services/cosmos_service.py)

Phase 2 (sequential after group 1):
  T004 (domain_crawl_manager.py — crawl_domain + run_crawl)

Phase 3 (parallel group 2 — after Phase 2):
  T005 (function_app.py — ScheduledIngestion) ║ T006 (function_app.py — DomainCrawl guard)

Phase 5 (parallel group 3):
  T008 (docs/local-development-and-deployment.md) ║ T009 (docs/azure-deployment.md)
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001)
2. Complete Phase 2: Foundational (T002–T004)
3. Complete Phase 3: User Story 1 (T005–T006)
4. **STOP and VALIDATE**: Verify timer fires, concurrency guard works, crawl pipeline produces expected output
5. Deploy if ready — scheduled ingestion is operational

### Incremental Delivery

1. Setup + Foundational → Foundation ready
2. Add User Story 1 → Test independently → Deploy (MVP — scheduled crawls work)
3. Add User Story 2 → Verify observability → Deploy (operators can distinguish trigger types)
4. Polish → Documentation complete → Final deploy
