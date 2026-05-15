# AgenticRetrieval-AI-Search-Web-Crawler

An event-driven, serverless pipeline that **automatically crawls web domains**, converts pages to **markdown**, detects content changes via **hashing**, enriches them with **GPT-generated summaries and keywords**, indexes them into **Azure AI Search** with vector embeddings, and exposes them through an **Agentic Retrieval** HTTP endpoint — enabling natural language Q&A with grounded, citation-backed answers over any web content.

> **Disclaimer**: This project is a **proof-of-concept / learning exercise** and is **not intended for production use**. It is provided as-is without warranty. Use at your own risk. See the [LICENSE](LICENSE) file for terms.

## Table of Contents

- [AgenticRetrieval-AI-Search-Web-Crawler](#agenticretrieval-ai-search-web-crawler)
  - [Table of Contents](#table-of-contents)
  - [Overview](#overview)
  - [Features](#features)
  - [Architecture](#architecture)
  - [How To Run and Deploy](#how-to-run-and-deploy)
  - [Web Chat Widget](#web-chat-widget)
  - [Project Structure](#project-structure)
  - [Configuration](#configuration)
  - [License](#license)

## Overview

Six Azure Functions (Python 3.11, V2 programming model) plus a native warmup trigger forming an end-to-end pipeline. See [Architecture](docs/architecture.md) for the full event-driven data flow and layered code design.

1. **DomainCrawl** — HTTP POST endpoint (`/api/crawl`) that triggers a BFS crawl of configured seed domains up to a configurable depth (default 2). Discovers same-domain links, fetches pages, converts to markdown, and stores in blob storage. Detects content changes via SHA-256 hashing to skip unchanged pages. Cleans up stale blobs for removed pages. Includes a concurrency guard that returns HTTP 409 if a crawl is already in progress.
2. **ProcessSingleUrl** — Queue trigger that picks up a single URL message, fetches the page, converts HTML to markdown, and stores the `.md` file in the output container. Auto-scales across instances.
3. **MarkdownToSearchIndex** — Triggered when `.md` files land in the output container. Enriches the document with GPT summary/keywords, chunks the markdown, generates vector embeddings (enrichment + embedding run **in parallel**), and pushes documents into an Azure AI Search index configured for **Agentic Retrieval**.
4. **SearchQuery** — HTTP POST endpoint (`/api/search`) that accepts a question and returns a grounded answer with citations via Agentic Retrieval. Uses a cached `KnowledgeBaseRetrievalClient` singleton to avoid per-request TLS + auth overhead.
5. **ScheduledIngestion** — Timer trigger that automatically re-crawls all configured domains on a configurable schedule (`INGESTION_SCHEDULE`, default: every 6 hours). Reuses the same pipeline as DomainCrawl with a Cosmos DB-based concurrency guard to prevent overlapping runs.
6. **Ping** — Lightweight HTTP GET endpoint (`/api/ping`, anonymous) for keep-alive probing. Warms the cached SDK clients without calling the LLM (no token cost). Optional `?check=search` performs a deeper liveness check against AI Search. Suitable for Azure Monitor availability tests or external uptime monitors.

A **WarmUp** trigger (`@app.warm_up_trigger`) also fires on Flex Consumption / Premium scale-out events to pre-initialize SDK clients on new instances *before* user traffic is routed to them. No-op on Consumption (Y1) plans.

## Features

- **Domain-depth crawl** — automatic BFS discovery of same-domain pages up to configurable depth, triggered via `POST /api/crawl`
- **Content change detection** — SHA-256 hashing of markdown output skips re-processing unchanged pages on re-crawl
- **Stale content cleanup** — removes markdown blobs for pages no longer discovered on a site
- **Event Grid blob triggers** — automatic search indexing when markdown files are created/updated
- **Queue-based processing** — individual URL processing via Storage Queue with auto-scaling
- **HTTP endpoints** — `POST /api/crawl` for domain crawling, `POST /api/search` for natural language Q&A
- **HTML → Markdown** — strips boilerplate (scripts, nav, footer) and converts to clean markdown
- **Markdown → AI Search** — token-aware chunking with vector embeddings (text-embedding-3-large)
- **Agentic Retrieval** — knowledge source + knowledge base for LLM-powered Q&A with citations
- **Retry with exponential backoff** — all Azure OpenAI and Search API calls use tenacity-based retry for transient errors (429, timeout). SDK-level retries are disabled (`max_retries=0`) so tenacity has sole control and failure latency is bounded.
- **Thread-safe resource provisioning** — search index/KB auto-creation uses double-checked locking for concurrent blob triggers
- **Cached SDK client singletons** — `KnowledgeBaseRetrievalClient`, `SearchClient`, `BlobServiceClient`, `QueueClient`, `AzureOpenAI`, and `httpx.Client` are all initialized once per worker process and reused across invocations (per Functions [Static clients](https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients) guidance), preserving HTTPS connection pools and bearer-token caches.
- **Parallel indexing pipeline** — enrichment (GPT) and chunk embedding (16-batch parallel) run concurrently after chunking; embedding batches are also dispatched in parallel (default 4 workers, tunable via `EMBEDDING_PARALLELISM`).
- **Parallel queue fan-out** — URL enqueue switches to a thread pool above 32 messages (tunable via `QUEUE_SEND_PARALLELISM`).
- **Always-ready instances + warmup trigger** — default Flex Consumption deployment reserves 2 always-ready HTTP instances and uses a native warmup trigger to pre-init SDK clients on scale-out, eliminating cold start on `/api/search` and `/api/ping`.
- **Batched API calls** — embeddings batched (16/req), document pushes batched (100/req) via the cached `SearchClient`
- **Configurable rate limiting** — delay between requests to avoid overloading target servers
- **Max URL cap** — configurable limit per domain per crawl run (default 100)
- **Scheduled ingestion** — automatic re-crawl on a configurable timer schedule (default: every 6 hours) with Cosmos DB-based concurrency guard
- **Concurrency guard** — prevents overlapping crawl runs from any trigger source (timer↔timer, timer↔manual, manual↔manual)
- **Pydantic models** — structured, validated input/output
- **VS Code F5 debugging** — launch config included

## Architecture

* [Architecture — Agentic Retrieval with Event-Driven Flow](docs/architecture.md)
  
![alt text](ReferenceArchitecture.svg)

## How To Run and Deploy

| Guide | Description |
|-------|-------------|
| [Azure Deployment Guide](docs/azure-deployment.md) | One-command deploy and teardown via Bicep + PowerShell |
| [Local Development Guide](docs/local-development-and-deployment.md) | Clone, configure, run locally with `func start`, debug in VS Code |
| [Permissions and Roles](docs/permissions-and-roles.md) | Complete RBAC reference for deployer, managed identity, and developer identities |
| [Architecture](docs/architecture.md) | Event-driven data flow, layered code design, search index schema |
| [Troubleshooting & Recrawl](docs/troubleshooting-and-recrawl.md) | Finding failures in Cosmos/App Insights, polling run status via `GET /api/runs/{run_id}`, and re-running crawls for failed URLs |

## Web Chat Widget

A standalone web chat interface that connects to the Copilot Studio agent powered by this pipeline. The widget uses [Bot Framework Web Chat](https://github.com/microsoft/BotFramework-WebChat) with Direct Line to provide a browser-based conversational UI.

Source code and setup instructions are in the [`webchat-widget/`](webchat-widget/) folder.

## Project Structure

The codebase follows a strict layered architecture: `function_app.py` (triggers) → `managers/` (orchestration) → `services/` (atomic ops) → `models/` (data). See [Architecture — Layered Code Architecture](docs/architecture.md#layered-code-architecture) for details.

```
├── function_app.py              # Six Azure Functions (DomainCrawl + ProcessSingleUrl + MarkdownToSearchIndex + SearchQuery + ScheduledIngestion + Ping) + WarmUp trigger
├── host.json                    # Functions host config (queue batchSize, blob parallelism, retry settings)
├── requirements.txt             # Pinned Python dependencies
├── local.settings.sample.json   # Template for local config
├── managers/                    # Orchestration layer (one manager per workflow)
│   ├── domain_crawl_manager.py      # BFS domain crawl orchestration
│   ├── url_processing_manager.py    # Single-URL→Markdown workflow
│   ├── search_indexing_manager.py   # Markdown→Search Index workflow (with retry)
│   └── search_query_manager.py      # Agentic Retrieval query workflow
├── models/                      # Pydantic input/output models
│   ├── crawl_models.py          # Domain crawl config & result models
│   ├── output_models.py         # Processing result models
│   └── search_models.py         # Search document & indexing models
├── services/                    # Atomic operations (one responsibility per service)
│   ├── blob_service.py          # Blob write/delete/list + queue enqueue
│   ├── content_hash_service.py  # SHA-256 content change detection
│   ├── link_discovery_service.py # URL extraction + normalization
│   ├── web_crawler.py           # HTTP fetch with size/timeout guards
│   ├── markdown_converter.py    # HTML → Markdown conversion
│   ├── chunking_service.py      # Markdown chunking (heading + token-window)
│   ├── embedding_service.py     # Azure OpenAI embeddings (batched, with retry)
│   ├── enrichment_service.py    # GPT summary/keyword extraction (with retry)
│   ├── search_indexer.py        # Push documents to Azure AI Search (batched, with retry)
│   └── search_setup.py          # Auto-create index/KB/knowledge source (thread-safe)
├── deploy/                      # Bicep infra + PowerShell deploy/teardown scripts
└── .vscode/                     # VS Code debug & task config
```

## Configuration

All settings are configured via application settings (environment variables). See [Local Development Guide](docs/local-development-and-deployment.md) for setup instructions and [Azure Deployment Guide](docs/azure-deployment.md) for production configuration.

| Environment Variable | Required | Default | Description |
|---------------------|----------|---------|-------------|
| `STORAGE_ACCOUNT_NAME` | Yes | — | Azure Storage account |
| `OUTPUT_CONTAINER_NAME` | Yes | `markdown-output` | Output container for `.md` files |
| `URL_QUEUE_NAME` | No | `url-processing` | Storage Queue name for URL processing |
| `CRAWL_DOMAINS` | Yes | — | JSON array of seed domain URLs (e.g., `["https://abc.gov"]`) |
| `CRAWL_MAX_DEPTH` | No | `2` | Max crawl depth (0 = seed page only) |
| `CRAWL_DELAY_SECONDS` | No | `1.0` | Delay between requests per domain |
| `CRAWL_MAX_URLS` | No | `100` | Max URLs to process per domain per crawl |
| `URL_FETCH_TIMEOUT_SECONDS` | No | `30` | HTTP timeout per URL |
| `MAX_CONTENT_SIZE_BYTES` | No | `5242880` | Max page size (5 MB) |
| `USER_AGENT` | No | `CMS-Azure-Chatbot/1.0` | HTTP User-Agent header |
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
| `KB_RERANKER_THRESHOLD` | No | `1.5` | Reranker score floor (0.0-4.0) on KB results — higher returns fewer, higher-quality references. Set `0` to disable. |
| `INGESTION_SCHEDULE` | No | `0 0 */6 * * *` | NCRONTAB cron expression for automatic re-crawl (6-field: `{sec} {min} {hr} {day} {mon} {dow}`) |
| `EMBEDDING_PARALLELISM` | No | `4` | Number of embedding batches dispatched in parallel per indexed page |
| `QUEUE_SEND_PARALLELISM` | No | `8` | Worker count for parallel queue sends (kicks in above 32 messages) |
| `COSMOS_ENDPOINT` | No | `""` | Cosmos DB endpoint for pipeline logging (empty = skip logging) |
| `COSMOS_DATABASE_NAME` | No | `pipeline-logs` | Cosmos DB database name |

For the full RBAC requirements (including Cosmos DB data plane roles), see [Permissions and Roles](docs/permissions-and-roles.md).


## License

This project is licensed under the terms of the [MIT License](LICENSE).