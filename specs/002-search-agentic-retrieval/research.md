# Research: Search Agentic Retrieval Indexer

**Feature**: 002-search-agentic-retrieval  
**Date**: 2026-03-18

## 1. Azure AI Search SDK for Agentic Retrieval

**Decision**: Use `azure-search-documents` >= 11.6.0b13

**Rationale**: The agentic retrieval API (knowledge sources, knowledge bases, `KnowledgeBaseRetrievalClient`) was introduced in the preview SDK. The quickstart notebook uses `SearchIndexClient` for index/knowledge source/knowledge base management and `KnowledgeBaseRetrievalClient` for retrieval queries. These classes are only available in the beta SDK.

**Key classes used**:
- `SearchIndexClient.create_or_update_index()` — index with vector search + semantic config
- `SearchIndexClient.create_or_update_knowledge_source()` — knowledge source pointing to index
- `SearchIndexClient.create_or_update_knowledge_base()` — knowledge base with LLM model config
- `KnowledgeBaseRetrievalClient.retrieve()` — agentic retrieval with answer synthesis
- `SearchIndexingBufferedSender` — batch document upload/upsert

**Alternatives considered**:
- REST API directly: More code, no type safety, harder to maintain
- Azure SDK stable release: Doesn't include agentic retrieval APIs yet

## 2. Embedding Generation

**Decision**: Use `openai` SDK with Azure OpenAI endpoint and `text-embedding-3-large` model

**Rationale**: The quickstart notebook uses Azure OpenAI for both embeddings and GPT. The `openai` Python SDK supports Azure endpoints natively via `AzureOpenAI` client with `DefaultAzureCredential`. `text-embedding-3-large` produces 3072-dimensional vectors, which matches the index schema in the quickstart.

**Alternatives considered**:
- `azure-ai-inference` SDK: Newer but less mature for embeddings
- Calling the REST API directly: Unnecessary when the SDK handles it
- `text-embedding-ada-002`: Older model, 1536 dimensions, lower quality

## 3. Markdown Chunking Strategy

**Decision**: Split markdown by headings (H1/H2/H3), with fallback to token-window chunking (max 512 tokens per chunk, 50-token overlap)

**Rationale**: Markdown files from Feature 001 preserve heading structure. Splitting by headings keeps semantically coherent sections together, which improves retrieval quality. For sections that exceed the token limit, fall back to sliding-window chunking. Use `tiktoken` (cl100k_base encoding) to count tokens accurately for the embedding model.

**Alternatives considered**:
- Fixed character-length splitting: Ignores semantic boundaries, breaks mid-sentence
- Sentence-level splitting: Too fine-grained, produces too many small documents
- Semantic Kernel TextChunker (as in C# reference): Not available in Python; tiktoken + regex splitting achieves the same result

## 4. Search Index Schema

**Decision**: Follow the quickstart notebook schema with adaptations for web content

**Rationale**: The quickstart uses `id`, `page_chunk`, `page_embedding_text_3_large`, and `page_number`. We adapt this to: `id` (hash of source_url + chunk_index), `page_chunk` (markdown text), `page_embedding` (3072-dim vector), `source_url`, `source_file_name`, and `chunk_index`. This preserves source traceability.

**Fields**:
| Field | Type | Purpose |
|-------|------|---------|
| `id` | `Edm.String` (key) | SHA-256 hash of `source_url + chunk_index` |
| `page_chunk` | `Edm.String` | Markdown text content of the chunk |
| `page_embedding` | `Collection(Edm.Single)` | 3072-dim embedding vector |
| `source_url` | `Edm.String` (filterable) | Original URL the content was crawled from |
| `source_file_name` | `Edm.String` (filterable) | Blob name of the markdown file |
| `chunk_index` | `Edm.Int32` (sortable) | Position of chunk within the document |

## 5. Document ID Strategy

**Decision**: SHA-256 hash of `source_url + ":" + chunk_index` truncated to 44 characters (base64url)

**Rationale**: Deterministic IDs enable upsert semantics — re-indexing the same file overwrites previous chunks. Using the source URL + chunk index ensures uniqueness across files while being deterministic for the same content.

**Alternatives considered**:
- GUID per chunk: Not deterministic, can't upsert — leads to duplicates on re-index
- Source URL only: Would only allow one document per URL, not per chunk
- Sequential integer: Not stable across re-indexing

## 6. Knowledge Base Configuration

**Decision**: Answer synthesis mode with Azure OpenAI GPT model, following the quickstart pattern

**Rationale**: The quickstart configures `KnowledgeRetrievalOutputMode.ANSWER_SYNTHESIS` with a GPT model. This provides grounded answers with citations — exactly what the user wants for agentic retrieval. The knowledge source maps `id` and `source_url` as `source_data_fields` for citation traceability.

## 7. Setup Script vs. Function Integration

**Decision**: Separate `scripts/setup_search.py` for one-time index/knowledge source/knowledge base creation, NOT in the function itself

**Rationale**: Creating/updating the index schema, knowledge source, and knowledge base is a one-time (or rare) operation. Putting it in the function would add unnecessary latency and complexity to every invocation. The function assumes the index exists and only pushes documents. The setup script is run manually or in a CI/CD pipeline.
