# Implementation Plan: Source URL Blob Metadata

**Branch**: `005-urlencode-blob-name` | **Date**: 2026-03-19 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/005-urlencode-blob-name/spec.md`

## Summary

Store the original source URL as blob metadata (`source_url`) when writing markdown blobs, and update the search indexing pipeline to read the source URL from blob metadata instead of deriving it from the blob name. Existing blob naming is preserved. No backward compatibility with pre-existing blobs.

## Technical Context

**Language/Version**: Python 3.11+  
**Primary Dependencies**: `azure-storage-blob` (blob metadata API), `azure-functions` (blob trigger)  
**Storage**: Azure Blob Storage (output container for markdown blobs)  
**Testing**: pytest (unit tests with mocked blob clients)  
**Target Platform**: Azure Functions v4 (Linux consumption/flex)  
**Project Type**: Serverless event-driven pipeline (Azure Functions)  
**Performance Goals**: <1% overhead from metadata write  
**Constraints**: `func.InputStream` does not expose blob metadata — must read via `BlobClient`  
**Scale/Scope**: All crawled URLs; no backward compatibility with pre-existing blobs

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Blob Processing | PASS | No change to trigger model; still Event Grid blob triggers |
| II. Python V2 Programming Model | PASS | No change to function definitions |
| III. Managed Identity & Secure Configuration | PASS | No new secrets; uses existing `DefaultAzureCredential` |
| IV. Minimal Dependencies | PASS | No new packages; `azure-storage-blob` already in requirements |
| V. Logging & Observability | PASS | Will log metadata write/read operations |
| VI. SOLID — Single Responsibility | PASS | `blob_service.py` handles blob I/O; manager orchestrates |
| VI. SOLID — Open/Closed | PASS | Adding `metadata` param to existing function; no structural change |
| VI. SOLID — Dependency Inversion | PASS | Manager calls service function, not SDK directly |
| VII. DRY | PASS | Blob metadata read added to `blob_service.py`, called from one place |

All gates pass. No violations.

## Project Structure

### Documentation (this feature)

```text
specs/005-urlencode-blob-name/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output (if applicable)
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
# Files modified by this feature:
services/
├── blob_service.py          # Add source_url metadata to write, add read_blob_metadata function
managers/
├── url_processing_manager.py # Pass source_url to write_markdown_blob
├── search_indexing_manager.py # Read source_url from blob metadata
function_app.py              # Pass blob name to search_indexing_manager for metadata lookup
```

**Structure Decision**: No new files or structure changes. This feature modifies four existing files within the established layered architecture.

## Complexity Tracking

No constitution violations. This section is intentionally empty.
