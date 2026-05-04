#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Assign the Cosmos DB Built-in Data Contributor role to the signed-in user.

.DESCRIPTION
  Cosmos DB uses a separate RBAC system from standard Azure IAM — the
  built-in Reader/Contributor roles do NOT grant access to data. This
  script assigns the data-plane Cosmos DB Built-in Data Contributor role
  (read + write documents) to the currently signed-in Azure CLI user
  on the Cosmos DB account in the specified resource group.

  Required because the deploy.ps1 Bicep deployment provisions Cosmos with
  disableLocalAuth=true and assigns the Function App's managed identity,
  but does NOT grant the developer / operator data-plane access for
  browsing logs in Cosmos Data Explorer.

  See docs/permissions-and-roles.md for full RBAC reference.

.PARAMETER ResourceGroup
  Azure resource group containing the Cosmos DB account.

.PARAMETER CosmosAccount
  Optional. Cosmos DB account name. When omitted, the first Cosmos account
  in the resource group is used.

.PARAMETER PrincipalId
  Optional. Object ID of the principal to assign. Defaults to the signed-in
  Azure CLI user. Pass an SP / group object ID to assign to that identity.

.PARAMETER ReadOnly
  Assign the Built-in Data Reader role instead of Data Contributor.

.EXAMPLE
  .\assign-cosmos-role.ps1 -ResourceGroup nkidambi-cms-website

.EXAMPLE
  .\assign-cosmos-role.ps1 -ResourceGroup nkidambi-cms-website -ReadOnly

.EXAMPLE
  # Assign to a specific service principal
  .\assign-cosmos-role.ps1 -ResourceGroup nkidambi-cms-website `
    -PrincipalId 11111111-2222-3333-4444-555555555555
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroup,
    [string]$CosmosAccount = '',
    [string]$PrincipalId = '',
    [switch]$ReadOnly
)
$ErrorActionPreference = 'Continue'

# Built-in Cosmos DB SQL data-plane role definition IDs (well-known GUIDs).
$DataReaderRoleId      = '00000000-0000-0000-0000-000000000001'
$DataContributorRoleId = '00000000-0000-0000-0000-000000000002'

$roleId   = if ($ReadOnly) { $DataReaderRoleId }      else { $DataContributorRoleId }
$roleName = if ($ReadOnly) { 'Cosmos DB Built-in Data Reader' } else { 'Cosmos DB Built-in Data Contributor' }

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host '  Cosmos DB Data-Plane Role Assignment'   -ForegroundColor Cyan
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
# Resolve Cosmos account
# ---------------------------------------------------------------------------
if (-not $CosmosAccount) {
    $CosmosAccount = az cosmosdb list --resource-group $ResourceGroup --query '[0].name' --output tsv 2>$null
    if (-not $CosmosAccount) {
        Write-Error "No Cosmos DB account found in resource group '$ResourceGroup'."
        exit 1
    }
}
Write-Host "  Cosmos       : $CosmosAccount (rg: $ResourceGroup)" -ForegroundColor Gray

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
    Write-Host "  Principal    : $PrincipalId [explicit]" -ForegroundColor Gray
}

Write-Host "  Role         : $roleName ($roleId)" -ForegroundColor Gray
Write-Host ''

# ---------------------------------------------------------------------------
# Skip if already assigned (idempotent)
# ---------------------------------------------------------------------------
Write-Host '  Checking existing role assignments...' -ForegroundColor Gray
$existing = az cosmosdb sql role assignment list `
    --account-name $CosmosAccount `
    --resource-group $ResourceGroup `
    --query "[?roleDefinitionId.ends_with(@, '$roleId') && principalId == '$PrincipalId']" `
    --output json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue

if ($existing -and $existing.Count -gt 0) {
    Write-Host "  + Already assigned: $($existing[0].name)" -ForegroundColor Green
    Write-Host ''
    Write-Host '  Nothing to do. Existing role assignment is in place.' -ForegroundColor Green
    exit 0
}

# ---------------------------------------------------------------------------
# Create the assignment at account scope ('/').
# ---------------------------------------------------------------------------
Write-Host '  Creating role assignment...' -ForegroundColor Gray
$result = az cosmosdb sql role assignment create `
    --account-name $CosmosAccount `
    --resource-group $ResourceGroup `
    --role-definition-id $roleId `
    --principal-id $PrincipalId `
    --scope '/' `
    --output json 2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host ''
    Write-Host '=== Role assignment FAILED ===' -ForegroundColor Red
    $result | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    exit 1
}

$assignment = $result | Out-String | ConvertFrom-Json -ErrorAction SilentlyContinue
Write-Host ''
Write-Host '========================================' -ForegroundColor Green
Write-Host '  Role assignment created'                -ForegroundColor Green
Write-Host '========================================' -ForegroundColor Green
if ($assignment) {
    Write-Host "  Assignment ID : $($assignment.name)" -ForegroundColor Gray
    Write-Host "  Scope         : $($assignment.scope)" -ForegroundColor Gray
}
Write-Host ''
Write-Host '  NOTE: Cosmos DB data-plane assignments take up to 60 seconds' -ForegroundColor Yellow
Write-Host '        to propagate. If you get a 403 immediately, wait and retry.' -ForegroundColor Yellow
Write-Host ''
Write-Host '  Browse data at: https://cosmos.azure.com (standalone Data Explorer)' -ForegroundColor Gray
Write-Host '  The embedded Azure portal Data Explorer does not reliably support' -ForegroundColor Gray
Write-Host '  Entra ID auth on serverless accounts with disableLocalAuth=true.'  -ForegroundColor Gray
Write-Host ''
