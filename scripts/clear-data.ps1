#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Clear all crawl data: blobs, queues, search index, knowledge source, and knowledge base.

.DESCRIPTION
  Discovers resources from the Azure resource group and deletes all data
  artifacts produced by the crawl pipeline:
  - All blobs in the markdown-output container
  - All messages in the url-processing queue and poison queue
  - Search index, knowledge source, and knowledge base

  Uses Azure CLI for authentication. All resource names are read from Azure
  (function app settings with defaults as fallback).

.PARAMETER ResourceGroup
  Azure resource group containing the resources.

.PARAMETER SkipConfirm
  Skip the confirmation prompt.

.EXAMPLE
  .\clear-data.ps1 -ResourceGroup nidambi-cms-website

.EXAMPLE
  .\clear-data.ps1 -ResourceGroup nidambi-cms-website -SkipConfirm
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup,
    [switch]$SkipConfirm
)
$ErrorActionPreference = 'Continue'

# ---------------------------------------------------------------------------
# Discover resources from Azure resource group
# ---------------------------------------------------------------------------
Write-Host '  Discovering resources from Azure...' -ForegroundColor Gray

# Storage account
$storageAccount = az storage account list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
if (-not $storageAccount) {
    Write-Error "No storage account found in resource group $ResourceGroup"
    exit 1
}

# Search service
$searchServiceName = az search service list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
if (-not $searchServiceName) {
    Write-Error "No search service found in resource group $ResourceGroup"
    exit 1
}
$searchEndpoint = "https://${searchServiceName}.search.windows.net"

# Function app (to read app settings for container/queue/index names)
$funcAppName = az functionapp list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null

# Read app settings from function app for exact names, fall back to defaults
$outputContainer = 'markdown-output'
$queueName = 'url-processing'
$indexName = 'web-content-index'
$knowledgeSourceName = 'web-content-source'
$knowledgeBaseName = 'web-content-kb'

if ($funcAppName) {
    $appSettings = az functionapp config appsettings list --name $funcAppName --resource-group $ResourceGroup --output json 2>$null | ConvertFrom-Json
    if ($appSettings) {
        $lookup = @{}
        foreach ($s in $appSettings) { $lookup[$s.name] = $s.value }
        if ($lookup['OUTPUT_CONTAINER_NAME']) { $outputContainer = $lookup['OUTPUT_CONTAINER_NAME'] }
        if ($lookup['URL_QUEUE_NAME']) { $queueName = $lookup['URL_QUEUE_NAME'] }
        if ($lookup['SEARCH_INDEX_NAME']) { $indexName = $lookup['SEARCH_INDEX_NAME'] }
        if ($lookup['KNOWLEDGE_SOURCE_NAME']) { $knowledgeSourceName = $lookup['KNOWLEDGE_SOURCE_NAME'] }
        if ($lookup['KNOWLEDGE_BASE_NAME']) { $knowledgeBaseName = $lookup['KNOWLEDGE_BASE_NAME'] }
    }
}

