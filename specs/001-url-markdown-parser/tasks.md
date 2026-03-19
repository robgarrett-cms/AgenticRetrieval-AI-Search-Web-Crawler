# Tasks: URL-to-Markdown Parser

**Input**: Design documents from `/specs/001-url-markdown-parser/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: Not explicitly requested in specification — test tasks are omitted.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Project initialization, Azure Functions scaffolding, VS Code debug config

- [x] T001 Create project directory structure with `models/`, `services/`, `tests/`, `.vscode/` folders and `__init__.py` files
- [x] T002 Create `requirements.txt` with `azure-functions`, `azure-storage-blob`, `azure-identity`, `pydantic`, `httpx`, `markdownify`, `beautifulsoup4`, `pytest`
- [x] T003 [P] Create `host.json` with Azure Functions v4 configuration (extensionBundle, logging settings) at `host.json`
- [x] T004 [P] Create `local.settings.json` with `FUNCTIONS_WORKER_RUNTIME=python`, `STORAGE_ACCOUNT_NAME`, `INPUT_CONTAINER_NAME`, `OUTPUT_CONTAINER_NAME`, `URL_FETCH_TIMEOUT_SECONDS`, `MAX_CONTENT_SIZE_BYTES`, `USER_AGENT` at `local.settings.json`
- [x] T005 [P] Update `.gitignore` with Python, Azure Functions, and `.venv/` entries at `.gitignore`
- [x] T006 [P] Create VS Code debug config with `Attach to Python Functions` launch config at `.vscode/launch.json`
- [x] T007 [P] Create VS Code tasks config with `func host start` task at `.vscode/tasks.json`
- [x] T008 [P] Create VS Code settings with `azureFunctions.projectLanguage=Python` and Python path at `.vscode/settings.json`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Pydantic models and core services that ALL user stories depend on

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [x] T009 [P] Create `UrlEntry` and `SkippedLine` Pydantic models in `models/input_models.py` per data-model.md (HttpUrl validation, line_number field, 200-char truncation for SkippedLine.content)
- [x] T010 [P] Create `UrlFileInput` Pydantic model in `models/input_models.py` with `source_blob_name`, `urls: list[UrlEntry]`, `skipped_lines: list[SkippedLine]`
- [x] T011 [P] Create `MarkdownResult`, `ProcessingError`, and `ProcessingResult` Pydantic models in `models/output_models.py` per data-model.md
- [x] T012 [P] Create `models/__init__.py` re-exporting all models from `input_models` and `output_models`
- [x] T013 Implement `url_parser.py` service in `services/url_parser.py` — `parse_url_file(content: str, blob_name: str) -> UrlFileInput` that reads text line-by-line, validates each line as http/https URL via Pydantic HttpUrl, skips empty/whitespace lines, collects SkippedLine entries for invalid lines (FR-002, FR-003, FR-010)
- [x] T014 Implement `blob_service.py` in `services/blob_service.py` — `read_input_blob(blob_url: str) -> str` using DefaultAzureCredential + BlobClient to download blob text, and `write_markdown_blob(blob_name: str, content: str) -> None` to upload markdown to output container with `text/markdown; charset=utf-8` content type (FR-001, FR-006)
- [x] T015 Implement `web_crawler.py` in `services/web_crawler.py` — `fetch_url(url: str) -> str` using httpx.Client with configurable timeout from `URL_FETCH_TIMEOUT_SECONDS` env var, User-Agent from `USER_AGENT` env var, max content size check from `MAX_CONTENT_SIZE_BYTES`, redirect following enabled, returns raw HTML string or raises typed exceptions for timeout/HTTP error/content-too-large (FR-004, FR-011)
- [x] T016 Implement `markdown_converter.py` in `services/markdown_converter.py` — `convert_html_to_markdown(html: str) -> tuple[str, str | None]` using BeautifulSoup to strip `<script>`, `<style>`, `<nav>`, `<footer>`, `<header>` tags, extract `<title>` text, then markdownify the cleaned body HTML; returns (markdown_content, page_title) (FR-005)
- [x] T017 Implement URL-to-blob-name sanitization helper in `services/markdown_converter.py` — `url_to_blob_name(url: str) -> str` that extracts domain + path, replaces `/` with `-`, strips invalid chars, appends `.md`, falls back to SHA-256 hash prefix for names exceeding 1024 chars (FR-007)
- [x] T018 Create `services/__init__.py` re-exporting public functions from all service modules

**Checkpoint**: Foundation ready — all models, services, and VS Code config in place. User story implementation can begin.

---

## Phase 3: User Story 1 — Parse Single URL from Text File (Priority: P1) 🎯 MVP

**Goal**: A text file with one valid URL is dropped in the input container. The function triggers, fetches the URL, converts to markdown, stores the .md file in the output container.

**Independent Test**: Upload a 1-URL text file → verify one `.md` file appears in output container with valid markdown content.

### Implementation for User Story 1

- [x] T019 [US1] Create `function_app.py` at repository root — define Azure Function with Event Grid blob trigger on input container using `@app.function_name("UrlToMarkdown")` and `@app.blob_trigger()` with `source="EventGrid"`, wire up the processing pipeline: read blob → parse URLs → for single URL: fetch → convert → store → log result
- [x] T020 [US1] Implement orchestration logic in `function_app.py` — for each `UrlEntry` from parsed input: call `fetch_url()`, call `convert_html_to_markdown()`, call `url_to_blob_name()`, call `write_markdown_blob()`, build `MarkdownResult` on success or `ProcessingError` on failure, aggregate into `ProcessingResult`, log the summary (FR-008, FR-009)
- [x] T021 [US1] Add structured logging throughout `function_app.py` — log function triggered (blob name), log per-URL start/success/failure, log final `ProcessingResult` summary with counts and processing time per logging contract in `contracts/event-grid-trigger.md`
- [x] T022 [US1] Add `.txt` file extension check in `function_app.py` — skip non-`.txt` blobs with a warning log per spec assumptions

**Checkpoint**: User Story 1 is complete. F5 debug → upload single-URL text file → verify markdown output appears.

---

## Phase 4: User Story 2 — Parse Multiple URLs from Text File (Priority: P1)

**Goal**: A text file with multiple URLs (one per line) is dropped in the input container. Each URL is processed independently, producing one `.md` file per URL.

**Independent Test**: Upload a text file with 3+ URLs → verify 3+ `.md` files in output container, blank lines ignored.

### Implementation for User Story 2

- [x] T023 [US2] Verify multi-URL iteration in `function_app.py` orchestration loop — ensure the `for url_entry in url_file_input.urls` loop (built in T020) handles N URLs, producing N independent `MarkdownResult` entries and N output blobs
- [x] T024 [US2] Handle blank lines and whitespace in `services/url_parser.py` — verify `parse_url_file()` correctly strips and skips empty lines, lines with only whitespace, and duplicate blank lines between valid URLs (FR-010)
- [x] T025 [US2] Verify idempotent output naming in `services/markdown_converter.py` — confirm `url_to_blob_name()` produces the same blob name for the same URL, so duplicate URLs in the file overwrite the same output blob per edge case spec

**Checkpoint**: User Stories 1 AND 2 are both functional. Multi-URL text files produce correct per-URL markdown outputs.

---

## Phase 5: User Story 3 — Graceful Handling of Unreachable URLs (Priority: P2)

**Goal**: When some URLs in the file are unreachable (404, timeout, DNS failure), the function processes all reachable URLs successfully and logs errors for failures without crashing.

**Independent Test**: Upload a text file mixing valid URLs with a broken URL → verify valid URLs produce markdown, broken URL is logged as error, function completes normally.

### Implementation for User Story 3

- [x] T026 [US3] Add try/except error handling per URL in `function_app.py` orchestration loop — catch `httpx.TimeoutException`, `httpx.HTTPStatusError`, `httpx.ConnectError`, and general exceptions; create `ProcessingError` with appropriate `error_type` ("timeout", "fetch_error", "content_too_large", "conversion_error") and `http_status_code`; continue loop (FR-008)
- [x] T027 [US3] Add HTTP status code validation in `services/web_crawler.py` — after `fetch_url()` response, raise `httpx.HTTPStatusError` for non-2xx responses so the orchestration loop can catch and log them with the status code
- [x] T028 [US3] Add content size guard in `services/web_crawler.py` — use httpx streaming to check `Content-Length` header before downloading full body; if exceeds `MAX_CONTENT_SIZE_BYTES`, raise a custom `ContentTooLargeError` with the size info
- [x] T029 [US3] Add empty file handling in `function_app.py` — if `parse_url_file()` returns zero URLs and zero skipped lines (empty file), log warning and return early without error per edge case spec
- [x] T030 [US3] Add non-text file guard in `function_app.py` — verify blob content type or extension is `.txt` before processing; log warning and exit for non-text files per edge case spec

**Checkpoint**: All 3 user stories are functional. Partial failures log errors without crashing. Empty and non-text files handled gracefully.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Final cleanup, documentation, and quickstart validation

- [x] T031 [P] Update `requirements.txt` to pin exact versions of all dependencies
- [x] T032 [P] Create `local.settings.sample.json` (git-tracked template without secrets) at repository root
- [x] T033 [P] Update `README.md` with project overview, setup instructions, and link to quickstart
- [x] T034 Run quickstart.md validation — follow the quickstart steps end-to-end in a clean environment to verify setup, F5 debugging, and file upload flow

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Setup (T001, T002) completion — BLOCKS all user stories
- **User Story 1 (Phase 3)**: Depends on Foundational (Phase 2) completion
- **User Story 2 (Phase 4)**: Depends on User Story 1 (Phase 3) — extends the same orchestration loop
- **User Story 3 (Phase 5)**: Depends on User Story 1 (Phase 3) — adds error handling around the same loop
- **Polish (Phase 6)**: Depends on all user stories being complete

### User Story Dependencies

- **User Story 1 (P1)**: Can start after Foundational (Phase 2) — no dependencies on other stories
- **User Story 2 (P1)**: Functionally independent but shares `function_app.py` orchestration — verify after US1
- **User Story 3 (P2)**: Adds error handling on top of the US1/US2 pipeline — implement after US1

### Within Each User Story

- Models before services (Phase 2)
- Services before function_app.py integration (Phase 3+)
- Core implementation before error handling
- Story complete before moving to next priority

### Parallel Opportunities

- All Setup tasks T003–T008 marked [P] can run in parallel
- All Foundational model tasks T009–T012 marked [P] can run in parallel
- Services T014–T017 can partially parallelize (T014 blob_service has no dependency on T015–T017)
- Polish tasks T031–T033 can all run in parallel

---

## Parallel Example: User Story 1

```bash
# Launch all foundational models together (Phase 2):
Task T009: "Create UrlEntry and SkippedLine in models/input_models.py"
Task T010: "Create UrlFileInput in models/input_models.py"
Task T011: "Create MarkdownResult, ProcessingError, ProcessingResult in models/output_models.py"
Task T012: "Create models/__init__.py re-exports"

