# Feature Specification: Cosmos DB Pipeline Logging

**Feature Branch**: `014-cosmos-pipeline-logging`  
**Created**: 2026-04-12  
**Status**: Draft  
**Input**: Structured logging to Cosmos DB for ingestion and query flows with non-blocking writes, guaranteed delivery, and distributed tracing

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Trace a Crawl Run End-to-End (Priority: P1)

An operator triggers a domain crawl via `POST /api/crawl`. After the crawl completes, the operator queries the `ingestion-logs` Cosmos DB container by `run_id` and sees: (a) a single run summary document with all discovered URLs, final metrics, and status, and (b) one URL status document per URL showing fetch outcome, indexing outcome, timestamps, and processing times — all correlated by the same `run_id`.

**Why this priority**: Without per-run, per-URL tracing, operators cannot diagnose which URLs failed, were skipped, or are stuck. This is the core value of the feature.

**Independent Test**: Trigger a crawl of a 3-page test site. Query `ingestion-logs` by `run_id`. Verify run summary metrics match actual counts and each URL has a corresponding `url_status` document with populated `fetch` and `indexing` sections.

**Acceptance Scenarios**:

1. **Given** a crawl of a domain with 5 pages, **When** the crawl completes and all URLs finish processing, **Then** the `ingestion-logs` container contains exactly 1 `run_summary` document and 5 `url_status` documents, all sharing the same `run_id`.
2. **Given** a `run_summary` document, **When** the operator reads it, **Then** it contains `started_at`, `completed_at`, `status=completed`, `seed_url`, `domain`, config values, full `discovered_urls` list, and aggregate metrics (`urls_discovered`, `urls_enqueued`, `urls_skipped_non_html`, `urls_filtered_depth`, `pages_deleted_stale`, `index_documents_deleted`).
3. **Given** a `url_status` document, **When** the operator reads it, **Then** the `fetch` section contains `status`, `started_at`, `completed_at`, `content_length`, `markdown_length`, `old_hash`, `new_hash`, `content_changed`, `processing_time_s`, and either `null` error or error details. The `indexing` section contains `status`, `chunk_count`, `total_tokens`, `indexed_count`, `failed_count`, `processing_time_s`.
4. **Given** a multi-domain crawl request (2 domains), **When** the crawl completes, **Then** each domain gets its own unique `run_id`, and the HTTP response body includes a list of `run_id` values (one per domain).

---

### User Story 2 — Trace a Query Request (Priority: P1)

An operator sends a search query via `POST /api/search`. After receiving the response, the operator queries the `query-logs` Cosmos DB container and finds a document containing the original question, the full answer, all references, the activity trace, response time, and status.

**Why this priority**: Query logging is essential for debugging answer quality, tracking usage, and auditing. It is independent of ingestion logging and delivers standalone value.

**Independent Test**: Send 3 different queries. Query `query-logs` container. Verify 3 documents exist with correct questions, answers, references, and response times.

**Acceptance Scenarios**:

1. **Given** a successful search query, **When** the response is returned, **Then** a `query-logs` document is created containing `question`, `answer`, `references` (full objects), `activity` (full trace), `response_time_s`, `status=success`, `invocation_id`, and `trace_parent`.
2. **Given** a search query that fails (service unavailable), **When** the 503 error is returned, **Then** a `query-logs` document is still created with `status=failed`, the `error` message, `response_time_s`, and the original `question`.

---

### User Story 3 — Non-Blocking Logging (Priority: P1)

Logging must add zero observable latency to the ingestion and query pipelines. When any logging function is called, it returns immediately without waiting for the log to be written to Cosmos DB, Blob Storage, or any other destination.

**Why this priority**: The user explicitly requires "logging is non-blocking." Any blocking behavior would degrade pipeline throughput and violate the core design constraint.

**Independent Test**: Call `CosmosLogService.log_run_started()` in a tight loop of 1000 iterations, measure total wall-clock time. Average per-call time must be under 1 millisecond.

