// ---------------------------------------------------------------------------
// Azure OpenAI / AI Foundry + Model Deployments
// ---------------------------------------------------------------------------

@description('Azure region')
param location string

@description('Globally unique account name')
param openAiAccountName string

@description('SKU name (S0)')
param sku string

@description('Embedding deployment name')
param embeddingDeploymentName string

@description('Embedding model name')
param embeddingModelName string

@description('Embedding model TPM capacity')
param embeddingCapacity int

@description('GPT deployment name')
param gptDeploymentName string

@description('GPT model name')
param gptModelName string

@description('GPT model TPM capacity')
param gptCapacity int

@description('Embedding deployment SKU name (GlobalStandard, Standard, DataZoneStandard)')
param embeddingSkuName string = 'GlobalStandard'

@description('GPT deployment SKU name (GlobalStandard, Standard, DataZoneStandard)')
param gptSkuName string = 'GlobalStandard'

@description('Account kind: OpenAI or AIServices (AI Foundry)')
param accountKind string = 'AIServices'

@description('AI Foundry project name (created under the account)')
param projectName string

resource openAiAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: openAiAccountName
  location: location
  kind: accountKind
  sku: {
    name: sku
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    allowProjectManagement: true
    customSubDomainName: openAiAccountName
    disableLocalAuth: false
    publicNetworkAccess: 'Enabled'
  }
}

// AI Foundry project (child of the AIServices account)
resource foundryProject 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: openAiAccount
  name: projectName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {}
}

// Model deployments — serialized via @batchSize(1) to avoid parent ETag conflicts
// All child writes must be sequential: account → project → deployment[0] → deployment[1]
@batchSize(1)
resource modelDeployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for deployment in [
    {
      name: embeddingDeploymentName
      modelName: embeddingModelName
      modelVersion: '1'
      capacity: embeddingCapacity
      skuName: embeddingSkuName
    }
    {
      name: gptDeploymentName
      modelName: gptModelName
      modelVersion: '2025-04-14'
      capacity: gptCapacity
      skuName: gptSkuName
    }
  ]: {
    parent: openAiAccount
    name: deployment.name
    sku: {
      name: deployment.skuName
      capacity: deployment.capacity
    }
    properties: {
      model: {
        format: 'OpenAI'
        name: deployment.modelName
        version: deployment.modelVersion
      }
    }
    dependsOn: [
      foundryProject // serialize after project to avoid parent ETag conflicts
    ]
  }
]

output openAiId string = openAiAccount.id
// The OpenAI SDK requires the .openai.azure.com endpoint, NOT the
// .cognitiveservices.azure.com default from properties.endpoint.
output openAiEndpoint string = 'https://${openAiAccount.name}.openai.azure.com/'
