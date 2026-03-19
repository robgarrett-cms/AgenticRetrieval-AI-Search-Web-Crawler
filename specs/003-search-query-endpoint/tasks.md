# Tasks: Search Query HTTP Endpoint

**Input**: Design documents from `/specs/003-search-query-endpoint/`
**Prerequisites**: spec.md (required), existing `managers/search_query_manager.py`

**Tests**: Not explicitly requested.

**Organization**: Small feature — all tasks in a single phase since the manager already exists.

## Phase 1: Setup

- [x] T001 No new dependencies needed — `azure-search-documents` and `azure-identity` already installed

---

## Phase 2: User Story 1 — Query Endpoint (Priority: P1) 🎯 MVP

**Goal**: HTTP POST endpoint that accepts a question and returns a grounded answer via Agentic Retrieval.

- [x] T002 [US1] Add `SearchQuery` HTTP trigger function to `function_app.py` — POST `/api/search`, parse JSON body, validate `question` field, delegate to `query_knowledge_base()`, return JSON response with `answer`, `references`, `activity` (FR-001, FR-003, FR-004)
- [x] T003 [US1] Add structured logging — log query received (question length), success/failure, response time (FR-007)

---

## Phase 3: User Story 2 — Input Validation & Error Handling (Priority: P2)

**Goal**: Return appropriate error codes for bad input and service failures.

- [x] T004 [US2] Add input validation in `SearchQuery` function — 400 for missing/empty question, 400 for non-JSON body (FR-002, FR-005)
- [x] T005 [US2] Add error handling — catch service exceptions, return 503 for Azure service unavailability, 500 for unexpected errors (FR-005)

---

## Phase 4: Polish

- [x] T006 [P] Update `README.md` to document the new HTTP endpoint
- [x] T007 Verify imports and test endpoint locally
