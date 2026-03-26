// ---------------------------------------------------------------------------
// RBAC Role Assignments — 7 assignments per plan.md matrix
// ---------------------------------------------------------------------------

@description('Function App SAMI principal ID')
param functionAppPrincipalId string

@description('AI Search SAMI principal ID')
param searchPrincipalId string

@description('Storage Account resource ID (scope)')
param storageAccountId string

@description('AI Search resource ID (scope)')
param searchServiceId string

@description('Azure OpenAI resource ID (scope)')
param openAiId string

// Built-in role definition IDs
var storageBlobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var storageQueueDataContributor = '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
var storageBlobDataReader = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
var cognitiveServicesOpenAIUser = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
var searchIndexDataContributor = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
var searchServiceContributor = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'

// #1 — FuncApp → Storage Blob Data Contributor
resource funcBlobContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(functionAppPrincipalId, storageBlobDataContributor, storageAccountId)
  scope: storageAccount
  properties: {
    principalId: functionAppPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributor)
    principalType: 'ServicePrincipal'
  }
}

// #2 — FuncApp → Storage Queue Data Contributor
resource funcQueueContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(functionAppPrincipalId, storageQueueDataContributor, storageAccountId)
  scope: storageAccount
  properties: {
    principalId: functionAppPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageQueueDataContributor)
    principalType: 'ServicePrincipal'
  }
}

// #3 — FuncApp → Cognitive Services OpenAI User
resource funcOpenAIUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(functionAppPrincipalId, cognitiveServicesOpenAIUser, openAiId)
  scope: openAiAccount
  properties: {
    principalId: functionAppPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesOpenAIUser)
    principalType: 'ServicePrincipal'
  }
}

// #4 — FuncApp → Search Index Data Contributor
resource funcSearchIndexContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(functionAppPrincipalId, searchIndexDataContributor, searchServiceId)
  scope: searchService
  properties: {
    principalId: functionAppPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', searchIndexDataContributor)
    principalType: 'ServicePrincipal'
  }
}

// #5 — FuncApp → Search Service Contributor
resource funcSearchServiceContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(functionAppPrincipalId, searchServiceContributor, searchServiceId)
  scope: searchService
  properties: {
    principalId: functionAppPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', searchServiceContributor)
    principalType: 'ServicePrincipal'
  }
}

// #6 — Search → Cognitive Services OpenAI User (agentic retrieval)
resource searchOpenAIUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(searchPrincipalId, cognitiveServicesOpenAIUser, openAiId)
  scope: openAiAccount
  properties: {
    principalId: searchPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesOpenAIUser)
    principalType: 'ServicePrincipal'
  }
}

// #7 — Search → Storage Blob Data Reader
resource searchBlobReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(searchPrincipalId, storageBlobDataReader, storageAccountId)
  scope: storageAccount
  properties: {
    principalId: searchPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataReader)
    principalType: 'ServicePrincipal'
  }
}

// Existing resource references for scoping
resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: last(split(storageAccountId, '/'))
}

resource searchService 'Microsoft.Search/searchServices@2024-06-01-preview' existing = {
  name: last(split(searchServiceId, '/'))
}

resource openAiAccount 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: last(split(openAiId, '/'))
}
