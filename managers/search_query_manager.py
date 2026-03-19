"""Search Query Manager — orchestrates Agentic Retrieval queries."""

import logging
import os

from azure.identity import DefaultAzureCredential
from azure.search.documents.knowledgebases import KnowledgeBaseRetrievalClient
from azure.search.documents.knowledgebases.models import (
    KnowledgeBaseMessage,
    KnowledgeBaseMessageTextContent,
    KnowledgeBaseRetrievalRequest,
    KnowledgeRetrievalMediumReasoningEffort,
    KnowledgeRetrievalOutputMode,
    SearchIndexKnowledgeSourceParams,
)

from services.search_setup import _REASONING_EFFORT_MAP

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()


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
    
    reasoning_effort_str = os.environ.get("REASONING_EFFORT", "medium").lower()
    reasoning_effort = _REASONING_EFFORT_MAP.get(
        reasoning_effort_str, KnowledgeRetrievalMediumReasoningEffort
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
        output_mode=KnowledgeRetrievalOutputMode.ANSWER_SYNTHESIS,
        include_activity=True,
        reasoning_effort=reasoning_effort,
    )

    result = client.retrieve(retrieval_request=req)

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
