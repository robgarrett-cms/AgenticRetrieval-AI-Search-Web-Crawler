# AgenticRetrieval-AI-Search-Web-Crawler Development Guidelines

Auto-generated from all feature plans. Last updated: 2026-04-13

## Active Technologies
- Python 3.11 + `azure-search-documents` (>=11.6.0b13 for agentic retrieval), `openai`, `tiktoken` (for token-aware chunking), plus existing deps from Feature 001 (002-search-agentic-retrieval)
- Azure Blob Storage (markdown-output container as input), Azure AI Search (index as output) (002-search-agentic-retrieval)
- Python 3.11 + Existing deps (`openai`, `azure-search-documents`) — no new packages needed (004-enriched-indexing)
- Python 3.11+ + `azure-storage-blob` (blob metadata API), `azure-functions` (blob trigger) (005-urlencode-blob-name)
- Azure Blob Storage (output container for markdown blobs) (005-urlencode-blob-name)
- Python 3.11 + `azure-functions`, `azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`, `openai`, `tenacity`, `tiktoken`, `httpx`, `pydantic` (006-perf-scale-improvements)
- Azure Blob Storage (containers: `url-input`, `markdown-output`), Azure Storage Queue (`url-processing`) (006-perf-scale-improvements)
- Python 3.11+ + Python `logging` module (stdlib), `azure-functions` SDK (008-structured-logging)
- N/A (logging is console/stdout only) (008-structured-logging)
- Python 3.11+ + `rich` (new), Python `logging` module (stdlib), `azure-functions` SDK (008-structured-logging)
- Bicep (Azure Resource Manager DSL) + Azure CLI (`az`), Bicep CLI (bundled with `az`), Azure Functions Core Tools (`func`) (009-azure-deploy-infra)
- Azure Blob Storage + Azure Queue Storage (provisioned by Bicep) (009-azure-deploy-infra)
- Bicep (IaC) + PowerShell (deploy script) + Python 3.11 (app code) + Azure CLI (`az`), Azure Developer CLI (`azd` >= 1.5.0), Bicep CLI (bundled with `az`) (009-azure-deploy-infra)
- Azure Blob Storage + Azure Queue Storage (provisioned by existing Bicep modules) (009-azure-deploy-infra)
- Python 3.11+ + `azure-functions`, `azure-storage-blob`, `azure-storage-queue`, `azure-identity`, `httpx`, `beautifulsoup4`, `markdownify`, `pydantic`, `tenacity` (010-domain-depth-crawl)
- Azure Blob Storage (markdown-output container for processed content + blob metadata for content hashes) (010-domain-depth-crawl)
- Python 3.11+ + `azure-functions`, `azure-storage-blob`, `azure-identity`, `httpx`, `beautifulsoup4`, `markdownify`, `pydantic`, `tenacity` (010-domain-depth-crawl)
- Azure Blob Storage (`markdown-output` container for processed content + blob metadata for content hashes) (010-domain-depth-crawl)
- Python 3.11+ + `azure-search-documents` (SearchClient for filter-based query and delete), `azure-identity` (DefaultAzureCredential), `tenacity` (retry) (011-orphan-chunk-cleanup)
- Azure Blob Storage (markdown-output container), Azure AI Search (index with `source_url` filterable field) (011-orphan-chunk-cleanup)
- Python 3.11+ + `azure-storage-queue` (QueueClient for enqueue), `azure-search-documents` (SearchClient for delete), `azure-identity` (DefaultAzureCredential), `tenacity` (retry), `httpx` (URL fetching) (012-crawl-queue-fanout)
- Azure Blob Storage (markdown-output), Azure Storage Queue (url-processing), Azure AI Search (index) (012-crawl-queue-fanout)
- Python 3.11+ + `openai` (GPT enrichment), `azure-search-documents` (index schema), `tenacity` (retry), `tiktoken` (token truncation) (013-enrichment-quality-upgrade)
- Azure AI Search (index with 6 new entity fields), Azure Blob Storage (unchanged) (013-enrichment-quality-upgrade)
- Python 3.11+ + `azure-cosmos>=4.7.0` (new), `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `tenacity` (014-cosmos-pipeline-logging)
- Azure Cosmos DB NoSQL (serverless) — `pipeline-logs` database with `ingestion-logs` and `query-logs` containers; Azure Blob Storage `pipeline-logs` container (Tier 2 fallback) (014-cosmos-pipeline-logging)
- Python 3.11+ + `azure-functions` (timer trigger decorator), existing deps (`azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`, `azure-cosmos`, `azure-identity`, `pydantic`, `tenacity`) (015-ingestion-schedule)
- Azure Cosmos DB (`ingestion-logs` container — existing), Azure Blob Storage (`markdown-output` — existing), Azure AI Search (existing index) (015-ingestion-schedule)

- Python 3.11 + `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `httpx`, `markdownify`, `beautifulsoup4` (001-url-markdown-parser)

## Project Structure

```text
src/
tests/
```

## Commands

cd src; pytest; ruff check .

## Code Style

Python 3.11: Follow standard conventions

## Recent Changes
- 015-ingestion-schedule: Added Python 3.11+ + `azure-functions` (timer trigger decorator), existing deps (`azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`, `azure-cosmos`, `azure-identity`, `pydantic`, `tenacity`)
- 014-cosmos-pipeline-logging: Added Python 3.11+ + `azure-cosmos>=4.7.0` (new), `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `tenacity`
- 013-enrichment-quality-upgrade: Added Python 3.11+ + `openai` (GPT enrichment), `azure-search-documents` (index schema), `tenacity` (retry), `tiktoken` (token truncation)


<!-- MANUAL ADDITIONS START -->
<!-- MANUAL ADDITIONS END -->
