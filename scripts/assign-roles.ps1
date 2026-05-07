#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Assign developer / operator RBAC roles for Cosmos DB and Azure AI Search
  to the signed-in user (or a specified principal).

.DESCRIPTION
  One-shot wrapper that grants the data- and control-plane roles needed
  to operate the AgenticRetrieval-AI-Search-Web-Crawler stack
  interactively (browse Cosmos data, manage Search index/knowledge base,
  push/query documents):

    Cosmos DB
      * Cosmos DB Built-in Data Contributor   (data plane: read/write
                                               documents)
        -ReadOnly switches this to Data Reader.

    Azure AI Search
      * Search Service Contributor            (control plane: indexes,
                                               knowledge sources,
                                               knowledge bases)
      * Search Index Data Contributor         (data plane: push, query,
                                               delete documents)
        -ReadOnly switches this to Search Index Data Reader.

  These roles are NOT granted by the deploy.ps1 Bicep deployment, which
  only assigns roles to the Function App's managed identity. This script
  fills the gap so the deployer can run scripts, browse data, and
  diagnose issues from their workstation.

  Skips a service cleanly if it is not present in the resource group
  (e.g., resource group with only Search and no Cosmos).

  See docs/permissions-and-roles.md for the full RBAC reference.

.PARAMETER ResourceGroup
  Azure resource group containing the Cosmos DB account and/or Search
  service.

.PARAMETER CosmosAccount
  Optional. Cosmos DB account name. When omitted, the first Cosmos
  account in the resource group is used. Pass an empty string and use
  -SkipCosmos to skip Cosmos entirely.

.PARAMETER SearchService
  Optional. AI Search service name. When omitted, the first Search
  service in the resource group is used.

.PARAMETER PrincipalId
  Optional. Object ID of the principal to assign. Defaults to the
  signed-in Azure CLI user.

.PARAMETER PrincipalType
  Optional. One of: User, Group, ServicePrincipal. Used by the Search
  RBAC assignment only (Cosmos data-plane RBAC does not need this).
  Defaults to User.

.PARAMETER ReadOnly
  Assign reader roles instead of contributor roles.

.PARAMETER SkipCosmos
  Skip Cosmos DB role assignment.

.PARAMETER SkipSearch
  Skip AI Search role assignment.

.EXAMPLE
  .\assign-roles.ps1 -ResourceGroup nkidambi-cms-chatbot

.EXAMPLE
  .\assign-roles.ps1 -ResourceGroup nkidambi-cms-chatbot -ReadOnly

.EXAMPLE
  .\assign-roles.ps1 -ResourceGroup nkidambi-cms-chatbot -SkipCosmos
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup,
    [string]$CosmosAccount = '',
    [string]$SearchService = '',
    [string]$PrincipalId = '',
    [ValidateSet('User', 'Group', 'ServicePrincipal')]
    [string]$PrincipalType = 'User',
    [switch]$ReadOnly,
    [switch]$SkipCosmos,
    [switch]$SkipSearch
)
$ErrorActionPreference = 'Continue'

# ---------------------------------------------------------------------------
# Built-in role definition IDs (well-known GUIDs)
# ---------------------------------------------------------------------------
# Cosmos DB SQL data-plane (separate RBAC system from Azure IAM)
$CosmosDataReaderRoleId        = '00000000-0000-0000-0000-000000000001'
$CosmosDataContributorRoleId   = '00000000-0000-0000-0000-000000000002'

# Azure AI Search (standard Azure RBAC)
$SearchServiceContributorId    = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
$SearchIndexDataContributorId  = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
$SearchIndexDataReaderId       = '1407120a-92aa-4202-b7e9-c0e197c71c8f'

$cosmosRoleId   = if ($ReadOnly) { $CosmosDataReaderRoleId }      else { $CosmosDataContributorRoleId }
$cosmosRoleName = if ($ReadOnly) { 'Cosmos DB Built-in Data Reader' } else { 'Cosmos DB Built-in Data Contributor' }
$searchDataRoleId   = if ($ReadOnly) { $SearchIndexDataReaderId }    else { $SearchIndexDataContributorId }
$searchDataRoleName = if ($ReadOnly) { 'Search Index Data Reader' }  else { 'Search Index Data Contributor' }

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host '  RBAC Role Assignment'                   -ForegroundColor Cyan
Write-Host '  (Cosmos DB + Azure AI Search)'          -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

# ---------------------------------------------------------------------------
# Verify az login
# ---------------------------------------------------------------------------
$account = az account show --output json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
if (-not $account) {
    Write-Error 'Not signed in to Azure CLI. Run: az login'
    exit 1
}
Write-Host "  Subscription : $($account.name) ($($account.id))" -ForegroundColor Gray
Write-Host "  Signed-in as : $($account.user.name)" -ForegroundColor Gray

# ---------------------------------------------------------------------------
# Resolve principal
# ---------------------------------------------------------------------------
if (-not $PrincipalId) {
    $PrincipalId = az ad signed-in-user show --query id --output tsv 2>$null
    if (-not $PrincipalId) {
        Write-Error 'Could not resolve signed-in user object ID. Pass -PrincipalId explicitly.'
        exit 1
    }
    Write-Host "  Principal    : $($account.user.name) ($PrincipalId) [signed-in user]" -ForegroundColor Gray
} else {
    Write-Host "  Principal    : $PrincipalId [explicit, $PrincipalType]" -ForegroundColor Gray
}
Write-Host "  Resource grp : $ResourceGroup" -ForegroundColor Gray
Write-Host ''

