# Implementation Plan: Scheduled Ingestion via Timer Function

**Branch**: `015-ingestion-schedule` | **Date**: 2026-04-13 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/015-ingestion-schedule/spec.md`

## Summary

Add an Azure Functions timer trigger that automatically re-crawls all configured domains on a configurable schedule (default: every 6 hours) and updates blob storage + search index via the existing pipeline. The timer function is a thin wrapper that calls `parse_crawl_config(None)` → `run_crawl(configs, trigger_type="scheduled", schedule_expression=...)` — the identical call chain used by the existing `DomainCrawl` HTTP endpoint. A Cosmos DB-based concurrency guard (querying `RunSummaryLog` for `status: "started"`) prevents overlapping runs from any trigger source. Two new fields (`trigger_type` and `schedule_expression`) are added to `RunSummaryLog` for observability.

## Technical Context

**Language/Version**: Python 3.11+
**Primary Dependencies**: `azure-functions` (timer trigger decorator), existing deps (`azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`, `azure-cosmos`, `azure-identity`, `pydantic`, `tenacity`)
**Storage**: Azure Cosmos DB (`ingestion-logs` container — existing), Azure Blob Storage (`markdown-output` — existing), Azure AI Search (existing index)
**Testing**: pytest (existing test infrastructure)
**Target Platform**: Azure Functions v4 (Python V2 programming model)
**Project Type**: Serverless function (extension of existing function app)
**Performance Goals**: Timer fires within 5 minutes of scheduled time (Azure Functions SLA); concurrency guard query < 100ms (indexed cross-partition query on serverless Cosmos DB)
**Constraints**: Cross-partition query cost must be low (indexed `/type/?` + `/status/?` confirmed); no new packages added to `requirements.txt`
**Scale/Scope**: Single new function + 2 new fields on existing model + 1 new method on existing service + concurrency guard integrated into existing `DomainCrawl`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| # | Principle | Compliance | Notes |
|---|-----------|------------|-------|
| I | Event-Driven Processing | PASS | Timer trigger is an Azure Functions event trigger. Function is a thin entry point delegating to `domain_crawl_manager`. |
| II | Python V2 Programming Model | PASS | Uses decorator-based `@app.timer_trigger()` in `function_app.py`. |
| III | Managed Identity & Secure Configuration | PASS | Schedule expression read from app settings (`INGESTION_SCHEDULE`). Cosmos DB accessed via existing `DefaultAzureCredential`. No new secrets. |
| IV | Minimal Dependencies | PASS | No new packages. Timer trigger is built into `azure-functions` SDK. |
| V | Logging & Observability | PASS | Uses existing structured logging (`logging` + `extra` dicts). Adds `trigger_type` and `schedule_expression` to existing `RunSummaryLog` for schedule observability. |
| VI | SOLID Principles | PASS | Timer function delegates to manager. Concurrency guard method added to `CosmosLogService` (single responsibility — query existing data). No modification to existing service interfaces. |
| VII | DRY | PASS | Timer function reuses `parse_crawl_config()` and `run_crawl()` with zero duplication. Concurrency guard is shared between timer and `DomainCrawl`. |
| VIII | Resilience & Rate-Limit Protection | PASS | Concurrency guard prevents overlapping runs. Downstream pipeline already has retry/backoff. Guard query uses tenacity retry. |
| IX | Thread-Safety & Concurrency | PASS | Concurrency guard is Cosmos DB-based (distributed), not in-memory. No new module-level mutable state. |
| X | Client Caching | PASS | Cosmos client is already cached at module-level in `CosmosLogService`. No new SDK clients created. |

**GATE RESULT: PASS** — All 10 principles satisfied. No violations.

## Project Structure

### Documentation (this feature)

```text
specs/015-ingestion-schedule/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output (empty — no new external interfaces)
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py              # ADD: ScheduledIngestion timer trigger (~25 lines)
│                                # MODIFY: DomainCrawl to call concurrency guard before run_crawl()
├── managers/
│   └── domain_crawl_manager.py  # MODIFY: run_crawl() and crawl_domain() gain trigger_type + schedule_expression params
├── services/
│   └── cosmos_service.py        # ADD: has_active_crawl_run() class method on CosmosLogService
├── models/
│   └── log_models.py            # MODIFY: RunSummaryLog gains trigger_type and schedule_expression fields
├── local.settings.sample.json   # ADD: INGESTION_SCHEDULE setting
└── host.json                    # No changes needed
```

**Structure Decision**: All changes are additions or backward-compatible modifications to existing files. No new files, modules, or directories.

## Complexity Tracking

No constitution violations — table not needed.

## Post-Design Constitution Re-Check

*All 10 principles re-verified after Phase 1 design. No violations.*

| # | Principle | Status | Notes |
|---|-----------|--------|-------|
| I | Event-Driven Processing | PASS | Timer trigger delegates to manager; `has_active_crawl_run()` is a guard query, not business logic |
| II | Python V2 Programming Model | PASS | `@app.timer_trigger()` decorator |
| III | Managed Identity & Secure Config | PASS | `INGESTION_SCHEDULE` in app settings; Cosmos via existing credential |
| IV | Minimal Dependencies | PASS | Zero new packages |
| V | Logging & Observability | PASS | `trigger_type` on RunSummaryLog; `past_due` logged; guard skip logged |
| VI | SOLID Principles | PASS | Guard method on CosmosLogService (querying existing data); timer delegates to manager |
| VII | DRY | PASS | Reuses parse_crawl_config + run_crawl; guard shared across triggers |
| VIII | Resilience | PASS | Guard query retried with tenacity; fail-open on Cosmos outage |
| IX | Thread-Safety | PASS | Existing cached Cosmos client (thread-safe per SDK); no new mutable state |
| X | Client Caching | PASS | Reuses CosmosLogService._ingestion_container singleton |

## Post-Ship: Constitution Amendments Required

| Amendment | Type | Change |
|-----------|------|--------|
| F1 | PATCH | Add "Timer Trigger" to Technology Stack → Triggers list |
| F2 | PATCH | Update Project Structure → function_app.py comment from "4 functions" to "5 functions"; add `ScheduledIngestion (timer trigger)` |
