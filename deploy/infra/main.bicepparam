using 'main.bicep'

param location = 'eastus2'
param projectName = 'webcrawler'
param searchSku = 'standard'
param searchReplicaCount = 2
param searchPartitionCount = 2
param openAiSku = 'S0'
param embeddingDeploymentName = 'text-embedding-3-large'
param embeddingModelName = 'text-embedding-3-large'
param embeddingCapacity = 200
param gptDeploymentName = 'gpt-4.1'
param gptModelName = 'gpt-4.1'
param gptCapacity = 200
param hostingPlanSku = 'FC1'
param accountKind = 'AIServices'
param foundryProjectName = 'webcrawlerproject'
