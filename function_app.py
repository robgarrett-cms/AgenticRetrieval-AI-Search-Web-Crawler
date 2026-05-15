import base64
import json
import logging
import time

from services.log_config import configure_logging

configure_logging()

import os

import azure.functions as func

from managers.search_indexing_manager import process_markdown_to_index
from managers.search_query_manager import query_knowledge_base, warm_kb_client
from managers.url_processing_manager import process_single_url
from managers.domain_crawl_manager import parse_crawl_config, run_crawl
from models import ProcessingError
from models.search_models import QueryRequest
from services.search_setup import ensure_search_resources, get_search_doc_count
from services.log_config import set_trace_context, clear_trace_context
from services.cosmos_service import CosmosLogService
from models.log_models import UrlFetchLog, UrlIndexingLog, FetchErrorLog, QueryLog, EnrichmentStepLog, ChunkingStepLog, EmbeddingStepLog, PushStepLog

app = func.FunctionApp()
logger = logging.getLogger(__name__)


def extract_trace_context(context: func.Context | None) -> tuple[str, str]:
    """Safely extract ``(invocation_id, trace_parent)`` from a Function context.

    Returns ``("", "")`` when *context* is ``None`` (e.g., in unit tests).
    """
    if context is None:
        return ("", "")
    invocation_id = getattr(context, "invocation_id", "") or ""
    trace_parent = ""
    tc = getattr(context, "trace_context", None)
    if tc is not None:
        trace_parent = getattr(tc, "trace_parent", "") or ""
    return (invocation_id, trace_parent)

# Pre-create search index, knowledge source, and knowledge base at cold start
# to avoid cross-process race conditions when multiple blob triggers fire simultaneously.
try:
    ensure_search_resources()
    logger.info("Search resources verified at startup")
except Exception as exc:
    logger.warning("Search resource pre-creation failed at startup — will retry on first invocation: %s", exc)


@app.function_name("ProcessSingleUrl")
@app.queue_trigger(
    arg_name="msg",
    queue_name="%URL_QUEUE_NAME%",
    connection="AzureWebJobsStorage",
)
def process_single_url_trigger(msg: func.QueueMessage, context: func.Context) -> None:
    """Trigger: queue message with a single URL -> fetch, convert, hash check, store as markdown blob."""
    start_time = time.time()
    invocation_id, trace_parent = extract_trace_context(context)

    raw_body = msg.get_body().decode("utf-8")
    try:
        decoded = base64.b64decode(raw_body).decode("utf-8")
        payload = json.loads(decoded)
    except (ValueError, json.JSONDecodeError):
        payload = json.loads(raw_body)

    url_str = payload["url"]
    domain = payload.get("domain", "unknown")
    run_id = payload.get("run_id", "")

    set_trace_context(run_id)
    logger.info("ProcessSingleUrl triggered", extra={"url": url_str, "domain": domain, "run_id": run_id})

    result = process_single_url(url_str, domain, run_id=run_id)

    processing_time = round(time.time() - start_time, 2)
    completed_at = __import__("datetime").datetime.now(__import__("datetime").timezone.utc).isoformat()

    if isinstance(result, ProcessingError):
        if run_id:
            CosmosLogService.log_url_fetch_completed(run_id, url_str, UrlFetchLog(
                status="failed",
                started_at=__import__("datetime").datetime.fromtimestamp(start_time, __import__("datetime").timezone.utc).isoformat(),
                completed_at=completed_at,
                content_changed=False,
                processing_time_s=processing_time,
                error=FetchErrorLog(type=result.error_type, message=result.error_message),
                invocation_id=invocation_id,
                trace_parent=trace_parent,
            ))
            CosmosLogService.increment_run_counters(run_id, {"urls_fetch_failed": 1})
        clear_trace_context()
        logger.error(
            "ProcessSingleUrl failed",
            extra={"url": url_str, "error_type": result.error_type, "error_message": result.error_message, "processing_time_seconds": processing_time},
        )
        raise RuntimeError(f"URL processing failed: {result.error_message}")

    if getattr(result, "skipped", False):
        if run_id:
            CosmosLogService.log_url_fetch_completed(run_id, url_str, UrlFetchLog(
                status="skipped",
                started_at=__import__("datetime").datetime.fromtimestamp(start_time, __import__("datetime").timezone.utc).isoformat(),
                completed_at=completed_at,
                content_changed=False,
                processing_time_s=processing_time,
                invocation_id=invocation_id,
                trace_parent=trace_parent,
            ))
            CosmosLogService.increment_run_counters(run_id, {"urls_fetch_skipped": 1})
        clear_trace_context()
        logger.info(
            "ProcessSingleUrl skipped -- content unchanged",
            extra={"url": url_str, "processing_time_seconds": processing_time},
        )
        return

    if run_id:
        CosmosLogService.log_url_fetch_completed(run_id, url_str, UrlFetchLog(
            status="success",
            started_at=__import__("datetime").datetime.fromtimestamp(start_time, __import__("datetime").timezone.utc).isoformat(),
            completed_at=completed_at,
            content_length=getattr(result, "content_length", 0),
            markdown_length=getattr(result, "content_length", 0),
            title=getattr(result, "title", None),
            content_changed=True,
            processing_time_s=processing_time,
            invocation_id=invocation_id,
            trace_parent=trace_parent,
        ))
        CosmosLogService.increment_run_counters(run_id, {"urls_fetch_success": 1})
    clear_trace_context()
    logger.info(
        "ProcessSingleUrl complete",
        extra={"url": url_str, "output_blob_name": result.output_blob_name, "processing_time_seconds": processing_time},
    )


