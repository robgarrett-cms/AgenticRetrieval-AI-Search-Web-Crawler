# Feature Specification: Azure Deployment — Infrastructure, Identity & Code

**Feature Branch**: `009-azure-deploy-infra`
**Created**: 2026-03-25
**Status**: Draft
**Input**: User description: "Deploy the whole solution, including infra, event subscriptions, source code. Ensure the function app, Azure Foundry and Search use system assigned identity (SAMI). Also include correct RBAC roles."

## User Scenarios & Testing *(mandatory)*

### User Story 1 — One-Command Infrastructure Deployment (Priority: P1)

As a developer, I need to provision all Azure resources (Function App, Storage Account, AI Search, Azure AI Foundry / OpenAI, Application Insights) with a single deployment command so that the entire backend is ready to receive URL files, process them, index content, and answer queries.

**Why this priority**: Without infrastructure, nothing else works. This is the foundation for all other stories.

**Independent Test**: Run the deployment command against an empty resource group. Verify all resources are created and the Function App is accessible via its default URL.

**Acceptance Scenarios**:

1. **Given** an empty Azure resource group and valid subscription, **When** the deployment command is executed, **Then** all required resources are provisioned: Function App (Flex Consumption, Python 3.11, Linux), Storage Account (blob containers + queue), AI Search service, Azure OpenAI / AI Foundry account with model deployments, and Application Insights.
2. **Given** a successful infrastructure deployment, **When** the resources are inspected in the Azure Portal, **Then** each resource has system-assigned managed identity (SAMI) enabled where applicable (Function App, AI Search, AI Foundry).
3. **Given** a successful deployment, **When** the deployment is re-run (idempotent), **Then** no errors occur and existing resources are updated in place without data loss.

---

### User Story 2 — System-Assigned Managed Identity with Least-Privilege RBAC (Priority: P1)

As a security-minded operator, I need all service-to-service authentication to use system-assigned managed identity (SAMI) with least-privilege RBAC role assignments so that no API keys or connection strings are stored in application settings.

**Why this priority**: The constitution (Principle III) mandates managed identity and no secrets in code. RBAC assignments must be correct for the pipeline to function.

**Independent Test**: After deployment, verify the Function App can read/write blobs, send queue messages, call Azure OpenAI embeddings + GPT, create/query AI Search indexes, and query knowledge bases — all without any API keys in app settings.

**Acceptance Scenarios**:

1. **Given** the Function App's SAMI, **When** RBAC role assignments are inspected, **Then** it has: Storage Blob Data Contributor on the Storage Account, Storage Queue Data Contributor on the Storage Account, Cognitive Services OpenAI User on the Azure OpenAI / AI Foundry resource, Search Index Data Contributor on the AI Search service, and Search Service Contributor on the AI Search service.
2. **Given** the AI Search service's SAMI, **When** RBAC role assignments are inspected, **Then** it has: Cognitive Services OpenAI User on the Azure OpenAI / AI Foundry resource (for integrated vectorization if used), and Storage Blob Data Reader on the Storage Account (if search needs to read blobs directly).
3. **Given** the deployment is complete, **When** application settings are inspected, **Then** no API keys, connection strings, or secrets appear for Azure OpenAI, AI Search, or application-level storage operations — only resource names, endpoints, and identity-based references. `AzureWebJobsStorage` connection string is the sole exception (required by the Functions host runtime).

---

### User Story 3 — Event Grid Subscriptions for Blob Triggers (Priority: P2)

As a developer, I need Event Grid subscriptions automatically created for the two blob-triggered functions (UrlToMarkdown on `url-input` container, MarkdownToSearchIndex on `markdown-output` container) so that uploading a file triggers the processing pipeline end-to-end without manual Azure Portal configuration.

**Why this priority**: Without event subscriptions, blob triggers don't fire. This is required for the pipeline to work but depends on infrastructure existing first.

**Independent Test**: After deployment, upload a `.txt` file to the `url-input` blob container. Verify the UrlToMarkdown function triggers automatically within 30 seconds.

**Acceptance Scenarios**:

