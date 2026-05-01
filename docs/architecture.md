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
* [Performance and Reliability](#performance-and-reliability)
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

The pipeline is fully event-driven. Actions are triggered by events: blob creation, queue messages, HTTP requests, or timer schedules. On cold start, `ensure_search_resources()` pre-creates the search index, knowledge source, and knowledge base to avoid race conditions when multiple triggers fire simultaneously.

### Stage 0 — Scheduled Ingestion (ScheduledIngestion)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | Timer trigger fires on a configurable NCRONTAB schedule (`INGESTION_SCHEDULE`, default: every 6 hours) | Function App |
| 2    | Concurrency guard queries Cosmos DB for any `RunSummaryLog` with `status: "started"` — if a crawl is already in progress, execution is skipped with a warning | `CosmosLogService` |
| 3    | If no active crawl, delegates to the same call chain as `DomainCrawl`: `parse_crawl_config(None)` → `run_crawl(configs)` | `domain_crawl_manager` |
| 4    | Run metadata includes `trigger_type: "scheduled"` and `schedule_expression` for observability | `RunSummaryLog` |

### Stage 1 — Domain Discovery & Queue Fan-Out (DomainCrawl)

| Step | Action | Component |
| ---- | ------ | --------- |
| 0    | Concurrency guard queries Cosmos DB for any `RunSummaryLog` with `status: "started"` — returns HTTP 409 if a crawl is already in progress | `CosmosLogService` |
| 1    | Operator triggers `POST /api/crawl` (optionally overriding domains, depth, max_urls) | HTTP Client |
| 2    | `DomainCrawl` function delegates to `domain_crawl_manager` which reads seed domains from `CRAWL_DOMAINS` | Function App |
| 3    | For each seed domain, BFS discovery starts: fetch HTML for link extraction only, discover same-domain links, enforce depth limit (default 2) and max URL limit (default 300) | `domain_crawl_manager` |
| 4    | Discovered links are filtered: non-HTML file extensions (.pdf, .mp3, .aspx, .docx, .jpg, etc.) are excluded; URLs whose path depth exceeds `CRAWL_MAX_DEPTH` are excluded | `link_discovery_service` |
| 5    | BFS enforces a configurable discovery timeout (`CRAWL_DISCOVERY_TIMEOUT_SECONDS`, default 300s) — stops early if exceeded | `domain_crawl_manager` |
| 6    | All discovered URLs are enqueued to the `url-processing` queue as individual messages | `queue_service` |
| 7    | After enqueue completes, stale blobs and their search index entries (URLs no longer discovered) are deleted (skipped if max URL cap or timeout was reached) | `blob_service`, `search_indexer` |
| 8    | Response returns immediately with per-domain statistics: URLs discovered, enqueued, filtered counts, stale deleted, capped/timed out | Function App |

### Stage 1b — URL Processing (ProcessSingleUrl — Queue Workers)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | Queue worker dequeues a URL message from `url-processing` (parallelism controlled by `host.json` `batchSize: 2`) | Function App |
| 2    | HTML is fetched; if Content-Type is not `text/html`, the URL is skipped (non-HTML safety net) | `web_crawler` |
| 3    | HTML is converted to markdown | `markdown_converter` |
| 4    | A SHA-256 content hash is computed and compared to the stored hash | `content_hash_service` |
| 5    | If the hash matches the previously stored hash, the URL is skipped (unchanged) | `content_hash_service` |
| 6    | If content changed: search index entries are deleted first, then the blob, then a new blob is stored | `purge_helpers`, `blob_service` |
| 7    | New/changed pages are stored as `.md` blobs in `markdown-output` with `content_hash` metadata | `blob_service` |

### Stage 2 — Enrichment and Indexing (MarkdownToSearchIndex)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | The `.md` blob creation fires another `BlobCreated` event | Event Grid |
| 2    | The `MarkdownToSearchIndex` function triggers (parallelism controlled by `host.json` `maxDegreeOfParallelism: 2`) | Function App |
| 3    | The markdown is chunked by headings with token-window fallback (local CPU — fast) | `chunking_service` |
| 4    | **Enrichment and embedding run in parallel** via a 2-worker `ThreadPoolExecutor` (independent I/O-bound calls). Both must succeed before pushing. | `search_indexing_manager` |
| 4a   | Enrichment branch: GPT call generates (a) narrative summary (10-20 sentences with dates, acronyms, program names), (b) 20-40 atomic propositions, (c) structured entities (organizations, programs, dates, locations, regulations), (d) 15-30 keywords, plus an embedding for the combined summary+propositions. Retry: 8 attempts, exponential backoff 4-120s. | `enrichment_service` |
| 4b   | Embedding branch: vector embeddings for each chunk are generated, **batched (16/req)** and **dispatched in parallel** (default 4 concurrent batches, tunable via `EMBEDDING_PARALLELISM`). Retry on 429/timeout. | `embedding_service` |
| 5    | The search index, knowledge source, and knowledge base are auto-created if missing (thread-safe with double-checked locking; pre-warmed at cold start) | `search_setup` service |
| 6    | Documents are pushed to the index via the cached `SearchClient.merge_or_upload_documents` (batched, 100/req, with retry) | `search_indexer` service |

### Stage 3 — Agentic Retrieval Query (SearchQuery)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | User sends a POST request to `/api/search` with a question | HTTP Client |
| 2    | The question is validated via Pydantic `QueryRequest` model | Function App |
| 3    | The cached `KnowledgeBaseRetrievalClient` singleton queries the knowledge base (no per-request TLS or token-acquisition overhead) | `search_query_manager` |
| 4    | The knowledge base decomposes the query into subqueries | Azure AI Search |
| 5    | Subqueries run against the index with semantic reranking | Azure AI Search |
| 6    | The GPT model synthesizes a grounded answer with citations | Azure OpenAI |
| 7    | The response is returned as JSON with answer, references, and activity | Function App |

### Stage 4 — Keep-Alive Probe (Ping)

| Step | Action | Component |
| ---- | ------ | --------- |
| 1    | External monitor (Azure Monitor availability test, uptime probe, etc.) sends `GET /api/ping` | HTTP Client |
| 2    | The endpoint warms the cached `KnowledgeBaseRetrievalClient` (forces lazy init + token cache prime) without calling the LLM | `search_query_manager.warm_kb_client` |
| 3    | Optional `?check=search` query parameter triggers `get_search_doc_count()` against the cached `SearchIndexClient` for a deeper liveness signal | `search_setup` |
| 4    | Returns 200 OK with `{ status, kb, latency_ms }` and `Cache-Control: no-store`. No Cosmos logging, no LLM cost. | Function App |

### Stage 5 — Scale-Out Warmup (WarmUp Trigger)

A native `@app.warm_up_trigger` function fires once per new instance during Flex Consumption / Premium scale-out, **before** user traffic is routed to that instance. It pre-initializes the cached SDK clients (`KnowledgeBaseRetrievalClient`, `SearchIndexClient`) so the first `/api/search` on the new instance does **not** pay the cold TLS + token-acquisition cost. The trigger is a no-op on Consumption (Y1) plans — the runtime simply ignores the binding.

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
│  • enrichment.py — GPT prompt for summary, propositions,│
│    entity extraction, and keywords                       │
│  • knowledge_base.py — answer instructions (facts-only,  │
│    polite decline, prompt injection protection)           │
└─────────────────────────────────────────────────────────┘
```

## Search Index Schema

The Azure AI Search index is enriched with document-level context attached to every chunk.

| Field              | Type                    | Filterable | Searchable | Purpose                          |
| ------------------ | ----------------------- | ---------- | ---------- | -------------------------------- |
| `id`               | Edm.String (key)        | Yes        | --         | Deterministic hash of URL+chunk  |
| `page_chunk`       | Edm.String              | No         | Yes        | Markdown text of the chunk       |
| `page_embedding`   | Collection(Edm.Single)  | --         | --         | 3072-dim vector for the chunk    |
| `summary`          | Edm.String              | No         | Yes        | Narrative + propositions (combined) |
| `summary_embedding`| Collection(Edm.Single)  | --         | --         | 3072-dim vector for the summary  |
| `keywords`         | Collection(Edm.String)  | Yes        | Yes        | Extracted keyphrases (15-30)     |
| `source_url`       | Edm.String              | Yes        | No         | Original crawled URL             |
| `source_file_name` | Edm.String              | Yes        | No         | Markdown blob name               |
| `chunk_index`      | Edm.Int32               | Yes        | No         | Position within the document     |
| `entities_organizations` | Collection(Edm.String) | Yes   | Yes        | Organization/agency names        |
| `entities_programs`| Collection(Edm.String)  | Yes        | Yes        | Program/policy/initiative names  |
| `entities_dates`   | Collection(Edm.String)  | Yes        | No         | Dates in YYYY-MM-DD format       |
| `entities_locations`| Collection(Edm.String) | Yes        | Yes        | Geographic locations             |
| `entities_regulations`| Collection(Edm.String)| Yes        | Yes        | Regulatory references            |
| `relationships`    | Collection(Edm.String)  | No         | Yes        | Atomic propositions for search   |

### Semantic Configuration

* **Content fields** (priority order): `page_chunk`, `summary`
* **Keyword fields**: `keywords`, `entities_programs`

### Scoring Profile

The `boost_summary` profile weights chunk matches highest for detail-oriented queries.

| Field        | Weight |
| ------------ | ------ |
| `page_chunk` | 5      |
| `summary`    | 3      |

### Knowledge Source Search Fields

The knowledge source searches across: `summary`, `page_chunk`, `keywords`, `entities_programs`, `relationships`.

## Authentication and Security

All Azure service communication uses **Managed Identity** via `DefaultAzureCredential`. No API keys or connection strings in application code. No Azure AD app registrations are required — the solution uses System-Assigned Managed Identities exclusively.

For the complete RBAC role assignment matrix (application, service-to-service, deployer, and local development), see **[Permissions and Roles Reference](permissions-and-roles.md)**.

## Performance and Reliability

The pipeline is tuned for low-latency search and high-throughput ingestion:

### Cold-start mitigation

* **Always-ready instances** — the default Flex Consumption deployment reserves **2** always-ready HTTP instances (`scaleAndConcurrency.alwaysReady: [{ name: 'http', instanceCount: 2 }]`) so `/api/search` and `/api/ping` never pay a scale-from-zero cold start. Background triggers (queue, blob, timer) intentionally remain on-demand to keep idle cost at zero. Drop to 1 for dev/test; raise for high-QPS prod.
* **WarmUp trigger** — `@app.warm_up_trigger` fires on every Flex/Premium scale-out *before* user traffic is routed to the new instance, pre-initializing the cached SDK clients (TLS handshake + bearer token).
* **Module-level resource pre-creation** — `ensure_search_resources()` runs at function-app cold start so the first blob trigger does not block on index/KB creation.
* **`/api/ping` keep-alive endpoint** — anonymous, LLM-free, Cosmos-free probe that touches the cached `KnowledgeBaseRetrievalClient` (and optionally `SearchIndexClient` via `?check=search`). Recommended cadence: every ~5 min from an external monitor.

### Singleton SDK clients (per [Functions Static clients guidance](https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients))

All Azure SDK clients are constructed once per worker process and reused, preserving HTTPS connection pools and bearer-token caches:

| Client | Module |
|---|---|
| `KnowledgeBaseRetrievalClient` | `managers.search_query_manager` |
| `SearchClient` (push, query, delete) | `services.search_indexer` |
| `SearchIndexClient` (provisioning) | `services.search_setup` |
| `BlobServiceClient` | `services.blob_service` |
| `QueueClient` | `services.queue_service` |
| `AzureOpenAI` (embeddings) | `services.embedding_service` |
| `AzureOpenAI` (enrichment) | `services.enrichment_service` |
| `CosmosClient` | `services.cosmos_service` |
| `httpx.Client` (web crawl) | `services.web_crawler` |

All initialize via thread-safe double-checked locking. `tiktoken` encoders are also cached at module load.

### Parallelism

* **Indexing pipeline** — chunking is done first (local CPU, fast), then enrichment (GPT) and chunk embedding run concurrently via a 2-worker `ThreadPoolExecutor`. Saves the smaller of the two times per page (typically 1–3 s of embedding hidden inside the 5–15 s enrichment window).
* **Embedding batches** — 16-chunk batches dispatched in parallel (default 4 workers, `EMBEDDING_PARALLELISM`). Order is preserved.
* **Queue fan-out** — `enqueue_url_messages` switches from sequential (<32 messages) to a thread pool (default 8 workers, `QUEUE_SEND_PARALLELISM`) above the threshold.

### Bounded retry behavior

* **`max_retries=0` on Azure OpenAI clients** — without this, the SDK's default 2 retries would compound with our tenacity decorators (5–8 attempts) into 15–24 actual API calls per failure with very long total backoff. tenacity is now in sole control.
* **Explicit timeouts** — 60 s for embeddings, 120 s for enrichment, 30 s for URL fetch (override via `URL_FETCH_TIMEOUT_SECONDS`).
* **Circuit breakers** — separate breakers for `openai-embedding`, `openai-gpt`, and `search-kb-retrieval` (5 failures → 60 s cooldown) prevent cascading retries during sustained outages.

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
* **Client caching**: All Azure SDK clients are cached at module level — see [Performance and Reliability](#performance-and-reliability) for the full list
