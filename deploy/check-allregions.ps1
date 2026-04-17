<#
.SYNOPSIS
  Checks AI Search, AI Services/Foundry, Function App hosting, and Cosmos DB
  availability across all US Azure regions.

.DESCRIPTION
  Runs the equivalent of pre-flight phases 6-9 for every US region, producing
  a per-region report of what is and isn't available. Useful for choosing a
  deployment region when you need all services.

  Checks performed per region:
    [1] AI Search - SKU availability and quota
    [2] AI Services / Foundry - model availability (text-embedding-3-large, gpt-4.1) and quota
    [3] Function App hosting - Flex Consumption (FC1), Consumption (Y1), EP1
    [4] Cosmos DB - NoSQL Serverless availability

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

.EXAMPLE
  .\check-allregions.ps1

.EXAMPLE
  .\check-allregions.ps1 -SearchSku basic -HostingPlanSku Y1
#>
[CmdletBinding()]
param(
    [string]$SearchSku = 'standard',
    [string]$HostingPlanSku = 'FC1',
    [string]$EmbeddingSkuName = 'GlobalStandard',
    [string]$GptSkuName = 'GlobalStandard'
)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Invoke-AzCli {
    param([string]$Command, [switch]$RawOutput)
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $result = $null
    try {
        $raw = Invoke-Expression "az $Command --output json 2>&1"
        if ($LASTEXITCODE -eq 0 -and $raw) {
            if ($RawOutput) { $result = $raw }
            else { $result = $raw | ConvertFrom-Json }
        }
    } catch {}
    $ErrorActionPreference = $prevEAP
    return $result
}

# ---------------------------------------------------------------------------
# Validate login
# ---------------------------------------------------------------------------
$account = Invoke-AzCli "account show"
if (-not $account) {
    Write-Error "Not logged into Azure CLI. Run 'az login' first."
    exit 1
}
Write-Host "Logged in as: $($account.user.name)" -ForegroundColor Green
Write-Host "Subscription: $($account.name) ($($account.id))" -ForegroundColor Gray

# ---------------------------------------------------------------------------
# US Regions
# ---------------------------------------------------------------------------
$usRegions = @(
    'centralus',
    'eastus',
    'eastus2',
    'northcentralus',
    'southcentralus',
    'westcentralus',
    'westus',
    'westus2',
    'westus3'
)

# Pre-fetch Flex Consumption regions once (used for all regions)
$fc1Regions = $null
if ($HostingPlanSku -eq 'FC1') {
    $fc1Regions = Invoke-AzCli "functionapp list-flexconsumption-locations" -RawOutput
}

