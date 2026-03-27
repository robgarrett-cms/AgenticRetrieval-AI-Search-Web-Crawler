# Tasks: Azure Deployment — Infrastructure, Identity & Code

**Input**: Design documents from `/specs/009-azure-deploy-infra/`
**Prerequisites**: plan.md ✅, spec.md ✅, research.md ✅, data-model.md ✅, quickstart.md ✅

**Tests**: Not requested in spec — no test tasks generated.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story?] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Create the directory structure and parameter file

- [X] T001 Create directory structure: `deploy/infra/` and `deploy/infra/modules/` under repository root
- [X] T002 [P] Create deploy/infra/main.bicepparam with parameters: `location`, `projectName` (default: `'webcrawler'`), `searchSku` (default: `'standard'`), `openAiSku` (default: `'S0'`), `embeddingDeploymentName`, `embeddingModelName`, `embeddingCapacity` (50), `gptDeploymentName`, `gptModelName`, `gptCapacity` (50), `hostingPlanSku` (default: `'FC1'`) per research.md R7

---

## Phase 2: Foundational (Blocking Prerequisites — Bicep Modules)

**Purpose**: Implement all 6 Bicep modules. MUST complete before any user story can be validated.

**⚠️ CRITICAL**: No deployment can run until all modules are wired in main.bicep.

- [X] T003 [P] Create infra/modules/storage.bicep — Storage Account (`Microsoft.Storage/storageAccounts`, Standard_LRS, StorageV2, HTTPS only), blob service, containers `url-input` and `markdown-output`, queue service, queue `url-processing`. Outputs: `storageAccountId`, `storageAccountName`, `blobEndpoint` (from `storageAccount.properties.primaryEndpoints.blob`), `queueEndpoint` (from `storageAccount.properties.primaryEndpoints.queue`), `connectionString` (from `listKeys()`). Use `environment().suffixes.storage` for any URL construction, never hardcode `.core.windows.net`.
- [X] T004 [P] Create infra/modules/appinsights.bicep — Log Analytics Workspace (`Microsoft.OperationalInsights/workspaces`, PerGB2018, 30-day retention) + Application Insights (`Microsoft.Insights/components`, web type, linked to workspace). Outputs: `appInsightsConnectionString` (from `appInsights.properties.ConnectionString`), `appInsightsInstrumentationKey`.
- [X] T005 [P] Create infra/modules/search.bicep — AI Search Service (`Microsoft.Search/searchServices`, `identity.type: 'SystemAssigned'`). Parameters: `location`, `searchServiceName`, `sku`. Outputs: `searchServiceId`, `searchEndpoint` (from `searchService.properties.endpoint`, never hardcoded), `searchPrincipalId` (from `searchService.identity.principalId`).
- [X] T006 [P] Create deploy/infra/modules/foundry.bicep — Azure AI Services Account (`Microsoft.CognitiveServices/accounts`, kind: `AIServices`, `identity.type: 'SystemAssigned'`, `disableLocalAuth: false`, `publicNetworkAccess: 'Enabled'`, `allowProjectManagement: true`) + AI Foundry Project (`Microsoft.CognitiveServices/accounts/projects`) + Embedding Deployment (`Microsoft.CognitiveServices/accounts/deployments`, text-embedding-3-large) + GPT Deployment (gpt-4.1). Model deployments use configurable per-model SKU via `embeddingSkuName` and `gptSkuName` params (GlobalStandard, Standard, DataZoneStandard) to handle quota constraints. Parameters: `location`, `openAiAccountName`, `sku`, `accountKind`, `projectName`, `embeddingDeploymentName`, `embeddingModelName`, `embeddingCapacity`, `embeddingSkuName`, `gptDeploymentName`, `gptModelName`, `gptCapacity`, `gptSkuName`. Outputs: `openAiId`, `openAiEndpoint` (uses `.openai.azure.com` format, not `.cognitiveservices.azure.com`).
- [X] T007 Create infra/modules/functionapp.bicep — App Service Plan (`Microsoft.Web/serverfarms`, configurable SKU via `hostingPlanSku` param: FC1/Y1/EP1, Linux) + Function App (`Microsoft.Web/sites`, kind: `functionapp,linux`, Python 3.11, `identity.type: 'SystemAssigned'`). All 24 app settings per plan.md Application Settings Matrix including `AzureWebJobsStorage` (connection string from storage module), `STORAGE_BLOB_ENDPOINT`, `STORAGE_QUEUE_ENDPOINT`, `AOAI_TOKEN_SCOPE` (default: `https://cognitiveservices.azure.com/.default`). Parameters from: storage, appinsights, search, openai module outputs. Outputs: `functionAppId`, `functionAppPrincipalId`, `functionAppName`, `functionAppUrl`.
- [X] T008 Create infra/modules/rbac.bicep — All 7 RBAC role assignments per plan.md RBAC matrix. Parameters: `functionAppPrincipalId`, `searchPrincipalId`, `storageAccountId`, `searchServiceId`, `openAiId`. Use `guid(principalId, roleDefinitionId, scopeResourceId)` for deterministic, idempotent role assignment names (same inputs = same GUID on re-deploy). Use `subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '<guid>')` for role definition references.
- [X] T009 Create infra/main.bicep — Orchestrator that wires all 6 modules together via implicit dependencies (output→input). Declare all top-level parameters. Compute resource names using naming convention from research.md R8 (e.g., `var storageAccountName = 'st${projectName}${uniqueString(resourceGroup().id)}'` truncated). Define outputs: `functionAppName`, `functionAppUrl`, `storageAccountName`, `searchEndpoint`, `openAiEndpoint`. Note: main.bicep is a resource-group-scoped deployment — the RG must exist before running. RG creation is handled by deploy.ps1 (T010), not Bicep.

