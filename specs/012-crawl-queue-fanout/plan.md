# Implementation Plan: Crawl Queue Fan-Out Refactor

**Branch**: `012-crawl-queue-fanout` | **Date**: 2026-04-10 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/012-crawl-queue-fanout/spec.md`

## Summary

Refactor the `/api/crawl` endpoint from synchronous inline processing to a queue fan-out pattern. The crawl endpoint performs BFS link discovery only (fetching HTML to extract links), enqueues each discovered URL to the `url-processing` queue, runs stale cleanup, and returns immediately. `ProcessSingleUrl` queue workers handle each URL independently: fetch → convert → hash check → delete-if-changed → store blob. A new `queue_service.py` provides the enqueue function. The `domain_crawl_manager` is refactored to remove inline URL processing and add queue enqueue + discovery timeout. The `url_processing_manager` is replaced with a new pipeline including content change detection.

## Technical Context

**Language/Version**: Python 3.11+  
**Primary Dependencies**: `azure-storage-queue` (QueueClient for enqueue), `azure-search-documents` (SearchClient for delete), `azure-identity` (DefaultAzureCredential), `tenacity` (retry), `httpx` (URL fetching)  
**Storage**: Azure Blob Storage (markdown-output), Azure Storage Queue (url-processing), Azure AI Search (index)  
**Testing**: pytest with mocking of Azure SDK calls  
**Target Platform**: Azure Functions v4 (Python V2 programming model)  
**Project Type**: Serverless web-service (Azure Functions)  
**Performance Goals**: Crawl endpoint returns in <60s for 300 pages; queue workers process 300 URLs within 15 minutes  
**Constraints**: BFS discovery still fetches HTML (link extraction); stale cleanup runs after BFS; discovery timeout configurable  
**Scale/Scope**: Typically <1000 URLs per domain; queue workers scale via host.json concurrency

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | Uses HTTP trigger (crawl) + Storage Queue trigger (ProcessSingleUrl) + Blob trigger (indexing). No business logic in function_app.py |
| II. Python V2 Programming Model | ✅ PASS | Function definitions stay in function_app.py with decorators |
| III. Managed Identity & Secure Configuration | ✅ PASS | QueueClient uses `DefaultAzureCredential`; queue name from env var |
| IV. Minimal Dependencies | ✅ PASS | `azure-storage-queue` already in requirements.txt. No new packages |
| V. Logging & Observability | ✅ PASS | All enqueue/dequeue/processing operations logged with structured `extra` dicts |
| VI. SOLID Principles | ✅ PASS | New `queue_service.py` (SRP: queue operations only). `url_processing_manager` replaced (SRP: single-URL pipeline). `domain_crawl_manager` simplified (SRP: discovery + stale cleanup only) |
| VII. DRY | ✅ PASS | Queue enqueue is a service function reused by crawl manager. Content hash + delete-first logic reused from feature 011 services |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | Queue enqueue retries on transient errors. Queue worker concurrency controlled by host.json `batchSize` |
| IX. Thread-Safety & Concurrency | ✅ PASS | QueueClient cached at module level with double-checked locking. Each queue worker processes a single URL — no shared mutable state |
| X. Client Caching | ✅ PASS | QueueClient instantiated once at module level in queue_service.py |

**GATE RESULT**: ✅ All 10 principles pass.

## Project Structure

### Documentation (this feature)

```text
specs/012-crawl-queue-fanout/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py                  # MODIFIED — update ProcessSingleUrl payload parsing
├── managers/
│   ├── domain_crawl_manager.py      # MODIFIED — BFS discovery only + enqueue + stale cleanup (no inline processing)
│   ├── url_processing_manager.py    # REPLACED — new pipeline: fetch → convert → hash check → delete-if-changed → store
│   └── purge_helpers.py             # NEW — shared purge_url_data() helper (DRY: used by both managers)
├── services/
│   ├── queue_service.py             # NEW — enqueue_url_messages() + cached QueueClient
│   ├── search_indexer.py            # NO CHANGES — delete_documents_by_url() already exists
│   ├── blob_service.py             # NO CHANGES
│   └── (others unchanged)
├── models/
│   ├── crawl_models.py             # MODIFIED — add UrlQueueMessage model, update DomainCrawlResult (add urls_enqueued)
│   └── output_models.py            # MODIFIED — add skipped field to MarkdownResult
└── host.json                        # MODIFIED — batchSize: 4, maxDequeueCount: 5
```

**Structure Decision**: One new service file (`queue_service.py`), one new shared helper (`purge_helpers.py`). Two managers modified. Two model files updated. Function app trigger payload updated.
