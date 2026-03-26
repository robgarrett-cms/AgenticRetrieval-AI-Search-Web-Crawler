# AgenticRetrieval-AI-Search-Web-Crawler Development Guidelines

Auto-generated from all feature plans. Last updated: 2026-03-19

## Active Technologies
- Python 3.11 + `azure-search-documents` (>=11.6.0b13 for agentic retrieval), `openai`, `tiktoken` (for token-aware chunking), plus existing deps from Feature 001 (002-search-agentic-retrieval)
- Azure Blob Storage (markdown-output container as input), Azure AI Search (index as output) (002-search-agentic-retrieval)
- Python 3.11 + Existing deps (`openai`, `azure-search-documents`) — no new packages needed (004-enriched-indexing)
- Python 3.11+ + `azure-storage-blob` (blob metadata API), `azure-functions` (blob trigger) (005-urlencode-blob-name)
- Azure Blob Storage (output container for markdown blobs) (005-urlencode-blob-name)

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
- 005-urlencode-blob-name: Added Python 3.11+ + `azure-storage-blob` (blob metadata API), `azure-functions` (blob trigger)
- 004-enriched-indexing: Added Python 3.11 + Existing deps (`openai`, `azure-search-documents`) — no new packages needed
- 002-search-agentic-retrieval: Added Python 3.11 + `azure-search-documents` (>=11.6.0b13 for agentic retrieval), `openai`, `tiktoken` (for token-aware chunking), plus existing deps from Feature 001


<!-- MANUAL ADDITIONS START -->
<!-- MANUAL ADDITIONS END -->