**Checkpoint**: `az deployment group create --resource-group rg-webcrawler --template-file infra/main.bicep --parameters infra/main.bicepparam` should succeed and provision all resources with SAMI enabled and RBAC assigned.

---

## Phase 3: User Story 1 — One-Command Infrastructure Deployment (Priority: P1) 🎯 MVP

**Goal**: Single `deploy.ps1` command provisions everything from scratch

**Independent Test**: Run `deploy.ps1` against an empty resource group. Verify all resources created via `az resource list`.

### Implementation for User Story 1

- [X] T010 [US1] Create deploy.ps1 at repository root — PowerShell script with parameters: `-ResourceGroup`, `-Location`, `-ProjectName` (default: `webcrawler`), `-SearchSku`, `-OpenAiSku`, `-EmbeddingCapacity`, `-GptCapacity`, `-HostingPlanSku` (default: `FC1`). Steps: (1) `az group create` (idempotent), (2) `az provider register --namespace Microsoft.EventGrid --wait`, (3) `az deployment group create --template-file infra/main.bicep --parameters` with all params, (4) capture deployment outputs for later steps.
- [ ] T011 [US1] Verify deployment: run `deploy.ps1 -ResourceGroup rg-webcrawler -Location eastus2`, then `az resource list --resource-group rg-webcrawler --output table` shows all 8 resources. Verify `az functionapp identity show` returns SAMI principal ID.

**Checkpoint**: Infrastructure provisioned from scratch with one command (SC-001, US1-AS1, US1-AS2)

---

## Phase 4: User Story 2 — System-Assigned Managed Identity with RBAC (Priority: P1)

**Goal**: All 7 RBAC role assignments are created. No API keys in app settings.

**Independent Test**: `az role assignment list --resource-group rg-webcrawler --output table` shows all 7 roles matching the RBAC matrix.

### Implementation for User Story 2

- [ ] T012 [US2] Verify RBAC after deployment: run `az role assignment list --resource-group rg-webcrawler --output table` and confirm all 7 roles from plan.md RBAC matrix exist with correct principals and scopes
- [ ] T013 [US2] Verify no API keys: run `az functionapp config appsettings list --name func-webcrawler --resource-group rg-webcrawler` and confirm no `SEARCH_API_KEY`, `AOAI_API_KEY`, or similar key-based settings exist. Only `AzureWebJobsStorage` contains a connection string.

**Checkpoint**: RBAC verified, zero API keys in app settings (SC-004, SC-006, US2-AS1, US2-AS3)

---

## Phase 5: User Story 5 — Application Settings Wired (Priority: P1)

**Goal**: All 24 application settings are configured and point to the correct provisioned resources

**Independent Test**: `az functionapp config appsettings list` shows all settings matching the Application Settings Matrix.

### Implementation for User Story 5

- [ ] T014 [US5] Verify all app settings: run `az functionapp config appsettings list --name func-webcrawler --resource-group rg-webcrawler --output table` and confirm all 24 settings from plan.md Application Settings Matrix are present with correct values (endpoints match provisioned resources, hardcoded values match defaults)
- [ ] T015 [US5] Verify GCC-flexible settings: confirm `STORAGE_BLOB_ENDPOINT`, `STORAGE_QUEUE_ENDPOINT`, and `AOAI_TOKEN_SCOPE` are set correctly (commercial defaults for commercial/GCC)

