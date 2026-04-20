---
title: Prerequisites & Pre-Flight Check
description: Local tools, Azure permissions, and pre-deployment validation for the AgenticRetrieval-AI-Search-Web-Crawler solution
authors: Kidambi, TJ
ms.date: 2026-04-20
ms.topic: how-to
keywords:
  - prerequisites
  - pre-flight
  - azure deployment
  - permissions
  - capacity
---

# Prerequisites & Pre-Flight Check

This document covers everything that must be in place **before** running the
deployment for the AgenticRetrieval-AI-Search-Web-Crawler solution:

- Local tools and versions
- Azure subscription and RBAC permissions
- What the deployment will create
- How to run and interpret the `pre-flight.ps1` script

Once every check passes, return to the [Azure Deployment Guide](azure-deployment.md)
to run the deployment.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
   - [1.1 Local tools](#11-local-tools)
   - [1.2 Azure subscription & permissions](#12-azure-subscription--permissions)
   - [1.3 What the deployment creates](#13-what-the-deployment-creates)
2. [Clone the Repository](#2-clone-the-repository)
3. [Run the Pre-Flight Check](#3-run-the-pre-flight-check)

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

- **READY TO DEPLOY** — proceed to the [Azure Deployment Guide](azure-deployment.md).
- **READY WITH WARNINGS** — review the listed warnings; deployment will likely succeed.
- **NOT READY** — resolve the listed failures before deploying. Try a different region
  if capacity checks fail.

> **Tip:** Good candidate regions: **centralus**, **westus2**, **westus3**,
> **southcentralus**.  Run the script against several regions to find one with full
> capacity.

---

## Next Steps

Once the pre-flight check reports **READY TO DEPLOY**, continue to the
[Azure Deployment Guide](azure-deployment.md) to run the deployment.
