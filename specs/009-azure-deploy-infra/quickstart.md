# Quickstart: Azure Deployment — Infrastructure, Identity & Code

**Feature**: 009-azure-deploy-infra
**Date**: 2026-03-25

## Prerequisites

- Azure CLI installed and logged in (`az login`)
- Bicep CLI (bundled with Azure CLI >= 2.20)
- Azure Functions Core Tools v4 (`func`) — optional, for local development only
- Azure Developer CLI (`azd`) — optional, for future `azd up` adoption
- Owner or User Access Administrator role on the target subscription
- Event Grid resource provider registered (`az provider register --namespace Microsoft.EventGrid`)
- **For Azure GCC**: GCC runs on commercial Azure infrastructure — same endpoints as commercial (`.azure.com`, `.core.windows.net`). No special cloud configuration needed.

## Supported Regions

- **Commercial + GCC**: `eastus2`, `westus2`, `eastus` (GCC is a compliance boundary on commercial infrastructure — same regions)
- Before deploying, verify model availability: `az cognitiveservices account list-models --location <region> --kind OpenAI`
- Flex Consumption plan may not be available in all regions — use `-HostingPlanSku Y1` for Consumption fallback

## Deploy (One Command)

```powershell
# From the repository root:
.\deploy\deploy.ps1 -ResourceGroup "rg-webcrawler" -Location "eastus2"
```

This single script:
1. Creates the resource group (if needed)
2. Registers Event Grid resource provider
4. Deploys all Bicep infrastructure (storage, AI Search, Azure OpenAI, Function App, App Insights)
5. Enables SAMI on Function App, AI Search, Azure OpenAI
6. Creates 7 RBAC role assignments
7. Configures all 20+ application settings (including GCC-specific endpoints/scopes)
8. Deploys the Function App code via zip deploy (`az functionapp deployment source config-zip`) with remote build
9. Creates Event Grid subscriptions for blob triggers (post-deploy, after Function App is running)

### Custom Parameters

```powershell
# Commercial Azure
.\deploy\deploy.ps1 `
    -ResourceGroup "rg-my-project" `
    -Location "westus2" `
    -ProjectName "myproject" `
    -SearchSku "standard" `
    -GptCapacity 120

# Azure GCC (same as commercial — GCC runs on commercial infrastructure)
.\deploy\deploy.ps1 `
    -ResourceGroup "rg-my-project" `
    -Location "usgovvirginia" `
    -ProjectName "myproject"
```

## Verify Deployment

### Step 1: Check all resources exist

```powershell
az resource list --resource-group rg-webcrawler --output table
```

### Step 2: Verify SAMI is enabled

```powershell
az functionapp identity show --name func-webcrawler --resource-group rg-webcrawler
az search service show --name srch-webcrawler --resource-group rg-webcrawler --query identity
```

### Step 3: Verify RBAC assignments

```powershell
az role assignment list --resource-group rg-webcrawler --output table
```

> **Cosmos DB data-plane note**: Standard Azure RBAC roles do **not** grant access to Cosmos data. The `deploy.ps1` script invokes `scripts/assign-roles.ps1` automatically to assign the **Cosmos DB Built-in Data Contributor** (data-plane) and the **Search Service Contributor** + **Search Index Data Contributor** roles to the signed-in user. To re-run this step manually (e.g., for a different developer):
>
> ```powershell
> .\scripts\assign-roles.ps1 -ResourceGroup rg-webcrawler
> ```
>
> The script is idempotent — it skips role assignments that already exist.

### Step 4: Verify Function App functions

```powershell
az functionapp function list --name func-webcrawler --resource-group rg-webcrawler --output table
```

Should show: UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery, ScheduledIngestion, Ping, WarmUp

### Step 5: Test SearchQuery endpoint

```powershell
$funcUrl = az functionapp function show --name func-webcrawler --resource-group rg-webcrawler --function-name SearchQuery --query invokeUrlTemplate -o tsv
$key = az functionapp keys list --name func-webcrawler --resource-group rg-webcrawler --query functionKeys.default -o tsv
curl -X POST "$funcUrl`?code=$key" -H "Content-Type: application/json" -d '{"question": "test"}'
```

### Step 6: Test end-to-end pipeline

Upload a `.txt` file to the `url-input` container:

```powershell
echo "https://example.com" | az storage blob upload --account-name stwebcrawler --container-name url-input --name test-urls.txt --data @- --auth-mode login
```

Watch for blobs appearing in `markdown-output` container, then query.

## Teardown (Full Purge)

```powershell
.\deploy\teardown.ps1 -ResourceGroup "rg-webcrawler"
```

This script:
1. Deletes the entire resource group (cascading to all resources + RBAC assignments)
2. Purges the soft-deleted Azure OpenAI (Cognitive Services) resource
3. Waits for deletion to complete
4. Verifies the resource group no longer exists

### What Gets Purged

| Item | How |
|------|-----|
| All Azure resources | Resource group deletion (cascading) |
| All RBAC role assignments | Automatically deleted when scope (resource) is deleted |
| Event Grid system topic | Deleted with the Storage Account |
| Soft-deleted Azure OpenAI | Explicit `az cognitiveservices account purge` |
| Resource locks (if any) | Must be removed first before RG can be deleted |

### Manual Cleanup (if teardown fails)

```powershell
# Force delete resource group
az group delete --name rg-webcrawler --yes --force-deletion-types Microsoft.CognitiveServices/accounts

# Purge soft-deleted OpenAI manually
az cognitiveservices account purge --name oai-webcrawler --resource-group rg-webcrawler --location eastus2

# List any orphaned soft-deleted resources
az cognitiveservices account list-deleted --query "[?name=='oai-webcrawler']"
```
