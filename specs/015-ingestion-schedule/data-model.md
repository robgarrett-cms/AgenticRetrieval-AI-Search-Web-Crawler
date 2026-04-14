# Data Model: Scheduled Ingestion via Timer Function

**Feature**: `015-ingestion-schedule` | **Date**: 2026-04-13

## Overview

This feature adds **two new fields** to an existing model and **one new method** to an existing service. No new models, containers, or data structures are introduced.

## Entity Changes

### 1. RunSummaryLog (MODIFY — `models/log_models.py`)

**Existing model** — currently defined at line ~42 of `models/log_models.py`.

**New field**:

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `trigger_type` | `str` | `"manual"` | How the crawl was initiated: `"scheduled"` (timer trigger) or `"manual"` (`/api/crawl` endpoint) |
| `schedule_expression` | `str` | `""` | The cron expression that initiated the run (e.g., `"0 0 */6 * * *"`). Empty for manual runs. |

**Change**: Add two lines to the existing `RunSummaryLog` Pydantic model:
```python
trigger_type: str = "manual"
schedule_expression: str = ""
```

**Impact**: Backward compatible. Existing documents in Cosmos DB that lack these fields will use the defaults (`"manual"` and `""`). The `log_run_started()` call in `crawl_domain()` will include these fields automatically once `RunSummaryLog` is instantiated with them.

**Cosmos DB impact**: No indexing policy change needed. The `trigger_type` field is informational and not queried by the concurrency guard (which uses `type` + `status`). If future queries need to filter by `trigger_type`, add `/trigger_type/?` to the `ingestion-logs` container's included paths.

### 2. No New Models

No new Pydantic models, dataclasses, or data structures are introduced. The timer function's only "data" is the cron expression string read from app settings at binding time.

## Function Signature Changes

### `run_crawl()` (MODIFY — `managers/domain_crawl_manager.py`)

**Current**:
```python
def run_crawl(configs: list[CrawlConfig], invocation_id: str = "", trace_parent: str = "") -> dict:
```

**New**:
```python
def run_crawl(configs: list[CrawlConfig], invocation_id: str = "", trace_parent: str = "", trigger_type: str = "manual", schedule_expression: str = "") -> dict:
```

**Change**: Add `trigger_type` and `schedule_expression` parameters with defaults. Pass through to `crawl_domain()`.

### `crawl_domain()` (MODIFY — `managers/domain_crawl_manager.py`)

**Current**:
```python
def crawl_domain(config: CrawlConfig, run_id: str = "", invocation_id: str = "", trace_parent: str = "") -> DomainCrawlResult:
```

**New**:
```python
def crawl_domain(config: CrawlConfig, run_id: str = "", invocation_id: str = "", trace_parent: str = "", trigger_type: str = "manual", schedule_expression: str = "") -> DomainCrawlResult:
```

**Change**: Add `trigger_type` and `schedule_expression` parameters with defaults. Pass to `RunSummaryLog(trigger_type=trigger_type, schedule_expression=schedule_expression)` in the `log_run_started()` call.

## Service Changes

### `CosmosLogService.has_active_crawl_run()` (ADD — `services/cosmos_service.py`)

**New class method** on the existing `CosmosLogService` singleton:

```python
@classmethod
def has_active_crawl_run(cls) -> tuple[bool, dict | None]:
    """Synchronous check for in-progress crawl runs in Cosmos DB.
    
    Returns (True, {run_id, domain, started_at}) if an active run exists,
    or (False, None) if no run is in progress.
    
    Queries the ingestion-logs container with:
      SELECT TOP 1 c.run_id, c.domain, c.started_at
      FROM c WHERE c.type = @type AND c.status = @status
    
    Cross-partition query on indexed fields. Cost: ~15-30 RU.
    Uses tenacity retry (3 attempts, exponential backoff).
    """
```

**Design notes**:
- Synchronous and blocking (unlike all other `CosmosLogService` methods which are async/fire-and-forget via the internal queue)
- Directly accesses `cls._ingestion_container` (already initialized and cached — Constitution X compliant)
- If Cosmos is not configured (`COSMOS_ENDPOINT` empty), returns `(False, None)` — allows crawl to proceed without guard
- If query fails after retries, returns `(False, None)` and logs a warning — fail-open to avoid blocking all crawls on Cosmos outage

## Configuration Changes

### `local.settings.sample.json` (MODIFY)

**New setting**:

| Setting | Default | Description |
|---------|---------|-------------|
| `INGESTION_SCHEDULE` | `0 0 */6 * * *` | NCRONTAB cron expression for the timer trigger. 6-field format: `{second} {minute} {hour} {day} {month} {day-of-week}` |

## State Transitions

### RunSummaryLog `status` lifecycle (unchanged)

```
[started] ---(crawl completes)---> [completed]
[started] ---(crash/timeout)----> [started] (stale — requires manual resolution)
```

No new states are introduced. The `trigger_type` field is write-once at creation and immutable.

## Relationships

```
Timer Trigger / DomainCrawl
  │
  ├── has_active_crawl_run()  ──→  Cosmos DB: ingestion-logs (query)
  │
  └── run_crawl(trigger_type=..., schedule_expression=...)
        └── crawl_domain(trigger_type=..., schedule_expression=...)
              └── log_run_started(RunSummaryLog(trigger_type=..., schedule_expression=...))  ──→  Cosmos DB: ingestion-logs (upsert)
```
