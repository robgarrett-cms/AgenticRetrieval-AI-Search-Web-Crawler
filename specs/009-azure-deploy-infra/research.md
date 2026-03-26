# Research: Azure Deployment — Infrastructure, Identity & Code

**Feature**: 009-azure-deploy-infra
**Date**: 2026-03-25

## R1: IaC tooling choice — Bicep vs Terraform vs azd

**Decision**: Use **Bicep** with modular structure (`main.bicep` + `modules/`).

**Rationale**: Bicep is the native ARM DSL — zero extra dependencies beyond Azure CLI. Direct 1:1 mapping with Azure resource types. No state file management (unlike Terraform). The project is Azure-only, so cross-cloud portability is not needed. `azd` is a higher-level abstraction that would add complexity without value for this use case (we need fine-grained control over RBAC and Event Grid subscriptions).

**Alternatives considered**:
- **Terraform**: Requires separate state backend (Storage Account), `terraform` CLI installation, and HCL syntax learning. Overkill for an Azure-only project.
- **Azure Developer CLI (azd)**: Higher-level, opinionated. Abstracts away RBAC and Event Grid details we need explicit control over. Would require `azure.yaml` configuration that doesn't map well to our module structure.
- **ARM Templates**: Raw JSON — verbose and hard to maintain. Bicep transpiles to ARM but is human-readable.

## R2: Function App hosting plan — Flex Consumption

**Decision**: Use **Flex Consumption** plan for the Function App.

**Rationale**: Flex Consumption provides true serverless scaling (0 to 100 instances), per-execution billing, and supports Python 3.11 on Linux. It's the recommended plan for event-driven workloads with bursty traffic patterns (URL batch processing can spike to 100+ concurrent functions).

**Bicep resource type**: `Microsoft.Web/sites` with `kind: 'functionapp,linux'` and a `Microsoft.Web/serverfarms` with `sku.name: 'FC1'`.

## R3: AzureWebJobsStorage — connection string (NOT identity-based)

**Decision**: Use the traditional `AzureWebJobsStorage` **connection string** for the Function App host storage.

**Rationale**: Identity-based host storage (`AzureWebJobsStorage__accountName`) has significant limitations: it does not work in sovereign clouds or with custom DNS, requires three additional broad RBAC roles (Storage Blob Data Owner + Storage Queue Data Contributor + Storage Account Contributor), and on Linux Consumption/Flex requires external deployment packages. The user confirmed it does not work in their environment.

**What uses managed identity instead**: All **application-level** service-to-service auth uses `DefaultAzureCredential` (SAMI) — Azure OpenAI calls, AI Search queries/indexing, blob data reads/writes in app code, and queue message sends. Only the Functions **host runtime** internal storage (lease blobs, function keys, trigger bookkeeping) uses the connection string.

**Trade-off**: One connection string in app settings (`AzureWebJobsStorage`) containing the storage account key. This is auto-managed by Azure when deploying via Bicep/CLI and is stored encrypted in the Function App's configuration. It is NOT committed to source control.

## R4: Event Grid subscriptions — Bicep vs post-deployment CLI

**Decision**: Use **Bicep** `Microsoft.EventGrid/systemTopics` and `Microsoft.EventGrid/systemTopics/eventSubscriptions` resources.

**Rationale**: Declaring Event Grid subscriptions in Bicep makes them idempotent and part of the infrastructure deployment. The system topic is created on the Storage Account, and each subscription filters by container prefix (`/blobServices/default/containers/url-input` and `/blobServices/default/containers/markdown-output`).

**Key detail**: The subscription endpoint is the Function App's blob extension webhook URL: `https://{functionAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.{FunctionName}&code={blobExtensionKey}`. The blob extension key is not available at Bicep deployment time (generated after the Function App starts). Strategy: create Event Grid subscriptions in `deploy.ps1` **after** code deployment using `az eventgrid event-subscription create` with the key obtained via `az functionapp keys list`. This ensures the Function App is running and the key exists.