**Checkpoint**: App settings complete and correct (SC-004, US5-AS1, US5-AS2)

---

## Phase 6: User Story 4 — Application Code Deployment (Priority: P2)

**Goal**: Function App source code deployed and all 4 functions visible

**Independent Test**: `az functionapp function list` shows UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery.

### Implementation for User Story 4

- [X] T016 [US4] Add code deployment step to deploy.ps1 — after Bicep deployment succeeds and Function App is HTTP-responsive, create a zip package from repo root using `.funcignore` exclusions (via .NET `ZipFile` to preserve directory structure), then deploy via `az functionapp deployment source config-zip --build-remote true`. Retry up to 3 times with 30s wait between attempts. The `.funcignore` file excludes dev artifacts (deploy/, docs/, specs/, __pycache__/, .venv/, local.settings.json) keeping the package ~70 KB.
- [ ] T017 [US4] Verify code deployment: run the updated `deploy.ps1`, then `az functionapp function list --name func-webcrawler --resource-group rg-webcrawler --output table` should show all 4 functions
- [ ] T018 [US4] Verify SearchQuery endpoint: call `POST /api/search` with `{"question": "test"}` and confirm a valid HTTP response (200 or 503)

**Checkpoint**: Code deployed, all functions live (SC-003, US4-AS1, US4-AS2, US4-AS3)

---

## Phase 7: User Story 3 — Event Grid Subscriptions (Priority: P2)

**Goal**: Blob triggers fire automatically when files are uploaded

**Independent Test**: Upload a `.txt` to `url-input` container → UrlToMarkdown triggers within 30 seconds.

### Implementation for User Story 3

- [X] T019 [US3] Add Event Grid subscription creation to deploy.ps1 — after code deployment and Function App startup: (1) wait up to 60 seconds for the Function App to start and generate system keys (poll `az functionapp keys list` until `blobs_extension` key is non-null), (2) fetch blob extension key via `az functionapp keys list --name <funcApp> --resource-group <rg> --query systemKeys.blobs_extension`, (3) create Event Grid system topic on the Storage Account via `az eventgrid system-topic create`, (4) create subscription for `url-input` container blob-created events → UrlToMarkdown webhook URL with the blob extension key, (5) create subscription for `markdown-output` container blob-created events → MarkdownToSearchIndex webhook URL. Use `--subject-begins-with /blobServices/default/containers/<container>` for filtering. All commands should be idempotent (use `--name` for system topic and subscriptions to allow re-runs).
- [ ] T020 [US3] Verify Event Grid subscriptions: run `az eventgrid system-topic event-subscription list` and confirm both subscriptions exist with correct endpoints and filters
- [ ] T021 [US3] End-to-end test: upload a `.txt` file to `url-input` container via `az storage blob upload --auth-mode login`. Verify UrlToMarkdown triggers (check Function App logs via `az functionapp log tail`)

**Checkpoint**: Blob triggers working end-to-end (SC-002, US3-AS1, US3-AS2, US3-AS3)

---

## Phase 8: Teardown Script

**Purpose**: Full purge capability for clean re-deployment

- [X] T022 Create deploy/teardown.ps1 — PowerShell script with parameter: `-ResourceGroup`. Steps: (1) discover all resources in the RG, (2) delete resources individually in dependency order (Event Grid → Web → Plans → CogServices projects → CogServices accounts → Search → AppInsights → Log Analytics → Storage), (3) `az group delete --yes --no-wait`, (4) poll `az group exists` until deleted, (5) purge soft-deleted Cognitive Services resources via `az cognitiveservices account purge`.
- [ ] T023 Verify teardown: run `deploy/teardown.ps1 -ResourceGroup rg-webcrawler`. Verify `az group exists --name rg-webcrawler` returns false and `az cognitiveservices account list-deleted` does not include the OpenAI resource.

---

## Phase 9: Polish & Cross-Cutting Concerns

**Purpose**: Idempotency verification and final validation

