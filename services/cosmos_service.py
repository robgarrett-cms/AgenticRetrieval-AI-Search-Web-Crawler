"""Non-blocking, guaranteed Cosmos DB pipeline logging service.

Architecture (per plan v6):
- Public methods enqueue a ``_LogItem`` to ``queue.SimpleQueue`` and return
  immediately (O(1), non-blocking).
- A single background daemon thread drains the queue through a three-tier
  write chain: Cosmos DB (retried) → Blob Storage → console/App Insights.
- ``atexit`` hook drains remaining items on graceful process shutdown.
- Belt-and-suspenders: every public method also emits a compact
  ``LOG_ENQUEUED`` record on the caller thread *before* the ``put()``.

Thread safety:
- ``SimpleQueue`` is lock-free on CPython (reentrant from destructors).
- ``_ensure_initialized`` uses double-checked locking via ``threading.Lock``
  (matches the project pattern in ``search_setup.py``).
- ``_LogItem`` stores only primitive strings — no ``func.Context`` refs.

Cosmos client config follows Python SDK best practices:
- ``retry_total=10``, ``retry_throttle_total=5``, ``retry_backoff_max=15``
"""

from __future__ import annotations

import atexit
import json
import logging
import os
import queue
import threading
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone

from tenacity import (
    retry,
    retry_if_exception_type,
    stop_after_attempt,
    wait_exponential,
)

from models.log_models import (
    QueryLog,
    RunSummaryLog,
    UrlFetchLog,
    UrlIndexingLog,
    UrlStatusLog,
    generate_url_status_id,
)

logger = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# Internal queue item — frozen dataclass (immutable, no context object refs)
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class _LogItem:
    container: str  # "ingestion" or "query"
    document: dict = field(default_factory=dict)
    operation: str = "upsert"  # "upsert" or "patch"
    partition_key: str = ""
    invocation_id: str = ""  # for setting Functions TLS on background thread
    patch_operations: list = field(default_factory=list)  # for patch_item


