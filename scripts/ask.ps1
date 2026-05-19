<#
.SYNOPSIS
  Ask a question against the deployed AgenticRetrieval search endpoint.

.PARAMETER Question
  The question to ask.

.PARAMETER ResourceGroup
  Resource group containing the deployment.

.PARAMETER Suffix
  Four-character suffix of the function app (e.g. kwv0). If omitted and
  multiple apps exist, you will be prompted to choose.

.EXAMPLE
  .\ask.ps1 -ResourceGroup myRG "What cloud services does CMS offer?"

.EXAMPLE
  .\ask.ps1 -ResourceGroup myRG -Suffix kwv0 "What is CMS CACHE?"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory, Position = 0)]
    [string]$Question,

    [string]$Suffix
)

# ---- Pre-flight ----

# Ensure TLS 1.2 — PowerShell 5.1 defaults to TLS 1.0 which Azure rejects.
if ([Net.ServicePointManager]::SecurityProtocol -notmatch 'Tls12') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

# Check that the Az module is loaded/available
if (-not (Get-Module -ListAvailable -Name Az.Accounts)) {
    Write-Error "Az PowerShell module is not installed. Run: Install-Module Az -Scope CurrentUser"
    exit 1
}
if (-not (Get-Module -ListAvailable -Name Az.Websites)) {
    Write-Error "Az.Websites module is not installed. Run: Install-Module Az.Websites -Scope CurrentUser"
    exit 1
}

# Verify Azure login
$ctx = Get-AzContext -WarningAction SilentlyContinue -ErrorAction SilentlyContinue
if (-not $ctx -or -not $ctx.Account) {
    Write-Error "Not logged into Azure. Run Connect-AzAccount first. This is required to retrieve the function key from the deployed function app, which is protected by Azure RBAC. If you have multiple accounts, ensure the correct one is selected with Set-AzContext."
    exit 1
}
if (-not $ctx.Subscription) {
    Write-Error "No subscription selected. Run Set-AzContext -SubscriptionName '<name>' first."
    exit 1
}
Write-Host "  User         : $($ctx.Account.Id)" -ForegroundColor Gray
Write-Host "  Tenant       : $($ctx.Tenant.Id)" -ForegroundColor Gray
Write-Host "  Subscription : $($ctx.Subscription.Name) ($($ctx.Subscription.Id))" -ForegroundColor Gray
Write-Host ""

# ---- Find the function app ----

# Wrap in @() so .Count works reliably in PowerShell 5.1 (single-item results
# are returned as a scalar, not a one-element array).
Write-Host "Getting function app key..." -ForegroundColor DarkGray
try {
    $allApps = @(
        Get-AzWebApp -ResourceGroupName $ResourceGroup -ErrorAction Stop -WarningAction SilentlyContinue |
            Where-Object { $_.Kind -match 'functionapp' -and $_.Name -like 'func-webcrawler-*' } |
            Select-Object -ExpandProperty Name |
            Sort-Object
    )
} catch {
    $msg = $_.Exception.Message
    if ($msg -match 'could not be found|ResourceGroupNotFound|NotFound') {
        Write-Host ""
        Write-Error "Resource group '$ResourceGroup' was not found in subscription '$($ctx.Subscription.Name)'."
        Write-Host ""
        Write-Host "Check that:" -ForegroundColor Yellow
        Write-Host "  - The resource group name is spelled correctly." -ForegroundColor Yellow
        Write-Host "  - You are connected to the correct subscription (Set-AzContext -SubscriptionName '<name>')." -ForegroundColor Yellow
    } elseif ($msg -match 'AuthorizationFailed|does not have authorization|Forbidden') {
        Write-Host ""
        Write-Error "You do not have permission to access resource group '$ResourceGroup'."
        Write-Host ""
        Write-Host "You need at least the 'Reader' role on the resource group." -ForegroundColor Yellow
        Write-Host "  Current account: $($ctx.Account.Id)" -ForegroundColor Gray
        Write-Host "  Subscription   : $($ctx.Subscription.Name)" -ForegroundColor Gray
    } else {
        Write-Host ""
        Write-Error "Failed to list apps in resource group '$ResourceGroup': $msg"
    }
    exit 1
}

if (-not $allApps) {
    Write-Error "No func-webcrawler-* function app found in resource group '$ResourceGroup'."
    Write-Host ""
    Write-Host "Check that:" -ForegroundColor Yellow
    Write-Host "  - The deployment completed successfully (azd up)." -ForegroundColor Yellow
    Write-Host "  - You are targeting the correct resource group." -ForegroundColor Yellow
    exit 1
}

