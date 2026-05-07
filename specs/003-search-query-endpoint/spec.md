# Feature Specification: Search Query HTTP Endpoint

**Feature Branch**: `003-search-query-endpoint`  
**Created**: 2026-03-18  
**Status**: Draft  
**Input**: User description: "HTTP endpoint Azure Function that accepts a user question and performs agentic retrieval search, returning a grounded answer with citations."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Submit a Question and Receive a Grounded Answer (Priority: P1)

A user (or client application) sends an HTTP POST request with a natural language question. The endpoint queries the Azure AI Search knowledge base via Agentic Retrieval and returns a JSON response containing a synthesized answer grounded in the indexed content, along with source citations.

**Why this priority**: This is the core value — exposing the indexed knowledge base to consumers via a standard HTTP interface.

**Independent Test**: Send a POST request with a question about previously indexed content → verify a JSON response with an answer and references is returned.

**Acceptance Scenarios**:

1. **Given** the knowledge base has indexed documents, **When** a user sends a POST request with `{"question": "What does this content cover?"}`, **Then** the system returns a JSON response with a synthesized answer and citations within 10 seconds.
2. **Given** the knowledge base has indexed documents, **When** a user sends a question that has no relevant results, **Then** the system returns a response indicating no relevant information was found, without errors.

---

### User Story 2 - Handle Invalid or Missing Input Gracefully (Priority: P2)

When a user sends a malformed request (missing question field, empty body, non-JSON content type), the endpoint returns a clear error response with an appropriate HTTP status code and a descriptive message.

**Why this priority**: Proper input validation prevents confusing errors and ensures a good developer experience for API consumers.

**Independent Test**: Send requests with missing/empty/malformed bodies → verify appropriate 400-level error responses.

**Acceptance Scenarios**:

1. **Given** a POST request with an empty body, **When** the endpoint processes it, **Then** a 400 response is returned with a message indicating the question field is required.
2. **Given** a POST request with `{"question": ""}` (empty string), **When** the endpoint processes it, **Then** a 400 response is returned indicating the question cannot be empty.

---

### Edge Cases

- What happens when the knowledge base or index doesn't exist yet?  
  → The endpoint returns a 503 response with a message indicating the search resources are not yet configured.
- What happens when Azure OpenAI or Azure AI Search is temporarily unavailable?  
  → The endpoint returns a 503 response with a retry-friendly error message.
- What happens when the question is extremely long?  
  → The endpoint processes it normally; the LLM handles truncation as needed.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST expose an HTTP POST endpoint that accepts a JSON body with a `question` field.
- **FR-002**: System MUST validate that the `question` field is present and non-empty, returning a 400 error otherwise.
- **FR-003**: System MUST query the Azure AI Search knowledge base via Agentic Retrieval using the provided question.
- **FR-004**: System MUST return a JSON response with these fields:
  - `answer` (string) — raw KB-synthesized text containing inline `[ref_id:N]` markers (preserved for backward compatibility and Cosmos log fidelity)
  - `formatted_answer` (string) — markdown-ready text where `[ref_id:N]` markers have been replaced with 1-indexed `[k]` citations and a `### Related Links (k)` section is appended
  - `citations` (list of `{index: int, url: str}`) — ordered list for clients that prefer structured data over markdown parsing
  - `references` (list of source citations from the KB)
  - `activity` (list of subqueries and reranking decisions from the KB)
- **FR-005**: System MUST return appropriate HTTP error codes: 400 for bad input, 503 for service unavailability, 500 for unexpected errors.
- **FR-006**: System MUST authenticate to Azure AI Search using Managed Identity / DefaultAzureCredential.
- **FR-007**: System MUST log each query request and response outcome (success/failure, response time, citation count).
- **FR-008**: System MUST construct `formatted_answer` and `citations` via deterministic post-processing of the KB output — a pure regex + dict-lookup transformation that runs in microseconds, with no additional LLM call. The transformation MUST:
  - Replace each `[ref_id:N]` marker with a 1-indexed `[k]` citation, where `k` is assigned in order of first appearance
  - Deduplicate citations by `source_url` (multiple references pointing to the same URL collapse to a single citation number)
  - Pass through unknown `[ref_id:N]` markers unchanged (do not drop context on KB output drift)
  - Be idempotent on repeated input markers (same `[ref_id:N]` always maps to the same `[k]`)
  - Append a `### Related Links (k)` markdown section listing each unique URL
- **FR-009**: The KB retrieval call MUST apply a configurable reranker score floor via `SearchIndexKnowledgeSourceParams.reranker_threshold`. The threshold MUST be read from the `KB_RERANKER_THRESHOLD` env var (default `1.5` on the Azure AI Search 0.0–4.0 reranker scale; `0` disables the cap). 1.5 drops 'irrelevant' + 'barely related' results while keeping the broader middle tier.
- **FR-010**: The `KnowledgeBaseRetrievalClient` MUST be a module-level cached singleton constructed via thread-safe double-checked locking, per the Azure Functions [Static clients](https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients) guidance. Reusing the client preserves the HTTPS connection pool and bearer-token cache, eliminating per-request TLS handshake and token-acquisition overhead on the hot `/api/search` path.
- **FR-011**: System MUST expose a lightweight `GET /api/ping` keep-alive endpoint with the following properties:
  - Anonymous auth (no function key required)
  - Touches the cached `KnowledgeBaseRetrievalClient` to keep its HTTPS pool warm; does NOT call `retrieve()` (no LLM token cost)
  - Optional `?check=search` query parameter additionally calls `get_index_statistics()` against the cached `SearchIndexClient` for a deeper liveness signal
  - Skips Cosmos query logging
  - Returns 200 OK with JSON `{ status, service, kb, latency_ms }` and `Cache-Control: no-store`
  - Suitable for Azure Monitor availability tests or external uptime probes hit every ~5 minutes

### Key Entities

- **Query Request**: A JSON body with a `question` string field submitted via HTTP POST.
- **Query Response**: A JSON body with `answer` (raw, with `[ref_id:N]`), `formatted_answer` (markdown with `[k]` citations and Related Links section), `citations` (list of `{index, url}`), `references` (KB source citations), and `activity` (KB subqueries and reranking decisions).
- **Ping Response**: A JSON body with `status`, `service`, `kb` (init + warm flags + endpoint host), `latency_ms`, and optionally `search_doc_count` when `?check=search` is supplied.

## Assumptions

- The knowledge base, knowledge source, and search index already exist (created by the MarkdownToSearchIndex function or setup script).
- The existing `search_query_manager.py` in `managers/` provides the `query_knowledge_base()` function that handles the Agentic Retrieval SDK interaction.
- The HTTP endpoint is added to the same Azure Function app as the existing blob-triggered functions.
- No authentication on the HTTP endpoint itself for initial implementation (function-level auth key provided by Azure Functions runtime).
- A companion CLI script `scripts/ask.ps1` is provided as a developer convenience for invoking `/api/search` from the command line. It auto-resolves the deployed function app + function key from the resource group, posts the question, and prints `formatted_answer` plus the Related Links section.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A valid question submitted via HTTP POST receives a grounded answer within 10 seconds.
- **SC-002**: Invalid requests (missing/empty question) receive a 400 error with a descriptive message within 1 second.
- **SC-003**: The endpoint returns valid JSON in all cases — success and error responses alike.
- **SC-004**: Every query is logged with the question length, success/failure status, and response time.