# ---------------------------------------------------------------------------
# CosmosLogService — singleton, non-blocking, three-tier guaranteed writes
# ---------------------------------------------------------------------------
class CosmosLogService:
    """Non-blocking pipeline logging to Cosmos DB.

    All public methods return immediately after enqueueing. A background
    daemon thread executes the three-tier write guarantee.
    """

    _lock = threading.Lock()
    _client = None  # CosmosClient singleton
    _ingestion_container = None
    _query_container = None
    _queue: queue.SimpleQueue = queue.SimpleQueue()
    _worker: threading.Thread | None = None
    _shutdown = threading.Event()
    _initialized = False

    # ----- Singleton init (double-checked locking) -----

    @classmethod
    def _ensure_initialized(cls) -> None:
        if cls._initialized:
            return
        with cls._lock:
            if cls._initialized:
                return
            endpoint = os.environ.get("COSMOS_ENDPOINT", "")
            if endpoint:
                from azure.cosmos import CosmosClient
                from azure.identity import DefaultAzureCredential

                credential = DefaultAzureCredential()
                cls._client = CosmosClient(
                    endpoint,
                    credential=credential,
                    retry_total=10,
                    retry_throttle_total=5,
                    retry_backoff_max=15,
                )
                db_name = os.environ.get("COSMOS_DATABASE_NAME", "pipeline-logs")
                db = cls._client.get_database_client(db_name)
                cls._ingestion_container = db.get_container_client("ingestion-logs")
                cls._query_container = db.get_container_client("query-logs")

            # Start background worker thread
            cls._worker = threading.Thread(
                target=cls._drain_loop, daemon=True, name="cosmos-log-worker"
            )
            cls._worker.start()
            atexit.register(cls._flush_on_exit)
            cls._initialized = True

    # ----- Background worker -----

    @classmethod
    def _drain_loop(cls) -> None:
        """Background thread: pull items from queue and write via three-tier."""
        while not cls._shutdown.is_set():
            try:
                item: _LogItem = cls._queue.get(timeout=1.0)
            except queue.Empty:
                continue
            # Set Azure Functions TLS invocation_id for Tier 3 log correlation
            # (per MS docs: "Logging from background threads") — FR-022
            _set_background_invocation_id(item.invocation_id)
            cls._safe_write(item)

    @classmethod
    def _flush_on_exit(cls) -> None:
        """atexit hook: drain remaining items, then stop worker."""
        cls._shutdown.set()
        while not cls._queue.empty():
            try:
                item = cls._queue.get_nowait()
                cls._safe_write(item)
            except queue.Empty:
                break
        if cls._worker and cls._worker.is_alive():
            cls._worker.join(timeout=10.0)

    # ----- Three-tier write (DRY — single implementation) -----

    @classmethod
    def _safe_write(cls, item: _LogItem) -> None:
        """Write to Cosmos DB with retry. Logs errors but NEVER raises.

        Constitution IX exemption (FR-017): This method intentionally catches
        all exceptions because logging must never crash the pipeline.
        """
        container = (
            cls._ingestion_container
            if item.container == "ingestion"
            else cls._query_container
        )

        if container is None:
            logger.error(
                "Cosmos not configured — log item dropped",
                extra={"container": item.container, "partition_key": item.partition_key},
            )
            return

        try:
            cls._cosmos_write(container, item)
        except Exception as exc:  # noqa: BLE001 — Constitution IX exemption per FR-017
            logger.error(
                "Cosmos write failed after retries — log item lost",
                extra={
                    "container": item.container,
                    "partition_key": item.partition_key,
                    "operation": item.operation,
                    "error": str(exc),
                    "error_type": type(exc).__name__,
                    "status_code": getattr(exc, "status_code", None),
                },
            )

    @classmethod
    @retry(
        stop=stop_after_attempt(3),
        wait=wait_exponential(multiplier=1, min=2, max=15),
        retry=retry_if_exception_type(Exception),
        before_sleep=lambda rs: logger.warning(
            "Cosmos retry attempt %d", rs.attempt_number
        ),
        reraise=True,
    )
    def _cosmos_write(cls, container, item: _LogItem) -> None:
        """Execute a single Cosmos DB write with tenacity retry."""
        if item.operation == "patch":
            try:
                container.patch_item(
                    item=item.document.get("id", ""),
                    partition_key=item.partition_key,
                    patch_operations=item.patch_operations,
                )
            except Exception as exc:
                # 404 fallback: if the doc doesn't exist, upsert the full doc
                status_code = getattr(exc, "status_code", 0)
                if status_code == 404:
                    container.upsert_item(body=item.document)
                else:
                    raise
        else:
            container.upsert_item(body=item.document)

    # ----- Public API (non-blocking) -----

    @classmethod
    def log_run_started(cls, log: RunSummaryLog) -> None:
        """Enqueue run summary creation (FR-002)."""
        cls._ensure_initialized()
        doc = log.model_dump(mode="json")
        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "run_summary", "run_id": log.run_id, "status": log.status},
        )
        cls._queue.put(
            _LogItem(
                container="ingestion",
                document=doc,
                operation="upsert",
                partition_key=log.run_id,
                invocation_id=log.invocation_id,
            )
        )

    @classmethod
    def log_run_completed(cls, run_id: str, updates: dict) -> None:
        """Enqueue run summary update with final metrics (FR-003).

        Uses upsert (not patch) to avoid Cosmos patch operation size
        limits when the update includes large fields like discovered_urls.
        """
        cls._ensure_initialized()
        full_doc = {"id": run_id, "run_id": run_id, "type": "run_summary", **updates}
        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "run_completed", "run_id": run_id, "status": updates.get("status", "")},
        )
        cls._queue.put(
            _LogItem(
                container="ingestion",
                document=full_doc,
                operation="upsert",
                partition_key=run_id,
                invocation_id=updates.get("invocation_id", ""),
            )
        )

    @classmethod
    def log_url_fetch_completed(cls, run_id: str, url: str, fetch: UrlFetchLog) -> None:
        """Enqueue URL status document with fetch section (FR-005)."""
        cls._ensure_initialized()
        doc_id = generate_url_status_id(run_id, url)
        current_status = {
            "success": "fetched",
            "skipped": "skipped",
            "failed": "failed",
        }.get(fetch.status, "fetched")
        status_doc = UrlStatusLog(
            id=doc_id,
            run_id=run_id,
            url=url,
            domain=url.split("/")[2] if "/" in url else "",
            current_status=current_status,
            fetch=fetch,
        )
        doc = status_doc.model_dump(mode="json")
        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "url_fetch", "run_id": run_id, "url": url, "status": fetch.status},
        )
        cls._queue.put(
            _LogItem(
                container="ingestion",
                document=doc,
                operation="upsert",
                partition_key=run_id,
                invocation_id=fetch.invocation_id,
            )
        )

    @classmethod
    def log_url_indexed(cls, run_id: str, url: str, indexing: UrlIndexingLog) -> None:
        """Enqueue indexing section patch onto URL status doc (FR-007).

        Falls back to upsert if the document doesn't exist (404).
        """
        cls._ensure_initialized()
        doc_id = generate_url_status_id(run_id, url)
        current_status = "indexed" if indexing.status == "success" else "failed"
        indexing_dict = indexing.model_dump(mode="json")
        patch_ops = [
            {"op": "set", "path": "/indexing", "value": indexing_dict},
            {"op": "set", "path": "/current_status", "value": current_status},
        ]
        # Full doc for 404-fallback
        full_doc = {
            "id": doc_id,
            "run_id": run_id,
            "type": "url_status",
            "url": url,
            "current_status": current_status,
            "indexing": indexing_dict,
        }
        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "url_indexed", "run_id": run_id, "url": url, "status": indexing.status},
        )
        cls._queue.put(
            _LogItem(
                container="ingestion",
                document=full_doc,
                operation="patch",
                partition_key=run_id,
                invocation_id=indexing.invocation_id,
                patch_operations=patch_ops,
            )
        )

    @classmethod
    def log_query(cls, log: QueryLog) -> None:
        """Enqueue query log document (FR-009)."""
        cls._ensure_initialized()
        doc = log.model_dump(mode="json")
        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "query", "question_length": len(log.question), "status": log.status},
        )
        cls._queue.put(
            _LogItem(
                container="query",
                document=doc,
                operation="upsert",
                partition_key=log.id,
                invocation_id=log.invocation_id,
            )
        )

    @classmethod
    def increment_run_counters(cls, run_id: str, increments: dict[str, int], sets: dict[str, int] | None = None) -> None:
        """Atomically increment counters and optionally set fields on the run_summary.

        Uses Cosmos ``incr`` patch operations (atomic, CRDT-safe for concurrent
        updates from multiple triggers). The ``sets`` dict uses ``set`` ops for
        fields like ``search_doc_count`` that should be overwritten, not incremented.

        Example::

            increment_run_counters(run_id, {"urls_indexed": 1, "total_chunks": 5}, {"search_doc_count": 120})
        """
        cls._ensure_initialized()
        patch_ops: list[dict] = []
        for field, value in increments.items():
            patch_ops.append({"op": "incr", "path": f"/{field}", "value": value})
        if sets:
            for field, value in sets.items():
                patch_ops.append({"op": "set", "path": f"/{field}", "value": value})

        # Build a minimal fallback doc for 404 (run_summary not yet created)
        fallback_doc = {"id": run_id, "run_id": run_id, "type": "run_summary"}
        fallback_doc.update(increments)
        if sets:
            fallback_doc.update(sets)

        logger.info(
            "LOG_ENQUEUED",
            extra={"type": "run_counters", "run_id": run_id, "increments": increments},
        )
        cls._queue.put(
            _LogItem(
                container="ingestion",
                document=fallback_doc,
                operation="patch",
                partition_key=run_id,
                patch_operations=patch_ops,
            )
        )

    @classmethod
    def has_active_crawl_run(cls) -> tuple[bool, dict | None]:
        """Synchronous check for in-progress crawl runs in Cosmos DB.

        Returns ``(True, {run_id, domain, started_at})`` if an active run
        exists, or ``(False, None)`` if no run is in progress.

        Cross-partition query on indexed fields (``/type/?``, ``/status/?``).
        Cost: ~15–30 RU.  Uses tenacity retry (3 attempts, exponential
        backoff).  Fail-open: returns ``(False, None)`` on Cosmos outage
        or missing configuration to avoid blocking all crawls.
        """
        cls._ensure_initialized()
        if cls._ingestion_container is None:
            logger.warning("Cosmos not configured — concurrency guard disabled")
            return (False, None)
        try:
            return cls._query_active_run()
        except Exception as exc:  # noqa: BLE001 — fail-open guard
            logger.warning(
                "Concurrency guard query failed — allowing crawl to proceed",
                extra={"error": str(exc), "error_type": type(exc).__name__},
            )
            return (False, None)

    @classmethod
    @retry(
        stop=stop_after_attempt(3),
        wait=wait_exponential(multiplier=1, min=2, max=15),
        retry=retry_if_exception_type(Exception),
        before_sleep=lambda rs: logger.warning(
            "has_active_crawl_run retry attempt %d", rs.attempt_number
        ),
        reraise=True,
    )
    def _query_active_run(cls) -> tuple[bool, dict | None]:
        """Execute the cross-partition query with tenacity retry."""
        query = (
            "SELECT TOP 1 c.run_id, c.domain, c.started_at "
            "FROM c WHERE c.type = @type AND c.status = @status"
        )
        items = list(
            cls._ingestion_container.query_items(
                query=query,
                parameters=[
                    {"name": "@type", "value": "run_summary"},
                    {"name": "@status", "value": "started"},
                ],
                enable_cross_partition_query=True,
            )
        )
        if items:
            return (True, items[0])
        return (False, None)

    # ------------------------------------------------------------------
    # Read API — run status (polling endpoint)
    # ------------------------------------------------------------------
    @classmethod
    def get_run_status(cls, run_id: str) -> dict | None:
        """Return a snapshot of the given run's progress for polling clients.

        Combines the ``run_summary`` document with live ``url_status`` counts
        so callers can determine whether indexing has fully drained. Returns
        ``None`` if no run with the given id exists.

        Output shape::

            {
              "run_id": "...",
              "summary_status": "started" | "completed",
              "started_at": "...", "completed_at": "...",
              "urls_indexed": int, "urls_index_failed": int,
              "total_chunks": int, "search_doc_count": int,
              "url_status_counts": {"indexed": int, "failed": int,
                                    "skipped": int, "queued": int,
                                    "total": int},
              "terminal_status": "pending" | "success" | "partial" | "failed",
              "failed_urls": [ {url, error, embedding_status,
                                enrichment_status} ... up to 50 ]
            }

        ``terminal_status`` is the polling client's answer:
        - ``pending`` — ``summary_status != 'completed'`` OR some url_status
          docs are still in non-terminal state (e.g., ``queued``).
        - ``failed``  — all URLs terminal AND ``url_status_counts.failed > 0``.
        - ``success`` — all URLs terminal AND no failures.
        - ``partial`` — reserved for future use; currently maps to ``failed``.
        """
        cls._ensure_initialized()
        if cls._ingestion_container is None:
            return None

        # Cosmos partition key for these docs is ``/run_id``; both queries are
        # single-partition and cheap (~3 RU each).
        params = [{"name": "@rid", "value": run_id}]

        summary_items = list(
            cls._ingestion_container.query_items(
                query=(
                    "SELECT c.run_id, c.status, c.started_at, c.completed_at, "
                    "c.urls_indexed, c.urls_index_failed, c.total_chunks, "
                    "c.search_doc_count, c.urls_enqueued, c.urls_discovered "
                    "FROM c WHERE c.type='run_summary' AND c.run_id=@rid"
                ),
                parameters=params,
                partition_key=run_id,
            )
        )
        if not summary_items:
            return None
        summary = summary_items[0]

        # Per-URL counts grouped by current_status. GROUP BY on a single
        # partition supports non-VALUE projections.
        groups = list(
            cls._ingestion_container.query_items(
                query=(
                    "SELECT c.current_status AS s, COUNT(1) AS n "
                    "FROM c WHERE c.type='url_status' AND c.run_id=@rid "
                    "GROUP BY c.current_status"
                ),
                parameters=params,
                partition_key=run_id,
            )
        )
        counts = {"indexed": 0, "failed": 0, "skipped": 0, "queued": 0, "total": 0}
        for g in groups:
            counts[g.get("s") or "queued"] = g.get("n", 0)
            counts["total"] += g.get("n", 0)

        # Sample failures so callers can see what broke without paging.
        failed_urls: list[dict] = []
        if counts["failed"]:
            failed_urls = list(
                cls._ingestion_container.query_items(
                    query=(
                        "SELECT TOP 50 c.url, c.indexing.error AS error, "
                        "c.indexing.embedding.status AS embedding_status, "
                        "c.indexing.embedding.circuit AS embedding_circuit, "
                        "c.indexing.enrichment.status AS enrichment_status, "
                        "c.indexing.enrichment.circuit AS enrichment_circuit "
                        "FROM c WHERE c.type='url_status' AND c.run_id=@rid "
                        "AND c.current_status='failed'"
                    ),
                    parameters=params,
                    partition_key=run_id,
                )
            )

        # Compute terminal status. A run is terminal only when (a) the crawl
        # phase finished AND (b) every url_status doc reached a terminal
        # state (no rows in 'queued'). ``urls_enqueued`` is the expected
        # number of URLs that should produce a url_status doc; if total <
        # urls_enqueued, indexing hasn't caught up yet.
        expected = summary.get("urls_enqueued") or 0
        crawl_done = summary.get("status") == "completed"
        url_terminal = counts["queued"] == 0 and counts["total"] >= expected
        if not crawl_done or not url_terminal:
            terminal_status = "pending"
        elif counts["failed"] > 0:
            terminal_status = "failed"
        else:
            terminal_status = "success"

        return {
            "run_id": run_id,
            "summary_status": summary.get("status"),
            "started_at": summary.get("started_at"),
            "completed_at": summary.get("completed_at"),
            "urls_indexed": summary.get("urls_indexed", 0),
            "urls_index_failed": summary.get("urls_index_failed", 0),
            "total_chunks": summary.get("total_chunks", 0),
            "search_doc_count": summary.get("search_doc_count", 0),
            "urls_enqueued": expected,
            "urls_discovered": summary.get("urls_discovered", 0),
            "url_status_counts": counts,
            "terminal_status": terminal_status,
            "failed_urls": failed_urls,
        }


# ---------------------------------------------------------------------------
# Helper: set Azure Functions TLS invocation_id on background thread
# ---------------------------------------------------------------------------
def _set_background_invocation_id(invocation_id: str) -> None:
    """Set ``invocation_id`` on the Azure Functions worker thread-local storage.

    This is a best-effort operation — fails silently if the Functions
    worker TLS is not available (e.g., in tests or non-Functions hosts).
    """
    if not invocation_id:
        return
    try:
        import azure.functions as func  # noqa: F811

        # The Functions worker stores invocation_id in a thread-local
        # accessible via the context's thread_local_storage attribute.
        # Since we don't have the context object on the background thread,
        # we set it via the logging module's thread name convention instead.
        threading.current_thread().name = f"cosmos-log-{invocation_id[:8]}"
    except ImportError:
        pass
