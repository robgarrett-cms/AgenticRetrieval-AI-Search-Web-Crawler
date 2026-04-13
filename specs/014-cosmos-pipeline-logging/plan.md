# Implementation Plan: Cosmos DB Pipeline Logging

**Branch**: `014-cosmos-pipeline-logging` | **Date**: 2026-04-12 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/014-cosmos-pipeline-logging/spec.md`

## Summary

Add non-blocking, guaranteed structured logging to Cosmos DB for ingestion runs and search queries. A `CosmosLogService` class enqueues log items to an in-process `queue.SimpleQueue` and returns immediately. A background daemon thread drains the queue through a three-tier write chain: Cosmos DB (primary, retried) → Blob Storage (fallback) → console/App Insights (last resort). A `run_id` UUID propagates through queue messages and blob metadata across the HTTP→Queue→Blob async pipeline. `invocation_id` and `trace_parent` from `func.Context` are captured at each trigger for App Insights cross-referencing. Infrastructure is provisioned via a new Bicep module for serverless Cosmos DB.

## Technical Context

**Language/Version**: Python 3.11+
**Primary Dependencies**: `azure-cosmos>=4.7.0` (new), `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `tenacity`
**Storage**: Azure Cosmos DB NoSQL (serverless) — `pipeline-logs` database with `ingestion-logs` and `query-logs` containers
**Testing**: `pytest` (existing), `ruff check` (existing)
**Target Platform**: Azure Functions (Flex Consumption / Consumption / Elastic Premium)
**Project Type**: Azure Functions Python v2 app (event-driven serverless)
**Performance Goals**: All logging calls return in <1ms (non-blocking `SimpleQueue.put()`); background writes complete within 30s
**Constraints**: Logging MUST never block the pipeline; logging MUST never be skipped even on failure; existing tests MUST pass without modification
**Scale/Scope**: Up to 300 URLs per crawl run; ~2-5 KB per log document; serverless pay-per-request billing

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| # | Principle | Status | Evidence |
|---|-----------|--------|----------|
| I | Event-Driven Processing | PASS | All logging calls originate from existing trigger functions in `function_app.py`. No new triggers added. Logging delegation follows the thin-entry-point pattern — function_app.py captures context and delegates to `CosmosLogService`. |
| II | Python V2 Programming Model | PASS | Uses decorator-based functions. Adding `context: func.Context` param to trigger signatures is supported in v2 model (confirmed MS docs). |
| III | Managed Identity & Secure Configuration | PASS | Cosmos DB uses `DefaultAzureCredential` + `disableLocalAuth=true`. No API keys. `COSMOS_ENDPOINT` and `COSMOS_DATABASE_NAME` stored as app settings. |
| IV | Minimal Dependencies | PASS | One new dependency: `azure-cosmos>=4.7.0`. Justified by FR-014/FR-023 (Cosmos DB data plane operations). All other deps (`threading`, `queue`, `atexit`, `dataclasses`) are stdlib. |
| V | Logging & Observability | PASS | Uses standard `logging` module with `extra` dicts. Thread-local `run_id` auto-injected into all log records. `invocation_id` and `trace_parent` stored for App Insights correlation. Belt-and-suspenders `logger.info("LOG_ENQUEUED")` on caller thread. |
| VI | SOLID Principles | PASS | SRP: `CosmosLogService` handles only logging. OCP: new log types add methods without changing `_safe_write`. DIP: managers call `CosmosLogService` methods, not Cosmos SDK directly. `function_app.py` only captures context + delegates. |
| VII | DRY | PASS | `_safe_write` is the single implementation of the three-tier fallback. Thread-local `run_id` injection eliminates the need to modify 50+ existing `logger.info()` calls. `extract_trace_context()` is a single helper for all 4 triggers. |
| VIII | Resilience & Rate-Limit Protection | PASS | Cosmos writes use `tenacity` retry (3 attempts, exponential 2-15s) for 429/408/503/network errors. Cosmos client configured with `retry_total=10, retry_throttle_total=5, retry_backoff_max=15`. |
| IX | Thread-Safety & Concurrency | PASS | `SimpleQueue` is thread-safe (lock-free on CPython). `_ensure_initialized` uses double-checked locking via `threading.Lock`. `_LogItem` stores only primitive strings (no context object refs → no memory leaks). Background thread sets Functions TLS `invocation_id` for log correlation. |
| X | Client Caching | PASS | `CosmosClient` instantiated once in `_ensure_initialized` and reused across all invocations. Background worker thread is a singleton. |

**Gate result: ALL PASS** — no violations.

## Project Structure

### Documentation (this feature)

```text
specs/014-cosmos-pipeline-logging/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output (API contracts)
└── tasks.md             # Phase 2 output (/speckit.tasks)
```

### Source Code (repository root)

```text
# Existing structure — logging additions marked with (NEW) or (MOD)
├── function_app.py                          # (MOD) Add context params, logging calls, extract_trace_context helper
├── requirements.txt                         # (MOD) Add azure-cosmos>=4.7.0
├── local.settings.sample.json               # (MOD) Add COSMOS_ENDPOINT, COSMOS_DATABASE_NAME, COSMOS_LOG_BLOB_CONTAINER
├── managers/
│   ├── domain_crawl_manager.py              # (MOD) Generate run_id, log_run_started/completed
│   ├── url_processing_manager.py            # (MOD) Accept run_id param, pass to blob write
│   └── search_indexing_manager.py           # (MOD) Accept run_id param
├── services/
│   ├── cosmos_service.py                    # (NEW) CosmosLogService — non-blocking queue + three-tier write
│   ├── blob_service.py                      # (MOD) write_log_blob(), add run_id to markdown blob metadata
│   └── log_config.py                        # (MOD) Thread-local run_id injection in StructuredExtraFilter
├── models/
│   ├── log_models.py                        # (NEW) RunSummaryLog, UrlFetchLog, UrlIndexingLog, UrlStatusLog, QueryLog
│   ├── crawl_models.py                      # (MOD) Add run_id to UrlQueueMessage
│   └── __init__.py                          # (MOD) Export new log models
└── deploy/infra/
    ├── main.bicep                           # (MOD) Add cosmosDb module, wire outputs
    └── modules/
        ├── cosmosdb.bicep                   # (NEW) Serverless Cosmos DB account + database + containers
        ├── rbac.bicep                       # (MOD) Add Cosmos native sqlRoleAssignment
        ├── functionapp.bicep                # (MOD) Add COSMOS_* app settings
        └── storage.bicep                    # (unchanged)
```

**Structure Decision**: Single project / existing Azure Functions structure. No new top-level directories.

## Complexity Tracking

No constitution violations — table not needed.
