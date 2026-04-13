# Research: Cosmos DB Pipeline Logging

**Feature**: 014-cosmos-pipeline-logging | **Date**: 2026-04-12

## R-001: Cosmos DB Native RBAC for Data Plane

**Decision**: Use native `sqlRoleAssignment` resource (`Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-05-15`), NOT Azure RBAC (`Microsoft.Authorization/roleAssignments`).

**Rationale**: Cosmos DB data plane operations (create/read/upsert/patch items) require native Cosmos RBAC, not ARM-level RBAC. ARM RBAC controls management operations (create accounts, list keys) but cannot grant data access.

**Alternatives considered**:
- Azure RBAC `Microsoft.Authorization/roleAssignments` with Cosmos DB Data Contributor — does not exist as an ARM role for data plane.
- Connection strings / account keys — violates constitution principle III (Managed Identity).

**Built-in role**: `00000000-0000-0000-0000-000000000002` (Cosmos DB Built-in Data Contributor) — grants full CRUD on items, containers, and databases.

## R-002: Non-Blocking Write Architecture

**Decision**: Python `queue.SimpleQueue` + daemon thread (same pattern as stdlib `QueueHandler`/`QueueListener`).

**Rationale**: `SimpleQueue.put()` is documented as "never blocks and always succeeds" with a C implementation that is reentrant (safe in destructors). Public logging methods call `_queue.put()` and return in O(1). A single daemon thread drains the queue and executes the three-tier fallback.

**Alternatives considered**:
- `concurrent.futures.ThreadPoolExecutor.submit()` — creates unbounded threads; no sequential processing guarantee; harder to drain on shutdown.
- `asyncio` with `loop.run_in_executor` — Azure Functions Python worker uses sync invocations by default on `ThreadPoolExecutor`; mixing asyncio introduces event loop management complexity.
- Direct `threading.Thread` per log call — thread creation overhead (~1ms); no ordering guarantee; resource waste.

**Key property**: `SimpleQueue` is unbounded. At 300 URLs × ~5KB per doc = ~1.5MB max queue memory. Well within Azure Functions process limits.

## R-003: Write Strategy — Cosmos-Only with Retry

**Decision**: Cosmos DB write with tenacity retry (3 attempts, exponential 2-15s). Errors are logged but never block the pipeline.

**Rationale**: Simplified from the original three-tier fallback (Cosmos → Blob → Console) after testing showed the Blob fallback added complexity without proportional value. The non-blocking queue architecture means failed writes are logged to console via `logger.error()` and the pipeline continues unaffected. The `LOG_ENQUEUED` compact summary on the caller thread provides a synchronous safety net.

**Previous approach (deprecated)**: Three-tier fallback with Blob Storage "outbox" and console last resort. Removed because it required a separate Blob container, added the `COSMOS_LOG_BLOB_CONTAINER` configuration, and the Blob fallback itself could fail, requiring the console fallback anyway.

## R-004: Cosmos DB Serverless vs Provisioned Throughput

**Decision**: Serverless capacity mode (`EnableServerless` capability).

**Rationale**: Logging workload is intermittent — bursts during crawl runs (minutes), idle between crawls (hours/days). Serverless charges per-request (starting at ~$0.25/million RU). A single crawl of 300 URLs generates ~600 write operations × ~10 RU each = ~6,000 RU total — cost: $0.0015 per crawl. Provisioned throughput has a $24/month minimum (400 RU/s).

**Alternatives considered**:
- Provisioned 400 RU/s — $24/month baseline even when idle. Not justified for a logging workload.
- Autoscale 400-4000 RU/s — minimum $29/month. Still wasteful.

## R-005: Cosmos DB Indexing Policy Optimization

**Decision**: Custom indexing policy per container. Include only queried paths, exclude large payload paths.

**Rationale**: Default "index-all" policy indexes every property, increasing write RU cost. Log documents contain large text fields (`answer`, `references`, `activity`, `discovered_urls`, `fetch`, `indexing`) that are never queried by path — only the document itself is retrieved by `run_id` or `id`. Excluding these paths reduces write RU cost by ~30-50%.

**ingestion-logs included paths**: `/run_id/?`, `/type/?`, `/url/?`, `/current_status/?`, `/domain/?`, `/status/?`
**ingestion-logs excluded paths**: `/_etag/?`, `/discovered_urls/*`, `/fetch/*`, `/indexing/*`
**query-logs included paths**: `/timestamp/?`, `/status/?`
**query-logs excluded paths**: `/_etag/?`, `/answer/*`, `/references/*`, `/activity/*`

## R-006: Bicep Module Dependency — Avoiding Circular References

**Decision**: Split Cosmos DB provisioning into `cosmosdb.bicep` (account+db+containers) and RBAC into existing `rbac.bicep`.

