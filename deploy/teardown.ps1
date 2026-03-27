#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Tear down the AgenticRetrieval-AI-Search-Web-Crawler Azure deployment.

.DESCRIPTION
  Deletes the resource group and purges soft-deleted Azure OpenAI (Cognitive Services) resources.

.PARAMETER ResourceGroup
  Azure resource group to delete.

.PARAMETER ProjectName
  Base name used during deployment (for computing OpenAI account name).

.PARAMETER Location
  Azure region where resources were deployed (required for purge command).

.PARAMETER Suffix
  4-char suffix used during deployment. If provided, used for OpenAI resource name.

.EXAMPLE
  .\teardown.ps1 -ResourceGroup rg-webcrawler -ProjectName webcrawler -Location eastus2
.EXAMPLE
  .\teardown.ps1 -ResourceGroup rg-webcrawler -ProjectName webcrawler -Location eastus2 -Suffix ab12
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup,
    [Parameter(Mandatory)][string]$ProjectName,
    [Parameter(Mandatory)][string]$Location,
    [string]$Suffix = ''
)
$ErrorActionPreference = 'Stop'

$openAiName = if ($Suffix) { "oai-$ProjectName-$Suffix" } else { "oai-$ProjectName" }

Write-Host "=== AgenticRetrieval Teardown ===" -ForegroundColor Cyan
Write-Host "Resource Group : $ResourceGroup"
Write-Host "OpenAI Name    : $openAiName"
Write-Host "Location       : $Location"
Write-Host ""

# --- Step 1: Delete resource group ---
Write-Host "[1/3] Deleting resource group '$ResourceGroup'..." -ForegroundColor Yellow
$rgExists = az group exists --name $ResourceGroup --output tsv
if ($rgExists -eq 'true') {
    az group delete --name $ResourceGroup --yes --no-wait
    Write-Host "  Resource group deletion initiated."

    # Wait for deletion
    Write-Host "  Waiting for deletion to complete..."
    $maxWait = 300
    $waited = 0
    while ($waited -lt $maxWait) {
        $exists = az group exists --name $ResourceGroup --output tsv
        if ($exists -eq 'false') { break }
        Start-Sleep -Seconds 10
        $waited += 10
        Write-Host "  Waiting... ($waited/$maxWait seconds)"
    }
    if ($waited -ge $maxWait) {
        Write-Warning "Resource group deletion did not complete within ${maxWait}s. It may still be deleting."
    }
} else {
    Write-Host "  Resource group does not exist. Skipping."
}

# --- Step 2: Purge soft-deleted Azure OpenAI ---
Write-Host "[2/3] Purging soft-deleted Azure OpenAI resource '$openAiName'..." -ForegroundColor Yellow

# Find the soft-deleted resource to get its actual location (may differ from param)
$deletedJson = az cognitiveservices account list-deleted --query "[?name=='$openAiName'] | [0]" --output json 2>$null
$deleted = if ($deletedJson) { $deletedJson | ConvertFrom-Json } else { $null }
if ($deleted) {
    $purgeLocation = $deleted.location
    $purgeRg = if ($deleted.resourceGroup) { $deleted.resourceGroup } else { $ResourceGroup }
    Write-Host "  Found soft-deleted resource in '$purgeLocation'. Purging..." -ForegroundColor Gray
    try {
        az cognitiveservices account purge `
            --name $openAiName `
            --resource-group $purgeRg `
            --location $purgeLocation `
            --output none 2>$null
        Write-Host "  Purge completed."
    } catch {
        Write-Host "  Purge failed - may need manual cleanup." -ForegroundColor Yellow
    }
} else {
    Write-Host "  No soft-deleted resource found. Skipping."
}

# --- Step 3: Verify clean state ---
Write-Host "[3/3] Verifying clean state..." -ForegroundColor Yellow
$finalCheck = az group exists --name $ResourceGroup --output tsv
if ($finalCheck -eq 'false') {
    Write-Host "  Resource group '$ResourceGroup' confirmed deleted." -ForegroundColor Green
} else {
    Write-Warning "Resource group '$ResourceGroup' may still be deleting."
}

Write-Host ""
Write-Host "=== Teardown Complete ===" -ForegroundColor Green
