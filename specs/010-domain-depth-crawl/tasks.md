# Tasks: Domain-Depth Crawl with Content Change Detection

**Input**: Design documents from `specs/010-domain-depth-crawl/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: Not explicitly requested in the feature specification — test tasks are omitted.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

**Updated 2026-04-09**: Default `CRAWL_MAX_DEPTH` changed from 1 to 2 across all settings, code, and infra. Depth 2 means pages 2 levels deep from the seed are fetched (depth 0 = seed, depth 1 = links from seed, depth 2 = links from depth-1 pages).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Add new application settings, create new Pydantic models shared across stories

- [x] T001 Add `CRAWL_DOMAINS`, `CRAWL_MAX_DEPTH` (default 2), `CRAWL_DELAY_SECONDS`, `CRAWL_MAX_URLS` settings to local.settings.sample.json
- [x] T002 [P] Create CrawlConfig (with max_urls field), DomainCrawlResult, and DiscoveredUrl Pydantic models in models/crawl_models.py

**Checkpoint**: Settings and data models available for all subsequent phases

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core services that MUST be complete before ANY user story can be implemented

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [x] T003 Implement `normalize_url(base_url, href)` function in services/link_discovery_service.py — resolve relative URLs via `urljoin`, strip fragments, lowercase scheme/netloc, reject non-http(s) and `javascript:`/`mailto:`/`data:` schemes (FR-008, FR-009)
- [x] T004 [P] Implement `discover_links(html, base_url, seed_domain, seed_path_prefix)` function in services/link_discovery_service.py — use BeautifulSoup `find_all("a")` to extract hrefs, normalize each via `normalize_url`, filter to same-domain only using exact domain match, reject URLs outside seed path prefix when seed URL includes a path (FR-003, FR-005, FR-005a)
- [x] T005 [P] Implement `compute_content_hash(markdown_content)` function in services/content_hash_service.py — return SHA-256 hex digest of markdown string (FR-010)
- [x] T006 [P] Implement `get_stored_hash(blob_name)` function in services/content_hash_service.py — read `content_hash` from blob metadata in output container, return None if blob or metadata missing (FR-012)
- [x] T007 [P] Add `delete_markdown_blob(blob_name)` function to services/blob_service.py — delete a blob from the output container (FR-020)
- [x] T008 [P] Add `list_blobs_by_prefix(prefix)` function to services/blob_service.py — list blob names in output container matching a name prefix, return list of blob names (FR-020)

**Checkpoint**: Foundation ready — all services needed by user stories are available

---

## Phase 3: User Story 1 — Domain-Scoped Crawl with Depth Limit (Priority: P1) 🎯 MVP

**Goal**: Crawl a seed domain, discover same-domain links via BFS up to configurable depth, fetch and store each page as markdown

**Independent Test**: Provide a seed domain with known link structure → verify only same-domain pages within depth limit (default 2) are fetched and stored as markdown blobs in output container

### Implementation for User Story 1

- [x] T009 [US1] Implement `crawl_domain(config: CrawlConfig)` BFS orchestrator in managers/domain_crawl_manager.py — use `collections.deque` with `(url, depth)` tuples, track visited URLs in a `set()`, enforce `max_depth`, `delay_seconds` via `time.sleep()`, and `max_urls` cap (stop BFS when processed count reaches limit), call `fetch_url()` → `convert_html_to_markdown()` → `discover_links()` → `write_markdown_blob()` for each page, collect DomainCrawlResult counters (FR-001 through FR-009, FR-017, FR-018, FR-019, FR-022)
- [x] T010 [US1] Implement `parse_crawl_config(req_body, env)` in managers/domain_crawl_manager.py — parse `CRAWL_DOMAINS` JSON array, `CRAWL_MAX_DEPTH` (default 2), `CRAWL_DELAY_SECONDS`, `CRAWL_MAX_URLS` from environment with optional request body overrides per http-trigger contract (FR-001, FR-002, FR-022)
- [x] T011 [US1] Implement `run_crawl(configs: list[CrawlConfig])` in managers/domain_crawl_manager.py — iterate over configs, call `crawl_domain()` per seed, aggregate results into response dict matching http-trigger contract response shape
- [x] T012 [US1] Add `DomainCrawl` HTTP trigger function in function_app.py — `POST /api/crawl`, auth_level=FUNCTION, parse request body, delegate to `parse_crawl_config()` + `run_crawl()`, return JSON response with 200/400/500 per http-trigger contract (FR-021)
- [x] T013 [US1] Add structured logging throughout managers/domain_crawl_manager.py — log crawl start, each URL fetched, each URL skipped (out-of-domain, exceeds depth), each URL failed, crawl completion with DomainCrawlResult counters (FR-016, FR-017, FR-018)

**Checkpoint**: `POST /api/crawl` discovers and processes all in-scope pages for configured domains. Fully functional MVP.

---

## Phase 4: User Story 2 — Content Change Detection (Priority: P2)

**Goal**: Skip re-processing URLs whose markdown content has not changed since the last crawl; update hash when content changes

**Independent Test**: Run crawl → run again immediately → verify `pages_skipped_unchanged` matches page count and `pages_processed` is 0. Then change a page's content → run again → verify that page is re-processed.

### Implementation for User Story 2

- [x] T014 [US2] Modify `write_markdown_blob()` call in managers/domain_crawl_manager.py to include `content_hash` in blob metadata alongside existing `source_url` metadata (FR-011, FR-014)
- [x] T015 [US2] Add content hash check in `crawl_domain()` BFS loop in managers/domain_crawl_manager.py — after `convert_html_to_markdown()`, call `compute_content_hash()`, then `get_stored_hash()` via blob name from `url_to_blob_name()`; if hashes match, skip `write_markdown_blob()` and increment `pages_skipped_unchanged` counter; if different or missing, proceed to write and increment `pages_processed` (FR-010, FR-012, FR-013)
- [x] T016 [US2] Add structured logging for content hash skip/update events in managers/domain_crawl_manager.py — log URL, old hash (if any), new hash, and skip/update decision (FR-016)

**Checkpoint**: Re-crawl skips unchanged pages. Changed pages are re-processed with updated hash.

---

## Phase 5: User Story 3 — Old Code Removal (Priority: P3)

**Goal**: Remove the legacy URL text-file input mechanism entirely — no fallback, no backward compatibility

**Independent Test**: Verify that `UrlToMarkdown` blob trigger no longer exists in `function_app.py`, `models/input_models.py` is deleted, `services/url_parser.py` is deleted, and `enqueue_urls()` is removed from `managers/url_processing_manager.py`.

### Implementation for User Story 3

- [x] T017 [P] [US3] Remove the `UrlToMarkdown` blob trigger function from function_app.py (FR-015)
- [x] T018 [P] [US3] Remove `enqueue_urls()` function from managers/url_processing_manager.py — keep `process_single_url()` intact (FR-015)
- [x] T019 [P] [US3] Delete models/input_models.py entirely — remove UrlEntry, SkippedLine, UrlFileInput models (FR-015)
- [x] T020 [P] [US3] Delete services/url_parser.py entirely — remove `parse_url_file()` function (FR-015)
- [x] T021 [US3] Remove unused imports referencing deleted modules from managers/url_processing_manager.py and function_app.py (FR-015)
- [x] T022 [US3] Update models/__init__.py to remove imports of deleted models from input_models.py (FR-015)

**Checkpoint**: No trace of the legacy .txt file mechanism exists. Only domain-depth crawl path remains.

---

## Phase 6: Stale Content Cleanup

**Purpose**: Delete markdown blobs for pages no longer discovered during a crawl  
**Note**: Implements FR-020 as a separate phase for incremental delivery. Could alternatively be folded into US1 (Phase 3).

- [x] T023 Implement `cleanup_stale_blobs(seed_domain, discovered_urls, crawl_was_capped)` in managers/domain_crawl_manager.py — if `crawl_was_capped` is True, skip cleanup entirely and log that stale cleanup was skipped due to max URL cap; otherwise use `list_blobs_by_prefix()` with domain-derived prefix from `url_to_blob_name()`, compare against set of blob names for discovered URLs, call `delete_markdown_blob()` for orphans, return count of deleted blobs (FR-020)
- [x] T024 Integrate `cleanup_stale_blobs()` call into `crawl_domain()` after BFS loop completes — pass discovered URL set and a boolean indicating whether the max_urls cap was reached, update `pages_deleted_stale` counter in DomainCrawlResult (FR-020)
- [x] T025 Add structured logging for stale cleanup in managers/domain_crawl_manager.py — log each deleted blob name and total count

**Checkpoint**: Re-crawl removes markdown for pages no longer on the site. AI Search indexer handles index cleanup.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Settings update, final validation

- [x] T026 [P] Update local.settings.json to add CRAWL_DOMAINS, CRAWL_MAX_DEPTH (default 2), CRAWL_DELAY_SECONDS, CRAWL_MAX_URLS with sample values
- [x] T027 [P] Update deploy/infra/main.bicep and deploy/infra/modules/functionapp.bicep `crawlMaxDepth` parameter default from 1 to 2
- [x] T029 Create docs/azure-deployment.md — one-command deployment guide with prerequisites, deploy/teardown commands, parameters, troubleshooting
- [x] T028 Run quickstart.md validation — start function app, trigger crawl via `POST /api/crawl`, verify response shape matches contract, verify markdown blobs created in output container

**Checkpoint**: Feature complete and validated end-to-end.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Phase 1 (models must exist) — BLOCKS all user stories
- **User Story 1 (Phase 3)**: Depends on Phase 2 — core crawl functionality
- **User Story 2 (Phase 4)**: Depends on Phase 3 — modifies crawl loop to add hash checks
- **User Story 3 (Phase 5)**: Can start after Phase 3 — independent of Phase 4
- **Stale Cleanup (Phase 6)**: Depends on Phase 2 (blob service functions) and Phase 3 (crawl_domain exists)
- **Polish (Phase 7)**: Depends on all previous phases

### User Story Dependencies

- **User Story 1 (P1)**: Depends only on Foundational — standalone MVP
- **User Story 2 (P2)**: Depends on US1 — modifies the crawl loop created in US1
- **User Story 3 (P3)**: Can start after US1 — removal is independent of content hash logic

### Within Each User Story

- Models before services
- Services before managers
- Managers before function triggers
- Core implementation before logging/polish

### Parallel Opportunities

**Within Phase 2 (Foundational):**
```
T003 normalize_url (must complete before T004)
  ↓
