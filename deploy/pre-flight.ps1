<#
.SYNOPSIS
  Pre-flight capacity, quota, and permission checks for the AgenticRetrieval
  AI Search Web Crawler deployment.

.DESCRIPTION
  Validates that the target Azure region has capacity for all resources the
  deploy.ps1 script creates, that required resource providers are registered,
  and that the logged-in user has the necessary permissions to deploy.

  Checks are grouped into numbered steps. Each step reports PASS / WARN / FAIL.
  The script never terminates on errors - it reports all issues and provides a
  summary at the end.

  When -AutoFix is specified, the script attempts to remediate failures:
  - Installs missing local tools (Azure CLI, Bicep) as user-level installs
  - Prompts for Azure login if not authenticated
  - Assigns Contributor and Role Based Access Control Administrator roles
  - Creates policy exemptions for blocking assignments
  - Registers missing resource providers
  - Requests quota increases where CLI support exists
  Items that cannot be auto-fixed are summarized at the end.

.PARAMETER Location
  Target Azure region (e.g., northcentralus, southcentralus).

.PARAMETER SearchSku
  AI Search SKU to check. Default: standard.

.PARAMETER HostingPlanSku
  Function App hosting plan SKU: FC1, Y1, or EP1. Default: FC1.

.PARAMETER EmbeddingSkuName
  Embedding deployment SKU: GlobalStandard, Standard, DataZoneStandard.
  Default: GlobalStandard.

.PARAMETER GptSkuName
  GPT deployment SKU: GlobalStandard, Standard, DataZoneStandard.
  Default: GlobalStandard.

.PARAMETER AutoFix
  When specified, attempts to automatically fix issues found during checks.

.EXAMPLE
  .\pre-flight.ps1 -Location northcentralus

.EXAMPLE
  .\pre-flight.ps1 -Location northcentralus -AutoFix

.EXAMPLE
  .\pre-flight.ps1 -Location eastus2 -SearchSku basic -HostingPlanSku Y1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Location,
    [string]$SearchSku = 'standard',
    [string]$HostingPlanSku = 'FC1',
    [string]$EmbeddingSkuName = 'GlobalStandard',
    [string]$GptSkuName = 'GlobalStandard',
    [switch]$AutoFix
)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
$script:passCount = 0
$script:warnCount = 0
$script:failCount = 0
$script:currentStep = ''
$script:warnItems  = [System.Collections.Generic.List[string]]::new()
$script:failItems  = [System.Collections.Generic.List[string]]::new()

function Write-Pass  { param([string]$Msg) $script:passCount++; Write-Host "       [PASS] $Msg" -ForegroundColor Green }
function Write-Warn  { param([string]$Msg) $script:warnCount++; $script:warnItems.Add("$($script:currentStep) $Msg"); Write-Host "       [WARN] $Msg" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Msg) $script:failCount++; $script:failItems.Add("$($script:currentStep) $Msg"); Write-Host "       [FAIL] $Msg" -ForegroundColor Red }
function Write-Info  { param([string]$Msg) Write-Host "       $Msg" -ForegroundColor Gray }
function Write-Step  { param([string]$Msg) $script:currentStep = ($Msg -replace '\s.*$',''); Write-Host "`n$Msg" -ForegroundColor Yellow }
function Write-Fix   { param([string]$Msg) $script:fixCount++; Write-Host "       [FIX]  $Msg" -ForegroundColor Magenta }

# AutoFix tracking
$script:fixCount = 0
$script:manualFixItems = [System.Collections.Generic.List[string]]::new()
$script:hasReadOnlyLock = $false
$script:policyBlocksRegion = $false
$script:policyBlocksDeployment = $false

function Invoke-AzCli {
    <#
    .SYNOPSIS
      Run an az CLI command and return parsed JSON. Returns $null on error.
    #>
    param([string]$Command, [switch]$RawOutput)
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $result = $null
    try {
        $raw = Invoke-Expression "az $Command --output json 2>&1"
        if ($LASTEXITCODE -eq 0 -and $raw) {
            if ($RawOutput) {
                $result = $raw
            } else {
                $result = $raw | ConvertFrom-Json
            }
        }
    } catch {
        # Swallow - caller checks for $null
    }
    $ErrorActionPreference = $prevEAP
    return $result
}

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  AgenticRetrieval - Pre-Flight Checks" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Target Region  : $Location"
Write-Host "  Search SKU     : $SearchSku"
Write-Host "  Hosting Plan   : $HostingPlanSku"
Write-Host "  Embedding SKU  : $EmbeddingSkuName"
Write-Host "  GPT SKU        : $GptSkuName"
if ($AutoFix) {
    Write-Host "  AutoFix        : " -NoNewline
    Write-Host "ENABLED" -ForegroundColor Magenta
}
Write-Host ""

# =========================================================================
# [1/10] Tool Prerequisites
# =========================================================================
Write-Step "[1/10] Tool Prerequisites"

$prereqFailed = $false

# --- Azure CLI ---
$azCmd = Get-Command az -ErrorAction SilentlyContinue
if (-not $azCmd) {
    if ($AutoFix) {
        Write-Fix "Azure CLI not found - attempting user-level install..."
        try {
            $msiUrl = 'https://aka.ms/installazurecliwindows'
            $msiPath = Join-Path $env:TEMP 'AzureCLI.msi'
            Write-Info "Downloading Azure CLI installer..."
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing
            Write-Info "Installing Azure CLI (user-level, no admin required)..."
            Start-Process msiexec.exe -ArgumentList "/i `"$msiPath`" /qn ALLUSERS=0" -Wait -NoNewWindow
            Remove-Item $msiPath -Force -ErrorAction SilentlyContinue
            # Refresh PATH to pick up the new install
            $userPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
            $machinePath = [Environment]::GetEnvironmentVariable('PATH', 'Machine')
            $env:PATH = "$userPath;$machinePath"
            $azCmd = Get-Command az -ErrorAction SilentlyContinue
            if ($azCmd) {
                Write-Pass "Azure CLI installed successfully: $($azCmd.Source)"
            } else {
                Write-Fail "Azure CLI installed but not found in PATH - restart your terminal"
                $prereqFailed = $true
            }
        } catch {
            Write-Fail "Could not install Azure CLI: $_"
            Write-Info "Install manually: https://learn.microsoft.com/cli/azure/install-azure-cli"
            $prereqFailed = $true
        }
    } else {
        Write-Fail "Azure CLI (az) is not installed or not in PATH"
        Write-Info "Install from: https://learn.microsoft.com/cli/azure/install-azure-cli"
        $prereqFailed = $true
    }
} else {
    Write-Pass "Azure CLI found: $($azCmd.Source)"
}

if (-not $prereqFailed) {
    # --- Azure CLI version ---
    $cliVersion = Invoke-AzCli "version"
    if ($cliVersion) {
        $azVer = $cliVersion.'azure-cli'
        if ($azVer) {
            $major, $minor, $null = $azVer -split '\.'
            if ([int]$major -ge 2 -and [int]$minor -ge 60) {
                Write-Pass "Azure CLI version $azVer (>= 2.60 required)"
            } else {
                if ($AutoFix) {
                    Write-Fix "Azure CLI $azVer is below 2.60 - attempting upgrade..."
                    try {
                        $msiUrl = 'https://aka.ms/installazurecliwindows'
                        $msiPath = Join-Path $env:TEMP 'AzureCLI.msi'
                        Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing
                        Start-Process msiexec.exe -ArgumentList "/i `"$msiPath`" /qn ALLUSERS=0" -Wait -NoNewWindow
                        Remove-Item $msiPath -Force -ErrorAction SilentlyContinue
                        $userPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
                        $machinePath = [Environment]::GetEnvironmentVariable('PATH', 'Machine')
                        $env:PATH = "$userPath;$machinePath"
                        $newVer = Invoke-AzCli "version"
                        if ($newVer -and $newVer.'azure-cli') {
                            Write-Pass "Azure CLI upgraded to $($newVer.'azure-cli')"
                        } else {
                            Write-Warn "Azure CLI upgraded but could not verify version - restart terminal"
                        }
                    } catch {
                        Write-Fail "Could not upgrade Azure CLI: $_"
                        $prereqFailed = $true
                    }
                } else {
                    Write-Fail "Azure CLI version $azVer is below 2.60 - Bicep features used by deploy.ps1 require >= 2.60"
                    Write-Info "Update from: https://learn.microsoft.com/cli/azure/install-azure-cli"
                    $prereqFailed = $true
                }
            }
        }
    } else {
        Write-Fail "Could not determine Azure CLI version"
        $prereqFailed = $true
    }
}

