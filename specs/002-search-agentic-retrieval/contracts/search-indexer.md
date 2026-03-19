# Contract: Markdown-to-Search-Index Function & Setup Script

**Feature**: 002-search-agentic-retrieval  
**Date**: 2026-03-18  
**Type**: Azure Function Event Grid Trigger + Setup Script

## Function Trigger Contract

The second function (`MarkdownToSearchIndex`) is triggered by Event Grid when a `.md` blob is created in the `markdown-output` container.

### Input Contract (Blob Content)

The input blob is a UTF-8 encoded markdown file produced by the first function (Feature 001).  
The blob name encodes the source URL (e.g., `docs.python.org-3-library-functions.html.md`).

### Output Contract (Azure AI Search Documents)

For each markdown file, one or more documents are pushed to the Azure AI Search index:

| Field | Type | Description |
|-------|------|-------------|
| `id` | `Edm.String` (key) | Deterministic: base64url(SHA-256(source_url:chunk_index))[:44] |
| `page_chunk` | `Edm.String` | Markdown text of the chunk |
| `page_embedding` | `Collection(Edm.Single)` | 3072-dim vector from text-embedding-3-large |
| `source_url` | `Edm.String` | Original crawled URL |
| `source_file_name` | `Edm.String` | Blob name of the markdown file |
| `chunk_index` | `Edm.Int32` | Position of chunk in document |

### Configuration Contract (Environment Variables)

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `SEARCH_ENDPOINT` | Yes | — | Azure AI Search endpoint URL |
| `SEARCH_INDEX_NAME` | Yes | — | Name of the search index |
| `KNOWLEDGE_SOURCE_NAME` | Yes | — | Name of the knowledge source |
| `KNOWLEDGE_BASE_NAME` | Yes | — | Name of the knowledge base |
| `AOAI_ENDPOINT` | Yes | — | Azure OpenAI endpoint URL |
| `AOAI_EMBEDDING_DEPLOYMENT` | Yes | — | Embedding model deployment name |
| `AOAI_EMBEDDING_MODEL` | No | `text-embedding-3-large` | Embedding model name |
| `AOAI_GPT_DEPLOYMENT` | Yes | — | GPT model deployment name |
| `AOAI_GPT_MODEL` | No | `gpt-4o` | GPT model name |
| `CHUNK_MAX_TOKENS` | No | `512` | Max tokens per chunk |
| `CHUNK_OVERLAP_TOKENS` | No | `50` | Token overlap between chunks |

### Logging Contract

| Event | Level | Fields |
|-------|-------|--------|
| Function triggered | INFO | `source_file_name` |
| Markdown chunked | INFO | `source_file_name`, `chunk_count`, `total_tokens` |
| Embeddings generated | INFO | `chunk_count` |
| Documents pushed to index | INFO | `source_file_name`, `indexed_count` |
| Document push failed | WARNING | `source_file_name`, `failed_count`, `error_message` |
| Processing complete | INFO | `source_file_name`, `total_chunks`, `indexed_count`, `failed_count`, `processing_time_seconds` |

### Error Behavior

- **Embedding failure**: If Azure OpenAI is unavailable, the function logs an error and exits without pushing any documents (no partial index updates).
- **Search push failure**: If some documents fail to push, the function logs the failures and reports partial success.
- **Empty markdown file**: Logged as warning, function returns normally with zero chunks.

## Setup Script Contract

`scripts/setup_search.py` creates or updates:

1. **Search Index** with:
   - HNSW vector search algorithm configuration
   - Vector search profile with Azure OpenAI vectorizer
   - Semantic search configuration with `page_chunk` as content field
   
2. **Knowledge Source** pointing to the index with `id` and `source_url` as source data fields

3. **Knowledge Base** configured for:
   - Answer synthesis output mode
   - Azure OpenAI GPT model for query planning and answer generation
   - Custom answer instructions

All operations are idempotent (create_or_update).
