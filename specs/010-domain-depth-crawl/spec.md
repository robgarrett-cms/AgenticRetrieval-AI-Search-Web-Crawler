# Feature Specification: Domain-Depth Crawl with Content Change Detection

**Feature Branch**: `010-domain-depth-crawl`  
**Created**: 2026-04-06  
**Status**: Draft  
**Input**: User description: "Crawl all URLs inside a domain (from settings) including the domain page, up to a configurable depth (from settings). Detect content changes via hashing to skip re-processing unchanged URLs. No backward compatibility — old code must be removed."

## Clarifications

### Session 2026-04-06

- Q: Should subdomains (e.g., `sub.abc.gov`) be treated as in-scope when the seed is `abc.gov`? → A: No — exact domain match only. `sub.abc.gov` is only crawled if explicitly listed as a seed domain.
- Q: Should URL query parameters be preserved or stripped for deduplication? → A: Preserve — `?lang=en` and `?lang=fr` are treated as different pages. Content hash check still skips unchanged content on re-crawl.
- Q: Should the crawler enforce a delay between requests to the same domain? → A: Yes — configurable delay per domain via application settings.
- Q: Should stale pages (previously crawled but no longer discovered) be cleaned up? → A: Yes — delete the stored markdown. The AI Search knowledge source indexer handles search index cleanup automatically.
- Q: How should the domain-depth crawl be triggered? → A: HTTP trigger — operator calls an API endpoint to start a crawl on demand.
- Q: Should there be a maximum number of URLs processed per crawl run? → A: Yes — configurable via application settings with a default of 100.

### Session 2026-04-09

- Q: What should the depth limit be in the User Story 1 example? → A: Depth 2 — fetch pages up to 2 levels deep from the seed (depth 0 = seed, depth 1 = links from seed, depth 2 = links from depth-1 pages). Depth 3 and beyond are skipped.

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Domain-Scoped Crawl with Depth Limit (Priority: P1)

An operator provides one or more seed domains and a maximum crawl depth via application settings. When a crawl is triggered, the system fetches the domain's root page, discovers all links on that page that belong to the **same domain**, and processes each discovered page — repeating the link discovery process up to the configured depth limit. Pages outside the domain or deeper than the configured depth are ignored.

**Example** (depth = 2):
- `abc.gov` → fetched (seed page, depth 0)
- `abc.gov/page1` → fetched (discovered on seed page, depth 1)
- `abc.gov/page2` → fetched (discovered on seed page, depth 1)
- `abc.gov/page1/page1.1` → fetched (discovered on page1, depth 2)
- `abc.gov/page1/page1.1/page2` → **skipped** (depth 3, exceeds limit)
- `xyz.gov` → **skipped** (different domain)

**Why this priority**: This is the core value of the feature — replacing the current flat-URL-list model with automatic domain-scoped discovery, eliminating the need for operators to manually enumerate every page.

**Independent Test**: Can be fully tested by providing a seed domain with known link structure and verifying that only same-domain pages within the depth limit are fetched and stored as markdown.

**Acceptance Scenarios**:

1. **Given** a seed domain `abc.gov` and depth setting of 2, **When** the crawl is triggered, **Then** the system fetches `abc.gov` (depth 0), discovers and fetches `abc.gov/page1` and `abc.gov/page2` (depth 1), discovers and fetches `abc.gov/page1/page1.1` (depth 2), and stores all four markdown outputs.
2. **Given** a seed domain `abc.gov` and depth setting of 2, **When** the crawl discovers `abc.gov/page1/page1.1/page2` (depth 3), **Then** that URL is not fetched or stored.
3. **Given** a seed domain `abc.gov`, **When** the crawl discovers a link to `xyz.gov`, **Then** that URL is not fetched or stored because it belongs to a different domain.
4. **Given** a seed domain `abc.gov` and depth setting of 0, **When** the crawl is triggered, **Then** only the seed page `abc.gov` is fetched and stored (no link discovery).
5. **Given** multiple seed domains in configuration, **When** the crawl runs, **Then** each domain is crawled independently with its own depth limit applied.
6. **Given** a seed domain with 200 in-scope pages and a max URL setting of 100, **When** the crawl is triggered, **Then** only the first 100 discovered URLs are processed and the crawl stops for that domain.
7. **Given** a seed domain `https://abc.gov/docs` and depth setting of 2, **When** the crawl discovers `https://abc.gov/other/page`, **Then** that URL is not fetched or stored because it is outside the seed path prefix `/docs`.

---

### User Story 2 — Content Change Detection (Priority: P2)