if (-not $prereqFailed) {
    # --- Bicep CLI ---
    $bicepVer = Invoke-AzCli "bicep version" -RawOutput
    if (-not $bicepVer) {
        if ($AutoFix) {
            Write-Fix "Bicep CLI not found - installing via az bicep install..."
            $null = Invoke-AzCli "bicep install"
            $bicepVer = Invoke-AzCli "bicep version" -RawOutput
            if ($bicepVer) {
                $bicepVerStr = ($bicepVer | Select-String -Pattern '\d+\.\d+\.\d+' | ForEach-Object { $_.Matches[0].Value })
                Write-Pass "Bicep CLI installed: version $bicepVerStr"
            } else {
                Write-Fail "Bicep CLI install failed"
                $prereqFailed = $true
            }
        } else {
            Write-Fail "Bicep CLI is not installed (required for infrastructure deployment)"
            Write-Info "Install with: az bicep install"
            $prereqFailed = $true
        }
    } else {
        $bicepVerStr = ($bicepVer | Select-String -Pattern '\d+\.\d+\.\d+' | ForEach-Object { $_.Matches[0].Value })
        if ($bicepVerStr) {
            Write-Pass "Bicep CLI version $bicepVerStr"
        } else {
            Write-Pass "Bicep CLI installed"
        }
    }
}

# --- PowerShell version (always check, not a blocker for AutoFix) ---
$psVer = $PSVersionTable.PSVersion
if ($psVer.Major -ge 7) {
    Write-Pass "PowerShell $psVer (Core)"
} elseif ($psVer.Major -eq 5 -and $psVer.Minor -ge 1) {
    Write-Pass "PowerShell $psVer (Windows PowerShell - compatible)"
} else {
    Write-Warn "PowerShell $psVer - deploy.ps1 targets 5.1+; some features may not work"
}

# --- .NET compression assembly ---
try {
    Add-Type -Assembly 'System.IO.Compression.FileSystem' -ErrorAction Stop
    Write-Pass ".NET System.IO.Compression.FileSystem assembly available"
} catch {
    Write-Fail ".NET System.IO.Compression.FileSystem assembly not available (needed for zip deploy)"
    $prereqFailed = $true
}

# --- Repo file structure ---
$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..') -ErrorAction SilentlyContinue
$requiredFiles = @(
    @{ Path = 'infra/main.bicep';   Desc = 'Bicep template (infrastructure)' },
    @{ Path = '../function_app.py'; Desc = 'Function App entry point' },
    @{ Path = '../host.json';       Desc = 'Function App host config' },
    @{ Path = '../requirements.txt';Desc = 'Python dependencies' }
)
$missingFiles = 0
foreach ($rf in $requiredFiles) {
    $fullPath = Join-Path $PSScriptRoot $rf.Path
    if (Test-Path $fullPath) {
        Write-Pass "$($rf.Desc): $(Split-Path $rf.Path -Leaf)"
    } else {
        Write-Fail "$($rf.Desc) not found: $($rf.Path)"
        $missingFiles++
    }
}
if ($missingFiles -gt 0) {
    Write-Info "Ensure you cloned the full repo and are running from the deploy/ folder"
    $prereqFailed = $true
}

# If critical prereqs failed, skip all remaining steps
if ($prereqFailed) {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host "  Local prerequisites failed. All remaining checks are skipped" -ForegroundColor Red
    Write-Host "  until local software and file issues are resolved." -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red

    # Jump to summary
    $totalChecks = $script:passCount + $script:warnCount + $script:failCount
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  Pre-Flight Summary for $Location" -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Total checks : $totalChecks" -ForegroundColor White
    Write-Host "  Passed       : $script:passCount" -ForegroundColor Green
    if ($script:warnCount -gt 0) { Write-Host "  Warnings     : $script:warnCount" -ForegroundColor Yellow }
    else { Write-Host "  Warnings     : 0" -ForegroundColor White }
    Write-Host "  Failed       : $script:failCount" -ForegroundColor Red
    if ($AutoFix -and $script:fixCount -gt 0) { Write-Host "  Auto-fixed   : $script:fixCount" -ForegroundColor Magenta }
    Write-Host ""
    Write-Host "  Result: NOT READY - fix local prerequisites first" -ForegroundColor Red
    Write-Host ""
    exit 1
}

# =========================================================================
# [2/10] Azure CLI Login & Account
# =========================================================================
Write-Step "[2/10] Azure Login & Account"

$account = Invoke-AzCli "account show"
if (-not $account) {
    if ($AutoFix) {
        Write-Fix "Not logged into Azure CLI - launching interactive login..."
        Write-Info "A browser window will open for authentication..."
        $loginResult = Invoke-AzCli "login"
        if ($loginResult) {
            $account = Invoke-AzCli "account show"
            if ($account) {
                Write-Pass "Successfully logged in"
            } else {
                Write-Fail "Login completed but could not retrieve account details"
                $script:manualFixItems.Add("[2/10] Azure login failed - run 'az login' manually")
            }
        } else {
            Write-Fail "Azure login failed"
            $script:manualFixItems.Add("[2/10] Azure login failed - run 'az login' manually")
        }
    } else {
        Write-Fail "Not logged into Azure CLI. Run 'az login' first."
    }
}

if (-not $account) {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host "  Cannot continue without Azure login. Exiting." -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red
    exit 1
}

$userName = if ($account.user.name) { $account.user.name } else { '(unknown)' }
$subName  = if ($account.name) { $account.name } else { '(unknown)' }
$subId    = if ($account.id) { $account.id } else { '(unknown)' }
$tenantId = if ($account.tenantId) { $account.tenantId } else { '(unknown)' }

Write-Pass "Logged in as: $userName"
Write-Info "Subscription : $subName ($subId)"
Write-Info "Tenant       : $tenantId"

# Check subscription state and spending limit
$subDetails = Invoke-AzCli "account show --query ""{state:state, spendingLimit:spendingLimit}"""
if ($subDetails) {
    if ($subDetails.state -ne 'Enabled') {
        Write-Fail "Subscription state: $($subDetails.state) (must be Enabled)"
    }
    if ($subDetails.spendingLimit -and $subDetails.spendingLimit -ne 'Off') {
        Write-Warn "Subscription has a spending limit ($($subDetails.spendingLimit)) - deployment may fail when limit is reached"
        Write-Info "Remove the spending limit in the Azure portal under Cost Management + Billing"
    } else {
        Write-Pass "No spending limit on subscription"
    }
}

