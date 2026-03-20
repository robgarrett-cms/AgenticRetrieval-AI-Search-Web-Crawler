---
title: Local Development and Azure Deployment Guide
description: Step-by-step instructions for running locally and deploying the Agentic Retrieval pipeline to Azure
author: Kidambi
ms.date: 2026-03-18
ms.topic: how-to
keywords:
  - local development
  - azure deployment
  - azure functions
  - debugging
---

## Prerequisites

* Python 3.11+
* [Azure Functions Core Tools v4](https://learn.microsoft.com/en-us/azure/azure-functions/functions-run-local)
* [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli)
* [VS Code](https://code.visualstudio.com/) with the [Azure Functions extension](https://marketplace.visualstudio.com/items?itemName=ms-azuretools.vscode-azurefunctions)
* [ngrok](https://ngrok.com/) (for local Event Grid testing)
* An Azure subscription with:
  * Azure Storage Account (with `url-input` and `markdown-output` containers)
  * Azure AI Search service (Standard tier or higher)
  * Azure OpenAI service (with `text-embedding-3-large` and a GPT model deployed)

## Part 1 — Local Development

### Step 1. Clone and set up the environment

```bash
git clone https://github.com/KidambiOrg/AgenticRetrieval-AI-Search-Web-Crawler.git
cd AgenticRetrieval-AI-Search-Web-Crawler

python -m venv .venv
.venv\Scripts\activate        # Windows
# source .venv/bin/activate   # macOS/Linux

pip install -r requirements.txt
```

### Step 2. Configure local settings

Copy the sample settings file and fill in your values:

```bash
cp local.settings.sample.json local.settings.json
```

Edit `local.settings.json` with your Azure resource details:

```json
{
  "IsEncrypted": false,
  "Values": {
    "AzureWebJobsStorage": "<your-storage-connection-string>",
    "FUNCTIONS_WORKER_RUNTIME": "python",
    "STORAGE_ACCOUNT_NAME": "<your-storage-account>",
    "INPUT_CONTAINER_NAME": "url-input",
    "OUTPUT_CONTAINER_NAME": "markdown-output",
    "URL_QUEUE_NAME": "url-processing",
    "URL_FETCH_TIMEOUT_SECONDS": "30",
    "MAX_CONTENT_SIZE_BYTES": "5242880",
    "USER_AGENT": "AgenticRetrieval-WebCrawler/1.0",
    "SEARCH_ENDPOINT": "https://<your-search-service>.search.windows.net",
    "SEARCH_INDEX_NAME": "web-content-index",
    "KNOWLEDGE_SOURCE_NAME": "web-content-source",
    "KNOWLEDGE_BASE_NAME": "web-content-kb",
    "AOAI_ENDPOINT": "https://<your-aoai>.openai.azure.com/",
    "AOAI_EMBEDDING_DEPLOYMENT": "text-embedding-3-large",
    "AOAI_EMBEDDING_MODEL": "text-embedding-3-large",
    "AOAI_GPT_DEPLOYMENT": "gpt-4.1",
    "AOAI_GPT_MODEL": "gpt-4.1",
    "CHUNK_MAX_TOKENS": "512",
    "CHUNK_OVERLAP_TOKENS": "50",
    "REASONING_EFFORT": "medium"
  }
}
```

> **Note**: `AzureWebJobsStorage` requires a connection string for the Functions runtime's internal operations. Your application code uses `DefaultAzureCredential` (Managed Identity) separately.

### Step 3. Authenticate to Azure

```bash
az login
```

Ensure your identity has the required RBAC roles. See the [Architecture documentation](architecture.md) for the full list.

### Step 4. Enable RBAC on Azure AI Search

If your search service uses API key-only authentication, enable RBAC:

```bash
az search service update \
  --name <your-search-service> \
  --resource-group <your-rg> \
  --auth-options aadOrApiKey \
  --aad-auth-failure-mode http401WithBearerChallenge
```

### Step 5. Run the function app locally

```bash
func host start
```

You should see four functions registered:

```text
Functions:
    UrlToMarkdown: blobTrigger
    ProcessSingleUrl: queueTrigger
    MarkdownToSearchIndex: blobTrigger
    SearchQuery: [POST] http://localhost:7071/api/search
```

### Step 6. Debug in VS Code

1. Open the project in VS Code
2. Press **F5** (or Run → Start Debugging)
3. Set breakpoints in any file under `managers/` or `services/`
4. The debugger attaches to the function host

### Step 7. Set up ngrok for Event Grid triggers

The blob triggers use `source="EventGrid"`, which requires Event Grid subscriptions to deliver events to your local function.

```bash
ngrok http 7071
```

Copy the HTTPS URL (e.g., `https://abc123.ngrok-free.app`).

### Step 8. Create Event Grid subscriptions

Create two subscriptions on your storage account:

**Subscription 1 — url-input container:**

| Field                       | Value                                                                                     |
| --------------------------- | ----------------------------------------------------------------------------------------- |
| Event Types                 | Blob Created                                                                              |
| Endpoint Type               | Webhook                                                                                   |
| Endpoint                    | `https://<ngrok-id>.ngrok-free.app/runtime/webhooks/blobs?functionName=Host.Functions.UrlToMarkdown` |
| Subject begins with         | `/blobServices/default/containers/url-input/`                                             |

**Subscription 2 — markdown-output container:**

| Field                       | Value                                                                                            |
| --------------------------- | ------------------------------------------------------------------------------------------------ |
| Event Types                 | Blob Created                                                                                     |
| Endpoint Type               | Webhook                                                                                          |
| Endpoint                    | `https://<ngrok-id>.ngrok-free.app/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex` |
| Subject begins with         | `/blobServices/default/containers/markdown-output/`                                              |

### Step 9. Test the pipeline

1. Create a text file with URLs:

   ```text
   https://example.com
   https://docs.python.org/3/library/functions.html
   ```

2. Upload it to the `url-input` container:

   ```bash
   az storage blob upload \
     --account-name <your-storage-account> \
     --container-name url-input \
     --file urls.txt \
     --name urls.txt \
     --auth-mode login
   ```

3. Watch the function app console — `UrlToMarkdown` triggers and enqueues URLs, then `ProcessSingleUrl` processes each URL individually, then `MarkdownToSearchIndex` triggers automatically for each `.md` file

4. Query the index:

   ```bash
   curl -X POST http://localhost:7071/api/search \
     -H "Content-Type: application/json" \
     -d '{"question": "What does this content cover?"}'
   ```

### Step 10. Clean up local Event Grid subscriptions

Delete the ngrok-targeted subscriptions when done to avoid sending events to a dead URL:

```bash
az eventgrid event-subscription delete \
  --name <subscription-name> \
  --source-resource-id <storage-account-resource-id>
```

## Part 2 — Deploy to Azure

### Step 1. Create the Function App in Azure

```bash
az functionapp create \
  --resource-group <your-rg> \
  --consumption-plan-location <region> \
  --runtime python \
  --runtime-version 3.11 \
  --functions-version 4 \
  --name <your-function-app-name> \
  --storage-account <your-storage-account> \
  --os-type Linux
```

### Step 2. Enable System Assigned Managed Identity

```bash
az functionapp identity assign \
  --resource-group <your-rg> \
  --name <your-function-app-name>
```

Note the `principalId` from the output — you'll need it for RBAC assignments.

### Step 3. Assign RBAC roles

```bash
PRINCIPAL_ID=<principalId-from-step-2>
SUB_ID=<your-subscription-id>
RG=<your-rg>

# Storage Blob Data Contributor
az role assignment create \
  --assignee $PRINCIPAL_ID \
  --role "Storage Blob Data Contributor" \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/<storage>"

# Storage Queue Data Contributor
az role assignment create \
  --assignee $PRINCIPAL_ID \
  --role "Storage Queue Data Contributor" \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/<storage>"

# Search Index Data Contributor
az role assignment create \
  --assignee $PRINCIPAL_ID \
  --role "Search Index Data Contributor" \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Search/searchServices/<search>"

# Search Service Contributor
az role assignment create \
  --assignee $PRINCIPAL_ID \
  --role "Search Service Contributor" \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Search/searchServices/<search>"

# Cognitive Services OpenAI User
az role assignment create \
  --assignee $PRINCIPAL_ID \
  --role "Cognitive Services OpenAI User" \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CognitiveServices/accounts/<aoai>"
```

### Step 4. Configure application settings

```bash
az functionapp config appsettings set \
  --resource-group <your-rg> \
  --name <your-function-app-name> \
  --settings \
    STORAGE_ACCOUNT_NAME=<storage> \
    INPUT_CONTAINER_NAME=url-input \
    OUTPUT_CONTAINER_NAME=markdown-output \
    URL_QUEUE_NAME=url-processing \
    SEARCH_ENDPOINT=https://<search>.search.windows.net \
    SEARCH_INDEX_NAME=web-content-index \
    KNOWLEDGE_SOURCE_NAME=web-content-source \
    KNOWLEDGE_BASE_NAME=web-content-kb \
    AOAI_ENDPOINT=https://<aoai>.openai.azure.com/ \
    AOAI_EMBEDDING_DEPLOYMENT=text-embedding-3-large \
    AOAI_EMBEDDING_MODEL=text-embedding-3-large \
    AOAI_GPT_DEPLOYMENT=gpt-4.1 \
    AOAI_GPT_MODEL=gpt-4.1 \
    CHUNK_MAX_TOKENS=512 \
    CHUNK_OVERLAP_TOKENS=50 \
    REASONING_EFFORT=medium
```

Use identity-based connection for `AzureWebJobsStorage`:

```bash
az functionapp config appsettings set \
  --resource-group <your-rg> \
  --name <your-function-app-name> \
  --settings AzureWebJobsStorage__accountName=<storage>
```

### Step 5. Deploy the function app

```bash
func azure functionapp publish <your-function-app-name>
```

### Step 6. Create Event Grid subscriptions (production)

Create subscriptions pointing to the deployed function app's Event Grid webhook endpoints:

```bash
FUNC_URL=https://<your-function-app-name>.azurewebsites.net
FUNC_KEY=$(az functionapp keys list --resource-group <your-rg> --name <your-function-app-name> --query "systemKeys.blobs_extension" -o tsv)

# Subscription 1: url-input → UrlToMarkdown
az eventgrid event-subscription create \
  --source-resource-id "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/<storage>" \
  --name url-to-markdown-sub \
  --endpoint "$FUNC_URL/runtime/webhooks/blobs?functionName=Host.Functions.UrlToMarkdown&code=$FUNC_KEY" \
  --subject-begins-with "/blobServices/default/containers/url-input/" \
  --included-event-types "Microsoft.Storage.BlobCreated"

# Subscription 2: markdown-output → MarkdownToSearchIndex
az eventgrid event-subscription create \
  --source-resource-id "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/<storage>" \
  --name markdown-to-index-sub \
  --endpoint "$FUNC_URL/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=$FUNC_KEY" \
  --subject-begins-with "/blobServices/default/containers/markdown-output/" \
  --included-event-types "Microsoft.Storage.BlobCreated"
```

### Step 7. Verify the deployment

1. Upload a `.txt` file to `url-input`
2. Check function logs in the Azure portal or via:

   ```bash
   func azure functionapp logstream <your-function-app-name>
   ```

3. Query the HTTP endpoint:

   ```bash
   curl -X POST "https://<your-function-app-name>.azurewebsites.net/api/search?code=<function-key>" \
     -H "Content-Type: application/json" \
     -d '{"question": "What does this content cover?"}'
   ```

## Troubleshooting

| Issue | Cause | Fix |
| ----- | ----- | --- |
| 401 on `AzureWebJobsStorage` | Identity-based auth not supported locally | Use connection string for `AzureWebJobsStorage` in `local.settings.json` |
| 403 Forbidden on AI Search | RBAC not enabled on search service | Run `az search service update --auth-options aadOrApiKey` |
| Vectorization error in search portal | Search service can't authenticate to Azure OpenAI | Assign `Cognitive Services OpenAI User` to the search service's managed identity |
| Function not triggering | Event Grid subscription not created or ngrok URL expired | Re-create the subscription with a fresh ngrok URL |
| Verbose Azure SDK logs | SDK HTTP pipeline logging enabled | Suppressed in `function_app.py` — restart `func host start` if logs reappear |
