// ---------------------------------------------------------------------------
// Azure AI Search Service (SAMI enabled)
// ---------------------------------------------------------------------------

@description('Azure region')
param location string

@description('Globally unique search service name')
param searchServiceName string

@description('SKU name (basic, standard, etc.)')
param sku string

resource searchService 'Microsoft.Search/searchServices@2024-06-01-preview' = {
  name: searchServiceName
  location: location
  sku: {
    name: sku
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    replicaCount: 1
    partitionCount: 1
    hostingMode: 'default'
    semanticSearch: 'standard'
    // RBAC only — no API keys
    disableLocalAuth: true
  }
}

output searchServiceId string = searchService.id
output searchEndpoint string = 'https://${searchService.name}.search.windows.net'
output searchPrincipalId string = searchService.identity.principalId