When the system encounters a URL that has already been processed previously, it computes a content hash of the newly fetched page and compares it to the hash stored from the prior run. If the content is unchanged, the URL is skipped (no re-conversion, no re-storage, no re-indexing). If the content has changed, the URL proceeds through the full processing pipeline and the stored hash is updated.

**Why this priority**: Avoids redundant processing on repeated crawls, saving compute and storage costs. Depends on Story 1 to supply the URLs to check.

**Independent Test**: Can be tested by processing a URL, running the crawl again without changing the page, and verifying the URL is skipped. Then changing the page content and verifying it is re-processed.

**Acceptance Scenarios**:

1. **Given** a URL was previously processed and its content has not changed, **When** the same URL is encountered during a new crawl, **Then** the system skips processing and logs that the URL was unchanged.
2. **Given** a URL was previously processed and its content has changed, **When** the same URL is encountered during a new crawl, **Then** the system re-processes the URL, stores the updated markdown, and updates the stored hash.
3. **Given** a URL that has never been processed before, **When** it is encountered for the first time, **Then** the system processes it normally and stores a hash of its content for future comparison.

---

### User Story 3 — Old Code Removal (Priority: P3)

The legacy flat-URL-list input mechanism (text files containing explicit URL lists uploaded to the input blob container) is fully removed. The domain-depth crawl replaces it entirely. There is no fallback or dual-mode operation.

**Why this priority**: Clean codebase with a single crawl mechanism. Depends on Stories 1 and 2 being complete so there is a working replacement before removal.

**Independent Test**: Can be tested by verifying that uploading a .txt file of URLs no longer triggers any processing, and that the only way to initiate a crawl is via domain settings.

**Acceptance Scenarios**:

1. **Given** the new domain-depth crawl is deployed, **When** a user inspects the codebase, **Then** the old URL text-file parsing logic, URL file input model, and related blob trigger for .txt files no longer exist.
2. **Given** the new system is running, **When** an operator needs to crawl a website, **Then** they configure the domain and depth in application settings (not by uploading a text file).

---

### Edge Cases

- What happens when a discovered link is a relative URL? The system must resolve it to an absolute URL using the parent page's base URL before applying domain and depth checks.
- What happens when a page returns an HTTP error (4xx/5xx) during link discovery? The page is skipped, the error is logged, and crawling continues with remaining discovered URLs.
- What happens when the crawl discovers a circular link (page A links to page B which links to page A)? The system must track already-visited URLs within a crawl run to avoid infinite loops.
- What happens when a discovered URL has query parameters or fragments? The system must normalize URLs (strip fragments, optionally canonicalize query parameters) before deduplication.
- What happens when the seed domain includes a path (e.g., `abc.gov/docs`)? Only URLs under that path prefix are considered in-scope.
- What happens when the page content is empty or the fetch times out? The URL is skipped with appropriate logging; the content hash is not stored.
- What happens when a previously stored hash is missing or corrupted? The system treats the URL as new and processes it fully.
- What happens when a previously crawled page is no longer discovered in a new crawl (removed from site or no longer linked)? The system deletes the stored markdown; the AI Search indexer handles search index cleanup.
- What happens when the maximum URL count is reached mid-crawl? The BFS stops processing new URLs for that domain, logs that the limit was reached, and proceeds to stale cleanup with only the URLs discovered so far.
- What happens with stale cleanup when the max URL cap was reached? Stale cleanup MUST be skipped for that domain because the discovered URL set is incomplete — deleting blobs for undiscovered (but still valid) pages would cause data loss. A log message indicates stale cleanup was skipped due to the cap.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST accept one or more seed domains via application settings.
- **FR-002**: System MUST accept a maximum crawl depth via application settings (integer, minimum 0, default 2).
- **FR-003**: System MUST fetch the seed domain page and discover all same-domain hyperlinks on that page.
- **FR-004**: System MUST recursively discover and fetch same-domain links up to the configured depth limit.
- **FR-005**: System MUST reject (not fetch) any discovered URL that belongs to a different domain than the seed. Domain matching is exact — `sub.abc.gov` is not in-scope when the seed is `abc.gov`; subdomains must be listed as separate seed domains to be crawled.
- **FR-005a**: When the seed URL includes a path (e.g., `https://abc.gov/docs`), only URLs under that path prefix are considered in-scope. URLs on the same domain but outside the path prefix are rejected.
- **FR-006**: System MUST reject (not fetch) any discovered URL whose depth relative to the seed exceeds the configured maximum.
- **FR-007**: System MUST track visited URLs within a single crawl run to prevent duplicate visits and avoid infinite loops caused by circular links.
- **FR-008**: System MUST resolve relative URLs to absolute URLs using the parent page's base URL.
- **FR-009**: System MUST normalize discovered URLs (strip fragments, consistent trailing-slash handling) before deduplication. Query parameters MUST be preserved — URLs differing only by query parameters are treated as distinct pages.
- **FR-010**: System MUST compute a content hash for each fetched page after conversion to markdown.
- **FR-011**: System MUST store the content hash alongside the processed output for later comparison.
- **FR-012**: System MUST compare a newly computed hash against the previously stored hash before proceeding with storage and indexing.
- **FR-013**: System MUST skip storage and indexing for URLs whose content hash has not changed since the last crawl.
- **FR-014**: System MUST update the stored hash when content has changed and the URL is re-processed.
- **FR-015**: System MUST remove the legacy URL text-file input mechanism entirely (no .txt blob trigger, no URL file parser, no flat-URL-list models).
- **FR-016**: System MUST log each skipped URL (unchanged content) with the reason and the URL. *(Kept separate from FR-017 for distinct acceptance criteria per skip category.)*
- **FR-017**: System MUST log each skipped URL (out-of-domain or exceeds depth) with the reason and the URL.
- **FR-018**: System MUST continue crawling remaining URLs when an individual page fetch fails.
- **FR-019**: System MUST enforce a configurable delay (from application settings) between consecutive requests to the same domain to avoid overloading target servers.
- **FR-020**: System MUST delete previously stored markdown for URLs that are no longer discovered during the current crawl run. Search index cleanup is handled automatically by the AI Search knowledge source indexer. Stale cleanup MUST be skipped when the max URL cap (FR-022) was reached, because the discovered set is incomplete.
- **FR-021**: System MUST expose an HTTP endpoint that an operator can call to trigger a domain-depth crawl on demand.
- **FR-022**: System MUST accept a maximum number of URLs to process per domain via application settings (integer, minimum 1, default 100). Once the limit is reached, the crawl stops discovering and processing new URLs for that domain.

