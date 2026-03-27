#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Tear down all resources in an Azure resource group individually, then delete the group.

.DESCRIPTION
  Discovers all resources in the resource group, deletes each one individually
  with per-resource logging, deletes the resource group, and purges any
  soft-deleted Cognitive Services (Azure OpenAI / AI Foundry) resources.

.PARAMETER ResourceGroup
  Azure resource group to delete.

.EXAMPLE
  .\teardown.ps1 -ResourceGroup nidambi-cms-website
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup
)
$ErrorActionPreference = 'Continue'

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  AgenticRetrieval - Teardown"            -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Resource Group : $ResourceGroup"
Write-Host ""

# --- Step 1: Check if RG exists ---
$rgExists = az group exists --name $ResourceGroup --output tsv
if ($rgExists -ne 'true') {
    Write-Host "  Resource group '$ResourceGroup' does not exist. Nothing to tear down." -ForegroundColor Yellow
    exit 0
}

# --- Step 2: Discover resources ---
Write-Host "[1/4] Discovering resources..." -ForegroundColor Yellow
$resources = az resource list --resource-group $ResourceGroup --query "[].{name:name, type:type, id:id, location:location}" --output json 2>$null | ConvertFrom-Json

if (-not $resources -or $resources.Count -eq 0) {
    Write-Host "       No resources found in resource group." -ForegroundColor Gray
} else {
    Write-Host "       Found $($resources.Count) resources:" -ForegroundColor Gray
    foreach ($r in $resources) {
        $shortType = ($r.type -split '/')[-1]
        Write-Host "       - $($r.name) [$shortType]" -ForegroundColor Gray
    }
}

# Remember Cognitive Services accounts for soft-delete purge later
$cogAccounts = $resources | Where-Object { $_.type -like 'Microsoft.CognitiveServices/accounts' }

# --- Step 3: Delete resources individually ---
Write-Host ""
Write-Host "[2/4] Deleting resources individually..." -ForegroundColor Yellow

if ($resources -and $resources.Count -gt 0) {
    # Delete order: Event Grid subs first, then apps, then plans, then data stores last
    # This avoids dependency errors
    $deleteOrder = @(
        'Microsoft.EventGrid/systemTopics'
        'Microsoft.Web/sites'
        'Microsoft.Web/serverfarms'
        'Microsoft.CognitiveServices/accounts/projects'
        'Microsoft.CognitiveServices/accounts/deployments'
        'Microsoft.CognitiveServices/accounts'
        'Microsoft.Search/searchServices'
        'Microsoft.Insights/components'
        'Microsoft.OperationalInsights/workspaces'
        'Microsoft.Storage/storageAccounts'
    )

    # Sort resources by delete order, unmatched types go last
    $sortedResources = $resources | Sort-Object {
        $type = $_.type
        $idx = $deleteOrder.IndexOf($type)
        if ($idx -ge 0) { $idx } else { 999 }
    }

    foreach ($r in $sortedResources) {
        $shortType = ($r.type -split '/')[-1]
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Write-Host "       Deleting $($r.name) [$shortType]..." -ForegroundColor Gray -NoNewline

        az resource delete --ids $r.id --output none 2>$null
        $sw.Stop()

        if ($LASTEXITCODE -eq 0) {
            Write-Host " deleted ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
        } else {
            Write-Host " failed (will be cleaned up with RG)" -ForegroundColor Yellow
        }
    }
}

# --- Step 4: Delete resource group ---
Write-Host ""
Write-Host "[3/4] Deleting resource group '$ResourceGroup'..." -ForegroundColor Yellow
az group delete --name $ResourceGroup --yes --no-wait
Write-Host "       Deletion initiated. Waiting..."

$maxWait = 600
$waited = 0
while ($waited -lt $maxWait) {
    $exists = az group exists --name $ResourceGroup --output tsv
    if ($exists -eq 'false') {
        Write-Host "       + Resource group deleted ($waited s)" -ForegroundColor Green
        break
    }
    Start-Sleep -Seconds 15
    $waited += 15
    if ($waited % 60 -eq 0) {
        Write-Host "       Waiting... ($waited/$maxWait s)" -ForegroundColor Gray
    }
}
if ($waited -ge $maxWait) {
    Write-Warning "Resource group deletion did not complete within ${maxWait}s. It may still be deleting."
}

# --- Step 5: Purge soft-deleted Cognitive Services ---
Write-Host ""
Write-Host "[4/4] Purging soft-deleted Cognitive Services..." -ForegroundColor Yellow

if ($cogAccounts -and $cogAccounts.Count -gt 0) {
    foreach ($acct in $cogAccounts) {
        $deletedJson = az cognitiveservices account list-deleted --query "[?name=='$($acct.name)'] | [0]" --output json 2>$null
        $deleted = if ($deletedJson) { $deletedJson | ConvertFrom-Json } else { $null }

        if ($deleted) {
            $purgeLocation = $deleted.location
            Write-Host "       Purging '$($acct.name)' in $purgeLocation..." -ForegroundColor Gray -NoNewline
            az cognitiveservices account purge `
                --name $acct.name `
                --resource-group $ResourceGroup `
                --location $purgeLocation `
                --output none 2>$null
            if ($LASTEXITCODE -eq 0) {
                Write-Host " purged" -ForegroundColor Green
            } else {
                Write-Host " failed (may need manual purge)" -ForegroundColor Yellow
            }
        } else {
            Write-Host "       $($acct.name) not found in soft-deleted list. Skipping." -ForegroundColor Gray
        }
    }
} else {
    Write-Host "       No Cognitive Services resources to purge." -ForegroundColor Gray
}

# --- Verify ---
Write-Host ""
$finalCheck = az group exists --name $ResourceGroup --output tsv
if ($finalCheck -eq 'false') {
    Write-Host "========================================" -ForegroundColor Green
    Write-Host "  Teardown Complete"                      -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Green
} else {
    Write-Host "========================================" -ForegroundColor Yellow
    Write-Host "  Teardown In Progress (RG still deleting)" -ForegroundColor Yellow
    Write-Host "========================================" -ForegroundColor Yellow
}
Write-Host ""
