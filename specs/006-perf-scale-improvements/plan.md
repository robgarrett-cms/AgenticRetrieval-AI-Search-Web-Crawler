# Implementation Plan: Performance & Scalability Improvements

**Branch**: `006-perf-scale-improvements` | **Date**: 2026-03-20 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/006-perf-scale-improvements/spec.md`

**Note**: This plan documents code changes already implemented. All phases are complete.

## Summary

Replace the sequential URL processing loop with a queue-based fan-out pattern (Storage Queue), add thread-safe resource provisioning via double-checked locking, protect all Azure OpenAI and Search API calls with tenacity-based retry/backoff, fix search indexer bugs (dead `on_error` callback, wrong upsert method), batch API calls (embeddings 16/req, document push 100/req), cache Azure SDK clients at module level, and cap host.json concurrency settings for blob and queue triggers.

## Technical Context

**Language/Version**: Python 3.11  
**Primary Dependencies**: `azure-functions`, `azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`, `openai`, `tenacity`, `tiktoken`, `httpx`, `pydantic`  
**Storage**: Azure Blob Storage (containers: `url-input`, `markdown-output`), Azure Storage Queue (`url-processing`)  
**Testing**: `pytest`  
**Target Platform**: Azure Functions (Flex Consumption plan, Linux)  
**Project Type**: Serverless event-driven pipeline (Azure Functions v2 Python programming model)  
**Performance Goals**: 1,000 URLs processed without timeout; 150 concurrent indexing triggers without API throttling; UrlToMarkdown completes in <10s for 1,000 URLs  
**Constraints**: Default AOAI rate limits (~120K TPM / ~720 RPM); Azure Search 16MB request payload limit; Storage Queue 64KB message size limit; Flex Consumption 100 max instances  
**Scale/Scope**: 1,000 URLs per batch, 150 concurrent blob triggers, 5 concurrent per instance (blob), 1 message per invocation (queue)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|---|---|---|
| I. Event-Driven Blob Processing | **PASS** | Blob triggers retained for `UrlToMarkdown` and `MarkdownToSearchIndex`. New `ProcessSingleUrl` uses queue trigger (same event-driven pattern). `function_app.py` remains thin — delegates to managers. |
| II. Python V2 Programming Model | **PASS** | All functions use decorator-based definitions in `function_app.py`. Python 3.11. |
| III. Managed Identity & Secure Configuration | **PASS** | `DefaultAzureCredential` used for all Azure SDK clients. Queue name configurable via `URL_QUEUE_NAME` env var. No secrets in code. |
| IV. Minimal Dependencies | **PASS** | Two new packages added: `azure-storage-queue` (required for queue fan-out) and `tenacity` (required for retry logic). Both directly serve feature requirements. |
| V. Logging & Observability | **PASS** | All new functions and retry callbacks use structured `logging` with `extra` dicts. Retry attempts logged via `before_sleep` callbacks. |
| VI. SOLID Principles | **PASS** | `process_single_url()` extracted to manager (SRP). `enqueue_url_messages()` added to `blob_service.py` (SRP — same storage concern). Thread lock added to `search_setup.py` (SRP). No business logic in `function_app.py`. |
| VII. DRY | **PASS** | `process_single_url()` reused by both queue trigger and legacy `process_url_file()`. Retry patterns consistent across `enrichment_service`, `embedding_service`, `search_indexer`. Client caching pattern consistent across all services. |

**Gate result**: All 7 principles pass. No violations.

## Project Structure

### Documentation (this feature)

```text
specs/006-perf-scale-improvements/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
│   └── queue-message.md # URL queue message contract
├── checklists/
│   └── requirements.md  # Spec quality checklist
└── tasks.md             # Phase 2 output (via /speckit.tasks)
```

### Source Code (repository root)

```text
├── function_app.py                  # 4 functions: UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery
├── host.json                        # Queue batchSize=1, blob maxDegreeOfParallelism=5, maxDequeueCount=3
├── requirements.txt                 # Added: azure-storage-queue, tenacity
├── local.settings.sample.json       # Added: URL_QUEUE_NAME
├── managers/
│   ├── __init__.py                  # Updated exports
│   ├── url_processing_manager.py    # Added: enqueue_urls(), process_single_url(); refactored process_url_file()
│   ├── search_indexing_manager.py   # Added: _ensure_search_resources_with_retry() wrapper
│   └── search_query_manager.py      # Unchanged
├── services/
│   ├── __init__.py                  # Updated exports
│   ├── blob_service.py              # Added: enqueue_url_messages(), cached BlobServiceClient
│   ├── chunking_service.py          # Unchanged
│   ├── embedding_service.py         # Added: batching (16/req), retry, cached client
│   ├── enrichment_service.py        # Added: retry, token-based truncation, cached client
│   ├── markdown_converter.py        # Unchanged
│   ├── search_indexer.py            # Fixed: on_error wired, merge_or_upload, batching (100/req), retry
│   ├── search_setup.py              # Added: threading.Lock, fixed exception handling, cached client
│   ├── url_parser.py                # Unchanged
│   └── web_crawler.py               # Unchanged
├── models/                          # Unchanged
└── prompts/                         # Unchanged
```

**Structure Decision**: Existing layered architecture maintained. No new directories created. New code added to existing layers following the managers → services → models pattern established by the constitution.

## Complexity Tracking

No constitution violations to justify — all principles pass.
