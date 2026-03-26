# Quickstart: Structured Logging with Rich

**Feature**: 008-structured-logging  
**Date**: 2026-03-25

## What This Feature Does

Replaces the default Azure Functions console logging with `rich.logging.RichHandler`, providing color-coded log levels, syntax-highlighted tracebacks, and visible `extra` context fields for both the **index population** and **query** pipelines.

Before (default handler — extra fields invisible):
```
SearchQuery failed
Indexing complete
```

After (RichHandler + StructuredFormatter — extra fields inline, color-coded):
```
[16:38:44] INFO     SearchQuery received | question_length=42                function_app.py:134
[16:38:52] ERROR    SearchQuery failed: Unauthorized | question_length=42 |  function_app.py:141
                    error=Unauthorized | response_time_seconds=8.45
                    ╭─── Traceback (most recent call last) ───╮
                    │ ...rich-formatted traceback...           │
                    ╰─────────────────────────────────────────╯
[16:40:01] INFO     Indexing complete | source_file_name=example.md |        search_indexing_manager.py:101
                    total_chunks=12 | indexed_count=12 | failed_count=0 |
                    processing_time_seconds=3.45
```

## How It Works

1. A new module `services/log_config.py` defines `StructuredFormatter` (renders extra fields) and `configure_logging()` (installs RichHandler).
2. `function_app.py` calls `configure_logging()` at import time (top of file).
3. RichHandler replaces the default StreamHandler on the root logger.
4. All existing `logger.info()`, `logger.error()`, etc. calls automatically use Rich formatting — zero changes to call sites.

## Verification Steps

### Step 1: Install dependencies and start

```bash
pip install -r requirements.txt   # installs rich
func start
```

### Step 2: Verify index population logging

Upload a `.txt` file with URLs to the input container. Watch the console for the full pipeline:

```
[16:40:00] INFO     UrlToMarkdown triggered | source_blob_name=urls.txt
[16:40:00] INFO     UrlToMarkdown complete — URLs enqueued | source_blob_name=urls.txt | enqueued_count=3
[16:40:01] INFO     ProcessSingleUrl triggered | url=https://example.com | source_blob_name=urls.txt
[16:40:03] INFO     URL processed successfully | url=https://example.com | output_blob_name=example.md | content_length=4096 | processing_time_seconds=2.10
[16:40:03] INFO     ProcessSingleUrl complete | url=https://example.com | output_blob_name=example.md | processing_time_seconds=2.15
[16:40:04] INFO     MarkdownToSearchIndex triggered | source_file_name=example.md
[16:40:05] INFO     Embeddings generated | chunk_count=8 | batch_count=1
[16:40:06] INFO     Indexing complete | source_file_name=example.md | source_url=https://example.com | total_chunks=8 | indexed_count=8 | failed_count=0 | processing_time_seconds=2.30
```

Verify that:
- Every step in the pipeline produces a log entry with context fields visible
- INFO entries appear in default color, WARNING in yellow, ERROR in red

### Step 3: Verify query logging

```bash
curl -X POST http://localhost:7071/api/search \
  -H "Content-Type: application/json" \
  -d '{"question": "What is the crawler architecture?"}'
```

Verify console shows:
```
[16:41:00] INFO     SearchQuery received | question_length=42
[16:41:02] INFO     Knowledge base query complete | question_length=42 | has_answer=True
[16:41:02] INFO     SearchQuery complete | question_length=42 | has_answer=True | response_time_seconds=1.85
```

### Step 4: Verify error formatting with Rich tracebacks

Temporarily set an invalid `SEARCH_ENDPOINT` in `local.settings.json`, then re-run the SearchQuery. Verify:
- ERROR appears in red
- Exception traceback is rendered with Rich syntax highlighting (boxed, with file paths and line numbers highlighted)
- Extra fields (question_length, error, response_time_seconds) are visible inline

### Step 5: Verify indexing error formatting

Upload a markdown file that will cause an embedding failure (e.g., disconnect from Azure OpenAI). Verify:
- ERROR "Embedding generation failed" appears in red with `source_file_name` and `error` fields visible
- The pipeline stops gracefully after the error

## No Configuration Required

The RichHandler is applied automatically at startup. No environment variables, `host.json` changes, or Application Insights configuration needed. The only change is `rich` added to `requirements.txt`.
