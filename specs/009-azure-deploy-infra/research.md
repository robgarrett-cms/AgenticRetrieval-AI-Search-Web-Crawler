# Research: Azure Deployment — Infrastructure, Identity & Code

**Feature**: 009-azure-deploy-infra
**Date**: 2026-03-25 (infrastructure), 2026-03-27 (azd deploy migration)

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
| `hostingPlanSku` | string | `FC1` | Hosting plan SKU: `FC1` (Flex Consumption), `Y1` (Consumption), `EP1` (Elastic Premium) |

Note: For GCC High only (not GCC), override cloud via `-CloudName AzureUSGovernment` in deploy.ps1.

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

---

## R9: Code deployment — azd deploy replaces func publish

**Decision**: Replace `func azure functionapp publish --build remote --python` with `azd deploy --service api --no-prompt`.

**Rationale**: Azure Functions Core Tools v4.8.0 (the latest npm release as of 2026-03-27) has a known bug that causes `System.ArgumentException: Destination is too short` during the zip/publish step. This is a .NET runtime error in the Core Tools binary — not fixable by upgrading (4.8.0 IS the latest). `azd deploy` uses a different code path (Azure CLI REST API for zip deployment) that avoids this bug. It also handles `.funcignore` natively, supports remote build for Python on Linux, and is the officially recommended deployment path for Azure Functions.

**How azd deploy works for Flex Consumption (FC1)**:
1. azd reads `azure.yaml` to find the service definition (project path, language, host type)
2. azd packages the project directory, respecting `.funcignore` exclusions
3. azd uploads the zip to the Function App's deployment package blob container (`deploymentpackage`)
4. The Function App runtime detects the new package and runs `pip install -r requirements.txt` (remote build)
5. Functions are loaded from the deployed package

**Verified**: azd 1.23.8 installed locally. Supports `resourceName` env variable, `--service` flag, `--no-prompt` flag, and `.funcignore`.

**Alternatives considered**:
- **az functionapp deployment source config-zip**: Lower-level, requires manual zip creation and .funcignore handling. No path toward full azd adoption.
- **Upgrade func Core Tools**: v4.8.0 IS the latest. The bug is in the .NET runtime layer.
- **Full azd up**: Would replace entire deploy.ps1. But deploy.ps1 does complex post-deploy work (Event Grid subscriptions, system key retrieval, warm-up) that azd hooks can't replicate. Out of scope.

## R10: azure.yaml schema for this project

**Decision**: Use this `azure.yaml`:

```yaml
name: agentic-retrieval-web-crawler
metadata:
  template: agentic-retrieval-web-crawler@0.0.1
infra:
  provider: bicep
  path: deploy/infra
  module: main
services:
  api:
    project: .
    language: python
    host: function
    resourceName: ${SERVICE_API_RESOURCE_NAME}
```

**Key design decisions**:
- `infra.path: deploy/infra` — points to existing Bicep location (not the azd-conventional `infra/`)
- `services.api.project: .` — repo root IS the function app (function_app.py is at root)
- `services.api.host: function` — enables .funcignore support and remote build
- `services.api.resourceName: ${SERVICE_API_RESOURCE_NAME}` — set dynamically by deploy.ps1 so azd knows which function app to deploy to without managing its own provisioning

## R11: .funcignore package exclusions

**Decision**: Create `.funcignore` at repo root excluding dev artifacts, docs, specs, IaC, and IDE files. Only packages runtime files: `function_app.py`, `host.json`, `requirements.txt`, `managers/`, `models/`, `prompts/`, `services/`.

**Note**: `pytest==9.0.2` is in `requirements.txt` and will still be installed during remote build (~5MB waste). Splitting to `requirements-dev.txt` is a follow-up improvement.

## R12: .azure/ directory in .gitignore

**Decision**: Add `.azure/` to `.gitignore`. `azd env new` creates `.azure/` with local env config that should not be committed.

## R13: Flex Consumption + Y1 + EP1 compatibility

**Decision**: azd deploy works with all three hosting plan SKUs without SKU-specific config.
- **FC1**: Deploys to `deploymentpackage` blob container. Remote build on platform.
- **Y1/EP1**: Standard zip deployment with remote build.
