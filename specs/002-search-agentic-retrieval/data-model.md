# Data Model: Search Agentic Retrieval Indexer

**Feature**: 002-search-agentic-retrieval  
**Date**: 2026-03-18

## Entities

### 1. MarkdownChunk

Represents a single chunk of markdown content ready for embedding and indexing.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `chunk_text` | `str` | Required, non-empty, max ~512 tokens | The markdown text content of this chunk |
| `chunk_index` | `int` | >= 0 | Position of this chunk within the source document |
| `source_url` | `str` | Required | Original URL the markdown was crawled from (extracted from blob metadata or blob name) |
| `source_file_name` | `str` | Required | Blob name of the source markdown file |
| `token_count` | `int` | > 0 | Number of tokens in the chunk (cl100k_base encoding) |

---

### 2. SearchDocument

Represents a document as it will be pushed to the Azure AI Search index.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `id` | `str` | Required, unique | Deterministic ID: base64url(SHA-256(source_url + ":" + chunk_index))[:44] |
| `page_chunk` | `str` | Required | Markdown text content |
| `page_embedding` | `list[float]` | 3072 dimensions | Vector embedding from text-embedding-3-large |
| `source_url` | `str` | Required | Original crawled URL |
| `source_file_name` | `str` | Required | Markdown blob name |
| `chunk_index` | `int` | >= 0 | Chunk position in source document |

---

### 3. IndexingResult

Top-level result for a single function invocation (one markdown file indexed).

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `source_file_name` | `str` | Required | Blob name of the markdown file that was processed |
| `total_chunks` | `int` | >= 0 | Number of chunks produced from the markdown |
| `indexed_count` | `int` | >= 0 | Number of chunks successfully pushed to the index |
| `failed_count` | `int` | >= 0 | Number of chunks that failed to index |
| `processing_time_seconds` | `float` | >= 0 | Wall-clock time for the invocation |

## Relationships

```
Markdown Blob (1) ──chunks──> (N) MarkdownChunk
MarkdownChunk (1) ──embeds──> (1) SearchDocument (with embedding vector)
SearchDocument (N) ──pushed to──> Azure AI Search Index
IndexingResult (1) ──summarizes──> all SearchDocuments for one blob
```

## State Transitions

```
Markdown Blob Created in markdown-output
    │
    ▼
Read Blob Content (markdown string)
    │
    ▼
Chunk Markdown ──> list[MarkdownChunk]
    │
    ▼ (for each chunk)
Generate Embedding ──> SearchDocument (with page_embedding)
    │
    ▼
Batch Push to Azure AI Search Index (upsert)
    │
    ▼
Aggregate into IndexingResult ──> Log summary
```
