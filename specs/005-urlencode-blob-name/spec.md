# Feature Specification: Source URL Blob Metadata

**Feature Branch**: `005-urlencode-blob-name`  
**Created**: 2026-03-19  
**Status**: Draft  
**Input**: User description: "when the url content is extracted into markdown, the name of the blob should be the urlencoded"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Source URL Stored as Blob Metadata (Priority: P1)

As a system operator, when URLs are crawled and their content is converted to markdown, the resulting blob should carry a `source_url` metadata property containing the original URL. This enables reliable traceability between stored markdown blobs and their origin pages without relying on blob name conventions. The existing blob naming scheme (sanitized, human-readable names) is retained.

**Why this priority**: This is the core capability. Every downstream consumer (search indexer, query endpoint, enrichment pipeline) needs the source URL to correlate content with its origin. Storing it as explicit metadata is more reliable than deriving it from blob names.

**Independent Test**: Can be fully tested by processing a URL through the pipeline and verifying the output blob has a `source_url` metadata property matching the original URL.

**Acceptance Scenarios**:

1. **Given** a URL `https://learn.microsoft.com/en-us/azure/search/overview` is processed, **When** the markdown content is stored as a blob, **Then** the blob MUST have metadata key `source_url` with value `https://learn.microsoft.com/en-us/azure/search/overview`
2. **Given** a URL containing query parameters `https://example.com/page?id=42&lang=en`, **When** the markdown content is stored, **Then** the blob metadata `source_url` MUST be `https://example.com/page?id=42&lang=en`
3. **Given** a URL containing a fragment `https://example.com/docs#section-2`, **When** the markdown content is stored, **Then** the blob metadata `source_url` MUST be `https://example.com/docs#section-2`
4. **Given** a simple domain URL `https://example.com`, **When** the markdown content is stored, **Then** the blob metadata `source_url` MUST be `https://example.com`

---

### User Story 2 - Search Indexer Reads Source URL from Blob Metadata (Priority: P2)

As a system operator, when the search indexing pipeline processes a markdown blob, it should read the `source_url` from blob metadata instead of deriving it from the blob file name. This ensures the search index contains the original, complete source URL.

**Why this priority**: The search index is the primary consumer of source URLs. Without this update, the index would continue using the old blob-name-derived value instead of the explicit metadata.

**Independent Test**: Can be tested by indexing a blob that has `source_url` metadata and verifying the search index document contains the correct original URL in its `source_url` field.

**Acceptance Scenarios**:

1. **Given** a markdown blob with metadata `source_url` = `https://learn.microsoft.com/en-us/azure/search/overview`, **When** the search indexer processes it, **Then** the indexed document's `source_url` field MUST be `https://learn.microsoft.com/en-us/azure/search/overview`
2. **Given** a markdown blob with metadata `source_url` containing query parameters, **When** the search indexer processes it, **Then** the full URL including query parameters MUST be preserved in the index

---

### Edge Cases

- What happens when the source URL contains Unicode characters? The metadata value should store the URL as-is (metadata supports UTF-8).
- What happens when the URL exceeds the blob metadata value size limit (8 KB)? Standard URLs are well under this limit; no special handling is needed.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST set a `source_url` metadata property on each output markdown blob containing the original source URL
- **FR-002**: The `source_url` metadata value MUST be the complete, unmodified original URL (scheme, host, path, query string, fragment)
- **FR-003**: Existing blob naming convention MUST be preserved (no change to blob names)
- **FR-004**: System MUST produce the same blob name for the same URL every time (existing deterministic naming retained)
- **FR-005**: Search indexing pipeline MUST read the `source_url` from blob metadata

### Key Entities

- **Markdown Blob**: The stored output of converting a crawled web page to markdown. Key attributes: blob name (sanitized, human-readable), content, metadata (`source_url`).
- **Source URL**: The original URL that was crawled. Stored explicitly as blob metadata.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of markdown blobs have a `source_url` metadata property matching the original source URL
- **SC-002**: The search index `source_url` field contains the original, complete URL for all indexed documents
- **SC-003**: The metadata addition does not increase processing time per URL by more than 1%

## Clarifications

### Session 2026-03-19

- Q: Should this feature also update the search indexer to URL-decode blob names when deriving the source URL? → A: Yes — include search indexer update to URL-decode blob names (keep pipeline consistent)
- Q: Should the full URL including scheme be encoded, or should the scheme be separated? → A: Encode the full URL including scheme (e.g., `https%3A%2F%2Fexample.com.md`)
- Q: Should the approach use URL-encoded blob names, or store the source URL as blob metadata while keeping current blob names? → A: Use metadata-based approach — keep current blob names, store source URL as blob metadata, read it in the search indexer
- Q: Is backward compatibility needed for pre-existing blobs without metadata? → A: No — no backward compatibility required

## Assumptions

- Azure Blob Storage metadata supports up to 8 KB per key-value pair, which is sufficient for any standard URL
- The blob metadata key `source_url` is reserved for this purpose across the system
- The search indexing pipeline will be updated as part of this feature to read from blob metadata
- No backward compatibility with pre-existing blobs is required
