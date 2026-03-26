# Implementation Plan: Azure Deployment — Infrastructure, Identity & Code

**Branch**: `009-azure-deploy-infra` | **Date**: 2026-03-25 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/009-azure-deploy-infra/spec.md`

## Summary

Deploy the entire AgenticRetrieval-AI-Search-Web-Crawler solution to Azure using **Bicep** modules. Provisions all infrastructure (Function App, Storage, AI Search, Azure OpenAI, Application Insights), enables system-assigned managed identity (SAMI) on Function App / AI Search / Azure OpenAI, creates 7 RBAC role assignments for least-privilege access, configures Event Grid blob-trigger subscriptions, wires application settings, and deploys code. Includes a full teardown script that purges all resources, RBAC assignments, and provider registrations.

## Technical Context

**Language/Version**: Bicep (Azure Resource Manager DSL)
**Primary Dependencies**: Azure CLI (`az`), Bicep CLI (bundled with `az`), Azure Functions Core Tools (`func`)
**Storage**: Azure Blob Storage + Azure Queue Storage (provisioned by Bicep)
**Testing**: Manual end-to-end (deploy → upload .txt → verify pipeline → query)
**Target Platform**: Azure (Flex Consumption Function App, Python 3.11, Linux)
**Project Type**: Infrastructure-as-Code deployment for serverless web-service
**Performance Goals**: Full deployment in under 15 minutes
**Constraints**: Deployer must have Owner or User Access Administrator role; Event Grid resource provider must be registered; region must support AI Search agentic retrieval + Azure OpenAI gpt-4.1/text-embedding-3-large
**Scale/Scope**: 8 Azure resources, 7 RBAC assignments, 2 Event Grid subscriptions, 17+ app settings, ~10 Bicep files

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | Event Grid subscriptions provisioned for blob triggers; queue trigger configured via host.json |
| II. Python V2 Programming Model | ✅ PASS | Function App configured for Python 3.11 Linux |
| III. Managed Identity & Secure Configuration | ✅ PASS | SAMI enabled on Function App, AI Search, Azure OpenAI; zero API keys in app settings; RBAC for all service-to-service auth |
| IV. Minimal Dependencies | ✅ PASS | Uses only Azure CLI + Bicep (no Terraform, no Pulumi, no azd — keeps tooling minimal) |
| V. Logging & Observability | ✅ PASS | Application Insights provisioned and wired to Function App |
| VI. SOLID Principles | ✅ PASS | Each resource is a separate Bicep module (SRP); main.bicep orchestrates |
| VII. DRY | ✅ PASS | Shared parameters in main.bicep; module outputs feed into dependent modules |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | host.json deployed with existing concurrency settings |
| IX. Thread-Safety & Concurrency | N/A | Infrastructure concern, not application code |
| X. Client Caching | N/A | Infrastructure concern, not application code |

**Gate result**: ALL PASS. Proceed to Phase 0.

### Post-Design Re-Check

All principles still PASS. Bicep modules follow SRP (one module per resource type), main.bicep orchestrates with parameter passing, and tear-down script is a standalone shell script.

## Project Structure

### Documentation (this feature)

```text
specs/009-azure-deploy-infra/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output — Bicep module inventory + RBAC matrix
├── quickstart.md        # Phase 1 output — deploy + teardown commands
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── infra/                              # NEW: Bicep infrastructure-as-code
│   ├── main.bicep                      # Orchestrator — deploys all modules
│   ├── main.bicepparam                 # Parameter file with defaults
│   ├── modules/
│   │   ├── storage.bicep               # Storage Account + containers + queue
│   │   ├── appinsights.bicep           # Log Analytics Workspace + Application Insights
│   │   ├── search.bicep                # Azure AI Search service (SAMI enabled)
│   │   ├── openai.bicep                # Azure OpenAI / AI Foundry + model deployments (RBAC auth enabled)
│   │   ├── functionapp.bicep           # Function App + Flex Consumption plan (SAMI enabled)
│   │   └── rbac.bicep                  # All 7 RBAC role assignments
│   └── teardown.ps1                    # Full teardown: delete RG + purge soft-deleted OpenAI
├── deploy.ps1                          # One-command deploy: infra + code + Event Grid (post-deploy)
```

**Structure Decision**: `infra/` directory at repo root with one Bicep module per resource type. `main.bicep` orchestrates module dependencies via implicit references (output→input parameter wiring — Bicep automatically infers dependency order from data flow, no explicit `dependsOn` needed). Tear-down is a separate PowerShell script (not Bicep — Bicep creates, doesn't destroy). Deploy script at repo root for convenience.

## Bicep Module Architecture

```
main.bicep
  ├── modules/storage.bicep          (no dependencies)
  ├── modules/appinsights.bicep      (no dependencies)
  ├── modules/search.bicep           (no dependencies)
  ├── modules/openai.bicep           (no dependencies)
  ├── modules/functionapp.bicep      (inputs from: storage, appinsights, search, openai)
  └── modules/rbac.bicep             (inputs from: storage, search, openai, functionapp)

