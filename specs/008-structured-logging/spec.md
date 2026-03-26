# Feature Specification: Structured Logging with Rich

**Feature Branch**: `008-structured-logging`  
**Created**: 2026-03-25  
**Status**: Draft  
**Input**: User description: "the logging must be in nicely formatted way. Use RichHandler. Logging for both querying and index population."

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Readable Error Diagnostics in Console (Priority: P1)

As a developer debugging a failing function locally, I need error log messages to display all relevant context (error message, traceback, affected entity) directly in the console output so that I can diagnose failures without attaching a debugger or searching through separate log sinks.

**Why this priority**: The immediate pain point — errors like "SearchQuery failed" and "Embedding generation failed" appear with no details because `extra` fields are invisible in the default Azure Functions console formatter. This makes local debugging nearly impossible for both querying and index population workflows.

**Independent Test**: Trigger any function that raises an exception (e.g., send a SearchQuery with invalid credentials, or upload a markdown file that causes an indexing failure). Verify the console output shows the error message, exception type, and full traceback with Rich-formatted syntax highlighting — not hidden in `extra` metadata.

**Acceptance Scenarios**:

1. **Given** a function raises an exception during execution, **When** the error is logged, **Then** the console output includes the exception message, exception type, and Rich-formatted traceback with syntax highlighting.
2. **Given** a log message includes structured context fields (e.g., URL, blob name, question length, chunk count, indexed count), **When** viewing the local console, **Then** all context fields appear inline alongside the log message with Rich formatting.
3. **Given** the logging configuration is applied, **When** the application starts, **Then** all existing log statements across both query and indexing pathways produce Rich-formatted output without code changes to individual log call sites.

---

### User Story 2 — End-to-End Pipeline Visibility (Priority: P2)

As a developer tracing a document through the full pipeline (URL ingestion → markdown conversion → chunking → enrichment → embedding → index push → querying), I need every step to produce consistently formatted logs so I can follow the document's journey and spot where failures occur.

**Why this priority**: The application has four functions and six service modules. Index population involves multiple steps (enrichment, chunking, embedding, push) each of which can fail independently. Consistent Rich-formatted logging across all steps is essential for diagnosing indexing failures and query errors alike.

**Independent Test**: Upload a .txt file with URLs, wait for the full pipeline to complete (URL fetch → markdown → index), then query. Verify all log entries across each step share the same Rich-formatted layout.

**Acceptance Scenarios**:

1. **Given** a document flows through URL processing, markdown conversion, enrichment, chunking, embedding, and index push, **When** viewing the console, **Then** every step produces a consistently formatted log entry with relevant context fields.
2. **Given** both manager-level and service-level code emit logs, **When** they appear in the console, **Then** both use the same Rich-formatted layout.
3. **Given** a SearchQuery is executed, **When** viewing the console, **Then** the query logs show the same Rich format as the indexing logs.

---

### User Story 3 — Color-Coded Log Levels (Priority: P3)

As a developer scanning a busy console log stream during bulk indexing or querying, I need INFO, WARNING, and ERROR entries to be color-coded and visually distinct so I can rapidly spot problems without reading every line.

**Why this priority**: During high-volume URL processing and indexing, hundreds of INFO entries can obscure a single ERROR. Rich's built-in color-coded log levels (green for INFO, yellow for WARNING, red for ERROR) provide instant visual differentiation.

**Independent Test**: Trigger a bulk indexing run (multiple URLs) followed by a query. Verify that ERROR entries appear in red, WARNING in yellow, and INFO in the default color.

**Acceptance Scenarios**:

1. **Given** a stream of log entries at mixed levels during indexing, **When** viewing the console, **Then** each entry is color-coded by severity (Rich defaults: INFO=default, WARNING=yellow, ERROR=red).
2. **Given** an ERROR entry appears in a stream of INFO entries during index population, **When** a developer scans the output, **Then** the ERROR is instantly distinguishable by its red color.
3. **Given** exception tracebacks are logged (e.g., during a failed SearchQuery or failed embedding generation), **When** viewing the console, **Then** Rich renders the traceback with syntax highlighting for file paths, line numbers, and code.

