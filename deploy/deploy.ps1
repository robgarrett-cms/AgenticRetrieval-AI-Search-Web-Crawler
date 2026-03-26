#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Deploy the AgenticRetrieval-AI-Search-Web-Crawler solution to Azure.

.DESCRIPTION
  One-command deployment: infrastructure (Bicep) + code (func publish) + Event Grid subscriptions.
  Supports Azure Commercial and GCC (same endpoints).

.PARAMETER ResourceGroup
  Azure resource group name (created if not exists).

.PARAMETER Location
  Azure region (e.g., eastus2, westus2).

.PARAMETER ProjectName
  Base name for all resources. Default: webcrawler.

.PARAMETER SearchSku
  AI Search SKU. Default: basic.

.PARAMETER OpenAiSku
  Azure OpenAI SKU. Default: S0.

.PARAMETER EmbeddingCapacity
  Embedding model TPM. Default: 120.

.PARAMETER GptCapacity
  GPT model TPM. Default: 80.

.PARAMETER HostingPlanSku
  Function App hosting plan SKU: FC1, Y1, or EP1. Default: FC1.

.PARAMETER WhatIf
  Run in what-if mode: validates the Bicep template and shows what resources
  would be created/modified/deleted WITHOUT making any changes. Uses
  'az deployment group what-if' under the hood.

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
    [int]$EmbeddingCapacity = 120,
    [int]$GptCapacity = 80,
    [string]$HostingPlanSku = 'FC1',
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'

Write-Host "=== AgenticRetrieval Deployment ===" -ForegroundColor Cyan
Write-Host "Resource Group : $ResourceGroup"
Write-Host "Location       : $Location"
Write-Host "Project Name   : $ProjectName"
Write-Host "Hosting Plan   : $HostingPlanSku"
if ($WhatIf) { Write-Host "Mode           : WHAT-IF (no changes will be made)" -ForegroundColor Magenta }
Write-Host ""

# ---------------------------------------------------------------------------
# WHAT-IF MODE: validate deployment without making changes
# ---------------------------------------------------------------------------
if ($WhatIf) {
    Write-Host "[What-If] Validating Bicep template..." -ForegroundColor Magenta

    # Step 1: Ensure RG exists (what-if needs an RG scope)
    $rgExists = az group exists --name $ResourceGroup --output tsv
    if ($rgExists -ne 'true') {
        Write-Host "  Resource group '$ResourceGroup' does not exist. Creating for what-if validation..." -ForegroundColor Yellow
        az group create --name $ResourceGroup --location $Location --output none
        $createdRg = $true
    }

    # Step 2: Run az deployment group what-if
    Write-Host ""
    Write-Host "[What-If] Running ARM what-if analysis..." -ForegroundColor Magenta
    Write-Host "  This shows what resources would be Created / Modified / Deleted." -ForegroundColor Gray
    Write-Host ""

    az deployment group what-if `
        --resource-group $ResourceGroup `
        --template-file (Join-Path $PSScriptRoot 'infra/main.bicep') `
        --parameters `
            location=$Location `
            projectName=$ProjectName `
            searchSku=$SearchSku `
            openAiSku=$OpenAiSku `
            embeddingCapacity=$EmbeddingCapacity `
            gptCapacity=$GptCapacity `
            hostingPlanSku=$HostingPlanSku

    $exitCode = $LASTEXITCODE

    # Clean up RG if we created it just for what-if
    if ($createdRg) {
        Write-Host ""
        Write-Host "[What-If] Cleaning up temporary resource group..." -ForegroundColor Yellow
        az group delete --name $ResourceGroup --yes --no-wait --output none
    }

    Write-Host ""
    if ($exitCode -eq 0) {
        Write-Host "=== What-If Complete: Template is VALID ===" -ForegroundColor Green
        Write-Host "Re-run without -WhatIf to deploy."
    } else {
        Write-Host "=== What-If Complete: Template has ERRORS ===" -ForegroundColor Red
        Write-Host "Fix the errors above before deploying."
    }
    exit $exitCode
}

# ---------------------------------------------------------------------------
# DEPLOY MODE
# ---------------------------------------------------------------------------

# --- Step 1: Create resource group (idempotent) ---
Write-Host "[1/6] Creating resource group..." -ForegroundColor Yellow
az group create --name $ResourceGroup --location $Location --output none
Write-Host "  Resource group ready."

# --- Step 2: Register Event Grid provider ---
Write-Host "[2/6] Registering Event Grid provider..." -ForegroundColor Yellow
az provider register --namespace Microsoft.EventGrid --wait 2>$null
Write-Host "  Event Grid provider registered."

$bicepFile = Join-Path $PSScriptRoot 'infra/main.bicep'

# --- Step 3: Deploy Bicep infrastructure ---
Write-Host "[3/6] Deploying Bicep infrastructure..." -ForegroundColor Yellow
$deployOutput = az deployment group create `
    --resource-group $ResourceGroup `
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

$funcAppName = $deployOutput.properties.outputs.functionAppName.value
$funcAppUrl = $deployOutput.properties.outputs.functionAppUrl.value
$storageAccountName = $deployOutput.properties.outputs.storageAccountName.value

if (-not $funcAppName) {
    Write-Error "Deployment succeeded but Function App name is empty. Check Bicep outputs."
    exit 1
}

Write-Host "  Infrastructure deployed."
Write-Host "  Function App  : $funcAppName"
Write-Host "  Storage       : $storageAccountName"

# --- Step 4: Deploy application code ---
Write-Host "[4/6] Deploying application code..." -ForegroundColor Yellow
Push-Location (Join-Path $PSScriptRoot '..')
func azure functionapp publish $funcAppName --build remote --python
Pop-Location
Write-Host "  Code deployed."

# --- Step 5: Wait for Function App to start + get blob extension key ---
Write-Host "[5/6] Waiting for Function App to generate system keys..." -ForegroundColor Yellow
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
    Write-Host "  Waiting... ($waited/$maxWait seconds)"
}
if (-not $blobKey -or $blobKey -eq 'null') {
    Write-Warning "Could not retrieve blob extension key after ${maxWait}s. Event Grid subscriptions skipped."
    Write-Warning "Run this script again after the Function App has fully started."
    exit 0
}
Write-Host "  System keys available."

# --- Step 6: Create Event Grid subscriptions ---
Write-Host "[6/6] Creating Event Grid subscriptions..." -ForegroundColor Yellow
$storageResourceId = az storage account show --name $storageAccountName --resource-group $ResourceGroup --query id --output tsv
$systemTopicName = "evgt-$ProjectName"

# Create system topic (idempotent)
az eventgrid system-topic create `
    --name $systemTopicName `
    --resource-group $ResourceGroup `
    --location $Location `
    --topic-type Microsoft.Storage.StorageAccounts `
    --source $storageResourceId `
    --output none 2>$null

# Subscription: url-input → UrlToMarkdown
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

# Subscription: markdown-output → MarkdownToSearchIndex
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

Write-Host "  Event Grid subscriptions created."

Write-Host ""
Write-Host "=== Deployment Complete ===" -ForegroundColor Green
Write-Host "Function App URL : $funcAppUrl"
Write-Host "SearchQuery      : POST ${funcAppUrl}/api/search"
Write-Host ""
Write-Host "To test: upload a .txt file to the 'url-input' container in storage account '$storageAccountName'"
