# AgenticRetrieval-AI-Search-Web-Crawler

Three Azure Functions (Python 3.11, V2 programming model) forming an end-to-end pipeline:

1. **UrlToMarkdown** — Triggered when a `.txt` file with URLs is uploaded. Fetches each URL, converts HTML to markdown, stores `.md` files in the output container.
2. **MarkdownToSearchIndex** — Triggered when `.md` files land in the output container. Chunks the markdown, generates vector embeddings via Azure OpenAI, and pushes documents into an Azure AI Search index configured for **Agentic Retrieval**.
3. **SearchQuery** — HTTP POST endpoint (`/api/search`) that accepts a question and returns a grounded answer with citations via Agentic Retrieval.

## Features

- **Event Grid blob triggers** — automatic processing on file upload
- **HTTP query endpoint** — `POST /api/search` for natural language Q&A over indexed content
- **Multi-URL support** — one URL per line, processes all independently
- **HTML → Markdown** — strips boilerplate (scripts, nav, footer) and converts to clean markdown
- **Markdown → AI Search** — token-aware chunking with vector embeddings (text-embedding-3-large)
- **Agentic Retrieval** — knowledge source + knowledge base for LLM-powered Q&A with citations
- **Partial failure tolerance** — unreachable URLs are logged, remaining URLs still processed
- **Pydantic models** — structured, validated input/output
- **VS Code F5 debugging** — launch config included

## Quick Start

1. **Prerequisites**: Python 3.11, [Azure Functions Core Tools v4](https://learn.microsoft.com/en-us/azure/azure-functions/functions-run-local), Azure Storage Account with `url-input` and `markdown-output` containers, Azure AI Search service, Azure OpenAI service

2. **Setup**:
   ```bash
   python -m venv .venv
   .venv\Scripts\activate        # Windows
   pip install -r requirements.txt
   cp local.settings.sample.json local.settings.json
   # Edit local.settings.json with your service endpoints
   ```

3. **Run locally**:
   ```bash
   func host start
   ```

4. **Debug in VS Code**: Press **F5** to attach the debugger.

5. **Test the pipeline**: Upload a `.txt` file with URLs → markdown files are created → search resources are auto-created if missing → documents are indexed into AI Search.

6. **Query the index**:
   ```bash
   curl -X POST http://localhost:7071/api/search \
     -H "Content-Type: application/json" \
     -d '{"question": "What does this content cover?"}'
   ```

## Project Structure

```
├── function_app.py              # Three Azure Functions (UrlToMarkdown + MarkdownToSearchIndex + SearchQuery)
├── host.json                    # Functions host configuration
├── requirements.txt             # Pinned Python dependencies
├── local.settings.sample.json   # Template for local config
├── managers/                    # Orchestration layer (one manager per workflow)
│   ├── url_processing_manager.py    # URL→Markdown workflow
│   ├── search_indexing_manager.py   # Markdown→Search Index workflow
│   └── search_query_manager.py      # Agentic Retrieval query workflow
├── models/                      # Pydantic input/output models
│   ├── input_models.py          # URL parsing models
│   ├── output_models.py         # Processing result models
│   └── search_models.py         # Search document & indexing models
├── services/                    # Atomic operations (one responsibility per service)
│   ├── blob_service.py          # Blob read/write
│   ├── url_parser.py            # Text file → URL list
│   ├── web_crawler.py           # HTTP fetch with size/timeout guards
│   ├── markdown_converter.py    # HTML → Markdown conversion
│   ├── chunking_service.py      # Markdown chunking (heading + token-window)
│   ├── embedding_service.py     # Azure OpenAI embedding generation
│   ├── search_indexer.py        # Push documents to Azure AI Search
│   └── search_setup.py          # Auto-create index/knowledge source/knowledge base
└── .vscode/                     # VS Code debug & task config
```

## Configuration

| Environment Variable | Required | Default | Description |
|---------------------|----------|---------|-------------|
| `STORAGE_ACCOUNT_NAME` | Yes | — | Azure Storage account |
| `INPUT_CONTAINER_NAME` | Yes | — | Input container for `.txt` files |
| `OUTPUT_CONTAINER_NAME` | Yes | — | Output container for `.md` files |
| `URL_FETCH_TIMEOUT_SECONDS` | No | `30` | HTTP timeout per URL |
| `MAX_CONTENT_SIZE_BYTES` | No | `5242880` | Max page size (5 MB) |
| `USER_AGENT` | No | `AgenticRetrieval-WebCrawler/1.0` | HTTP User-Agent header |
| `SEARCH_ENDPOINT` | Yes | — | Azure AI Search endpoint |
| `SEARCH_INDEX_NAME` | Yes | — | Search index name |
| `KNOWLEDGE_SOURCE_NAME` | Yes | — | Knowledge source name |
| `KNOWLEDGE_BASE_NAME` | Yes | — | Knowledge base name |
| `AOAI_ENDPOINT` | Yes | — | Azure OpenAI endpoint |
| `AOAI_EMBEDDING_DEPLOYMENT` | Yes | — | Embedding model deployment |
| `AOAI_GPT_DEPLOYMENT` | Yes | — | GPT model deployment |
| `CHUNK_MAX_TOKENS` | No | `512` | Max tokens per chunk |
| `CHUNK_OVERLAP_TOKENS` | No | `50` | Token overlap between chunks |

See [quickstart](specs/001-url-markdown-parser/quickstart.md) for detailed setup.