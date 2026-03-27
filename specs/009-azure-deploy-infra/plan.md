# Implementation Plan: Azure Deployment — Replace func publish with zip deploy

**Branch**: `009-azure-deploy-infra` | **Date**: 2026-03-27 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/009-azure-deploy-infra/spec.md` + user request to replace `func azure functionapp publish` with a reliable deployment method using remote build.

## Summary

Replace the fragile `func azure functionapp publish --build remote --python` code deployment step in `deploy.ps1` with `az functionapp deployment source config-zip --build-remote true` using a `.funcignore`-based zip package. The original approach hit a known bug in Azure Functions Core Tools v4.8.0 (`System.ArgumentException: Destination is too short`). An intermediate attempt with `azd deploy` was abandoned because it requires `azd provision` context (incompatible with standalone Bicep deployments). The final approach uses Azure CLI zip deploy with `.funcignore` for package exclusions and .NET `ZipFile` for directory-structure-preserving zip creation. All other steps (Bicep infrastructure, Event Grid subscriptions, warm-up, system key retrieval) remain unchanged. `azure.yaml` and `.funcignore` were created — `.funcignore` is actively used by the zip packaging; `azure.yaml` exists for future `azd up` adoption but is not used by the current deploy path.

## Technical Context

**Language/Version**: Bicep (IaC) + PowerShell (deploy script) + Python 3.11 (app code)
**Primary Dependencies**: Azure CLI (`az`), Bicep CLI (bundled with `az`)
**Storage**: Azure Blob Storage + Azure Queue Storage (provisioned by existing Bicep modules)
**Testing**: Manual end-to-end (deploy → upload .txt → verify pipeline → query `/api/search`)
**Target Platform**: Azure (Flex Consumption Function App, Python 3.11, Linux). Also Y1/EP1 for GCC regions.
**Project Type**: Infrastructure-as-Code deployment for serverless web-service
**Performance Goals**: Full deployment (infra + code + events) in under 15 minutes
**Constraints**: Deployer must have Owner or User Access Administrator role; Event Grid resource provider must be registered; region must support AI Search agentic retrieval + Azure OpenAI gpt-4.1/text-embedding-3-large
**Scale/Scope**: 3 new files, 1 modified file, ~30 lines changed in deploy.ps1

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | No change to triggers or function_app.py. Event Grid subscriptions remain in deploy.ps1 post-deploy step. |
| II. Python V2 Programming Model | ✅ PASS | No change to Python code. azd deploy packages the same code with remote build on Python 3.11 Linux. |
| III. Managed Identity & Secure Configuration | ✅ PASS | No secrets added or changed. `AzureWebJobsStorage` connection string remains the sole exception (existing). `.funcignore` prevents `local.settings.json` from being packaged. |
| IV. Minimal Dependencies | ✅ PASS | Uses Azure CLI only for deployment. No new Python packages. Net zero runtime dependency change. |
| V. Logging & Observability | ✅ PASS | No change to logging or Application Insights wiring. |
| VI. SOLID Principles | ✅ PASS | Single Responsibility: `azure.yaml` describes deployment, `.funcignore` describes packaging — each file has one job. deploy.ps1 Step 4 is cohesive (code deployment only). |
| VII. DRY | ✅ PASS | No logic duplication introduced. |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | Retry loop (3 attempts, 30s between) preserved in deploy.ps1 for azd deploy. |
| IX. Thread-Safety & Concurrency | N/A | Infrastructure/deployment concern, not application code. |
| X. Client Caching | N/A | Infrastructure/deployment concern, not application code. |

**Gate result**: ALL PASS. Proceed to Phase 0.

## Project Structure

### Documentation (this feature)

```text
specs/009-azure-deploy-infra/
├── plan.md              # This file
├── research.md          # Phase 0 output — resolves azd deploy specifics
├── data-model.md        # Phase 1 output — file inventory + azd env variable mapping
├── quickstart.md        # Phase 1 output — deploy + teardown commands
├── contracts/           # Phase 1 output — azd deploy contract
└── tasks.md             # Phase 2 output (/speckit.tasks command)
```

### Source Code (repository root)

```text
├── azure.yaml                    # NEW: azd service descriptor (unused by current deploy path; for future azd adoption)
├── .funcignore                   # NEW: deploy package exclusions (used by zip packaging in deploy.ps1)
├── function_app.py               # UNCHANGED: 4 Azure Functions
├── host.json                     # UNCHANGED: concurrency config
├── requirements.txt              # UNCHANGED: Python deps (remote build installs)
├── deploy/
│   ├── deploy.ps1                # MODIFIED: Step 4 uses az functionapp deployment source config-zip instead of func publish
│   ├── teardown.ps1              # UNCHANGED
│   └── infra/
│       ├── main.bicep            # UNCHANGED: outputs functionAppName (azd-compatible)
│       ├── main.bicepparam       # UNCHANGED
│       └── modules/
│           ├── appinsights.bicep # UNCHANGED
│           ├── functionapp.bicep # UNCHANGED
│           ├── foundry.bicep     # MODIFIED: added embeddingSkuName/gptSkuName per-model SKU params
│           ├── rbac.bicep        # UNCHANGED
│           ├── search.bicep      # UNCHANGED
│           └── storage.bicep     # UNCHANGED
├── managers/                     # UNCHANGED
├── models/                       # UNCHANGED
├── prompts/                      # UNCHANGED
├── services/                     # UNCHANGED
└── docs/
    └── local-development-and-deployment.md  # MODIFIED: updated prerequisites
```

**Structure Decision**: Existing `deploy/infra/` Bicep structure is preserved. `azure.yaml` goes at repo root (azd convention). `.funcignore` goes at repo root (Functions convention). No files are moved or renamed.

## Post-Design Constitution Re-Check

*Re-evaluated after Phase 1 design artifacts are complete.*

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | ✅ PASS | No change to triggers. Event Grid subscriptions remain in deploy.ps1 Step 6. |
| II. Python V2 Programming Model | ✅ PASS | No change to Python code. azd deploy packages same code with remote build. |
| III. Managed Identity & Secure Configuration | ✅ PASS | `.funcignore` prevents `local.settings.json` (with its storage account key) from being packaged. No new secrets introduced. |
| IV. Minimal Dependencies | ✅ PASS | Uses Azure CLI (`az`) only for deployment. Net zero runtime dependency change. |
| V. Logging & Observability | ✅ PASS | No change. azd deploy output is streamed to console in deploy.ps1 (same as func publish was). |
| VI. SOLID Principles | ✅ PASS | `azure.yaml` has one job (service mapping). `.funcignore` has one job (exclusions). deploy.ps1 Step 4 is cohesive. |
| VII. DRY | ✅ PASS | No duplication. azd env variables are set once and consumed by azd deploy. |
| VIII. Resilience & Rate-Limit Protection | ✅ PASS | 3-attempt retry loop with 30s delay preserved in deploy.ps1 for azd deploy. |
| IX. Thread-Safety & Concurrency | N/A | Infrastructure/deployment concern. |
| X. Client Caching | N/A | Infrastructure/deployment concern. |

**Post-design gate result**: ALL PASS. Proceed to task generation.
