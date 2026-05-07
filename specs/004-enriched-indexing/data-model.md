# Data Model: Enriched Indexing

**Feature**: 004-enriched-indexing  
**Date**: 2026-03-18

> **Update (perf/singleton-clients-and-warmup, 2026-05-05)**: The `summary_embedding` field was **removed** from `SearchDocument`, `DocumentEnrichment`, and the index schema. The Knowledge Source declares only text `search_fields`; the document-level summary embedding was identical across every chunk in a doc, double-counted vector match cost on every query, and contributed no recall. The `summary` text field (and its semantic-config + scoring-profile entries) is retained.

## Updated Entities

### SearchDocument (updated)

| Field | Type | New? | Description |
|-------|------|------|-------------|
| `id` | `str` | existing | Deterministic document ID |
| `page_chunk` | `str` | existing | Markdown text of the chunk |
| `page_embedding` | `list[float]` | existing | 3072-dim vector for the chunk |
| `summary` | `str` | **NEW** | GPT-generated summary of the full document |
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

## Processing Flow

```
Markdown Content
    │
    ▼
Chunk Markdown → list[MarkdownChunk]                       (local CPU; fast)
    │
    ▼
  ╔═════════════════════════════════╗
  ║ Run concurrently (ThreadPoolExecutor, 2 workers): ║
  ║   - Generate Summary + Keywords (GPT call)        ║
  ║   - Generate Chunk Embeddings (parallel 16-batch) ║
  ╚═════════════════════════════════╝
    │
    ▼
Build SearchDocuments (each chunk + summary + keywords + per-chunk embedding)
    │
    ▼
Push to Index (cached SearchClient.merge_or_upload_documents, 100/batch)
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
Before (003):  page_embedding → hnsw_profile (3072-dim)

After (004 original):
  page_embedding    → hnsw_profile (3072-dim)
  summary_embedding → hnsw_profile (3072-dim)  ← shares same profile

After (perf/singleton-clients-and-warmup):
  page_embedding → hnsw_profile (3072-dim)     ← only chunk-level vector retained
```
