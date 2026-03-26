# Feature Specification: Website Content Deletion

**Feature Branch**: `007-website-content-deletion`  
**Created**: 2026-03-20  
**Status**: Draft  
**Input**: User description: "The ingestion process must have the ability to delete the content of the website and all its relevant files from the system"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Delete All Content for a Website by URL (Priority: P1)

An operator wants to remove all ingested content associated with a specific website URL from the system. They submit a deletion request identifying the website URL. The system removes all corresponding search index documents, output markdown blobs, and queued messages so that the website's content no longer appears in search results or stored files.

**Why this priority**: This is the core capability — without the ability to delete content by URL, the system has no way to purge stale, incorrect, or unwanted website data. This is the minimum viable deletion feature.

**Independent Test**: Can be fully tested by ingesting a website URL, confirming its content exists in the search index and blob storage, then issuing a deletion request and verifying that all traces (index documents, markdown blobs) are removed.

**Acceptance Scenarios**:

1. **Given** a website URL has been previously ingested and its content exists in the search index and output blob container, **When** an operator submits a deletion request for that URL, **Then** all search index documents with a matching `source_url` are removed and all corresponding markdown blobs in the output container are deleted.
2. **Given** a website URL has been previously ingested, **When** an operator submits a deletion request for that URL, **Then** the original input blob (the `.txt` file that contained the URL) is not deleted, since it may contain other URLs.
3. **Given** a deletion request is submitted for a URL that has no matching content in the system, **When** the system processes the request, **Then** the system completes without error and reports that zero items were deleted.

---

### User Story 2 - Delete All Content for an Entire Input Source File (Priority: P2)

An operator wants to remove all content that was ingested from a specific input source file (e.g., `my-urls.txt`). They submit a deletion request identifying the source file name. The system removes all search index documents and output markdown blobs associated with every URL that originated from that source file, plus the original input blob itself.

**Why this priority**: This supports the common workflow of batch URL management — when an entire batch of URLs needs to be purged (e.g., an outdated list), the operator should be able to clean up by referencing the original input file rather than deleting each URL individually.

**Independent Test**: Can be tested by uploading a `.txt` file with multiple URLs, confirming all are ingested, then issuing a source-file deletion request and verifying all associated content plus the input blob are removed.

**Acceptance Scenarios**:

1. **Given** an input source file `my-urls.txt` containing 5 URLs was previously ingested, **When** an operator submits a deletion request for source file `my-urls.txt`, **Then** all search index documents for all 5 URLs are removed, all 5 output markdown blobs are deleted, and the input blob `my-urls.txt` is deleted from the input container.
2. **Given** a deletion request for a source file that does not exist, **When** the system processes the request, **Then** it completes without error and reports that zero items were deleted.

---

### User Story 3 - Deletion Confirmation and Reporting (Priority: P3)

After a deletion operation completes, the operator receives a summary report indicating how many search index documents were removed, how many blobs were deleted, and whether any errors occurred during the process. This allows the operator to verify the deletion was successful.

**Why this priority**: Observability is essential for operations trust, but the core deletion logic must work first. Reporting builds on the deletion capability.

**Independent Test**: Can be tested by issuing a deletion request and inspecting the response body for counts of deleted index documents and blobs, and any error details.

**Acceptance Scenarios**:

1. **Given** a deletion request is submitted, **When** the deletion completes successfully, **Then** the response includes the count of deleted search documents, deleted blobs, and a status of "completed".
2. **Given** a deletion request is submitted, **When** some items fail to delete (e.g., transient storage error), **Then** the response includes partial counts and details about which items failed.

---

### Edge Cases

- What happens when a URL was ingested but the markdown blob was deleted out-of-band (manually)? The system should still remove the search index documents and report the blob as already absent.
- What happens when the search index documents were already deleted but the blobs still exist? The system should still delete the blobs and report the index documents as already absent.
- What happens if the deletion request contains a malformed URL or invalid source file name? The system should reject the request with a clear validation error.
- What happens when a deletion is in progress and new content for the same URL is being ingested concurrently? The system should process the deletion for what currently exists; newly ingested content after the deletion starts is not guaranteed to be caught.

## Clarifications

### Session 2026-03-20

- Q: What does "website URL" mean in the deletion context — exact page URL or prefix/domain match? → A: Exact page URL match

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST accept a deletion request specifying a single, exact page URL and remove all search index documents whose `source_url` is an exact match for that URL. Prefix or domain-level matching is not supported; operators should use source-file deletion (FR-003) to remove multiple pages at once.
- **FR-002**: System MUST delete all output markdown blobs in the output container that correspond to the specified website URL.
- **FR-003**: System MUST accept a deletion request specifying a source input file name and remove all search index documents, output markdown blobs, and the input blob itself that are associated with that source file.
- **FR-004**: System MUST validate deletion requests and reject malformed URLs or empty identifiers with a clear error message.
- **FR-005**: System MUST return a deletion summary including counts of deleted search documents, deleted blobs, and any errors encountered.
- **FR-006**: System MUST handle partial failures gracefully — if some deletions succeed and others fail, the system reports both successful and failed counts without rolling back successful deletions.
- **FR-007**: System MUST complete idempotently — submitting the same deletion request twice produces no errors on the second invocation and reports zero items deleted.
- **FR-008**: System MUST log all deletion operations with details including the target identifier, counts of deleted items, and any errors.

### Key Entities

- **Deletion Request**: Represents an operator's intent to remove content. Identified by either a website URL or a source file name. Contains the deletion target type and target value.
- **Deletion Result**: The outcome of a deletion operation. Contains counts of search documents removed, blobs deleted, errors encountered, and an overall status (completed, partial failure).
- **Search Index Document**: An existing entity in the system — a document in the Azure AI Search index. Identified by `id`, linked to a `source_url` and `source_file_name`. Deletion removes matching documents.
- **Output Markdown Blob**: An existing entity — a `.md` file in the output blob container. Named based on the source URL. Contains the markdown conversion of a crawled web page. Deletion removes the blob.
- **Input Blob**: An existing entity — a `.txt` file in the input blob container. Contains a list of URLs. Only deleted when the operator explicitly requests source-file-level deletion.

## Assumptions

- The `source_url` field in the search index is reliably populated for all indexed documents and can be used as a filter for deletion.
- The `source_file_name` field in the search index is reliably populated and matches the input blob name, enabling source-file-based lookups.
- Blob names in the output container are deterministically derived from the source URL (existing `url_to_blob_name` convention), so the system can identify the correct blob to delete given a URL.
- Deletion requests are low-frequency operations (operator-initiated) and do not need to support high-throughput batch processing.
- The system does not need to support undo/restore — deletion is permanent.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: After a URL deletion request completes, zero search results are returned when querying for content from that URL.
- **SC-002**: After a URL deletion request completes, the corresponding output markdown blob no longer exists in the output container.
- **SC-003**: After a source-file deletion request completes, zero search results are returned for any URL that was in that source file, and neither the output blobs nor the input blob exist in storage.
- **SC-004**: Deletion of a website with up to 100 indexed documents completes within 60 seconds.
- **SC-005**: The operator receives a summary response within 5 seconds of the deletion completing that accurately reports the number of items removed.
- **SC-006**: Submitting a deletion request for non-existent content completes without error and returns zero counts within 5 seconds.