**Rationale**: A single `cosmosdb.bicep` module that both outputs `cosmosEndpoint` (needed by `functionApp`) and accepts `functionAppPrincipalId` (needed for RBAC) creates a Bicep circular dependency: `cosmosDb` ↔ `functionApp`. Splitting follows the established project pattern: `storage`/`search`/`openAi` → `functionApp` → `rbac`. The `rbac.bicep` module uses `existing` keyword to reference resources by name without creating a dependency on the output.

**Deploy order**: `cosmosDb` → `functionApp` → `rbac` (linear, no cycles).

## R-007: Azure Functions `func.Context` for Distributed Tracing

**Decision**: Capture `invocation_id` and `trace_parent` from `func.Context` at each trigger entry point.

**Rationale**: Azure Functions v2 Python model provides `context.invocation_id` (unique per invocation) and `context.trace_context.trace_parent` (W3C Trace Context header). These are the native correlation IDs that Application Insights uses. Storing them in Cosmos log documents enables direct cross-referencing: "find the App Insights trace for this log entry."

**Background thread correlation**: MS docs require setting `context.thread_local_storage.invocation_id` on worker threads for logs to correlate in App Insights. The `_drain_loop` sets this before each `_safe_write` call.

## R-008: Thread-Local `run_id` Injection in Console Logs

**Decision**: Inject `run_id` into all console log output via `threading.local()` in `StructuredExtraFilter`.

**Rationale**: The existing codebase has 50+ `logger.info()` calls in managers and services. Adding `run_id` to every call would be a massive, error-prone refactor. Instead, `set_trace_context(run_id)` is called once at each trigger entry point, and the filter auto-injects `run_id` into every log record's extra dict. This is the DRY approach.

**Alternatives considered**:
- Modify every `logger.info()` call to include `run_id` in `extra` — 50+ call sites, high risk of missing one.
- Python `contextvars.ContextVar` — more modern but `StructuredExtraFilter` already uses `record.__dict__` mutation, which is thread-local compatible. No benefit from switching.

## R-009: `patch_item` 404 Fallback for Non-Blocking Queue

**Decision**: All patch operations (`log_run_completed`, `log_url_indexed`) fall back to `upsert_item` on 404.

**Rationale**: In the non-blocking queue, `log_run_started` (upsert) and `log_run_completed` (patch) are enqueued in order. `SimpleQueue` preserves FIFO order within a single producer thread, so the background `_drain_loop` processes them sequentially. However, if Tier 1 fails for the create (falls to Tier 2/3), the subsequent patch targets a nonexistent document → 404. The fallback to `upsert_item` ensures data is captured regardless.

## R-010: Circular Import Prevention

**Decision**: `log_models.py` MUST NOT import `azure.functions`. The `extract_trace_context()` helper goes in `function_app.py`.

**Rationale**: `models/__init__.py` re-exports all model modules. `function_app.py` imports from `models`. If `log_models.py` imports `azure.functions`, it creates a circular import chain: `function_app` → `models` → `log_models` → `azure.functions` (which triggers function registration). Keeping `log_models.py` limited to Pydantic + stdlib avoids this entirely.

## R-011: Memory Safety — No Context Object References in Queue

**Decision**: `_LogItem` stores only `invocation_id` as a string, not the `func.Context` object.

**Rationale**: Azure Functions context objects are scoped to a single invocation. Holding a reference in the queue would prevent GC of the entire invocation context while items wait for background processing. Storing only the string `invocation_id` (8 bytes) avoids memory leaks.

## R-012: Atomic Pipeline Progress Counters

**Decision**: Use Cosmos DB `incr` patch operation for pipeline progress counters on the `run_summary` document.

**Rationale**: Multiple queue triggers and blob triggers run concurrently and need to update shared counters (e.g., `urls_indexed`, `total_chunks`) on the same `run_summary` document. The Cosmos `incr` operation is atomic and CRDT-based — concurrent increments from different triggers are safely merged without read-modify-write races. Max 10 patch ops per request; we use at most 5.

**Completion check**: `urls_enqueued == urls_fetch_success + urls_fetch_skipped + urls_fetch_failed` AND `urls_fetch_success == urls_indexed + urls_index_failed`.

## R-013: Search Index Statistics

**Decision**: Use `SearchIndexClient.get_index_statistics()` to capture `document_count` after each indexing operation.

**Rationale**: Provides a real-time view of search index size in the run_summary. Uses the already-cached `SearchIndexClient` (principle X). Returns 0 on any error (non-blocking). Last-write-wins semantics — the final blob trigger's value is the most accurate.

## R-014: URL Normalization — Trailing Slashes and Query Parameters

**Decision**: `normalize_url` strips trailing slashes (`/foo/` → `/foo`); `url_to_blob_name` includes query parameters in the generated blob name.

**Rationale**: Without trailing slash normalization, `https://example.com/` and `https://example.com` are treated as different URLs, causing blob name collisions. Without query parameter inclusion, `?page=0` and `?page=2` produce the same blob name, causing content overwrites.
