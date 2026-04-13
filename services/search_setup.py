"""Ensure Azure AI Search index, knowledge source, and knowledge base exist.

Called automatically by the MarkdownToSearchIndex function on each invocation.
Uses create_or_update (idempotent) — safe to call repeatedly.
Thread-safe via double-checked locking.
"""

import logging
import os
import threading

from azure.core.exceptions import ResourceNotFoundError
from azure.identity import DefaultAzureCredential
from azure.search.documents.indexes import SearchIndexClient

from prompts.knowledge_base import KNOWLEDGE_BASE_ANSWER_INSTRUCTIONS
from azure.search.documents.indexes.models import (
    AzureOpenAIVectorizer,
    AzureOpenAIVectorizerParameters,
    HnswAlgorithmConfiguration,
    KnowledgeBase,
    KnowledgeBaseAzureOpenAIModel,
    KnowledgeRetrievalLowReasoningEffort,
    KnowledgeRetrievalMediumReasoningEffort,
    KnowledgeRetrievalMinimalReasoningEffort,
    KnowledgeRetrievalOutputMode,
    KnowledgeSourceReference,
    ScoringProfile,
    SearchField,
    SearchIndex,
    SearchIndexFieldReference,
    SearchIndexKnowledgeSource,
    SearchIndexKnowledgeSourceParameters,
    SemanticConfiguration,
    SemanticField,
    SemanticPrioritizedFields,
    SemanticSearch,
    TextWeights,
    VectorSearch,
    VectorSearchProfile,
)

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_resources_verified = False
_lock = threading.Lock()
_index_client: SearchIndexClient | None = None

_REASONING_EFFORT_MAP = {
    "minimal": KnowledgeRetrievalMinimalReasoningEffort,
    "low": KnowledgeRetrievalLowReasoningEffort,
    "medium": KnowledgeRetrievalMediumReasoningEffort,
}


def _get_index_client() -> SearchIndexClient:
    global _index_client
    if _index_client is None:
        _index_client = SearchIndexClient(
            endpoint=os.environ["SEARCH_ENDPOINT"], credential=_credential
        )
    return _index_client


def get_search_doc_count() -> int:
    """Return the current document count from the search index.

    Uses the cached ``SearchIndexClient`` and ``get_index_statistics()``.
    Returns 0 on any error (index not yet created, auth issue, etc.).
    """
    try:
        index_name = os.environ.get("SEARCH_INDEX_NAME", "web-content-index")
        stats = _get_index_client().get_index_statistics(index_name)
        return stats.get("document_count", 0)
    except Exception:
        return 0


def _index_exists(client: SearchIndexClient, index_name: str) -> bool:
    try:
        client.get_index(index_name)
        return True
    except ResourceNotFoundError:
        return False


def _knowledge_source_exists(client: SearchIndexClient, name: str) -> bool:
    try:
        client.get_knowledge_source(name)
        return True
    except ResourceNotFoundError:
        return False


def _knowledge_base_exists(client: SearchIndexClient, name: str) -> bool:
    try:
        client.get_knowledge_base(name)
        return True
    except ResourceNotFoundError:
        return False


