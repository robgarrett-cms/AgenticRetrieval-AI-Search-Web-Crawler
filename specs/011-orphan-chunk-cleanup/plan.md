# Implementation Plan: Orphaned Search Index Chunk Cleanup

**Branch**: `011-orphan-chunk-cleanup` | **Date**: 2026-04-10 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/011-orphan-chunk-cleanup/spec.md`

## Summary

When URL content changes, the system currently upserts new chunks but never removes old ones, leaving orphaned documents in the search index. When stale URLs are removed, only blobs are deleted — index entries persist. This feature adds a **delete-first** strategy: on content change, delete all index entries (then blob) before reprocessing the URL from scratch; on stale cleanup, delete index entries alongside blob deletion. The `source_url` field (already `filterable=True`) is used to find index documents for deletion.

## Technical Context

**Language/Version**: Python 3.11+  
**Primary Dependencies**: `azure-search-documents` (SearchClient for filter-based query and delete), `azure-identity` (DefaultAzureCredential), `tenacity` (retry)  
**Storage**: Azure Blob Storage (markdown-output container), Azure AI Search (index with `source_url` filterable field)  
**Testing**: pytest with mocking of Azure SDK calls  
**Target Platform**: Azure Functions v4 (Python V2 programming model)  
**Project Type**: Serverless web-service (Azure Functions)  
**Performance Goals**: Index cleanup adds <10% overhead to re-indexing time per crawl cycle  
**Constraints**: Delete index entries before blob to ensure safe crash recovery; no new index schema fields  
**Scale/Scope**: Typically <1000 URLs per domain; deletions only on content change or stale removal

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | No new triggers. Delete logic lives in services/managers, not function_app.py |
| II. Python V2 Programming Model | ✅ PASS | No changes to function_app.py or trigger bindings |
| III. Managed Identity & Secure Configuration | ✅ PASS | Uses existing `DefaultAzureCredential` and env vars; no new secrets |
| IV. Minimal Dependencies | ✅ PASS | No new packages. `SearchClient` already available in `azure-search-documents` |
| V. Logging & Observability | ✅ PASS | All deletions logged with source_url, count, and timing per FR-006 |
| VI. SOLID Principles | ✅ PASS | New `delete_documents_by_url` lives in `search_indexer.py` (atomic ops). Orchestration in managers |
| VII. DRY | ✅ PASS | Single delete function reused by both content-change (crawl manager) and stale cleanup flows |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | Delete operations use retry with exponential backoff for transient errors |
| IX. Thread-Safety & Concurrency | ✅ PASS | SearchClient is thread-safe; cached at module level |
| X. Client Caching | ✅ PASS | SearchClient instantiated once at module level in search_indexer.py, reused |

**GATE RESULT**: ✅ All 10 principles pass. Proceeding to Phase 0.

## Project Structure

### Documentation (this feature)

```text
specs/011-orphan-chunk-cleanup/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py              # NO CHANGES — triggers unchanged
├── managers/
│   ├── domain_crawl_manager.py  # MODIFIED — content-change: delete index entries + blob before reprocess
│   │                            #           — stale cleanup: delete index entries alongside blob deletion
│   └── search_indexing_manager.py  # NO CHANGES — indexing pipeline unchanged
├── services/
│   ├── search_indexer.py        # MODIFIED — add delete_documents_by_url() + cached SearchClient
│   └── blob_service.py         # NO CHANGES — delete_markdown_blob() already exists
├── models/                      # NO CHANGES
└── prompts/                     # NO CHANGES
```

**Structure Decision**: Minimal footprint — one new function in `search_indexer.py`, modifications to `domain_crawl_manager.py` in two places (content-change flow and stale cleanup flow). No new files or modules needed.
