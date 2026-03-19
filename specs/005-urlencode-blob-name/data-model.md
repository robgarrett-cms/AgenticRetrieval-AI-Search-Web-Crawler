# Data Model: Source URL Blob Metadata

**Feature**: 005-urlencode-blob-name  
**Date**: 2026-03-19

## Entities

### Markdown Blob (modified)

The markdown blob entity gains a metadata property. No new models are needed — the change is at the Azure Blob Storage level.

| Attribute | Type | Source | Description |
|-----------|------|--------|-------------|
| blob_name | `str` | `url_to_blob_name()` | Sanitized, deterministic name (unchanged) |
| content | `str` | `convert_html_to_markdown()` | Markdown text body (unchanged) |
| content_type | `str` | Hard-coded | `text/markdown; charset=utf-8` (unchanged) |
| **metadata.source_url** | `str` | **NEW** — original URL string | The complete, unmodified source URL |

### Affected Models

No Pydantic model changes required. The `source_url` metadata is:
- **Set** by `blob_service.write_markdown_blob()` via the `metadata` parameter of `upload_blob()`
- **Read** by a new `blob_service.read_blob_metadata()` function via `BlobClient.get_blob_properties()`
- **Consumed** by `search_indexing_manager.process_markdown_to_index()` to populate the existing `source_url` field

### Data Flow

```
URL Processing Pipeline (writer):
  url_processing_manager.py
    → calls write_markdown_blob(blob_name, content, source_url)  # NEW param
      → blob_service.py upload_blob(metadata={"source_url": source_url})

Search Indexing Pipeline (reader):
  function_app.py (MarkdownToSearchIndex trigger)
    → passes blob_name to search_indexing_manager
      → calls read_blob_metadata(blob_name)  # NEW function
        → blob_service.py get_blob_properties().metadata
      → uses metadata["source_url"] directly
```

### Validation Rules

- `source_url` metadata value MUST be a non-empty string
- `source_url` metadata value MUST be a valid HTTP/HTTPS URL
- `source_url` metadata key is case-insensitive (Azure convention) but SHOULD be written as `source_url`

### State Transitions

No state machine. The metadata is write-once at blob creation time and read-only thereafter.

## Relationship to Search Index

The existing `SearchDocument.source_url` field (already in the search index schema) continues to hold the source URL. The only change is where that value comes from:

| Before | After |
|--------|-------|
| `source_file_name.removesuffix(".md")` → sanitized slug | `blob_metadata["source_url"]` → original URL |
| e.g., `learn-microsoft-com-en-us-azure-search-overview` | e.g., `https://learn.microsoft.com/en-us/azure/search/overview` |

No backward compatibility fallback — all blobs are expected to have `source_url` metadata.