- [ ] T024 Verify idempotency: run `deploy.ps1` twice in a row on the same resource group. Confirm second run produces no errors and existing data (blobs, indexed documents) is preserved (SC-005)
- [ ] T025 Run full quickstart.md validation: execute all 6 verification steps end-to-end per quickstart.md and confirm all pass
- [ ] T026 Verify Bicep uses `environment()` and ARM property refs: audit all 6 Bicep modules to confirm no hardcoded DNS suffixes (`.windows.net`, `.core.windows.net`, `.azure.com`). All endpoints must come from resource property references or `environment().suffixes.*`. Also verify Python code uses env-var-based endpoints (`STORAGE_BLOB_ENDPOINT`, `STORAGE_QUEUE_ENDPOINT`, `AOAI_TOKEN_SCOPE`) — already implemented in blob_service.py, embedding_service.py, enrichment_service.py.
- [X] T027 [US4] Create `.funcignore` at repo root — exclusion patterns for zip packaging: `__azurite*`, `__blobstorage__/`, `__pycache__/`, `deploy/`, `docs/`, `specs/`, `.specify/`, `.git/`, `.github/`, `.vscode/`, `README.md`, `LICENSE`, `.azure/`, `azure.yaml`, `local.settings.json`, `local.settings.sample.json`, `.venv/`, `.venv311/`. Only runtime files are packaged: `function_app.py`, `host.json`, `requirements.txt`, `managers/`, `models/`, `prompts/`, `services/`.
- [X] T028 [US4] Create `azure.yaml` at repo root — azd service descriptor for future `azd up` adoption. Defines service `api` with `project: .`, `language: python`, `host: function`, `infra.path: deploy/infra`. Not used by current deploy.ps1 zip deploy path.
- [X] T029 Add `.azure/` to `.gitignore` — prevents azd environment local state from being committed.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies — can start immediately
- **Foundational (Phase 2)**: Depends on Phase 1 — BLOCKS all user stories
- **US1 (Phase 3)**: Depends on Phase 2 (all Bicep modules must exist)
- **US2 (Phase 4)**: Depends on Phase 3 (deployment must have run)
- **US5 (Phase 5)**: Depends on Phase 3 (deployment must have run)
- **US4 (Phase 6)**: Depends on Phase 3 (infra must exist for code deploy)
- **US3 (Phase 7)**: Depends on Phase 6 (code must be deployed for webhook key)
- **Teardown (Phase 8)**: Independent — can be built any time after Phase 1
- **Polish (Phase 9)**: Depends on all user story phases

### Within Foundational Phase

- T003, T004, T005, T006 can all run in parallel (independent modules)
- T007 depends on knowing outputs from T003, T004, T005, T006 (references their output shapes)
- T008 depends on knowing principal IDs from T005, T006, T007
- T009 depends on ALL modules (T003–T008) existing

### Parallel Opportunities

```
Phase 2 parallel batch:
  T003 (storage.bicep)  ──┐
  T004 (appinsights.bicep)┤
  T005 (search.bicep)     ├── all parallel (independent files)
  T006 (foundry.bicep)    ┘
Then sequential:
  T007 (functionapp.bicep) → T008 (rbac.bicep) → T009 (main.bicep)

Phase 3–5 after deployment:
  T012 (verify RBAC)     ──┐
  T014 (verify settings)   ├── parallel (read-only verification)
  T015 (verify GCC settings)┘
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup (T001–T002)
2. Complete Phase 2: Foundational Bicep modules (T003–T009)
3. Complete Phase 3: deploy.ps1 + verify deployment (T010–T011)
4. **STOP and VALIDATE**: `az resource list` shows all resources, SAMI enabled

### Incremental Delivery

1. Setup + Foundational → Bicep modules ready
2. US1 (deploy.ps1) → Infrastructure provisioned (MVP!)
3. US2 + US5 → RBAC + settings verified
4. US4 → Code deployed, functions live
5. US3 → Event Grid wired, pipeline auto-triggers
6. Teardown → Clean purge capability
7. Polish → Idempotency + quickstart validated

---

## Notes

- **6 Bicep modules + 2 scripts** = total deliverables
- **deploy.ps1** is the single entry point: infra + code + Event Grid in sequence
- **Bicep modules use implicit dependencies** — no `dependsOn` needed when output→input wiring creates the dependency
- All endpoints from ARM property references — **never hardcode DNS suffixes** (GCC/GCC High compatible)
- `AzureWebJobsStorage` = connection string (sole exception to no-secrets rule)
- Event Grid created post-deploy via CLI (not Bicep) to avoid webhook key race condition
- `--build remote` flag on zip deploy for correct Linux pip install
- `.funcignore` controls zip package contents — excludes dev artifacts, keeps package ~70 KB
- `azure.yaml` exists for future `azd up` adoption but is not used by current deploy path
- Per-model deployment SKU (`EmbeddingSkuName`, `GptSkuName`) configurable for quota flexibility
- Commit after each phase checkpoint