1. **Given** the deployed infrastructure, **When** Event Grid subscriptions are inspected, **Then** two subscriptions exist: one for `url-input` container blob creation events → UrlToMarkdown function webhook, and one for `markdown-output` container blob creation events → MarkdownToSearchIndex function webhook.
2. **Given** the event subscriptions are active, **When** a `.txt` file is uploaded to the `url-input` container, **Then** the UrlToMarkdown function is triggered within 30 seconds.
3. **Given** the event subscriptions are active, **When** a `.md` file appears in the `markdown-output` container (written by ProcessSingleUrl), **Then** the MarkdownToSearchIndex function is triggered within 30 seconds.

---

### User Story 4 — Application Code Deployment (Priority: P2)

As a developer, I need the Function App source code and dependencies deployed to the provisioned Function App so that all four functions (UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery) are live and callable.

**Why this priority**: Infrastructure without code is inert. Code deployment must follow infrastructure provisioning.

**Independent Test**: After code deployment, call the SearchQuery HTTP endpoint with a test question. Verify a 200 response (or 503 if no content indexed yet).

**Acceptance Scenarios**:

1. **Given** the infrastructure is provisioned, **When** the code deployment command is executed, **Then** all Python source files, requirements.txt dependencies, and host.json configuration are deployed to the Function App.
2. **Given** the code is deployed, **When** the Function App's function list is inspected (via Azure Portal or CLI), **Then** all four functions appear: UrlToMarkdown, ProcessSingleUrl, MarkdownToSearchIndex, SearchQuery.
3. **Given** the code is deployed, **When** the SearchQuery endpoint is called with a POST request, **Then** a valid HTTP response is returned (200 with answer or 503 if no content indexed yet).

---

### User Story 5 — Application Settings Wired to Provisioned Resources (Priority: P1)

As a developer, I need the Function App's application settings automatically configured with the correct resource names, endpoints, container names, and deployment names so that the code can find all dependent services without manual configuration.

**Why this priority**: Even with infrastructure and code deployed, the app won't work unless settings point to the correct resources.

**Independent Test**: After deployment, inspect the Function App's application settings. Verify all required settings are present and match the provisioned resource names.

**Acceptance Scenarios**:

1. **Given** the deployment is complete, **When** application settings are inspected, **Then** the following settings exist and reference the correct provisioned resources: `STORAGE_ACCOUNT_NAME`, `INPUT_CONTAINER_NAME` (url-input), `OUTPUT_CONTAINER_NAME` (markdown-output), `URL_QUEUE_NAME` (url-processing), `SEARCH_ENDPOINT`, `SEARCH_INDEX_NAME`, `KNOWLEDGE_SOURCE_NAME`, `KNOWLEDGE_BASE_NAME`, `AOAI_ENDPOINT`, `AOAI_EMBEDDING_DEPLOYMENT`, `AOAI_EMBEDDING_MODEL`, `AOAI_GPT_DEPLOYMENT`, `AOAI_GPT_MODEL`, `CHUNK_MAX_TOKENS`, `CHUNK_OVERLAP_TOKENS`, `REASONING_EFFORT`.
2. **Given** the application settings reference identity-based connections for application services, **When** `AzureWebJobsStorage` is inspected, **Then** it contains a connection string for the host runtime (this is expected — identity-based host storage does not work reliably). All other service-to-service auth (Azure OpenAI, AI Search, blob data, queue messages) uses `DefaultAzureCredential` with no API keys.

---

### Edge Cases