# Get storage connection string
$connStr = az storage account show-connection-string --name $storageAccount --resource-group $ResourceGroup --query 'connectionString' --output tsv 2>$null
if (-not $connStr) {
    Write-Error "Failed to get connection string for storage account $storageAccount"
    exit 1
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host '  AgenticRetrieval - Clear All Data'     -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''
Write-Host "  Resource Group  : $ResourceGroup"
Write-Host "  Storage Account : $storageAccount"
Write-Host "  Container       : $outputContainer"
Write-Host "  Queue           : $queueName"
Write-Host "  Search Service  : $searchServiceName"
Write-Host "  Index           : $indexName"
Write-Host "  Knowledge Source: $knowledgeSourceName"
Write-Host "  Knowledge Base  : $knowledgeBaseName"

# Cosmos DB account (optional — may not exist)
$cosmosAccount = az cosmosdb list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
if ($cosmosAccount) {
    Write-Host "  Cosmos Account  : $cosmosAccount"
}
Write-Host ''

if (-not $SkipConfirm) {
    $confirm = Read-Host 'This will DELETE ALL crawl data. Type yes to continue'
    if ($confirm -ne 'yes') {
        Write-Host 'Aborted.' -ForegroundColor Yellow
        exit 0
    }
}

$totalSw = [System.Diagnostics.Stopwatch]::StartNew()

# Extract account key from connection string for use with az storage commands
# (env var and --connection-string both fail due to semicolon parsing on Windows)
$storageKey = az storage account keys list --account-name $storageAccount --resource-group $ResourceGroup --query '[0].value' --output tsv 2>$null
if (-not $storageKey) {
    Write-Error "Failed to get storage key for $storageAccount"
    exit 1
}

# ---------------------------------------------------------------------------
# Step 1: Clear blobs in markdown-output container
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[1/7] Clearing blobs in container '$outputContainer'..." -ForegroundColor Yellow

# Use Python SDK directly to avoid cmd.exe shell-out issues with special chars in account keys
$blobCountRaw = py -c "
from azure.storage.blob import BlobServiceClient
bsc = BlobServiceClient.from_connection_string('$connStr')
cc = bsc.get_container_client('$outputContainer')
blobs = list(cc.list_blobs())
print(len(blobs))
" 2>$null

$blobCount = 0
if ($blobCountRaw) {
    $rawStr = ($blobCountRaw | Out-String).Trim()
    $lines = $rawStr -split "`n"
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\d+$') {
            $blobCount = [int]$trimmed
            break
        }
    }
}

if ($blobCount -gt 0) {
    Write-Host "       Found $blobCount blobs. Deleting..." -ForegroundColor Gray
    py -c "
from azure.storage.blob import BlobServiceClient
bsc = BlobServiceClient.from_connection_string('$connStr')
cc = bsc.get_container_client('$outputContainer')
for blob in cc.list_blobs():
    cc.delete_blob(blob.name)
print('done')
" 2>$null
    Write-Host "       + $blobCount blobs deleted" -ForegroundColor Green
} else {
    Write-Host '       No blobs found -- skipping' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 2: Clear queue messages (use connection string from AzureWebJobsStorage)
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[2/7] Clearing all queues..." -ForegroundColor Yellow

# List all queues in the storage account and clear each one
$allQueues = az storage queue list --account-name $storageAccount --account-key "`"$storageKey`"" --query "[].name" -o tsv 2>$null
if ($allQueues) {
    foreach ($q in $allQueues -split "`n") {
        $q = $q.Trim()
        if (-not $q) { continue }
        az storage message clear --queue-name $q --account-name $storageAccount --account-key "`"$storageKey`"" --output none 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "       + '$q' cleared" -ForegroundColor Green
        } else {
            Write-Host "       '$q' -- already empty" -ForegroundColor Gray
        }
    }
} else {
    Write-Host '       No queues found' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 3: Delete knowledge base
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[3/7] Deleting knowledge base '$knowledgeBaseName'..." -ForegroundColor Yellow

$kbUrl = "${searchEndpoint}/knowledgebases/${knowledgeBaseName}?api-version=2025-11-01-preview"
az rest --method DELETE --url $kbUrl --resource 'https://search.azure.com' --output none 2>$null

if ($LASTEXITCODE -eq 0) {
    Write-Host '       + Knowledge base deleted' -ForegroundColor Green
} else {
    Write-Host '       Knowledge base not found or already deleted' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 4: Delete knowledge source
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[4/7] Deleting knowledge source '$knowledgeSourceName'..." -ForegroundColor Yellow

$ksUrl = "${searchEndpoint}/knowledgesources/${knowledgeSourceName}?api-version=2025-11-01-preview"
az rest --method DELETE --url $ksUrl --resource 'https://search.azure.com' --output none 2>$null

if ($LASTEXITCODE -eq 0) {
    Write-Host '       + Knowledge source deleted' -ForegroundColor Green
} else {
    Write-Host '       Knowledge source not found or already deleted' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 5: Delete search index
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[5/7] Deleting search index '$indexName'..." -ForegroundColor Yellow

$idxUrl = "${searchEndpoint}/indexes/${indexName}?api-version=2025-11-01-preview"
az rest --method DELETE --url $idxUrl --resource 'https://search.azure.com' --output none 2>$null

if ($LASTEXITCODE -eq 0) {
    Write-Host '       + Search index deleted' -ForegroundColor Green
} else {
    Write-Host '       Search index not found or already deleted' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 6: Clear pipeline-logs blob container
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[6/7] Clearing pipeline-logs blob container..." -ForegroundColor Yellow

$pipelineLogContainer = 'pipeline-logs'
$plBlobCountRaw = py -c "
from azure.storage.blob import BlobServiceClient
bsc = BlobServiceClient.from_connection_string('$connStr')
cc = bsc.get_container_client('$pipelineLogContainer')
try:
    blobs = list(cc.list_blobs())
    print(len(blobs))
except:
    print(0)
" 2>$null

$plBlobCount = 0
if ($plBlobCountRaw) {
    $rawStr = ($plBlobCountRaw | Out-String).Trim()
    $lines = $rawStr -split "`n"
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\d+$') {
            $plBlobCount = [int]$trimmed
            break
        }
    }
}

