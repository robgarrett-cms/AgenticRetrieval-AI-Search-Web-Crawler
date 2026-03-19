# Quickstart: Search Agentic Retrieval Indexer

**Feature**: 002-search-agentic-retrieval  
**Date**: 2026-03-18

## Prerequisites

- Everything from Feature 001 (Python 3.11, Azure Functions Core Tools v4, storage account with containers)
- **Azure AI Search** service (Standard tier or higher for vector search + semantic ranker)
- **Azure OpenAI** service with:
  - `text-embedding-3-large` deployment (for embeddings)
  - A GPT model deployment, e.g., `gpt-4o` (for agentic retrieval answer synthesis)
- RBAC roles:
  - **Search Index Data Contributor** on the AI Search service (for pushing documents)
  - **Search Service Contributor** on the AI Search service (for creating index/knowledge source/knowledge base)
  - **Cognitive Services OpenAI User** on the Azure OpenAI service (for embeddings)

## Setup

```bash
# Activate existing venv
.venv\Scripts\activate

# Install updated dependencies
pip install -r requirements.txt
```

## Configure Local Settings

Add the following to `local.settings.json` under `Values`:

```json
{
  "SEARCH_ENDPOINT": "https://<your-search-service>.search.windows.net",
  "SEARCH_INDEX_NAME": "web-content",
  "KNOWLEDGE_SOURCE_NAME": "web-content-source",
  "KNOWLEDGE_BASE_NAME": "web-content-kb",
  "AOAI_ENDPOINT": "https://<your-aoai>.openai.azure.com/",
  "AOAI_EMBEDDING_DEPLOYMENT": "text-embedding-3-large",
  "AOAI_EMBEDDING_MODEL": "text-embedding-3-large",
  "AOAI_GPT_DEPLOYMENT": "gpt-4o",
  "AOAI_GPT_MODEL": "gpt-4o",
  "CHUNK_MAX_TOKENS": "512",
  "CHUNK_OVERLAP_TOKENS": "50"
}
```

## One-Time Setup: Create Index + Knowledge Source + Knowledge Base

```bash
# Run the setup script (creates/updates all three)
python scripts/setup_search.py
```

This creates:
1. Azure AI Search index `web-content` with vector search (HNSW, 3072 dimensions) + semantic config
2. Knowledge source `web-content-source` pointing to the index
3. Knowledge base `web-content-kb` configured for answer synthesis with GPT

## Run Locally

```bash
func host start
```

Or press **F5** in VS Code. Both functions (UrlToMarkdown and MarkdownToSearchIndex) will be registered.

## Test the Pipeline

1. Upload a `.txt` file with URLs to `url-input` → Function 1 produces `.md` files in `markdown-output`
2. Function 2 automatically triggers on each `.md` file → chunks, embeds, pushes to Azure AI Search
3. Verify documents in the index: visit Azure Portal → AI Search → your index → Search explorer

## Query via Agentic Retrieval

After documents are indexed, you can query the knowledge base:

```python
from azure.search.documents.knowledgebases import KnowledgeBaseRetrievalClient
from azure.search.documents.knowledgebases.models import (
    KnowledgeBaseRetrievalRequest,
    KnowledgeBaseMessage,
    KnowledgeBaseMessageTextContent,
)
from azure.identity import DefaultAzureCredential

client = KnowledgeBaseRetrievalClient(
    endpoint="https://<your-search-service>.search.windows.net",
    knowledge_base_name="web-content-kb",
    credential=DefaultAzureCredential(),
)

req = KnowledgeBaseRetrievalRequest(
    messages=[
        KnowledgeBaseMessage(
            role="user",
            content=[KnowledgeBaseMessageTextContent(text="What is this content about?")],
        )
    ],
)
result = client.retrieve(retrieval_request=req)
for resp in result.response:
    for content in resp.content:
        print(content.text)
```