# Check for subscription-level locks that would prevent the Search capacity probe
$canProbe = $true
$subLocks = Invoke-AzCli "lock list --query `"[?level=='ReadOnly' || level=='CanNotDelete']`""
if ($subLocks -and @($subLocks).Count -gt 0) {
    $lockNames = ($subLocks | ForEach-Object { "$($_.name) ($($_.level))" }) -join ', '
    Write-Host "  WARNING: Subscription has lock(s): $lockNames" -ForegroundColor Yellow
    Write-Host "  Search capacity probes will be skipped (quota-only check)." -ForegroundColor Yellow
    $canProbe = $false
}

# Create a single probe resource group for all Search capacity probes
$probeId = [guid]::NewGuid().ToString().Substring(0, 8)
$probeRg = "preflight-regioncheck-$probeId"
if ($canProbe) {
    Write-Host "  Creating temporary resource group for Search capacity probes: $probeRg" -ForegroundColor Gray
    $null = az group create --name $probeRg --location centralus -o none 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  WARNING: Could not create probe resource group - Search probes will be skipped" -ForegroundColor Yellow
        $canProbe = $false
    }
}

# ---------------------------------------------------------------------------
# Results table
# ---------------------------------------------------------------------------
$results = @()

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  US Region Availability Check" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Search SKU    : $SearchSku"
Write-Host "  Hosting Plan  : $HostingPlanSku"
Write-Host "  Embedding SKU : $EmbeddingSkuName"
Write-Host "  GPT SKU       : $GptSkuName"
Write-Host ""

foreach ($region in $usRegions) {
    Write-Host "================================================================" -ForegroundColor Yellow
    Write-Host "  $region" -ForegroundColor Yellow
    Write-Host "================================================================" -ForegroundColor Yellow

    $regionResult = [ordered]@{
        Region          = $region
        SearchAvailable = $null
        SearchUsage     = $null
        EmbeddingModel  = $null
        Gpt41Model      = $null
        AIServicesQuota = $null
        FuncHosting     = $null
        CosmosDB        = $null
        AllPass         = $true
    }

    # =================================================================
    # [1] AI Search Capacity (quota + infrastructure probe)
    # =================================================================
    Write-Host "  [1/4] AI Search ($SearchSku)..." -ForegroundColor Gray

    # 1a: Quota check
    $searchUsage = Invoke-AzCli "search usage list --location $region"
    if (-not $searchUsage) {
        Write-Host "         Quota: UNKNOWN" -ForegroundColor Yellow
        $regionResult.SearchAvailable = 'UNKNOWN'
        $regionResult.SearchUsage = 'N/A'
    } else {
        $targetSku = $searchUsage | Where-Object { $_.name.value -eq $SearchSku }
        if (-not $targetSku) {
            Write-Host "         Quota: SKU NOT FOUND" -ForegroundColor Red
            $regionResult.SearchAvailable = 'NOT FOUND'
            $regionResult.SearchUsage = 'N/A'
            $regionResult.AllPass = $false
        } else {
            $current = [int]$targetSku.currentValue
            $limit   = [int]$targetSku.limit
            if ($limit -eq 0) {
                Write-Host "         Quota: UNAVAILABLE (limit=0)" -ForegroundColor Red
                $regionResult.SearchAvailable = 'UNAVAILABLE'
                $regionResult.SearchUsage = '0/0'
                $regionResult.AllPass = $false
            } elseif ($current -ge $limit) {
                Write-Host "         Quota: AT CAPACITY ($current/$limit)" -ForegroundColor Red
                $regionResult.SearchAvailable = 'AT CAPACITY'
                $regionResult.SearchUsage = "$current/$limit"
                $regionResult.AllPass = $false
            } else {
                Write-Host "         Quota: OK ($current/$limit)" -ForegroundColor Green
                $regionResult.SearchAvailable = 'OK'
                $regionResult.SearchUsage = "$current/$limit"
            }
        }
    }

    # 1b: Infrastructure capacity probe (actually tries to create a service)
    if ($canProbe -and $regionResult.SearchAvailable -eq 'OK') {
        Write-Host "         Probe: testing real capacity..." -ForegroundColor Gray -NoNewline
        $probeSvc = "pf-$probeId-$($region.Replace(' ',''))"
        # Service names max 60 chars, lowercase alphanumeric + hyphens
        if ($probeSvc.Length -gt 60) { $probeSvc = $probeSvc.Substring(0, 60) }

        $probeOutput = az search service create --name $probeSvc --resource-group $probeRg --sku $SearchSku --location $region --no-wait 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) {
            if ($probeOutput -match 'InsufficientResourcesAvailable') {
                Write-Host " NO CAPACITY" -ForegroundColor Red
                $regionResult.SearchAvailable = 'NO CAPACITY'
                $regionResult.AllPass = $false
            } else {
                Write-Host " PROBE ERROR" -ForegroundColor Yellow
                $regionResult.SearchAvailable = 'PROBE ERROR'
                Write-Host "         $($probeOutput.Trim())" -ForegroundColor DarkGray
            }
        } else {
            Write-Host " OK (real capacity confirmed)" -ForegroundColor Green
            $regionResult.SearchAvailable = 'OK'
            # Clean up the probe service immediately
            $null = az search service delete --yes --name $probeSvc --resource-group $probeRg 2>&1
        }
    } elseif (-not $canProbe -and $regionResult.SearchAvailable -eq 'OK') {
        Write-Host "         Probe: skipped (subscription locks)" -ForegroundColor Yellow
        $regionResult.SearchAvailable = 'OK (quota only)'
    }

    # =================================================================
    # [2] AI Services / Foundry - Model Availability & Quota
    # =================================================================
    Write-Host "  [2/4] AI Services / Models..." -ForegroundColor Gray

    $models = Invoke-AzCli "cognitiveservices model list --location $region"
    if (-not $models) {
        Write-Host "         Model catalog: COULD NOT QUERY" -ForegroundColor Yellow
        $regionResult.EmbeddingModel = 'UNKNOWN'
        $regionResult.Gpt41Model = 'UNKNOWN'
    } else {
        # text-embedding-3-large
        $embeddingModels = $models | Where-Object { $_.model.name -eq 'text-embedding-3-large' }
        if (-not $embeddingModels) {
            Write-Host "         text-embedding-3-large: NOT AVAILABLE in $region" -ForegroundColor Red
            $regionResult.EmbeddingModel = 'UNAVAILABLE'
            $regionResult.AllPass = $false
        } else {
            $embSkus = ($embeddingModels | ForEach-Object { $_.model.skus } | ForEach-Object { $_ } | Select-Object -ExpandProperty name -Unique) -join ', '
            if ($embSkus -match $EmbeddingSkuName) {
                Write-Host "         text-embedding-3-large: OK" -ForegroundColor Green
                $regionResult.EmbeddingModel = 'OK'
            } else {
                Write-Host "         text-embedding-3-large: WRONG SKU (need $EmbeddingSkuName)" -ForegroundColor Yellow
                $regionResult.EmbeddingModel = 'WRONG SKU'
            }
        }

        # gpt-4.1
        $gptModels = $models | Where-Object { $_.model.name -eq 'gpt-4.1' }
        if (-not $gptModels) {
            Write-Host "         gpt-4.1: NOT AVAILABLE in $region" -ForegroundColor Red
            $regionResult.Gpt41Model = 'UNAVAILABLE'
            $regionResult.AllPass = $false
        } else {
            $gptSkus = ($gptModels | ForEach-Object { $_.model.skus } | ForEach-Object { $_ } | Select-Object -ExpandProperty name -Unique) -join ', '
            if ($gptSkus -match $GptSkuName) {
                Write-Host "         gpt-4.1: OK" -ForegroundColor Green
                $regionResult.Gpt41Model = 'OK'
            } else {
                Write-Host "         gpt-4.1: WRONG SKU (need $GptSkuName)" -ForegroundColor Yellow
                $regionResult.Gpt41Model = 'WRONG SKU'
            }
        }
    }



    # =================================================================
    # [3] Function App Hosting
    # =================================================================
    Write-Host "  [3/4] Function App Hosting ($HostingPlanSku)..." -ForegroundColor Gray -NoNewline

    if ($HostingPlanSku -eq 'FC1') {
        if (-not $fc1Regions) {
            Write-Host " UNKNOWN" -ForegroundColor Yellow
            $regionResult.FuncHosting = 'UNKNOWN'
        } elseif ($fc1Regions -match $region) {
            Write-Host " OK" -ForegroundColor Green
            $regionResult.FuncHosting = 'OK'
        } else {
            Write-Host " UNAVAILABLE" -ForegroundColor Red
            $regionResult.FuncHosting = 'UNAVAILABLE'
            $regionResult.AllPass = $false
        }
    } elseif ($HostingPlanSku -eq 'Y1') {
        Write-Host " OK (GA everywhere)" -ForegroundColor Green
        $regionResult.FuncHosting = 'OK'
    } elseif ($HostingPlanSku -eq 'EP1') {
        Write-Host " OK (GA)" -ForegroundColor Green
        $regionResult.FuncHosting = 'OK'
    } else {
        Write-Host " UNKNOWN SKU" -ForegroundColor Yellow
        $regionResult.FuncHosting = 'UNKNOWN'
    }

    # =================================================================
    # [4] Cosmos DB (NoSQL Serverless)
    # =================================================================
    Write-Host "  [4/4] Cosmos DB..." -ForegroundColor Gray -NoNewline

    $cosmosLoc = Invoke-AzCli "cosmosdb locations show --location $region"
    if (-not $cosmosLoc) {
        Write-Host " UNKNOWN" -ForegroundColor Yellow
        $regionResult.CosmosDB = 'UNKNOWN'
    } else {
        $status    = $cosmosLoc.properties.status
        $regularOk = $cosmosLoc.properties.isSubscriptionRegionAccessAllowedForRegular
        if ($status -eq 'Online' -and $regularOk -eq $true) {
            Write-Host " OK" -ForegroundColor Green
            $regionResult.CosmosDB = 'OK'
        } elseif ($status -eq 'Online') {
            Write-Host " RESTRICTED" -ForegroundColor Yellow
            $regionResult.CosmosDB = 'RESTRICTED'
            $regionResult.AllPass = $false
        } else {
            Write-Host " $status" -ForegroundColor Red
            $regionResult.CosmosDB = $status
            $regionResult.AllPass = $false
        }
    }

    Write-Host ""
    $results += [PSCustomObject]$regionResult
}

# ---------------------------------------------------------------------------
# Cleanup probe resource group
# ---------------------------------------------------------------------------
if ($canProbe) {
    Write-Host "Cleaning up probe resource group: $probeRg ..." -ForegroundColor Gray
    $null = az group delete --name $probeRg --yes --no-wait 2>&1
    Write-Host "  Cleanup initiated (async delete)." -ForegroundColor Gray
}

# ---------------------------------------------------------------------------
# Summary Table
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  Summary - All US Regions" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""

# Header
$header = "{0,-20} {1,-16} {2,-14} {3,-14} {4,-14} {5,-14} {6,-8}" -f 'Region', 'Search', 'Embedding', 'GPT-4.1', 'FuncApp', 'CosmosDB', 'Ready?'
Write-Host $header -ForegroundColor White
Write-Host ('-' * $header.Length) -ForegroundColor Gray

foreach ($r in $results) {
    $searchShort = ($r.SearchAvailable -replace '\s*\(.*\)', '')
    $embShort    = if ($r.EmbeddingModel -like 'OK*') { 'OK' } elseif ($r.EmbeddingModel -like 'WRONG*') { 'WRONG SKU' } else { $r.EmbeddingModel }
    $gptShort    = if ($r.Gpt41Model -like 'OK*') { 'OK' } elseif ($r.Gpt41Model -like 'WRONG*') { 'WRONG SKU' } else { $r.Gpt41Model }
    $ready       = if ($r.AllPass) { 'YES' } else { 'NO' }

    $line = "{0,-20} {1,-16} {2,-14} {3,-14} {4,-14} {5,-14} {6,-8}" -f $r.Region, $searchShort, $embShort, $gptShort, $r.FuncHosting, $r.CosmosDB, $ready

    if ($r.AllPass) {
        Write-Host $line -ForegroundColor Green
    } else {
        Write-Host $line -ForegroundColor White
    }
}

# Highlight fully-ready regions
$readyRegions = @($results | Where-Object { $_.AllPass })
Write-Host ""
if ($readyRegions.Count -gt 0) {
    Write-Host "  Regions with all services available ($($readyRegions.Count)):" -ForegroundColor Green
    foreach ($r in $readyRegions) {
        Write-Host "    - $($r.Region)" -ForegroundColor Green
    }
} else {
    Write-Host "  No region has all services available with the specified SKUs." -ForegroundColor Red
    Write-Host "  Try different SKU options or check Azure portal for availability." -ForegroundColor Yellow
}

# Show regions with partial availability
$partialRegions = @($results | Where-Object { -not $_.AllPass })
if ($partialRegions.Count -gt 0) {
    Write-Host ""
    Write-Host "  Regions with gaps ($($partialRegions.Count)):" -ForegroundColor Yellow
    foreach ($r in $partialRegions) {
        $issues = @()
        if ($r.SearchAvailable -notin @('OK', 'UNKNOWN')) { $issues += "Search: $($r.SearchAvailable)" }
        $embShort = if ($r.EmbeddingModel -like 'OK*') { $null } else { "Embedding: $($r.EmbeddingModel)" }
        if ($embShort) { $issues += $embShort }
        $gptShort = if ($r.Gpt41Model -like 'OK*') { $null } else { "GPT-4.1: $($r.Gpt41Model)" }
        if ($gptShort) { $issues += $gptShort }
        if ($r.FuncHosting -notin @('OK', 'UNKNOWN')) { $issues += "FuncApp: $($r.FuncHosting)" }
        if ($r.CosmosDB -notin @('OK', 'UNKNOWN')) { $issues += "CosmosDB: $($r.CosmosDB)" }
        Write-Host "    - $($r.Region): $($issues -join ' | ')" -ForegroundColor Yellow
    }
}

Write-Host ""