**Alternative considered**: Declare Event Grid in Bicep using `listKeys()`. Rejected — the blob extension key may not be available if the Function App hasn't started yet (race condition on first deployment). Post-deployment CLI is more reliable.

## R5: Azure OpenAI model deployments in Bicep

**Decision**: Use `Microsoft.CognitiveServices/accounts/deployments` Bicep resource for each model.

**Rationale**: Model deployments (text-embedding-3-large, gpt-4.1) can be declared in Bicep. Each deployment specifies the model name, version, and capacity (TPM). This ensures the models are provisioned as part of infrastructure and can be torn down cleanly.

**Key parameters**:
- `text-embedding-3-large`: `model.name = 'text-embedding-3-large'`, `model.version = '1'`, `sku.capacity = 120` (120K TPM)
- `gpt-4.1`: `model.name = 'gpt-4.1'`, `model.version = '2025-04-14'`, `sku.capacity = 80` (80K TPM)

## R6: Teardown — soft-delete and purge

**Decision**: Teardown script deletes the resource group then purges soft-deleted resources.

**Rationale**: Azure OpenAI (Cognitive Services) has 48-hour soft-delete retention by default. Deleting the resource group marks the resource as "soft-deleted" but doesn't purge it — the resource name remains reserved. The teardown script must explicitly purge via `az cognitiveservices account purge`. Similarly, if AI Search has soft-delete enabled, it must be purged.

**Steps**:
1. Delete resource group (cascades to all contained resources + RBAC assignments scoped to those resources)
2. Purge soft-deleted Cognitive Services account
3. Verify resource group no longer exists

## R7: Bicep parameter design

**Decision**: Use a `.bicepparam` file with environment-specific overrides and sensible defaults.

**Parameters**:
| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `location` | string | `resourceGroup().location` | Azure region |
| `projectName` | string | `webcrawler` | Base name for all resources (used in naming convention) |
| `searchSku` | string | `basic` | AI Search SKU (basic, standard, etc.) |
| `openAiSku` | string | `S0` | Azure OpenAI SKU |
| `embeddingModelCapacity` | int | `120` | TPM for embedding model |
| `gptModelCapacity` | int | `80` | TPM for GPT model |
| `embeddingDeploymentName` | string | `text-embedding-3-large` | Embedding deployment name |
| `gptDeploymentName` | string | `gpt-4.1` | GPT deployment name |
| `cloudName` | string | `AzureCloud` | Azure CLI cloud (`AzureCloud` or `AzureUSGovernment`) |
| `hostingPlanSku` | string | `FC1` | Hosting plan SKU: `FC1` (Flex Consumption), `Y1` (Consumption), `EP1` (Elastic Premium) — Flex Consumption may not be available in GCC |

## R8: Naming convention

**Decision**: Use a consistent naming prefix derived from `projectName` parameter.

**GCC/Sovereign Cloud Rule**: All Bicep modules MUST use the `environment()` function for cloud-specific DNS suffixes. Never hardcode `.windows.net`, `.azure.com`, or `.core.windows.net`. Example: `'https://${storageAccountName}.blob.${environment().suffixes.storage}'`. For resource endpoints, prefer ARM property references (e.g., `storageAccount.properties.primaryEndpoints.blob`, `searchService.properties.endpoint`, `cognitiveServicesAccount.properties.endpoint`).

| Resource Type | Pattern | Example |
|--------------|---------|---------|
| Resource Group | `rg-{projectName}` | `rg-webcrawler` |
| Storage Account | `st{projectName}{uniqueSuffix}` | `stwebcrawler7x2a` (suffix = `uniqueString(resourceGroup().id)` truncated to 4 chars for global uniqueness, 3–24 chars total, lowercase alphanumeric only) |
| Function App | `func-{projectName}` | `func-webcrawler` |
| App Service Plan | `asp-{projectName}` | `asp-webcrawler` |
| AI Search | `srch-{projectName}` | `srch-webcrawler` |
| Azure OpenAI | `oai-{projectName}` | `oai-webcrawler` |
| Application Insights | `appi-{projectName}` | `appi-webcrawler` |
| Log Analytics | `log-{projectName}` | `log-webcrawler` |