# Then launch independent services together (Phase 2):
Task T014: "Implement blob_service.py"        # no dep on T015-T017
Task T015: "Implement web_crawler.py"          # no dep on T014
Task T016: "Implement markdown_converter.py"   # no dep on T014-T015
Task T017: "Implement url_to_blob_name()"      # same file as T016

# Then User Story 1 sequentially (Phase 3):
Task T019: "Create function_app.py with trigger"
Task T020: "Wire orchestration loop"
Task T021: "Add structured logging"
Task T022: "Add .txt extension check"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001–T008)
2. Complete Phase 2: Foundational (T009–T018)
3. Complete Phase 3: User Story 1 (T019–T022)
4. **STOP and VALIDATE**: F5 debug → upload single-URL text file → verify markdown blob appears
5. Deploy/demo if ready — this is a working MVP

### Incremental Delivery

1. Complete Setup + Foundational → Foundation ready
2. Add User Story 1 → Test single URL → Deploy/Demo (**MVP!**)
3. Add User Story 2 → Test multi-URL → Deploy/Demo
4. Add User Story 3 → Test error handling → Deploy/Demo
5. Each story adds value without breaking previous stories

---

## Notes

- [P] tasks = different files, no dependencies on incomplete tasks
- [US1/US2/US3] label maps task to specific user story for traceability
- Commit after each task or logical group
- F5 debugging available from Phase 1 onward (VS Code config in T006–T008)
- No test tasks generated — tests were not explicitly requested in the specification
