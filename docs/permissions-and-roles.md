---
title: Permissions and Roles Reference
description: Complete RBAC role assignments, Azure resource provider registrations, and deployer permissions required for the AgenticRetrieval-AI-Search-Web-Crawler solution
author: Kidambi
ms.date: 2026-04-10
ms.topic: reference
keywords:
  - rbac
  - permissions
  - roles
  - managed identity
  - azure
---

# Permissions and Roles Reference

This document consolidates every permission, role assignment, and access requirement for deploying and operating the solution.

## Table of Contents

- [Deployer Permissions (Human / Service Principal)](#deployer-permissions-human--service-principal)
- [Application RBAC (Function App Managed Identity)](#application-rbac-function-app-managed-identity)
- [Service-to-Service RBAC (AI Search Managed Identity)](#service-to-service-rbac-ai-search-managed-identity)
- [Local Development RBAC (Developer Identity)](#local-development-rbac-developer-identity)
- [Cosmos DB Data Plane Role Assignment](#cosmos-db-data-plane-role-assignment)
- [Azure Resource Provider Registrations](#azure-resource-provider-registrations)
- [Role Definition Reference](#role-definition-reference)

---

## Deployer Permissions (Human / Service Principal)

The identity running `deploy.ps1` (or `az deployment group create`) needs the following permissions on the target **subscription** or **resource group**.

### Minimum Azure Roles for Deployment

| Role | Scope | Why Needed |
|------|-------|------------|
| **Contributor** | Resource Group | Create/update all Azure resources (Storage, Search, OpenAI, Functions, App Service Plan, App Insights, Log Analytics) |
| **User Access Administrator** | Resource Group | Create RBAC role assignments (the 7 managed identity bindings in `rbac.bicep`) |
| **Microsoft.EventGrid/register/action** | Subscription | Register the `Microsoft.EventGrid` resource provider (done automatically by `deploy.ps1`) |

> **Tip:** The built-in **Owner** role at the resource group level covers all three requirements. For least privilege, combine **Contributor** + **User Access Administrator** at the resource group scope.

### App Registration Permissions

This solution does **not** require an Azure AD / Entra ID app registration. All authentication uses **System-Assigned Managed Identity (SAMI)** with `DefaultAzureCredential`. No client secrets, certificates, or OAuth application objects are needed.

If your organization requires an app registration for external access to the Function App endpoints (e.g., exposing `/api/search` to a frontend app with OAuth), the deployer would need:

| Permission | Where | Why Needed |
|------------|-------|------------|
| **Application.ReadWrite.OwnedBy** | Microsoft Entra ID (Graph API) | Create an app registration owned by the deployer |
| **Application Administrator** (Entra role) | Microsoft Entra ID | Alternative: full app registration management including granting admin consent |

> **Note:** These Entra ID permissions are only needed if you choose to add OAuth protection to the HTTP endpoints. The default deployment uses Function-level keys for endpoint authentication.

---

## Application RBAC (Function App Managed Identity)

The Function App's **System-Assigned Managed Identity** (SAMI) is automatically created during deployment and assigned the following roles by `deploy/infra/modules/rbac.bicep`.

| # | Role | Resource | Role Definition ID | Purpose |
|---|------|----------|--------------------|---------|
| 1 | **Storage Blob Data Contributor** | Storage Account | `ba92f5b4-2d11-453d-a403-e96b0029c9fe` | Read, write, and delete markdown blobs in `markdown-output` container |
| 2 | **Storage Queue Data Contributor** | Storage Account | `974c5e8b-45b9-4653-ba55-5f855dd0fb88` | Enqueue/dequeue messages in `url-processing` queue |
| 3 | **Cognitive Services OpenAI User** | Azure OpenAI / AI Foundry | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | Call embedding and GPT models for enrichment and answer synthesis |
| 4 | **Search Index Data Contributor** | Azure AI Search | `8ebe5a00-799e-43f5-93ac-243d3dce84a7` | Push, query, and **delete** documents in the search index |
| 5 | **Search Service Contributor** | Azure AI Search | `7ca78c08-252a-4471-8644-bb5ff32d4ba0` | Create/update the search index, knowledge source, and knowledge base |

### Capabilities by Role

**Storage Blob Data Contributor** enables:
- `write_markdown_blob()` — store crawled page content
- `read_blob_metadata()` — retrieve source_url and content_hash
- `delete_markdown_blob()` — remove stale or changed blobs
- `list_blobs_by_prefix()` — discover domain blobs for stale cleanup

**Storage Queue Data Contributor** enables:
- Enqueue URL processing messages (fan-out crawl pattern)
- Dequeue and process messages in `ProcessSingleUrl` trigger

**Cognitive Services OpenAI User** enables:
- `enrich_document()` — GPT summary and keyword extraction
- `generate_embeddings()` — text-embedding-3-large vector generation
- Agentic retrieval answer synthesis (via Knowledge Base)

**Search Index Data Contributor** enables:
- `push_documents()` — upsert chunk documents to the index
- `delete_documents_by_url()` — delete all chunks for a URL (orphan cleanup)
- `search()` — query index to find documents by `source_url` filter

**Search Service Contributor** enables:
- `ensure_search_resources()` — auto-create index, knowledge source, knowledge base on first run

---

## Service-to-Service RBAC (AI Search Managed Identity)

Azure AI Search's **System-Assigned Managed Identity** needs access to other services for agentic retrieval to work.

| # | Role | Resource | Role Definition ID | Purpose |
|---|------|----------|--------------------|---------|
| 6 | **Cognitive Services OpenAI User** | Azure OpenAI / AI Foundry | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | AI Search calls GPT for agentic retrieval answer synthesis |
| 7 | **Storage Blob Data Reader** | Storage Account | `2a2b9908-6ea1-4ae2-8e65-a410df84e7d1` | AI Search reads blob content for knowledge source data access |

---

## Local Development RBAC (Developer Identity)

When running locally with `func start`, `DefaultAzureCredential` authenticates as your Azure CLI / VS Code identity. You need these roles on the cloud resources:

| Role | Resource | Why Needed |
|------|----------|------------|
| **Storage Blob Data Owner** | Storage Account | Full blob access (read, write, delete, list) plus container management |
| **Storage Queue Data Contributor** | Storage Account | Enqueue/dequeue messages |
| **Search Index Data Contributor** | Azure AI Search | Push, query, and delete documents |
| **Search Service Contributor** | Azure AI Search | Create index, knowledge source, knowledge base |
| **Cognitive Services OpenAI User** | Azure OpenAI / AI Foundry | Call embedding and GPT models |
| **Cosmos DB Built-in Data Contributor** | Cosmos DB Account | Read/write pipeline logs (run summaries, URL status, query logs). Required for browsing data in Cosmos Data Explorer. **Note:** This is a Cosmos DB *data plane* role assigned via `az cosmosdb sql role assignment create`, not a standard Azure RBAC role. |

> **Note:** Local development requires **Storage Blob Data Owner** (not just Contributor) because the Azurite emulator may not be used for all operations, and local identity needs container creation rights.

> **Cosmos DB Data Plane Roles:** Standard Azure RBAC roles (Reader, Contributor) do **not** grant access to Cosmos DB data. You must use the Cosmos-specific data plane roles via `az cosmosdb sql role assignment create`. When `disableLocalAuth: true`, the portal Data Explorer requires Entra ID auth — use [cosmos.azure.com](https://cosmos.azure.com) (standalone Data Explorer) instead of the embedded portal version.

---

## Cosmos DB Data Plane Role Assignment

Cosmos DB uses a **separate RBAC system** from standard Azure IAM. The `az role assignment create` command (used for Storage, Search, OpenAI) does **not** work for Cosmos DB data access. You must use `az cosmosdb sql role assignment create` instead.

### Built-in Data Plane Roles

| Role | GUID | Permissions |
|------|------|-------------|
| **Cosmos DB Built-in Data Reader** | `00000000-0000-0000-0000-000000000001` | Read-only: query documents, read containers/databases |
| **Cosmos DB Built-in Data Contributor** | `00000000-0000-0000-0000-000000000002` | Read + write: query, create, update, delete documents |

### Assign Cosmos DB Data Contributor to Your Identity

```bash
# Get your principal ID and Cosmos account name
PRINCIPAL_ID=$(az ad signed-in-user show --query id -o tsv)
COSMOS_NAME=$(az cosmosdb list --resource-group <your-rg> --query "[0].name" -o tsv)

# Assign Data Contributor (read + write)
az cosmosdb sql role assignment create \
  --account-name $COSMOS_NAME \
  --resource-group <your-rg> \
  --role-definition-id "00000000-0000-0000-0000-000000000002" \
  --principal-id $PRINCIPAL_ID \
  --scope "/"
```

**PowerShell equivalent:**

```powershell
$PRINCIPAL_ID = az ad signed-in-user show --query id -o tsv
$COSMOS_NAME = az cosmosdb list --resource-group <your-rg> --query "[0].name" -o tsv

az cosmosdb sql role assignment create `
  --account-name $COSMOS_NAME `
  --resource-group <your-rg> `
  --role-definition-id "00000000-0000-0000-0000-000000000002" `
  --principal-id $PRINCIPAL_ID `
  --scope "/"
```

### Assign Read-Only Access (for operators who only need to view logs)

```bash
az cosmosdb sql role assignment create \
  --account-name $COSMOS_NAME \
  --resource-group <your-rg> \
  --role-definition-id "00000000-0000-0000-0000-000000000001" \
  --principal-id $PRINCIPAL_ID \
  --scope "/"
```

### Assign to a Service Principal or Group

Replace `$PRINCIPAL_ID` with the object ID of any Entra identity:

```bash
# For a service principal
SP_ID=$(az ad sp show --id <app-id> --query id -o tsv)

# For a security group
GROUP_ID=$(az ad group show --group <group-name> --query id -o tsv)

az cosmosdb sql role assignment create \
  --account-name $COSMOS_NAME \
  --resource-group <your-rg> \
  --role-definition-id "00000000-0000-0000-0000-000000000002" \
  --principal-id $SP_ID \
  --scope "/"
```

### List Existing Cosmos DB Role Assignments

```bash
az cosmosdb sql role assignment list \
  --account-name $COSMOS_NAME \
  --resource-group <your-rg> \
  --output table
```

### Delete a Cosmos DB Role Assignment

```bash
az cosmosdb sql role assignment delete \
  --account-name $COSMOS_NAME \
  --resource-group <your-rg> \
  --role-assignment-id <assignment-id>
```

> **Propagation:** Cosmos DB data plane role assignments take up to 60 seconds to propagate. If you get a 403 immediately after assignment, wait and retry.

> **Browsing Data:** With `disableLocalAuth: true` (the default for this solution), use the standalone Data Explorer at [cosmos.azure.com](https://cosmos.azure.com) — the embedded portal Data Explorer does not reliably support Entra ID authentication on serverless accounts.

---

## Azure Resource Provider Registrations

The deploy script automatically registers required providers. These are needed at the **subscription** level:

| Provider | Registered By | Why Needed |
|----------|---------------|------------|
| `Microsoft.EventGrid` | `deploy.ps1` step 2 | Event Grid system topics and subscriptions for blob triggers |
| `Microsoft.Web` | Azure (auto) | Function App and App Service Plan |
| `Microsoft.Storage` | Azure (auto) | Storage Account |
| `Microsoft.Search` | Azure (auto) | Azure AI Search |
| `Microsoft.CognitiveServices` | Azure (auto) | Azure OpenAI / AI Foundry |
| `Microsoft.Insights` | Azure (auto) | Application Insights |
| `Microsoft.OperationalInsights` | Azure (auto) | Log Analytics workspace |

---

## Role Definition Reference

Quick reference for all Azure built-in roles used by this solution.

| Role Name | Role Definition ID | Scope |
|-----------|--------------------|-------|
| Storage Blob Data Contributor | `ba92f5b4-2d11-453d-a403-e96b0029c9fe` | Data plane: blobs |
| Storage Blob Data Owner | `b7e6dc6d-f1e8-4753-8033-0f276bb0955b` | Data plane: blobs + containers |
| Storage Blob Data Reader | `2a2b9908-6ea1-4ae2-8e65-a410df84e7d1` | Data plane: read blobs |
| Storage Queue Data Contributor | `974c5e8b-45b9-4653-ba55-5f855dd0fb88` | Data plane: queues |
| Cognitive Services OpenAI User | `5e0bd9bd-7b93-4f28-af87-19fc36ad61bd` | Call OpenAI models |
| Search Index Data Contributor | `8ebe5a00-799e-43f5-93ac-243d3dce84a7` | Data plane: index documents |
| Search Service Contributor | `7ca78c08-252a-4471-8644-bb5ff32d4ba0` | Management: indexes, knowledge bases |
| Contributor | `b24988ac-6180-42a0-ab88-20f7382dd24c` | Create/manage resources |
| User Access Administrator | `18d7d88d-d35e-4fb5-a5c3-7773c20a72d9` | Manage RBAC assignments |
| Cosmos DB Built-in Data Reader | `00000000-0000-0000-0000-000000000001` | Cosmos data plane: read documents |
| Cosmos DB Built-in Data Contributor | `00000000-0000-0000-0000-000000000002` | Cosmos data plane: read + write documents |
