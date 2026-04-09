<!--
Sync Impact Report:
- Version: 2.1.2
- Last amendment: 2026-04-09

Amendment history:
  2.0.0 → 2.1.0 (MINOR): Added principles VIII–X (Resilience, Thread-Safety, Client Caching);
    broadened "I. Event-Driven Blob Processing" → "I. Event-Driven Processing" (queue triggers).
  2.1.0 → 2.1.1 (PATCH): Wording clarifications.
  2.1.1 → 2.1.2 (PATCH): Broadened Principle I to include HTTP triggers; updated Project Structure
    to reflect 010-domain-depth-crawl changes (DomainCrawl replaces UrlToMarkdown, added
    domain_crawl_manager, content_hash_service, link_discovery_service; removed url_parser).

- Templates requiring updates: None
- Follow-up TODOs: None
-->

# AgenticRetrieval-AI-Search-Web-Crawler Constitution

## Core Principles

### I. Event-Driven Processing
Azure Functions triggered by events — Event Grid blob triggers for file
processing, Storage Queue triggers for fan-out workloads, HTTP triggers
for on-demand operations. Each function is a thin entry point: trigger
binding + delegation to a manager only. No business logic in
`function_app.py`. Functions MUST delegate all orchestration to the
`managers/` layer.

### II. Python V2 Programming Model
Use the Python V2 programming model for Azure Functions
(`azure-functions` SDK); decorators-based function definitions in
`function_app.py`; Python 3.11+ required.

### III. Managed Identity & Secure Configuration
Use Managed Identity (`DefaultAzureCredential`) for authenticating to
all Azure services — no API keys or connection strings in application
code. Store all configuration (account names, endpoints, queue names)
in application settings / environment variables. No secrets committed
to source control.

### IV. Minimal Dependencies
Keep `requirements.txt` lean; only add packages that are directly
required by the feature. Every new dependency MUST be justified by a
functional requirement. No unnecessary abstractions or frameworks.

### V. Logging & Observability
Use the built-in `logging` module for structured log output with
`extra` dicts. Log blob name, URL, processing time, and outcome on
every invocation. Retry attempts MUST be logged via `before_sleep`
callbacks. Application Insights integration via host-level
configuration.

### VI. SOLID Principles
- **Single Responsibility**: Each class/module has one reason to
  change. `function_app.py` only defines triggers and delegates to
  managers. Managers orchestrate workflows. Services perform atomic
  operations.
- **Open/Closed**: Extend functionality by adding new
  managers/services, not by modifying existing ones.
- **Liskov Substitution**: Services expose consistent interfaces;
  callers do not depend on implementation details.
- **Interface Segregation**: Keep service interfaces focused — one
  function per atomic operation.
- **Dependency Inversion**: Managers depend on service abstractions
  (function signatures), not on concrete SDK clients directly.

### VII. DRY (Don't Repeat Yourself)
No duplicated logic across files. Shared operations (blob
reading/writing, queue enqueueing, logging patterns, error handling)
live in services. Orchestration logic lives in managers.
`function_app.py` never contains business logic. Retry patterns MUST
be consistent across all services that call external APIs.

### VIII. Resilience & Rate-Limit Protection
All calls to external APIs (Azure OpenAI, Azure AI Search) MUST use
retry with exponential backoff for transient errors (429, 5xx,
timeout). Use `tenacity` library for retry decorators. Concurrency
MUST be controlled via `host.json` settings
(`maxDegreeOfParallelism` for blob triggers, `batchSize` for queue
triggers) to stay within API rate limits. Batch sizes for API calls
MUST respect per-request limits (e.g., embedding batch size, document
push payload size).

### IX. Thread-Safety & Concurrency
Module-level mutable state shared across concurrent invocations MUST
be protected by `threading.Lock`. Use double-checked locking for
expensive one-time initialization (check flag → acquire lock → check
flag again → proceed). Exception handlers MUST only catch specific
expected exceptions (e.g., `ResourceNotFoundError`), never broad
`except Exception` that swallows transient errors.