T004 discover_links
T005 compute_content_hash     ← parallel with T004
T006 get_stored_hash           ← parallel with T004
T007 delete_markdown_blob      ← parallel with T004
T008 list_blobs_by_prefix      ← parallel with T004
```

**Within Phase 5 (US3 — Old Code Removal):**
```
T017 Remove UrlToMarkdown trigger  ← parallel
T018 Remove enqueue_urls()         ← parallel
T019 Delete input_models.py        ← parallel
T020 Delete url_parser.py          ← parallel
  ↓ (all complete)
T021 Remove unused imports
T022 Update __init__.py
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001–T002)
2. Complete Phase 2: Foundational (T003–T008)
3. Complete Phase 3: User Story 1 (T009–T013)
4. **STOP and VALIDATE**: `POST /api/crawl` → verify markdown blobs for in-scope pages only
5. Deploy/demo if ready — crawl works without change detection or cleanup

### Incremental Delivery

1. Setup + Foundational → Foundation ready
2. Add User Story 1 → Test independently → Deploy (MVP — domain crawl works!)
3. Add User Story 2 → Test independently → Deploy (unchanged pages skipped)
4. Add Stale Cleanup → Test independently → Deploy (orphan blobs removed)
5. Add User Story 3 → Test independently → Deploy (legacy code gone)
6. Polish → Final validation → Feature complete
