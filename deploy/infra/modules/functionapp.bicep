// ---------------------------------------------------------------------------
// Function App + App Service Plan (SAMI enabled, all app settings)
// ---------------------------------------------------------------------------

@description('Azure region')
param location string

@description('Function App name')
param functionAppName string

@description('App Service Plan name')
param appServicePlanName string

@description('Hosting plan SKU: FC1 (Flex Consumption), Y1 (Consumption), EP1 (Elastic Premium)')
param hostingPlanSku string

@description('Storage Account name')
param storageAccountName string

@description('Storage Account connection string (for AzureWebJobsStorage)')
@secure()
param storageConnectionString string

@description('Storage blob endpoint (from ARM)')
param storageBlobEndpoint string

@description('Storage queue endpoint (from ARM)')
param storageQueueEndpoint string

@description('Application Insights connection string')
param appInsightsConnectionString string

@description('AI Search endpoint')
param searchEndpoint string

@description('Azure OpenAI endpoint')
param openAiEndpoint string

@description('Embedding deployment name')
param embeddingDeploymentName string

@description('Embedding model name')
param embeddingModelName string

@description('GPT deployment name')
param gptDeploymentName string

@description('GPT model name')
param gptModelName string

@description('JSON array of seed domain URLs for crawling')
param crawlDomains string = '["https://example.com"]'

@description('Maximum crawl depth')
param crawlMaxDepth int = 2

@description('Delay between requests in seconds')
param crawlDelaySeconds string = '1.0'

@description('Maximum URLs per domain per crawl')
param crawlMaxUrls int = 300

@description('Discovery timeout in seconds')
param crawlDiscoveryTimeoutSeconds int = 300

@description('Cosmos DB endpoint (empty = skip Cosmos logging)')
param cosmosEndpoint string = ''

@description('Cosmos DB database name')
param cosmosDatabaseName string = ''

@description('NCRONTAB schedule for automatic ingestion (6-field cron expression)')
param ingestionSchedule string = '0 0 */6 * * *'

// Determine plan properties based on SKU
var isFlexConsumption = hostingPlanSku == 'FC1'
var isConsumption = hostingPlanSku == 'Y1'
var planSku = isFlexConsumption ? {
  name: 'FC1'
  tier: 'FlexConsumption'
} : isConsumption ? {
  name: 'Y1'
  tier: 'Dynamic'
} : {
  name: hostingPlanSku
  tier: 'ElasticPremium'
}

resource appServicePlan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: appServicePlanName
  location: location
  kind: 'linux'
  sku: planSku
  properties: {
    reserved: true // Linux
  }
}

