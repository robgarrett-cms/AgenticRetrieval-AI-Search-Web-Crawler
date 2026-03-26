#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Deploy the AgenticRetrieval-AI-Search-Web-Crawler solution to Azure.

.DESCRIPTION
  One-command deployment: infrastructure (Bicep) + code (func publish) + Event Grid subscriptions.
  Supports Azure Commercial and GCC (same endpoints).
  Shows per-resource deployment progress with timing.

.PARAMETER ResourceGroup
  Azure resource group name (created if not exists).

.PARAMETER Location
  Azure region (e.g., eastus2, westus).

.PARAMETER ProjectName
  Base name for all resources. Default: webcrawler.

.PARAMETER SearchSku
  AI Search SKU. Default: standard.

.PARAMETER OpenAiSku
  Azure OpenAI SKU. Default: S0.

.PARAMETER EmbeddingCapacity
  Embedding model TPM. Default: 551.

.PARAMETER GptCapacity
  GPT model TPM. Default: 500.

.PARAMETER HostingPlanSku
  Function App hosting plan SKU: FC1, Y1, or EP1. Default: FC1.

.PARAMETER WhatIf
  Validate only - no changes made.

.EXAMPLE
  .\deploy.ps1 -ResourceGroup rg-webcrawler -Location eastus2

.EXAMPLE
  .\deploy.ps1 -ResourceGroup rg-webcrawler -Location eastus2 -WhatIf
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup,
    [Parameter(Mandatory)][string]$Location,
    [string]$ProjectName = 'webcrawler',
    [string]$SearchSku = 'standard',
    [string]$OpenAiSku = 'S0',
    [int]$EmbeddingCapacity = 551,
    [int]$GptCapacity = 500,
    [string]$HostingPlanSku = 'FC1',
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
$bicepFile = Join-Path $PSScriptRoot 'infra/main.bicep'

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  AgenticRetrieval - Azure Deployment"    -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Resource Group : $ResourceGroup"
Write-Host "  Location       : $Location"
Write-Host "  Project Name   : $ProjectName"
Write-Host "  Search SKU     : $SearchSku"
Write-Host "  Hosting Plan   : $HostingPlanSku"
if ($WhatIf) { Write-Host "  Mode           : WHAT-IF (dry run)" -ForegroundColor Magenta }
Write-Host ""

# ---------------------------------------------------------------------------
# WHAT-IF MODE
# ---------------------------------------------------------------------------
if ($WhatIf) {
    $rgExists = az group exists --name $ResourceGroup --output tsv
    if ($rgExists -ne 'true') {
        Write-Host "[What-If] Creating temporary resource group..." -ForegroundColor Yellow
        az group create --name $ResourceGroup --location $Location --output none
        $createdRg = $true
    }

    az deployment group what-if `
        --resource-group $ResourceGroup `
        --template-file $bicepFile `
        --parameters `
            location=$Location `
            projectName=$ProjectName `
            searchSku=$SearchSku `
            openAiSku=$OpenAiSku `
            embeddingCapacity=$EmbeddingCapacity `
            gptCapacity=$GptCapacity `
            hostingPlanSku=$HostingPlanSku

    $exitCode = $LASTEXITCODE
    if ($createdRg) {
        az group delete --name $ResourceGroup --yes --no-wait --output none
    }
    Write-Host ""
    if ($exitCode -eq 0) {
        Write-Host "=== What-If: VALID ===" -ForegroundColor Green
    } else {
        Write-Host "=== What-If: ERRORS ===" -ForegroundColor Red
    }
    exit $exitCode
}

# ---------------------------------------------------------------------------
# DEPLOY MODE
# ---------------------------------------------------------------------------
$totalSw = [System.Diagnostics.Stopwatch]::StartNew()
$skipEventGrid = $false

# --- Step 1: Resource Group ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host "[1/6] Resource Group" -ForegroundColor Yellow
az group create --name $ResourceGroup --location $Location --output none
Write-Host "       + $ResourceGroup created ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 2: Event Grid Provider ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host "[2/6] Event Grid Provider Registration" -ForegroundColor Yellow
az provider register --namespace Microsoft.EventGrid --wait 2>$null
Write-Host "       + Microsoft.EventGrid registered ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 3: Bicep Infrastructure ---
Write-Host "[3/6] Infrastructure (Bicep)" -ForegroundColor Yellow
Write-Host "       Deploying 6 modules. This may take 5-10 minutes..." -ForegroundColor Gray

$deploymentName = "main-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
$sw = [System.Diagnostics.Stopwatch]::StartNew()

$deployOutput = az deployment group create `
    --resource-group $ResourceGroup `
    --name $deploymentName `
    --template-file $bicepFile `
    --parameters `
        location=$Location `
        projectName=$ProjectName `
        searchSku=$SearchSku `
        openAiSku=$OpenAiSku `
        embeddingCapacity=$EmbeddingCapacity `
        gptCapacity=$GptCapacity `
        hostingPlanSku=$HostingPlanSku `
    --output json | ConvertFrom-Json

if (-not $deployOutput -or -not $deployOutput.properties) {
    Write-Error "Bicep deployment failed. Check the errors above."
    exit 1
}