@app.function_name("MarkdownToSearchIndex")
@app.blob_trigger(
    arg_name="myblob",
    path="%OUTPUT_CONTAINER_NAME%/{name}",
    connection="AzureWebJobsStorage",
    source="EventGrid",
)
def markdown_to_search_index(myblob: func.InputStream, context: func.Context) -> None:
    """Trigger: .md file in output container → delegate to search indexing manager."""
    index_start = time.time()
    invocation_id, trace_parent = extract_trace_context(context)

    blob_name = myblob.name or ""
    source_file_name = blob_name.split("/")[-1] if "/" in blob_name else blob_name

    # Read run_id from blob metadata (FR-006)
    from services.blob_service import read_blob_metadata
    metadata = read_blob_metadata(source_file_name)
    run_id = metadata.get("run_id", "")
    source_url = metadata.get("source_url", "")

    set_trace_context(run_id)
    logger.info("MarkdownToSearchIndex triggered", extra={"source_file_name": source_file_name, "run_id": run_id})

    if not source_file_name.lower().endswith(".md"):
        logger.warning("Skipping non-.md file", extra={"source_file_name": source_file_name})
        clear_trace_context()
        return

    content = myblob.read().decode("utf-8", errors="replace")
    indexing_result = process_markdown_to_index(content, source_file_name, run_id=run_id)

    # Log indexing outcome (FR-007) with per-step details
    index_time = round(time.time() - index_start, 2)
    completed_at_str = __import__("datetime").datetime.now(__import__("datetime").timezone.utc).isoformat()
    started_at_str = __import__("datetime").datetime.fromtimestamp(index_start, __import__("datetime").timezone.utc).isoformat()

    if run_id and indexing_result:
        step_logs = indexing_result.step_logs

        # Derive overall status from step_logs, not only failed_count.
        # Previously: status was "success" whenever failed_count == 0 -- but
        # an upstream failure (e.g. embedding rate-limit) leaves push unrun,
        # producing chunk_count > 0, indexed_count = 0, failed_count = 0.
        # That falsely classified the URL as indexed and excluded it from
        # future retries via the blob content_hash skip.
        failed_step = None
        failed_error: str | None = None
        for step_name in ("chunking", "enrichment", "embedding", "push"):
            step = step_logs.get(step_name) or {}
            # ``circuit_open`` is a transient AOAI-rate-limit back-off but for
            # retry semantics it behaves like a failure: we want the blob's
            # content_hash cleared so the next crawl re-attempts the URL.
            if step.get("status") in ("failed", "circuit_open"):
                failed_step = step_name
                failed_error = step.get("error")
                break

        if failed_step is not None:
            indexing_status = "failed"
        elif indexing_result.failed_count > 0:
            indexing_status = "partial"
        elif indexing_result.total_chunks > 0 and indexing_result.indexed_count == 0:
            # Defensive: chunks existed but nothing landed in the index and
            # no step reported a failure -- still treat as failed so we retry.
            indexing_status = "failed"
            failed_error = failed_error or "No documents pushed to index"
        else:
            indexing_status = "success"

        CosmosLogService.log_url_indexed(run_id, source_url or source_file_name, UrlIndexingLog(
            status=indexing_status,
            started_at=started_at_str,
            completed_at=completed_at_str,
            chunk_count=indexing_result.total_chunks,
            total_tokens=step_logs.get("chunking", {}).get("total_tokens", 0),
            indexed_count=indexing_result.indexed_count,
            failed_count=indexing_result.failed_count,
            keyword_count=step_logs.get("enrichment", {}).get("keyword_count", 0),
            proposition_count=step_logs.get("enrichment", {}).get("proposition_count", 0),
            processing_time_s=index_time,
            error=failed_error,
            invocation_id=invocation_id,
            trace_parent=trace_parent,
            enrichment=EnrichmentStepLog(**step_logs["enrichment"]) if "enrichment" in step_logs else None,
            chunking=ChunkingStepLog(**step_logs["chunking"]) if "chunking" in step_logs else None,
            embedding=EmbeddingStepLog(**step_logs["embedding"]) if "embedding" in step_logs else None,
            push=PushStepLog(**step_logs["push"]) if "push" in step_logs else None,
        ))

        # If indexing failed, clear the blob's content_hash so the next crawl
        # re-fetches and re-attempts indexing. Without this, the blob's hash
        # would still match on the next run, the URL would be skipped, and the
        # page would never make it into the search index.
        if indexing_status == "failed":
            from services.blob_service import clear_blob_content_hash
            clear_blob_content_hash(source_file_name)
            logger.warning(
                "Indexing failed -- cleared blob content_hash to force retry on next crawl",
                extra={
                    "source_file_name": source_file_name,
                    "source_url": source_url,
                    "failed_step": failed_step,
                    "error": failed_error,
                    "chunk_count": indexing_result.total_chunks,
                    "indexed_count": indexing_result.indexed_count,
                },
            )

        # Atomic counter increments + search metrics on run_summary.
        # Count failed indexing runs in urls_index_failed (not urls_indexed)
        # so the run_summary reflects reality.
        if indexing_status == "failed":
            counter_increments = {
                "urls_index_failed": 1,
                "total_chunks": indexing_result.total_chunks,
                "total_index_failed_docs": indexing_result.total_chunks,
            }
        else:
            counter_increments = {
                "urls_indexed": 1,
                "total_chunks": indexing_result.total_chunks,
                "total_index_docs": indexing_result.indexed_count,
                "total_index_failed_docs": indexing_result.failed_count,
            }
        CosmosLogService.increment_run_counters(
            run_id,
            increments=counter_increments,
            sets={"search_doc_count": get_search_doc_count()},
        )
    elif run_id and indexing_result is None:
        CosmosLogService.log_url_indexed(run_id, source_url or source_file_name, UrlIndexingLog(
            status="failed",
            started_at=started_at_str,
            completed_at=completed_at_str,
            processing_time_s=index_time,
            error="Indexing returned None (empty content)",
            invocation_id=invocation_id,
            trace_parent=trace_parent,
        ))
        CosmosLogService.increment_run_counters(run_id, {"urls_index_failed": 1})
    clear_trace_context()