resource functionApp 'Microsoft.Web/sites@2024-04-01' = {
  name: functionAppName
  location: location
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlan.id
    httpsOnly: true
    // Flex Consumption requires functionAppConfig for runtime/deployment
    functionAppConfig: isFlexConsumption ? {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${storageBlobEndpoint}deploymentpackage'
          authentication: {
            type: 'StorageAccountConnectionString'
            storageAccountConnectionStringName: 'AzureWebJobsStorage'
          }
        }
      }
      runtime: {
        name: 'python'
        version: '3.11'
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 100
        instanceMemoryMB: 2048
        // Always-ready instances for the HTTP scale group.
        // Eliminates cold start on /api/search and /api/ping by keeping
        // 2 instances perpetually warm. Background triggers (queue, blob,
        // timer) intentionally remain on-demand — cold start there is
        // acceptable and costs nothing when idle.
        // 2 is the prod default: covers the zone-redundancy minimum and
        // survives a single-instance recycle without a user-visible cold
        // start. Drop to 1 for dev/test to halve always-ready baseline cost.
        // See: https://learn.microsoft.com/azure/azure-functions/flex-consumption-plan#always-ready-instances
        alwaysReady: [
          {
            name: 'http'
            instanceCount: 2
          }
        ]
      }
    } : null
    siteConfig: {
      linuxFxVersion: isFlexConsumption ? null : 'Python|3.11'
      appSettings: concat(
        // FUNCTIONS_WORKER_RUNTIME is NOT allowed for Flex Consumption
        isFlexConsumption ? [] : [
          {
            name: 'FUNCTIONS_WORKER_RUNTIME'
            value: 'python'
          }
        ],
        [
        {
          name: 'AzureWebJobsStorage'
          value: storageConnectionString
        }
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: appInsightsConnectionString
        }
        {
          name: 'STORAGE_ACCOUNT_NAME'
          value: storageAccountName
        }
        {
          name: 'STORAGE_BLOB_ENDPOINT'
          value: storageBlobEndpoint
        }
        {
          name: 'STORAGE_QUEUE_ENDPOINT'
          value: storageQueueEndpoint
        }
        {
          name: 'OUTPUT_CONTAINER_NAME'
          value: 'markdown-output'
        }
        {
          name: 'URL_QUEUE_NAME'
          value: 'url-processing'
        }
        {
          name: 'SEARCH_ENDPOINT'
          value: searchEndpoint
        }
        {
          name: 'SEARCH_INDEX_NAME'
          value: 'web-content-index'
        }
        {
          name: 'KNOWLEDGE_SOURCE_NAME'
          value: 'web-content-source'
        }
        {
          name: 'KNOWLEDGE_BASE_NAME'
          value: 'web-content-kb'
        }
        {
          name: 'AOAI_ENDPOINT'
          value: openAiEndpoint
        }
        {
          name: 'AOAI_EMBEDDING_DEPLOYMENT'
          value: embeddingDeploymentName
        }
        {
          name: 'AOAI_EMBEDDING_MODEL'
          value: embeddingModelName
        }
        {
          name: 'AOAI_GPT_DEPLOYMENT'
          value: gptDeploymentName
        }
        {
          name: 'AOAI_GPT_MODEL'
          value: gptModelName
        }
        {
          name: 'AOAI_TOKEN_SCOPE'
          value: 'https://cognitiveservices.azure.com/.default'
        }
        {
          name: 'CHUNK_MAX_TOKENS'
          value: '512'
        }
        {
          name: 'CHUNK_OVERLAP_TOKENS'
          value: '50'
        }
        {
          name: 'URL_FETCH_TIMEOUT_SECONDS'
          value: '30'
        }
        {
          name: 'MAX_CONTENT_SIZE_BYTES'
          value: '5242880'
        }
        {
          name: 'USER_AGENT'
          value: 'CMS-Azure-Chatbot/1.0'
        }
        {
          name: 'CRAWL_DOMAINS'
          value: crawlDomains
        }
        {
          name: 'CRAWL_MAX_DEPTH'
          value: string(crawlMaxDepth)
        }
        {
          name: 'CRAWL_DELAY_SECONDS'
          value: crawlDelaySeconds
        }
        {
          name: 'CRAWL_MAX_URLS'
          value: string(crawlMaxUrls)
        }
        {
          name: 'CRAWL_DISCOVERY_TIMEOUT_SECONDS'
          value: string(crawlDiscoveryTimeoutSeconds)
        }
        {
          name: 'REASONING_EFFORT'
          value: 'low'
        }
        {
          name: 'KB_RERANKER_THRESHOLD'
          // Quality floor on Knowledge Base reranker score (0.0-4.0).
          // Higher = fewer, higher-quality references returned. 0 disables the cap.
          // 1.5 drops 'irrelevant' + 'barely related' while keeping the middle tier.
          value: '1.5'
        }
        {
          name: 'COSMOS_ENDPOINT'
          value: cosmosEndpoint
        }
        {
          name: 'COSMOS_DATABASE_NAME'
          value: cosmosDatabaseName
        }
        {
          name: 'INGESTION_SCHEDULE'
          value: ingestionSchedule
        }
      ])
    }
  }
}

output functionAppId string = functionApp.id
output functionAppPrincipalId string = functionApp.identity.principalId
output functionAppName string = functionApp.name
output functionAppUrl string = 'https://${functionApp.properties.defaultHostName}'