**Acceptance Scenarios**:

1. **Given** the pipeline is processing URLs, **When** a log method is called, **Then** the caller returns in under 1 millisecond (queue put operation only).
2. **Given** Cosmos DB is unreachable (network timeout), **When** URL processing triggers logging, **Then** the URL processing completes normally without any delay — retries and fallbacks happen entirely on a background thread.

---

### User Story 4 — Guaranteed Log Delivery (Priority: P1)

No log entry is ever lost, even when Cosmos DB is down, Blob Storage is down, or the process is killed. Every log event must be captured in at least one durable destination.

**Why this priority**: The user explicitly requires "logging at any cost cannot be skipped, even on failure." This is the hardest constraint and drives the entire architecture.

**Independent Test**: Mock Cosmos DB to return 503 for all writes. Trigger a crawl. Verify all log payloads appear as JSON blobs in the `pipeline-logs` Blob Storage container. Then mock both Cosmos and Blob to fail. Verify all payloads appear in console output (captured by Application Insights).

**Acceptance Scenarios**:

1. **Given** Cosmos DB is healthy, **When** a log event is written, **Then** it appears in the appropriate Cosmos container within 30 seconds.
2. **Given** Cosmos DB returns 503 for all requests (after 3 retries), **When** a log event is written, **Then** the full JSON payload is written as a blob to the `pipeline-logs` container in Azure Blob Storage with path `{container-name}/{YYYY-MM-DD}/{uuid}.json`.
3. **Given** both Cosmos DB and Blob Storage are unreachable, **When** a log event is written, **Then** the full JSON payload is emitted via `logger.error()` to console/stdout, which is captured by Application Insights.
4. **Given** any log call, **When** the caller enqueues the log item, **Then** a compact summary (run_id, type, url, status) is also emitted synchronously via `logger.info("LOG_ENQUEUED")` on the caller thread before the queue put — this record survives even forced process kills (SIGKILL).
5. **Given** the process is shutting down gracefully, **When** there are pending items in the log queue, **Then** an `atexit` hook drains all remaining items through the three-tier fallback before exit.

---

### User Story 5 — Distributed Trace Correlation (Priority: P2)

An operator can correlate log entries across the three async pipeline stages (crawl → queue processing → blob indexing) using a shared `run_id`, and can cross-reference each log entry with Application Insights using `invocation_id` and `trace_parent`.

**Why this priority**: Correlation turns isolated log entries into a coherent trace. Without it, the logs exist but are not actionable for debugging multi-stage failures. This builds on the P1 logging foundation.

**Independent Test**: Trigger a crawl. In Cosmos DB, query all `url_status` documents for a given `run_id`. Verify each document's `fetch.invocation_id` differs from its `indexing.invocation_id` (since they run in different Function invocations), but both share the same `run_id`. Verify `invocation_id` values match corresponding entries in Application Insights.

**Acceptance Scenarios**:

1. **Given** a crawl run, **When** the `run_summary` document is read, **Then** it contains `invocation_id` (from the HTTP trigger) and `trace_parent` (W3C traceparent header) that match the corresponding Application Insights request record.
2. **Given** a URL processed by the queue trigger and then indexed by the blob trigger, **When** the `url_status` document is read, **Then** `fetch.invocation_id` corresponds to the queue trigger invocation and `indexing.invocation_id` corresponds to the blob trigger invocation — both are distinct values.
3. **Given** the system is running, **When** console logs from managers and services are inspected, **Then** every log line includes the current `run_id` automatically (injected via thread-local storage) without any changes to existing logging call sites.

---

### User Story 6 — Infrastructure Provisioning (Priority: P2)

An operator runs the existing deployment script and the Cosmos DB account, database, containers, RBAC assignments, and function app settings are all provisioned automatically — no manual steps required.

