# Implementation Plan: Domain-Depth Crawl with Content Change Detection

**Branch**: `010-domain-depth-crawl` | **Date**: 2026-04-06 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/010-domain-depth-crawl/spec.md`

## Summary

Replace the flat URL-list input mechanism with a domain-scoped web crawler that discovers same-domain links up to a configurable depth, uses content hashing to skip unchanged pages on re-crawl, enforces a configurable maximum URL count per domain (default 100), deletes stale markdown for pages no longer discovered, and exposes an HTTP trigger for on-demand crawl initiation. The legacy .txt blob trigger and URL file parser are fully removed.

## Technical Context

**Language/Version**: Python 3.11+  
**Primary Dependencies**: `azure-functions`, `azure-storage-blob`, `azure-storage-queue`, `azure-identity`, `httpx`, `beautifulsoup4`, `markdownify`, `pydantic`, `tenacity`  
**Storage**: Azure Blob Storage (markdown-output container for processed content + blob metadata for content hashes)  
**Testing**: pytest  
**Target Platform**: Azure Functions (Python V2 programming model, Linux consumption/flex)  
**Project Type**: Serverless web-service (Azure Functions)  
**Performance Goals**: Crawl a domain with up to 500 pages within a single function execution timeout; configurable request delay between fetches; configurable max URL cap per domain (default 100)  
**Constraints**: Azure Functions execution timeout (default 5 min consumption, 30 min flex); must respect target server rate limits via configurable delay; max URL cap prevents runaway crawls  
**Scale/Scope**: Domains with tens to hundreds of pages; depth 0–3 typical; max URLs default 100

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| # | Principle | Status | Notes |
|---|-----------|--------|-------|
| I | Event-Driven Processing | ✅ PASS | HTTP trigger delegates to `managers/` layer; queue trigger retained for single-URL processing |
| II | Python V2 Programming Model | ✅ PASS | New HTTP-trigger function defined via decorators in `function_app.py` |
| III | Managed Identity & Secure Config | ✅ PASS | Seed domains, depth, delay, max URLs stored as app settings; `DefaultAzureCredential` for blob/queue access |
| IV | Minimal Dependencies | ✅ PASS | No new packages required — `beautifulsoup4` and `httpx` already in requirements.txt |
| V | Logging & Observability | ✅ PASS | Structured logging with `extra` dicts for all skip/fetch/delete/limit-reached events |
| VI | SOLID Principles | ✅ PASS | New `domain_crawl_manager.py` orchestrates; link discovery + URL normalization are new services |
| VII | DRY | ✅ PASS | Reuses existing `fetch_url`, `convert_html_to_markdown`, `write_markdown_blob`, `url_to_blob_name` |
| VIII | Resilience & Rate-Limit Protection | ✅ PASS | Configurable crawl delay (FR-019); max URL cap prevents runaway crawls (FR-022); existing retry via `tenacity` on external API calls |
| IX | Thread-Safety & Concurrency | ✅ PASS | Crawl runs as a single synchronous BFS within one function invocation; no shared mutable state |
| X | Client Caching | ✅ PASS | Reuses existing module-level cached `BlobServiceClient` |

**GATE RESULT: PASS** — No violations. Proceed to Phase 0.

## Project Structure

### Documentation (this feature)

```text
specs/010-domain-depth-crawl/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
│   └── http-trigger.md  # HTTP crawl trigger contract
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py              # Add: DomainCrawl HTTP trigger
│                                # Remove: UrlToMarkdown blob trigger
│                                # Keep: ProcessSingleUrl (queue trigger — used by existing
│                                #   queue-based workflows outside this feature’s scope;
│                                #   NOT part of FR-015 removal), MarkdownToSearchIndex,
│                                #   SearchQuery
├── managers/
│   ├── domain_crawl_manager.py  # NEW — orchestrate domain-scoped crawl
│   ├── url_processing_manager.py # MODIFY — remove enqueue_urls(); keep process_single_url()
│   ├── search_indexing_manager.py
│   └── search_query_manager.py
├── services/
│   ├── link_discovery_service.py # NEW — extract same-domain links from HTML
│   ├── content_hash_service.py   # NEW — compute/compare/store content hashes
│   ├── web_crawler.py            # KEEP — fetch_url() reused as-is
│   ├── markdown_converter.py     # KEEP — convert_html_to_markdown(), url_to_blob_name() reused
│   ├── blob_service.py           # MODIFY — add delete_markdown_blob(), list_blobs_for_domain()
│   └── ...                       # Other existing services unchanged
├── models/
│   ├── crawl_models.py           # NEW — CrawlConfig, CrawlResult, DiscoveredUrl
│   ├── input_models.py           # REMOVE — UrlEntry, SkippedLine, UrlFileInput no longer needed
│   └── ...                       # Other existing models unchanged
├── services/url_parser.py        # REMOVE — parse_url_file() no longer needed
└── local.settings.sample.json    # MODIFY — add CRAWL_DOMAINS, CRAWL_MAX_DEPTH, CRAWL_DELAY_SECONDS, CRAWL_MAX_URLS
```

**Structure Decision**: Single project (existing flat Azure Functions layout). New files follow the existing managers/ → services/ → models/ layering. No structural changes.

## Complexity Tracking

No constitution violations — table not needed.

## Post-Design Constitution Re-Check

*Re-evaluated after Phase 1 design artifacts were produced.*

| # | Principle | Status | Notes |
|---|-----------|--------|-------|
| I | Event-Driven Processing | ✅ PASS | HTTP trigger delegates to `domain_crawl_manager.py` |
| II | Python V2 Programming Model | ✅ PASS | Decorator-based HTTP trigger; Python 3.11+ |
| III | Managed Identity & Secure Config | ✅ PASS | New settings (incl. CRAWL_MAX_URLS) as env vars; `DefaultAzureCredential` for blob access |
| IV | Minimal Dependencies | ✅ PASS | No new packages added |
| V | Logging & Observability | ✅ PASS | Structured logging for discovery/skip/fetch/delete/limit-reached events |
| VI | SOLID Principles | ✅ PASS | SRP: link_discovery, content_hash, domain_crawl_manager |
| VII | DRY | ✅ PASS | Reuses fetch_url, convert_html_to_markdown, write_markdown_blob |
| VIII | Resilience & Rate-Limit Protection | ✅ PASS | Configurable crawl delay + max URL cap; tenacity retry on downstream APIs |
| IX | Thread-Safety & Concurrency | ✅ PASS | Synchronous BFS; no shared mutable state |
| X | Client Caching | ✅ PASS | Reuses module-level cached BlobServiceClient |

**POST-DESIGN GATE RESULT: PASS**
