# API Contract: CosmosLogService

**Feature**: 014-cosmos-pipeline-logging | **Date**: 2026-04-12

## Public Interface

All methods are `@classmethod` on `CosmosLogService`. All are **non-blocking** — they enqueue work and return immediately. None raise exceptions.

### `log_run_started(log: RunSummaryLog) -> None`
Enqueue a run summary document creation (upsert) for the `ingestion-logs` container.
- Called from: `managers/domain_crawl_manager.py` in `crawl_domain()` after URL discovery.
- Cosmos operation: `upsert_item`

### `log_run_completed(run_id: str, updates: dict) -> None`
Enqueue a run summary update (upsert) with final metrics and status.
- Called from: `managers/domain_crawl_manager.py` in `crawl_domain()` after crawl finishes.
- Cosmos operation: `upsert_item`

### `log_url_fetch_completed(run_id: str, url: str, fetch: UrlFetchLog) -> None`
Enqueue an update to the URL status document with the `fetch` section.
- Called from: `function_app.py` in `process_single_url_trigger()` after fetch completes.
- Cosmos operation: `upsert_item` (creates or updates)

### `log_url_indexed(run_id: str, url: str, indexing: UrlIndexingLog) -> None`
Enqueue a patch to add the `indexing` section to the URL status document.
- Called from: `function_app.py` in `markdown_to_search_index()` after indexing completes.
- Cosmos operation: `patch_item` (404 → `upsert_item` fallback)

### `log_query(log: QueryLog) -> None`
Enqueue a query log document creation (upsert) for the `query-logs` container.
- Called from: `function_app.py` in `search_query()` after query completes or fails.
- Cosmos operation: `upsert_item`
- Note: Warmup queries (`warmup`, `ping`, `health`, `test`, `healthcheck`) are excluded.

### `increment_run_counters(run_id: str, increments: dict[str, int], sets: dict[str, int] | None = None) -> None`
Atomically increment counters and optionally set fields on the run_summary document.
- Uses Cosmos `incr` patch operations (atomic, CRDT-safe for concurrent triggers).
- `increments` dict: fields to atomically increment (e.g., `{"urls_indexed": 1, "total_chunks": 5}`).
- `sets` dict: fields to overwrite (e.g., `{"search_doc_count": 252}`).
- Called from: `function_app.py` in both queue trigger and blob trigger after each URL completes.
- Falls back to upsert on 404.

## Internal Interface (not called externally)

### `_ensure_initialized() -> None`
Double-checked locking to create Cosmos client + start background worker thread. Called by every public method.

### `_safe_write(item: _LogItem) -> None`
Cosmos DB write with retry (3 attempts, exponential 2-15s). Logs errors but never raises. Runs only on background thread.

### `_drain_loop() -> None`
Background thread loop. Pulls items from queue, sets Functions TLS invocation_id, calls `_safe_write`.

### `_flush_on_exit() -> None`
`atexit` hook. Drains remaining queue items synchronously.

## Modified Endpoint Contract: `POST /api/crawl`

**Existing response** (unchanged fields):
```json
{
  "status": "completed",
  "started_at": "...",
  "completed_at": "...",
  "results": [...]
}
```

**New field added**:
```json
{
  "status": "completed",
  "started_at": "...",
  "completed_at": "...",
  "run_ids": ["<uuid-domain-1>", "<uuid-domain-2>"],
  "results": [...]
}
```

`run_ids` is a list of UUID strings, one per domain in the crawl request. Callers use these to query `ingestion-logs` for detailed per-URL status.

## Modified Endpoint Contract: `POST /api/search`

**No changes to response format.** Query logging is transparent to callers.

## Environment Variables (new)

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `COSMOS_ENDPOINT` | No | `""` | Cosmos DB account endpoint. When empty, writes are skipped. |
| `COSMOS_DATABASE_NAME` | No | `"pipeline-logs"` | Database name in Cosmos DB. |