# Show per-resource results from deployment operations
Write-Host ""
$ops = az deployment operation group list `
    --resource-group $ResourceGroup `
    --name $deploymentName `
    --query "[?properties.targetResource.resourceType != null].{resource:properties.targetResource.resourceName, type:properties.targetResource.resourceType, status:properties.provisioningState, duration:properties.duration}" `
    --output json 2>$null | ConvertFrom-Json

if ($ops) {
    foreach ($op in $ops) {
        $icon = if ($op.status -eq 'Succeeded') { '+' } else { 'X' }
        $color = if ($op.status -eq 'Succeeded') { 'Green' } else { 'Red' }
        $shortType = ($op.type -split '/')[-1]
        $duration = if ($op.duration) { " ($($op.duration))" } else { '' }
        Write-Host "       $icon $($op.resource) [$shortType]$duration" -ForegroundColor $color
    }
}

$funcAppName = $deployOutput.properties.outputs.functionAppName.value
$funcAppUrl = $deployOutput.properties.outputs.functionAppUrl.value
$storageAccountName = $deployOutput.properties.outputs.storageAccountName.value

if (-not $funcAppName) {
    Write-Error "Deployment succeeded but Function App name is empty. Check Bicep outputs."
    exit 1
}

Write-Host ""
Write-Host "       All infrastructure deployed ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
Write-Host "         Function App : $funcAppName" -ForegroundColor Gray
Write-Host "         Storage      : $storageAccountName" -ForegroundColor Gray
Write-Host "         Search       : $($deployOutput.properties.outputs.searchEndpoint.value)" -ForegroundColor Gray
Write-Host "         OpenAI       : $($deployOutput.properties.outputs.openAiEndpoint.value)" -ForegroundColor Gray

# --- Step 4: Deploy Code ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ""
Write-Host "[4/6] Application Code" -ForegroundColor Yellow
Write-Host "       Publishing via func --build remote..." -ForegroundColor Gray
Push-Location (Join-Path $PSScriptRoot '..')
func azure functionapp publish $funcAppName --build remote --python
Pop-Location
Write-Host "       + Code deployed ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 5: Wait for system keys ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ""
Write-Host "[5/6] System Keys" -ForegroundColor Yellow
$maxWait = 60
$waited = 0
$blobKey = $null
while ($waited -lt $maxWait) {
    $blobKey = az functionapp keys list `
        --name $funcAppName `
        --resource-group $ResourceGroup `
        --query "systemKeys.blobs_extension" `
        --output tsv 2>$null
    if ($blobKey -and $blobKey -ne 'null' -and $blobKey -ne '') { break }
    Start-Sleep -Seconds 5
    $waited += 5
    Write-Host "       Waiting for blobs_extension key... ($waited/$maxWait s)" -ForegroundColor Gray
}
if (-not $blobKey -or $blobKey -eq 'null') {
    Write-Warning "       Could not retrieve blob extension key after ${maxWait}s."
    Write-Warning "       Event Grid subscriptions skipped. Re-run after Function App starts."
    $skipEventGrid = $true
} else {
    Write-Host "       + System keys available ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
}

# --- Step 6: Event Grid Subscriptions ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ""
Write-Host "[6/6] Event Grid Subscriptions" -ForegroundColor Yellow

if ($skipEventGrid) {
    Write-Host "       - Skipped (no blob extension key)" -ForegroundColor Yellow
} else {
    $storageResourceId = az storage account show --name $storageAccountName --resource-group $ResourceGroup --query id --output tsv
    $systemTopicName = "evgt-$ProjectName"

    Write-Host "       Creating system topic: $systemTopicName" -ForegroundColor Gray
    az eventgrid system-topic create `
        --name $systemTopicName `
        --resource-group $ResourceGroup `
        --location $Location `
        --topic-type Microsoft.Storage.StorageAccounts `
        --source $storageResourceId `
        --output none 2>$null

    Write-Host "       Creating subscription: url-input -> UrlToMarkdown" -ForegroundColor Gray
    $urlInputEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.UrlToMarkdown&code=${blobKey}"
    az eventgrid system-topic event-subscription create `
        --name "url-input-sub" `
        --system-topic-name $systemTopicName `
        --resource-group $ResourceGroup `
        --endpoint $urlInputEndpoint `
        --endpoint-type WebHook `
        --included-event-types Microsoft.Storage.BlobCreated `
        --subject-begins-with "/blobServices/default/containers/url-input/" `
        --output none 2>$null

    Write-Host "       Creating subscription: markdown-output -> MarkdownToSearchIndex" -ForegroundColor Gray
    $mdOutputEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=${blobKey}"
    az eventgrid system-topic event-subscription create `
        --name "markdown-output-sub" `
        --system-topic-name $systemTopicName `
        --resource-group $ResourceGroup `
        --endpoint $mdOutputEndpoint `
        --endpoint-type WebHook `
        --included-event-types Microsoft.Storage.BlobCreated `
        --subject-begins-with "/blobServices/default/containers/markdown-output/" `
        --output none 2>$null

    Write-Host "       + 2 Event Grid subscriptions created ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
}

# --- Summary ---
$totalSw.Stop()
Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Deployment Complete ($($totalSw.Elapsed.ToString('mm\:ss')) total)" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Function App : $funcAppUrl"
Write-Host "  SearchQuery  : POST ${funcAppUrl}/api/search"
Write-Host "  Storage      : $storageAccountName"
Write-Host ""
Write-Host "  To test: upload a .txt file to 'url-input' container" -ForegroundColor Gray
Write-Host ""
