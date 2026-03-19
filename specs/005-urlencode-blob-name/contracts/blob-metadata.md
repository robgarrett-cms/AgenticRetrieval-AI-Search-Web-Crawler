# Contract: Blob Metadata — `source_url`

**Feature**: 005-urlencode-blob-name  
**Date**: 2026-03-19  
**Scope**: Inter-component contract between URL processing pipeline (writer) and search indexing pipeline (reader)

## Metadata Key

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `source_url` | `str` | Yes (on new blobs) | The complete, unmodified original source URL |

## Writer Contract (URL Processing Pipeline)

**Producer**: `services/blob_service.py :: write_markdown_blob()`

- MUST set `source_url` metadata on every blob upload
- MUST use the complete, unmodified URL including scheme, host, path, query, and fragment
- MUST set metadata atomically with the blob content (single `upload_blob` call)

## Reader Contract (Search Indexing Pipeline)

**Consumer**: `managers/search_indexing_manager.py :: process_markdown_to_index()`

- MUST read `source_url` from blob metadata
- MUST use the metadata value as-is (no transformation)

## Examples

| Blob Name | Metadata `source_url` |
|-----------|----------------------|
| `learn-microsoft-com-en-us-azure-search-overview.md` | `https://learn.microsoft.com/en-us/azure/search/overview` |
| `example-com-page.md` | `https://example.com/page?id=42&lang=en` |
