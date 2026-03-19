# Implementation Plan: Search Agentic Retrieval Indexer

**Branch**: `002-search-agentic-retrieval` | **Date**: 2026-03-18 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/002-search-agentic-retrieval/spec.md`

## Summary

Add a second Azure Function to the existing function app that triggers when `.md` files land in the `markdown-output` container. The function chunks the markdown content, generates vector embeddings via Azure OpenAI, and pushes documents into an Azure AI Search index. A one-time setup script creates the index (with HNSW vector search + semantic config + Azure OpenAI vectorizer), a knowledge source, and a knowledge base configured for Agentic Retrieval with answer synthesis. Based on the [Azure Samples agentic retrieval quickstart](https://github.com/Azure-Samples/azure-search-python-samples/blob/main/Quickstart-Agentic-Retrieval/quickstart-agentic-retrieval.ipynb).

## Technical Context

**Language/Version**: Python 3.11  
**Primary Dependencies**: `azure-search-documents` (>=11.6.0b13 for agentic retrieval), `openai`, `tiktoken` (for token-aware chunking), plus existing deps from Feature 001  
**Storage**: Azure Blob Storage (markdown-output container as input), Azure AI Search (index as output)  
**Testing**: `pytest`  
**Target Platform**: Azure Functions v4 (same function app as Feature 001)  
**Project Type**: Serverless function (event-driven) + setup script  
**Performance Goals**: Index a markdown file within 30 seconds of upload  
**Constraints**: Embedding model token limit (8191 tokens for text-embedding-3-large), Managed Identity auth only  
**Scale/Scope**: Second function in same function app, one blob trigger on `markdown-output`, batch size = 1 file at a time

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Blob Processing | **JUSTIFIED** | Adding a second function to the same app — constitution says "single-function" but this is a natural extension of the pipeline (function 1 produces markdown, function 2 indexes it). Both are event-driven blob triggers. |
| II. Python V2 Programming Model | **PASS** | Same `function_app.py`, decorators-based, Python 3.11 |
| III. Managed Identity & Secure Config | **PASS** | DefaultAzureCredential for Azure AI Search and Azure OpenAI, env vars for service names |
| IV. Minimal Dependencies | **JUSTIFIED** | Adding `azure-search-documents`, `openai`, `tiktoken` — required for the feature (search indexing, embedding generation, token-aware chunking) |
| V. Logging & Observability | **PASS** | Structured logging for every document push |

**Gate I Violation Justification**: Constitution mandates single-trigger/single-function. This feature adds a second function in the same app because it's the natural downstream consumer of Feature 001's output. Both functions share models, services, and config. A separate function app would duplicate infrastructure. The second function maintains the same pattern: one trigger, one job.

**Gate IV Violation Justification**: `azure-search-documents` is the only SDK for Azure AI Search. `openai` is needed for embedding generation. `tiktoken` is needed to count tokens when chunking to avoid exceeding embedding model limits. All three are minimum viable additions.

## Project Structure

### Documentation (this feature)

```text
specs/002-search-agentic-retrieval/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root — extends existing structure)

```text
├── function_app.py              # Add second function: MarkdownToSearchIndex
├── requirements.txt             # Add azure-search-documents, openai, tiktoken
├── models/
│   ├── __init__.py              # Add re-exports for new models
│   ├── input_models.py          # (existing)
│   ├── output_models.py         # (existing)
│   └── search_models.py         # NEW: Pydantic models for search documents
├── services/
│   ├── __init__.py              # Add re-exports for new services
│   ├── blob_service.py          # (existing)
│   ├── url_parser.py            # (existing)
│   ├── web_crawler.py           # (existing)
│   ├── markdown_converter.py    # (existing)
│   ├── chunking_service.py      # NEW: Markdown chunking with token awareness
│   ├── embedding_service.py     # NEW: Azure OpenAI embedding generation
│   └── search_indexer.py        # NEW: Push documents to Azure AI Search index
├── scripts/
│   └── setup_search.py          # NEW: One-time setup (index + knowledge source + knowledge base)
└── tests/
    ├── test_chunking_service.py # NEW
    ├── test_embedding_service.py # NEW (mocked)
    └── test_search_indexer.py   # NEW (mocked)
```

**Structure Decision**: Extends the existing single-project layout from Feature 001. New services go in `services/`, new models in `models/`, and the one-time setup script in `scripts/`. The second function is added to the same `function_app.py` file.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Second function in same app | Downstream consumer of Feature 001 output; shares models/services/config | Separate function app would duplicate all shared infrastructure |
| Extra deps (`azure-search-documents`, `openai`, `tiktoken`) | Core feature requires search indexing, embedding generation, and token-aware chunking | No alternative — these are the official SDKs for the respective services |
