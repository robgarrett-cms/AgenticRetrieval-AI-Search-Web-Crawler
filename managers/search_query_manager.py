"""Search Query Manager — orchestrates Agentic Retrieval queries."""

import logging
import os

from azure.core.exceptions import HttpResponseError
from azure.identity import DefaultAzureCredential
from azure.search.documents.knowledgebases import KnowledgeBaseRetrievalClient
from azure.search.documents.knowledgebases.models import (
    KnowledgeBaseMessage,
    KnowledgeBaseMessageTextContent,
    KnowledgeBaseRetrievalRequest,
    SearchIndexKnowledgeSourceParams,
)
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from services.circuit_breaker import circuit_breaker

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()

_cb = circuit_breaker("search-kb-retrieval", failure_threshold=5, cooldown_seconds=60)


def _is_transient_error(exc: BaseException) -> bool:
    """Return True for transient HTTP errors (429, 5xx) that should be retried."""
    if isinstance(exc, HttpResponseError):
        return exc.status_code == 429 or (exc.status_code is not None and exc.status_code >= 500)
    return False


@_cb
@retry(
    stop=stop_after_attempt(5),
    wait=wait_exponential(multiplier=1, min=2, max=60),
    retry=retry_if_exception_type(HttpResponseError),
    before_sleep=lambda rs: logger.warning("KB retrieval retrying (attempt %d): %s", rs.attempt_number, rs.outcome.exception()),
)
def _retrieve_with_retry(client: KnowledgeBaseRetrievalClient, req: KnowledgeBaseRetrievalRequest):
    """Execute the knowledge base retrieval with retry on transient errors."""
    return client.retrieve(retrieval_request=req)


def query_knowledge_base(question: str) -> dict:
    """Query the knowledge base via Agentic Retrieval.

    Returns a dict with keys: answer, references, activity.
    """
    search_endpoint = os.environ["SEARCH_ENDPOINT"]
    knowledge_base_name = os.environ["KNOWLEDGE_BASE_NAME"]
    knowledge_source_name = os.environ["KNOWLEDGE_SOURCE_NAME"]

    client = KnowledgeBaseRetrievalClient(
        endpoint=search_endpoint,
        knowledge_base_name=knowledge_base_name,
        credential=_credential,
    )

    req = KnowledgeBaseRetrievalRequest(
        messages=[
            KnowledgeBaseMessage(
                role="user",
                content=[KnowledgeBaseMessageTextContent(text=question)],
            )
        ],
        knowledge_source_params=[
            SearchIndexKnowledgeSourceParams(
                knowledge_source_name=knowledge_source_name,
                include_references=True,
                include_reference_source_data=True,
                always_query_source=True,
            )
        ],
        include_activity=True,
    )

    result = _retrieve_with_retry(client, req)

    # Extract answer text
    answer_parts = []
    for resp in result.response:
        for content in resp.content:
            answer_parts.append(content.text)
    answer = "\n\n".join(answer_parts) if answer_parts else "No answer found."

    # Extract references
    references = [ref.as_dict() for ref in result.references] if result.references else []

    # Extract activity
    activity = [act.as_dict() for act in result.activity] if result.activity else []

    logger.info("Knowledge base query complete", extra={"question_length": len(question), "has_answer": bool(answer_parts)})

    return {"answer": answer, "references": references, "activity": activity}
