@description('Azure region for the Cosmos DB account')
param location string

@description('Cosmos DB account name')
param cosmosDbAccountName string

// ---------------------------------------------------------------------------
// Cosmos DB Account — serverless NoSQL, managed identity only
// ---------------------------------------------------------------------------
resource cosmosAccount 'Microsoft.DocumentDB/databaseAccounts@2024-05-15' = {
  name: toLower(cosmosDbAccountName)
  location: location
  kind: 'GlobalDocumentDB'
  properties: {
    databaseAccountOfferType: 'Standard'
    locations: [
      {
        locationName: location
        failoverPriority: 0
        isZoneRedundant: false
      }
    ]
    capabilities: [
      { name: 'EnableServerless' }
    ]
    consistencyPolicy: {
      defaultConsistencyLevel: 'Session'
    }
    disableLocalAuth: true
  }
}

// ---------------------------------------------------------------------------
// Database
// ---------------------------------------------------------------------------
resource database 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2024-05-15' = {
  parent: cosmosAccount
  name: 'pipeline-logs'
  properties: {
    resource: {
      id: 'pipeline-logs'
    }
  }
}

// ---------------------------------------------------------------------------
// Container: ingestion-logs  (PK /run_id)
// ---------------------------------------------------------------------------
resource ingestionContainer 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-05-15' = {
  parent: database
  name: 'ingestion-logs'
  properties: {
    resource: {
      id: 'ingestion-logs'
      partitionKey: {
        paths: [ '/run_id' ]
        kind: 'Hash'
      }
      indexingPolicy: {
        indexingMode: 'consistent'
        automatic: true
        includedPaths: [
          { path: '/run_id/?' }
          { path: '/type/?' }
          { path: '/url/?' }
          { path: '/current_status/?' }
          { path: '/domain/?' }
          { path: '/status/?' }
        ]
        excludedPaths: [
          { path: '/*' }
        ]
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Container: query-logs  (PK /id)
// ---------------------------------------------------------------------------
resource queryContainer 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-05-15' = {
  parent: database
  name: 'query-logs'
  properties: {
    resource: {
      id: 'query-logs'
      partitionKey: {
        paths: [ '/id' ]
        kind: 'Hash'
      }
      indexingPolicy: {
        indexingMode: 'consistent'
        automatic: true
        includedPaths: [
          { path: '/timestamp/?' }
          { path: '/status/?' }
        ]
        excludedPaths: [
          { path: '/*' }
        ]
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------
output cosmosEndpoint string = cosmosAccount.properties.documentEndpoint
output cosmosDatabaseName string = database.name
output cosmosAccountName string = cosmosAccount.name