**Why this priority**: Without automated provisioning, the feature cannot be deployed. This enables all other stories in production.

**Independent Test**: Run `deploy.ps1` against a fresh resource group. Verify the Cosmos DB account exists with serverless capacity, the `pipeline-logs` database has two containers with correct partition keys and indexing policies, and the Function App has `COSMOS_ENDPOINT` and `COSMOS_DATABASE_NAME` in its app settings.

**Acceptance Scenarios**:

1. **Given** a fresh resource group, **When** the deployment script runs, **Then** a serverless Cosmos DB account is created with `disableLocalAuth=true`, a `pipeline-logs` database, and two containers (`ingestion-logs` with PK `/run_id`, `query-logs` with PK `/id`).
2. **Given** a deployed Function App, **When** the RBAC module runs, **Then** the Function App's managed identity is granted Cosmos DB Built-in Data Contributor role via a native `sqlRoleAssignment` on the Cosmos account.
3. **Given** a deployed Function App, **When** its app settings are inspected, **Then** `COSMOS_ENDPOINT`, `COSMOS_DATABASE_NAME`, and `COSMOS_LOG_BLOB_CONTAINER` are present and non-empty.
4. **Given** the storage account, **When** its containers are listed, **Then** a `pipeline-logs` container exists for the Tier 2 blob fallback.

---

### Edge Cases

- What happens when `COSMOS_ENDPOINT` is not configured (local dev without Cosmos)? The service skips Tier 1 writes and falls back to Blob Storage or console — no errors raised, no pipeline impact.
- What happens when a crawl discovers 300 URLs (the maximum)? The `discovered_urls` list in the `run_summary` document holds up to 300 entries (~30KB). This is well under the Cosmos DB 2MB item limit.
- What happens when `patch_item` targets a document that doesn't exist (because the prior create failed)? All patch operations fall back to `upsert_item` on 404, ensuring the data is still captured.
- What happens when the Function App process is killed by SIGKILL during scale-to-zero? The belt-and-suspenders `logger.info("LOG_ENQUEUED")` already captured a compact summary on the caller thread. At most a few seconds of in-flight background queue items may be lost — but their compact records exist in Application Insights.
- What happens when multiple trigger invocations log concurrently? The `SimpleQueue` is thread-safe (lock-free on CPython). The background worker processes items sequentially. All public methods are safe to call from any thread.
- What happens when the Cosmos client hasn't been initialized yet on a cold start? Double-checked locking via `threading.Lock` in `_ensure_initialized` guarantees exactly one client and one worker thread are created, matching the existing `search_setup.py` pattern.

## Requirements *(mandatory)*

### Functional Requirements — Ingestion Logging

- **FR-001**: System MUST generate a unique `run_id` (UUID) for each domain in a crawl request. If a single crawl request covers 3 domains, 3 distinct `run_id` values are generated.
- **FR-002**: System MUST create a `run_summary` document in the `ingestion-logs` container when a domain crawl starts. The document MUST include: `run_id`, `type=run_summary`, `invocation_id`, `trace_parent`, `started_at`, `status=started`, `seed_url`, `domain`, `config` (max_depth, max_urls, discovery_timeout), and the full `discovered_urls` list.
- **FR-003**: System MUST update the same `run_summary` document when the crawl completes, setting `completed_at`, `status=completed` (or `failed`), and all aggregate metrics: `urls_discovered`, `urls_enqueued`, `urls_skipped_non_html`, `urls_filtered_depth`, `urls_skipped_out_of_scope`, `pages_deleted_stale`, `index_documents_deleted`, `discovery_timed_out`, `crawl_was_capped`.
- **FR-004**: System MUST propagate `run_id` through the queue message by including it in the `UrlQueueMessage` model.
- **FR-005**: System MUST create or update a `url_status` document in the `ingestion-logs` container when the queue trigger processes a URL, including when the URL is skipped due to unchanged content. The `fetch` section MUST include: `status` (one of `success`, `skipped`, `failed`), `started_at`, `completed_at`, `content_length`, `markdown_length`, `title`, `old_hash`, `new_hash`, `content_changed`, `processing_time_s`, `error` (null on success/skip), `invocation_id`, `trace_parent`. For skipped URLs, `status=skipped` and `content_changed=false`.
- **FR-006**: System MUST propagate `run_id` through blob metadata by storing it as a metadata field on the markdown blob.
- **FR-007**: System MUST update the same `url_status` document when the blob trigger completes indexing, adding an `indexing` section with: `status`, `started_at`, `completed_at`, `chunk_count`, `total_tokens`, `indexed_count`, `failed_count`, `keyword_count`, `proposition_count`, `processing_time_s`, `error`, `invocation_id`, `trace_parent`.
- **FR-008**: The `url_status` document `id` MUST be deterministic: `{run_id}_{sha256(url)[:12]}`. The partition key MUST be `run_id`.