### Key Entities

- **Seed Domain**: A domain (and optional path prefix) provided via settings that defines the starting point and scope boundary for a crawl. Key attributes: domain name, optional path prefix.
- **Crawl Depth**: A non-negative integer from settings defining how many levels of link discovery to perform from the seed page. Depth 0 = seed page only; depth 1 = seed page + pages linked from seed; etc.
- **Discovered URL**: A hyperlink found on a fetched page that is a candidate for processing. Must pass domain-scope and depth-limit checks. Related to the page that contains it (parent) and the seed domain.
- **Content Hash**: A fingerprint of a page's processed markdown content, used to detect changes between crawl runs. Stored alongside the output blob. Related to a specific URL's most recent processed output.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Given a domain with N pages within the configured depth (where N ≤ max URL limit), 100% of in-scope pages are discovered and processed on the first crawl. When N exceeds the max URL limit, exactly `max_urls` pages are processed.
- **SC-002**: On a subsequent crawl where no pages have changed, 0% of pages are re-processed (all skipped by content hash check).
- **SC-003**: On a subsequent crawl where K pages have changed, exactly K pages are re-processed and the remaining pages are skipped.
- **SC-004**: No URLs outside the seed domain or exceeding the depth limit are fetched during any crawl run.
- **SC-005**: After deployment, no trace of the legacy URL text-file mechanism exists in the codebase — all input is via domain settings.
- **SC-006**: Circular links between pages do not cause duplicate processing or infinite crawl loops.

## Assumptions

- The crawl depth setting uses 0-based counting: the seed page itself is depth 0, pages linked from the seed are depth 1, etc.
- The default crawl depth is 2 when not overridden via application settings or request body.
- Content hash comparison uses the markdown output (post-conversion), not the raw HTML, since the same HTML can produce different markdown if the converter is updated — this is intentional to detect semantic changes.
- The seed domain setting format is a full URL with protocol (e.g., `https://abc.gov` or `https://abc.gov/docs`). HTTPS is the expected protocol.
- The crawl is triggered on demand via an HTTP endpoint. A scheduled (timer) trigger may be added in a future iteration.
- The existing downstream pipeline (markdown → chunking → embedding → search indexing) remains unchanged. This feature only changes how URLs are discovered and whether they are sent into that pipeline.
- Content change detection (FR-010–FR-013) optimizes storage and indexing, not fetching. Each URL is still fetched and converted to markdown on every crawl run — the hash comparison determines whether the result is persisted and forwarded to the downstream pipeline.
