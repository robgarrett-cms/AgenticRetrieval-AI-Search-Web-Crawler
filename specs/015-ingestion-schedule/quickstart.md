# Quickstart: Scheduled Ingestion

**Feature**: `015-ingestion-schedule` | **Date**: 2026-04-13

## Prerequisites

- Existing function app deployed with `DomainCrawl`, `ProcessSingleUrl`, `MarkdownToSearchIndex` functions
- `CRAWL_DOMAINS` app setting configured with at least one domain
- Cosmos DB provisioned with `pipeline-logs` database and `ingestion-logs` container (Feature 014)

## Configuration

Add the `INGESTION_SCHEDULE` setting to your function app configuration:

```json
{
  "INGESTION_SCHEDULE": "0 0 */6 * * *"
}
```

**Format**: 6-field NCRONTAB — `{second} {minute} {hour} {day} {month} {day-of-week}`

**Common schedules**:
| Schedule | Expression |
|----------|------------|
| Every 6 hours (default) | `0 0 */6 * * *` |
| Every hour | `0 0 * * * *` |
| Daily at midnight UTC | `0 0 0 * * *` |
| Every 30 minutes | `0 */30 * * * *` |
| Weekdays at 8 AM UTC | `0 0 8 * * 1-5` |

## How It Works

1. The `ScheduledIngestion` timer trigger fires on the configured schedule
2. It checks Cosmos DB for any in-progress crawl (`RunSummaryLog` with `status: "started"`)
3. If a crawl is already running, it skips and logs a warning
4. Otherwise, it calls `parse_crawl_config(None)` → `run_crawl(configs, trigger_type="scheduled")` — the same pipeline as `/api/crawl`
5. Downstream processing (URL fetch, markdown conversion, search indexing) happens via existing queue and blob triggers

## Verifying It Works

1. **Check function logs** — Look for `ScheduledIngestion triggered` at the expected schedule time
2. **Check Cosmos DB** — Query `ingestion-logs` for `RunSummaryLog` documents with `trigger_type: "scheduled"`
3. **Check search index** — Verify document count has updated after the scheduled run

## Concurrency Protection

- Both `ScheduledIngestion` and the manual `/api/crawl` endpoint check for active runs before starting
- If a crawl is already in progress, the new trigger skips and logs: `"Crawl already in progress — skipping"`
- If a crash leaves a stale `status: "started"` record, manually update it to `"failed"` in Cosmos DB to unblock future runs

## Changing the Schedule

Update the `INGESTION_SCHEDULE` app setting — no redeployment needed. The function runtime picks up the new schedule on the next trigger cycle.