- What happens if the resource group already contains partially deployed resources from a previous failed run?
- What happens if the AI Search service is in a region that doesn't support knowledge bases / agentic retrieval?
- What happens if the Azure OpenAI model deployment (gpt-4.1, text-embedding-3-large) is not available in the selected region?
- What happens if the subscription quota for the selected SKU/region is exceeded?
- What happens if Event Grid resource provider is not registered in the subscription?
- What happens when deploying to Azure GCC — are all required services (AI Search agentic retrieval, Azure OpenAI gpt-4.1) available in the target GCC region?
- What happens if Flex Consumption plan is not available in the target region?

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The deployment MUST provision all Azure resources: Resource Group (if not existing), Storage Account (with `url-input` and `markdown-output` blob containers + `url-processing` queue), Azure AI Search service, Azure OpenAI / AI Foundry account (with `text-embedding-3-large` and `gpt-4.1` model deployments), Function App (Flex Consumption plan, Python 3.11, Linux), and Application Insights.
- **FR-002**: The Function App MUST have system-assigned managed identity (SAMI) enabled.
- **FR-003**: The AI Search service MUST have system-assigned managed identity (SAMI) enabled.
- **FR-004**: The Azure OpenAI / AI Foundry resource MUST have system-assigned managed identity (SAMI) enabled.
- **FR-005**: The Function App's SAMI MUST be assigned the following RBAC roles:
  - Storage Blob Data Contributor on the Storage Account
  - Storage Queue Data Contributor on the Storage Account
  - Cognitive Services OpenAI User on the Azure OpenAI / AI Foundry resource
  - Search Index Data Contributor on the AI Search service
  - Search Service Contributor on the AI Search service
- **FR-006**: The AI Search service's SAMI MUST be assigned the following RBAC roles:
  - Cognitive Services OpenAI User on the Azure OpenAI / AI Foundry resource
  - Storage Blob Data Reader on the Storage Account
- **FR-007**: Event Grid subscriptions MUST be created for blob-created events on `url-input` container (→ UrlToMarkdown) and `markdown-output` container (→ MarkdownToSearchIndex).
- **FR-008**: The Function App source code and dependencies MUST be deployable via a single command. Code deployment uses `az functionapp deployment source config-zip --build-remote true` with a `.funcignore`-based zip package.
- **FR-009**: All application settings MUST be configured on the Function App referencing the provisioned resources — no manual portal configuration required.
- **FR-010**: No API keys, connection strings, or secrets MUST appear in application settings for Azure OpenAI, AI Search, or application-level blob/queue operations — only resource names, endpoints, and identity-based references. The exception is `AzureWebJobsStorage` which uses a connection string for the Functions host runtime (identity-based host storage is unreliable).
- **FR-011**: The deployment MUST be idempotent — re-running the deployment updates resources in place without data loss.
- **FR-012**: The deployment MUST be executable from a developer's local machine or CI/CD pipeline.
- **FR-013**: The deployment MUST work in both Azure Commercial and Azure GCC environments. GCC uses the same commercial endpoints (`.azure.com`, `.core.windows.net`). Storage endpoints and token scopes MUST be parameterized via environment variables for future GCC High support, but defaults MUST be commercial values.
- **FR-014**: The Function App hosting plan MUST be configurable (Flex Consumption, Consumption, Elastic Premium) to accommodate regions where Flex Consumption is unavailable (e.g., GCC).
- **FR-015**: The Azure OpenAI model deployment SKU MUST be configurable per model (GlobalStandard, Standard, DataZoneStandard) via `EmbeddingSkuName` and `GptSkuName` parameters to accommodate subscription quota constraints. The Azure OpenAI model deployment **TPM capacity** MUST also be configurable via `EmbeddingCapacity` and `GptCapacity` parameters (in thousands of TPM). Default capacity MUST be **200** (200K TPM) for both `text-embedding-3-large` and `gpt-4.1` to provide headroom for the parallel indexing pipeline. Pre-flight validation MUST verify regional quota availability for the requested capacity.
- **FR-016**: The Azure AI Search service MUST default to **`replicaCount: 2`** (the documented minimum for the read SLA and the zone-redundancy minimum) and **`partitionCount: 1`** (Standard SKU = 25 GB per partition; partition increase is only required when index storage approaches the limit). Both MUST be configurable via `SearchReplicaCount` and `SearchPartitionCount` deploy parameters with `@minValue(1) @maxValue(12)` validation.
- **FR-017**: When the hosting plan is Flex Consumption (`FC1`), the Function App MUST configure `scaleAndConcurrency.alwaysReady: [{ name: 'http', instanceCount: 2 }]` to eliminate cold start on `/api/search` and `/api/ping`. Two always-ready instances is the zone-redundancy minimum and survives a single-instance recycle without a user-visible cold start. Background triggers (queue, blob, timer) intentionally remain on-demand to keep idle cost at zero.
- **FR-018**: The Function App MUST register a native warmup trigger (`@app.warm_up_trigger`) that fires on Flex Consumption / Premium scale-out events **before** user traffic is routed to the new instance. The handler MUST pre-initialize the cached `KnowledgeBaseRetrievalClient` (TLS handshake + bearer-token cache) and touch `SearchIndexClient.get_index_statistics()` so the first user request on the new instance does not pay the cold TLS + token-acquisition cost. The trigger is a no-op on Consumption (Y1) plans \u2014 the runtime ignores the binding.
- **FR-019**: The deployment MUST pin `azure-search-documents==11.7.0b2`. The 12.0.0 GA release dropped the agentic-retrieval preview classes (`KnowledgeBase`, `KnowledgeRetrievalLowReasoningEffort`, etc.) used by this solution. Migration to a newer SDK requires coordinated source updates and is out of scope for this spec.

