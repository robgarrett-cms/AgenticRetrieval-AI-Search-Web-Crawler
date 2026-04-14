# Feature Specification: Scheduled Ingestion via Timer Function

**Feature Branch**: `015-ingestion-schedule`  
**Created**: 2026-04-13  
**Status**: Draft  
**Input**: User description: "Add support for ingestion schedule via a http timer function that will update the storage and search index accordingly"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Automated Scheduled Re-Crawl and Re-Index (Priority: P1)

An administrator configures a recurring ingestion schedule so that all configured domains are automatically re-crawled and the search index is updated with fresh content on a regular cadence — without manual intervention. The timer function executes the **exact same call chain** as the existing `DomainCrawl` HTTP endpoint (`/api/crawl`):

1. `parse_crawl_config(None)` reads domain configuration from environment settings (`CRAWL_DOMAINS`, `CRAWL_MAX_DEPTH`, `CRAWL_MAX_URLS`)
2. `run_crawl(configs)` iterates over each domain, generating a `run_id` per domain
3. `crawl_domain()` performs BFS link discovery, enqueues URLs via `enqueue_url_messages()`, runs stale blob cleanup, and logs to Cosmos DB via `CosmosLogService.log_run_started()` / `log_run_completed()`
4. Downstream `ProcessSingleUrl` queue triggers handle URL fetch/convert/hash-check/store, logging via `CosmosLogService.log_url_fetch_completed()`
5. Downstream `MarkdownToSearchIndex` blob triggers handle chunking/enrichment/embedding/push to search index, logging via `CosmosLogService.log_url_indexed()` / `increment_run_counters()`

No new pipeline logic, logging, or indexing code is created — the timer function is a thin scheduling wrapper around existing infrastructure.

**Why this priority**: This is the core value of the feature — eliminating the need for operators to manually invoke the `/api/crawl` endpoint to keep content fresh. Without this, the search index goes stale and users receive outdated answers.

**Independent Test**: Can be fully tested by configuring a schedule expression and verifying that the crawl pipeline executes at the expected time, producing the same blobs, search index documents, and Cosmos DB pipeline logs as a manual `/api/crawl` call.

**Acceptance Scenarios**:

1. **Given** a valid schedule expression is configured, **When** the scheduled time arrives, **Then** the system calls `parse_crawl_config(None)` and `run_crawl()` — the same functions used by the existing `DomainCrawl` endpoint.
2. **Given** a scheduled crawl has been triggered, **When** the crawl completes and new or changed content is found, **Then** the markdown blobs are updated in storage and the search index reflects the latest content (via the existing `ProcessSingleUrl` and `MarkdownToSearchIndex` triggers).
3. **Given** a scheduled crawl runs, **When** no content has changed since the last crawl, **Then** unchanged URLs are skipped via the existing content hash check in `ProcessSingleUrl` and the search index remains unchanged.

---

### User Story 2 - Schedule Run Observability (Priority: P2)

An operator can distinguish scheduled runs from manual `/api/crawl` runs in the existing Cosmos DB pipeline logs. Since `run_crawl()` and `crawl_domain()` already log full run summaries, per-URL fetch status, and per-URL indexing status via `CosmosLogService`, this story only adds a `trigger_type` field to differentiate "scheduled" from "manual" invocations.

**Why this priority**: Observability is critical for operators to trust that the automated schedule is working correctly. The existing logging already captures everything — this story only adds the minimal metadata to tell *how* the run was initiated.

**Independent Test**: Can be tested by triggering a scheduled run and verifying that the `RunSummaryLog` entries in Cosmos DB include a `trigger_type` field set to "scheduled" and the schedule expression.

**Acceptance Scenarios**:

1. **Given** a scheduled crawl completes, **When** an operator queries the pipeline logs, **Then** the `RunSummaryLog` document includes `trigger_type: "scheduled"` and the cron expression that initiated it.
2. **Given** a scheduled crawl fails, **When** the operator reviews logs, **Then** the failure reason and partial progress are recorded by the existing `CosmosLogService.log_run_completed()` — identical to manual crawl failures.

---

### Edge Cases