if ($plBlobCount -gt 0) {
    Write-Host "       Found $plBlobCount blobs. Deleting..." -ForegroundColor Gray
    py -c "
from azure.storage.blob import BlobServiceClient
bsc = BlobServiceClient.from_connection_string('$connStr')
cc = bsc.get_container_client('$pipelineLogContainer')
for blob in cc.list_blobs():
    cc.delete_blob(blob.name)
print('done')
" 2>$null
    Write-Host "       + $plBlobCount pipeline-log blobs deleted" -ForegroundColor Green
} else {
    Write-Host '       No pipeline-log blobs found -- skipping' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Step 7: Clear Cosmos DB log containers
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "[7/7] Clearing Cosmos DB log containers..." -ForegroundColor Yellow

if ($cosmosAccount) {
    py -c "
from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential
import sys

endpoint = 'https://${cosmosAccount}.documents.azure.com:443/'
try:
    client = CosmosClient(endpoint, credential=DefaultAzureCredential())
    db = client.get_database_client('pipeline-logs')
    total = 0
    for container_name in ['ingestion-logs', 'query-logs']:
        ct = db.get_container_client(container_name)
        items = list(ct.query_items('SELECT c.id, c.run_id FROM c', enable_cross_partition_query=True))
        for item in items:
            pk = item.get('run_id', item.get('id', ''))
            ct.delete_item(item=item['id'], partition_key=pk)
            total += 1
        print(f'  {container_name}: {len(items)} docs deleted')
    print(f'  Total: {total} docs deleted')
except Exception as e:
    print(f'  Error: {e}', file=sys.stderr)
" 2>$null
    Write-Host '       + Cosmos DB log containers cleared' -ForegroundColor Green
} else {
    Write-Host '       No Cosmos DB account found -- skipping' -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
$totalSw.Stop()
$mins = $totalSw.Elapsed.Minutes.ToString('00')
$secs = $totalSw.Elapsed.Seconds.ToString('00')

Write-Host ''
Write-Host '========================================' -ForegroundColor Green
Write-Host "  Data Cleared -- ${mins}:${secs} total" -ForegroundColor Green
Write-Host '========================================' -ForegroundColor Green
Write-Host ''
Write-Host '  All crawl data has been removed.'
Write-Host '  The next /api/crawl call will re-create the search index'
Write-Host '  and re-process all URLs from scratch.'
Write-Host ''
