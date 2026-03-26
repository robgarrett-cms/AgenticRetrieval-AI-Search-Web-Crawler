# Tasks: Structured Logging with Rich

**Input**: Design documents from `/specs/008-structured-logging/`
**Prerequisites**: plan.md ✅, spec.md ✅, research.md ✅, data-model.md ✅, quickstart.md ✅

**Tests**: Not requested in spec — no test tasks generated.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story?] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Phase 1: Setup

**Purpose**: Add the `rich` dependency and create the new module file

- [X] T001 Add `rich` to requirements.txt
- [X] T002 Create services/log_config.py with module docstring and imports (`logging`, `rich.logging.RichHandler`)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Implement `StructuredFormatter` and `configure_logging()` — the core infrastructure that ALL user stories depend on

**⚠️ CRITICAL**: No user story validation can begin until this phase is complete

- [X] T003 Define `STANDARD_ATTRS` frozenset in services/log_config.py with all standard `LogRecord` attribute names per Python 3.11+ (`name`, `msg`, `args`, `levelname`, `levelno`, `pathname`, `filename`, `module`, `exc_info`, `exc_text`, `stack_info`, `lineno`, `funcName`, `created`, `msecs`, `relativeCreated`, `thread`, `threadName`, `process`, `processName`, `message`, `asctime`, `taskName`)
- [X] T004 Implement `StructuredFormatter(logging.Formatter)` class in services/log_config.py — override `format()` to: (1) call `super().format(record)` to get the base message, (2) clear `record.exc_info` and `record.exc_text` to prevent double traceback rendering (RichHandler handles tracebacks separately when `rich_tracebacks=True`), (3) extract extra fields via `record.__dict__.keys() - STANDARD_ATTRS`, and (4) append them as ` | key=value` pairs. Return clean message (no trailing ` | `) when no extra fields exist. Convert all values via `str()`.
- [X] T005 Implement `configure_logging()` function in services/log_config.py — following the pattern from pythonbynight.com: (1) remove all handlers from root logger and propagate to root, (2) create `RichHandler` with `rich_tracebacks=True`, `tracebacks_show_locals=False`, `show_time=True`, `show_path=True`, `markup=False`, `log_time_format="[%X]"`, (3) create `StructuredFormatter` instance, (4) set formatter on handler, (5) call `logging.basicConfig(level=logging.INFO, handlers=[handler], format="%(message)s")` — use INFO (not DEBUG) to avoid flooding the console with third-party library DEBUG messages from httpx, pydantic, etc.
- [X] T006 Add `from services.log_config import configure_logging` and call `configure_logging()` in function_app.py — place AFTER the Azure SDK log suppression lines and BEFORE `import azure.functions as func`. Note: the `setLevel(WARNING)` calls on child loggers (azure.*) are independent of root handler replacement, so order is safe.
- [X] T006a Verify Azure SDK log suppression still works after configure_logging(): run `func start`, trigger any function, and confirm azure.core, azure.storage, azure.identity, and azure.search loggers do NOT flood the console with DEBUG/INFO messages (FR-007). If they do, add explicit `setLevel(WARNING)` calls for these loggers AFTER `configure_logging()`.

**Checkpoint**: Foundation ready — `func start` should show Rich-formatted logs for any triggered function, with Azure SDK noise suppressed

---

## Phase 3: User Story 1 — Readable Error Diagnostics in Console (Priority: P1) 🎯 MVP

**Goal**: Error log messages display all relevant context (error message, Rich traceback, extra fields) directly in the console for both query and indexing failures

**Independent Test**: Send a SearchQuery with invalid credentials OR upload a markdown file that causes an embedding failure. Verify the console shows: error message, exception type, Rich-formatted traceback with syntax highlighting, and all `extra` fields inline.

### Implementation for User Story 1

- [X] T006b [US1] Audit log coverage: review all manager and service modules to confirm every pipeline step (URL parse, fetch, convert, enrich, chunk, embed, push, query) has at least one log statement with outcome and timing. If any step is missing, add the log statement before proceeding to verification tasks.
- [X] T007 [US1] Verify SearchQuery error path in function_app.py includes `exc_info=True` and all context in `extra` dict (question_length, error, response_time_seconds) — already present from prior fix, validate it works with RichHandler
- [X] T008 [US1] Verify indexing error paths in managers/search_indexing_manager.py — confirm `Document enrichment failed` and `Embedding generation failed` log calls include `source_file_name` and `error` in `extra` dict
- [X] T009 [US1] Run `func start`, trigger a SearchQuery with invalid `SEARCH_ENDPOINT`, and verify console output shows: Rich color-coded ERROR, inline extra fields (question_length, error, response_time_seconds), and Rich-formatted traceback with syntax highlighting per quickstart.md Step 4

**Checkpoint**: Error diagnostics visible — developer can identify root cause from console alone (SC-001)

---

## Phase 4: User Story 2 — End-to-End Pipeline Visibility (Priority: P2)

**Goal**: Every step of both the index population pipeline and query pipeline produces consistently Rich-formatted logs with visible context fields

**Independent Test**: Upload a .txt file with URLs, wait for full pipeline (URL fetch → markdown → enrichment → chunking → embedding → index push), then query. Verify all log entries across each step share the same Rich-formatted layout with extra fields visible.

### Implementation for User Story 2

