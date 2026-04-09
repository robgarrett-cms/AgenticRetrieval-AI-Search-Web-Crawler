import base64
import json
import logging
import time

from services.log_config import configure_logging

configure_logging()

import azure.functions as func

from managers.search_indexing_manager import process_markdown_to_index
from managers.search_query_manager import query_knowledge_base
from managers.url_processing_manager import process_single_url
from managers.domain_crawl_manager import parse_crawl_config, run_crawl
from models import ProcessingError
from models.search_models import QueryRequest

app = func.FunctionApp()
logger = logging.getLogger(__name__)


@app.function_name("ProcessSingleUrl")
@app.queue_trigger(
    arg_name="msg",
    queue_name="%URL_QUEUE_NAME%",
    connection="AzureWebJobsStorage",
)
def process_single_url_trigger(msg: func.QueueMessage) -> None:
    """Trigger: queue message with a single URL → fetch, convert, store as markdown blob."""
    start_time = time.time()

    raw_body = msg.get_body().decode("utf-8")
    try:
        decoded = base64.b64decode(raw_body).decode("utf-8")
        payload = json.loads(decoded)
    except Exception:
        payload = json.loads(raw_body)

    url_str = payload["url"]
    source_blob_name = payload.get("source_blob_name", "unknown")

    logger.info("ProcessSingleUrl triggered", extra={"url": url_str, "source_blob_name": source_blob_name})

    result = process_single_url(url_str, source_blob_name)

    processing_time = round(time.time() - start_time, 2)
    if isinstance(result, ProcessingError):
        # Let the Functions runtime handle retry via dequeue count.
        # Raise so the message stays in the queue for retry.
        logger.error(
            "ProcessSingleUrl failed",
            extra={"url": url_str, "error_type": result.error_type, "error_message": result.error_message, "processing_time_seconds": processing_time},
        )
        raise RuntimeError(f"URL processing failed: {result.error_message}")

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
def markdown_to_search_index(myblob: func.InputStream) -> None:
    """Trigger: .md file in output container → delegate to search indexing manager."""
    blob_name = myblob.name or ""
    source_file_name = blob_name.split("/")[-1] if "/" in blob_name else blob_name

    logger.info("MarkdownToSearchIndex triggered", extra={"source_file_name": source_file_name})

    if not source_file_name.lower().endswith(".md"):
        logger.warning("Skipping non-.md file", extra={"source_file_name": source_file_name})
        return

    content = myblob.read().decode("utf-8", errors="replace")
    process_markdown_to_index(content, source_file_name)


@app.function_name("SearchQuery")
@app.route(route="search", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def search_query(req: func.HttpRequest) -> func.HttpResponse:
    """HTTP POST /api/search — accept a question, return a grounded answer via Agentic Retrieval."""
    start_time = time.time()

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

    # Query the knowledge base
    try:
        result = query_knowledge_base(query_request.question)
    except Exception as exc:
        response_time = round(time.time() - start_time, 2)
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
    logger.info(
        "SearchQuery complete",
        extra={"question_length": len(query_request.question), "has_answer": bool(result.get("answer")), "response_time_seconds": response_time},
    )

    return func.HttpResponse(
        json.dumps(result, default=str),
        status_code=200,
        mimetype="application/json",
    )


@app.function_name("DomainCrawl")
@app.route(route="crawl", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def domain_crawl(req: func.HttpRequest) -> func.HttpResponse:
    """HTTP POST /api/crawl — trigger a domain-depth crawl on demand."""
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

    try:
        result = run_crawl(configs)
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
