# Data Model: Structured Logging with Rich

**Feature**: 008-structured-logging  
**Date**: 2026-03-25

## Entities

### StructuredFormatter

A subclass of `logging.Formatter` responsible for transforming a `LogRecord` into a human-readable string with inline extra fields. Used as the formatter on `RichHandler`.

| Attribute | Type | Description |
|-----------|------|-------------|
| `STANDARD_ATTRS` | `frozenset[str]` | Class-level constant. The set of attribute names that are standard on every `LogRecord` (e.g., `name`, `msg`, `levelname`, `lineno`, etc.). Used to identify which attributes were injected via `extra`. |

| Method | Signature | Description |
|--------|-----------|-------------|
| `format` | `(record: LogRecord) -> str` | Override. Calls `super().format()` to get the base message, then clears `record.exc_info` and `record.exc_text` (to prevent double traceback — RichHandler handles tracebacks separately), then appends ` | key=value` pairs for all extra fields. Does NOT handle traceback — RichHandler handles that separately with syntax highlighting. |

### RichHandler (from `rich.logging` — not modified)

The `rich.logging.RichHandler` console handler. Provides color-coded log levels, Rich-formatted tracebacks, and timestamp rendering. Configured once at startup with specific options:

| Configuration | Value | Rationale |
|--------------|-------|-----------|
| `rich_tracebacks` | `True` | Enables syntax-highlighted tracebacks (FR-004) |
| `tracebacks_show_locals` | `False` | Prevents leaking credentials/secrets in traceback output (Principle III) |
| `show_time` | `True` | Shows timestamp in Rich format |
| `show_path` | `True` | Shows source file path for debugging |
| `markup` | `False` | Prevents injection of Rich markup through user-controlled strings |
| `log_time_format` | `"[%X]"` | Short time format (Functions host provides full timestamps) |

### configure_logging() function

Module-level function in `services/log_config.py`. Called once at import time in `function_app.py`.

| Step | Action |
|------|--------|
| 1 | Create `RichHandler` instance with configuration above |
| 2 | Create `StructuredFormatter` instance |
| 3 | Set formatter on handler: `handler.setFormatter(formatter)` |
| 4 | Get root logger: `logging.getLogger()` |
| 5 | Remove existing handlers from root logger |
| 6 | Add RichHandler to root logger |
| 7 | Set root logger level to `logging.DEBUG` (let individual loggers/handlers control filtering) |

### LogRecord (stdlib — not modified)

Standard Python `logging.LogRecord`. Extra fields are injected as top-level attributes via the `extra` kwarg at the call site. No changes to this entity.

| Relevant Attribute | Type | Source |
|--------------------|------|--------|
| `levelname` | `str` | stdlib — `INFO`, `WARNING`, `ERROR`, etc. |
| `name` | `str` | stdlib — the logger's dot-path name (e.g., `managers.search_query_manager`) |
| `message` | `str` | stdlib — the formatted log message (after `%`-substitution) |
| `exc_info` | `tuple | None` | stdlib — exception info tuple if `exc_info=True` was passed |
| `exc_text` | `str | None` | stdlib — cached formatted traceback text |
| *(extra fields)* | `Any` | App code — e.g., `url`, `source_blob_name`, `processing_time_seconds`, `error`, `question_length` |

## Relationships

```
function_app.py
  └── calls configure_logging() at import time
        └── services/log_config.py
              ├── StructuredFormatter (class)
              └── configure_logging() (function)
                    └── Creates RichHandler + StructuredFormatter
                          └── Replaces root logger handlers with RichHandler
                                └── All loggers (function_app, managers/*, services/*) inherit
```

## State Transitions

N/A — the formatter is stateless. RichHandler is instantiated once at startup and processes each `LogRecord` independently.

## Validation Rules

- Extra field values may be any type (`str`, `int`, `float`, `bool`, `None`, `dict`, `list`). The formatter converts all values to their `str()` representation.
- If no extra fields are present, the formatted output omits the ` | ` trailer entirely (no empty brackets, no trailing separators).
- Exception tracebacks are rendered by RichHandler (not the formatter) — no truncation or modification, with syntax highlighting for file paths and code.
- `markup=False` on RichHandler prevents user-controlled strings (URLs, blob names) from being interpreted as Rich markup.

## Extra Fields Inventory (all existing call sites)

### Index Population Pipeline

| Field Name | Type | Used By | Pipeline Step |
|------------|------|---------|---------------|
| `source_blob_name` | `str` | UrlToMarkdown, ProcessSingleUrl, url_processing_manager | Trigger / URL processing |
| `enqueued_count` | `int` | UrlToMarkdown, url_processing_manager | URL fan-out |
| `url` | `str` | ProcessSingleUrl, url_processing_manager | URL fetch |
| `error_type` | `str` | ProcessSingleUrl, url_processing_manager | URL fetch failure |
| `error_message` | `str` | ProcessSingleUrl, url_processing_manager | URL fetch failure |
| `processing_time_seconds` | `float` | ProcessSingleUrl, search_indexing_manager | Timing |
| `output_blob_name` | `str` | ProcessSingleUrl, url_processing_manager | Markdown storage |
| `content_length` | `int` | url_processing_manager | Markdown storage |
| `source_file_name` | `str` | MarkdownToSearchIndex, search_indexing_manager | Indexing trigger |
| `source_url` | `str` | search_indexing_manager | Indexing |
| `total_chunks` | `int` | search_indexing_manager | Chunking |
| `indexed_count` | `int` | search_indexing_manager | Document push |
| `failed_count` | `int` | search_indexing_manager | Document push |
| `chunk_count` | `int` | embedding_service, chunking_service | Chunking / Embedding |
| `batch_count` | `int` | embedding_service | Embedding |
| `container` | `str` | blob_service | Blob operations |
| `blob_name` | `str` | blob_service | Blob operations |
| `size_bytes` | `int` | blob_service | Blob operations |

### Query Pipeline

| Field Name | Type | Used By | Pipeline Step |
|------------|------|---------|---------------|
| `question_length` | `int` | SearchQuery, search_query_manager | Request receipt / completion |
| `has_answer` | `bool` | SearchQuery, search_query_manager | Query result |
| `error` | `str` | SearchQuery | Query failure |
| `response_time_seconds` | `float` | SearchQuery | Query timing |