- What happens when the schedule expression is invalid or missing? The system falls back to every 6 hours (`0 0 */6 * * *`) and logs a warning.
- What happens when the function app is scaled to zero (cold start) at schedule time? The timer trigger must still fire and wake the app.
- What happens if a scheduled crawl overlaps with a manually triggered crawl via the existing `/api/crawl` endpoint (or vice versa, or two manual calls)? The concurrency guard covers all four combinations (timer↔timer, timer↔manual, manual↔timer, manual↔manual) — the second invocation skips and logs a warning.
- What happens if the function app crashes mid-crawl, leaving a `RunSummaryLog` with `status: "started"`? All subsequent triggers are blocked. The operator must investigate the failed run and manually update the stale record’s status to `"failed"` (or delete it) in Cosmos DB before new crawls can proceed.
- What happens when the configured domains list is empty at schedule time? The system should log a warning and complete the run as a no-op without errors.
- What happens if blob storage or the search service is temporarily unavailable during a scheduled run? The system should use existing retry/resilience patterns and log the failure for the operator.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST provide a timer-triggered function that executes on a configurable cron schedule and calls `parse_crawl_config(None)` followed by `run_crawl(configs)` — the identical call chain used by the existing `DomainCrawl` HTTP endpoint.
- **FR-002**: System MUST NOT duplicate any crawl, indexing, storage, or logging logic — the timer function is a thin wrapper that delegates entirely to existing managers (`domain_crawl_manager.parse_crawl_config`, `domain_crawl_manager.run_crawl`) and relies on existing triggers (`ProcessSingleUrl`, `MarkdownToSearchIndex`) for downstream processing.
- **FR-003**: System MUST read the schedule expression from the `INGESTION_SCHEDULE` application setting so that operators can change the frequency without redeploying the function app.
- **FR-004**: System MUST read domain configuration from the existing `CRAWL_DOMAINS`, `CRAWL_MAX_DEPTH`, and `CRAWL_MAX_URLS` settings — no new configuration for domain selection.
- **FR-005**: Run IDs are already generated per-domain inside `run_crawl()` — the timer function MUST NOT generate its own duplicate run IDs.
- **FR-006**: System MUST add a `trigger_type` field ("scheduled" or "manual") and a `schedule_expression` field (the cron string that initiated the run, or empty for manual) to the existing `RunSummaryLog` model. To flow these values from the entry point, `run_crawl()` and `crawl_domain()` MUST accept new `trigger_type` (default: `"manual"`) and `schedule_expression` (default: `""`) parameters. The timer trigger passes `"scheduled"` and the active cron expression; the existing `DomainCrawl` endpoint uses the defaults — no change to `DomainCrawl` call site required.
- **FR-007**: System MUST handle concurrent execution attempts gracefully — both the timer trigger and the existing `DomainCrawl` endpoint (`/api/crawl`) MUST query the existing `RunSummaryLog` collection in Cosmos DB for any document with `status: "started"` before launching a crawl. If an in-progress run is found, the new trigger MUST skip execution and log a warning (including the active run’s `run_id` and `domain`). This covers all four trigger combinations (timer↔timer, timer↔manual, manual↔timer, manual↔manual) using the same logging data already written by `CosmosLogService.log_run_started()` and `log_run_completed()`.
- **FR-008**: The `INGESTION_SCHEDULE` application setting MUST default to `0 0 */6 * * *` (every 6 hours) in `local.settings.sample.json` and deployment scripts. Because the Azure Functions host resolves timer binding expressions before user code runs, the fallback cannot be implemented in runtime code — it is enforced via configuration defaults and documentation. The timer function SHOULD log a warning at execution time if the resolved schedule matches the known default, indicating the operator has not customized the schedule.

### Key Entities

- **Ingestion Schedule**: A single application configuration setting (cron expression) that determines when automated crawls run. No new data model — it is a string stored in app settings.
- **RunSummaryLog (extended)**: The existing `RunSummaryLog` model in `models/log_models.py` gains two new optional fields: `trigger_type` ("scheduled" or "manual", default `"manual"`) and `schedule_expression` (the cron string that initiated the run, default `""`). Values are passed through `run_crawl(trigger_type=..., schedule_expression=...)` → `crawl_domain(trigger_type=..., schedule_expression=...)` → `CosmosLogService.log_run_started(RunSummaryLog(trigger_type=..., schedule_expression=...))`. All other fields are already present and populated by the existing `crawl_domain()` pipeline.
- **Crawl Concurrency Guard**: Not a new data structure — uses the existing `RunSummaryLog` documents in Cosmos DB. A crawl is considered in-progress when a document exists with `type: "run_summary"` and `status: "started"` (written by `CosmosLogService.log_run_started()`, updated to `"completed"` by `log_run_completed()`). Both the timer trigger and `DomainCrawl` query for this condition before calling `run_crawl()`. Covers all four trigger combinations.