Event Grid subscriptions created post-deployment in deploy.ps1 (after code deploy + Function App startup)
```

## RBAC Role Assignment Matrix

| # | Principal (SAMI) | Role | Role Definition ID | Scope |
|---|-----------------|------|--------------------|-------|
| 1 | Function App | Storage Blob Data Contributor | `ba92f5b4-2d11-453d-a403-e96b0029c9fe` | Storage Account |
| 2 | Function App | Storage Queue Data Contributor | `974c5e8b-45b9-4653-ba55-5f855dd0fb88` | Storage Account |
| 3 | Function App | Cognitive Services OpenAI User | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | Azure OpenAI |
| 4 | Function App | Search Index Data Contributor | `8ebe5a00-799e-43f5-93ac-243d3dce84a7` | AI Search |
| 5 | Function App | Search Service Contributor | `7ca78c08-252a-4471-8644-bb5ff32d4ba0` | AI Search (needed for runtime index/KB/source creation via `search_setup.py`) |
| 6 | AI Search | Cognitive Services OpenAI User | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | Azure OpenAI (required for agentic retrieval — AI Search calls OpenAI during KB query execution) |
| 7 | AI Search | Storage Blob Data Reader | `2a2b9908-6ea1-4ae2-8e65-a410df84e7d1` | Storage Account |

## Application Settings Matrix

| Setting | Value Source | Example |
|---------|-------------|---------|
| `AzureWebJobsStorage` | Storage Account connection string (auto-provisioned) | `DefaultEndpointsProtocol=https;AccountName=...` |
| `STORAGE_ACCOUNT_NAME` | Storage Account name | `stwebcrawler123` |
| `INPUT_CONTAINER_NAME` | Hardcoded | `url-input` |
| `OUTPUT_CONTAINER_NAME` | Hardcoded | `markdown-output` |
| `URL_QUEUE_NAME` | Hardcoded | `url-processing` |
| `SEARCH_ENDPOINT` | AI Search endpoint | `https://srch-webcrawler.search.windows.net` |
| `SEARCH_INDEX_NAME` | Hardcoded | `web-content-index` |
| `KNOWLEDGE_SOURCE_NAME` | Hardcoded | `web-content-source` |
| `KNOWLEDGE_BASE_NAME` | Hardcoded | `web-content-kb` |
| `AOAI_ENDPOINT` | Azure OpenAI endpoint | `https://oai-webcrawler.openai.azure.com/` |
| `AOAI_EMBEDDING_DEPLOYMENT` | Hardcoded | `text-embedding-3-large` |
| `AOAI_EMBEDDING_MODEL` | Hardcoded | `text-embedding-3-large` |
| `AOAI_GPT_DEPLOYMENT` | Hardcoded | `gpt-4.1` |
| `AOAI_GPT_MODEL` | Hardcoded | `gpt-4.1` |
| `AOAI_TOKEN_SCOPE` | Cloud-dependent | `https://cognitiveservices.azure.com/.default` (commercial + GCC). Only override for GCC High: `https://cognitiveservices.azure.us/.default` |
| `STORAGE_BLOB_ENDPOINT` | Storage Account primary blob endpoint (from Bicep output) | `https://stwebcrawler.blob.core.windows.net` (commercial + GCC) |
| `STORAGE_QUEUE_ENDPOINT` | Storage Account primary queue endpoint (from Bicep output) | `https://stwebcrawler.queue.core.windows.net` (commercial + GCC) |
| `CHUNK_MAX_TOKENS` | Hardcoded | `512` |
| `CHUNK_OVERLAP_TOKENS` | Hardcoded | `50` |
| `REASONING_EFFORT` | Hardcoded | `medium` |
| `URL_FETCH_TIMEOUT_SECONDS` | Hardcoded | `30` |
| `MAX_CONTENT_SIZE_BYTES` | Hardcoded | `5242880` |
| `USER_AGENT` | Hardcoded | `AgenticRetrieval-WebCrawler/1.0` |
| `FUNCTIONS_WORKER_RUNTIME` | Hardcoded | `python` |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` | App Insights output | (auto) |

## Teardown Plan

The teardown script (`infra/teardown.ps1`) performs a complete purge:

| Step | Command | What It Does |
|------|---------|-------------|
| 1 | `az group delete --name $rgName --yes --no-wait` | Delete the resource group and all contained resources |
| 2 | Wait for RG deletion to complete | `az group wait --deleted` |
| 3 | `az cognitiveservices account purge` | Purge soft-deleted Azure OpenAI resource (48-hour retention) |
| 4 | Verify clean state | `az group exists` returns false |

Note: AI Search does NOT have soft-delete — it is hard-deleted with the resource group. Only Cognitive Services (Azure OpenAI) requires explicit purge. Event Grid system topics are deleted when the Storage Account is deleted.

RBAC role assignments are automatically deleted when the resource group (scope) is deleted. No separate cleanup needed.

## Complexity Tracking

> No constitution violations — table not needed.
