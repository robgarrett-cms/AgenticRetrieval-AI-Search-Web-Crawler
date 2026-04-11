# Feature Specification: Crawl Queue Fan-Out Refactor

**Feature Branch**: `012-crawl-queue-fanout`  
**Created**: 2026-04-10  
**Status**: Draft  
**Input**: User description: "Refactor domain crawl to use queue fan-out pattern. The /api/crawl endpoint performs BFS link discovery only and enqueues each discovered URL. ProcessSingleUrl handles each URL independently. Stale cleanup runs after BFS discovery."

## Background

The current `/api/crawl` endpoint processes every URL **synchronously inline** — fetch, convert, hash check, delete-if-changed, and store blob — all within a single HTTP invocation. For a domain with 100 URLs and a 1-second crawl delay, the endpoint blocks for ~100+ seconds before responding.

The infrastructure for queue-based fan-out already exists (`url-processing` queue, `ProcessSingleUrl` queue trigger, `url_processing_manager.py`) but is not used by the domain crawl flow. This refactor splits the pipeline:

1. **Crawl endpoint (fast)**: BFS discovers URLs → enqueues each → returns immediately
2. **Queue workers (parallel)**: Each URL processed independently with content change detection
3. **Blob trigger (automatic)**: Indexing pipeline fires on blob writes as before

### Design Consideration: BFS Still Requires HTML Fetching

The crawl endpoint cannot discover links without fetching page HTML — links on depth-1 pages are only discoverable by parsing depth-0 HTML. The crawl step still fetches HTML for link extraction purposes, but the **heavy processing** (markdown conversion, enrichment, hash checking, blob storage, index deletion) moves entirely to the queue workers.

### Design Consideration: Stale Cleanup Timing

Stale cleanup (deleting blobs and index entries for URLs no longer discovered) requires the complete set of discovered URLs. Since BFS discovery runs fully within the crawl endpoint, the complete URL set is known at the end of step 1. Stale cleanup runs as part of the crawl endpoint **after** BFS completes and **after** all URLs are enqueued — before returning the response.

## Clarifications

### Session 2026-04-10

- Q: Should the queue worker replace or extend the existing `process_single_url()` logic? → A: Replace. The existing function was designed for the legacy flat-URL-list workflow. The refactored worker needs a unified pipeline (fetch → convert → hash check → delete-if-changed → store) that includes content change detection and the delete-first strategy from feature 011.
- Q: Should BFS discovery have a configurable timeout for slow domains? → A: Yes — add a configurable discovery timeout (`CRAWL_DISCOVERY_TIMEOUT_SECONDS` with a default of 300s). If exceeded, BFS stops, marks the crawl as capped, enqueues all URLs discovered so far, and skips stale cleanup.
- Q: What should the default max URL cap be, and what upper bound should be tested? → A: Default `CRAWL_MAX_URLS` is 300. The system must handle up to 1000 URLs per domain. Acceptance tests and success criteria reference both 300 (default) and 1000 (upper bound).
- Q: Should the default discovery timeout increase to accommodate 300–1000 page domains? → A: Yes — increase `CRAWL_DISCOVERY_TIMEOUT_SECONDS` default to 300s (5 minutes). Covers 300 default pages comfortably at ~0.5s/page and allows 600+ with fast responses. Operators can increase for 1000-page domains.

## Assumptions

- The existing `url-processing` Azure Storage Queue and `ProcessSingleUrl` queue trigger are already provisioned and functional.
- The `ProcessSingleUrl` function will be extended to include content hash checking and delete-if-changed logic (currently it only does fetch → convert → store).
- Queue message format will carry the URL and the crawl domain context needed for processing.
- The Azure Functions runtime handles queue scaling via `host.json` settings (`batchSize`, `maxDequeueCount`) — no custom scaling logic needed.
- The crawl delay (`CRAWL_DELAY_SECONDS`) is no longer enforced at the crawl endpoint level. Rate limiting of individual URL processing is controlled by queue concurrency settings in `host.json`.
- The existing content change detection (hash check), delete-first strategy (from feature 011), and blob trigger indexing pipeline are preserved without modification.

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Fast Crawl Endpoint with Queue Fan-Out (Priority: P1)

An operator calls `POST /api/crawl` and the endpoint discovers all URLs via BFS (fetching HTML to extract links), enqueues each discovered URL to the processing queue, and returns immediately with a summary of discovered and enqueued URLs. The operator does not wait for all URLs to be processed.