# Check for subscription-level ReadOnly lock (blocks ALL writes - nothing can deploy)
$roLocks = Invoke-AzCli "lock list --query `"[?level=='ReadOnly']`""
if ($roLocks -and @($roLocks).Count -gt 0) {
    $script:hasReadOnlyLock = $true
    $roNames = ($roLocks | ForEach-Object { $_.name }) -join ', '
    Write-Fail "Subscription has ReadOnly lock(s): $roNames"
    Write-Info "A ReadOnly lock prevents ALL resource creation and modification."
    Write-Info "Remove the lock before deploying: az lock delete --name <lock-name>"
    if ($AutoFix) {
        $script:manualFixItems.Add("[2/10] Subscription has ReadOnly lock(s): $roNames - remove before deploying")
    }
}

# =========================================================================
# [3/10] Deployer Permissions (action-level check for custom RBAC support)
# =========================================================================
Write-Step "[3/10] Deployer Permissions"

# All actions that deploy.ps1 + Bicep actually require
$requiredActions = @(
    # Resource Group
    'Microsoft.Resources/subscriptions/resourceGroups/write',
    'Microsoft.Resources/subscriptions/resourceGroups/read',
    # ARM Deployments
    'Microsoft.Resources/deployments/write',
    'Microsoft.Resources/deployments/read',
    'Microsoft.Resources/deployments/validate/action',
    'Microsoft.Resources/deployments/whatIf/action',
    'Microsoft.Resources/deployments/operationStatuses/read',
    # Provider registration
    'Microsoft.EventGrid/register/action',
    # Storage
    'Microsoft.Storage/storageAccounts/write',
    'Microsoft.Storage/storageAccounts/read',
    'Microsoft.Storage/storageAccounts/listKeys/action',
    'Microsoft.Storage/storageAccounts/blobServices/write',
    'Microsoft.Storage/storageAccounts/blobServices/read',
    'Microsoft.Storage/storageAccounts/blobServices/containers/write',
    'Microsoft.Storage/storageAccounts/blobServices/containers/read',
    'Microsoft.Storage/storageAccounts/queueServices/write',
    'Microsoft.Storage/storageAccounts/queueServices/read',
    'Microsoft.Storage/storageAccounts/queueServices/queues/write',
    'Microsoft.Storage/storageAccounts/queueServices/queues/read',
    # Log Analytics + App Insights
    'Microsoft.OperationalInsights/workspaces/write',
    'Microsoft.OperationalInsights/workspaces/read',
    'Microsoft.Insights/components/write',
    'Microsoft.Insights/components/read',
    # Cosmos DB
    'Microsoft.DocumentDB/databaseAccounts/write',
    'Microsoft.DocumentDB/databaseAccounts/read',
    'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/write',
    'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/read',
    'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/write',
    'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/read',
    'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments/write',
    'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments/read',
    'Microsoft.DocumentDB/databaseAccounts/sqlRoleDefinitions/read',
    # Cognitive Services / AI Foundry
    'Microsoft.CognitiveServices/accounts/write',
    'Microsoft.CognitiveServices/accounts/read',
    'Microsoft.CognitiveServices/accounts/projects/write',
    'Microsoft.CognitiveServices/accounts/projects/read',
    'Microsoft.CognitiveServices/accounts/deployments/write',
    'Microsoft.CognitiveServices/accounts/deployments/read',
    # AI Search
    'Microsoft.Search/searchServices/write',
    'Microsoft.Search/searchServices/read',
    # Function App
    'Microsoft.Web/serverfarms/write',
    'Microsoft.Web/serverfarms/read',
    'Microsoft.Web/sites/write',
    'Microsoft.Web/sites/read',
    'Microsoft.Web/sites/publish/action',
    'Microsoft.Web/sites/functions/read',
    'Microsoft.Web/sites/host/listkeys/action',
    # RBAC
    'Microsoft.Authorization/roleAssignments/write',
    'Microsoft.Authorization/roleAssignments/read',
    'Microsoft.Authorization/roleDefinitions/read',
    # Event Grid
    'Microsoft.EventGrid/systemTopics/write',
    'Microsoft.EventGrid/systemTopics/read',
    'Microsoft.EventGrid/systemTopics/eventSubscriptions/write',
    'Microsoft.EventGrid/systemTopics/eventSubscriptions/read'
)

# Get all role assignments for the current user (inherited = includes sub/MG scope)
Write-Info "Retrieving role assignments..."
$roleAssignments = Invoke-AzCli "role assignment list --assignee '$($account.user.name)' --include-inherited --query ""[].roleDefinitionName"" "
if (-not $roleAssignments) {
    Write-Warn "Could not retrieve role assignments for current user"
    Write-Info "Deploy requires permissions for: Resources, Storage, Cosmos DB, AI Services, Search, Web, EventGrid, RBAC"
} else {
    $uniqueRoles = @($roleAssignments | Sort-Object -Unique)
    Write-Info "Assigned roles ($($uniqueRoles.Count)):"
    foreach ($r in $uniqueRoles) {
        Write-Info "  - $r"
    }

    # Collect per-role permission sets (notActions only subtract within the same role)
    $rolePermissions = [System.Collections.Generic.List[PSCustomObject]]::new()

    Write-Info "Resolving role definitions..."
    $roleIndex = 0
    foreach ($role in $uniqueRoles) {
        $roleIndex++
        Write-Host "       Resolving $roleIndex/$($uniqueRoles.Count): $role...                                        `r" -ForegroundColor DarkGray -NoNewline
        $roleDef = Invoke-AzCli "role definition list --name '$role' --query ""[0].{actions:permissions[0].actions, notActions:permissions[0].notActions}"""
        if ($roleDef) {
            $rolePermissions.Add([PSCustomObject]@{
                Name       = $role
                Actions    = @($roleDef.actions)
                NotActions = @($roleDef.notActions)
            })
        }
    }
    Write-Host "       Resolved $($uniqueRoles.Count) role definitions                                              " -ForegroundColor Gray

    # Wildcard match: Azure RBAC uses patterns like *, Microsoft.Storage/*, Microsoft.Storage/storageAccounts/*
    function Test-ActionMatch {
        param([string]$Pattern, [string]$Action)
        if ($Pattern -eq '*') { return $true }
        # Convert Azure wildcard pattern to regex: * -> .*
        $regex = '^' + [regex]::Escape($Pattern).Replace('\*', '.*') + '$'
        return $Action -match $regex
    }

    function Test-ActionAllowed {
        <#
        .SYNOPSIS
          Azure RBAC: an action is allowed if ANY role grants it.
          notActions only carve out exceptions within the SAME role definition,
          not across roles. So we evaluate each role independently.
        #>
        param([string]$Action, [System.Collections.Generic.List[PSCustomObject]]$RolePermissions)
        foreach ($rp in $RolePermissions) {
            # Check if this role's actions match
            $granted = $false
            foreach ($a in $rp.Actions) {
                if (Test-ActionMatch -Pattern $a -Action $Action) { $granted = $true; break }
            }
            if (-not $granted) { continue }
            # Check if this role's notActions exclude it
            $excluded = $false
            foreach ($d in $rp.NotActions) {
                if (Test-ActionMatch -Pattern $d -Action $Action) { $excluded = $true; break }
            }
            if (-not $excluded) { return $true }
        }
        return $false
    }

    # Check each required action
    Write-Info "Checking $($requiredActions.Count) required actions against role permissions..."
    $missingActions = @()
    foreach ($action in $requiredActions) {
        if (-not (Test-ActionAllowed -Action $action -RolePermissions $rolePermissions)) {
            $missingActions += $action
        }
    }

    if ($missingActions.Count -eq 0) {
        Write-Pass "All $($requiredActions.Count) required actions are permitted by assigned roles"
    } else {
        Write-Fail "Missing $($missingActions.Count) of $($requiredActions.Count) required actions:"
        # Group missing actions by provider for readability
        $grouped = $missingActions | Group-Object { ($_ -split '/')[0..1] -join '/' }
        foreach ($g in $grouped | Sort-Object Name) {
            Write-Info "  $($g.Name):"
            foreach ($a in $g.Group) {
                $shortAction = $a.Substring($g.Name.Length + 1)
                Write-Info "    - $shortAction"
            }
        }

        if ($AutoFix) {
            Write-Fix "Attempting to assign Contributor and Role Based Access Control Administrator roles..."
            $rolesToAssign = @('Contributor', 'Role Based Access Control Administrator')
            $assignedOk = $true
            foreach ($roleName in $rolesToAssign) {
                if ($roleName -in $uniqueRoles) {
                    Write-Info "  $roleName - already assigned"
                    continue
                }
                Write-Info "  Assigning $roleName at subscription scope..."
                $assignResult = Invoke-AzCli "role assignment create --assignee '$($account.user.name)' --role '$roleName' --scope '/subscriptions/$subId'"
                if ($assignResult) {
                    Write-Pass "$roleName role assigned successfully"
                } else {
                    Write-Fail "Could not assign $roleName - insufficient privileges"
                    $assignedOk = $false
                }
            }
            if (-not $assignedOk) {
                $script:manualFixItems.Add("[3/10] Could not assign required roles - ask a subscription Owner/UAA to grant: $($rolesToAssign -join ', ')")
            } else {
                Write-Info "Role assignments may take 1-2 minutes to propagate"
            }
        } else {
            Write-Info "These actions must be granted via a custom or built-in role on the target scope"
        }
    }
    Write-Info "Note: Resource-group-scoped roles are also sufficient but cannot be verified before RG creation"
}

