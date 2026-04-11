# Tasks: Orphaned Search Index Chunk Cleanup

**Input**: Design documents from `/specs/011-orphan-chunk-cleanup/`
**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, contracts/

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

---

## Phase 1: Setup

**Purpose**: No new project scaffolding needed — this feature modifies two existing files only. Setup phase adds the shared service function that both user stories depend on.

- [x] T001 Add cached `SearchClient` instance at module level in `services/search_indexer.py` (thread-safe, lazy-initialized, using existing `_credential` and `SEARCH_ENDPOINT`/`SEARCH_INDEX_NAME` env vars)
- [x] T002 Implement `delete_documents_by_url(source_url: str) -> tuple[int, int]` in `services/search_indexer.py` — query index with OData filter `source_url eq '{escaped_url}'`, select only `id`, collect all matching document IDs, call `SearchClient.delete_documents()`, return `(deleted_count, failed_count)` per contract in `specs/011-orphan-chunk-cleanup/contracts/search-indexer-delete.md`
- [x] T003 Add `@retry` decorator to `delete_documents_by_url` in `services/search_indexer.py` — 3 attempts, exponential backoff (multiplier=1, min=2, max=30), retry on `HttpResponseError`, with `before_sleep` logging callback consistent with existing `_push_batch` pattern
- [x] T004 Add OData single-quote escaping in `delete_documents_by_url` in `services/search_indexer.py` — replace `'` with `''` in source_url before building the filter string to prevent OData injection

**Checkpoint**: `delete_documents_by_url` is ready for use by both user stories

---

## Phase 2: User Story 1 — Delete and Reprocess on Content Change (Priority: P1) 🎯 MVP

**Goal**: When a URL's content changes (hash mismatch), delete all existing index entries and blob first, then reprocess from scratch.

**Independent Test**: Index a URL producing 10 chunks → change content to produce 4 chunks → re-crawl → verify exactly 4 chunks in index, zero stale.

- [x] T005 [US1] Modify content-change branch in `crawl_domain()` in `managers/domain_crawl_manager.py` — when `old_hash != new_hash` and `old_hash is not None` (content changed, not first-time), call `delete_documents_by_url(url)` before `delete_markdown_blob(blob_name)` before `write_markdown_blob()`
- [x] T006 [US1] Add import of `delete_documents_by_url` from `services.search_indexer` in `managers/domain_crawl_manager.py`
- [x] T007 [US1] Add structured logging in content-change branch of `managers/domain_crawl_manager.py` — log source_url, deleted index count, deleted blob status, old_hash, new_hash using `extra` dict per Constitution Principle V
- [x] T008 [US1] Ensure first-time indexing (when `old_hash is None`) skips deletion and proceeds directly to `write_markdown_blob()` in `managers/domain_crawl_manager.py` — no delete call when blob doesn't exist yet

**Checkpoint**: Content-change delete-then-reprocess flow is working end-to-end

---

## Phase 3: User Story 2 — Delete Index Entries for Stale URLs (Priority: P2)

**Goal**: When stale blobs are deleted during crawl cleanup, also delete their search index entries.

**Independent Test**: Index a URL → run crawl where URL is not discovered → verify blob deleted AND zero index documents for that URL.

- [x] T009 [US2] Modify `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` — before each `delete_markdown_blob(blob_name)` call, read blob metadata to get source_url, then call `delete_documents_by_url(source_url)` to delete index entries first
- [x] T010 [US2] Add import of `read_blob_metadata` from `services.blob_service` in `managers/domain_crawl_manager.py` (if not already imported)
- [x] T011 [US2] Add structured logging in `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` — for each stale URL, log source_url, deleted index count, and blob deletion status
- [x] T012 [US2] Ensure stale index cleanup is skipped when `crawl_was_capped` is `True` in `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` — consistent with existing blob stale cleanup skip behavior (already handled by early return, but verify index delete is also guarded)

**Checkpoint**: Stale URL cleanup removes both blob and index entries

---

## Phase 4: User Story 3 — Accurate Chunk Count Logging (Priority: P3)

**Goal**: All deletion operations produce structured log entries with source URL and document counts.

**Independent Test**: Trigger content change → check logs for deletion count message; trigger stale cleanup → check logs for per-URL deletion count.

- [x] T013 [US3] Verify logging in `delete_documents_by_url()` in `services/search_indexer.py` outputs structured `extra` dict with `source_url`, `deleted_count`, `failed_count` — add warning-level log when `failed_count > 0` per contract
- [x] T014 [US3] Add aggregate stale cleanup summary log in `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` — after loop, log total stale URLs processed, total index documents deleted, total blob deletions
- [x] T015 [US3] Add aggregate content-change summary to `crawl_domain()` result logging in `managers/domain_crawl_manager.py` — include `pages_index_cleaned` count in the "Domain crawl completed" log entry

**Checkpoint**: All deletion operations are auditable via structured logs

---

## Phase 5: Polish & Cross-Cutting Concerns

**Purpose**: Error handling, edge case hardening, and graceful failure.

- [x] T016 [P] Add graceful error handling in content-change branch of `managers/domain_crawl_manager.py` — if `delete_documents_by_url` raises after retry exhaustion, log the error and still proceed to store new blob (FR-007: partial stale data is better than blocking the update)
- [x] T017 [P] Add graceful error handling in `cleanup_stale_blobs()` of `managers/domain_crawl_manager.py` — if `delete_documents_by_url` fails for one stale URL, log the error and continue processing remaining stale URLs
- [x] T018 [P] Add graceful handling in `cleanup_stale_blobs()` in `managers/domain_crawl_manager.py` — if `read_blob_metadata` raises `ResourceNotFoundError` (blob already deleted by another process), skip that blob gracefully and continue to the next stale blob

---

## Dependencies

```
T001 → T002 → T003, T004 (SearchClient must exist before delete function; retry and escaping can be parallel)
T002 → T005, T009 (delete function must exist before either user story uses it)
T005 → T006, T007, T008 (US1 core change first, then imports/logging/edge-case)
T009 → T010, T011, T012 (US2 core change first, then imports/logging/edge-case)
T005..T008 → T013..T015 (logging verification after both flows are implemented)
T005..T012 → T016..T018 (error handling after core flows work)
```

### Parallel Execution Opportunities

**Within Phase 1**: T003 and T004 can run in parallel after T002 is complete.

**Between Phase 2 and Phase 3**: US1 tasks (T005–T008) and US2 tasks (T009–T012) can run in parallel since they modify different functions in the same file (`crawl_domain` vs `cleanup_stale_blobs`).

**Within Phase 5**: T016, T017, and T018 can all run in parallel.

## Implementation Strategy

1. **MVP (Phase 1 + Phase 2)**: Implement `delete_documents_by_url` + content-change delete-then-reprocess. This alone eliminates the most common orphan scenario.
2. **Increment 2 (Phase 3)**: Add stale URL index cleanup. Completes the second orphan scenario.
3. **Increment 3 (Phase 4 + Phase 5)**: Logging polish and error hardening. Ensures production readiness.

**Total tasks**: 18  
**Estimated parallelizable**: 8 tasks (T003/T004, T005–T008 ∥ T009–T012, T016/T017/T018)