- [X] T010 [US2] Verify URL processing logs: run `func start`, upload a .txt file to the input container, and confirm UrlToMarkdown and ProcessSingleUrl log entries show `source_blob_name`, `url`, `enqueued_count`, `output_blob_name`, `processing_time_seconds` inline per quickstart.md Step 2
- [X] T011 [US2] Verify indexing pipeline logs: confirm MarkdownToSearchIndex triggers and produces `source_file_name`, `total_chunks`, `indexed_count`, `failed_count`, `processing_time_seconds` inline. Confirm enrichment, chunking, and embedding service logs (chunk_count, batch_count) are also Rich-formatted per the Pipeline Logging Coverage in plan.md
- [X] T012 [US2] Verify query pipeline logs: send a SearchQuery and confirm `SearchQuery received`, `Knowledge base query complete`, and `SearchQuery complete` all show extra fields (question_length, has_answer, response_time_seconds) inline per quickstart.md Step 3
- [X] T013 [US2] Verify cross-module consistency: confirm that logs from function_app.py, managers/*.py, and services/*.py all share the same Rich layout (timestamp format, level color, extra field rendering, source file path)

**Checkpoint**: Full pipeline visibility — all ~40 existing log statements across 9 modules produce consistent Rich-formatted output (SC-002, SC-003, SC-005, SC-006)

---

## Phase 5: User Story 3 — Color-Coded Log Levels (Priority: P3)

**Goal**: INFO, WARNING, and ERROR entries are color-coded by RichHandler so developers can rapidly scan log streams during bulk indexing or querying

**Independent Test**: Trigger a bulk indexing run (multiple URLs, including one that fails) followed by a query. Verify ERROR entries appear in red, WARNING in yellow, and INFO in default color.

### Implementation for User Story 3

- [X] T014 [US3] Verify color coding: trigger a processing run that produces a mix of INFO, WARNING, and ERROR entries (e.g., upload a .txt with valid URLs + one invalid URL). Confirm: INFO=default color, WARNING=yellow, ERROR=red bold
- [X] T015 [US3] Verify Rich traceback rendering: trigger a SearchQuery error or embedding error and confirm Rich renders the traceback with syntax highlighting (boxed format, file paths highlighted, line numbers highlighted, code context shown)

**Checkpoint**: All log levels visually distinguishable — developer can spot ERRORs within 1 second (SC-004)

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Ensure Azure SDK suppression still works and no regressions

- [X] T017 Run full quickstart.md validation: execute all 5 verification steps end-to-end and confirm all pass
- [X] T018 Verify `markup=False` prevents Rich markup injection: log a message with `extra={"url": "https://example.com/[bold]test[/bold]"}` and confirm it renders as literal text, not as bold formatting

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Phase 1 completion — BLOCKS all user stories
- **User Stories (Phase 3–5)**: All depend on Phase 2 completion
  - US1 (Phase 3): Can start after Phase 2
  - US2 (Phase 4): Can start after Phase 2 (independent of US1)
  - US3 (Phase 5): Can start after Phase 2 (independent of US1, US2)
- **Polish (Phase 6)**: Depends on all user story phases complete

### Within Each Phase

- T001 and T002 can run in parallel (T002 creates a file with imports — no runtime execution)
- T003 → T004 → T005 (STANDARD_ATTRS → formatter → configure function)
- T005 → T006 → T006a (configure_logging() must exist before calling it; SDK suppression verified immediately after)
- T006a → T006b → T007+ (SDK suppression verified, log audit done, then US verification tasks)

### Parallel Opportunities

Within Phase 2:
- T003 is independent (data definition)
- T004 depends on T003
- T005 depends on T004

Within each User Story phase:
- Verification tasks within a story can run in parallel since they test different pipelines

---

## Parallel Example: User Story 2

```bash
# After Phase 2 is complete, launch all US2 verifications:
Task T010: "Verify URL processing logs"       (tests UrlToMarkdown + ProcessSingleUrl)
Task T011: "Verify indexing pipeline logs"     (tests MarkdownToSearchIndex pipeline)
Task T012: "Verify query pipeline logs"        (tests SearchQuery pipeline)
# These test different functions and can run in parallel
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001–T002)
2. Complete Phase 2: Foundational (T003–T006)
3. Complete Phase 3: User Story 1 (T007–T009)
4. **STOP and VALIDATE**: Trigger a SearchQuery error — verify Rich traceback + extra fields visible
5. Deploy/demo if ready — error diagnostics alone deliver immediate value

### Incremental Delivery

1. Setup + Foundational → Rich logging active
2. Add US1 → Error diagnostics visible (MVP!)
3. Add US2 → Full pipeline visibility confirmed
4. Add US3 → Color coding confirmed
5. Each story adds verification without breaking previous stories

---

## Notes

- **Zero code changes to existing log call sites** — all ~40 existing log statements work with RichHandler automatically
- **Only 2 files modified**: `requirements.txt` (add rich), `function_app.py` (add 2 lines)
- **Only 1 file created**: `services/log_config.py` (~40 lines)
- The blog pattern (pythonbynight.com) is adapted: instead of overriding Uvicorn loggers, we override Azure Functions host loggers using the same approach (remove handlers → set RichHandler → propagate)
- `tracebacks_show_locals=False` is a deliberate security choice — prevents leaking `DefaultAzureCredential` tokens or connection strings in traceback output
- `markup=False` is a deliberate security choice — prevents URLs or blob names containing `[bold]` etc. from being interpreted as Rich markup
- Commit after each phase checkpoint