### Functional Requirements — Query Logging

- **FR-009**: System MUST create a document in the `query-logs` container for every search query, whether it succeeds or fails. The document MUST include: `id` (UUID), `invocation_id`, `trace_parent`, `timestamp`, `question`, `answer`, `references` (full objects), `activity` (full trace), `response_time_s`, `status` (`success` or `failed`), `error` (null on success, error message on failure).

### Functional Requirements — Non-Blocking Write Architecture

- **FR-010**: All public logging methods MUST return immediately after enqueueing the log item. No logging call may block the caller for I/O operations.
- **FR-011**: A single background daemon thread MUST drain the log queue and execute writes. The queue MUST be an in-process thread-safe queue.
- **FR-012**: Every log call MUST emit a compact summary to the console logger synchronously on the caller thread before enqueueing (belt-and-suspenders pattern). This compact record survives process termination.
- **FR-013**: On graceful process shutdown, an `atexit` hook MUST drain all remaining queue items through the three-tier write fallback.

### Functional Requirements — Three-Tier Write Guarantee

- **FR-014**: Tier 1 — The background thread MUST attempt to write each log item to the appropriate Cosmos DB container, with up to 3 retry attempts using exponential backoff (2–15 seconds), retrying on status codes 429, 408, 503, and network errors.
- **FR-015**: Tier 2 — If all Tier 1 retries fail, the background thread MUST write the full JSON payload as a blob to the `pipeline-logs` Blob Storage container with path `{container-name}/{YYYY-MM-DD}/{uuid}.json`.
- **FR-016**: Tier 3 — If Tier 2 also fails, the background thread MUST emit the full JSON payload via `logger.error()` to console/stdout (captured by Application Insights).
- **FR-017**: The three-tier write method MUST never raise an exception. Any failure MUST be absorbed and the next queue item processed.
- **FR-018**: All patch operations (`log_run_completed`, `log_url_indexed`) MUST fall back to `upsert_item` if `patch_item` returns a 404 (document not found).

### Functional Requirements — Distributed Tracing

- **FR-019**: System MUST capture `invocation_id` and `trace_parent` from `func.Context` at the entry point of every trigger function (HTTP, queue, blob).
- **FR-020**: System MUST store `invocation_id` and `trace_parent` in every Cosmos log document at the appropriate level (top-level for `run_summary` and `query-logs`; inside `fetch`/`indexing` sub-objects for `url_status`).
- **FR-021**: System MUST inject the current `run_id` into all console log output via thread-local storage in the logging filter, so that existing logger calls automatically include `run_id` without code changes to manager or service modules.
- **FR-022**: The background worker thread MUST set the Azure Functions TLS `invocation_id` before processing each queue item, so that Tier 3 console logs correlate correctly in Application Insights.

### Functional Requirements — Infrastructure