if ($Suffix) {
    # Use the specified suffix
    $app = $allApps | Where-Object { $_ -like "*-$Suffix" } | Select-Object -First 1
    if (-not $app) {
        Write-Error "No function app matching suffix '$Suffix' in resource group '$ResourceGroup'. Available: $($allApps -join ', ')"
        exit 1
    }
} elseif ($allApps.Count -eq 1) {
    $app = $allApps[0]
} else {
    Write-Host "Multiple function apps found:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $allApps.Count; $i++) {
        Write-Host "  [$($i + 1)] $($allApps[$i])" -ForegroundColor Cyan
    }
    $choice = Read-Host "Select (1-$($allApps.Count))"
    $idx = 0
    if (-not [int]::TryParse($choice, [ref]$idx)) {
        Write-Error "Invalid selection — enter a number."
        exit 1
    }
    $idx = $idx - 1
    if ($idx -lt 0 -or $idx -ge $allApps.Count) {
        Write-Error "Selection out of range."
        exit 1
    }
    $app = $allApps[$idx]
}

# Get the function key via ARM REST API
$sub = $ctx.Subscription.Id
$keysResp = Invoke-AzRestMethod -Path "/subscriptions/$sub/resourceGroups/$ResourceGroup/providers/Microsoft.Web/sites/$app/host/default/listkeys?api-version=2024-04-01" -Method POST
if (-not $keysResp -or $keysResp.StatusCode -ne 200) {
    $sc = if ($keysResp) { $keysResp.StatusCode } else { 'no response' }
    Write-Host ""
    Write-Error "Failed to retrieve function keys for '$app' (HTTP $sc)."
    Write-Host ""
    Write-Host "Possible causes:" -ForegroundColor Yellow
    if ($sc -eq 403) {
        Write-Host "  - Your account lacks RBAC permissions on the Function App." -ForegroundColor Yellow
        Write-Host "    Required: 'Contributor', 'Website Contributor', or 'Owner' role" -ForegroundColor Yellow
        Write-Host "    on the resource group or Function App resource." -ForegroundColor Yellow
        Write-Host "    Fix: az role assignment create --assignee $($ctx.Account.Id) --role Contributor --scope /subscriptions/$sub/resourceGroups/$ResourceGroup" -ForegroundColor Gray
    } elseif ($sc -eq 404) {
        Write-Host "  - The Function App '$app' was not found. It may have been deleted." -ForegroundColor Yellow
    } elseif ($sc -eq 401) {
        Write-Host "  - Your Azure token may have expired. Run Connect-AzAccount to re-authenticate." -ForegroundColor Yellow
    } else {
        Write-Host "  - RBAC: your account needs Contributor/Owner on the resource group or Function App." -ForegroundColor Yellow
        Write-Host "  - The Function App may be stopped, deleted, or in a failed state." -ForegroundColor Yellow
        Write-Host "  - A resource lock (ReadOnly) on the resource group can block key retrieval." -ForegroundColor Yellow
        Write-Host "  - Network restrictions (IP allowlists, private endpoints) may block ARM calls." -ForegroundColor Yellow
    }
    if ($keysResp -and $keysResp.Content) {
        try {
            $errBody = $keysResp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($errBody.error.message) {
                Write-Host ""
                Write-Host "  Azure error: $($errBody.error.message)" -ForegroundColor Red
            }
        } catch {}
    }
    exit 1
}
$fk = ($keysResp.Content | ConvertFrom-Json).functionKeys.default

if (-not $fk) {
    Write-Host ""
    Write-Error "The 'default' function key was not found on '$app'."
    Write-Host ""
    Write-Host "Possible causes:" -ForegroundColor Yellow
    Write-Host "  - The Function App has no functions loaded (Python worker may have crashed)." -ForegroundColor Yellow
    Write-Host "  - The app was just deployed and keys haven't propagated yet. Wait 30s and retry." -ForegroundColor Yellow
    Write-Host "  - The function key was manually deleted. Restart the app: Restart-AzFunctionApp -Name $app -ResourceGroupName $ResourceGroup" -ForegroundColor Gray
    exit 1
}

# Call the search endpoint
# Use UTF-8 byte array for the body to avoid encoding issues in PowerShell 5.1
# (Invoke-RestMethod uses the system default encoding otherwise).
$uri      = "https://$app.azurewebsites.net/api/search?code=$fk"
$bodyJson = @{ question = $Question } | ConvertTo-Json -Depth 5
$bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)

Write-Host "Asking $app..." -ForegroundColor Gray
$r = Invoke-RestMethod -Uri $uri -Method POST -ContentType 'application/json; charset=utf-8' -Body $bodyBytes -TimeoutSec 120

Write-Host ""
Write-Host $r.answer
Write-Host ""

if ($r.references) {
    Write-Host "References:" -ForegroundColor DarkGray
    foreach ($ref in $r.references) {
        $url = $ref.source_data.source_url
        if ($url) { Write-Host "  [$($ref.id)] $url" -ForegroundColor DarkGray }
    }
}
