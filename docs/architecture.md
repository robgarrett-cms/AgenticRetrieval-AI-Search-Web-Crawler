---
title: Architecture - Agentic Retrieval with Event-Driven Flow
description: Technical architecture documentation for the AgenticRetrieval-AI-Search-Web-Crawler pipeline
author: Kidambi
ms.date: 2026-03-18
ms.topic: concept
keywords:
  - agentic retrieval
  - azure ai search
  - event-driven
  - architecture
---

## Overview

This solution implements an **event-driven, serverless pipeline** that crawls web content, converts it to searchable knowledge, and exposes it through Azure AI Search's **Agentic Retrieval** capability. The architecture follows SOLID and DRY principles with a layered design: thin function triggers delegate to managers (orchestration), which call services (atomic operations), all backed by Pydantic models.

## Architecture Diagram

```text
┌─────────────┐     ┌─────────────────────────────────────────────────┐
│  User /     │     │  Azure Blob Storage (websitestoragecontent)     │
│  Client App │     │  ┌──────────────┐    ┌────────────────────┐     │
│             │     │  │  url-input   │    │  markdown-output   │     │
└──────┬──────┘     │  │  container   │    │  container         │     │
       │            │  └──────┬───────┘    └────────┬───────────┘     │
       │            └─────────┼─────────────────────┼─────────────────┘
       │                      │                     │
       │               ┌──────▼─────────────────────▼──────┐
       │               │     Azure Event Grid              │
       │               │     (BlobCreated events)          │
       │               └──────┬─────────────────────┬──────┘
       │                      │                     │
       │  ┌───────────────────▼───────────┐  ┌──────▼──────────────────────┐
       │  │  UrlToMarkdown                │  │  MarkdownToSearchIndex      │
       │  │  (Blob Trigger)               │  │  (Blob Trigger)             │
       │  │                               │  │  maxDegreeOfParallelism: 5  │
       │  │  1. Read .txt file            │  │                             │
       │  │  2. Parse URLs line-by-line   │  │  1. Enrich (GPT summary     │
       │  │  3. Enqueue one message/URL   │  │     + keywords) w/ retry    │
       │  └──────────────┬────────────────┘  │  2. Chunk markdown          │
       │                 │                   │  3. Generate embeddings     │
       │       ┌─────────▼──────────┐        │     (batched, 16/req)       │
       │       │  Storage Queue     │        │  4. Auto-create index/KB    │
       │       │  url-processing    │        │     (thread-safe lock)      │
       │       └─────────┬──────────┘        │  5. Push documents          │
       │                 │                   │     (batched, 100/req)      │
       │  ┌──────────────▼────────────────┐  └──────────────┬──────────────┘
       │  │  ProcessSingleUrl             │                 │
       │  │  (Queue Trigger, batchSize=1) │                 │
       │  │  maxDequeueCount: 3           │                 │
       │  │                               │                 │
       │  │  1. Fetch URL (httpx)         │                 │
       │  │  2. Convert HTML → Markdown   │                 │
       │  │  3. Store .md in blob         │─────────────────▶
       │  └───────────────────────────────┘                 │
       │                                                    │
       │  ┌───────────────────────────────┐                 │
       ├──▶  SearchQuery                  │                 │
       │  │  (HTTP POST /api/search)      │                 │
       │  │                               │   ┌─────────────▼─────────────┐
       │  │  1. Validate question         │   │  Azure AI Search          │
       │  │  2. Query Knowledge Base      │   │  (searchservicecms)       │
       │  │  3. Return grounded answer    │──▶│                           │
       │  │     with citations            │   │  ┌─────────────────────┐  │
       │  └───────────────────────────────┘   │  │  Search Index       │  │
       │                                      │  │  • page_chunk       │  │
       │                                      │  │  • page_embedding   │  │
       │                                      │  │  • summary          │  │
       │                                      │  │  • summary_embedding│  │
       │                                      │  │  • keywords         │  │
       │                                      │  │  • scoring profile  │  │
       │                                      │  └─────────┬───────────┘  │
       │                                      │  ┌─────────▼───────────┐  │
       │                                      │  │  Knowledge Source   │  │
       │                                      │  └─────────┬───────────┘  │
       │                                      │  ┌─────────▼───────────┐  │
       │                                      │  │  Knowledge Base     │  │
       │                                      │  │  (Agentic Retrieval)│  │
       │                                      │  │  Answer Synthesis   │  │
       │                                      │  └─────────────────────┘  │
       │                                      └───────────────────────────┘
       │
       │                                      ┌───────────────────────────┐
       │                                      │  Azure OpenAI             │
       │                                      │  (cmsfoundry)             │
       │                                      │                           │
       │                                      │  • text-embedding-3-large │
       │                                      │    (3072-dim vectors)     │
       │                                      │  • GPT-4.1               │
       │                                      │    (summary, keywords,   │
       │                                      │     answer synthesis)     │
       │                                      └───────────────────────────┘
       │
       │                                      ┌───────────────────────────┐
       │                                      │  Managed Identity         │
       │                                      │  (DefaultAzureCredential) │
       │                                      │  RBAC to all services     │
       │                                      └───────────────────────────┘
```

