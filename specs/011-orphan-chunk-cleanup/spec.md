# Feature Specification: Orphaned Search Index Chunk Cleanup

**Feature Branch**: `011-orphan-chunk-cleanup`  
**Created**: 2026-04-10  
**Status**: Draft  
**Input**: User description: "When URL content changes and produces fewer chunks, or when a URL is deleted as stale, orphaned search index documents remain in the index. Fix by deleting old index entries before pushing new ones during re-indexing, and by deleting index entries when stale blobs are removed."

## Background

The current ingestion pipeline has two scenarios that leave orphaned documents in the search index:

1. **Content change**: A URL was previously indexed with N chunks. On re-crawl the content changed and the pipeline upserts new chunks but never removes the old ones. If the new content produces fewer chunks than before, the surplus old chunks remain in the index with stale content. Even when the chunk count stays the same or grows, the upsert approach means old chunk data lingers briefly and the index is never in a guaranteed clean state for that URL.
2. **Stale URL removal**: A previously crawled URL is no longer discovered during a crawl. The pipeline deletes the markdown blob from storage, but the URL's index entries are never removed.

Both scenarios result in the search index returning outdated or irrelevant content to users.

The fix adopts a **delete-first** strategy: when content has changed, all existing data (blob and search index entries) for that URL is deleted before the URL is reprocessed from scratch through the full pipeline.

## Clarifications

### Session 2026-04-10

- Q: Should this feature include a one-time cleanup to purge existing orphaned chunks already in the index? → A: No — the system is being built from scratch; there is no pre-existing index with orphans to backfill.
- Q: When deleting old data for a changed URL, should index entries or blob be deleted first? → A: Delete index entries first, then blob. If a crash occurs between the two, an orphan blob with no index entries is benign and will be reprocessed on the next crawl.
- Q: Should there be a measurable upper bound on the search downtime window between deletion and re-indexing? → A: No explicit SLA — the gap is bounded by the time to reprocess one URL (typically seconds to low minutes), which is acceptable.

## Assumptions

- Document IDs in the search index are deterministic, based on the source URL and chunk index. This means the system can predict which IDs exist for a given URL if it knows the old chunk count, or can query by source URL to discover them.
- The search index supports filtering by `source_url` field to find all chunks belonging to a specific URL.
- When content changes, the system deletes both the existing blob and all existing search index entries for that URL, then reprocesses the URL from scratch (store new blob → blob trigger fires → full indexing pipeline). This guarantees a clean state rather than relying on partial upserts.
- There will be a brief window between deletion and re-indexing where the URL has no search results. This is acceptable and preferable to serving stale content.
- Performance impact of the additional delete operations should be minimal because deletions only occur when content actually changes or URLs are removed, not on every crawl cycle.

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Delete and Reprocess on Content Change (Priority: P1)

When a URL's content changes (hash mismatch), the system first deletes the existing blob from storage and all existing search index entries for that URL. It then reprocesses the URL from scratch — storing a fresh blob and allowing the full indexing pipeline to run. After reprocessing, the search index contains only chunks from the current content.

**Why this priority**: This is the core fix — content on websites changes frequently and the current upsert approach leaves stale data in the index. A clean delete-then-reprocess guarantees the index is always in sync with the latest content regardless of how the chunk count changes.

**Independent Test**: Can be fully tested by indexing a URL that produces 10 chunks, then modifying the content to produce only 4 chunks, re-running the pipeline, and querying the search index to verify exactly 4 chunks exist for that URL and zero stale chunks remain.

**Acceptance Scenarios**:

1. **Given** a URL was previously indexed with 10 chunks and its blob exists in storage, **When** the content changes, **Then** the system deletes the existing blob and all 10 search index entries, then stores the new blob and the indexing pipeline produces exactly the correct number of new chunks.
2. **Given** a URL was previously indexed with 5 chunks, **When** the content changes and now produces 8 chunks, **Then** the old blob and all 5 old index entries are deleted first, then the new blob is stored and 8 fresh chunks are indexed — no stale data remains.
3. **Given** a URL was previously indexed with 5 chunks, **When** the content changes and still produces 5 chunks, **Then** the old blob and all 5 old index entries are deleted first, then the new blob is stored and 5 fresh chunks are indexed from scratch.
4. **Given** a URL is being indexed for the first time (no existing blob or index entries), **When** the pipeline runs, **Then** no deletion occurs and the URL is processed normally.

---

### User Story 2 — Delete Index Entries for Stale URLs (Priority: P2)

When a previously crawled URL is no longer discovered during a crawl and its markdown blob is deleted from storage, the system also removes all of that URL's documents from the search index. After stale cleanup, no search results reference the removed URL.

**Why this priority**: Without this, deleted pages continue to appear in search results indefinitely. This degrades search quality over time as the index accumulates references to pages that no longer exist.

**Independent Test**: Can be tested by indexing a URL, then running a crawl where that URL is no longer discovered, and verifying that both the blob is deleted and the search index contains zero documents for that URL.

