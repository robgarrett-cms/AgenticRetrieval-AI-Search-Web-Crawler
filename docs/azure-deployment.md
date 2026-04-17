---
title: Azure Deployment Guide
description: One-command deployment guide for the AgenticRetrieval-AI-Search-Web-Crawler solution to Azure
authors: Kidambi, TJ
ms.date: 2026-04-14
ms.topic: how-to
keywords:
  - azure deployment
  - bicep
  - azure functions
  - infrastructure as code
---

# Deployment Guide — AgenticRetrieval AI Search Web Crawler

This guide walks through deploying the solution from scratch on a Windows machine.
It assumes moderate experience running command line tools as well as
limited experience with GitHub or Azure and covers every prerequisite,
permission, and capacity check to run **before** deploying.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Clone the Repository](#2-clone-the-repository)
3. [Run the Pre-Flight Check](#3-run-the-pre-flight-check)
4. [Run the Deployment](#4-run-the-deployment)
5. [Verify the Deployment](#5-verify-the-deployment)
6. [Testing After Deployment](#6-testing-after-deployment)
7. [Troubleshooting / Common Failures](#7-troubleshooting--common-failures)
8. [Clear Data (Without Destroying Infrastructure)](#8-clear-data-without-destroying-infrastructure)
9. [Tear Down](#9-tear-down)
10. [Infrastructure Files](#10-infrastructure-files)

---

## 1. Prerequisites

### 1.1 Local tools

| Tool | Version | Install |
|------|---------|---------|
| **Git** | any recent | <https://git-scm.com/download/win> |
| **Azure CLI** (`az`) | **2.60+** | <https://learn.microsoft.com/cli/azure/install-azure-cli-windows> |
| **Bicep CLI** | 0.30+ (ships with `az`) | `az bicep upgrade` |
| **PowerShell** | **5.1+** (built into Windows) | Pre-installed on Windows 10/11/Server 2016+ |

> PowerShell 7 also works but is not required.

After installing Azure CLI, **close and reopen** PowerShell so `az` is on the PATH.

#### Disable Azure CLI auto-upgrade (recommended)

Auto-upgrade can pop up an MSI installer mid-deployment and block the script:

```powershell
az config set auto-upgrade.enable=no
az config set auto-upgrade.prompt=no
```

#### Tools NOT needed

The deploy script handles everything via `az` CLI. You do **not** need Azure Functions
Core Tools, Azure Developer CLI (`azd`), Node.js, npm, or a local Python install.

### 1.2 Azure subscription & permissions

The deploying account needs the ability to create resource groups, deploy ARM/Bicep
resources, create RBAC role assignments, and register resource providers.

**Simplest approach:** Assign the built-in **Owner** role on the subscription.
Owner = Contributor + User Access Administrator, which covers all deployment needs.

If the organization uses a more restrictive model, have an admin assign:
- **Contributor** at subscription scope
- **User Access Administrator** at subscription scope (or scoped to the new RG after creation)

> The `pre-flight.ps1` script (Section 3) checks all 54 required actions against your
> assigned roles and reports exactly which permissions are missing.

### 1.3 What the deployment creates

| Resource | Azure Type | Default SKU |
|---|---|---|
| Resource Group | `Microsoft.Resources/resourceGroups` | — |
| Storage Account | `Microsoft.Storage/storageAccounts` | Standard_LRS |
| Application Insights + Log Analytics | `Microsoft.Insights` / `Microsoft.OperationalInsights` | — |
| Azure AI Search | `Microsoft.Search/searchServices` | **Standard** |
| Azure AI Services (OpenAI) | `Microsoft.CognitiveServices/accounts` | S0 |
| Cosmos DB | `Microsoft.DocumentDB/databaseAccounts` | Serverless |
| Function App + App Service Plan | `Microsoft.Web/sites` | **Flex Consumption (FC1)** |
| RBAC Role Assignments (8) | `Microsoft.Authorization/roleAssignments` | — |
| Event Grid System Topic + Subscription | `Microsoft.EventGrid` | — |

---

## 2. Clone the Repository

```powershell
cd C:\Projects   # or any preferred location
git clone https://github.com/KidambiOrg/AgenticRetrieval-AI-Search-Web-Crawler.git
cd AgenticRetrieval-AI-Search-Web-Crawler
```

> If the repository is private, a GitHub account with access is required.

---

## 3. Run the Pre-Flight Check

The `deploy/pre-flight.ps1` script performs a comprehensive set of checks **before** you
deploy. Run it first to catch issues early — it never creates or modifies any production
resources.

```powershell
cd deploy
.\pre-flight.ps1 -Location centralus
```

### What the script checks (10 steps)

| Step | Check | Details |
|------|-------|---------|
| 1/10 | **Tool prerequisites** | Azure CLI version, Bicep CLI, PowerShell version, repo file structure |
| 2/10 | **Azure login & account** | Active login, subscription state, spending limit, ReadOnly locks |
| 3/10 | **Deployer permissions** | Resolves all assigned RBAC roles and checks 54 required actions |
| 4/10 | **Azure Policy** | Detects enforced policies that could block resource creation (location, resource type, tag, network restrictions) |
| 5/10 | **Resource providers** | Verifies 8 required providers are registered |
| 6/10 | **AI Search capacity** | Quota check + live capacity probe that detects region infrastructure exhaustion |
| 7/10 | **AI Services / Foundry** | Model availability (text-embedding-3-large, gpt-4.1), SKU, and TPM quota |
| 8/10 | **Function App hosting** | Flex Consumption (FC1) region availability |
| 9/10 | **Cosmos DB** | Region availability and existing serverless account count |
| 10/10 | **Storage** | Provider registration (name conflicts are unlikely with auto-generated names) |

### Pre-flight parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `-Location` | *(required)* | Target Azure region (e.g., `northcentralus`, `southcentralus`) |
| `-SearchSku` | `standard` | AI Search SKU to check |
| `-HostingPlanSku` | `FC1` | Function App plan: `FC1`, `Y1`, or `EP1` |
| `-EmbeddingSkuName` | `GlobalStandard` | Embedding deployment SKU |
| `-GptSkuName` | `GlobalStandard` | GPT deployment SKU |
| `-AutoFix` | off | Attempts to auto-remediate failures (install tools, register providers, assign roles, create policy exemptions) |

### Reading the results

The script ends with a summary:

```
  Total checks : 32
  Passed       : 32
  Warnings     : 0
  Failed       : 0

  Result: READY TO DEPLOY
```

- **READY TO DEPLOY** — proceed to Section 4.
- **READY WITH WARNINGS** — review the listed warnings; deployment will likely succeed.
- **NOT READY** — resolve the listed failures before deploying. Try a different region
  if capacity checks fail.

> **Tip:** Good candidate regions: **centralus**, **westus2**, **westus3**,
> **southcentralus**.  Run the script against several regions to find one with full
> capacity.

---

## 4. Run the Deployment

Navigate to the deploy folder and run:

```powershell
cd C:\Projects\AgenticRetrieval-AI-Search-Web-Crawler\deploy

.\deploy.ps1 -ResourceGroup "my-webcrawler-rg" -Location "centralus"
```

### What the script does (6 steps)

| Step | Action | Duration |
|---|---|---|
| 1/6 | Creates the resource group | ~10 sec |
| 2/6 | Registers the EventGrid provider | ~5 sec |
| 3/6 | Deploys Bicep infrastructure (storage, search, OpenAI, CosmosDB, function app, RBAC) | 5–10 min |
| 4/6 | Zip-deploys Python code to the Function App (remote build) | 3–5 min |
| 5/6 | Waits for functions to load and retrieves system keys | ~30 sec |
| 6/6 | Creates Event Grid system topic and blob subscription | ~1 min |

**Total: ~12–18 minutes** depending on region and Azure load.

### Deploy script parameters (full reference)

| Parameter | Required | Default | Description |
| --------- | -------- | ------- | ----------- |
| `-ResourceGroup` | Yes | — | Azure resource group name (created if not exists) |
| `-Location` | Yes | — | Azure region (e.g., `centralus`, `eastus2`) |
| `-ProjectName` | No | `webcrawler` | Base name for all resources |
| `-SearchSku` | No | `standard` | AI Search SKU (`basic`, `standard`, `standard2`) |
| `-OpenAiSku` | No | `S0` | Azure OpenAI SKU |
| `-EmbeddingCapacity` | No | `50` | Embedding model TPM capacity |
| `-GptCapacity` | No | `50` | GPT model TPM capacity |
| `-HostingPlanSku` | No | `FC1` | Function App plan: `FC1` (Flex Consumption), `Y1` (Consumption), `EP1` (Elastic Premium) |
| `-EmbeddingSkuName` | No | `GlobalStandard` | Embedding deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-GptSkuName` | No | `GlobalStandard` | GPT deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-Suffix` | No | auto-generated | 4-char suffix for resource names (pass to redeploy to same resources) |
| `-WhatIf` | No | — | Validate only — no changes made |

> **`INGESTION_SCHEDULE`**: After deployment, configure the `INGESTION_SCHEDULE` app setting on the Function App to control the automatic re-crawl cadence. Default is `0 0 */6 * * *` (every 6 hours). Format: 6-field NCRONTAB `{second} {minute} {hour} {day} {month} {day-of-week}`. Update via Azure Portal → Function App → Configuration, or use `az functionapp config appsettings set`.

### Dry run (What-If)

Validate the deployment without making changes:

```powershell
.\deploy.ps1 -ResourceGroup "my-webcrawler-rg" -Location centralus -WhatIf
```

### Redeploying to the same resources

The script prints a suffix on first run (e.g., `fs5i`).  To redeploy:

```powershell
.\deploy.ps1 -ResourceGroup "my-webcrawler-rg" -Location "centralus" -Suffix "fs5i"
```

The suffix ensures resource names stay consistent across redeployments.

---

## 5. Verify the Deployment

After the script completes successfully, it prints the endpoints:

```
  Function App : https://func-webcrawler-XXXX.azurewebsites.net
  DomainCrawl  : POST https://func-webcrawler-XXXX.azurewebsites.net/api/crawl
  SearchQuery  : POST https://func-webcrawler-XXXX.azurewebsites.net/api/search
```

### Verify resources in the portal

Navigate to the Azure Portal → Resource Groups → the resource group.
There should be approximately 10 resources:

- Storage account (`stwebcrawlerXXXX`)
- AI Search service (`srch-webcrawler-XXXX`)
- AI Services account (`oai-webcrawler-XXXX`)
- Cosmos DB account (`cosmos-webcrawler-XXXX`)
- Function App (`func-webcrawler-XXXX`)
- App Service Plan (`asp-webcrawler-XXXX`)
- Application Insights (`appi-webcrawler-XXXX`)
- Log Analytics workspace (`log-webcrawler-XXXX`)
- Event Grid System Topic (`evgt-webcrawler`)

### Verify via CLI

```powershell
az resource list --resource-group "my-webcrawler-rg" --query "[].{name:name, type:type}" -o table
```

---

## 6. Testing After Deployment

### Trigger a domain crawl (PowerShell)

```powershell
# Replace XXXX with the deployment suffix
$baseUrl = "https://func-webcrawler-XXXX.azurewebsites.net"

# Trigger a small crawl
Invoke-RestMethod -Uri "$baseUrl/api/crawl" -Method POST -ContentType "application/json" `
    -Body '{"domains": ["https://example.com"], "max_depth": 1, "max_urls": 5}'
```

### Trigger a domain crawl (bash / curl)

```bash
FUNC_URL=https://<function-app-name>.azurewebsites.net
FUNC_KEY=$(az functionapp keys list --name <function-app-name> --resource-group <rg-name> --query "functionKeys.default" -o tsv)

curl -X POST "${FUNC_URL}/api/crawl?code=${FUNC_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"domains": ["https://example.com"], "max_depth": 2}'
```

### Query the search index

```bash
curl -X POST "${FUNC_URL}/api/search?code=${FUNC_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"question": "What does this content cover?"}'
```

---

## 7. Troubleshooting / Common Failures

### "Region 'X' is currently out of resources" (AI Search)

**Cause:** AI Search Standard SKU capacity exhausted in the region.
**Fix:** Pick a different region.  Run `pre-flight.ps1` against other regions until
one shows READY TO DEPLOY.

### "High demand in region for zonal redundant accounts" (Cosmos DB)

**Cause:** Despite asking for non-zone-redundant, some regions block creation entirely
when zone-redundant capacity is full.
**Fix:** Switch to a different region (centralus and westus2 are reliable).

### Model not available in region

```text
SpecialFeatureOrQuotaIdRequired: The current subscription does not have access to this model
```

**Fix:** Try a different region or SKU.  Check model availability:

```powershell
az cognitiveservices model list --location <region> -o tsv 2>&1 | Select-String "embedding"
```

Supported SKU names: `GlobalStandard`, `DataZoneStandard`, `Standard`.  Use the
`-EmbeddingSkuName` and `-GptSkuName` parameters to override.

### Azure CLI pops up an MSI installer during deployment

**Cause:** Auto-upgrade is enabled.  The MSI installer puts a file lock that blocks
all `az` commands until it finishes.
**Fix:** Run these before deploying:

```powershell
az config set auto-upgrade.enable=no
az config set auto-upgrade.prompt=no
```

### "Invalid resource group location" error

**Cause:** The resource group already exists in a different region.
**Fix:** Either delete the existing resource group or use a new name.

```powershell
# Check existing RG location
az group show --name "my-webcrawler-rg" --query location -o tsv
```

### Soft-deleted OpenAI resource name conflict

**Cause:** A previous deployment created an OpenAI resource with the same name, then
was deleted.  Azure keeps a soft-delete record for 48 hours.
**Fix:** Either purge the soft-deleted resource or use a different suffix:

```powershell
# List soft-deleted Cognitive Services resources
az cognitiveservices account list-deleted -o table

# Purge a specific one
az cognitiveservices account purge --name "oai-webcrawler-XXXX" --location "eastus2" --resource-group "old-rg-name"
```

### Zip deploy fails (code deployment, Step 4)

**Cause:** The Function App may not be fully ready after initial provisioning.
**Fix:** The script retries up to 3 times.  If all attempts fail, re-run the deploy
with the same `-Suffix` to skip infrastructure and retry code deployment.

Alternatively, retry manually:

```powershell
func azure functionapp publish <function-app-name>
```

### "Waiting for functions to load" times out (Step 5)

**Cause:** Cold start on Flex Consumption can take a while; remote build may still be
finalizing.
**Fix:** Wait a minute and check manually:

```powershell
az functionapp function list --name "func-webcrawler-XXXX" --resource-group "my-webcrawler-rg" -o table
```

### Event Grid subscription fails

If the `blobs_extension` system key is not available after deployment:

1. Wait 2–3 minutes for functions to fully load
2. Re-run `.\deploy.ps1` with the same `-Suffix` — it will skip existing resources and retry the Event Grid step

---

## 8. Clear Data (Without Destroying Infrastructure)

To delete all crawl data **without destroying infrastructure** (blobs, queues, search
index, knowledge base, and Cosmos DB pipeline logs), use the `clear-data.ps1` script:

```powershell
cd scripts
.\clear-data.ps1 -ResourceGroup <rg-name>
```

Skip the confirmation prompt:

```powershell
.\clear-data.ps1 -ResourceGroup <rg-name> -SkipConfirm
```

### What gets cleared

| Data | Location | Action |
|------|----------|--------|
| Markdown blobs | Storage Account → `markdown-output` container | All blobs deleted |
| Queue messages | Storage Account → `url-processing` queue + poison queue | All messages cleared |
| Search index | Azure AI Search → `web-content-index` | Index deleted |
| Knowledge source | Azure AI Search → `web-content-source` | Deleted |
| Knowledge base | Azure AI Search → `web-content-kb` | Deleted |
| Pipeline logs | Cosmos DB → `ingestion-logs` + `query-logs` containers | All documents deleted (if Cosmos DB is provisioned) |

> **Note:** The search index, knowledge source, and knowledge base are automatically
> re-created on the next crawl run by `ensure_search_resources()` at function startup.

### When to use

- **Before a fresh re-crawl** — clear stale data from a previous domain configuration
- **After changing `CRAWL_DOMAINS`** — remove content from previously crawled domains
- **Debugging** — start from a clean slate without redeploying infrastructure
- **Before teardown** — optional; `teardown.ps1` deletes the entire resource group anyway

### Full reset (clear + redeploy)

To wipe all data and redeploy fresh code:

```powershell
# Clear data (keep infrastructure)
cd scripts
.\clear-data.ps1 -ResourceGroup <rg-name> -SkipConfirm

# Redeploy code
cd ..\deploy
.\deploy.ps1 -ResourceGroup <rg-name> -Location <region> -Suffix <suffix>
```

---

## 9. Tear Down

When finished, delete the resource group to remove all resources and stop billing:

```powershell
az group delete --name "my-webcrawler-rg" --yes --no-wait
```

The `teardown.ps1` script also handles ordered resource deletion and soft-delete purging:

```powershell
cd deploy
.\teardown.ps1 -ResourceGroup "my-webcrawler-rg"
```

The teardown script:

1. Discovers all resources in the resource group
2. Deletes each resource individually (in dependency order)
3. Deletes the resource group
4. Purges any soft-deleted Cognitive Services accounts (Azure OpenAI / AI Foundry)

### Purge soft-deleted resources manually

Check for soft-deleted resources that may block redeployment with the same names:

```powershell
# Purge soft-deleted Cognitive Services
az cognitiveservices account list-deleted -o table
# If any exist from this deployment:
az cognitiveservices account purge --name "oai-webcrawler-XXXX" --location "centralus" --resource-group "my-webcrawler-rg"
```

---

## 10. Infrastructure Files

```text
deploy/
├── pre-flight.ps1                # Pre-deployment checks (capacity, permissions, policy)
├── deploy.ps1                    # One-command deploy script
├── teardown.ps1                  # One-command teardown script
└── infra/
    ├── main.bicep                # Orchestrator — wires all modules
    ├── main.bicepparam           # Parameter file (optional)
    └── modules/
        ├── storage.bicep         # Storage account + containers + queue
        ├── appinsights.bicep     # Application Insights + Log Analytics
        ├── search.bicep          # Azure AI Search
        ├── foundry.bicep         # Azure OpenAI / AI Services + model deployments
        ├── functionapp.bicep     # Function App + App Service Plan + app settings
        └── rbac.bicep            # Managed Identity role assignments
```