## Event-Driven Data Flow

The pipeline is fully event-driven. No polling, no scheduled jobs — every action is triggered by an event.

### Stage 1 — URL Ingestion (UrlToMarkdown → ProcessSingleUrl)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | User uploads a `.txt` file (one URL per line) to the `url-input` blob container | Azure Blob Storage |
| 2    | Azure Event Grid fires a `BlobCreated` event | Event Grid |
| 3    | The `UrlToMarkdown` function triggers, parses the file, and enqueues one message per URL to the `url-processing` Storage Queue | Function App |
| 4    | The `ProcessSingleUrl` queue trigger picks up each message (batchSize=1) and fetches the URL via HTTP with timeout and size guards | `web_crawler` service |
| 5    | HTML is converted to clean markdown (scripts, nav, footer stripped) | `markdown_converter` service |
| 6    | Each `.md` file is written to the `markdown-output` container with `source_url` metadata | `blob_service` service |
| 7    | Failed URLs are retried up to 3 times (maxDequeueCount); after 3 failures, the message moves to the `url-processing-poison` queue | Azure Functions runtime |

### Stage 2 — Enrichment and Indexing (MarkdownToSearchIndex)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | The `.md` blob creation fires another `BlobCreated` event | Event Grid |
| 2    | The `MarkdownToSearchIndex` function triggers | Function App |
| 3    | A GPT call generates a document summary and extracts keywords | `enrichment_service` → Azure OpenAI |
| 4    | The markdown is chunked by headings with token-window fallback | `chunking_service` |
| 5    | Vector embeddings are generated for each chunk and the summary (batched, max 16 per API call, with retry) | `embedding_service` → Azure OpenAI |
| 6    | The search index, knowledge source, and knowledge base are auto-created if missing (thread-safe with double-checked locking) | `search_setup` service |
| 7    | Documents are pushed to the index with upsert semantics (batched, max 100 per request, with retry) | `search_indexer` service |

### Stage 3 — Agentic Retrieval Query (SearchQuery)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | User sends a POST request to `/api/search` with a question | HTTP Client |
| 2    | The question is validated via Pydantic `QueryRequest` model | Function App |
| 3    | The `KnowledgeBaseRetrievalClient` queries the knowledge base | `search_query_manager` |
| 4    | The knowledge base decomposes the query into subqueries | Azure AI Search |
| 5    | Subqueries run against the index with semantic reranking | Azure AI Search |
| 6    | The GPT model synthesizes a grounded answer with citations | Azure OpenAI |
| 7    | The response is returned as JSON with answer, references, and activity | Function App |

## Layered Code Architecture

The codebase follows a strict layered architecture enforced by the project constitution.

```text
┌─────────────────────────────────────────────────────────┐
│  function_app.py  (Triggers Layer)                      │
│  • Thin entry points — trigger bindings + delegation    │
│  • No business logic                                    │
├─────────────────────────────────────────────────────────┤
│  managers/  (Orchestration Layer)                        │
│  • url_processing_manager.py                            │
│  • search_indexing_manager.py                           │
│  • search_query_manager.py                              │
│  • Each manager orchestrates one complete workflow       │
├─────────────────────────────────────────────────────────┤
│  services/  (Atomic Operations Layer)                    │
│  • One responsibility per service                        │
│  • web_crawler, markdown_converter, blob_service,       │
│    url_parser, chunking_service, embedding_service,     │
│    enrichment_service, search_indexer, search_setup     │
├─────────────────────────────────────────────────────────┤
│  models/  (Data Layer)                                   │
│  • Pydantic models for input, output, search documents  │
├─────────────────────────────────────────────────────────┤
│  prompts/  (Prompt Constants)                            │
│  • enrichment.py — GPT system prompt for summary/keywords│
│  • knowledge_base.py — answer instructions               │
└─────────────────────────────────────────────────────────┘
```

