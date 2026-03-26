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

@description('Account kind: OpenAI or AIServices (AI Foundry)')
param accountKind string = 'AIServices'

@description('AI Foundry project name (created under the account)')
param projectName string

resource openAiAccount 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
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
    customSubDomainName: openAiAccountName
    disableLocalAuth: false
    publicNetworkAccess: 'Enabled'
    allowProjectManagement: true
  }
}

// AI Foundry project (child of the AIServices account)
// BCP081 expected: projects type may lack full validation — deployment still works
#disable-next-line BCP081
resource foundryProject 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: openAiAccount
  name: projectName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {}
}

resource embeddingDeployment 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  parent: openAiAccount
  name: embeddingDeploymentName
  sku: {
    name: 'GlobalStandard'
    capacity: embeddingCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: embeddingModelName
      version: '1'
    }
  }
}

resource gptDeployment 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  parent: openAiAccount
  name: gptDeploymentName
  dependsOn: [embeddingDeployment] // Sequential to avoid throttling
  sku: {
    name: 'GlobalStandard'
    capacity: gptCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: gptModelName
      version: '2025-04-14'
    }
  }
}

output openAiId string = openAiAccount.id
// The OpenAI SDK requires the .openai.azure.com endpoint, NOT the
// .cognitiveservices.azure.com default from properties.endpoint.
output openAiEndpoint string = 'https://${openAiAccount.name}.openai.azure.com/'