---

### Edge Cases

- What happens when a log message's `extra` dict contains values that are not strings (e.g., integers, None, nested objects)?
- How does the formatter behave when `extra` is not provided at all (bare `logger.info("message")` calls)?
- What happens when exception info (`exc_info=True`) is included — does the traceback remain readable and properly indented?
- How does the formatted output behave when log messages contain newlines or very long strings?

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The application MUST use `rich.logging.RichHandler` as the console log handler, providing color-coded levels, Rich-formatted tracebacks, and structured output.
- **FR-002**: A custom formatter MUST render `extra` dict fields inline with the log message text (e.g., `message | key1=value1 | key2=value2`).
- **FR-003**: The `RichHandler` MUST be applied globally at application startup so that all existing `logger.info()`, `logger.warning()`, and `logger.error()` calls produce Rich-formatted output without modification to individual log call sites.
- **FR-004**: Error-level log entries MUST include Rich-formatted tracebacks with syntax highlighting when `exc_info` is provided.
- **FR-005**: The formatter MUST gracefully handle log records where no `extra` fields are present, producing clean output without empty brackets or placeholder text.
- **FR-006**: The formatter MUST handle non-string values in `extra` fields (integers, booleans, None) by converting them to their string representation.
- **FR-007**: The existing suppression of verbose Azure SDK loggers (azure.core, azure.storage, azure.identity, azure.search) MUST be preserved.
- **FR-008**: Logging MUST cover the full index population pipeline: enrichment, chunking, embedding generation, search resource provisioning, and document push — with step-level success/failure details and timing.
- **FR-009**: Logging MUST cover the query pipeline: request receipt, knowledge base retrieval, and response — with step-level success/failure details and timing.
- **FR-010**: The `rich` package MUST be added to `requirements.txt`.

### Key Entities

- **Log Record**: A single log event with severity level, message, logger name, timestamp, optional extra fields, and optional exception info.
- **RichHandler**: The `rich.logging.RichHandler` console handler that provides color-coded output, formatted tracebacks, and timestamp rendering. Replaces the default StreamHandler.
- **StructuredFormatter**: A custom `logging.Formatter` subclass that appends `extra` key-value pairs to the message. Used as the formatter on RichHandler.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: When a function raises an exception (during indexing or querying), the developer can identify the root cause (error type, message, and Rich-highlighted traceback) from the console output alone — within 5 seconds of viewing the log.
- **SC-002**: 100% of existing log statements across all modules produce Rich-formatted output that includes their `extra` context fields, with zero code changes to individual log call sites.
- **SC-003**: All four Azure Functions (UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery) and all service modules emit log entries in an identical Rich-formatted layout.
- **SC-004**: A developer reviewing a mixed-level log stream can distinguish ERROR entries from INFO entries within 1 second due to Rich color coding.
- **SC-005**: The full index population pipeline (enrich → chunk → embed → push) produces step-level log entries showing success/failure and timing at each stage.
- **SC-006**: The query pipeline produces step-level log entries showing request receipt, retrieval outcome, and response timing.

## Assumptions

- The application uses Python's built-in `logging` module throughout (confirmed by codebase review).
- All structured data is passed via the `extra` keyword argument to standard logging methods (confirmed by codebase review).
- The `rich` library (MIT license) is an acceptable new dependency — justified by FR-001 (color-coded levels, formatted tracebacks).
- The formatting change targets the local development console and the Azure Functions host output; Application Insights structured logging integration is out of scope.
- No changes to `host.json` log level configuration are required — only the Python-side handler and formatter need updating.
- Existing log call sites in managers and services already cover the indexing and querying steps; the primary change is making their output visible via RichHandler, not adding new log statements.
