# Data Model: URL-to-Markdown Parser

**Feature**: 001-url-markdown-parser  
**Date**: 2026-03-18

## Entities

### 1. UrlEntry

Represents a single URL parsed from an input text file.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `url` | `HttpUrl` | Required, must be http or https scheme | The URL to fetch and convert |
| `line_number` | `int` | >= 1 | Line number in the source text file (for error reporting) |

**Validation rules**:
- URL must have `http` or `https` scheme (reject `ftp://`, `file://`, etc.)
- URL must be well-formed (Pydantic `HttpUrl` handles this)

---

### 2. UrlFileInput

Represents the parsed content of an input text file containing URLs.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `source_blob_name` | `str` | Required, non-empty | Name of the input blob that was processed |
| `urls` | `list[UrlEntry]` | Can be empty (logged as warning) | List of validated URLs extracted from the file |
| `skipped_lines` | `list[SkippedLine]` | Can be empty | Lines that were not valid URLs |

---

### 3. SkippedLine

Represents a line from the input file that could not be parsed as a valid URL.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `line_number` | `int` | >= 1 | Line number in the source file |
| `content` | `str` | Truncated to 200 chars | The raw line content |
| `reason` | `str` | Required | Why the line was skipped (e.g., "invalid URL scheme", "empty line") |

---

### 4. MarkdownResult

Represents the result of converting a single URL's content to markdown.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `source_url` | `HttpUrl` | Required | The URL that was fetched |
| `output_blob_name` | `str` | Required | Name of the output blob in the output container |
| `content_length` | `int` | >= 0 | Length of the markdown content in bytes |
| `title` | `str \| None` | Optional | Page title extracted from `<title>` tag |

---

### 5. ProcessingError

Represents a failure to process a single URL.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `source_url` | `HttpUrl` | Required | The URL that failed |
| `error_type` | `str` | Required | Category: "fetch_error", "timeout", "content_too_large", "conversion_error" |
| `error_message` | `str` | Required | Human-readable error description |
| `http_status_code` | `int \| None` | Optional | HTTP status code if the request completed |

---

### 6. ProcessingResult

Top-level result for the entire function invocation. Captures all outcomes.

| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `source_blob_name` | `str` | Required | Name of the input blob that triggered the function |
| `total_urls` | `int` | >= 0 | Total number of valid URLs found in the file |
| `successful` | `list[MarkdownResult]` | Can be empty | URLs that were successfully converted |
| `failed` | `list[ProcessingError]` | Can be empty | URLs that failed processing |
| `skipped_lines` | `list[SkippedLine]` | Can be empty | Lines that were not valid URLs |
| `processing_time_seconds` | `float` | >= 0 | Total wall-clock time for the invocation |

## Relationships

```
UrlFileInput (1) ──parses──> (N) UrlEntry
UrlEntry (1) ──produces──> (0..1) MarkdownResult  (success)
UrlEntry (1) ──produces──> (0..1) ProcessingError  (failure)
ProcessingResult (1) ──aggregates──> (N) MarkdownResult + ProcessingError + SkippedLine
```

## State Transitions

```
Input Blob Created
    │
    ▼
Parse Text File ──> UrlFileInput (with UrlEntry[] + SkippedLine[])
    │
    ▼ (for each UrlEntry)
Fetch URL ──┬──> HTML Content (success)
            └──> ProcessingError (failure: timeout, HTTP error, too large)
                    │
                    ▼
              Convert HTML → Markdown
                  ──┬──> MarkdownResult (success, stored to output container)
                    └──> ProcessingError (failure: conversion error)
    │
    ▼
Aggregate into ProcessingResult ──> Log summary
```
