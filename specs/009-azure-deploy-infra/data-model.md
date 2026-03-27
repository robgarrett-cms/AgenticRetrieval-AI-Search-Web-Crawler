# Data Model: Azure Deployment — Bicep Module Inventory

**Feature**: 009-azure-deploy-infra
**Date**: 2026-03-25

## Bicep Modules

### main.bicep — Orchestrator

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `location` | `string` | `resourceGroup().location` | Azure region for all resources |
| `projectName` | `string` | `'webcrawler'` | Base name for resource naming convention |
| `searchSku` | `string` | `'standard'` | AI Search SKU |
| `openAiSku` | `string` | `'S0'` | Azure OpenAI SKU |
| `embeddingDeploymentName` | `string` | `'text-embedding-3-large'` | Embedding model deployment name |
| `embeddingModelName` | `string` | `'text-embedding-3-large'` | Embedding model name |
| `embeddingCapacity` | `int` | `50` | Embedding model TPM (thousands) |
| `gptDeploymentName` | `string` | `'gpt-4.1'` | GPT model deployment name |
| `gptModelName` | `string` | `'gpt-4.1'` | GPT model name |
| `gptCapacity` | `int` | `50` | GPT model TPM (thousands) |

| Output | Type | Description |
|--------|------|-------------|
| `functionAppName` | `string` | Deployed Function App name |
| `functionAppUrl` | `string` | Function App default hostname |
| `storageAccountName` | `string` | Storage Account name |
| `searchEndpoint` | `string` | AI Search endpoint URL |
| `openAiEndpoint` | `string` | Azure OpenAI endpoint URL |

---

### modules/storage.bicep — Storage Account + Containers + Queue

| Parameter | Type | Description |
|-----------|------|-------------|
| `location` | `string` | Azure region |
| `storageAccountName` | `string` | Globally unique storage account name |

| Resource | Type | Details |
|----------|------|---------|
| Storage Account | `Microsoft.Storage/storageAccounts` | Standard_LRS, StorageV2, HTTPS only |
| Blob Service | `Microsoft.Storage/storageAccounts/blobServices` | Default |
| Container: url-input | `Microsoft.Storage/storageAccounts/blobServices/containers` | Private access |
| Container: markdown-output | `Microsoft.Storage/storageAccounts/blobServices/containers` | Private access |
| Container: deploymentpackage | `Microsoft.Storage/storageAccounts/blobServices/containers` | Private access (Flex Consumption code packages) |
| Queue Service | `Microsoft.Storage/storageAccounts/queueServices` | Default |
| Queue: url-processing | `Microsoft.Storage/storageAccounts/queueServices/queues` | For URL fan-out |

| Output | Type | Description |
|--------|------|-------------|
| `storageAccountId` | `string` | Resource ID (for RBAC scope) |
| `storageAccountName` | `string` | Account name (for app settings) |

---

### modules/appinsights.bicep — Log Analytics + Application Insights

| Parameter | Type | Description |
|-----------|------|-------------|
| `location` | `string` | Azure region |
| `logAnalyticsName` | `string` | Log Analytics workspace name |
| `appInsightsName` | `string` | Application Insights name |

| Resource | Type | Details |
|----------|------|---------|
| Log Analytics Workspace | `Microsoft.OperationalInsights/workspaces` | PerGB2018 SKU, 30-day retention |
| Application Insights | `Microsoft.Insights/components` | web type, linked to workspace |

| Output | Type | Description |
|--------|------|-------------|
| `appInsightsConnectionString` | `string` | For Function App app settings |
| `appInsightsInstrumentationKey` | `string` | Legacy key (if needed) |

---

### modules/search.bicep — Azure AI Search (SAMI enabled)

| Parameter | Type | Description |
|-----------|------|-------------|
| `location` | `string` | Azure region |
| `searchServiceName` | `string` | Globally unique search service name |
| `sku` | `string` | SKU name (basic, standard, etc.) |

| Resource | Type | Details |
|----------|------|---------|
| AI Search Service | `Microsoft.Search/searchServices` | SAMI enabled via `identity.type: 'SystemAssigned'` |

| Output | Type | Description |
|--------|------|-------------|
| `searchServiceId` | `string` | Resource ID (for RBAC scope) |
| `searchEndpoint` | `string` | `https://{name}.search.windows.net` (commercial + GCC) — derived from `searchService.properties.endpoint` in Bicep, never hardcoded |
| `searchPrincipalId` | `string` | SAMI principal ID (for RBAC assignments) |

