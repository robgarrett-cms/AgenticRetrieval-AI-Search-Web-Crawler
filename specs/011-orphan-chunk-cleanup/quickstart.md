# Quickstart: Orphaned Search Index Chunk Cleanup

**Feature**: 011-orphan-chunk-cleanup  
**Date**: 2026-04-10

## What Changed

This feature adds a **delete-first** strategy to the crawl pipeline. When a URL's content changes, the system deletes all old search index entries and the old blob **before** reprocessing. When a stale URL is cleaned up, its index entries are also deleted alongside the blob.

## Configuration

**No new configuration required.** The feature uses existing application settings:
- `SEARCH_ENDPOINT` — Azure AI Search endpoint (already configured)
- `SEARCH_INDEX_NAME` — Index name (already configured)

## How It Works

### Content Change (automatic)
1. Crawl detects content change via hash mismatch
2. **NEW**: System deletes all index entries for that URL
3. **NEW**: System deletes the old blob
4. System stores new blob (triggers indexing pipeline as before)
5. Result: index contains only current chunks — zero orphans

### Stale URL Removal (automatic)
1. Crawl completes without discovering a previously indexed URL
2. **NEW**: System deletes all index entries for that URL
3. System deletes the blob (existing behavior)
4. Result: no search results reference the removed URL

## Verification

After a crawl that includes content changes or stale removals, check the logs for entries like:

```
Index documents deleted | source_url=https://example.com/page | deleted_count=6 | failed_count=0
```

To verify the index is clean, query Azure AI Search for a specific URL:
```
POST /indexes/{index-name}/docs/search
{
  "search": "*",
  "filter": "source_url eq 'https://example.com/page'",
  "select": "id,chunk_index",
  "count": true
}
```

The `@odata.count` should match the number of chunks produced by the current content.

## Impact

- **No changes to function_app.py** — triggers are unchanged
- **No new dependencies** — uses existing `azure-search-documents` SDK
- **No index schema changes** — existing `source_url` filterable field is sufficient
- **Brief search gap** — for a changed URL, there's a window (typically seconds) between deletion and re-indexing where the URL has no search results. This is acceptable per spec.
