# Research: Domain-Depth Crawl with Content Change Detection

**Feature**: 010-domain-depth-crawl  
**Date**: 2026-04-06

## Topic 1: Link Discovery from HTML

**Decision**: Use BeautifulSoup's `find_all("a")` to extract `<a href="...">` tags, combined with `urllib.parse.urljoin()` to resolve relative URLs against the parent page's base URL.

**Rationale**: BeautifulSoup is already a dependency (`beautifulsoup4==4.14.3` in requirements.txt) and is used by the existing markdown converter. DOM-based approach is safer and more accurate than regex for parsing HTML. `urljoin()` (stdlib) correctly handles relative, absolute, and protocol-relative URLs. Filter out `javascript:`, `mailto:`, `data:`, and fragment-only (`#`) links before adding to discovered set.

**Alternatives Considered**:
- Regex extraction — brittle with malformed/nested HTML, not recommended for production HTML parsing.
- lxml — faster C-based parser but adds a system dependency; BeautifulSoup already available.
- Custom DOM traversal — unnecessary complexity; BeautifulSoup handles this well.

## Topic 2: Content Hashing Strategy

**Decision**: Use SHA-256 to hash the markdown output (post-conversion) and store the hex digest as blob metadata. Compare hashes on re-crawl to detect content changes.

**Rationale**: The codebase already uses SHA-256 in `markdown_converter.py` (blob name fallback) and `search_indexer.py` (document IDs), making it the project standard. Hashing markdown (not raw HTML) is correct because HTML boilerplate, whitespace, and comments vary between requests even when content is semantically unchanged — markdown normalizes this. Azure Blob metadata already stores `source_url`; adding `content_hash` follows the same pattern.

**Alternatives Considered**:
- MD5 — cryptographically broken; not recommended for new code.
- xxhash/MurmurHash — faster (1-2 GB/s vs SHA-256's 100-500 MB/s) but non-cryptographic; hashing is not a bottleneck for 5MB pages.
- HTTP ETag headers — server may not provide ETag; content-hash from actual output is more reliable.
- Storing hash in search index — blob metadata is better; decouples content deduplication from indexing.

## Topic 3: BFS Crawl with Depth Tracking

**Decision**: Implement BFS using `collections.deque` with a visited URL `set()`. Each queue entry is a `(url, depth)` tuple. Dequeue → fetch → discover links → enqueue discovered at `depth + 1` (if within limit and not visited). Enforce per-domain delay via `time.sleep()` between requests.

**Rationale**: Queue-based BFS naturally handles depth limiting without risking stack overflow. A `set()` for visited URLs prevents cycles within a run (separate from content-hash-based skip). Azure Functions are synchronous — blocking `time.sleep()` is acceptable. Typical scale (10–500 pages, depth 0–3) fits in a single invocation.

**Alternatives Considered**:
- Depth-first recursion — prone to stack overflow on large graphs; inferior for depth limiting.
- Async/await with `asyncio.Queue` — unnecessary complexity for single-invocation Functions.
- Storage Queue persistence — overkill for single-run crawl; in-memory deque is simpler and sufficient.
- Random jitter vs fixed delay — fixed delay is simpler and predictable; jitter is unnecessary when there's only one crawler instance.

## Topic 4: Stale Blob Cleanup

**Decision**: After crawl completion, list blobs in the output container with the domain-based name prefix (leveraging `url_to_blob_name()` which produces `netloc-path.md` names), compare against the set of URLs discovered in the current crawl, and delete blobs not in the discovered set.

**Rationale**: `url_to_blob_name()` already creates deterministic blob names starting with `netloc`. Listing blobs with `name_starts_with=domain_prefix` efficiently filters to the correct domain. Cleanup runs as a separate phase after crawl completion — safer than deleting inline, since an interrupted crawl won't cause data loss. The AI Search knowledge source indexer handles corresponding search index cleanup automatically.

**Alternatives Considered**:
- Metadata-based domain query — possible but listing by prefix is simpler and doesn't require metadata writes.
- Keep a separate crawl manifest — adds persistence overhead; prefix-based listing is sufficient.
- Immediate deletion during crawl — risk of data loss if crawl is interrupted.
- Azure Blob Lifecycle policies — can't selectively delete per domain.

## Topic 5: URL Normalization

**Decision**: Normalize URLs by: (1) resolve relative URLs via `urllib.parse.urljoin(base_url, href)`; (2) parse with `urlparse()`; (3) strip fragments by setting `fragment=""`; (4) lowercase scheme and netloc only (per RFC 3986); (5) preserve query parameters as-is; (6) reject non-http(s) schemes and `javascript:`, `mailto:`, `data:` prefixes.

**Rationale**: `urljoin()` (stdlib) correctly handles relative, absolute, and protocol-relative URLs. The spec requires preserving query parameters. Fragments are navigation anchors (not server-side content) and must be stripped. Lowercase scheme/netloc follows RFC 3986. The project already imports `urlparse` in `markdown_converter.py`.

**Alternatives Considered**:
- Custom regex normalization — fragile; stdlib `urlparse`/`urljoin` is battle-tested.
- Strip query parameters — rejected by spec; they must be preserved.
- `furl` or `yarl` libraries — overkill; stdlib tools suffice. Adds a dependency.
- Normalize trailing slashes — keep as-is unless site behavior requires it; normalization rules vary per site.
