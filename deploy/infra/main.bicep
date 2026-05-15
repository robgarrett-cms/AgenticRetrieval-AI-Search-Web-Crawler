// ---------------------------------------------------------------------------
// main.bicep — Orchestrator for all infrastructure modules
// ---------------------------------------------------------------------------

@description('Azure region for all resources')
param location string = resourceGroup().location

@description('Base name for resource naming convention')
param projectName string = 'webcrawler'

@description('AI Search SKU')
param searchSku string = 'standard'

@description('AI Search replica count. Minimum 2 for query HA + read SLA.')
@minValue(1)
@maxValue(12)
param searchReplicaCount int = 2

@description('AI Search partition count.')
@minValue(1)
@maxValue(12)
param searchPartitionCount int = 1

@description('Azure OpenAI SKU')
param openAiSku string = 'S0'

@description('Embedding model deployment name')
param embeddingDeploymentName string = 'text-embedding-3-large'

@description('Embedding model name')
param embeddingModelName string = 'text-embedding-3-large'

@description('Embedding model TPM capacity (in thousands). Default 200 = 200K TPM. Tune via -EmbeddingCapacity; verify regional quota with pre-flight.ps1.')
param embeddingCapacity int = 200

@description('GPT model deployment name')
param gptDeploymentName string = 'gpt-4.1'

@description('GPT model name')
param gptModelName string = 'gpt-4.1'

@description('GPT model TPM capacity (in thousands). Default 200 = 200K TPM. Tune via -GptCapacity; verify regional quota with pre-flight.ps1.')
param gptCapacity int = 200

@description('Cognitive Services account kind: OpenAI or AIServices (AI Foundry)')
param accountKind string = 'AIServices'

@description('AI Foundry project name')
param foundryProjectName string = '${projectName}project'

@description('Hosting plan SKU: FC1 (Flex Consumption), Y1 (Consumption), EP1 (Elastic Premium)')
param hostingPlanSku string = 'FC1'

@description('JSON array of seed domain URLs for crawling')
param crawlDomains string = '["https://example.com"]'

@description('Maximum crawl depth (0 = seed page only)')
param crawlMaxDepth int = 4

@description('Delay in seconds between requests to the same domain')
param crawlDelaySeconds string = '1.0'

@description('Maximum number of URLs to process per domain per crawl')
param crawlMaxUrls int = 800

@description('Embedding deployment SKU name (GlobalStandard, Standard, DataZoneStandard)')
param embeddingSkuName string = 'GlobalStandard'

@description('GPT deployment SKU name (GlobalStandard, Standard, DataZoneStandard)')
param gptSkuName string = 'GlobalStandard'

@description('NCRONTAB schedule for automatic ingestion (default: every 6 hours)')
param ingestionSchedule string = '0 0 */6 * * *'

// ---------------------------------------------------------------------------
// Resource naming (per research.md R8)
// ---------------------------------------------------------------------------
@description('4-char suffix for resource names. Auto-generated if not provided.')
param suffix string = take(uniqueString(utcNow()), 4)

// Storage account names: 3-24 chars, lowercase alphanumeric only (no hyphens)
var cleanProjectName = replace(projectName, '-', '')
var storageAccountName = toLower('st${take(cleanProjectName, 16)}${suffix}')
var functionAppName = 'func-${projectName}-${suffix}'
var appServicePlanName = 'asp-${projectName}-${suffix}'
var searchServiceName = 'srch-${projectName}-${suffix}'
var openAiAccountName = 'oai-${projectName}-${suffix}'
var appInsightsName = 'appi-${projectName}-${suffix}'
var logAnalyticsName = 'log-${projectName}-${suffix}'
var cosmosDbAccountName = 'cosmos-${projectName}-${suffix}'

// ---------------------------------------------------------------------------
// Module deployments — implicit dependencies via output→input wiring
// ---------------------------------------------------------------------------

module cosmosDb 'modules/cosmosdb.bicep' = {
  name: 'cosmosdb'
  params: {
    location: location
    cosmosDbAccountName: cosmosDbAccountName
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage'
  params: {
    location: location
    storageAccountName: storageAccountName
  }
}

module appInsights 'modules/appinsights.bicep' = {
  name: 'appinsights'
  params: {
    location: location
    logAnalyticsName: logAnalyticsName
    appInsightsName: appInsightsName
  }
}

module search 'modules/search.bicep' = {
  name: 'search'
  params: {
    location: location
    searchServiceName: searchServiceName
    sku: searchSku
    replicaCount: searchReplicaCount
    partitionCount: searchPartitionCount
  }
}

module openAi 'modules/foundry.bicep' = {
  name: 'openai'
  params: {
    location: location
    openAiAccountName: openAiAccountName
    sku: openAiSku
    accountKind: accountKind
    projectName: foundryProjectName
    embeddingDeploymentName: embeddingDeploymentName
    embeddingModelName: embeddingModelName
    embeddingCapacity: embeddingCapacity
    gptDeploymentName: gptDeploymentName
    gptModelName: gptModelName
    gptCapacity: gptCapacity
    embeddingSkuName: embeddingSkuName
    gptSkuName: gptSkuName
  }
}

module functionApp 'modules/functionapp.bicep' = {
  name: 'functionapp'
  params: {
    location: location
    functionAppName: functionAppName
    appServicePlanName: appServicePlanName
    hostingPlanSku: hostingPlanSku
    storageAccountName: storage.outputs.storageAccountName
    storageConnectionString: storage.outputs.connectionString
    storageBlobEndpoint: storage.outputs.blobEndpoint
    storageQueueEndpoint: storage.outputs.queueEndpoint
    appInsightsConnectionString: appInsights.outputs.appInsightsConnectionString
    searchEndpoint: search.outputs.searchEndpoint
    openAiEndpoint: openAi.outputs.openAiEndpoint
    embeddingDeploymentName: embeddingDeploymentName
    embeddingModelName: embeddingModelName
    gptDeploymentName: gptDeploymentName
    gptModelName: gptModelName
    crawlDomains: crawlDomains
    crawlMaxDepth: crawlMaxDepth
    crawlDelaySeconds: crawlDelaySeconds
    crawlMaxUrls: crawlMaxUrls
    crawlDiscoveryTimeoutSeconds: 300
    cosmosEndpoint: cosmosDb.outputs.cosmosEndpoint
    cosmosDatabaseName: cosmosDb.outputs.cosmosDatabaseName
    ingestionSchedule: ingestionSchedule
  }
}

module rbac 'modules/rbac.bicep' = {
  name: 'rbac'
  params: {
    functionAppPrincipalId: functionApp.outputs.functionAppPrincipalId
    searchPrincipalId: search.outputs.searchPrincipalId
    storageAccountName: storageAccountName
    searchServiceName: searchServiceName
    openAiAccountName: openAiAccountName
    cosmosAccountName: cosmosDb.outputs.cosmosAccountName
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------
output functionAppName string = functionApp.outputs.functionAppName
output functionAppUrl string = functionApp.outputs.functionAppUrl
output storageAccountName string = storage.outputs.storageAccountName
output searchEndpoint string = search.outputs.searchEndpoint
output openAiEndpoint string = openAi.outputs.openAiEndpoint
