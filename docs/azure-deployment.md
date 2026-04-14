---
title: Azure Deployment Guide
description: One-command deployment guide for the AgenticRetrieval-AI-Search-Web-Crawler solution to Azure
author: Kidambi
ms.date: 2026-04-09
ms.topic: how-to
keywords:
  - azure deployment
  - bicep
  - azure functions
  - infrastructure as code
---

## Table of Contents

- [Table of Contents](#table-of-contents)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
  - [Deploy](#deploy)
  - [Teardown](#teardown)
- [What Gets Deployed](#what-gets-deployed)
- [Deploy Script Parameters](#deploy-script-parameters)
- [Deployment Steps (What the Script Does)](#deployment-steps-what-the-script-does)
- [Dry Run (What-If)](#dry-run-what-if)
- [Redeployment](#redeployment)
- [Testing After Deployment](#testing-after-deployment)
  - [Trigger a Domain Crawl](#trigger-a-domain-crawl)
  - [Query the Search Index](#query-the-search-index)
- [Troubleshooting](#troubleshooting)
  - [Model not available in region](#model-not-available-in-region)
  - [Search service out of capacity](#search-service-out-of-capacity)
  - [Code deployment fails](#code-deployment-fails)
  - [Event Grid subscription fails](#event-grid-subscription-fails)
- [Teardown Details](#teardown-details)
- [Clear Data](#clear-data)
- [Infrastructure Files](#infrastructure-files)

## Prerequisites

* [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) installed and authenticated (`az login`)
* [Azure Functions Core Tools v4](https://learn.microsoft.com/en-us/azure/azure-functions/functions-run-local)
* An Azure subscription with sufficient quota for:
  * Azure AI Search (Standard SKU)
  * Azure OpenAI / AI Services (with `text-embedding-3-large` and `gpt-4.1` model access)
  * Azure Functions (Flex Consumption plan)
  * Azure Storage account

## Quick Start

### Deploy

```powershell
cd deploy
.\deploy.ps1 -ResourceGroup <your-rg> -Location <region>
```

Example:

```powershell
.\deploy.ps1 -ResourceGroup rg-webcrawler -Location centralus
```

### Teardown

```powershell
cd deploy
.\teardown.ps1 -ResourceGroup <your-rg>
```

## What Gets Deployed

The deploy script provisions 6 Azure resource modules via Bicep:

| Module | Resource | Purpose |
| ------ | -------- | ------- |
| storage | Storage Account | Blob container (`markdown-output`), Queue (`url-processing`), deployment packages |
| appinsights | Application Insights + Log Analytics | Telemetry and structured logging |
| search | Azure AI Search (Standard) | Search index, knowledge source, knowledge base for Agentic Retrieval |
| openai | Azure OpenAI / AI Services | Embedding model (`text-embedding-3-large`) + GPT model (`gpt-4.1`) |
| functionapp | Function App (Flex Consumption) | 5 Azure Functions: DomainCrawl, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery, ScheduledIngestion |
| rbac | Role Assignments | Managed Identity permissions for Function App and AI Search |

After infrastructure, the script also:

* Deploys application code via zip deploy with remote build
* Creates an Event Grid subscription for `markdown-output` blob triggers

## Deploy Script Parameters

| Parameter | Required | Default | Description |
| --------- | -------- | ------- | ----------- |
| `-ResourceGroup` | Yes | — | Azure resource group name (created if not exists) |
| `-Location` | Yes | — | Azure region (e.g., `centralus`, `eastus2`) |
| `-ProjectName` | No | `webcrawler` | Base name for all resources |
| `-SearchSku` | No | `standard` | AI Search SKU |
| `-OpenAiSku` | No | `S0` | Azure OpenAI SKU |
| `-EmbeddingCapacity` | No | `50` | Embedding model TPM capacity |
| `-GptCapacity` | No | `50` | GPT model TPM capacity |
| `-HostingPlanSku` | No | `FC1` | Function App plan: `FC1` (Flex Consumption), `Y1` (Consumption), `EP1` (Elastic Premium) |
| `-EmbeddingSkuName` | No | `GlobalStandard` | Embedding deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-GptSkuName` | No | `GlobalStandard` | GPT deployment SKU: `GlobalStandard`, `Standard`, `DataZoneStandard` |
| `-Suffix` | No | auto-generated | 4-char suffix for resource names (pass to redeploy to same resources) |
| `-WhatIf` | No | — | Validate only — no changes made |

> **`INGESTION_SCHEDULE`**: After deployment, configure the `INGESTION_SCHEDULE` app setting on the Function App to control the automatic re-crawl cadence. Default is `0 0 */6 * * *` (every 6 hours). Format: 6-field NCRONTAB `{second} {minute} {hour} {day} {month} {day-of-week}`. Update via Azure Portal → Function App → Configuration, or use `az functionapp config appsettings set`.

## Deployment Steps (What the Script Does)

The script runs 6 steps automatically:

1. **Resource Group** — creates the resource group if it does not exist
2. **Event Grid Provider** — registers `Microsoft.EventGrid` namespace
3. **Infrastructure (Bicep)** — deploys all 6 modules with live progress logging per resource
4. **Application Code** — zip deploys the function app code with remote build (retries up to 3 times)
5. **Functions Load** — waits for functions to register and retrieves system keys
6. **Event Grid Subscription** — creates `markdown-output → MarkdownToSearchIndex` blob trigger subscription

## Dry Run (What-If)

Validate the deployment without making changes:

```powershell
.\deploy.ps1 -ResourceGroup rg-webcrawler -Location centralus -WhatIf
```

## Redeployment

To redeploy to the same resources (e.g., after a code change), pass the same `-Suffix`:

```powershell
.\deploy.ps1 -ResourceGroup rg-webcrawler -Location centralus -Suffix qp7y
```

The suffix is printed during the first deployment. It ensures resource names stay consistent.

## Testing After Deployment

### Trigger a Domain Crawl

```bash
FUNC_URL=https://<function-app-name>.azurewebsites.net
FUNC_KEY=$(az functionapp keys list --name <function-app-name> --resource-group <your-rg> --query "functionKeys.default" -o tsv)

curl -X POST "${FUNC_URL}/api/crawl?code=${FUNC_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"domains": ["https://example.com"], "max_depth": 2}'
```

### Query the Search Index

```bash
curl -X POST "${FUNC_URL}/api/search?code=${FUNC_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"question": "What does this content cover?"}'
```

## Troubleshooting

### Model not available in region

```text
SpecialFeatureOrQuotaIdRequired: The current subscription does not have access to this model
```

**Fix**: Try a different region or SKU. Check model availability:

```powershell
az cognitiveservices model list --location <region> -o tsv 2>&1 | Select-String "embedding"
```

Supported SKU names: `GlobalStandard`, `DataZoneStandard`, `Standard`. Use the `-EmbeddingSkuName` and `-GptSkuName` parameters to override.

### Search service out of capacity

```text
The region '<region>' is currently out of the resources required to provision new services
```

**Fix**: Deploy to a different region. AI Search Standard SKU has limited regional capacity.

### Code deployment fails

The script retries zip deploy up to 3 times. If all attempts fail:

1. Check that the Function App is running: `az functionapp show --name <name> --resource-group <rg> --query state`
2. Retry manually: `func azure functionapp publish <function-app-name>`

### Event Grid subscription fails

If the `blobs_extension` system key is not available after deployment:

1. Wait 2-3 minutes for functions to fully load
2. Re-run `.\deploy.ps1` with the same `-Suffix` — it will skip existing resources and retry the Event Grid step

## Teardown Details

The teardown script:

1. Discovers all resources in the resource group
2. Deletes each resource individually (in dependency order)
3. Deletes the resource group
4. Purges any soft-deleted Cognitive Services accounts (Azure OpenAI / AI Foundry)

```powershell
.\teardown.ps1 -ResourceGroup rg-webcrawler
```

## Clear Data

To delete all crawl data **without destroying infrastructure** (blobs, queues, search index, knowledge base, and Cosmos DB pipeline logs), use the `clear-data.ps1` script:

```powershell
cd scripts
.\clear-data.ps1 -ResourceGroup <your-rg>
```

Skip the confirmation prompt:

```powershell
.\clear-data.ps1 -ResourceGroup <your-rg> -SkipConfirm
```

### What Gets Cleared

| Data | Location | Action |
|------|----------|--------|
| Markdown blobs | Storage Account → `markdown-output` container | All blobs deleted |
| Queue messages | Storage Account → `url-processing` queue + poison queue | All messages cleared |
| Search index | Azure AI Search → `web-content-index` | Index deleted |
| Knowledge source | Azure AI Search → `web-content-source` | Deleted |
| Knowledge base | Azure AI Search → `web-content-kb` | Deleted |
| Pipeline logs | Cosmos DB → `ingestion-logs` + `query-logs` containers | All documents deleted (if Cosmos DB is provisioned) |

> **Note:** The search index, knowledge source, and knowledge base are automatically re-created on the next crawl run by `ensure_search_resources()` at function startup.

### When to Use

- **Before a fresh re-crawl** — clear stale data from a previous domain configuration
- **After changing `CRAWL_DOMAINS`** — remove content from previously crawled domains
- **Debugging** — start from a clean slate without redeploying infrastructure
- **Before teardown** — optional; `teardown.ps1` deletes the entire resource group anyway

### Full Reset (Clear + Redeploy)

To wipe all data and redeploy fresh code:

```powershell
# Clear data (keep infrastructure)
cd scripts
.\clear-data.ps1 -ResourceGroup <your-rg> -SkipConfirm

# Redeploy code
cd ..\deploy
.\deploy.ps1 -ResourceGroup <your-rg> -Location <region> -Suffix <your-suffix>
```

## Infrastructure Files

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
