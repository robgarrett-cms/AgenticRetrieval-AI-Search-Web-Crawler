# AgenticRetrieval-AI-Search-Web-Crawler Constitution

## Core Principles

### I. Event-Driven Blob Processing
Azure Functions triggered by Event Grid events when blobs are created in Azure Blob Storage; function receives the blob from the event payload and delegates to a manager for processing; each function is a thin entry point — trigger binding + delegation only.

### II. Python V2 Programming Model
Use the Python V2 programming model for Azure Functions (`azure-functions` SDK); decorators-based function definitions in `function_app.py`; Python 3.10+ required.

### III. Managed Identity & Secure Configuration
Use Managed Identity for authenticating to Azure services (no connection strings in code); store all configuration (account names, endpoints) in application settings / environment variables; no secrets committed to source control.

### IV. Minimal Dependencies
Keep `requirements.txt` lean; only add packages that are directly required by the feature; no unnecessary abstractions or frameworks.

### V. Logging & Observability
Use the built-in `logging` module for structured log output; log blob name, size, and processing status on every invocation; Application Insights integration via host-level configuration.

### VI. SOLID Principles
- **Single Responsibility**: Each class/module has one reason to change. `function_app.py` only defines triggers and delegates to managers. Managers orchestrate workflows. Services perform atomic operations.
- **Open/Closed**: Extend functionality by adding new managers/services, not by modifying existing ones.
- **Liskov Substitution**: Services expose consistent interfaces; callers don't depend on implementation details.
- **Interface Segregation**: Keep service interfaces focused — one function per atomic operation.
- **Dependency Inversion**: Managers depend on service abstractions (function signatures), not on concrete SDK clients directly.

### VII. DRY (Don't Repeat Yourself)
No duplicated logic across files. Shared operations (blob reading, logging patterns, error handling) live in services. Orchestration logic lives in managers. `function_app.py` never contains business logic.

## Technology Stack

- **Runtime**: Python 3.11+
- **Azure Functions Core Tools**: v4
- **Trigger**: Event Grid Blob Trigger (`BLOB_CREATED` event type)
- **Storage SDK**: `azure-storage-blob` (to read blob contents)
- **Search SDK**: `azure-search-documents` (to index and query)
- **OpenAI SDK**: `openai` (for embeddings via Azure OpenAI)
- **Auth**: `azure-identity` (DefaultAzureCredential / Managed Identity)

## Project Structure

```
├── function_app.py          # Thin entry points — trigger bindings + delegation to managers
├── host.json                # Azure Functions host configuration
├── local.settings.json      # Local dev settings (git-ignored)
├── requirements.txt         # Python dependencies
├── managers/                # Orchestration layer — one manager per workflow
│   ├── url_processing_manager.py    # URL→Markdown workflow
│   ├── search_indexing_manager.py   # Markdown→Search Index workflow
│   └── search_query_manager.py     # Agentic Retrieval query workflow
├── services/                # Atomic operations — one responsibility per service
├── models/                  # Pydantic data models
└── tests/                   # Unit tests
```

## Governance
This constitution defines the architectural principles. All changes must maintain the layered architecture: `function_app.py` (triggers) → `managers/` (orchestration) → `services/` (atomic ops) → `models/` (data). Business logic in `function_app.py` is a violation.

**Version**: 2.0.0 | **Ratified**: 2026-03-18 | **Last Amended**: 2026-03-18