@app.function_name("SearchQuery")
@app.route(route="search", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def search_query(req: func.HttpRequest, context: func.Context) -> func.HttpResponse:
    """HTTP POST /api/search — accept a question, return a grounded answer via Agentic Retrieval."""
    start_time = time.time()
    invocation_id, trace_parent = extract_trace_context(context)

    # Parse and validate request body using Pydantic model
    try:
        body = req.get_json()
    except ValueError:
        return func.HttpResponse(
            json.dumps({"error": "Request body must be valid JSON with a 'question' field."}),
            status_code=400,
            mimetype="application/json",
        )

    try:
        query_request = QueryRequest.model_validate(body)
    except Exception as exc:
        return func.HttpResponse(
            json.dumps({"error": str(exc)}),
            status_code=400,
            mimetype="application/json",
        )

    logger.info("SearchQuery received", extra={"question_length": len(query_request.question)})

    # Skip Cosmos logging for warmup/health-check requests
    _is_warmup = query_request.question.strip().lower() in ("warmup", "ping", "health", "test", "healthcheck")

    # Query the knowledge base
    try:
        result = query_knowledge_base(query_request.question)
    except Exception as exc:
        response_time = round(time.time() - start_time, 2)
        if not _is_warmup:
            CosmosLogService.log_query(QueryLog(
                id=str(__import__("uuid").uuid4()),
                invocation_id=invocation_id,
                trace_parent=trace_parent,
                question=query_request.question,
                answer="",
                response_time_s=response_time,
                status="failed",
                error=str(exc),
            ))
        logger.error(
            "SearchQuery failed: %s",
            exc,
            exc_info=True,
            extra={"question_length": len(query_request.question), "error": str(exc), "response_time_seconds": response_time},
        )
        return func.HttpResponse(
            json.dumps({"error": "Search service is temporarily unavailable. Please try again later."}),
            status_code=503,
            mimetype="application/json",
        )

    response_time = round(time.time() - start_time, 2)
    if not _is_warmup:
        CosmosLogService.log_query(QueryLog(
            id=str(__import__("uuid").uuid4()),
            invocation_id=invocation_id,
            trace_parent=trace_parent,
            question=query_request.question,
            answer=result.get("answer", ""),
            references=result.get("references", []),
            activity=result.get("activity", []),
            response_time_s=response_time,
            status="success",
        ))
    logger.info(
        "SearchQuery complete",
        extra={"question_length": len(query_request.question), "has_answer": bool(result.get("answer")), "response_time_seconds": response_time},
    )

    return func.HttpResponse(
        json.dumps(result, default=str),
        status_code=200,
        mimetype="application/json",
    )


@app.function_name("Ping")
@app.route(route="ping", methods=["GET"], auth_level=func.AuthLevel.ANONYMOUS)
def ping(req: func.HttpRequest, context: func.Context) -> func.HttpResponse:
    """HTTP GET /api/ping — lightweight keep-alive probe.

    Hit this endpoint from an external uptime monitor (Azure Monitor
    availability test, healthcheck, cron, etc.) to:
      * Keep the Functions Python worker warm (avoid cold start on /api/search)
      * Prime the cached KnowledgeBaseRetrievalClient HTTPS pool to AI Search
      * Optionally verify the search index is reachable (`?check=search`)

    Does NOT call the LLM — costs no tokens. Skips Cosmos logging.
    Always returns 200 OK with a small JSON status body so liveness
    probes can rely on the status code; downstream errors are surfaced
    in the body but do not fail the probe.
    """
    start_time = time.time()
    body: dict = {"status": "ok", "service": "agentic-retrieval"}

    # Always warm the KB client (cheap once initialized).
    try:
        body["kb"] = warm_kb_client()
    except Exception as exc:
        body["kb"] = {"status": "error", "error": str(exc)}

    # Optional deeper probe — verify the search index is reachable.
    # Disabled by default to keep probes fast and cheap.
    if (req.params.get("check") or "").lower() == "search":
        try:
            body["search_doc_count"] = get_search_doc_count()
        except Exception as exc:
            body["search_doc_count_error"] = str(exc)

    body["latency_ms"] = round((time.time() - start_time) * 1000, 1)
    return func.HttpResponse(
        json.dumps(body),
        status_code=200,
        mimetype="application/json",
        headers={"Cache-Control": "no-cache, no-store, must-revalidate"},
    )


@app.function_name("DomainCrawl")
@app.route(route="crawl", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def domain_crawl(req: func.HttpRequest, context: func.Context) -> func.HttpResponse:
    """HTTP POST /api/crawl — trigger a domain-depth crawl on demand."""
    invocation_id, trace_parent = extract_trace_context(context)
    logger.info("DomainCrawl triggered")

    try:
        body = req.get_json()
    except ValueError:
        body = None

    try:
        configs = parse_crawl_config(body)
    except Exception as exc:
        logger.error("DomainCrawl config error", extra={"error": str(exc)})
        return func.HttpResponse(
            json.dumps({"error": str(exc)}),
            status_code=400,
            mimetype="application/json",
        )

    if not configs:
        return func.HttpResponse(
            json.dumps({"error": "CRAWL_DOMAINS setting is missing or empty and no domains provided in request body"}),
            status_code=400,
            mimetype="application/json",
        )

    # Concurrency guard — check for in-progress crawl runs (FR-007)
    is_active, active_run = CosmosLogService.has_active_crawl_run()
    if is_active:
        active_run_id = active_run.get("run_id", "unknown") if active_run else "unknown"
        active_domain = active_run.get("domain", "unknown") if active_run else "unknown"
        logger.warning(
            "DomainCrawl skipped — crawl already in progress",
            extra={"active_run_id": active_run_id, "active_domain": active_domain},
        )
        return func.HttpResponse(
            json.dumps({"error": "Crawl already in progress", "active_run_id": active_run_id, "active_domain": active_domain}),
            status_code=409,
            mimetype="application/json",
        )

    try:
        result = run_crawl(configs, invocation_id=invocation_id, trace_parent=trace_parent)
    except Exception as exc:
        logger.error("DomainCrawl failed", extra={"error": str(exc)}, exc_info=True)
        return func.HttpResponse(
            json.dumps({"error": f"Crawl failed: {exc}"}),
            status_code=500,
            mimetype="application/json",
        )

    return func.HttpResponse(
        json.dumps(result, default=str),
        status_code=200,
        mimetype="application/json",
    )


@app.function_name("GetRunStatus")
@app.route(route="runs/{run_id}", methods=["GET"], auth_level=func.AuthLevel.FUNCTION)
def get_run_status(req: func.HttpRequest, context: func.Context) -> func.HttpResponse:
    """HTTP GET /api/runs/{run_id} — return a snapshot of a crawl run.

    Designed for polling clients that triggered ``/api/crawl`` (which returns
    after the crawl phase but BEFORE asynchronous blob-triggered indexing
    completes). The response body's ``terminal_status`` field is the polling
    answer: ``pending`` while indexing is still draining, then ``success`` or
    ``failed`` once every URL reaches a terminal state.

    Response status codes:
    - 200 — run found; check the body for ``terminal_status``.
    - 404 — no run with the given id exists in Cosmos.
    - 500 — unexpected Cosmos error.
    """
    extract_trace_context(context)  # populate Functions TLS for logging
    run_id = req.route_params.get("run_id", "")
    if not run_id:
        return func.HttpResponse(
            json.dumps({"error": "run_id is required"}),
            status_code=400,
            mimetype="application/json",
        )
    try:
        status = CosmosLogService.get_run_status(run_id)
    except Exception as exc:  # noqa: BLE001
        logger.error("GetRunStatus failed", extra={"run_id": run_id, "error": str(exc)}, exc_info=True)
        return func.HttpResponse(
            json.dumps({"error": f"Status lookup failed: {exc}"}),
            status_code=500,
            mimetype="application/json",
        )
    if status is None:
        return func.HttpResponse(
            json.dumps({"error": "Run not found", "run_id": run_id}),
            status_code=404,
            mimetype="application/json",
        )
    return func.HttpResponse(
        json.dumps(status, default=str),
        status_code=200,
        mimetype="application/json",
    )


@app.function_name("WarmUp")
@app.warm_up_trigger(arg_name="warmupContext")
def warmup(warmupContext) -> None:  # pragma: no cover - infra hook
    """Native Functions warmup trigger (Premium / Flex Consumption only).

    Fires once per new instance during scale-out, before any user traffic
    is routed. Pre-creates the cached SDK clients so the first /api/search
    on the new instance does NOT pay the cold TLS + token-acquisition cost.

    No-op on Consumption (Y1) plans — the runtime simply ignores the
    binding. See https://learn.microsoft.com/azure/azure-functions/functions-bindings-warmup
    """
    try:
        warm_kb_client()
        # Touch search index client so its connection pool is also primed.
        try:
            get_search_doc_count()
        except Exception:
            pass
        logger.info("WarmUp trigger: SDK clients pre-initialized")
    except Exception as exc:
        logger.warning("WarmUp trigger failed: %s", exc)
@app.function_name("ScheduledIngestion")
@app.timer_trigger(arg_name="mytimer", schedule="%INGESTION_SCHEDULE%")
def scheduled_ingestion(mytimer: func.TimerRequest, context: func.Context) -> None:
    """Timer trigger — automatically re-crawl configured domains on schedule."""
    invocation_id, trace_parent = extract_trace_context(context)

    if mytimer.past_due:
        logger.warning("ScheduledIngestion is past due")

    schedule_expr = os.environ.get("INGESTION_SCHEDULE", "")
    logger.info(
        "ScheduledIngestion triggered",
        extra={"schedule_expression": schedule_expr, "past_due": mytimer.past_due},
    )

    # Concurrency guard — check for in-progress crawl runs (FR-007)
    is_active, active_run = CosmosLogService.has_active_crawl_run()
    if is_active:
        active_run_id = active_run.get("run_id", "unknown") if active_run else "unknown"
        active_domain = active_run.get("domain", "unknown") if active_run else "unknown"
        logger.warning(
            "ScheduledIngestion skipped — crawl already in progress",
            extra={"active_run_id": active_run_id, "active_domain": active_domain},
        )
        return

    configs = parse_crawl_config(None)
    if not configs:
        logger.warning("ScheduledIngestion — no domains configured, skipping")
        return

    try:
        result = run_crawl(
            configs,
            invocation_id=invocation_id,
            trace_parent=trace_parent,
            trigger_type="scheduled",
            schedule_expression=schedule_expr,
        )
        logger.info(
            "ScheduledIngestion complete",
            extra={
                "run_ids": result.get("run_ids", []),
                "domain_count": len(configs),
                "schedule_expression": schedule_expr,
            },
        )
    except Exception as exc:
        logger.error(
            "ScheduledIngestion failed",
            extra={"error": str(exc), "schedule_expression": schedule_expr},
            exc_info=True,
        )