# =========================================================================
# [4/10] Azure Policy Evaluation
# =========================================================================
Write-Step "[4/10] Azure Policy Restrictions"

Write-Info "Retrieving policy assignments at subscription scope..."
$allPolicyAssignments = Invoke-AzCli "policy assignment list --query ""[].{name:name, displayName:displayName, policyDefinitionId:policyDefinitionId, parameters:parameters, enforcementMode:enforcementMode}"""
if (-not $allPolicyAssignments) {
    Write-Pass "No policy assignments found at subscription scope"
} else {
    $enforcedPolicies = @($allPolicyAssignments | Where-Object { $_.enforcementMode -eq 'Default' })
    $auditOnlyPolicies = @($allPolicyAssignments | Where-Object { $_.enforcementMode -ne 'Default' })
    Write-Info "Found $(@($allPolicyAssignments).Count) policy assignment(s): $($enforcedPolicies.Count) enforced, $($auditOnlyPolicies.Count) audit-only"

    # List all assignments for visibility
    foreach ($pa in $allPolicyAssignments) {
        $mode = if ($pa.enforcementMode -eq 'Default') { 'Enforced' } else { 'Audit-only' }
        $dn = if ($pa.displayName) { $pa.displayName } else { $pa.name }
        Write-Info "  - [$mode] $dn"
    }

    if ($enforcedPolicies.Count -eq 0) {
        Write-Pass "No enforced (blocking) policies - all $($auditOnlyPolicies.Count) are audit-only"
    } else {
        Write-Info "Checking $($enforcedPolicies.Count) enforced policy assignment(s) for blockers..."

    # Resource types this deployment creates
    $requiredResourceTypes = @(
        'Microsoft.Resources/deployments',
        'Microsoft.Storage/storageAccounts',
        'Microsoft.Storage/storageAccounts/blobServices',
        'Microsoft.Storage/storageAccounts/blobServices/containers',
        'Microsoft.Storage/storageAccounts/queueServices',
        'Microsoft.Storage/storageAccounts/queueServices/queues',
        'Microsoft.DocumentDB/databaseAccounts',
        'Microsoft.DocumentDB/databaseAccounts/sqlDatabases',
        'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers',
        'Microsoft.Search/searchServices',
        'Microsoft.CognitiveServices/accounts',
        'Microsoft.CognitiveServices/accounts/deployments',
        'Microsoft.Web/serverfarms',
        'Microsoft.Web/sites',
        'Microsoft.EventGrid/systemTopics',
        'Microsoft.EventGrid/systemTopics/eventSubscriptions',
        'Microsoft.OperationalInsights/workspaces',
        'Microsoft.Insights/components',
        'Microsoft.Authorization/roleAssignments'
    )

    # Known built-in policy definition IDs that commonly block deployments
    # Format: last segment of the policyDefinitionId is the GUID
    $policyChecks = @{
        # Allowed locations (resources)
        'e56962a6-4747-49cd-b67b-bf8b01975c4c' = 'AllowedLocations'
        # Allowed locations (resource groups)
        'e765b5de-1225-4ba3-bd56-1ac6695af988' = 'AllowedLocationsRG'
        # Allowed resource types
        'a08ec900-254a-4555-9bf5-e42af04b5c5c' = 'AllowedResourceTypes'
        # Not allowed resource types
        '6c112d4e-5bc7-47ae-a041-ea2d9dccd749' = 'NotAllowedResourceTypes'
        # Allowed storage account SKUs
        '7433c107-6db4-4ad1-b57a-a76dce0154a1' = 'AllowedStorageSKUs'
        # Require a tag on resources
        '871b6d14-10aa-478d-b590-94f262ecfa99' = 'RequireTagOnResources'
        # Require a tag on resource groups
        '96670d01-0a4d-4649-9c89-2d3abc0a5025' = 'RequireTagOnRG'
        # Storage accounts should restrict network access
        '34c877ad-507e-4c82-993e-3452a6e0ad3c' = 'StorageNetworkRestriction'
        # Cognitive Services should restrict network access
        '037eea7a-bd0a-46c5-9a66-03bbe78381d3' = 'CogServicesNetworkRestriction'
        # Cognitive Services should use private link
        'cddd188c-4b82-4c48-a19d-ddf74ee66a01' = 'CogServicesPrivateLink'
        # Storage accounts should use private link
        '6edd7eda-6dd8-40f7-810d-67160c639cd9' = 'StoragePrivateLink'
        # Cosmos DB should use private link
        '58440f8a-10c5-4151-bdce-dfbaad4a20b7' = 'CosmosDBPrivateLink'
        # Search services should use private link
        '0fda3595-9f2b-4592-8675-4231d6fa82fe' = 'SearchPrivateLink'
        # Storage accounts should disable public network access
        'b2982f36-99f2-4db5-8eff-283140c09693' = 'StoragePublicNetworkAccess'
        # Azure Cosmos DB should disable public network access
        '797b37f7-06b8-444c-b1ad-fc62867f335a' = 'CosmosDBPublicNetworkAccess'
        # Azure AI Search services should disable public network access
        'ee980b6d-0eca-4501-8d54-f6290fd512c3' = 'SearchPublicNetworkAccess'
        # Cognitive Services accounts should disable public network access (deprecated)
        '0725b4dd-7e76-479c-a735-68e7ee23d5ca' = 'CogServicesPublicNetworkAccess'
        # Function apps should disable public network access
        '969ac98b-88a8-449f-883c-2e9adb123127' = 'FunctionAppPublicNetworkAccess'
        # App Service apps should disable public network access
        '1b5ef780-c53c-4a64-87f3-bb9c8c8094ba' = 'AppServicePublicNetworkAccess'
        # Allowed virtual machine size SKUs (unlikely but sometimes applied broadly)
        'cccc23c7-8427-4f53-ad12-b6a63eb452b3' = 'AllowedVMSKUs'
    }

    $policyIssues = 0
    $blockingAssignments = [System.Collections.Generic.List[object]]::new()

    foreach ($pa in $enforcedPolicies) {
        $defId = $pa.policyDefinitionId
        if (-not $defId) { continue }

        $displayName = if ($pa.displayName) { $pa.displayName } else { $pa.name }
        $isInitiative = $defId -match 'policySetDefinitions'

        # Build a list of (defGuid, policyType, refId) tuples to evaluate.
        # For a standalone policy, there is one entry with no refId.
        # For an initiative, we resolve each definition within it.
        $defsToCheck = @()

        if ($isInitiative) {
            # Resolve individual definitions within the initiative
            $setDefs = Invoke-AzCli "policy set-definition show --name '$(($defId -split '/')[-1])' --query ""policyDefinitions[].{defId:policyDefinitionId, refId:policyDefinitionReferenceId}"""
            if ($setDefs) {
                foreach ($sd in $setDefs) {
                    $sdGuid = ($sd.defId -split '/')[-1]
                    $sdType = $policyChecks[$sdGuid]
                    if ($sdType) {
                        $defsToCheck += @{ Guid = $sdGuid; Type = $sdType; RefId = $sd.refId }
                    }
                }
            }
            if ($defsToCheck.Count -eq 0) {
                # Initiative has no known blocking definitions - skip detailed checks
                continue
            }
        } else {
            # Standalone policy
            $defGuid = ($defId -split '/')[-1]
            $policyType = $policyChecks[$defGuid]
            if (-not $policyType) { continue }
            $defsToCheck += @{ Guid = $defGuid; Type = $policyType; RefId = $null }
        }

        # Track which definition reference IDs within this assignment are blockers
        $blockingRefIds = [System.Collections.Generic.List[string]]::new()

        foreach ($defEntry in $defsToCheck) {
            $policyType = $defEntry.Type
            $isBlocking = $false

            # Resolve the actual policy effect (Deny, Audit, etc.)
            $policyEffect = $null
            $policyDefDetail = Invoke-AzCli "policy definition show --name '$($defEntry.Guid)' --query ""{effect:policyRule.then.effect}"""
            if ($policyDefDetail -and $policyDefDetail.effect) {
                $policyEffect = $policyDefDetail.effect
                # Effect can be a parameter reference like "[parameters('effect')]"
                if ($policyEffect -match '\[parameters\(') {
                    $effectParamName = ($policyEffect -replace ".*parameters\('" -replace "'\).*")
                    # Check assignment-level parameter override first
                    if ($pa.parameters -and $pa.parameters.$effectParamName) {
                        $policyEffect = $pa.parameters.$effectParamName.value
                    } else {
                        # Fall back to definition default
                        $defParams = Invoke-AzCli "policy definition show --name '$($defEntry.Guid)' --query ""parameters.$effectParamName.defaultValue"""
                        if ($defParams) { $policyEffect = $defParams }
                    }
                }
            }

        switch ($policyType) {
            'AllowedLocations' {
                $allowedLocs = @()
                if ($pa.parameters -and $pa.parameters.listOfAllowedLocations) {
                    $allowedLocs = @($pa.parameters.listOfAllowedLocations.value)
                }
                if ($allowedLocs.Count -gt 0) {
                    $normalizedLocation = $Location.ToLower().Replace(' ', '')
                    $normalizedAllowed = $allowedLocs | ForEach-Object { $_.ToLower().Replace(' ', '') }
                    if ($normalizedLocation -in $normalizedAllowed) {
                        Write-Pass "Allowed Locations: $Location is permitted"
                    } else {
                        Write-Fail "Allowed Locations policy blocks $Location"
                        Write-Info "Policy: $displayName"
                        Write-Info "Allowed: $($allowedLocs -join ', ')"
                        $policyIssues++
                        $isBlocking = $true
                        $script:policyBlocksRegion = $true
                    }
                }
            }
            'AllowedLocationsRG' {
                $allowedLocs = @()
                if ($pa.parameters -and $pa.parameters.listOfAllowedLocations) {
                    $allowedLocs = @($pa.parameters.listOfAllowedLocations.value)
                }
                if ($allowedLocs.Count -gt 0) {
                    $normalizedLocation = $Location.ToLower().Replace(' ', '')
                    $normalizedAllowed = $allowedLocs | ForEach-Object { $_.ToLower().Replace(' ', '') }
                    if ($normalizedLocation -in $normalizedAllowed) {
                        Write-Pass "Allowed RG Locations: $Location is permitted"
                    } else {
                        Write-Fail "Allowed RG Locations policy blocks $Location"
                        Write-Info "Policy: $displayName"
                        Write-Info "Allowed: $($allowedLocs -join ', ')"
                        $policyIssues++
                        $isBlocking = $true
                        $script:policyBlocksRegion = $true
                    }
                }
            }
            'AllowedResourceTypes' {
                $allowedTypes = @()
                if ($pa.parameters -and $pa.parameters.listOfResourceTypesAllowed) {
                    $allowedTypes = @($pa.parameters.listOfResourceTypesAllowed.value | ForEach-Object { $_.ToLower() })
                }
                if ($allowedTypes.Count -gt 0) {
                    $blocked = @($requiredResourceTypes | Where-Object { $_.ToLower() -notin $allowedTypes })
                    if ($blocked.Count -eq 0) {
                        Write-Pass "Allowed Resource Types: all $($requiredResourceTypes.Count) required types permitted"
                    } else {
                        Write-Fail "Allowed Resource Types policy blocks $($blocked.Count) required type(s)"
                        Write-Info "Policy: $displayName"
                        foreach ($b in $blocked) { Write-Info "  - $b" }
                        $policyIssues++
                        $isBlocking = $true
                    }
                }
            }
            'NotAllowedResourceTypes' {
                $deniedTypes = @()
                if ($pa.parameters -and $pa.parameters.listOfResourceTypesNotAllowed) {
                    $deniedTypes = @($pa.parameters.listOfResourceTypesNotAllowed.value | ForEach-Object { $_.ToLower() })
                }
                if ($deniedTypes.Count -gt 0) {
                    $blocked = @($requiredResourceTypes | Where-Object { $_.ToLower() -in $deniedTypes })
                    if ($blocked.Count -eq 0) {
                        Write-Pass "Not Allowed Resource Types: none of our types are blocked"
                    } else {
                        Write-Fail "Not Allowed Resource Types policy blocks $($blocked.Count) required type(s)"
                        Write-Info "Policy: $displayName"
                        foreach ($b in $blocked) { Write-Info "  - $b" }
                        $policyIssues++
                        $isBlocking = $true
                    }
                }
            }
            'AllowedStorageSKUs' {
                $allowedSkus = @()
                if ($pa.parameters -and $pa.parameters.listOfAllowedSKUs) {
                    $allowedSkus = @($pa.parameters.listOfAllowedSKUs.value | ForEach-Object { $_.ToLower() })
                }
                if ($allowedSkus.Count -gt 0) {
                    if ('standard_lrs' -in $allowedSkus) {
                        Write-Pass "Storage SKU policy: Standard_LRS is permitted"
                    } else {
                        Write-Fail "Storage SKU policy does not allow Standard_LRS (used by deploy)"
                        Write-Info "Policy: $displayName"
                        Write-Info "Allowed: $($allowedSkus -join ', ')"
                        $policyIssues++
                        $isBlocking = $true
                    }
                }
            }
            { $_ -in 'RequireTagOnResources', 'RequireTagOnRG' } {
                $tagName = ''
                if ($pa.parameters -and $pa.parameters.tagName) {
                    $tagName = $pa.parameters.tagName.value
                }
                $scope = if ($policyType -eq 'RequireTagOnRG') { 'resource groups' } else { 'resources' }
                $effectLabel = if ($policyEffect) { $policyEffect } else { 'Unknown' }
                if ($policyEffect -ieq 'Deny') {
                    Write-Fail "Tag requirement on $($scope): '$tagName' required (effect: Deny)"
                    Write-Info "Policy: $displayName"
                    Write-Info "deploy.ps1 does not apply tags - deployment WILL be blocked"
                } else {
                    Write-Warn "Tag requirement on $($scope): '$tagName' required (effect: $effectLabel)"
                    Write-Info "Policy: $displayName"
                    Write-Info "deploy.ps1 does not apply tags - resources will be non-compliant"
                }
                Write-Info "Consider applying tags manually after RG creation, or modify deploy.ps1"
                $policyIssues++
                $isBlocking = $true
            }
            { $_ -match 'PublicNetworkAccess' } {
                $svcLabel = switch -Wildcard ($_) {
                    'Storage*'       { 'Storage Account' }
                    'CosmosDB*'      { 'Cosmos DB' }
                    'Search*'        { 'AI Search' }
                    'CogServices*'   { 'AI Services / Cognitive Services' }
                    'FunctionApp*'   { 'Function App' }
                    'AppService*'    { 'App Service' }
                    default          { 'PaaS service' }
                }
                $effectLabel = if ($policyEffect) { $policyEffect } else { 'Unknown' }
                if ($policyEffect -ieq 'Deny') {
                    Write-Fail "$svcLabel public network access: DENIED by policy ($displayName)"
                    Write-Info "This solution creates $svcLabel resources with public network access enabled"
                    Write-Info "Deployment will fail unless the policy is exempted or private networking is configured"
                } else {
                    Write-Warn "$svcLabel public network access policy ($effectLabel): $displayName"
                    Write-Info "Effect is $effectLabel (not Deny) - deployment will proceed but may be flagged as non-compliant"
                }
                $policyIssues++
                $isBlocking = $true
            }
            { $_ -match 'NetworkRestriction|PrivateLink' } {
                $effectLabel = if ($policyEffect) { $policyEffect } else { 'Unknown' }
                if ($policyEffect -ieq 'Deny') {
                    Write-Fail "Network restriction policy DENIES deployment: $displayName"
                    Write-Info "Policy requires private endpoints or VNet service endpoints"
                    Write-Info "deploy.ps1 creates resources with default (public) network settings - deployment will fail"
                } else {
                    Write-Warn "Network restriction policy ($effectLabel): $displayName"
                    Write-Info "Effect is $effectLabel (not Deny) - deployment will proceed but resources will be non-compliant"
                    Write-Info "deploy.ps1 creates resources with default (public) network settings"
                }
                $policyIssues++
                $isBlocking = $true
            }
        }
            if ($isBlocking -and $defEntry.RefId) {
                $blockingRefIds.Add($defEntry.RefId)
            }
        } # end foreach defEntry

        if ($blockingRefIds.Count -gt 0) {
            # Initiative with specific blocking definitions
            $ba = $pa.PSObject.Copy()
            $ba | Add-Member -NotePropertyName 'blockingRefIds' -NotePropertyValue $blockingRefIds -Force
            $ba | Add-Member -NotePropertyName 'isInitiative' -NotePropertyValue $true -Force
            $blockingAssignments.Add($ba)
        } elseif (-not $isInitiative -and $isBlocking) {
            # Standalone policy that was blocking
            $ba = $pa.PSObject.Copy()
            $ba | Add-Member -NotePropertyName 'blockingRefIds' -NotePropertyValue $null -Force
            $ba | Add-Member -NotePropertyName 'isInitiative' -NotePropertyValue $false -Force
            $blockingAssignments.Add($ba)
        }
    }

    if ($policyIssues -eq 0) {
        Write-Pass "No blocking policies detected among $($enforcedPolicies.Count) enforced assignment(s)"
    } elseif ($policyIssues -gt 0) {
        $script:policyBlocksDeployment = $true
    } else {
        if ($AutoFix -and $blockingAssignments.Count -gt 0) {
            Write-Fix "Attempting to create policy exemptions for blocking assignments..."
            foreach ($ba in $blockingAssignments) {
                $baName = if ($ba.displayName) { $ba.displayName } else { $ba.name }
                $exemptionName = "preflight-exempt-$($ba.name)" -replace '[^a-zA-Z0-9\-]', '' | ForEach-Object { $_.Substring(0, [Math]::Min($_.Length, 64)) }

                if ($ba.isInitiative -and $ba.blockingRefIds -and $ba.blockingRefIds.Count -gt 0) {
                    # Scope exemption to specific definitions within the initiative
                    $refIdArgs = ($ba.blockingRefIds | ForEach-Object { "'$_'" }) -join ' '
                    Write-Info "  Creating scoped exemption for $($ba.blockingRefIds.Count) definition(s) in initiative: $baName"
                    foreach ($rid in $ba.blockingRefIds) {
                        Write-Info "    - $rid"
                    }
                    $exemptResult = Invoke-AzCli "policy exemption create --name '$exemptionName' --policy-assignment '$($ba.name)' --policy-definition-reference-ids $refIdArgs --exemption-category 'Waiver' --display-name 'Pre-flight auto-exemption: $baName' --description 'Created by pre-flight.ps1 -AutoFix to unblock deployment (scoped to specific definitions)'"
                } else {
                    Write-Info "  Creating exemption for: $baName"
                    $exemptResult = Invoke-AzCli "policy exemption create --name '$exemptionName' --policy-assignment '$($ba.name)' --exemption-category 'Waiver' --display-name 'Pre-flight auto-exemption: $baName' --description 'Created by pre-flight.ps1 -AutoFix to unblock deployment'"
                }

                if ($exemptResult) {
                    Write-Pass "Exemption created: $exemptionName"
                } else {
                    Write-Fail "Could not create exemption for: $baName"
                    $script:manualFixItems.Add("[4/10] Policy '$baName' blocks deployment - create exemption or modify policy manually")
                }
            }
        } else {
            Write-Info "$policyIssues policy issue(s) found among enforced assignments - review above for details"
        }
    }
    } # end enforced policies check
}