**Why this priority**: This is the core value — decoupling URL discovery from URL processing eliminates the long-blocking HTTP call and enables parallel processing of URLs across multiple queue worker instances.

**Independent Test**: Can be fully tested by calling `/api/crawl` with a domain containing 50 pages and verifying (1) the response returns in seconds (not minutes), (2) 50 queue messages appear in the `url-processing` queue, and (3) all 50 URLs are eventually processed into markdown blobs.

**Acceptance Scenarios**:

1. **Given** a seed domain with 20 discoverable pages at depth ≤ 2, **When** `POST /api/crawl` is called, **Then** the endpoint returns within seconds with a response listing 20 discovered URLs and confirming 20 messages enqueued.
2. **Given** the crawl endpoint has enqueued 20 URLs, **When** the queue workers process them, **Then** each URL is fetched, converted to markdown, hash-checked, and stored as a blob (triggering the indexing pipeline).
3. **Given** a seed domain with 1000 pages and a max URL cap of 300 (default), **When** `POST /api/crawl` is called, **Then** only 300 URLs are discovered and enqueued, and the response indicates the crawl was capped.
4. **Given** a seed domain with 500 pages and `CRAWL_MAX_URLS` overridden to 1000, **When** `POST /api/crawl` is called, **Then** all 500 URLs are discovered and enqueued (under the 1000 cap).
5. **Given** a URL that was previously processed and has not changed (hash match), **When** the queue worker picks it up, **Then** the URL is skipped (no blob write, no indexing).
6. **Given** a URL that was previously processed and its content has changed (hash mismatch), **When** the queue worker picks it up, **Then** the old index entries and blob are deleted first, then the new blob is stored.
7. **Given** a URL being processed for the first time, **When** the queue worker picks it up, **Then** the URL is processed normally with no deletion step.

---

### User Story 2 — Stale Cleanup After Discovery (Priority: P2)

After BFS discovery completes and all URLs are enqueued, the crawl endpoint identifies stale URLs (previously crawled but no longer discovered) and deletes their blobs and search index entries. Stale cleanup runs synchronously within the crawl endpoint before returning the response.

**Why this priority**: Without stale cleanup at discovery time, removed pages would persist in storage and the search index until manually cleaned. This must happen when the full URL set is known — which is at the end of BFS discovery, before the endpoint returns.

**Independent Test**: Can be tested by indexing a domain with 10 URLs, removing 3 pages from the domain, re-running `/api/crawl`, and verifying the 3 stale blobs and their index entries are deleted.

**Acceptance Scenarios**:

1. **Given** 10 URLs were previously crawled and 3 are no longer discovered, **When** BFS completes, **Then** the crawl endpoint deletes the 3 stale blobs and their search index entries before returning the response.
2. **Given** the crawl was capped (max URL limit reached), **When** stale cleanup would normally run, **Then** stale cleanup is skipped because the discovered set is incomplete.
3. **Given** stale cleanup deletes blobs and index entries, **When** the crawl endpoint returns, **Then** the response includes a count of stale URLs cleaned up.

---

### User Story 3 — Queue Worker Parallel Processing (Priority: P3)

Multiple queue worker instances process URLs in parallel, controlled by `host.json` concurrency settings. Each worker independently fetches, converts, checks hashes, and stores blobs. The system handles duplicate queue messages gracefully via content hash idempotency.

**Why this priority**: Parallel processing is the key performance benefit of the fan-out pattern, but the basic functionality (US1 + US2) works even with single-worker sequential processing. Tuning parallelism is an operational concern.

**Independent Test**: Can be tested by enqueuing 50 URLs, configuring `batchSize > 1` in `host.json`, and verifying multiple URLs are processed concurrently (observable via overlapping log timestamps).

**Acceptance Scenarios**:

1. **Given** 50 URLs are enqueued and `host.json` allows batch processing, **When** queue workers run, **Then** multiple URLs are processed in parallel across worker instances.
2. **Given** a queue message is dequeued but processing fails (transient error), **When** the message becomes visible again, **Then** the queue worker retries and the content hash check ensures idempotent processing.
3. **Given** the same URL appears in the queue twice (duplicate message), **When** both are processed, **Then** the second processing finds the hash unchanged and skips without error.

---

### Edge Cases

