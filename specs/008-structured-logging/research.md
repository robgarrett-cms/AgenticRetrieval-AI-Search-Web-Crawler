# Research: Structured Logging with Rich

**Feature**: 008-structured-logging  
**Date**: 2026-03-25

## R1: RichHandler for Python logging — how it works

**Decision**: Use `rich.logging.RichHandler` as the console log handler. RichHandler is a drop-in replacement for `logging.StreamHandler` that provides: color-coded log levels (INFO=default, WARNING=yellow, ERROR=red bold), Rich-formatted tracebacks with syntax highlighting, and configurable timestamp rendering.

**Rationale**: RichHandler integrates with Python's standard `logging` module. It accepts a standard `logging.Formatter` for message formatting, so we can attach a custom formatter that renders `extra` fields inline. No changes to existing log call sites are needed — RichHandler works with any logger that uses the standard `logging.Logger` API.

**Key configuration options**:
- `rich_tracebacks=True`: Enables Rich-formatted tracebacks with syntax highlighting (file paths, line numbers, code context).
- `tracebacks_show_locals=False`: Avoids printing local variables in tracebacks (could leak sensitive data like credentials).
- `show_time=True`: RichHandler renders timestamps in its own format (avoids duplicating the Functions host timestamp).
- `show_path=True`: Shows the source file path in log output (aids debugging).
- `markup=False`: Disables Rich markup interpretation in log messages (prevents injection of Rich markup through user-controlled strings like URLs).
- `log_time_format="[%X]"`: Short time format since the Functions host already provides full timestamps.

**Alternatives considered**:
- **Custom `logging.Formatter` only (no Rich)**: Would require manual ANSI color codes and traceback formatting. Rejected — Rich provides this out of the box with better quality.
- **`python-json-logger`**: Renders structured logs as JSON. Rejected — JSON lines are harder to scan in a console. The goal is human-readable output.
- **`structlog`**: Full structured logging framework. Rejected — violates Constitution Principle IV (Minimal Dependencies) more heavily than Rich, and requires changing all call sites.

## R2: Rendering `extra` dict fields with RichHandler

**Decision**: Subclass `logging.Formatter` and override `format()` to extract extra fields from the `LogRecord` and append them as `key=value` pairs separated by ` | ` after the message. Attach this custom formatter to the `RichHandler` instance.

**Rationale**: RichHandler delegates message formatting to whatever `logging.Formatter` is set on it. The formatter's `format()` method is called to produce the message string, and RichHandler then applies its visual enhancements (color, traceback rendering). By appending extra fields in the formatter, they become part of the rendered message.

The standard `LogRecord` has a known set of attributes. Any attribute NOT in this standard set was injected via `extra`. Extract them by computing `record.__dict__.keys() - STANDARD_ATTRS`.

**Standard `LogRecord` attributes** (Python 3.11+): `name`, `msg`, `args`, `levelname`, `levelno`, `pathname`, `filename`, `module`, `exc_info`, `exc_text`, `stack_info`, `lineno`, `funcName`, `created`, `msecs`, `relativeCreated`, `thread`, `threadName`, `process`, `processName`, `message`, `asctime`, `taskName`.

## R3: Azure Functions host interaction with RichHandler

**Decision**: Replace the formatter (and optionally the handler) on the root logger at module import time in `function_app.py`. Two approaches:
1. **Replace formatter on existing handler**: Safe but the default StreamHandler doesn't support Rich tracebacks.
2. **Replace the handler entirely**: Remove existing root handlers and add a `RichHandler`. This is the preferred approach — it gives full Rich functionality.

The Azure Functions Python V2 worker uses the standard `logging` module. The worker captures output from root logger handlers and forwards it to the Functions host. Replacing the handler preserves this forwarding mechanism.

**Rationale**: Adding a handler (rather than replacing) would duplicate log lines. Replacing ensures exactly one output per record, routed through the Functions host pipeline.

**Risk mitigation**: If RichHandler fails to initialize (e.g., `rich` not installed), fall back to the default handler. This is a defensive measure — in practice, `rich` will always be in `requirements.txt`.

## R4: Thread-safety with RichHandler

**Decision**: RichHandler is thread-safe. Rich's `Console` object used internally by RichHandler acquires a lock on write. Combined with Python logging's built-in handler-level lock, there are no concurrency concerns. Constitution Principle IX is satisfied.

## R5: Preserving Azure SDK log suppression

**Decision**: Keep the existing `setLevel(logging.WARNING)` calls for Azure SDK loggers. These control which records are emitted, not how they are formatted. Orthogonal to the handler change — no modifications needed.

## R6: Impact on `requirements.txt` — Constitution Principle IV justification

**Decision**: Add `rich` to `requirements.txt`. 

**Justification per Principle IV** (Minimal Dependencies): The `rich` library is directly required by FR-001 (color-coded levels), FR-004 (syntax-highlighted tracebacks), and User Story 3 (color-coded log levels). These features cannot be achieved with stdlib `logging` alone without reimplementing significant ANSI terminal handling code. Rich is a single dependency with no transitive dependencies beyond `markdown-it-py` and `pygments` (both already commonly used). The dependency is proportionate to the value delivered.

## R7: Logging coverage for index population pipeline

**Decision**: The existing codebase already has comprehensive logging across the indexing pipeline. The following log points already exist and will become visible with RichHandler:

| Step | Module | Existing Log Points |
|------|--------|-------------------|
| Trigger | `function_app.py` | `MarkdownToSearchIndex triggered`, `Skipping non-.md file` |
| Enrichment | `search_indexing_manager.py` | `Document enrichment failed — aborting indexing` |
| Chunking | `search_indexing_manager.py` | `No chunks produced from markdown`; `chunking_service.py` logs chunk count |
| Embedding | `search_indexing_manager.py` | `Embedding generation failed — aborting indexing`; `embedding_service.py` logs batch count |
| Resource provisioning | `search_indexing_manager.py` | `ensure_search_resources retrying` (via tenacity before_sleep) |
| Document push | `search_indexer.py` | push success/failure counts |
| Completion | `search_indexing_manager.py` | `Indexing complete` with full metrics |

**Conclusion**: No new log statements are required for the indexing pipeline. The existing ~40 log call sites across managers and services already cover every step. The problem is that their `extra` context fields are invisible — this feature fixes that by making them rendered via RichHandler + StructuredFormatter.

## R8: Logging coverage for query pipeline

**Decision**: The existing codebase covers the query pipeline:

| Step | Module | Existing Log Points |
|------|--------|-------------------|
| Request receipt | `function_app.py` | `SearchQuery received` with question_length |
| Query execution | `search_query_manager.py` | `Knowledge base query complete` with has_answer |
| Failure | `function_app.py` | `SearchQuery failed: %s` with exc_info, error, response_time |
| Completion | `function_app.py` | `SearchQuery complete` with has_answer, response_time |

**Conclusion**: The query pipeline logging is already in place. RichHandler will make the error details (currently hidden in `extra`) visible in the console.