$totalErrors = 0

# ---------------------------------------------------------------------------
# Cosmos DB data-plane role
# ---------------------------------------------------------------------------
if (-not $SkipCosmos) {
    Write-Host '----------------------------------------' -ForegroundColor Cyan
    Write-Host '  Cosmos DB' -ForegroundColor Cyan
    Write-Host '----------------------------------------' -ForegroundColor Cyan

    if (-not $CosmosAccount) {
        $CosmosAccount = az cosmosdb list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
    }

    if (-not $CosmosAccount) {
        Write-Host "  - No Cosmos DB account found in '$ResourceGroup' (skipping)." -ForegroundColor Yellow
    } else {
        Write-Host "  Account      : $CosmosAccount" -ForegroundColor Gray
        Write-Host "  Role         : $cosmosRoleName" -ForegroundColor Gray
        Write-Host '  Checking existing role assignments...' -ForegroundColor Gray

        $existing = az cosmosdb sql role assignment list `
            --account-name $CosmosAccount `
            --resource-group $ResourceGroup `
            --query "[?roleDefinitionId.ends_with(@, '$cosmosRoleId') && principalId == '$PrincipalId']" `
            --output json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue

        if ($existing -and $existing.Count -gt 0) {
            Write-Host "  + Already assigned: $($existing[0].name)" -ForegroundColor Green
        } else {
            Write-Host '  Creating role assignment...' -ForegroundColor Gray
            $result = az cosmosdb sql role assignment create `
                --account-name $CosmosAccount `
                --resource-group $ResourceGroup `
                --role-definition-id $cosmosRoleId `
                --principal-id $PrincipalId `
                --scope '/' `
                --output json 2>&1

            if ($LASTEXITCODE -ne 0) {
                Write-Host '  ! FAILED:' -ForegroundColor Red
                $result | ForEach-Object { Write-Host "      $_" -ForegroundColor Red }
                $totalErrors++
            } else {
                Write-Host "  + Assigned" -ForegroundColor Green
            }
        }
    }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Azure AI Search roles
# ---------------------------------------------------------------------------
if (-not $SkipSearch) {
    Write-Host '----------------------------------------' -ForegroundColor Cyan
    Write-Host '  Azure AI Search' -ForegroundColor Cyan
    Write-Host '----------------------------------------' -ForegroundColor Cyan

    if (-not $SearchService) {
        $SearchService = az search service list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
    }

    if (-not $SearchService) {
        Write-Host "  - No AI Search service found in '$ResourceGroup' (skipping)." -ForegroundColor Yellow
    } else {
        $searchScope = az search service show `
            --name $SearchService `
            --resource-group $ResourceGroup `
            --query id --output tsv 2>$null

        if (-not $searchScope) {
            Write-Host "  ! Search service '$SearchService' not found in '$ResourceGroup'." -ForegroundColor Red
            $totalErrors++
        } else {
            Write-Host "  Service      : $SearchService" -ForegroundColor Gray
            Write-Host ''

            $rolesToAssign = @(
                @{ Name = 'Search Service Contributor'; Id = $SearchServiceContributorId },
                @{ Name = $searchDataRoleName;          Id = $searchDataRoleId }
            )

            foreach ($role in $rolesToAssign) {
                $roleName = $role.Name
                $roleId   = $role.Id

                Write-Host "  --> $roleName" -ForegroundColor Cyan

                $existing = az role assignment list `
                    --assignee-object-id $PrincipalId `
                    --role $roleId `
                    --scope $searchScope `
                    --output json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue

                if ($existing -and $existing.Count -gt 0) {
                    Write-Host "      + Already assigned (skipping)" -ForegroundColor Green
                    continue
                }

                $result = az role assignment create `
                    --assignee-object-id $PrincipalId `
                    --assignee-principal-type $PrincipalType `
                    --role $roleId `
                    --scope $searchScope `
                    --output json 2>&1

                if ($LASTEXITCODE -ne 0) {
                    Write-Host "      ! FAILED:" -ForegroundColor Red
                    $result | ForEach-Object { Write-Host "        $_" -ForegroundColor Red }
                    $totalErrors++
                    continue
                }

                Write-Host "      + Assigned" -ForegroundColor Green
            }
        }
    }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if ($totalErrors -gt 0) {
    Write-Host '========================================' -ForegroundColor Red
    Write-Host "  $totalErrors role assignment(s) FAILED"  -ForegroundColor Red
    Write-Host '========================================' -ForegroundColor Red
    exit 1
}

Write-Host '========================================' -ForegroundColor Green
Write-Host '  Role assignments complete'              -ForegroundColor Green
Write-Host '========================================' -ForegroundColor Green
Write-Host ''
Write-Host '  NOTE: RBAC role assignments take up to 5 minutes to propagate.' -ForegroundColor Yellow
Write-Host '        Cosmos DB data-plane assignments take up to 60 seconds.' -ForegroundColor Yellow
Write-Host '        If you get a 403 immediately, wait and retry.'           -ForegroundColor Yellow
Write-Host ''
