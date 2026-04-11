# Contract: Crawl Endpoint Response

**Feature**: 012-crawl-queue-fanout  
**Endpoint**: `POST /api/crawl`

## Response Schema

```json
{
  "status": "completed",
  "started_at": "2026-04-10T14:30:00+00:00",
  "completed_at": "2026-04-10T14:30:12+00:00",
  "results": [
    {
      "domain": "example.com",
      "seed_url": "https://example.com",
      "pages_discovered": 42,
      "urls_enqueued": 42,
      "urls_skipped_non_html": 85,
      "urls_filtered_depth": 150,
      "pages_skipped_error": 3,
      "pages_deleted_stale": 3,
      "index_documents_deleted": 15,
      "discovery_timed_out": false,
      "crawl_was_capped": false
    }
  ]
}
```

## Field Contract

| Field | Type | Description |
|-------|------|-------------|
| `status` | string | Always `"completed"` on success |
| `started_at` | ISO 8601 datetime | When the crawl started |
| `completed_at` | ISO 8601 datetime | When the crawl endpoint finished (not when queue workers finish) |
| `results` | array | One entry per seed domain |
| `results[].domain` | string | Domain name |
| `results[].seed_url` | string | Original seed URL |
| `results[].pages_discovered` | int | Total URLs found during BFS |
| `results[].urls_enqueued` | int | URLs sent to the processing queue |
| `results[].urls_skipped_non_html` | int | URLs filtered out due to non-HTML file extension (.pdf, .mp3, .aspx, etc.) |
| `results[].urls_filtered_depth` | int | URLs excluded by path depth filter |
| `results[].pages_skipped_error` | int | URLs that failed to fetch during BFS discovery |
| `results[].pages_deleted_stale` | int | Stale blobs removed |
| `results[].index_documents_deleted` | int | Search index docs removed during stale cleanup |
| `results[].discovery_timed_out` | bool | Whether BFS was stopped by timeout |
| `results[].crawl_was_capped` | bool | Whether max URL limit or timeout was reached |

## Behavioral Notes

- `completed_at` reflects when the **crawl endpoint** returns, not when all queue workers finish processing. URL processing happens asynchronously after the response.
- `pages_processed`, `pages_skipped_unchanged`, `pages_skipped_error` are no longer in the crawl response — these metrics are tracked in individual queue worker logs.
- When `crawl_was_capped` or `discovery_timed_out` is `true`, `pages_deleted_stale` will be 0 (stale cleanup skipped).