## Search Index Schema

The Azure AI Search index is enriched with document-level context attached to every chunk.

| Field              | Type                    | Purpose                          |
| ------------------ | ----------------------- | -------------------------------- |
| `id`               | Edm.String (key)        | Deterministic hash of URL+chunk  |
| `page_chunk`       | Edm.String              | Markdown text of the chunk       |
| `page_embedding`   | Collection(Edm.Single)  | 3072-dim vector for the chunk    |
| `summary`          | Edm.String              | GPT-generated document summary   |
| `summary_embedding`| Collection(Edm.Single)  | 3072-dim vector for the summary  |
| `keywords`         | Collection(Edm.String)  | Extracted keyphrases             |
| `source_url`       | Edm.String              | Original crawled URL             |
| `source_file_name` | Edm.String              | Markdown blob name               |
| `chunk_index`      | Edm.Int32               | Position within the document     |

### Semantic Configuration

* **Content fields** (priority order): `summary`, `page_chunk`
* **Keyword fields**: `keywords`

### Scoring Profile

The `boost_summary` profile weights summary matches highest.

| Field        | Weight |
| ------------ | ------ |
| `summary`    | 5      |
| `page_chunk` | 2      |

## Authentication and Security

All Azure service communication uses **Managed Identity** via `DefaultAzureCredential`. No API keys or connection strings in application code.

| Identity              | Role                              | Resource                |
| --------------------- | --------------------------------- | ----------------------- |
| Your user identity    | Storage Blob Data Owner           | Storage Account         |
| Your user identity    | Storage Queue Data Contributor    | Storage Account         |
| Your user identity    | Search Index Data Contributor     | Azure AI Search         |
| Your user identity    | Search Service Contributor        | Azure AI Search         |
| Your user identity    | Cognitive Services OpenAI User    | Azure OpenAI            |
| AI Search managed ID  | Cognitive Services OpenAI User    | Azure OpenAI            |

## Key Design Decisions

* **Event-driven over polling**: Event Grid blob triggers provide near-instant processing without idle resource consumption
* **Queue fan-out for URL processing**: `UrlToMarkdown` enqueues one message per URL to an Azure Storage Queue; `ProcessSingleUrl` processes each URL independently, enabling horizontal auto-scaling across Azure Functions instances (up to 100 concurrent URLs on Flex Consumption)
* **Two-stage pipeline**: Separating URL→Markdown from Markdown→Index allows independent scaling and reprocessing
* **Concurrency controls**: `host.json` caps blob trigger parallelism (`maxDegreeOfParallelism: 5`) and queue trigger batch size (`batchSize: 1`) to prevent Azure OpenAI rate-limit storms
* **Retry with exponential backoff**: All external API calls (GPT enrichment, embedding generation, search index push, resource provisioning) use `tenacity` retry with backoff on transient errors (429, 5xx, timeout)
* **Thread-safe resource provisioning**: `ensure_search_resources()` uses double-checked locking with `threading.Lock` — safe when 150+ blob triggers fire simultaneously across threads
* **Document-level enrichment**: Summary and keywords are generated once per document and attached to every chunk, improving retrieval quality
* **Auto-provisioning**: The index, knowledge source, and knowledge base are created automatically on first invocation — no manual setup step required
* **Upsert semantics**: Deterministic document IDs (SHA-256 of URL + chunk index) enable re-indexing without duplicates
* **Batched API calls**: Embeddings are batched (16 per request), document pushes are batched (100 per request) to respect API limits and reduce cost
* **Poison queue for dead letters**: After 3 failed retries, a URL message moves to `url-processing-poison` for manual inspection
* **Configurable reasoning effort**: The knowledge base's reasoning effort is read from environment variables, allowing tuning without code changes
* **Client caching**: Azure SDK clients (`BlobServiceClient`, `SearchIndexClient`, `AzureOpenAI`) are cached at module level to avoid per-request instantiation overhead
