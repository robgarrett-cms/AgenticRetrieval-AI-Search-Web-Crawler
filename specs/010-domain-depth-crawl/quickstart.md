# Quickstart: Domain-Depth Crawl with Content Change Detection

**Feature**: 010-domain-depth-crawl  
**Date**: 2026-04-06

## Prerequisites

- Python 3.11+
- Azure Functions Core Tools v4
- Azure Storage (Azurite for local dev)
- Existing project dependencies installed (`pip install -r requirements.txt`)

## Configuration

Add these settings to `local.settings.json` (Values section):

```json
{
  "CRAWL_DOMAINS": "[\"https://abc.gov\"]",
  "CRAWL_MAX_DEPTH": "1",
  "CRAWL_DELAY_SECONDS": "1.0",
  "CRAWL_MAX_URLS": "100"
}
```

| Setting | Description |
|---------|-------------|
| `CRAWL_DOMAINS` | JSON array of seed domain URLs to crawl |
| `CRAWL_MAX_DEPTH` | How many levels deep to follow links (0 = seed page only) |
| `CRAWL_DELAY_SECONDS` | Pause between HTTP requests to respect server rate limits |
| `CRAWL_MAX_URLS` | Maximum number of URLs to process per domain (default 100) |

## Running a Crawl

### 1. Start the function app locally

```bash
func host start
```

### 2. Trigger a crawl using default settings

```bash
curl -X POST http://localhost:7071/api/crawl
```

### 3. Trigger a crawl with overrides

```bash
curl -X POST http://localhost:7071/api/crawl \
  -H "Content-Type: application/json" \
  -d '{"domains": ["https://example.com"], "max_depth": 2}'
```

### 4. Check the response

The response includes a summary per domain:

```json
{
  "status": "completed",
  "results": [
    {
      "domain": "example.com",
      "pages_discovered": 10,
      "pages_processed": 8,
      "pages_skipped_unchanged": 2,
      "pages_skipped_error": 0,
      "pages_deleted_stale": 1,
      "urls_skipped_out_of_scope": 5
    }
  ]
}
```

## Verifying Content Change Detection

1. Run a crawl: `curl -X POST http://localhost:7071/api/crawl`
2. Run the same crawl again immediately.
3. Check the response — `pages_processed` should be 0 and `pages_skipped_unchanged` should match the page count (content hasn't changed).

## Verifying Stale Cleanup

1. Run a crawl against a domain.
2. Remove a page from the target site (or change the site so a page is no longer linked).
3. Run the crawl again.
4. Check `pages_deleted_stale` in the response — should be >= 1.
5. Confirm the blob is gone from the `markdown-output` container.

## What Changed from Previous Behavior

- **Removed**: Uploading `.txt` files of URLs to the input container no longer triggers processing.
- **Removed**: The `UrlToMarkdown` blob trigger function no longer exists.
- **Added**: `POST /api/crawl` is the new entry point for all web crawling.
- **Added**: Content hash-based skip logic prevents re-processing unchanged pages.
- **Added**: Stale markdown cleanup removes blobs for pages no longer on the site.
