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

## Table of Contents

* [Overview](#overview)
* [Architecture Diagram](#architecture-diagram)
* [Event-Driven Data Flow](#event-driven-data-flow)
* [Layered Code Architecture](#layered-code-architecture)
* [Search Index Schema](#search-index-schema)
* [Authentication and Security](#authentication-and-security)
* [Key Design Decisions](#key-design-decisions)

## Overview

This solution implements an **event-driven, serverless pipeline** that **automatically crawls web domains** (BFS with configurable depth), converts pages to searchable knowledge with **content change detection**, and exposes it through Azure AI Search's **Agentic Retrieval** capability. The architecture follows SOLID and DRY principles with a layered design: thin function triggers delegate to managers (orchestration), which call services (atomic operations), all backed by Pydantic models.

## Architecture Diagram

```text
┌─────────────┐     ┌─────────────────────────────────────────────────┐
│  Operator / │     │  Azure Blob Storage                             │
│  Client App │     │  ┌────────────────────┐                         │
│             │     │  │  markdown-output   │                         │
└──────┬──────┘     │  │  container         │                         │
       │            │  └────────┬───────────┘                         │
       │            └───────────┼──────────────────────────────────────┘
       │                        │
       │  ┌─────────────────────▼──────────────────────┐
       │  │  Azure Event Grid (BlobCreated events)     │
       │  └─────────────────────┬──────────────────────┘
       │                        │
       │  ┌─────────────────────┐  ┌──────▼──────────────────────┐
       │  │  DomainCrawl        │  │  MarkdownToSearchIndex      │
       │  │  (HTTP POST         │  │  (Blob Trigger)             │
       │  │   /api/crawl)       │  │  maxDegreeOfParallelism: 5  │
       │  │                     │  │                             │
       │  │  1. Parse config    │  │  1. Enrich (GPT summary     │
       │  │  2. BFS crawl       │  │     + keywords) w/ retry    │
       │  │     (depth limit)   │  │  2. Chunk markdown          │
       │  │  3. Discover links  │  │  3. Generate embeddings     │
       │  │  4. Content hash    │  │     (batched, 16/req)       │
       │  │     check (skip     │  │  4. Auto-create index/KB    │
       │  │     unchanged)      │  │     (thread-safe lock)      │
       │  │  5. Store .md blob  │  │  5. Push documents          │
       │  │  6. Stale cleanup   │  │     (batched, 100/req)      │
       │  └──────────┬──────────┘  └──────────────┬──────────────┘
       │             │                            │
       │             ▼ (writes to markdown-output) │
       │                                          │
       │  ┌───────────────────────────────┐       │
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

### Stage 1 — Domain Crawl (DomainCrawl)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | Operator triggers `POST /api/crawl` (optionally overriding domains, depth, delay, max_urls) | HTTP Client |
| 2    | `DomainCrawl` function delegates to `domain_crawl_manager` which reads seed domains from `CRAWL_DOMAINS` | Function App |
| 3    | For each seed domain, BFS crawl starts: fetch seed page, discover same-domain links, enforce depth limit (default 2) | `domain_crawl_manager` |
| 4    | Each fetched page is converted to markdown and a SHA-256 content hash is computed | `markdown_converter`, `content_hash_service` |
| 5    | If the hash matches the previously stored hash, the page is skipped (unchanged) | `content_hash_service` |
| 6    | New or changed pages are stored as `.md` blobs in `markdown-output` with `content_hash` metadata | `blob_service` |
| 7    | After BFS completes, stale blobs (URLs no longer discovered) are deleted (skipped if max URL cap was reached) | `blob_service` |
| 8    | Response returns per-domain statistics: pages discovered, processed, skipped, deleted | Function App |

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
│  • domain_crawl_manager.py                              │
│  • url_processing_manager.py                            │
│  • search_indexing_manager.py                           │
│  • search_query_manager.py                              │
│  • Each manager orchestrates one complete workflow       │
├─────────────────────────────────────────────────────────┤
│  services/  (Atomic Operations Layer)                    │
│  • One responsibility per service                        │
│  • web_crawler, markdown_converter, blob_service,       │
│    link_discovery_service, content_hash_service,        │
│    chunking_service, embedding_service,                 │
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

* **Domain-depth crawl**: `DomainCrawl` HTTP trigger performs BFS discovery of same-domain pages up to a configurable depth, replacing the legacy txt-upload mechanism
* **Content change detection**: SHA-256 hashing of markdown output skips unchanged pages on re-crawl, saving compute
* **Stale content cleanup**: After each crawl, blobs for pages no longer on the site are deleted; AI Search indexer handles index cleanup
* **Event-driven indexing**: Event Grid blob triggers on `markdown-output` provide near-instant search indexing
* **Two-stage pipeline**: Separating URL→Markdown from Markdown→Index allows independent scaling and reprocessing
* **Concurrency controls**: `host.json` caps blob trigger parallelism (`maxDegreeOfParallelism: 5`) and queue trigger batch size (`batchSize: 1`) to prevent Azure OpenAI rate-limit storms
* **Configurable rate limiting**: `CRAWL_DELAY_SECONDS` enforces delay between requests to avoid overloading target servers
* **Retry with exponential backoff**: All external API calls (GPT enrichment, embedding generation, search index push, resource provisioning) use `tenacity` retry with backoff on transient errors (429, 5xx, timeout)
* **Thread-safe resource provisioning**: `ensure_search_resources()` uses double-checked locking with `threading.Lock` — safe when 150+ blob triggers fire simultaneously across threads
* **Document-level enrichment**: Summary and keywords are generated once per document and attached to every chunk, improving retrieval quality
* **Auto-provisioning**: The index, knowledge source, and knowledge base are created automatically on first invocation — no manual setup step required
* **Upsert semantics**: Deterministic document IDs (SHA-256 of URL + chunk index) enable re-indexing without duplicates
* **Batched API calls**: Embeddings are batched (16 per request), document pushes are batched (100 per request) to respect API limits and reduce cost
* **Client caching**: Azure SDK clients (`BlobServiceClient`, `SearchIndexClient`, `AzureOpenAI`) are cached at module level to avoid per-request instantiation overhead