## Clarifications

### Session 2026-04-13

- Q: Should the concurrency guard protect all trigger combinations (timer↔timer, timer↔manual, manual↔timer, manual↔manual) or only timer-initiated overlaps? → A: All four combinations — both the timer trigger and `DomainCrawl` check/set the same guard.
- Q: Should the concurrency guard be process-local (in-memory flag) or distributed? → A: Check the existing `RunSummaryLog` in Cosmos DB — query for documents with `status: "started"` (no `completed_at`). Reuses existing logging infrastructure; no new lease or flag mechanism.
- Q: How should stale "started" records (from a crash mid-crawl) be handled? → A: Manual resolution only. The operator must investigate why the previous run failed, then manually update or delete the stale record in Cosmos DB before new runs can proceed.
- Q: What should the default schedule frequency be when `INGESTION_SCHEDULE` is missing? → A: Every 6 hours (`0 0 */6 * * *`).
- Q: How does `trigger_type` flow from the entry point into `RunSummaryLog`? → A: Add `trigger_type` (default `"manual"`) and `schedule_expression` (default `""`) parameters to `run_crawl()` and `crawl_domain()`. The timer trigger passes `"scheduled"` and the active cron expression; the existing `DomainCrawl` endpoint uses the defaults. Backward compatible.

## Assumptions

- The existing call chain is stable and complete: `parse_crawl_config()` → `run_crawl()` → `crawl_domain()` → `enqueue_url_messages()` → `ProcessSingleUrl` queue trigger → `MarkdownToSearchIndex` blob trigger. No modifications required to any of these functions for scheduled runs.
- The existing `CosmosLogService` logging (run summaries, per-URL fetch logs, per-URL indexing logs, run counter increments, search doc count tracking) is fully operational via Feature 014 and requires only the addition of `trigger_type` and `schedule_expression` fields to `RunSummaryLog`.
- The `run_crawl()` and `crawl_domain()` function signatures gain `trigger_type` and `schedule_expression` parameters with defaults (`"manual"` and `""` respectively), making the change backward compatible — existing callers (including `DomainCrawl`) do not need modification.
- The existing `DomainCrawl` HTTP endpoint (`/api/crawl`) continues to serve as the manual on-demand trigger — this feature only adds an automated timer alongside it.
- The schedule expression follows standard NCRONTAB format (used by Azure Functions timer triggers) with six fields: `{second} {minute} {hour} {day} {month} {day-of-week}`.
- The concurrency guard query (`SELECT ... WHERE type = "run_summary" AND status = "started"`) is a cross-partition query on the `ingestion-logs` container (partition key `/run_id`). Both `/type/?` and `/status/?` are indexed, so query cost is low despite being cross-partition.
- If a process crashes mid-crawl leaving a stale "started" record, all subsequent triggers will be blocked until the operator manually investigates and resolves the stale record (by updating its status to "failed" or deleting it in Cosmos DB). This is intentional — the operator must determine why the previous run did not complete before allowing new runs.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Configured domains are automatically re-crawled and the search index is updated within 5 minutes of the scheduled time, without manual intervention.
- **SC-002**: Operators can change the ingestion frequency by updating a single configuration setting — no code changes or redeployment required.
- **SC-003**: 100% of scheduled runs (successful or failed) are recorded in the pipeline logging system with trigger type and schedule metadata.
- **SC-004**: No duplicate crawl runs occur when a scheduled trigger overlaps with a manual `/api/crawl` call — the system correctly detects and skips the redundant execution.
- **SC-005**: Content freshness improves — the search index reflects website changes within one schedule cycle (e.g., within 6 hours using the default schedule) without operator action.
