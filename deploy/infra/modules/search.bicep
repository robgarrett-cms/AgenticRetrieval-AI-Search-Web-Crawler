// ---------------------------------------------------------------------------
// Azure AI Search Service (SAMI enabled)
// ---------------------------------------------------------------------------

@description('Azure region')
param location string

@description('Globally unique search service name')
param searchServiceName string

@description('SKU name (basic, standard, etc.)')
param sku string

@description('Replica count. Minimum 2 for query high-availability and read SLA. Increase for higher QPS.')
@minValue(1)
@maxValue(12)
param replicaCount int = 2

@description('Partition count. Default 1; increase only when index storage approaches the per-partition limit (Standard SKU = 25 GB/partition).')
@minValue(1)
@maxValue(12)
param partitionCount int = 1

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
    replicaCount: replicaCount
    partitionCount: partitionCount
    hostingMode: 'default'
    semanticSearch: 'standard'
    // RBAC only — no API keys
    disableLocalAuth: true
  }
}

output searchServiceId string = searchService.id
output searchEndpoint string = 'https://${searchService.name}.search.windows.net'
output searchPrincipalId string = searchService.identity.principalId