### Key Entities

- **Resource Group**: The Azure container for all provisioned resources.
- **Storage Account**: Hosts blob containers (url-input, markdown-output) and queue (url-processing). Used by the Function App for blob storage and message queuing.
- **Function App**: The Azure Functions host running the 4 Python functions. Flex Consumption plan, Python 3.11, Linux.
- **AI Search Service**: Hosts the search index, knowledge source, and knowledge base for agentic retrieval queries.
- **Azure OpenAI / AI Foundry**: Hosts the embedding model (text-embedding-3-large) and GPT model (gpt-4.1) used for document enrichment and agentic retrieval.
- **Application Insights**: Telemetry and monitoring for the Function App.
- **Event Grid Subscription**: Connects blob-created events on storage containers to Function App webhook endpoints.
- **RBAC Role Assignment**: Links a managed identity (SAMI) principal to a role definition scoped to a specific resource.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A developer can deploy the entire solution (infra + code + settings + events) from scratch with a single command sequence, completing in under 15 minutes.
- **SC-002**: After deployment, uploading a `.txt` file to the `url-input` container triggers the full pipeline (URL fetch → markdown → index) without any manual configuration.
- **SC-003**: After deployment, sending a SearchQuery POST request returns a valid response (200 with answer or 503 if no content yet).
- **SC-004**: Zero API keys for Azure OpenAI, AI Search, or application-level storage operations appear in the Function App's application settings — all application authentication is via system-assigned managed identity. `AzureWebJobsStorage` connection string is the sole exception (required by the Functions host runtime).
- **SC-005**: Re-running the deployment on an already-deployed environment produces no errors and preserves existing data (blobs, indexed documents).
- **SC-006**: All RBAC role assignments are verifiable via `az role assignment list` and match the least-privilege roles specified in FR-005 and FR-006.

## Assumptions

- The target Azure subscription has sufficient quotas for the selected SKUs (Function App Flex Consumption, AI Search Standard, Azure OpenAI gpt-4.1 and text-embedding-3-large).
- The Event Grid resource provider is registered in the subscription.
- The deployer has Owner or User Access Administrator role on the resource group (required to create RBAC role assignments).
- The AI Search service supports knowledge bases / agentic retrieval in the selected region.
- The Azure OpenAI resource supports gpt-4.1 and text-embedding-3-large deployments in the selected region.
- Infrastructure-as-Code tooling choice (Bicep, Terraform, or azd) is determined during the planning phase — the spec is tool-agnostic.
- The deployment must work in Azure Commercial and Azure GCC (which shares commercial infrastructure and endpoints). GCC High / DoD (.us endpoints) support is via parameter overrides but not the primary target.

## Clarifications

### Session 2026-03-26

- Q: Should AI Search default to basic or standard SKU? → A: `standard2` — basic does not support knowledge bases / agentic retrieval. Standard2 provides higher throughput and partition support.
- Q: How should search endpoint be constructed in Bicep? → A: Use `'https://${name}.search.windows.net'` — the Search endpoint pattern is the same for commercial and GCC. No `environment()` property exists for search endpoints.
