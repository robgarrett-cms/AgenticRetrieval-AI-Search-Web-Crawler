# Tasks: Search Agentic Retrieval Indexer

**Input**: Design documents from `/specs/002-search-agentic-retrieval/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: Not explicitly requested in specification — test tasks are omitted.

**Organization**: Tasks grouped by user story. This feature extends the existing function app from Feature 001.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)

## Phase 1: Setup (Extend Existing Project)

**Purpose**: Add new dependencies, env vars, and directory structure

- [x] T001 Update `requirements.txt` to add `azure-search-documents>=11.6.0b13`, `openai`, `tiktoken`
- [x] T002 [P] Update `local.settings.json` to add `SEARCH_ENDPOINT`, `SEARCH_INDEX_NAME`, `KNOWLEDGE_SOURCE_NAME`, `KNOWLEDGE_BASE_NAME`, `AOAI_ENDPOINT`, `AOAI_EMBEDDING_DEPLOYMENT`, `AOAI_EMBEDDING_MODEL`, `AOAI_GPT_DEPLOYMENT`, `AOAI_GPT_MODEL`, `CHUNK_MAX_TOKENS`, `CHUNK_OVERLAP_TOKENS`
- [x] T003 [P] Create `scripts/` directory with `scripts/__init__.py`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Pydantic models and core services for chunking, embedding, and search indexing

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [x] T004 [P] Create `MarkdownChunk`, `SearchDocument`, and `IndexingResult` Pydantic models in `models/search_models.py` per data-model.md
- [x] T005 [P] Update `models/__init__.py` to re-export new models from `search_models.py`
- [x] T006 Implement `chunking_service.py` in `services/chunking_service.py` — `chunk_markdown(content: str, source_url: str, source_file_name: str) -> list[MarkdownChunk]` that splits markdown by headings (H1/H2/H3), falls back to token-window chunking (max tokens from `CHUNK_MAX_TOKENS`, overlap from `CHUNK_OVERLAP_TOKENS`), uses `tiktoken` cl100k_base for token counting (FR-002)
- [x] T007 Implement `embedding_service.py` in `services/embedding_service.py` — `generate_embeddings(texts: list[str]) -> list[list[float]]` using `openai.AzureOpenAI` with `DefaultAzureCredential`, `AOAI_ENDPOINT`, `AOAI_EMBEDDING_DEPLOYMENT` env vars; returns 3072-dim vectors (FR-003)
- [x] T008 Implement `search_indexer.py` in `services/search_indexer.py` — `push_documents(documents: list[dict]) -> tuple[int, int]` using `SearchIndexingBufferedSender` with `DefaultAzureCredential`, `SEARCH_ENDPOINT`, `SEARCH_INDEX_NAME` env vars; returns (success_count, failure_count); uses upsert/merge_or_upload action (FR-004, FR-005)
- [x] T009 Implement document ID generation helper in `services/search_indexer.py` — `generate_document_id(source_url: str, chunk_index: int) -> str` using SHA-256 hash truncated to 44 chars base64url
- [x] T010 Update `services/__init__.py` to re-export new functions from `chunking_service`, `embedding_service`, `search_indexer`

**Checkpoint**: Foundation ready — all models and services for the indexing pipeline are in place.

---

## Phase 3: User Story 1 — Index a Single Markdown File (Priority: P1) 🎯 MVP

**Goal**: A `.md` file in `markdown-output` triggers the second function → chunks → embeds → pushes to AI Search index.

**Independent Test**: Upload `.md` file to `markdown-output` → verify documents in Azure AI Search index.

### Implementation for User Story 1

- [x] T011 [US1] Add second function `MarkdownToSearchIndex` to `function_app.py` with `@app.blob_trigger()` on `%OUTPUT_CONTAINER_NAME%/{name}` with `source="EventGrid"`, wire pipeline: read blob → skip non-.md → chunk → embed → push → log result
- [x] T012 [US1] Implement orchestration logic in the second function — read blob content, call `chunk_markdown()`, call `generate_embeddings()` for all chunk texts, build search document dicts with `generate_document_id()`, call `push_documents()`, aggregate into `IndexingResult`, log summary (FR-001, FR-004, FR-010)
- [x] T013 [US1] Add structured logging per logging contract — function triggered, markdown chunked, embeddings generated, documents pushed, processing complete
- [x] T014 [US1] Add empty file guard — if blob content is empty, log warning and return early
- [x] T015 [US1] Add `.md` extension check — skip non-`.md` blobs with warning log
- [x] T016 [US1] Suppress Azure SDK verbose logs for `azure.search` in `function_app.py`

**Checkpoint**: User Story 1 complete. Upload `.md` → documents appear in AI Search index.

---

## Phase 4: User Story 2 — Auto-Setup Search Resources (Priority: P1)

**Goal**: When the indexing function triggers, it automatically checks if the index, knowledge source, and knowledge base exist. If not, it creates them before proceeding.

**Independent Test**: Delete the index → upload `.md` file → verify the function auto-creates index + knowledge source + knowledge base, then indexes the document.

### Implementation for User Story 2

- [x] T017 [US2] Create `services/search_setup.py` — `ensure_search_resources()` that checks if index, knowledge source, and knowledge base exist (via get + ResourceNotFoundError), creates them if missing, with process-level cache to skip re-check on warm invocations (FR-006, FR-007, FR-008)
- [x] T018 [US2] Call `ensure_search_resources()` in `MarkdownToSearchIndex` function in `function_app.py` — runs before document push on every invocation
- [x] T019 [US2] Removed `scripts/setup_search.py` — `ensure_search_resources()` is called directly from `function_app.py`
- [x] T020 [US2] Use DefaultAzureCredential in `services/search_setup.py` for all Azure AI Search operations (FR-009)

**Checkpoint**: Delete index → upload `.md` → function auto-creates everything and indexes successfully.

---

## Phase 5: User Story 3 — Query Script (Priority: P2)

**Goal**: Validate end-to-end by querying the knowledge base via agentic retrieval.

**Independent Test**: After indexing documents, run query script → get grounded answer with citations.

### Implementation for User Story 3

- [x] T021 [US3] Create `scripts/ask.ps1` (originally planned as `scripts/query_search.py`) — PowerShell CLI tool that POSTs a natural language question to `/api/search`, parses the JSON response, and prints `formatted_answer` + the Related Links section. Resolves the deployed function app + key automatically from the resource group. *Renamed during implementation to align with PowerShell-first scripting convention used elsewhere in this repo.*

**Checkpoint**: Full end-to-end validated: URLs → markdown → index → agentic retrieval answers.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Final cleanup and documentation

- [x] T022 [P] Update `local.settings.sample.json` to include new env vars (with placeholder values)
- [x] T023 [P] Update `README.md` to document the second function, setup script, and query script
- [x] T024 Install new dependencies in venv and verify imports

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Phase 1 (T001 for deps)
- **User Story 1 (Phase 3)**: Depends on Phase 2
- **User Story 2 (Phase 4)**: Independent of US1 (setup script is standalone)
- **User Story 3 (Phase 5)**: Depends on US1 + US2 (need indexed docs + knowledge base)
- **Polish (Phase 6)**: Depends on all user stories

### Parallel Opportunities

- T002 and T003 can run in parallel (Phase 1)
- T004 and T005 can run in parallel (Phase 2 models)
- T022 and T023 can run in parallel (Phase 6)
- US1 (Phase 3) and US2 (Phase 4) can run in parallel (different files)

---

## Implementation Strategy

### MVP First (User Story 1 + 2)

1. Phase 1: Setup deps and env vars
2. Phase 2: Models and services
3. Phase 3: US1 — indexing function
4. Phase 4: US2 — setup script
5. **STOP and VALIDATE**: Run setup script → upload `.md` → verify index
6. Phase 5: US3 — query script (validation)
7. Phase 6: Polish
