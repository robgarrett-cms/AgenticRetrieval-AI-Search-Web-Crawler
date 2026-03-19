import logging
import os

from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from openai import AzureOpenAI

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(
    _credential, "https://cognitiveservices.azure.com/.default"
)


def _get_client() -> AzureOpenAI:
    return AzureOpenAI(
        azure_endpoint=os.environ["AOAI_ENDPOINT"],
        azure_ad_token_provider=_token_provider,
        api_version="2024-06-01",
    )


def generate_embeddings(texts: list[str]) -> list[list[float]]:
    """Generate vector embeddings for a list of texts using Azure OpenAI."""
    deployment = os.environ["AOAI_EMBEDDING_DEPLOYMENT"]
    client = _get_client()

    response = client.embeddings.create(input=texts, model=deployment)
    embeddings = [item.embedding for item in response.data]

    logger.info("Embeddings generated", extra={"chunk_count": len(embeddings)})
    return embeddings
