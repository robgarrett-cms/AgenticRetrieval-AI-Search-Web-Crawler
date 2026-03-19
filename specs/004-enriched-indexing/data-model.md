# Data Model: Enriched Indexing

**Feature**: 004-enriched-indexing  
**Date**: 2026-03-18

## Updated Entities

### SearchDocument (updated)

| Field | Type | New? | Description |
|-------|------|------|-------------|
| `id` | `str` | existing | Deterministic document ID |
| `page_chunk` | `str` | existing | Markdown text of the chunk |
| `page_embedding` | `list[float]` | existing | 3072-dim vector for the chunk |
| `summary` | `str` | **NEW** | GPT-generated summary of the full document |
| `summary_embedding` | `list[float]` | **NEW** | 3072-dim vector for the summary |
| `keywords` | `list[str]` | **NEW** | Extracted keyphrases |
| `source_url` | `str` | existing | Original crawled URL |
| `source_file_name` | `str` | existing | Markdown blob name |
| `chunk_index` | `int` | existing | Chunk position in document |

### DocumentEnrichment (new)

Intermediate result from the enrichment service, passed to the document builder.

| Field | Type | Description |
|-------|------|-------------|
| `summary` | `str` | GPT-generated summary of the full markdown |
| `keywords` | `list[str]` | Extracted keyphrases |
| `summary_embedding` | `list[float]` | 3072-dim vector for the summary |

## Processing Flow

```
Markdown Content
    │
    ▼
Generate Summary + Extract Keywords (single GPT call)
    │
    ▼
Generate Summary Embedding (embedding API call)
    │
    ▼
Chunk Markdown → list[MarkdownChunk]
    │
    ▼
Generate Chunk Embeddings (embedding API call for all chunks)
    │
    ▼
Build SearchDocuments (each chunk + summary + summary_embedding + keywords)
    │
    ▼
Push to Index
```

## Index Schema Changes

### Semantic Configuration

```
Before:
  content_fields: [page_chunk]
  keyword_fields: (none)

After:
  content_fields: [summary, page_chunk]
  keyword_fields: [keywords]
```

### Scoring Profile

```
name: boost_summary
text_weights:
  summary: 5
  page_chunk: 2
```

### Vector Search

```
Before:
  page_embedding → hnsw_profile (3072-dim)

After:
  page_embedding → hnsw_profile (3072-dim)
  summary_embedding → hnsw_profile (3072-dim)  ← shares same profile
```