- **FR-023**: System MUST provision a serverless Cosmos DB NoSQL account with `disableLocalAuth=true` (managed identity only) and Session consistency.
- **FR-024**: System MUST provision a `pipeline-logs` database with two containers: `ingestion-logs` (partition key `/run_id`) and `query-logs` (partition key `/id`).
- **FR-025**: The `ingestion-logs` container MUST have a custom indexing policy that includes `/run_id/?`, `/type/?`, `/url/?`, `/current_status/?`, `/domain/?`, `/status/?` and excludes large payload paths (`/discovered_urls/*`, `/fetch/*`, `/indexing/*`).
- **FR-026**: The `query-logs` container MUST have a custom indexing policy that includes `/timestamp/?`, `/status/?` and excludes `/answer/*`, `/references/*`, `/activity/*`.
- **FR-027**: System MUST assign the Cosmos DB Built-in Data Contributor role to the Function App's managed identity via a native `sqlRoleAssignment` resource.
- **FR-028**: System MUST provision a `pipeline-logs` Blob Storage container for the Tier 2 fallback.
- **FR-029**: The Cosmos DB module MUST NOT depend on the Function App module output (no circular Bicep dependency). RBAC assignment goes in the existing rbac module.

### Functional Requirements — Thread Safety & Resilience

- **FR-030**: The Cosmos client and background worker thread MUST be initialized using double-checked locking via `threading.Lock`, matching the existing project pattern.
- **FR-031**: The log data models MUST NOT import `azure.functions` to avoid circular import through `models/__init__.py`.
- **FR-032**: The queued log items MUST NOT hold references to Azure Functions context objects — only primitive values (strings) — to avoid memory leaks.

### Functional Requirements — Graceful Degradation

- **FR-033**: When `COSMOS_ENDPOINT` is not configured, the system MUST skip Cosmos writes and log errors without pipeline impact.
- **FR-034**: The crawl HTTP response MUST include the list of `run_id` values (one per domain) so callers can trace their runs.

### Functional Requirements — Pipeline Progress Counters

- **FR-035**: The `run_summary` document MUST include atomic counter fields: `urls_fetch_success`, `urls_fetch_skipped`, `urls_fetch_failed`, `urls_indexed`, `urls_index_failed`, `total_chunks`, `total_index_docs`, `total_index_failed_docs`. All initialized to 0.
- **FR-036**: Queue triggers MUST atomically increment the appropriate fetch counter (`urls_fetch_success`, `urls_fetch_skipped`, or `urls_fetch_failed`) on the `run_summary` after each URL is processed.
- **FR-037**: Blob triggers MUST atomically increment `urls_indexed` (or `urls_index_failed`), `total_chunks`, `total_index_docs`, and `total_index_failed_docs` on the `run_summary` after each indexing completes.
- **FR-038**: Atomic increments MUST use Cosmos DB `incr` patch operations to ensure concurrency safety across multiple simultaneous triggers.
- **FR-039**: The `run_summary` MUST include a `search_doc_count` field set (not incremented) by each blob trigger from `SearchIndexClient.get_index_statistics()`.
- **FR-040**: Pipeline completion can be determined by a single query: `urls_enqueued == urls_fetch_success + urls_fetch_skipped + urls_fetch_failed` AND `urls_fetch_success == urls_indexed + urls_index_failed`.

### Functional Requirements — URL Normalization

- **FR-041**: `url_to_blob_name` MUST include query parameters in the generated blob name to avoid collisions between URLs like `?page=0` and `?page=2`.
- **FR-042**: `normalize_url` MUST strip trailing slashes to avoid treating `https://example.com/` and `https://example.com` as different URLs.

### Functional Requirements — Query Logging Filtering

- **FR-043**: Warmup/health-check queries (question text matching `warmup`, `ping`, `health`, `test`, or `healthcheck`, case-insensitive) MUST NOT be logged to the `query-logs` Cosmos container.

### Key Entities