**Acceptance Scenarios**:

1. **Given** a URL was previously indexed with 6 chunks and its blob exists in storage, **When** a crawl completes without discovering that URL (and the crawl is not capped), **Then** the markdown blob is deleted from storage AND all 6 search index documents for that URL are deleted.
2. **Given** multiple stale URLs are detected in a single crawl, **When** stale cleanup runs, **Then** search index documents are deleted for every stale URL.
3. **Given** the crawl was capped (max URL limit reached), **When** stale cleanup is skipped for blobs, **Then** stale index cleanup is also skipped (to avoid deleting entries for URLs that simply weren't reached).

---

### User Story 3 — Accurate Chunk Count Logging (Priority: P3)

When surplus chunks are deleted or stale URL entries are removed from the search index, the system logs the number of index documents deleted so operators can audit index hygiene.

**Why this priority**: Operators need visibility into index cleanup activity to verify the system is working correctly and to diagnose issues if search results seem stale.

**Independent Test**: Can be tested by triggering a content change that produces fewer chunks, then checking the logs for a message that reports the number of deleted index entries.

**Acceptance Scenarios**:

1. **Given** a content change triggers deletion of an existing blob and 6 index entries followed by reprocessing, **When** the full cycle completes, **Then** a log entry in the crawl manager reports the source URL, the count of deleted index documents, and blob deletion status. A separate log entry from the indexing pipeline (triggered by the blob write) reports the count of newly indexed chunks.
2. **Given** a stale URL cleanup deletes index entries for 3 URLs, **When** the cleanup completes, **Then** a log entry for each URL reports the count of deleted index documents.

---

### Edge Cases

- What happens when the search index delete operation fails for some documents? The system should log the failures, report the failure count, and still proceed to store the new blob and reprocess — partial stale data is better than blocking the entire update.
- What happens when a URL has zero existing chunks in the index (first-time indexing)? The delete step finds nothing to delete and proceeds to process normally with no errors.
- What happens when the blob deletion succeeds but the index deletion fails? The new blob is still stored and reprocessed; the stale index entries may briefly coexist with new ones but will be overwritten by the fresh indexing run. The failure is logged so operators can address it.
- What happens when two crawl runs overlap and both attempt to delete/re-index the same URL? The delete-then-reprocess approach means the last writer wins cleanly; at worst, a briefly redundant delete-and-reprocess cycle occurs.
- What happens if the system crashes between deleting old data and storing the new blob? Since index entries are deleted first, the URL will have no search results but the old blob may still exist. On the next crawl, the content hash check will find no stored hash (if blob was also deleted) or re-detect the hash mismatch, and the URL will be reprocessed from scratch.
- What happens when a stale blob's metadata lacks a `source_url` field? The system cannot query the search index to delete entries. It deletes only the blob; if orphaned index entries exist for that URL, they will persist until the URL is re-crawled or the index is rebuilt.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST delete all existing search index documents for a source URL first, then delete the existing blob, before reprocessing when content has changed (hash mismatch). Index entries are deleted before the blob so that a crash between the two steps leaves only a benign orphan blob (no stale search results).
- **FR-002**: System MUST reprocess the URL from scratch after deletion — store a fresh blob and allow the full indexing pipeline (enrich, chunk, embed, push) to run on the new content.
- **FR-003**: System MUST delete all search index documents for a source URL when its markdown blob is deleted during stale URL cleanup.
- **FR-004**: System MUST identify existing index documents for a URL by querying the search index using the source URL field.
- **FR-005**: System MUST skip index cleanup for stale URLs when the crawl was capped (consistent with existing stale blob cleanup behavior).
- **FR-006**: System MUST log the count of deleted index documents and blob deletion status for each URL during both content-change reprocessing and stale cleanup.
- **FR-007**: System MUST handle partial deletion failures gracefully — log the error, report failure counts, and still proceed to store the new blob and reprocess.
- **FR-008**: System MUST NOT delete any data for a URL when the content is unchanged (hash match — the URL is skipped entirely).
- **FR-009**: System MUST NOT introduce any new data fields or schema changes to the search index — the existing `source_url` field is sufficient for identifying chunks to delete.

### Key Entities

- **Orphaned Chunk**: A search index document whose content no longer matches the current version of the source URL's page, left behind when the previous upsert-based re-indexing did not clean up old entries.
- **Stale Index Entry**: A search index document referencing a URL that is no longer discovered during crawling and whose blob has been removed from storage.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: After any content-change re-indexing, the search index contains exactly the number of chunks produced by the current content for that URL — zero orphans.
- **SC-002**: After stale URL cleanup, the search index contains zero documents referencing any removed URL.
- **SC-003**: Search result accuracy improves — no queries return content from pages that have been updated or removed.
- **SC-004**: 100% of index deletion operations (both content-change and stale cleanup) produce log entries with source URL and deleted document count.
- **SC-005**: Index cleanup adds less than 10% overhead to the total wall-clock time of a single-domain crawl cycle.
