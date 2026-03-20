# AgenticRetrieval-AI-Search-Web-Crawler

An event-driven, serverless pipeline that **crawls web pages from a list of URLs**, converts them to **markdown**, enriches them with **GPT-generated summaries and keywords**, indexes them into **Azure AI Search** with vector embeddings, and exposes them through an **Agentic Retrieval** HTTP endpoint — enabling natural language Q&A with grounded, citation-backed answers over any web content.

> **Disclaimer**: This project is a **proof-of-concept / learning exercise** and is **not intended for production use**. It is provided as-is without warranty. Use at your own risk. See the [LICENSE](LICENSE) file for terms.

## Table of Contents

- [AgenticRetrieval-AI-Search-Web-Crawler](#agenticretrieval-ai-search-web-crawler)
  - [Table of Contents](#table-of-contents)
  - [Overview](#overview)
  - [Features](#features)
  - [Architecture](#architecture)
  - [How To run and deploy](#how-to-run-and-deploy)
  - [Project Structure](#project-structure)
  - [Configuration](#configuration)
  - [License](#license)

## Overview

Four Azure Functions (Python 3.11, V2 programming model) forming an end-to-end pipeline:

1. **UrlToMarkdown** — Triggered when a `.txt` file with URLs is uploaded. Parses the file and enqueues one message per URL to the `url-processing` Storage Queue.
2. **ProcessSingleUrl** — Queue trigger that picks up a single URL message, fetches the page, converts HTML to markdown, and stores the `.md` file in the output container. Auto-scales across instances.
3. **MarkdownToSearchIndex** — Triggered when `.md` files land in the output container. Enriches the document with GPT summary/keywords, chunks the markdown, generates vector embeddings, and pushes documents into an Azure AI Search index configured for **Agentic Retrieval**.
4. **SearchQuery** — HTTP POST endpoint (`/api/search`) that accepts a question and returns a grounded answer with citations via Agentic Retrieval.

## Features

- **Event Grid blob triggers** — automatic processing on file upload
- **Queue-based fan-out** — 1,000 URLs processed in parallel across auto-scaled instances via Storage Queue
- **HTTP query endpoint** — `POST /api/search` for natural language Q&A over indexed content
- **Multi-URL support** — one URL per line, processes all independently
- **HTML → Markdown** — strips boilerplate (scripts, nav, footer) and converts to clean markdown
- **Markdown → AI Search** — token-aware chunking with vector embeddings (text-embedding-3-large)
- **Agentic Retrieval** — knowledge source + knowledge base for LLM-powered Q&A with citations
- **Retry with exponential backoff** — all Azure OpenAI and Search API calls use tenacity-based retry for transient errors (429, timeout)
- **Thread-safe resource provisioning** — search index/KB auto-creation uses double-checked locking for concurrent blob triggers
- **Batched API calls** — embeddings batched (16/req), document pushes batched (100/req) for cost and reliability
- **Poison queue dead-lettering** — URLs that fail 3 times land in `url-processing-poison` for manual inspection
- **Partial failure tolerance** — unreachable URLs are retried then dead-lettered; remaining URLs still processed
- **Pydantic models** — structured, validated input/output
- **VS Code F5 debugging** — launch config included

## Architecture

* [Architecture — Agentic Retrieval with Event-Driven Flow](docs/architecture.md)
  
![alt text](ReferenceArchitecture.svg)

## How To run and deploy
* [Local Development and Azure Deployment Guide](docs/local-development-and-deployment.md)

 

## Project Structure

```
├── function_app.py              # Four Azure Functions (UrlToMarkdown + ProcessSingleUrl + MarkdownToSearchIndex + SearchQuery)
├── host.json                    # Functions host config (queue batchSize, blob parallelism, retry settings)
├── requirements.txt             # Pinned Python dependencies
├── local.settings.sample.json   # Template for local config
├── managers/                    # Orchestration layer (one manager per workflow)
│   ├── url_processing_manager.py    # URL→Queue + single-URL→Markdown workflow
│   ├── search_indexing_manager.py   # Markdown→Search Index workflow (with retry)
│   └── search_query_manager.py      # Agentic Retrieval query workflow
├── models/                      # Pydantic input/output models
│   ├── input_models.py          # URL parsing models
│   ├── output_models.py         # Processing result models
│   └── search_models.py         # Search document & indexing models
├── services/                    # Atomic operations (one responsibility per service)
│   ├── blob_service.py          # Blob read/write + queue enqueue
│   ├── url_parser.py            # Text file → URL list
│   ├── web_crawler.py           # HTTP fetch with size/timeout guards
│   ├── markdown_converter.py    # HTML → Markdown conversion
│   ├── chunking_service.py      # Markdown chunking (heading + token-window)
│   ├── embedding_service.py     # Azure OpenAI embeddings (batched, with retry)
│   ├── enrichment_service.py    # GPT summary/keyword extraction (with retry)
│   ├── search_indexer.py        # Push documents to Azure AI Search (batched, with retry)
│   └── search_setup.py          # Auto-create index/KB/knowledge source (thread-safe)
└── .vscode/                     # VS Code debug & task config
```

## Configuration

| Environment Variable | Required | Default | Description |
|---------------------|----------|---------|-------------|
| `STORAGE_ACCOUNT_NAME` | Yes | — | Azure Storage account |
| `INPUT_CONTAINER_NAME` | Yes | — | Input container for `.txt` files |
| `OUTPUT_CONTAINER_NAME` | Yes | — | Output container for `.md` files |
| `URL_QUEUE_NAME` | No | `url-processing` | Storage Queue name for URL fan-out |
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
| `REASONING_EFFORT` | No | `medium` | Knowledge base reasoning effort (minimal/low/medium) |

See [quickstart](specs/001-url-markdown-parser/quickstart.md) for detailed setup.


## License

This project is licensed under the terms of the [MIT License](LICENSE).