# =========================================================================
# [5/10] Resource Providers
# =========================================================================
Write-Step "[5/10] Resource Provider Registration"

$requiredProviders = @(
    'Microsoft.Storage',
    'Microsoft.DocumentDB',
    'Microsoft.Search',
    'Microsoft.CognitiveServices',
    'Microsoft.Web',
    'Microsoft.EventGrid',
    'Microsoft.Insights',
    'Microsoft.OperationalInsights'
)

foreach ($ns in $requiredProviders) {
    $provider = Invoke-AzCli "provider show --namespace $ns --query ""{state:registrationState, namespace:namespace}"""
    if (-not $provider) {
        Write-Fail "$ns - could not query registration state"
    } elseif ($provider.state -eq 'Registered') {
        Write-Pass "$ns - Registered"
    } elseif ($provider.state -eq 'Registering') {
        Write-Warn "$ns - Registering (may take a few minutes)"
    } else {
        if ($AutoFix) {
            Write-Fix "$ns - $($provider.state) - attempting registration..."
            $regResult = Invoke-AzCli "provider register --namespace $ns --wait"
            if (-not $regResult) {
                # --wait may not return JSON; re-check state
                $recheck = Invoke-AzCli "provider show --namespace $ns --query ""{state:registrationState}"""
                if ($recheck -and $recheck.state -eq 'Registered') {
                    Write-Pass "$ns - Registered (auto-fixed)"
                } elseif ($recheck -and $recheck.state -eq 'Registering') {
                    Write-Warn "$ns - Registration started (propagation in progress, may take a few minutes)"
                } else {
                    Write-Fail "$ns - Registration attempt returned: $($recheck.state)"
                    $script:manualFixItems.Add("[5/10] Resource provider $ns not registered - run: az provider register --namespace $ns")
                }
            } else {
                Write-Pass "$ns - Registered (auto-fixed)"
            }
        } else {
            Write-Warn "$ns - $($provider.state) (deploy.ps1 will attempt auto-registration for EventGrid; others may need manual registration)"
            Write-Info "To register: az provider register --namespace $ns"
        }
    }
}

