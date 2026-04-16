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

1. [Prerequisites — Tools to Install](#1-prerequisites--tools-to-install)
2. [Azure Subscription & Permissions](#2-azure-subscription--permissions)
3. [Clone the Repository](#3-clone-the-repository)
4. [Authenticate to Azure](#4-authenticate-to-azure)
5. [Choose a Region & Check Capacity](#5-choose-a-region--check-capacity)
6. [Run the Deployment](#6-run-the-deployment)
7. [Verify the Deployment](#7-verify-the-deployment)
8. [Testing After Deployment](#8-testing-after-deployment)
9. [Troubleshooting / Common Failures](#9-troubleshooting--common-failures)
10. [Clear Data (Without Destroying Infrastructure)](#10-clear-data-without-destroying-infrastructure)
11. [Tear Down](#11-tear-down)
12. [Infrastructure Files](#12-infrastructure-files)

---

## 1. Prerequisites — Tools to Install

We need **two** command-line tools plus **Windows PowerShell 5.1** (already built into
Windows 10/11 and Windows Server 2016+).  All commands below are for PowerShell on Windows.

### 1.1 Git (for cloning the repo)

Download and install from <https://git-scm.com/download/win>.
Accept all defaults during the installer.

Verify after install:

```powershell
git --version
# Expected: git version 2.x.x
```

### 1.2 Azure CLI (`az`)

Download and install the MSI from <https://learn.microsoft.com/cli/azure/install-azure-cli-windows>.

> **Important:** After installation, **close and reopen** the PowerShell window so the
> `az` command is on the PATH.

Verify and print version:

```powershell
az version
```

Azure CLI **2.60+** is required (the solution uses Bicep features and API versions that
require a recent CLI).  If the installed version is older, download the latest MSI from
the link above and run the installer again.

#### Disable auto-upgrade (recommended)

Auto-upgrade can pop up an MSI installer mid-deployment and block the script:

```powershell
az config set auto-upgrade.enable=no
az config set auto-upgrade.prompt=no
```

#### Ensure Bicep is current

The deploy script uses Bicep templates.  Bicep ships with the Azure CLI but can lag
behind.  Upgrade explicitly:

```powershell
az bicep upgrade
az bicep version
# Should be 0.30+ (ideally 0.42+)
```

### 1.3 PowerShell 5.1 (built into Windows)

The deploy script works with **Windows PowerShell 5.1**, which is pre-installed on
Windows 10, Windows 11, and Windows Server 2016+.  No additional PowerShell install is
required.

Verify the version:

```powershell
$PSVersionTable.PSVersion
# Major should be 5 (minor 1) or higher
```

> **Note:** PowerShell 7 also works if already installed, but it is not required.

### 1.4 Tools NOT Needed

The deploy script handles everything via `az` CLI.  The following are **not** needed:

- Azure Functions Core Tools (`func`)
- Azure Developer CLI (`azd`)
- Node.js / npm
- Python (the Python runtime runs in Azure, not locally)

---

## 2. Azure Subscription & Permissions

### 2.1 What the deployment creates

| Resource | Azure Type | Default SKU | Notes |
|---|---|---|---|
| Resource Group | `Microsoft.Resources/resourceGroups` | — | Container for all resources |
| Storage Account | `Microsoft.Storage/storageAccounts` | Standard_LRS | Blob containers + queue |
| Application Insights + Log Analytics | `Microsoft.Insights` / `Microsoft.OperationalInsights` | — | Monitoring |
| Azure AI Search | `Microsoft.Search/searchServices` | **Standard** | RBAC-only (no API keys) |
| Azure AI Services (OpenAI) | `Microsoft.CognitiveServices/accounts` | S0 | text-embedding-3-large + gpt-4.1 |
| Cosmos DB | `Microsoft.DocumentDB/databaseAccounts` | Serverless | Chat / pipeline logs |
| Function App + App Service Plan | `Microsoft.Web/sites` | **Flex Consumption (FC1)** | Python 3.11, Linux |
| RBAC Role Assignments | `Microsoft.Authorization/roleAssignments` | — | 8 assignments (see below) |
| Event Grid System Topic + Subscription | `Microsoft.EventGrid` | — | Blob → Function trigger |

### 2.2 Azure RBAC roles required for the *deploying user*

The account running `deploy.ps1` needs these rights on the target **subscription** (or
at minimum on the resource group, but subscription-level is needed for RG creation):

| Action | Minimum Azure Role | Why |
|---|---|---|
| Create / manage the Resource Group | **Contributor** on the subscription | `az group create` |
| Deploy all ARM/Bicep resources | **Contributor** on the resource group | Creates storage, search, OpenAI, CosmosDB, function app, app insights |
| Create RBAC role assignments | **User Access Administrator** on the resource group | The Bicep template assigns roles to managed identities |
| Register the EventGrid resource provider | **Contributor** on the subscription | `az provider register --namespace Microsoft.EventGrid` |
| Create Event Grid system topic + subscription | **Contributor** on the resource group | Step 6 of deploy script |

**Simplest approach:** Assign the deploying account the built-in **Owner** role on the
subscription (or resource group if it already exists).  Owner = Contributor + User Access
Administrator.

If the organization uses a more restrictive model, have an admin assign:
- **Contributor** at subscription scope
- **User Access Administrator** at subscription scope (or scoped to the new RG after creation)

### 2.3 RBAC roles the deployment creates (between resources)

These are created automatically by the Bicep template — no manual action is needed,
but the **User Access Administrator** permission above is required so the template can
create them.

| # | Principal (From) | → Target Resource | Role Assigned |
|---|---|---|---|
| 1 | Function App (SAMI) | Storage Account | Storage Blob Data Contributor |
| 2 | Function App (SAMI) | Storage Account | Storage Queue Data Contributor |
| 3 | Function App (SAMI) | Azure OpenAI | Cognitive Services OpenAI User |
| 4 | Function App (SAMI) | AI Search | Search Index Data Contributor |
| 5 | Function App (SAMI) | AI Search | Search Service Contributor |
| 6 | AI Search (SAMI) | Azure OpenAI | Cognitive Services OpenAI User |
| 7 | AI Search (SAMI) | Storage Account | Storage Blob Data Reader |
| 8 | Function App (SAMI) | Cosmos DB | Built-in Data Contributor (data plane) |

*(SAMI = System-Assigned Managed Identity)*

---

## 3. Clone the Repository

Open PowerShell and navigate to a folder for the code:

```powershell
cd C:\Projects   # or any preferred location
git clone https://github.com/KidambiOrg/AgenticRetrieval-AI-Search-Web-Crawler.git
cd AgenticRetrieval-AI-Search-Web-Crawler
```

> **Note:** If the repository is **private**, a GitHub account with access is required.
> Git will prompt for credentials.  If GitHub CLI (`gh`) is installed, authenticate
> with `gh auth login` first.

---

## 4. Authenticate to Azure

```powershell
az login
```

This opens a browser window.  Sign in with the account that has the permissions from
Section 2.

After login, verify the active subscription:

```powershell
az account show --query "{name:name, id:id, tenantId:tenantId}" -o table
```

If there are multiple subscriptions, set the correct one:

```powershell
az account set --subscription "MY-SUBSCRIPTION-NAME-OR-ID"
```

---

## 5. Choose a Region & Check Capacity

This is a **critically important pre-deployment step**.  The solution requires capacity for
several resource types that can be constrained in popular regions.  Check all of them
*before* running the deploy script.

### 5.1 Pick candidate regions

Good candidates: **centralus**, **westus2**, **westus3**, **southcentralus**, **eastus2**.
Avoid regions known to be congested in the subscription.

Set a variable for convenience:

```powershell
$location = "centralus"                # change to the preferred region
$rgName   = "my-webcrawler-rg"         # the desired resource group name
```

### 5.2 Check Azure AI Search capacity (Standard SKU)

AI Search Standard is frequently out of capacity.

```powershell
# List available Search SKUs in the target region
az search service list-available-skuids --location $location -o table
```

If only `free` or `basic` appear, try a different region.  `standard` must be in the list.

We can also run a `--what-if` mode check (the deploy script supports `-WhatIf`):

```powershell
# Quick what-if check (validates all resources against Azure without creating them)
cd deploy
.\deploy.ps1 -ResourceGroup $rgName -Location $location -WhatIf
```

### 5.3 Check Azure OpenAI / AI Services model availability

The solution deploys **text-embedding-3-large** and **gpt-4.1** using GlobalStandard SKU.

```powershell
# List all available OpenAI models in the target region
az cognitiveservices model list --location $location `
    --query "[?model.name=='text-embedding-3-large' || model.name=='gpt-4.1'].{model:model.name, version:model.version, skus:model.skus[*].name}" `
    -o table
```

Both models must show `GlobalStandard` (or `Standard`) in the skus list.
If either model is missing, try a different region.

Check current quota usage:

```powershell
# Check Cognitive Services quota/usage in the region
az cognitiveservices usage list --location $location -o table
```

Supported SKU names: `GlobalStandard`, `DataZoneStandard`, `Standard`. Use the
`-EmbeddingSkuName` and `-GptSkuName` deploy script parameters to override if needed.

### 5.4 Check Cosmos DB availability

Cosmos DB serverless accounts can hit capacity limits for zone-redundant provisioning
in high-demand regions (even when the template specifies `isZoneRedundant: false`).

```powershell
# Verify the DocumentDB provider is registered
az provider show --namespace Microsoft.DocumentDB --query "registrationState" -o tsv
# Should output: Registered

# Check existing Cosmos accounts — each subscription has limits
az cosmosdb list --query "[].{name:name, location:location}" -o table
```

> **Tip:** If Cosmos DB fails in one region, `centralus`, `westus2`, or `southcentralus`
> are good alternatives.

### 5.5 Check Storage Account availability

Storage rarely has capacity issues, but verify the name is available:

```powershell
# The deploy script names it "st<projectname><4-char-suffix>"
# Example: stwebcrawlerfs5i
az storage account check-name --name "stwebcrawlertest" -o table
```

### 5.6 Check Function App (Flex Consumption) availability

Flex Consumption (FC1) is relatively new and not available in all regions:

```powershell
# List App Service Plan SKUs available in the region
az appservice list-locations --sku FC1 -o table
```

If the region is not in the list, fall back to the Consumption plan (`Y1`) by
passing `-HostingPlanSku Y1` to the deploy script.

### 5.7 Check Event Grid provider registration

```powershell
az provider show --namespace Microsoft.EventGrid --query "registrationState" -o tsv
```

If the result is `NotRegistered`, the deploy script will register it automatically, but
this requires Contributor on the subscription.

### 5.8 Summary: all-in-one pre-flight check script

Copy and run this block to check everything at once:

```powershell
$location = "centralus"   # <-- CHANGE THIS to the target region

Write-Host "`n=== Pre-Flight Capacity Check for '$location' ===" -ForegroundColor Cyan

Write-Host "`n[1/6] AI Search SKUs..." -ForegroundColor Yellow
az search service list-available-skuids --location $location -o table

Write-Host "`n[2/6] OpenAI Models (text-embedding-3-large, gpt-4.1)..." -ForegroundColor Yellow
az cognitiveservices model list --location $location `
    --query "[?model.name=='text-embedding-3-large' || model.name=='gpt-4.1'].{model:model.name, version:model.version, format:model.format}" `
    -o table

Write-Host "`n[3/6] Cognitive Services Usage/Quota..." -ForegroundColor Yellow
az cognitiveservices usage list --location $location -o table 2>$null
if ($LASTEXITCODE -ne 0) { Write-Host "       (No usage data or not supported in region)" -ForegroundColor Gray }

Write-Host "`n[4/6] Flex Consumption (FC1) availability..." -ForegroundColor Yellow
$fc1Regions = az appservice list-locations --sku FC1 -o tsv 2>$null
if ($fc1Regions -match $location) {
    Write-Host "       FC1 is AVAILABLE in $location" -ForegroundColor Green
} else {
    Write-Host "       FC1 may NOT be available in $location — use -HostingPlanSku Y1 as fallback" -ForegroundColor Red
}

Write-Host "`n[5/6] EventGrid provider..." -ForegroundColor Yellow
$egState = az provider show --namespace Microsoft.EventGrid --query "registrationState" -o tsv
Write-Host "       Microsoft.EventGrid: $egState"

Write-Host "`n[6/6] DocumentDB provider..." -ForegroundColor Yellow
$dbState = az provider show --namespace Microsoft.DocumentDB --query "registrationState" -o tsv
Write-Host "       Microsoft.DocumentDB: $dbState"

Write-Host "`n=== Pre-Flight Complete ===" -ForegroundColor Cyan
```

If any check fails, try a different region and re-run.

---

## 6. Run the Deployment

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

## 7. Verify the Deployment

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

## 8. Testing After Deployment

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

## 9. Troubleshooting / Common Failures

### "Region 'X' is currently out of resources" (AI Search)

**Cause:** AI Search Standard SKU capacity exhausted in the region.
**Fix:** Pick a different region.  Run the capacity check from Section 5.2 against
other regions until one with `standard` is found.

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

## 10. Clear Data (Without Destroying Infrastructure)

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

## 11. Tear Down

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

## 12. Infrastructure Files

```text
deploy/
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
