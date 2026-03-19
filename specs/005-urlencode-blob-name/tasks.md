# Tasks: Source URL Blob Metadata

**Input**: Design documents from `/specs/005-urlencode-blob-name/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2)
- Include exact file paths in descriptions

---

## Phase 1: Setup

**Purpose**: No new files or dependencies needed. This feature modifies existing files only.

- [X] T001 Verify `azure-storage-blob` is in requirements.txt (already present — confirm version supports `metadata` param in `upload_blob`)

---

## Phase 2: User Story 1 — Source URL Stored as Blob Metadata (Priority: P1) 🎯 MVP

**Goal**: When URLs are crawled and converted to markdown, the output blob carries a `source_url` metadata property containing the original URL.

**Independent Test**: Process a URL through the pipeline and verify the output blob has `source_url` metadata matching the original URL.

### Implementation for User Story 1

- [X] T002 [US1] Add `source_url` parameter to `write_markdown_blob` and pass it as `metadata={"source_url": source_url}` to `upload_blob` in services/blob_service.py
- [X] T003 [US1] Update `write_markdown_blob` call in `process_url_file` to pass `url_str` as the `source_url` argument in managers/url_processing_manager.py
- [X] T004 [US1] Add structured log field `source_url` to the "Markdown blob written" log entry in services/blob_service.py

**Checkpoint**: At this point, all newly written markdown blobs will have `source_url` metadata. Verify by uploading a URL file and checking the output blob metadata in Azure Storage Explorer.

---

## Phase 3: User Story 2 — Search Indexer Reads Source URL from Blob Metadata (Priority: P2)

**Goal**: The search indexing pipeline reads `source_url` from blob metadata instead of deriving it from the blob file name.

**Independent Test**: Index a blob with `source_url` metadata and verify the search index document contains the original URL.

### Implementation for User Story 2

- [X] T005 [US2] Add `read_blob_metadata` function to services/blob_service.py that reads metadata from a blob by name using `_get_blob_service_client().get_blob_client(container, blob_name).get_blob_properties().metadata`
- [X] T006 [US2] Update `process_markdown_to_index` in managers/search_indexing_manager.py to call `read_blob_metadata(source_file_name)` and use `metadata["source_url"]` instead of `source_file_name.removesuffix(".md")`
- [X] T007 [US2] Add structured log field for the resolved `source_url` in the "Indexing complete" log entry in managers/search_indexing_manager.py

**Checkpoint**: At this point, the full pipeline — URL crawl → markdown blob with metadata → search index with original URL — is complete. Verify end-to-end by uploading a URL file and checking the search index `source_url` field.

---

## Phase 4: Polish & Cross-Cutting Concerns

**Purpose**: Final cleanup

- [X] T008 Run quickstart.md validation — end-to-end test per specs/005-urlencode-blob-name/quickstart.md

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **User Story 1 (Phase 2)**: Depends on Phase 1 — standalone, no other story dependencies
- **User Story 2 (Phase 3)**: Depends on Phase 1 — can run in parallel with US1 (different files) but logically depends on US1 for end-to-end validation
- **Polish (Phase 4)**: Depends on Phase 2 and Phase 3

### Within Each User Story

- T002 before T003 (service must accept param before manager passes it)
- T004 can run after T002
- T005 before T006 (service function must exist before manager calls it)
- T007 can run after T006

### Parallel Opportunities

- T002 and T005 can run in parallel (different functions in different sections of blob_service.py)
- T004 and T003 can run in parallel after T002 (different files)

---

## Parallel Example: User Story 1 + User Story 2

```
# Step 1: Both service-layer changes in parallel
T002: Add source_url param to write_markdown_blob in services/blob_service.py
T005: Add read_blob_metadata function to services/blob_service.py

# Step 2: Both manager-layer changes in parallel (after their service dependency)
T003: Update url_processing_manager.py (after T002)
T006: Update search_indexing_manager.py (after T005)

# Step 3: Logging changes in parallel (after their respective managers)
T004: Log source_url in blob_service.py (after T002)
T007: Log source_url in search_indexing_manager.py (after T006)

# Step 4: End-to-end validation
T008: Run quickstart validation
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001)
2. Complete Phase 2: User Story 1 (T002–T004)
3. **STOP and VALIDATE**: Verify blob metadata is written correctly
4. Continue to Phase 3: User Story 2 (T005–T007) if MVP is validated

### Incremental Delivery

1. T001 → Confirm dependencies
2. T002–T004 → Blobs now carry `source_url` metadata (MVP!)
3. T005–T007 → Search index now uses original URLs
4. T008 → End-to-end validation

---

## Notes

- No new files created — all changes are to existing services/managers
- No Pydantic model changes needed
- No `function_app.py` changes needed (blob name is already passed to the indexing manager)
- No new dependencies — `azure-storage-blob` already in requirements.txt
- Per research.md R1: use `metadata` param of `upload_blob` (atomic, single HTTP call)
- Per research.md R2: use `BlobClient.get_blob_properties()` to read metadata (func.InputStream doesn't expose it)
- Per research.md R4: no backward compatibility — read metadata unconditionally
