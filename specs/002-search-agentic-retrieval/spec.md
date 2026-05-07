# Feature Specification: Search Agentic Retrieval Indexer

**Feature Branch**: `002-search-agentic-retrieval`  
**Created**: 2026-03-18  
**Status**: Draft  
**Input**: User description: "Second Azure Function that takes markdown files one by one from the output container, chunks them, generates embeddings via Azure OpenAI, pushes documents into an Azure AI Search index with vector search and semantic config, then sets up knowledge source and knowledge base for Agentic Retrieval."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Index a Single Markdown File into Azure AI Search (Priority: P1)

When a markdown file lands in the `markdown-output` container (produced by the first function), a second Azure Function is triggered. It reads the markdown content, chunks it into segments, generates vector embeddings for each chunk via Azure OpenAI, and pushes the chunks as documents into an Azure AI Search index with vector search and semantic configuration.

**Why this priority**: This is the core pipeline — without indexing, no agentic retrieval is possible.

**Independent Test**: Upload a `.md` file to `markdown-output` → verify documents appear in the Azure AI Search index with correct fields (id, content chunk, embedding vector, source URL, page title).

**Acceptance Scenarios**:

1. **Given** a markdown file is created in the `markdown-output` container, **When** the Event Grid trigger fires, **Then** the system chunks the content and pushes each chunk to the AI Search index with an embedding vector.
2. **Given** a markdown file has been indexed, **When** querying the search index for content from that file, **Then** the query returns relevant results with correct source metadata.

---

### User Story 2 - Create Search Index, Knowledge Source, and Knowledge Base (Priority: P1)

A one-time setup script creates (or updates) the Azure AI Search index with the required schema (text field, vector field, semantic config), a knowledge source pointing to that index, and a knowledge base configured for agentic retrieval with answer synthesis using an Azure OpenAI GPT model.

**Why this priority**: The index, knowledge source, and knowledge base must exist before any documents can be indexed or queried.

**Independent Test**: Run the setup script → verify the index, knowledge source, and knowledge base exist in Azure AI Search with correct configurations.

**Acceptance Scenarios**:

1. **Given** the setup script is run with valid Azure AI Search and Azure OpenAI credentials, **When** it completes, **Then** an index with vector search + semantic config, a knowledge source, and a knowledge base (answer synthesis mode) all exist.
2. **Given** the setup script is run again, **When** the index/knowledge source/knowledge base already exist, **Then** they are updated without error (idempotent).

---

### User Story 3 - Query the Knowledge Base via Agentic Retrieval (Priority: P2)

After markdown files have been indexed, a user can query the knowledge base using natural language. The agentic retrieval pipeline decomposes the query into subqueries, retrieves and reranks results, and synthesizes a grounded answer with citations.

**Why this priority**: This validates the entire end-to-end pipeline — from URL crawling to indexed content to grounded answers.

**Independent Test**: After indexing at least one markdown file, run a query against the knowledge base → verify a grounded answer is returned with references to the indexed content.

**Acceptance Scenarios**:

1. **Given** documents have been indexed from crawled URLs, **When** a natural language question is asked, **Then** the knowledge base returns a synthesized answer with citations to the source documents.

---

### Edge Cases

- What happens when the markdown file is empty (zero bytes)?  
  → The function logs a warning and exits without indexing.
- What happens when the Azure AI Search index doesn't exist yet?  
  → The function logs an error; the setup script must be run first.
- What happens when the Azure OpenAI embedding service is unavailable?  
  → The function logs the error and does not push partial documents to the index.
- What happens when the same markdown file is re-uploaded (duplicate)?  
  → Existing documents for that source URL are overwritten (upsert by document ID derived from URL + chunk index).
- What happens when a markdown file is very large?  
  → The file is chunked into segments that fit within the embedding model's token limit.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST trigger automatically when a new `.md` blob is created in the `markdown-output` container via Event Grid.
- **FR-002**: System MUST read the markdown file content and chunk it into segments suitable for embedding (respecting token limits).
- **FR-003**: System MUST generate vector embeddings for each chunk using an Azure OpenAI embedding model.
- **FR-004**: System MUST push each chunk as a document to an Azure AI Search index with fields: id, page_chunk (text), embedding vector, source URL, source file name, chunk index.
- **FR-005**: System MUST use upsert semantics so re-indexing the same file overwrites previous chunks.
- **FR-006**: A setup script MUST create or update the Azure AI Search index with vector search profile (HNSW), semantic search configuration, and an Azure OpenAI vectorizer.
- **FR-007**: A setup script MUST create or update a knowledge source pointing to the search index.
- **FR-008**: A setup script MUST create or update a knowledge base configured for answer synthesis using an Azure OpenAI GPT model.
- **FR-009**: System MUST authenticate to Azure AI Search and Azure OpenAI using Managed Identity / DefaultAzureCredential.
- **FR-010**: System MUST log each document push outcome (success/failure, document count, source file).
- **FR-011**: The Knowledge Base `answerInstructions` MUST require the synthesized answer to be formatted as well-formed markdown:
  - Multiple paragraphs separated by blank lines (no single wall-of-text block); each paragraph covers one coherent idea
  - When the source content presents information as a list (bulleted, numbered, comma-separated enumerations of items, steps, features, requirements, services), the answer MUST reproduce it as a markdown bulleted list (`- ` prefix); do NOT flatten lists into prose
  - Ordered sequences (steps, phases, ranked items) MUST use a numbered list (`1. `, `2. `, ...)
  - Tabular or comparison data MUST be reproduced as a markdown table
  - `###` headings MAY be used to separate clearly distinct sub-topics in long answers, but MUST NOT be over-used
  - Inline citations MUST be placed at the end of the relevant sentence or list item, not as a separate trailing block

### Key Entities

- **Search Document**: A chunk of markdown content with its embedding vector, source URL, file name, chunk index, and unique document ID.
- **Search Index**: Azure AI Search index with text field, vector field, semantic config, and HNSW vector search profile.
- **Knowledge Source**: Points to the search index, identifies which fields contain source data.
- **Knowledge Base**: Wraps the knowledge source with an LLM model for agentic retrieval (answer synthesis mode).

## Assumptions

- The Azure AI Search service and Azure OpenAI service are pre-provisioned.
- The embedding model deployment and GPT model deployment exist in Azure OpenAI.
- Service names, deployment names, and index names are configurable via environment variables.
- The markdown files in `markdown-output` were produced by the first function (Feature 001) and contain valid markdown content.
- Chunking strategy: split markdown by headings or fixed token-size windows with overlap.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A markdown file indexed into Azure AI Search produces searchable documents within 30 seconds of upload.
- **SC-002**: Vector search queries on indexed content return relevant results with cosine similarity > 0.7 for on-topic queries.
- **SC-003**: Agentic retrieval queries return grounded answers citing the correct source documents.
- **SC-004**: The setup script is idempotent — running it multiple times produces no errors and leaves the configuration correct.
