# Implementation Plan: Domain-Depth Crawl with Content Change Detection

**Branch**: `010-domain-depth-crawl` | **Date**: 2026-04-09 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/010-domain-depth-crawl/spec.md`

## Summary

Replace the legacy flat-URL-list input mechanism with an automatic domain-scoped BFS crawler that discovers and processes same-domain pages up to a configurable depth limit (default 2). Content change detection via SHA-256 hashing of markdown output skips re-processing of unchanged pages. Stale blobs are cleaned up after each crawl run. The crawl is triggered on demand via an HTTP endpoint.

**Key change (2026-04-09)**: Default depth increased from 1 to 2 — the crawler now fetches pages 2 levels deep from the seed (depth 0 = seed, depth 1 = links from seed, depth 2 = links from depth-1 pages).

## Technical Context

**Language/Version**: Python 3.11+
**Primary Dependencies**: `azure-functions`, `azure-storage-blob`, `azure-identity`, `httpx`, `beautifulsoup4`, `markdownify`, `pydantic`, `tenacity`
**Storage**: Azure Blob Storage (`markdown-output` container for processed content + blob metadata for content hashes)
**Testing**: Manual verification via HTTP trigger + response inspection; pytest for unit tests
**Target Platform**: Azure Functions (Linux consumption/flex plan)
**Project Type**: Serverless web-service (Azure Functions)
**Performance Goals**: Process up to 100 URLs per domain per crawl run within function timeout; configurable delay between requests
**Constraints**: Single-process BFS (no async); in-memory queue sufficient for typical crawl scale (10–500 pages, depth 0–3)
**Scale/Scope**: 1–10 seed domains, 10–500 pages per domain, depth 0–3

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| # | Principle | Status | Evidence |
|---|-----------|--------|----------|
| I | Event-Driven Processing | **PASS** | HTTP trigger delegates to `domain_crawl_manager`; no business logic in `function_app.py` |
| II | Python V2 Programming Model | **PASS** | Decorator-based function definition; Python 3.11+ |
| III | Managed Identity & Secure Configuration | **PASS** | `DefaultAzureCredential` for blob storage; all config via app settings / env vars |
| IV | Minimal Dependencies | **PASS** | All deps already in requirements.txt; no new packages added |
| V | Logging & Observability | **PASS** | Structured logging via `logging` module with `extra` dicts for URL, depth, domain, skip reason |
| VI | SOLID Principles | **PASS** | `domain_crawl_manager` orchestrates; `link_discovery_service`, `content_hash_service`, `blob_service`, `web_crawler` perform atomic ops |
| VII | DRY | **PASS** | Reuses existing `web_crawler`, `markdown_converter`, `blob_service`; new services are single-responsibility |
| VIII | Resilience & Rate-Limit Protection | **PASS** | Configurable `CRAWL_DELAY_SECONDS` between requests; `tenacity` retry on transient HTTP errors; `CRAWL_MAX_URLS` cap |
| IX | Thread-Safety & Concurrency | **PASS** | Single-invocation BFS — no concurrent access; module-level clients follow existing caching pattern |
| X | Client Caching | **PASS** | `BlobServiceClient` reused from existing module-level singleton |

**Post-Design Re-check**: All principles remain PASS. No violations.

## Project Structure

### Documentation (this feature)

```text
specs/010-domain-depth-crawl/
├── plan.md              # This file
├── research.md          # Phase 0 output — link discovery, hashing, BFS, stale cleanup, URL normalization
├── data-model.md        # Phase 1 output — CrawlConfig, CrawlJob, DomainCrawlResult, DiscoveredUrl, ContentHashRecord
├── quickstart.md        # Phase 1 output — setup, configuration, running a crawl
├── contracts/
│   └── http-trigger.md  # Phase 1 output — POST /api/crawl request/response contract
├── checklists/
│   └── requirements.md  # Requirements checklist
└── tasks.md             # Phase 2 output (via /speckit.tasks)
```

### Source Code (repository root)

```text
├── function_app.py              # DomainCrawl HTTP trigger (thin entry point)
├── host.json                    # Concurrency controls
├── local.settings.sample.json   # Sample settings with CRAWL_* entries
├── requirements.txt             # Python dependencies (unchanged)
├── managers/
│   ├── __init__.py
│   ├── domain_crawl_manager.py  # NEW: BFS crawl orchestration per domain
│   ├── url_processing_manager.py # MODIFIED: legacy code removed
│   ├── search_indexing_manager.py
│   └── search_query_manager.py
├── services/
│   ├── __init__.py
│   ├── blob_service.py          # MODIFIED: added list_blobs, blob_exists helpers
│   ├── content_hash_service.py  # NEW: SHA-256 hash compute + compare via blob metadata
│   ├── link_discovery_service.py # NEW: extract/filter/normalize same-domain links
│   ├── web_crawler.py           # REUSED: fetch URL content
│   ├── markdown_converter.py    # REUSED: HTML → markdown
│   └── ...
├── models/
│   ├── __init__.py
│   ├── crawl_models.py          # NEW: CrawlConfig, DomainCrawlResult, CrawlRequest, CrawlResponse
│   └── output_models.py         # MODIFIED: removed legacy references
│   # DELETED: input_models.py   # Legacy URL-file models removed (FR-015)
└── deploy/infra/
    ├── main.bicep               # MODIFIED: new CRAWL_* parameters
    └── modules/functionapp.bicep # MODIFIED: new app settings
```

**Structure Decision**: Follows existing project layout. New files added to `managers/`, `services/`, `models/` per constitution (layered architecture). Legacy files deleted per FR-015.

## Phase 0: Research Findings

Research completed in [research.md](research.md). All NEEDS CLARIFICATION items resolved:

| Topic | Decision | Key Rationale |
|-------|----------|---------------|
| Link Discovery | BeautifulSoup `find_all("a")` + `urllib.parse.urljoin()` | Already a dependency; DOM-based is safer than regex |
| Content Hashing | SHA-256 of markdown output, stored as blob metadata | Project standard; markdown normalizes HTML boilerplate |
| BFS Crawl | `collections.deque` with `(url, depth)` tuples + visited `set()` | Natural depth limiting; no stack overflow risk |
| Stale Cleanup | List blobs by domain prefix, delete those not in discovered set | Deterministic blob naming; runs after crawl completion |
| URL Normalization | `urljoin` + `urlparse` + strip fragments + preserve query params | Stdlib; follows RFC 3986; per spec requirement |

## Phase 1: Design Artifacts

### Data Model

Defined in [data-model.md](data-model.md):

- **CrawlConfig**: Parsed from app settings — seed_url, domain, max_depth (default 2), delay_seconds, max_urls
- **CrawlJob**: Execution container — configs, started_at, results
- **DomainCrawlResult**: Per-domain outcome — pages discovered/processed/skipped/deleted counts
- **DiscoveredUrl**: BFS queue entry — url, depth, parent_url
- **ContentHashRecord**: Blob metadata — content_hash (SHA-256 hex), source_url

Settings default for `CRAWL_MAX_DEPTH` updated to `2` (was `1`).

### Contracts

Defined in [contracts/http-trigger.md](contracts/http-trigger.md):

- **POST /api/crawl** — triggers BFS crawl for all configured domains
- Optional request body overrides (domains, max_depth, delay_seconds, max_urls)
- Returns 200 with per-domain result summary, 400 for invalid config, 500 for unexpected errors

### Quickstart

Defined in [quickstart.md](quickstart.md):

- Prerequisites, configuration, running a crawl, verifying change detection

## Complexity Tracking

No constitution violations to justify. All principles pass.
