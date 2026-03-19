# Quickstart: Source URL Blob Metadata

**Feature**: 005-urlencode-blob-name  
**Date**: 2026-03-19

## What This Feature Does

Adds a `source_url` metadata property to markdown blobs written by the URL→Markdown pipeline. The search indexing pipeline reads this metadata to get the original source URL instead of deriving it from the blob name.

## Changes at a Glance

| File | Change |
|------|--------|
| `services/blob_service.py` | `write_markdown_blob` gains `source_url` param → sets blob metadata; new `read_blob_metadata` function |
| `managers/url_processing_manager.py` | Passes `source_url` string to `write_markdown_blob` |
| `managers/search_indexing_manager.py` | Reads `source_url` from blob metadata via `read_blob_metadata`; falls back to name-based derivation |
| `function_app.py` | No change (blob name already passed to indexing manager) |

## How to Verify

1. **Upload a URL file** to the input container with a URL like `https://learn.microsoft.com/en-us/azure/search/overview`
2. **Check the output blob** in the output container — it should have metadata key `source_url` with the original URL
3. **Check the search index** — the `source_url` field should contain `https://learn.microsoft.com/en-us/azure/search/overview` (not the sanitized blob name)

## Backward Compatibility

No backward compatibility with pre-existing blobs is required. All blobs are expected to have `source_url` metadata after this feature is deployed.
