# Contract: Domain Crawl HTTP Trigger

**Feature**: 010-domain-depth-crawl  
**Date**: 2026-04-06  
**Type**: Azure Functions HTTP Trigger

## Endpoint

**Function Name**: `DomainCrawl`  
**Route**: `/api/crawl`  
**Method**: `POST`  
**Auth Level**: Function (function key required)

## Request

### Option A — Use settings (no body required)

```
POST /api/crawl
```

Reads `CRAWL_DOMAINS`, `CRAWL_MAX_DEPTH`, and `CRAWL_DELAY_SECONDS` from application settings. Crawls all configured domains.

### Option B — Override via request body (optional)

```json
{
  "domains": ["https://abc.gov"],
  "max_depth": 2,
  "delay_seconds": 1.0,
  "max_urls": 100
}
```

All fields are optional. If provided, they override the corresponding application settings for this crawl run only.

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `domains` | string[] | No | From `CRAWL_DOMAINS` setting | List of seed domain URLs to crawl |
| `max_depth` | int | No | From `CRAWL_MAX_DEPTH` setting | Maximum crawl depth |
| `delay_seconds` | float | No | From `CRAWL_DELAY_SECONDS` setting | Delay between requests per domain |
| `max_urls` | int | No | From `CRAWL_MAX_URLS` setting | Maximum URLs to process per domain |

## Response

### 200 OK — Crawl completed successfully

```json
{
  "status": "completed",
  "started_at": "2026-04-06T19:00:00Z",
  "completed_at": "2026-04-06T19:05:30Z",
  "results": [
    {
      "domain": "abc.gov",
      "seed_url": "https://abc.gov",
      "pages_discovered": 15,
      "pages_processed": 12,
      "pages_skipped_unchanged": 2,
      "pages_skipped_error": 1,
      "pages_deleted_stale": 3,
      "urls_skipped_out_of_scope": 8
    }
  ]
}
```

### 400 Bad Request — Invalid configuration

```json
{
  "error": "CRAWL_DOMAINS setting is missing or empty and no domains provided in request body"
}
```

Returned when no seed domains are available (neither from settings nor request body).

### 500 Internal Server Error — Unexpected failure

```json
{
  "error": "Crawl failed: [error details]"
}
```

## Behavior

1. Parse crawl configuration from request body (if present) with fallback to application settings.
2. Validate configuration (at least one domain, depth >= 0, delay >= 0).
3. For each seed domain, execute BFS crawl:
   - Fetch seed page, discover same-domain links, enforce depth limit.
   - For each discovered URL: compute content hash, compare with stored hash, skip if unchanged.
   - Store new/changed markdown with updated content hash in blob metadata.
4. After each domain's crawl completes, run stale cleanup: delete markdown blobs for URLs no longer discovered.
5. Return aggregated results for all domains.

## Queue Integration

The HTTP trigger orchestrates the crawl directly (BFS in-process). It does **not** use the `url-processing` queue for individual URLs. The existing `ProcessSingleUrl` queue trigger is retained because it serves queue-based workflows outside this feature's scope — it is not part of the FR-015 legacy removal.

## Stale Cleanup Behavior

After each domain's crawl completes, stale cleanup runs **only if** the max URL cap was not reached. When the cap terminates the BFS early, the discovered URL set is incomplete and stale cleanup is skipped to prevent accidental data loss.

## Settings

| Setting | Type | Default | Description |
|---------|------|---------|-------------|
| `CRAWL_DOMAINS` | string | (required) | JSON array of seed URLs |
| `CRAWL_MAX_DEPTH` | string | `"1"` | Default crawl depth |
| `CRAWL_DELAY_SECONDS` | string | `"1.0"` | Delay between requests |
| `CRAWL_MAX_URLS` | string | `"100"` | Max URLs per domain per crawl |
