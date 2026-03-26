using 'main.bicep'

param location = 'eastus2'
param projectName = 'webcrawler'
param searchSku = 'standard2'
param openAiSku = 'S0'
param embeddingDeploymentName = 'text-embedding-3-large'
param embeddingModelName = 'text-embedding-3-large'
param embeddingCapacity = 120
param gptDeploymentName = 'gpt-4o'
param gptModelName = 'gpt-4o'
param gptCapacity = 80
param hostingPlanSku = 'FC1'