- What happens if the crawl endpoint crashes after enqueuing some URLs but before completing BFS? The already-enqueued URLs are processed by queue workers. On the next crawl invocation, BFS runs again from scratch and re-enqueues any missing URLs. Already-processed URLs will be hash-matched and skipped.
- What happens if a queue worker fails to process a URL? The Azure Functions runtime retries the message (configurable via `maxDequeueCount` in `host.json`). After max retries, the message moves to the poison queue for manual inspection.
- What happens if the crawl endpoint crashes after enqueuing URLs but before stale cleanup? Stale content persists until the next successful crawl run. This is acceptable — stale data is a temporary state, not data loss.
- What happens if two crawl runs overlap (e.g., operator triggers `/api/crawl` while queue workers from a previous crawl are still running)? Queue workers are idempotent via content hash checking. The second BFS may re-enqueue URLs already in the queue; the duplicate processing will detect unchanged content and skip. Stale cleanup in the second run may be slightly aggressive but is safe.
- What happens if the queue message format changes between deployments? Queue messages from a previous deployment version may fail to parse. The poison queue captures these. A clean queue drain before deployment avoids this.
- What happens if BFS discovery exceeds the configured timeout? Discovery stops, the crawl is marked as capped, all URLs discovered so far are enqueued, and stale cleanup is skipped. The response indicates the timeout was hit.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The crawl endpoint (`POST /api/crawl`) MUST perform BFS link discovery by fetching HTML and extracting same-domain links, respecting depth and max URL limits.
- **FR-002**: The crawl endpoint MUST enqueue each discovered URL as a message to the `url-processing` queue.
- **FR-003**: The crawl endpoint MUST return immediately after enqueuing all URLs and completing stale cleanup, without waiting for queue workers to finish processing.
- **FR-004**: The crawl endpoint response MUST include: count of discovered URLs, count of enqueued URLs, count of stale URLs cleaned up, and whether the crawl was capped.
- **FR-005**: The `ProcessSingleUrl` queue trigger MUST process each URL independently: fetch HTML, convert to markdown, compute content hash, and apply the delete-first strategy for changed content.
- **FR-006**: The `ProcessSingleUrl` queue trigger MUST skip unchanged URLs (hash match) without writing a blob or triggering indexing.
- **FR-007**: The `ProcessSingleUrl` queue trigger MUST delete all search index entries and then the blob before storing a new blob when content has changed (hash mismatch on a previously processed URL).
- **FR-008**: Stale cleanup MUST run within the crawl endpoint after BFS completes and MUST delete both blobs and search index entries for URLs no longer discovered.
- **FR-009**: Stale cleanup MUST be skipped when the crawl was capped (max URL limit reached).
- **FR-010**: The queue message MUST carry sufficient context for the worker to process the URL (URL string, source domain, and any metadata needed for blob naming).
- **FR-011**: The system MUST NOT enforce crawl delay (`time.sleep`) at the crawl endpoint level — rate limiting is handled by queue concurrency settings.
- **FR-012**: The crawl endpoint MUST still fetch HTML during BFS discovery (link extraction requires parsing each page) but MUST NOT perform markdown conversion, hash checking, or blob storage.
- **FR-013**: The existing `MarkdownToSearchIndex` blob trigger pipeline MUST remain unchanged.
- **FR-014**: The crawl endpoint MUST enforce a configurable discovery timeout. If BFS exceeds the timeout, discovery stops, the crawl is marked as capped, all URLs discovered so far are enqueued, and stale cleanup is skipped.

### Key Entities

- **Crawl Discovery Result**: The output of the BFS discovery phase — a set of discovered URLs, the count of enqueued messages, stale cleanup stats, and whether the crawl was capped. Returned as the HTTP response.
- **URL Queue Message**: A message in the `url-processing` queue containing the URL to process and domain context (seed domain, blob name prefix). Consumed by `ProcessSingleUrl`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The `/api/crawl` endpoint returns in under 60 seconds for a domain with up to 300 discoverable pages that respond within the discovery timeout. For domains up to 1000 pages, the configurable timeout caps the maximum wait.
- **SC-002**: All discovered URLs are processed into markdown blobs within 15 minutes of being enqueued (for up to 300 URLs with default concurrency; up to 1000 URLs with increased `batchSize`).
- **SC-003**: Zero data loss — every discovered URL either produces a blob (new/changed) or is correctly skipped (unchanged hash).
- **SC-004**: Stale URLs are cleaned from both storage and the search index during the same crawl cycle they are detected as missing.
- **SC-005**: Queue workers are idempotent — duplicate messages for the same URL produce the same end state with no errors or data corruption.