---

### modules/foundry.bicep — Azure AI Foundry + Model Deployments

| Parameter | Type | Description |
|-----------|------|-------------|
| `location` | `string` | Azure region |
| `openAiAccountName` | `string` | Globally unique account name |
| `sku` | `string` | SKU name (S0) |
| `embeddingDeploymentName` | `string` | Embedding deployment name |
| `embeddingModelName` | `string` | Embedding model name |
| `embeddingCapacity` | `int` | TPM for embedding model |
| `gptDeploymentName` | `string` | GPT deployment name |
| `gptModelName` | `string` | GPT model name |
| `gptCapacity` | `int` | TPM for GPT model |

| Resource | Type | Details |
|----------|------|---------|
| Azure OpenAI Account | `Microsoft.CognitiveServices/accounts` | Kind: OpenAI, SAMI enabled, `properties.disableLocalAuth: false`, `properties.publicNetworkAccess: 'Enabled'` |
| Embedding Deployment | `Microsoft.CognitiveServices/accounts/deployments` | text-embedding-3-large |
| GPT Deployment | `Microsoft.CognitiveServices/accounts/deployments` | gpt-4.1 |

| Output | Type | Description |
|--------|------|-------------|
| `openAiId` | `string` | Resource ID (for RBAC scope) |
| `openAiEndpoint` | `string` | `https://{name}.openai.azure.com/` (commercial + GCC) — derived from `cognitiveServicesAccount.properties.endpoint` in Bicep, never hardcoded |

---

### modules/functionapp.bicep — Function App + Flex Consumption Plan (SAMI enabled)

**SKU Note**: Flex Consumption uses `sku.name: 'FC1'` with `sku.tier: 'FlexConsumption'` on the `Microsoft.Web/serverfarms` resource. Verify exact SKU name against current ARM API version during implementation.

| Parameter | Type | Description |
|-----------|------|-------------|
| `location` | `string` | Azure region |
| `functionAppName` | `string` | Function App name |
| `appServicePlanName` | `string` | App Service Plan name |
| `storageAccountName` | `string` | Storage account name (for AzureWebJobsStorage) |
| `appInsightsConnectionString` | `string` | Application Insights connection |
| `searchEndpoint` | `string` | AI Search endpoint |
| `openAiEndpoint` | `string` | Azure OpenAI endpoint |
| `embeddingDeploymentName` | `string` | Embedding deployment name |
| `embeddingModelName` | `string` | Embedding model name |
| `gptDeploymentName` | `string` | GPT deployment name |
| `gptModelName` | `string` | GPT model name |

| Resource | Type | Details |
|----------|------|---------|
| App Service Plan | `Microsoft.Web/serverfarms` | Flex Consumption (FC1), Linux |
| Function App | `Microsoft.Web/sites` | Python 3.11, SAMI enabled, all 17+ app settings |

| Output | Type | Description |
|--------|------|-------------|
| `functionAppId` | `string` | Resource ID |
| `functionAppPrincipalId` | `string` | SAMI principal ID (for RBAC) |
| `functionAppName` | `string` | App name (for code deployment) |
| `functionAppUrl` | `string` | Default hostname |

---

### modules/rbac.bicep — All 7 RBAC Role Assignments

| Parameter | Type | Description |
|-----------|------|-------------|
| `functionAppPrincipalId` | `string` | Function App SAMI principal ID |
| `searchPrincipalId` | `string` | AI Search SAMI principal ID |
| `storageAccountId` | `string` | Storage Account resource ID (scope) |
| `searchServiceId` | `string` | AI Search resource ID (scope) |
| `openAiId` | `string` | Azure OpenAI resource ID (scope) |