### X. Client Caching
Azure SDK clients (`BlobServiceClient`, `SearchIndexClient`,
`AzureOpenAI`) MUST be instantiated once at module level and reused
across invocations within the same process. Per-invocation client
creation is a violation — it wastes cold-start latency and memory.
All cached clients MUST be thread-safe (verified by SDK
documentation).

## Technology Stack

- **Runtime**: Python 3.11+
- **Azure Functions Core Tools**: v4
- **Triggers**: Event Grid Blob Trigger, Storage Queue Trigger,
  HTTP Trigger
- **Storage SDK**: `azure-storage-blob` (blob read/write),
  `azure-storage-queue` (queue fan-out)
- **Search SDK**: `azure-search-documents` (index and query)
- **OpenAI SDK**: `openai` (embeddings and GPT via Azure OpenAI)
- **Auth**: `azure-identity` (DefaultAzureCredential / Managed
  Identity)
- **Retry**: `tenacity` (exponential backoff for transient API
  errors)
- **Tokenization**: `tiktoken` (token-based content truncation)
- **Validation**: `pydantic` (input/output models)
- **HTTP**: `httpx` (URL fetching with streaming and size guards)
- **Logging**: `rich` (RichHandler for color-coded console output
  and syntax-highlighted tracebacks; standard `logging.Handler`
  subclass)

## Project Structure

```
├── function_app.py          # Thin entry points (4 functions):
│                            #   DomainCrawl (HTTP trigger)
│                            #   ProcessSingleUrl (queue trigger)
│                            #   MarkdownToSearchIndex (blob trigger)
│                            #   SearchQuery (HTTP trigger)
├── host.json                # Concurrency controls + extension config
├── local.settings.json      # Local dev settings (git-ignored)
├── requirements.txt         # Python dependencies
├── managers/                # Orchestration layer
│   ├── domain_crawl_manager.py      # BFS domain crawl orchestration
│   ├── url_processing_manager.py    # Single-URL processing
│   ├── search_indexing_manager.py   # Markdown→Search Index (with retry)
│   └── search_query_manager.py      # Agentic Retrieval query
├── services/                # Atomic operations (one responsibility each)
│   ├── blob_service.py      # Blob read/write + list + delete
│   ├── content_hash_service.py # SHA-256 content change detection
│   ├── link_discovery_service.py # URL extraction + normalization
│   ├── embedding_service.py # Batched embeddings with retry
│   ├── enrichment_service.py# GPT enrichment with retry
│   ├── search_indexer.py    # Batched document push with retry
│   ├── search_setup.py      # Thread-safe resource provisioning
│   ├── web_crawler.py       # URL fetching with httpx
│   └── markdown_converter.py # HTML → markdown conversion
├── models/                  # Pydantic data models
└── prompts/                 # LLM prompt constants
```

## Governance

This constitution defines the architectural principles for the
AgenticRetrieval-AI-Search-Web-Crawler project. All changes MUST
maintain the layered architecture:

`function_app.py` (triggers) → `managers/` (orchestration) →
`services/` (atomic ops) → `models/` (data)

Business logic in `function_app.py` is a violation. Broad exception
swallowing (e.g., `except Exception` where only
`ResourceNotFoundError` is expected) is a violation. Per-invocation
SDK client creation is a violation.

### Amendment Procedure

1. Propose amendment via PR with rationale.
2. Verify all existing code complies with the amended principle.
3. Update version following semver:
   - MAJOR: Principle removal or backward-incompatible redefinition.
   - MINOR: New principle added or existing principle materially
     expanded.
   - PATCH: Wording clarifications, typo fixes, non-semantic
     refinements.

### Compliance Review

Every feature plan MUST include a Constitution Check table verifying
compliance with all principles before implementation proceeds.

**Version**: 2.1.2 | **Ratified**: 2026-03-18 | **Last Amended**: 2026-04-09
