# Quickstart: Crawl Queue Fan-Out Refactor

**Feature**: 012-crawl-queue-fanout  
**Date**: 2026-04-10

## What Changed

The `/api/crawl` endpoint no longer processes URLs inline. It now:
1. **Discovers** URLs via BFS (fast — HTML fetch for link extraction only)
2. **Enqueues** each URL to the `url-processing` queue
3. **Cleans up** stale URLs (blob + index deletion)
4. **Returns immediately** with discovery stats

URL processing (fetch → convert → hash check → delete-if-changed → store blob) now happens in **parallel queue workers** via the `ProcessSingleUrl` trigger.

## Configuration

### Existing settings (unchanged)
- `CRAWL_DOMAINS` — JSON array of seed domains
- `CRAWL_MAX_DEPTH` — BFS depth limit and URL path depth filter (default: 2)
- `CRAWL_MAX_URLS` — Max URLs per domain (default: 300)
- `URL_QUEUE_NAME` — Queue name (default: `url-processing`)

### New setting
- `CRAWL_DISCOVERY_TIMEOUT_SECONDS` — Max time for BFS discovery per domain (default: 300s). If exceeded, discovery stops, enqueues what was found, and skips stale cleanup.

### URL Filtering
During BFS discovery, URLs are filtered in two layers:
- **Extension filter**: URLs with non-HTML extensions (.pdf, .mp3, .mp4, .aspx, .docx, .jpg, .zip, .css, .js, etc.) are excluded before being added to the BFS queue
- **Path depth filter**: URLs whose path depth exceeds `CRAWL_MAX_DEPTH` are excluded (e.g., with depth 2, `/a/b` is allowed but `/a/b/c` is not)
- **Content-Type safety net**: During queue worker fetch, URLs that respond with a non-`text/html` Content-Type are skipped

### Concurrency tuning (host.json)
Queue worker parallelism is controlled by `host.json`. Current settings:
```json
{
  "extensions": {
    "queues": {
      "batchSize": 4,
      "maxDequeueCount": 5
    }
  }
}
```

- `batchSize: 4` — process 4 URLs concurrently per worker instance. Increase for higher throughput but watch for OpenAI rate limits during indexing.
- `maxDequeueCount: 5` — retry failed messages 5 times before moving to the poison queue (`url-processing-poison`).

## How It Works

### Triggering a crawl
```bash
curl -X POST https://<func-app>.azurewebsites.net/api/crawl?code=<key>
```

### Response (new format)
```json
{
  "status": "completed",
  "started_at": "2026-04-10T14:30:00+00:00",
  "completed_at": "2026-04-10T14:30:12+00:00",
  "results": [{
    "domain": "example.com",
    "pages_discovered": 42,
    "urls_enqueued": 42,
    "pages_deleted_stale": 3,
    "discovery_timed_out": false
  }]
}
```

The response returns **immediately** after discovery + enqueue + stale cleanup. URL processing happens asynchronously in the background.

### Monitoring processing progress
Check the queue length to see how many URLs are still pending:
```bash
az storage queue show --name url-processing --account-name <storage> --query "approximateMessageCount"
```

Check function logs for per-URL processing outcome:
```
ProcessSingleUrl complete | url=https://example.com/page1 | output_blob_name=example-com_page1.md
```

## Impact

- **Faster endpoint**: `/api/crawl` returns in seconds instead of minutes
- **Parallel processing**: Multiple URLs processed concurrently by queue workers
- **Same data quality**: Content hash check, delete-first strategy, and indexing pipeline all preserved
- **New file**: `services/queue_service.py` — queue enqueue function
- **Modified**: `domain_crawl_manager.py` (discovery only), `url_processing_manager.py` (full pipeline), `crawl_models.py` (new fields)
- **No infra changes**: Queue and trigger already exist
