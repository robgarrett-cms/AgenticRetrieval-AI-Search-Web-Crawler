# Implementation Plan: URL-to-Markdown Parser

**Branch**: `001-url-markdown-parser` | **Date**: 2026-03-18 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/001-url-markdown-parser/spec.md`

## Summary

Build a Python 3.11 Azure Function (V2 programming model) triggered by Event Grid blob events. When a `.txt` file containing one or more URLs (one per line) is dropped into an input blob container, the function fetches each URL's HTML content, converts it to markdown using `markdownify`, and stores the resulting `.md` files in an output blob container. Modeled after the C# `WebCrawler.cs` reference — crawl page, extract text content, produce output — but simplified to direct HTML→markdown conversion without chunking or enrichment.

## Technical Context

**Language/Version**: Python 3.11  
**Primary Dependencies**: `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `httpx`, `markdownify`, `beautifulsoup4`  
**Storage**: Azure Blob Storage (input container for `.txt` files, output container for `.md` files)  
**Testing**: `pytest` with `pytest-asyncio`  
**Target Platform**: Azure Functions v4 (Consumption or Flex Consumption plan), Linux  
**Project Type**: Serverless function (event-driven)  
**Performance Goals**: Process 10 URLs within 2 minutes of trigger  
**Constraints**: 30-second timeout per URL fetch, 5 MB max page size, Managed Identity auth only  
**Scale/Scope**: Single function, single trigger, batch size = 1 blob file at a time

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Blob Processing | **PASS** | Event Grid blob trigger, single function, single job |
| II. Python V2 Programming Model | **PASS** | Python 3.11, decorators-based `function_app.py` |
| III. Managed Identity & Secure Config | **PASS** | `DefaultAzureCredential` for blob access, env vars for config |
| IV. Minimal Dependencies | **JUSTIFIED** | Adding `pydantic`, `httpx`, `markdownify`, `beautifulsoup4` beyond constitution baseline — required for the feature (URL fetching, HTML→MD conversion, structured I/O per user requirement) |
| V. Logging & Observability | **PASS** | `logging` module, structured log per URL processed |

**Gate IV Violation Justification**: Constitution lists only `azure-functions`, `azure-storage-blob`, `azure-identity` as dependencies. This feature inherently requires HTTP fetching (`httpx`), HTML parsing (`beautifulsoup4`), HTML→markdown conversion (`markdownify`), and Pydantic models (user requirement). These are the minimum viable additions — no ORM, no web framework, no extra abstractions.

## Project Structure

### Documentation (this feature)

```text
specs/001-url-markdown-parser/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── function_app.py              # Azure Function entry point (Event Grid blob trigger)
├── host.json                    # Azure Functions host configuration
├── local.settings.json          # Local dev settings (git-ignored)
├── requirements.txt             # Python dependencies
├── .vscode/
│   ├── launch.json              # VS Code debug configuration for Azure Functions
│   ├── settings.json            # VS Code workspace settings
│   └── tasks.json               # VS Code tasks (func host start)
├── models/
│   ├── __init__.py
│   ├── input_models.py          # Pydantic models: UrlFileInput, UrlEntry
│   └── output_models.py         # Pydantic models: MarkdownResult, ProcessingResult
├── services/
│   ├── __init__.py
│   ├── blob_service.py          # Read input blob, write output markdown blobs
│   ├── url_parser.py            # Parse text file content into validated URL list
│   ├── web_crawler.py           # Fetch URL content via httpx (mirrors C# WebCrawler pattern)
│   └── markdown_converter.py   # HTML → Markdown conversion via beautifulsoup4 + markdownify
└── tests/
    ├── __init__.py
    ├── test_url_parser.py       # Unit tests for URL parsing logic
    ├── test_web_crawler.py      # Unit tests for web crawling (mocked HTTP)
    ├── test_markdown_converter.py # Unit tests for HTML→MD conversion
    └── test_blob_service.py     # Unit tests for blob read/write (mocked)
```

**Structure Decision**: Single-project layout with `models/` (Pydantic input/output), `services/` (business logic), and `tests/` at root level. The `function_app.py` at root is the Azure Functions V2 entry point. `.vscode/` directory enables F5 debugging per user requirement.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Extra deps (`pydantic`, `httpx`, `markdownify`, `beautifulsoup4`) | Core feature requires HTTP fetching, HTML parsing, HTML→MD conversion, and structured Pydantic I/O (user requirement) | No built-in stdlib equivalent for HTML→markdown; `urllib` lacks async/timeout control; dict-based I/O rejected per user requirement for Pydantic models |
