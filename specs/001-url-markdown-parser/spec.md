# Feature Specification: URL-to-Markdown Parser

**Feature Branch**: `001-url-markdown-parser`  
**Created**: 2026-03-18  
**Status**: Draft  
**Input**: User description: "I am building an API that gets a text file with a list of 1 or more URLs in each line. The function should parse the content of the URL into markdown and store it in a different container."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Parse Single URL from Text File (Priority: P1)

A user drops a text file containing a single URL into the input blob container. The system is triggered automatically, fetches the web page at that URL, converts the page content to markdown, and stores the resulting markdown file in the output blob container.

**Why this priority**: This is the core value proposition — converting a URL's content to markdown and persisting it. Everything else builds on this capability.

**Independent Test**: Can be fully tested by uploading a text file with one valid URL and verifying a corresponding markdown file appears in the output container with correctly converted content.

**Acceptance Scenarios**:

1. **Given** a text file containing one valid URL is uploaded to the input container, **When** the stroage account Event Grid trigger fires, **Then** the system fetches the URL content, converts it to markdown, and stores a `.md` file in the output container.
2. **Given** the URL content is successfully converted, **When** the markdown file is stored, **Then** the file name reflects the source URL or a deterministic naming convention, and the content is valid markdown.

---

### User Story 2 - Parse Multiple URLs from Text File (Priority: P1)

A user drops a text file containing multiple URLs (one per line) into the input blob container. The system processes each URL independently, converting each page to markdown, and stores one markdown file per URL in the output container.

**Why this priority**: Multi-URL support is essential to the stated requirement and a natural extension of single-URL processing.

**Independent Test**: Can be tested by uploading a text file with 3+ URLs and verifying that one markdown file per URL is created in the output container.

**Acceptance Scenarios**:

1. **Given** a text file with 5 valid URLs (one per line) is uploaded, **When** the function processes it, **Then** 5 separate markdown files are created in the output container.
2. **Given** a text file with URLs separated by blank lines or extra whitespace, **When** the function processes it, **Then** blank lines are ignored and only valid URLs are processed.

---

### User Story 3 - Graceful Handling of Unreachable URLs (Priority: P2)

A user drops a text file containing one or more URLs where some are unreachable (404, timeout, DNS failure). The system processes all reachable URLs successfully and logs errors for unreachable ones without failing the entire batch.

**Why this priority**: Partial failures are inevitable with external URLs. Resilience ensures a single bad URL doesn't block processing of the remaining valid ones.

**Independent Test**: Can be tested by uploading a text file mixing valid URLs with an intentionally broken URL and verifying valid ones produce markdown files while the broken one is logged as an error.

**Acceptance Scenarios**:

1. **Given** a text file with 3 URLs where 1 returns a 404, **When** the function processes it, **Then** 2 markdown files are created and the failed URL is logged with the error reason.
2. **Given** a URL that times out after the configured threshold, **When** the function attempts to fetch it, **Then** the timeout is logged and processing continues with the remaining URLs.

---

### Edge Cases

- What happens when the uploaded file is empty (zero bytes)?  
  → The function logs a warning and exits without error.
- What happens when a line contains text that is not a valid URL?  
  → The line is skipped and logged as invalid input.
- What happens when the uploaded file is not a text file (e.g., an image)?  
  → The function detects non-text content, logs a warning, and exits.
- What happens when the same URL appears multiple times in the file?  
  → Each occurrence is processed independently (idempotent output — same URL overwrites the same output file).
- What happens when a URL points to a very large page?  
  → The system enforces a maximum content size limit and skips pages that exceed it, logging the skip.
- What happens when the output container does not exist?  
  → The function fails with a clear error indicating the missing output container.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST trigger automatically when a new blob (text file) is created in the designated input blob container via Event Grid.
- **FR-002**: System MUST read the text file content and parse it line by line, treating each non-empty line as a URL.
- **FR-003**: System MUST validate that each line is a well-formed URL (http or https scheme) before attempting to fetch it.
- **FR-004**: System MUST fetch the web page content at each valid URL using an HTTP client with a configurable timeout (default: 30 seconds).
- **FR-005**: System MUST convert the fetched HTML content to markdown format, preserving headings, paragraphs, links, lists, and basic text formatting.
- **FR-006**: System MUST store each converted markdown file in a separate, designated output blob container.
- **FR-007**: System MUST name output markdown files using a deterministic convention derived from the source URL (e.g., URL-safe hash or sanitized domain + path).
- **FR-008**: System MUST continue processing remaining URLs if one URL fails (partial failure tolerance).
- **FR-009**: System MUST log each URL's processing outcome — success with output file path, or failure with error reason.
- **FR-010**: System MUST skip empty lines, whitespace-only lines, and lines that are not valid URLs.
- **FR-011**: System MUST set a `User-Agent` header when fetching URLs to identify itself as a bot/crawler.

### Key Entities

- **Input Text File**: A blob in the input container; contains one URL per line; triggers processing on creation.
- **URL**: A single line from the input file; validated for well-formed http/https scheme; the unit of work for fetching and conversion.
- **Markdown Output File**: A blob in the output container; contains the converted markdown content of one URL; named deterministically from the source URL.
- **Processing Log Entry**: A record of each URL's processing result (success/failure, source URL, output path or error reason).

## Assumptions

- The input container and output container are pre-provisioned and the function has read access to the input container and write access to the output container via Managed Identity.
- The function only processes `.txt` files by convention (other file types dropped in the input container are ignored).
- URLs in the text file use `http://` or `https://` scheme; other schemes (ftp, file, etc.) are skipped.
- HTML-to-markdown conversion focuses on textual content (headings, paragraphs, links, lists); embedded media (images, videos) are represented as markdown links but not downloaded.
- A request timeout of 30 seconds per URL is a reasonable default; this is configurable via application settings.
- Maximum content size per URL is 5 MB; pages exceeding this are skipped.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A text file with 10 valid URLs is fully processed and produces 10 markdown files within 2 minutes of upload.
- **SC-002**: 95% of valid, reachable URLs are successfully converted to well-formed markdown on first attempt.
- **SC-003**: When 1 out of 5 URLs is unreachable, the remaining 4 are processed successfully without manual intervention.
- **SC-004**: Every processed URL (success or failure) has a corresponding log entry that identifies the source URL and outcome.