| # | Role Assignment | Role Definition ID | Scope Parameter |
|---|----------------|--------------------|----|
| 1 | FuncApp → Storage Blob Data Contributor | `ba92f5b4-2d11-453d-a403-e96b0029c9fe` | `storageAccountId` |
| 2 | FuncApp → Storage Queue Data Contributor | `974c5e8b-45b9-4653-ba55-5f855dd0fb88` | `storageAccountId` |
| 3 | FuncApp → Cognitive Services OpenAI User | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | `openAiId` |
| 4 | FuncApp → Search Index Data Contributor | `8ebe5a00-799e-43f5-93ac-243d3dce84a7` | `searchServiceId` |
| 5 | FuncApp → Search Service Contributor | `7ca78c08-252a-4471-8644-bb5ff32d4ba0` | `searchServiceId` |
| 6 | Search → Cognitive Services OpenAI User | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | `openAiId` |
| 7 | Search → Storage Blob Data Reader | `2a2b9908-6ea1-4ae2-8e65-a410df84e7d1` | `storageAccountId` |

Note: `AzureWebJobsStorage` uses a connection string — identity-based host storage does not work reliably. The 7 RBAC roles above cover all application-level operations via `DefaultAzureCredential`.

---

### Event Grid Subscriptions (created post-deployment via `deploy.ps1`, NOT Bicep)

Event Grid subscriptions are created by `deploy.ps1` after code deployment using `az eventgrid event-subscription create`. This avoids the race condition where the blob extension key is not available during Bicep deployment (the Function App must be started first).

| Subscription | Event Type | Container Filter | Endpoint |
|-------------|------------|-----------------|----------|
| url-input-sub | `Microsoft.Storage.BlobCreated` | `/blobServices/default/containers/url-input` | UrlToMarkdown webhook |
| markdown-output-sub | `Microsoft.Storage.BlobCreated` | `/blobServices/default/containers/markdown-output` | MarkdownToSearchIndex webhook |

## Relationships

```
main.bicep (Bicep deployment)
  ├─→ storage.bicep ──────────→ outputs: storageAccountId, storageAccountName
  ├─→ appinsights.bicep ──────→ outputs: appInsightsConnectionString
  ├─→ search.bicep ───────────→ outputs: searchServiceId, searchEndpoint, searchPrincipalId
  ├─→ foundry.bicep ──────────→ outputs: openAiId, openAiEndpoint
  ├─→ functionapp.bicep ──────→ inputs: storage + appinsights + search + openai outputs
  │                             outputs: functionAppPrincipalId, functionAppName
  └─→ rbac.bicep ─────────────→ inputs: all principalIds + all resourceIds

deploy.ps1 (post-deployment)
  └─→ az eventgrid ───────────→ creates subscriptions using blob extension key from running Function App
```

---

## azd Deploy Artifacts (added 2026-03-27)

### azure.yaml — azd service descriptor

Maps the Function App project to the deployed Azure resource. Used by `azd deploy` to package and deploy code.

| Key | Value | Description |
|-----|-------|-------------|
| `name` | `agentic-retrieval-web-crawler` | Project name |
| `infra.provider` | `bicep` | IaC provider |
| `infra.path` | `deploy/infra` | Path to Bicep modules (non-standard, not `infra/`) |
| `infra.module` | `main` | Main Bicep file name |
| `services.api.project` | `.` | Repo root (where function_app.py lives) |
| `services.api.language` | `python` | Enables remote build with pip |
| `services.api.host` | `function` | Azure Functions host (enables .funcignore) |
| `services.api.resourceName` | `${SERVICE_API_RESOURCE_NAME}` | Set dynamically by deploy.ps1 |

### .funcignore — deploy package exclusions

Controls which files are included in the deployment zip. azd and func both respect this file.

**Excluded** (not packaged): `__azurite*`, `__blobstorage__/`, `__pycache__/`, `deploy/`, `docs/`, `specs/`, `.specify/`, `.git/`, `.github/`, `.vscode/`, `README.md`, `LICENSE`, `.azure/`, `azure.yaml`, `local.settings.json`, `local.settings.sample.json`, `.venv/`, `.venv311/`

**Included** (packaged): `function_app.py`, `host.json`, `requirements.txt`, `managers/`, `models/`, `prompts/`, `services/`

### azd environment variables (set by deploy.ps1)

| Variable | Source | Description |
|----------|--------|-------------|
| `AZURE_RESOURCE_GROUP` | deploy.ps1 `-ResourceGroup` param | Target resource group |
| `AZURE_LOCATION` | deploy.ps1 `-Location` param | Azure region |
| `SERVICE_API_RESOURCE_NAME` | Bicep output `functionAppName` | Dynamic function app name (e.g., `func-webcrawler-7x2a`) |