- **Run Summary**: Represents a single domain crawl execution. Identified by `run_id`. Contains start/end timestamps, seed URL, domain, configuration, full list of discovered URLs, and aggregate counters for all URL dispositions (enqueued, skipped, deleted, errored, etc.).
- **URL Status**: Represents the lifecycle of a single URL within a crawl run. Identified by `{run_id}_{base64url(url)}` (sha256 fallback for long URLs). Partitioned under its parent run. Contains two sub-objects (`fetch` and `indexing`) that are written by different pipeline stages at different times. The `indexing` sub-object includes enrichment, chunking, embedding, and push sub-step logs.
- **Query Log**: Represents a single search query execution. Identified by a UUID. Contains the question, full answer, reference documents, activity trace, response time, and outcome status.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: After a crawl completes, an operator can retrieve all URL statuses for that run by querying `ingestion-logs` with a single `run_id` filter, in under 2 seconds for runs with up to 300 URLs.
- **SC-002**: Every search query produces a corresponding `query-logs` document containing the full question, answer, and references — 100% of the time, including on error paths.
- **SC-003**: No logging call adds more than 1 millisecond of latency to any pipeline function execution (non-blocking guarantee).
- **SC-004**: When Cosmos DB is completely unavailable, 100% of log payloads are captured in either Blob Storage or Application Insights — zero data loss.
- **SC-005**: An operator can correlate a Cosmos log entry with an Application Insights trace using `invocation_id` or `trace_parent` — the values match exactly.
- **SC-006**: Existing pipeline tests (`pytest`) continue to pass with no modifications — the logging feature is additive only.
- **SC-007**: The deployment script provisions all required Cosmos DB resources in a single run with no manual steps.

## Scope Boundary

### In Scope

- Cosmos DB logging for ingestion runs (run summaries + per-URL status)
- Cosmos DB logging for search queries (question/answer/references/activity)
- Non-blocking write architecture with background queue worker
- Three-tier write guarantee (Cosmos → Blob → Console)
- Distributed tracing with run_id, invocation_id, trace_parent
- Thread-local run_id injection in console logs
- Bicep provisioning of Cosmos DB account, database, containers, and RBAC
- Blob Storage container for Tier 2 fallback
- Belt-and-suspenders compact console log at enqueue time

### Out of Scope

- Dashboard or UI for viewing logs (use Azure Data Explorer / Cosmos DB Data Explorer directly)
- Log retention policies or TTL settings (can be configured per-container later)
- Alerting rules based on log data
- Log data migration or backfill for historical crawls
- Changes to existing pipeline logic, error handling, or response formats (other than adding `run_id` to crawl response)
- OpenTelemetry SDK integration or OTLP export (we use native Azure Functions tracing)

## Clarifications

### Session 2026-04-12

- Q: Should the spec include an explicit RU cost budget or throttle for Cosmos DB writes? → A: No cost cap — serverless pay-per-request is sufficient for this workload.
- Q: When a URL is skipped (content hash unchanged), should it still get a url_status document? → A: Yes — log with fetch.status=skipped and content_changed=false so every URL has a traceable status per run.

## Assumptions

- Serverless Cosmos DB pay-per-request billing is sufficient for this logging workload with no explicit RU budget cap or throttle required.
- Azure Functions v2 Python programming model supports adding `context: func.Context` as an additional parameter to queue trigger and blob trigger functions (confirmed in MS docs).
- The Cosmos DB Python SDK (`azure-cosmos`) `CosmosClient` is thread-safe for concurrent reads and writes from multiple threads.
- `queue.SimpleQueue.put()` never blocks and always succeeds in CPython (confirmed in Python docs).
- The existing `search_setup.py` double-checked locking pattern is the established project convention for thread-safe lazy initialization.
- Serverless Cosmos DB is appropriate for the logging workload (intermittent writes of ~2-5 KB documents).
- A crawl run generates at most 300 URLs (the configured `max_urls` default).
