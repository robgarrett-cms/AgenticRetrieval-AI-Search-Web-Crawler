# Research: Scheduled Ingestion via Timer Function

**Feature**: `015-ingestion-schedule` | **Date**: 2026-04-13

## Topic 1: Azure Functions Timer Trigger — Python V2 Programming Model

**Decision**: Use `@app.timer_trigger()` decorator with `%INGESTION_SCHEDULE%` binding expression to read the cron schedule from app settings.

**Rationale**: The Python V2 model supports timer triggers natively via decorators — no `function.json` needed. Binding expressions (`%SETTING_NAME%`) allow operators to change the schedule via app settings without redeployment. The `TimerRequest.past_due` property indicates missed schedules (e.g., after cold start) and should be logged for observability.

**Implementation details**:
- Decorator: `@app.timer_trigger(arg_name="mytimer", schedule="%INGESTION_SCHEDULE%")`
- NCRONTAB format (6-field): `{second} {minute} {hour} {day} {month} {day-of-week}`
- Default: `0 0 */6 * * *` (every 6 hours)
- `past_due` property: log a warning when `True`, but always proceed with execution
- Azure Functions timer infrastructure uses a blob storage lock to ensure only one instance fires the timer across scale-out

**Alternatives considered**:
| Alternative | Why Rejected |
|---|---|
| HTTP trigger + external scheduler (Logic Apps) | Adds operational dependency; timer trigger is simpler |
| Durable Functions orchestrator | Overkill for periodic fire-and-forget; timer trigger is lighter |
| Hardcoded schedule in code | Violates FR-003 (configurable via app settings) |

## Topic 2: Cosmos DB Cross-Partition Query for Concurrency Guard

**Decision**: Use parameterized `container.query_items()` with `enable_cross_partition_query=True`, indexed equality filters (`type` + `status`), and `TOP 1` to check for in-progress runs. No time-window filter needed initially.

**Rationale**: The `ingestion-logs` container (partition key `/run_id`) already indexes `/type/?` and `/status/?`. A cross-partition query with indexed filters and `TOP 1` costs ~15–30 RU — negligible for a guard that runs at most once every 6 hours (or on manual `/api/crawl` calls). The Cosmos Python SDK retries transient 429 errors internally; an additional application-level tenacity retry (3 attempts, exponential backoff) matches the existing project pattern.

**Query**:
```sql
SELECT TOP 1 c.run_id, c.domain, c.started_at
FROM c
WHERE c.type = @type AND c.status = @status
```
Parameters: `@type = "run_summary"`, `@status = "started"`

**When to add time-window filter**: If container exceeds 100K documents or monitoring shows median RU > 50 per query. Not needed for initial implementation.

**Alternatives considered**:
| Alternative | Why Rejected |
|---|---|
| In-memory flag (`threading.Lock`) | Only protects single process; Cosmos DB guard works across instances |
| Blob lease | New infrastructure; RunSummaryLog already has the data |
| Change feed | Over-engineered for a simple presence check |

## Topic 3: `trigger_type` Parameter Threading

**Decision**: Add `trigger_type: str = "manual"` parameter to `run_crawl()` and `crawl_domain()`. Pass through to `RunSummaryLog(trigger_type=...)` in `log_run_started()`.

**Rationale**: Backward compatible — existing callers (`DomainCrawl`) use the default and need zero changes. The timer function passes `trigger_type="scheduled"`. The field is written once at crawl start and never updated, so no additional Cosmos operations.

**Alternatives considered**:
| Alternative | Why Rejected |
|---|---|
| Post-hoc patch via `CosmosLogService` | Adds a second Cosmos write; writing at creation is cleaner |
| Thread-local / context variable | Fragile, doesn't survive across the async log queue |

## Topic 4: Default Schedule Fallback

**Decision**: If `INGESTION_SCHEDULE` app setting is missing or empty, use `0 0 */6 * * *` (every 6 hours) and log a warning at function startup.

**Rationale**: Azure Functions **requires** a valid NCRONTAB expression for timer triggers — if the binding expression resolves to empty, the function host will fail to start. The fallback must be applied at the app setting level (e.g., documented in `local.settings.sample.json`) rather than in code, because the binding expression is evaluated before function code runs.

**Implication**: FR-008 (fall back to default when setting is missing) must be implemented as documentation/default-value guidance + validation at function startup (log warning if the setting matches the known default). The Azure Functions runtime handles the actual cron parsing.

**Alternatives considered**:
| Alternative | Why Rejected |
|---|---|
| Code-level fallback with `os.environ.get()` | Timer trigger binding expression is resolved by the host, not by user code |
| Disable timer if setting missing | Defeats the purpose of a default |

## Topic 5: Concurrency Guard — `CosmosLogService` Method Design

**Decision**: Add a synchronous `has_active_crawl_run()` class method to `CosmosLogService` that performs a direct Cosmos DB query (bypassing the async log queue) and returns `tuple[bool, dict | None]`.

**Rationale**: The concurrency guard must be synchronous and blocking — the caller needs the answer immediately before deciding whether to proceed. This is different from all other `CosmosLogService` methods which are fire-and-forget via the async queue. The method directly accesses `cls._ingestion_container` (already initialized and cached) with tenacity retry.

**Return signature**: `(is_active: bool, active_run: dict | None)` where `active_run` contains `run_id`, `domain`, `started_at` for logging.

**Alternatives considered**:
| Alternative | Why Rejected |
|---|---|
| Queue-based check (fire-and-forget) | Guard must be synchronous; can't proceed without the answer |
| Separate Cosmos client | Violates Constitution X (client caching); reuse existing singleton |
