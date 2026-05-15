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
limited experience with GitHub or Azure.

> **Before you begin:** Complete all the steps in **[Prerequisites & Pre-Flight Check](pre-requisites.md)**.
> That document covers local tool installation, Azure subscription permissions, cloning the
> repository, and running `pre-flight.ps1` to validate region capacity, quotas, RBAC, and
> Azure Policy. Do not proceed until the pre-flight reports **READY TO DEPLOY**.

---

## Table of Contents

1. [Run the Deployment](#1-run-the-deployment)
2. [Verify the Deployment](#2-verify-the-deployment)
3. [Testing After Deployment](#3-testing-after-deployment)
4. [Troubleshooting / Common Failures](#4-troubleshooting--common-failures)
5. [Clear Data (Without Destroying Infrastructure)](#5-clear-data-without-destroying-infrastructure)
6. [Tear Down](#6-tear-down)
7. [Infrastructure Files](#7-infrastructure-files)

---

## 1. Run the Deployment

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
| `-SearchReplicaCount` | No | `2` | AI Search replica count — minimum 2 for query high-availability and read SLA |
| `-SearchPartitionCount` | No | `1` | AI Search partition count — increase only when index storage approaches the per-partition limit (Standard SKU = 25 GB/partition) |
| `-OpenAiSku` | No | `S0` | Azure OpenAI SKU |
| `-EmbeddingCapacity` | No | `200` | Embedding model TPM (in thousands) — default 200K TPM |
| `-GptCapacity` | No | `200` | GPT model TPM (in thousands) — default 200K TPM |
| `-HostingPlanSku` | No | `FC1` | Function App plan: `FC1` (Flex Consumption), `Y1` (Consumption), `EP1` (Elastic Premium) |
| `-EmbeddingSkuName` | No | `GlobalStandard` | Embedding deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-GptSkuName` | No | `GlobalStandard` | GPT deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-Suffix` | No | auto-generated | 4-char suffix for resource names (pass to redeploy to same resources) |
| `-WhatIf` | No | — | Validate only — no changes made |

> **`INGESTION_SCHEDULE`**: After deployment, configure the `INGESTION_SCHEDULE` app setting on the Function App to control the automatic re-crawl cadence. Default is `0 0 */6 * * *` (every 6 hours). Format: 6-field NCRONTAB `{second} {minute} {hour} {day} {month} {day-of-week}`. Update via Azure Portal → Function App → Configuration, or use `az functionapp config appsettings set`.

> **AOAI rate-limit settings**: The deployment also provisions defaults for the per-process token bucket, semaphore, and circuit breaker that protect Azure OpenAI from EventGrid blob-trigger bursts (`EMBEDDING_CONCURRENCY`, `EMBEDDING_BUCKET_*`, `EMBEDDING_CB_*`, and the matching `ENRICHMENT_*` settings). Values are sized for Flex Consumption multi-worker scaling. See [Troubleshooting and Recrawl — Tuning knobs](troubleshooting-and-recrawl.md#5-tuning-knobs-no-redeploy-required-for-env-only-changes) for the full list and when to override them.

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

## 2. Verify the Deployment

After the script completes successfully, it prints the endpoints:

```
  Function App : https://func-webcrawler-XXXX.azurewebsites.net
  DomainCrawl  : POST https://func-webcrawler-XXXX.azurewebsites.net/api/crawl
  SearchQuery  : POST https://func-webcrawler-XXXX.azurewebsites.net/api/search
  Ping         : GET  https://func-webcrawler-XXXX.azurewebsites.net/api/ping  (anonymous; keep-alive probe)
```

> **Always-ready instances**: The default Bicep deployment configures **2 always-ready HTTP instances** on Flex Consumption (`scaleAndConcurrency.alwaysReady` in `deploy/infra/modules/functionapp.bicep`). This eliminates cold start on `/api/search` and `/api/ping`, and is the zone-redundancy minimum. Approximate baseline cost: ~$90/month for two 2-GB instances. To reduce cost in dev/test, change `instanceCount: 2` to `instanceCount: 1` (or remove the `alwaysReady` block entirely for pure scale-to-zero).
>
> **Keep-alive monitoring**: Configure an Azure Monitor availability test (or any external uptime monitor) hitting `/api/ping` every ~5 minutes from 2-3 regions. The endpoint is anonymous, costs no LLM tokens, and warms the cached `KnowledgeBaseRetrievalClient`. Use `?check=search` for a deeper liveness probe that also touches AI Search.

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

## 3. Testing After Deployment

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

### Verify the keep-alive ping

```bash
# Anonymous — no function key required.
curl -s "${FUNC_URL}/api/ping" | jq
# Deeper probe (also verifies AI Search is reachable):
curl -s "${FUNC_URL}/api/ping?check=search" | jq
```

Expected response:

```json
{
  "status": "ok",
  "service": "agentic-retrieval",
  "kb": { "kb_client_initialized": true, "kb_client_was_warm": true, "endpoint_host": "..." },
  "latency_ms": 3.1
}
```

---

## 4. Troubleshooting / Common Failures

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

## 5. Clear Data (Without Destroying Infrastructure)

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

## 6. Tear Down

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

## 7. Infrastructure Files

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