def ensure_search_resources() -> None:
    """Check if index, knowledge source, and knowledge base exist. Create if missing.

    Thread-safe via double-checked locking. Only the first thread to acquire
    the lock performs the API calls; subsequent threads skip immediately.
    """
    global _resources_verified

    # Fast path — no lock needed once verified
    if _resources_verified:
        return

    with _lock:
        # Re-check after acquiring lock (another thread may have completed setup)
        if _resources_verified:
            return

        index_name = os.environ["SEARCH_INDEX_NAME"]
        knowledge_source_name = os.environ["KNOWLEDGE_SOURCE_NAME"]
        knowledge_base_name = os.environ["KNOWLEDGE_BASE_NAME"]
        aoai_endpoint = os.environ["AOAI_ENDPOINT"]
        aoai_embedding_deployment = os.environ["AOAI_EMBEDDING_DEPLOYMENT"]
        aoai_embedding_model = os.environ.get("AOAI_EMBEDDING_MODEL", "text-embedding-3-large")
        aoai_gpt_deployment = os.environ["AOAI_GPT_DEPLOYMENT"]
        aoai_gpt_model = os.environ.get("AOAI_GPT_MODEL", "gpt-4o")

        client = _get_index_client()

        # ── Check & create index ──
        if not _index_exists(client, index_name):
            logger.info("Search index '%s' not found — creating...", index_name)
            index = SearchIndex(
                name=index_name,
                fields=[
                    SearchField(name="id", type="Edm.String", key=True, filterable=True, sortable=True),
                    SearchField(name="page_chunk", type="Edm.String", filterable=False, sortable=False),
                    SearchField(name="page_embedding", type="Collection(Edm.Single)", stored=False, vector_search_dimensions=3072, vector_search_profile_name="hnsw_profile"),
                    SearchField(name="summary", type="Edm.String", filterable=False, sortable=False),
                    SearchField(name="summary_embedding", type="Collection(Edm.Single)", stored=False, vector_search_dimensions=3072, vector_search_profile_name="hnsw_profile"),
                    SearchField(name="keywords", type="Collection(Edm.String)", filterable=True, sortable=False),
                    SearchField(name="source_url", type="Edm.String", filterable=True, sortable=False),
                    SearchField(name="source_file_name", type="Edm.String", filterable=True, sortable=False),
                    SearchField(name="chunk_index", type="Edm.Int32", filterable=True, sortable=True),
                    SearchField(name="entities_organizations", type="Collection(Edm.String)", filterable=True, searchable=True, sortable=False),
                    SearchField(name="entities_programs", type="Collection(Edm.String)", filterable=True, searchable=True, sortable=False),
                    SearchField(name="entities_dates", type="Collection(Edm.String)", filterable=True, searchable=False, sortable=False),
                    SearchField(name="entities_locations", type="Collection(Edm.String)", filterable=True, searchable=True, sortable=False),
                    SearchField(name="entities_regulations", type="Collection(Edm.String)", filterable=True, searchable=True, sortable=False),
                    SearchField(name="relationships", type="Collection(Edm.String)", filterable=False, searchable=True, sortable=False),
                ],
                vector_search=VectorSearch(
                    profiles=[VectorSearchProfile(name="hnsw_profile", algorithm_configuration_name="hnsw_alg", vectorizer_name="aoai_vectorizer")],
                    algorithms=[HnswAlgorithmConfiguration(name="hnsw_alg")],
                    vectorizers=[
                        AzureOpenAIVectorizer(
                            vectorizer_name="aoai_vectorizer",
                            parameters=AzureOpenAIVectorizerParameters(
                                resource_url=aoai_endpoint,
                                deployment_name=aoai_embedding_deployment,
                                model_name=aoai_embedding_model,
                            ),
                        )
                    ],
                ),
                semantic_search=SemanticSearch(
                    default_configuration_name="semantic_config",
                    configurations=[
                        SemanticConfiguration(
                            name="semantic_config",
                            prioritized_fields=SemanticPrioritizedFields(
                                content_fields=[
                                    SemanticField(field_name="page_chunk"),
                                    SemanticField(field_name="summary"),
                                ],
                                keywords_fields=[
                                    SemanticField(field_name="keywords"),
                                    SemanticField(field_name="entities_programs"),
                                ],
                            ),
                        )
                    ],
                ),
                scoring_profiles=[
                    ScoringProfile(
                        name="boost_summary",
                        text_weights=TextWeights(
                            weights={"page_chunk": 5, "summary": 3},
                        ),
                    ),
                ],
            )
            client.create_or_update_index(index)
            logger.info("Search index '%s' created.", index_name)
        else:
            logger.info("Search index '%s' already exists.", index_name)

        # ── Check & create knowledge source ──
        if not _knowledge_source_exists(client, knowledge_source_name):
            logger.info("Knowledge source '%s' not found — creating...", knowledge_source_name)
            ks = SearchIndexKnowledgeSource(
                name=knowledge_source_name,
                description="Knowledge source for web-crawled markdown content",
                search_index_parameters=SearchIndexKnowledgeSourceParameters(
                    search_index_name=index_name,
                    semantic_configuration_name="semantic_config",
                    source_data_fields=[
                        SearchIndexFieldReference(name="id"),
                        SearchIndexFieldReference(name="source_url"),
                    ],
                    search_fields=[
                        SearchIndexFieldReference(name="summary"),
                        SearchIndexFieldReference(name="page_chunk"),
                        SearchIndexFieldReference(name="keywords"),
                        SearchIndexFieldReference(name="entities_programs"),
                        SearchIndexFieldReference(name="relationships"),
                    ],
                ),
            )
            client.create_or_update_knowledge_source(knowledge_source=ks)
            logger.info("Knowledge source '%s' created.", knowledge_source_name)
        else:
            logger.info("Knowledge source '%s' already exists.", knowledge_source_name)

        # ── Check & create knowledge base ──
        if not _knowledge_base_exists(client, knowledge_base_name):
            logger.info("Knowledge base '%s' not found — creating...", knowledge_base_name)
            aoai_params = AzureOpenAIVectorizerParameters(
                resource_url=aoai_endpoint,
                deployment_name=aoai_gpt_deployment,
                model_name=aoai_gpt_model,
            )

            reasoning_effort_str = os.environ.get("REASONING_EFFORT", "medium").lower()
            reasoning_effort = _REASONING_EFFORT_MAP.get(
                reasoning_effort_str, KnowledgeRetrievalMediumReasoningEffort
            )

            knowledge_base = KnowledgeBase(
                name=knowledge_base_name,
                models=[KnowledgeBaseAzureOpenAIModel(azure_open_ai_parameters=aoai_params)],
                knowledge_sources=[KnowledgeSourceReference(name=knowledge_source_name)],
                output_mode=KnowledgeRetrievalOutputMode.ANSWER_SYNTHESIS,
                retrieval_reasoning_effort=reasoning_effort,
                answer_instructions=KNOWLEDGE_BASE_ANSWER_INSTRUCTIONS,
            )
            client.create_or_update_knowledge_base(knowledge_base)
            logger.info("Knowledge base '%s' created.", knowledge_base_name)
        else:
            logger.info("Knowledge base '%s' already exists.", knowledge_base_name)

        _resources_verified = True
        logger.info("Search resources verified — ready for indexing.")
