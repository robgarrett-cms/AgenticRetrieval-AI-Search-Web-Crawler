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
- **FR-004**: System MUST return a JSON response with `answer`, `references`, and `activity` fields.
- **FR-005**: System MUST return appropriate HTTP error codes: 400 for bad input, 503 for service unavailability, 500 for unexpected errors.
- **FR-006**: System MUST authenticate to Azure AI Search using Managed Identity / DefaultAzureCredential.
- **FR-007**: System MUST log each query request and response outcome (success/failure, response time).

### Key Entities

- **Query Request**: A JSON body with a `question` string field submitted via HTTP POST.
- **Query Response**: A JSON body with `answer` (string), `references` (list of source citations), and `activity` (list of subqueries and reranking decisions).

## Assumptions

- The knowledge base, knowledge source, and search index already exist (created by the MarkdownToSearchIndex function or setup script).
- The existing `search_query_manager.py` in `managers/` provides the `query_knowledge_base()` function that handles the Agentic Retrieval SDK interaction.
- The HTTP endpoint is added to the same Azure Function app as the existing blob-triggered functions.
- No authentication on the HTTP endpoint itself for initial implementation (function-level auth key provided by Azure Functions runtime).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A valid question submitted via HTTP POST receives a grounded answer within 10 seconds.
- **SC-002**: Invalid requests (missing/empty question) receive a 400 error with a descriptive message within 1 second.
- **SC-003**: The endpoint returns valid JSON in all cases — success and error responses alike.
- **SC-004**: Every query is logged with the question length, success/failure status, and response time.