# =========================================================================
# [6/10] AI Search Capacity
# =========================================================================
Write-Step "[6/10] AI Search Capacity ($SearchSku SKU)"

if ($script:policyBlocksRegion) {
    Write-Warn "Skipping capacity checks (steps 6-10) - Azure Policy blocks deployment in $Location"
    Write-Info "Resolve the Allowed Locations policy issue first, or choose a permitted region"
} else {

$searchUsage = Invoke-AzCli "search usage list --location $Location"
if (-not $searchUsage) {
    Write-Fail "Could not query AI Search capacity for $Location - check region name and CLI version"
} else {
    $targetSku = $searchUsage | Where-Object { $_.name.value -eq $SearchSku }
    if (-not $targetSku) {
        Write-Fail "SKU '$SearchSku' not found in $Location"
        Write-Info "Available SKUs:"
        foreach ($sku in $searchUsage) {
            if ($sku.limit -gt 0) {
                Write-Info "  $($sku.name.localizedValue): $($sku.currentValue)/$($sku.limit)"
            }
        }
    } else {
        $current = [int]$targetSku.currentValue
        $limit   = [int]$targetSku.limit
        $display = $targetSku.name.localizedValue
        if ($limit -eq 0) {
            Write-Fail "$display - not available in $Location (limit = 0)"
            Write-Info "Try a different region: northcentralus, southcentralus"
            if ($AutoFix) {
                $script:manualFixItems.Add("[6/10] AI Search SKU '$SearchSku' not available in $Location (limit=0) - choose a different region")
            }
        } elseif ($current -ge $limit) {
            Write-Fail "$display - at capacity ($current/$limit)"
            if ($AutoFix) {
                Write-Fix "AI Search quota increase is not available via CLI"
                Write-Info "Submit a support request in the Azure portal: https://aka.ms/azuresupport"
                $script:manualFixItems.Add("[6/10] AI Search SKU '$SearchSku' at capacity ($current/$limit) in $Location - request quota increase via Azure support")
            } else {
                Write-Info "Try a different region or request a quota increase"
            }
        } else {
            Write-Pass "$display - $current/$limit used (capacity available)"
        }
    }
    Write-Info "All SKUs in $($Location):"
    foreach ($sku in $searchUsage) {
        Write-Info "  $($sku.name.localizedValue): $($sku.currentValue)/$($sku.limit)"
    }
}

# --- 6b: Region infrastructure capacity probe ---
# ARM validate and what-if do NOT catch InsufficientResourcesAvailable.
# The only reliable detection is attempting to create a Search service,
# which fails fast (~3-4 s) if the region has no capacity (no resource is
# created), or succeeds synchronously via --no-wait if capacity exists.
#
# Guard: if a ReadOnly or CanNotDelete lock exists at the subscription level we
# cannot safely create/cleanup probe resources, so we skip the probe entirely.
if ($script:policyBlocksDeployment) {
    Write-Warn "Skipping capacity probe - Azure Policy blocks deployment (detected in step 4)"
    Write-Info "Resolve policy issues before probing region capacity"
} elseif ($script:hasReadOnlyLock) {
    Write-Warn "Skipping capacity probe - subscription has a ReadOnly lock (detected in step 2)"
} else {
    Write-Info "Checking for subscription-level delete locks..."
    $subLocks = Invoke-AzCli "lock list --query `"[?level=='CanNotDelete']`""
    if ($subLocks -and @($subLocks).Count -gt 0) {
        $lockNames = ($subLocks | ForEach-Object { $_.name }) -join ', '
        Write-Warn "Subscription has CanNotDelete lock(s): $lockNames"
        Write-Warn "Skipping capacity probe - cannot guarantee cleanup of temporary resources"
        Write-Info "To run the probe, temporarily remove the lock or verify capacity manually:"
        Write-Info "  az search service create --name test --resource-group <rg> --sku $SearchSku --location $Location --no-wait"
    } else {
        Write-Info "Probing region infrastructure capacity for $SearchSku Search..."

        $probeId    = [guid]::NewGuid().ToString().Substring(0, 8)
        $probeRg    = "preflight-probe-$probeId"
        $probeSvc   = "pf-probe-$probeId"
        $probeClean = $true

        try {
            $null = az group create --name $probeRg --location $Location -o none 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Warn "Could not create temp resource group for capacity probe - skipping region check"
                $probeClean = $false
            } else {
                $probeOutput = az search service create --name $probeSvc --resource-group $probeRg --sku $SearchSku --location $Location --no-wait 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    if ($probeOutput -match 'InsufficientResourcesAvailable') {
                        Write-Fail "Region '$Location' has no infrastructure capacity for new $SearchSku Search services"
                        Write-Info "The region is currently out of resources to provision new services."
                        Write-Info "Try a different region: northcentralus, southcentralus"
                        if ($AutoFix) {
                            $script:manualFixItems.Add("[6/10] Region '$Location' out of Search infrastructure capacity - choose a different region")
                        }
                    } elseif ($probeOutput -match 'RequestDisallowedByPolicy') {
                        Write-Fail "Azure Policy blocked the capacity probe for $SearchSku Search in $Location"
                        Write-Info "A policy is preventing creation of Search resources."
                        Write-Info "Resolve the policy restriction, request an exemption, or check step 4 output."
                        if ($AutoFix) {
                            $script:manualFixItems.Add("[6/10] Azure Policy blocks Search service creation in $Location - resolve policy or request exemption")
                        }
                    } else {
                        Write-Warn "Capacity probe returned an unexpected error:"
                        Write-Info ($probeOutput.Trim())
                    }
                } else {
                    Write-Pass "Region '$Location' has infrastructure capacity for $SearchSku Search"
                    # Service was created in the background - delete it immediately
                    Write-Info "Cleaning up probe service..."
                    $null = az search service delete --yes --name $probeSvc --resource-group $probeRg 2>&1
                }
            }
        } finally {
            if ($probeClean) {
                $null = az group delete --name $probeRg --yes --no-wait 2>&1
            }
        }
    }
}

# =========================================================================
# [7/10] AI Services (Foundry) - Model Availability & Quota
# =========================================================================
Write-Step "[7/10] AI Services / Foundry - Model Availability & Quota"

# --- 5a: Model availability ---
Write-Info "Checking model availability in $Location..."

$models = Invoke-AzCli "cognitiveservices model list --location $Location"
if (-not $models) {
    Write-Fail "Could not query AI model catalog for $Location"
} else {
    # text-embedding-3-large
    $embeddingModels = $models | Where-Object { $_.model.name -eq 'text-embedding-3-large' }
    if (-not $embeddingModels) {
        Write-Fail "text-embedding-3-large - not available in $Location"
        if ($AutoFix) {
            $script:manualFixItems.Add("[7/10] text-embedding-3-large not available in $Location - choose a different region")
        }
    } else {
        $embSkus = ($embeddingModels | ForEach-Object { $_.model.skus } | ForEach-Object { $_ } | Select-Object -ExpandProperty name -Unique) -join ', '
        if ($embSkus -match $EmbeddingSkuName) {
            Write-Pass "text-embedding-3-large - available with $EmbeddingSkuName SKU"
        } else {
            Write-Warn "text-embedding-3-large - available but not with $EmbeddingSkuName (found: $embSkus)"
            Write-Info "Override with -EmbeddingSkuName using one of: $embSkus"
        }
    }

    # gpt-4.1
    $gptModels = $models | Where-Object { $_.model.name -eq 'gpt-4.1' }
    if (-not $gptModels) {
        Write-Fail "gpt-4.1 - not available in $Location"
        if ($AutoFix) {
            $script:manualFixItems.Add("[7/10] gpt-4.1 not available in $Location - choose a different region")
        }
    } else {
        $gptSkus = ($gptModels | ForEach-Object { $_.model.skus } | ForEach-Object { $_ } | Select-Object -ExpandProperty name -Unique) -join ', '
        if ($gptSkus -match $GptSkuName) {
            Write-Pass "gpt-4.1 - available with $GptSkuName SKU"
        } else {
            Write-Warn "gpt-4.1 - available but not with $GptSkuName (found: $gptSkus)"
            Write-Info "Override with -GptSkuName using one of: $gptSkus"
        }
    }
}

# --- 5b: Quota ---
Write-Info "Checking AI Services quota in $Location..."

$csQuota = Invoke-AzCli "cognitiveservices usage list --location $Location"
if (-not $csQuota) {
    Write-Warn "Could not retrieve AI Services quota for $Location (may require existing resources or specific permissions)"
} else {
    # S0 account limit
    $s0Quota = $csQuota | Where-Object { $_.name.localizedValue -match 'S0' -and $_.name.value -match 'OpenAI' }
    if ($s0Quota) {
        $s0Current = [double]$s0Quota.currentValue
        $s0Limit   = [double]$s0Quota.limit
        if ($s0Limit -eq 0) {
            Write-Warn "AI Services S0 account limit: 0 (may not have access in $Location)"
        } elseif ($s0Current -ge $s0Limit) {
            Write-Fail "AI Services S0 account limit: $s0Current/$s0Limit (at capacity)"
            if ($AutoFix) {
                Write-Fix "AI Services S0 quota increase is not available via CLI"
                Write-Info "Submit a quota increase request: https://aka.ms/azuresupport"
                $script:manualFixItems.Add("[7/10] AI Services S0 account limit at capacity ($s0Current/$s0Limit) in $Location - request quota increase via Azure support")
            }
        } else {
            Write-Pass "AI Services S0 account limit: $s0Current/$s0Limit"
        }
    }

    # Embedding TPM quota
    $embQuota = $csQuota | Where-Object { $_.name.localizedValue -match 'embedding-3-large' -and $_.limit -gt 0 }
    if ($embQuota) {
        foreach ($eq in $embQuota) {
            $eqCurrent = [double]$eq.currentValue
            $eqLimit   = [double]$eq.limit
            Write-Pass "$($eq.name.localizedValue): $eqCurrent/$eqLimit TPM"
        }
    } else {
        Write-Warn "No text-embedding-3-large quota found (may not have deployment access)"
    }

    # GPT-4.1 TPM quota
    $gptQuota = $csQuota | Where-Object { $_.name.localizedValue -match '4\.1' -and $_.name.localizedValue -match $GptSkuName -and $_.limit -gt 0 -and $_.name.localizedValue -notmatch 'FineTune|Batch|mini|nano' }
    if ($gptQuota) {
        foreach ($gq in $gptQuota) {
            $gqCurrent = [double]$gq.currentValue
            $gqLimit   = [double]$gq.limit
            Write-Pass "$($gq.name.localizedValue): $gqCurrent/$gqLimit TPM"
        }
    } else {
        Write-Warn "No gpt-4.1 $GptSkuName quota found (may not have deployment access in $Location)"
    }
}

# =========================================================================
# [8/10] Function App Hosting Plan
# =========================================================================
Write-Step "[8/10] Function App Hosting ($HostingPlanSku)"

if ($HostingPlanSku -eq 'FC1') {
    $fc1Json = Invoke-AzCli "functionapp list-flexconsumption-locations" -RawOutput
    if (-not $fc1Json) {
        Write-Warn "Could not query Flex Consumption regions (CLI may not support this command)"
        Write-Info "Fallback: use -HostingPlanSku Y1 for standard Consumption plan"
    } else {
        if ($fc1Json -match $Location) {
            Write-Pass "Flex Consumption (FC1) is available in $Location"
        } else {
            Write-Fail "Flex Consumption (FC1) is NOT available in $Location"
            Write-Info "Use -HostingPlanSku Y1 as fallback, or try a different region"
            if ($AutoFix) {
                $script:manualFixItems.Add("[8/10] Flex Consumption (FC1) not available in $Location - use -HostingPlanSku Y1 or choose a different region")
            }
        }
    }
} elseif ($HostingPlanSku -eq 'Y1') {
    Write-Pass "Consumption plan (Y1) - generally available in all regions"
} elseif ($HostingPlanSku -eq 'EP1') {
    Write-Pass "Elastic Premium (EP1) - generally available (verify in portal if unsure)"
} else {
    Write-Warn "Unknown hosting plan SKU: $HostingPlanSku"
}

# =========================================================================
# [9/10] Cosmos DB (NoSQL Serverless)
# =========================================================================
Write-Step "[9/10] Cosmos DB (NoSQL Serverless)"

$cosmosLoc = Invoke-AzCli "cosmosdb locations show --location $Location"
if (-not $cosmosLoc) {
    Write-Fail "Could not query Cosmos DB availability for $Location"
} else {
    $status    = $cosmosLoc.properties.status
    $regularOk = $cosmosLoc.properties.isSubscriptionRegionAccessAllowedForRegular

    if ($status -eq 'Online' -and $regularOk -eq $true) {
        Write-Pass "Cosmos DB available in $Location (Status: $status)"
    } elseif ($status -eq 'Online') {
        Write-Warn "Cosmos DB region is Online but subscription access may be restricted"
        Write-Info "isSubscriptionRegionAccessAllowedForRegular: $regularOk"
    } else {
        Write-Fail "Cosmos DB region status: $status"
    }
}

$cosmosAccounts = Invoke-AzCli "cosmosdb list --query ""[].{name:name, location:location, kind:kind, serverless:capabilities[?name=='EnableServerless'].name | [0]}"""
if ($cosmosAccounts) {
    $serverlessAccounts = $cosmosAccounts | Where-Object { $_.serverless -eq 'EnableServerless' }
    if ($serverlessAccounts) {
        $count = @($serverlessAccounts).Count
        Write-Info "Existing serverless Cosmos DB accounts in subscription: $count"
        foreach ($sa in $serverlessAccounts) {
            Write-Info "  $($sa.name) ($($sa.location))"
        }
    }
} else {
    Write-Info "No existing Cosmos DB accounts found (or could not query)"
}

# =========================================================================
# [10/10] Storage Account
# =========================================================================
Write-Step "[10/10] Storage Account"

Write-Pass "Storage provider check included in step 5"
Write-Info "Storage accounts use auto-generated names (st<project><suffix>) - name conflicts are unlikely"

} # end if (-not $script:policyBlocksRegion)

# =========================================================================
# SUMMARY
# =========================================================================
Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  Pre-Flight Summary for $Location" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""

$totalChecks = $script:passCount + $script:warnCount + $script:failCount
Write-Host "  Total checks : $totalChecks" -ForegroundColor White
Write-Host "  Passed       : $script:passCount" -ForegroundColor Green
if ($script:warnCount -gt 0) {
    Write-Host "  Warnings     : $script:warnCount" -ForegroundColor Yellow
} else {
    Write-Host "  Warnings     : 0" -ForegroundColor White
}
if ($script:failCount -gt 0) {
    Write-Host "  Failed       : $script:failCount" -ForegroundColor Red
} else {
    Write-Host "  Failed       : 0" -ForegroundColor White
}
if ($AutoFix -and $script:fixCount -gt 0) {
    Write-Host "  Auto-fixed   : $script:fixCount" -ForegroundColor Magenta
}
Write-Host ""

if ($script:failCount -gt 0) {
    Write-Host "  Result: NOT READY - resolve FAIL items before deploying" -ForegroundColor Red
} elseif ($script:warnCount -gt 0) {
    Write-Host "  Result: READY WITH WARNINGS - review WARN items" -ForegroundColor Yellow
} else {
    Write-Host "  Result: READY TO DEPLOY" -ForegroundColor Green
}

# List accumulated failures
if ($script:failItems.Count -gt 0) {
    Write-Host ""
    Write-Host "  Failures ($($script:failItems.Count)):" -ForegroundColor Red
    foreach ($item in $script:failItems) {
        Write-Host "    - $item" -ForegroundColor Red
    }
}

# List accumulated warnings
if ($script:warnItems.Count -gt 0) {
    Write-Host ""
    Write-Host "  Warnings ($($script:warnItems.Count)):" -ForegroundColor Yellow
    foreach ($item in $script:warnItems) {
        Write-Host "    - $item" -ForegroundColor Yellow
    }
}

# Show manual fix items if AutoFix was used and some items couldn't be fixed
if ($AutoFix -and $script:manualFixItems.Count -gt 0) {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Yellow
    Write-Host "  Items Requiring Manual Attention ($($script:manualFixItems.Count))" -ForegroundColor Yellow
    Write-Host "================================================================" -ForegroundColor Yellow
    Write-Host ""
    $itemNum = 0
    foreach ($item in $script:manualFixItems) {
        $itemNum++
        Write-Host "  $itemNum. $item" -ForegroundColor Yellow
    }
    Write-Host ""
}