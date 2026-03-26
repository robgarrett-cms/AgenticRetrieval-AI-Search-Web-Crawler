# Implementation Plan: Structured Logging with Rich

**Branch**: `008-structured-logging` | **Date**: 2026-03-25 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/008-structured-logging/spec.md`

## Summary

Replace the default Azure Functions console logging with `rich.logging.RichHandler` and a custom `StructuredFormatter` that renders `extra` dict fields inline. This provides color-coded log levels, syntax-highlighted tracebacks, and visible structured context for both the **index population pipeline** (URL ingestion → markdown → enrichment → chunking → embedding → push) and the **query pipeline** (request → knowledge base retrieval → response). No changes to existing log call sites.

## Technical Context

**Language/Version**: Python 3.11+  
**Primary Dependencies**: `rich` (new), Python `logging` module (stdlib), `azure-functions` SDK  
**Storage**: N/A (logging is console/stdout only)  
**Testing**: Manual integration test (trigger indexing + query, verify console output)  
**Target Platform**: Azure Functions v4 (local dev + deployed)  
**Project Type**: Serverless web-service (Azure Functions)  
**Performance Goals**: Zero measurable overhead (formatter runs per log record, sub-millisecond)  
**Constraints**: Must not break Azure Functions host log routing; must not interfere with Application Insights  
**Scale/Scope**: ~40 existing log statements across 9 Python modules; covers both indexing and query pathways

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | No changes to triggers or function_app.py delegation pattern |
| II. Python V2 Programming Model | ✅ PASS | No changes to function definitions |
| III. Managed Identity & Secure Configuration | ✅ PASS | No auth/credential changes. `tracebacks_show_locals=False` prevents leaking secrets in tracebacks |
| IV. Minimal Dependencies | ⚠️ JUSTIFIED | Adding `rich` — justified by FR-001 (color-coded levels), FR-004 (syntax-highlighted tracebacks). Cannot be achieved with stdlib alone without reimplementing ANSI terminal handling. See Complexity Tracking. |
| V. Logging & Observability | ✅ PASS | Directly improves this principle; preserves `extra` dict pattern, adds visibility for indexing + query pipelines. `RichHandler` is a standard `logging.Handler` subclass — the built-in logging module is still used as the core framework. `rich` provides only the handler/formatter layer. |
| VI. SOLID Principles | ✅ PASS | Single responsibility: one new module for log configuration |
| VII. DRY | ✅ PASS | Formatter defined once, applied globally — no duplication |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | No changes to retry/backoff patterns |
| IX. Thread-Safety & Concurrency | ✅ PASS | RichHandler is thread-safe (Rich Console acquires lock on write); Formatter is stateless |
| X. Client Caching | ✅ PASS | No SDK client changes |

**Gate result**: PASS with one justified deviation (Principle IV). Proceed to Phase 0.

### Post-Design Re-Check

All principles still PASS after Phase 1 design. The design adds one new `services/log_config.py` module (follows existing services layer), calls it once from `function_app.py` at import time, and the `rich` dependency is proportionate to the value delivered.

## Project Structure

### Documentation (this feature)

```text
specs/008-structured-logging/
├── plan.md              # This file
├── research.md          # Phase 0 output — 8 research decisions
├── data-model.md        # Phase 1 output — entity definitions + extra fields inventory  
├── quickstart.md        # Phase 1 output — verification steps
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py          # Modified: import + call configure_logging()
├── requirements.txt         # Modified: add rich
├── services/
│   └── log_config.py        # NEW: StructuredFormatter + RichHandler + configure_logging()
```

**Structure Decision**: Single new module `services/log_config.py` following the existing services pattern. The formatter is a service-level atomic operation (formatting log records). Configuration is invoked once from `function_app.py` at import time, before any logger is used. No contracts/ directory needed — this feature adds no external interfaces.

## Pipeline Logging Coverage

### Index Population Pipeline (existing log points made visible)

```
UrlToMarkdown (blob trigger)
  ├─ INFO  "UrlToMarkdown triggered"          | source_blob_name
  ├─ WARN  "Skipping non-.txt file"           | source_blob_name  
  └─ INFO  "UrlToMarkdown complete"           | source_blob_name, enqueued_count

ProcessSingleUrl (queue trigger)  
  ├─ INFO  "ProcessSingleUrl triggered"       | url, source_blob_name
  ├─ INFO  "URL processing started"           | url, source_blob_name
  ├─ INFO  "URL processed successfully"       | url, output_blob_name, content_length, processing_time
  ├─ WARN  "URL processing failed"            | url, error_type, error_message
  ├─ ERROR "ProcessSingleUrl failed"          | url, error_type, error_message, processing_time
  └─ INFO  "ProcessSingleUrl complete"        | url, output_blob_name, processing_time

MarkdownToSearchIndex (blob trigger)
  ├─ INFO  "MarkdownToSearchIndex triggered"  | source_file_name
  ├─ WARN  "Skipping non-.md file"            | source_file_name
  ├─ WARN  "Empty markdown file"              | source_file_name
  ├─ ERROR "Document enrichment failed"       | source_file_name, error
  ├─ WARN  "No chunks produced"               | source_file_name
  ├─ ERROR "Embedding generation failed"      | source_file_name, error
  ├─ WARN  "ensure_search_resources retrying" | attempt_number
  ├─ INFO  "Embeddings generated"             | chunk_count, batch_count
  ├─ WARN  "Failed documents in push"         | failed details
  └─ INFO  "Indexing complete"                | source_file_name, source_url, total_chunks, indexed_count, failed_count, processing_time
```

### Query Pipeline (existing log points made visible)

```
SearchQuery (HTTP trigger)
  ├─ INFO  "SearchQuery received"             | question_length
  ├─ INFO  "Knowledge base query complete"    | question_length, has_answer
  ├─ ERROR "SearchQuery failed: <exc>"        | question_length, error, response_time (+ Rich traceback)
  └─ INFO  "SearchQuery complete"             | question_length, has_answer, response_time
```

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Principle IV: adding `rich` dependency | Color-coded log levels (FR-001), syntax-highlighted tracebacks (FR-004), and terminal-aware formatting cannot be achieved with stdlib `logging` alone | Implementing ANSI color codes manually would be fragile, non-portable, and duplicate work that `rich` already provides reliably |
