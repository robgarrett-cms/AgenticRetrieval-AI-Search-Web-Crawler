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

.PARAMETER SearchReplicaCount
  AI Search replica count. Default: 2 (minimum for query HA / read SLA). Increase for higher QPS.

.PARAMETER SearchPartitionCount
  AI Search partition count. Default: 1. Increase only when index storage approaches the per-partition limit (Standard SKU = 25 GB/partition).

.PARAMETER OpenAiSku
  Azure OpenAI SKU. Default: S0.

.PARAMETER EmbeddingCapacity
  Embedding model TPM in thousands. Default: 200 (200K TPM).

.PARAMETER GptCapacity
  GPT model TPM in thousands. Default: 200 (200K TPM).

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
    [int]$SearchReplicaCount = 2,
    [int]$SearchPartitionCount = 1,
    [string]$OpenAiSku = 'S0',
    [int]$EmbeddingCapacity = 200,
    [int]$GptCapacity = 200,
    [string]$HostingPlanSku = 'FC1',
    [string]$EmbeddingSkuName = 'GlobalStandard',
    [string]$GptSkuName = 'GlobalStandard',
    [string]$Suffix = '',
    [switch]$WhatIf
)
# NOTE: We deliberately use 'Continue' (not 'Stop') for ErrorActionPreference.
# Windows PowerShell 5.1 wraps ANY stderr output from native commands as a RemoteException
# and terminates when EAP=Stop -- even for harmless warnings like az CLI's 32-bit-Python
# UserWarning. Critical az calls in this script explicitly check $LASTEXITCODE and throw
# on real failures, so we don't need EAP=Stop to catch native command errors.
$ErrorActionPreference = 'Continue'
# PowerShell 7.4+ equivalent: don't auto-terminate on native command non-zero exits either;
# we rely on explicit $LASTEXITCODE checks.
$PSNativeCommandUseErrorActionPreference = $false
$bicepFile = Join-Path $PSScriptRoot 'infra/main.bicep'

# Generate suffix if not provided
# When caller supplies -Suffix we're re-applying over existing resources, so we can
# skip most of the "wait for ARM/Function App to come online" sleeps.
$isRedeploy = -not [string]::IsNullOrEmpty($Suffix)
if (-not $Suffix) {
    $Suffix = -join ((48..57) + (97..122) | Get-Random -Count 4 | ForEach-Object { [char]$_ })
    Write-Host "  Generated suffix: $Suffix (pass -Suffix $Suffix to redeploy to same resources)" -ForegroundColor Magenta
}
if ($isRedeploy) {
    Write-Host "  Redeploy mode  : -Suffix supplied; skipping startup/warmup waits where safe" -ForegroundColor Magenta
}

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
Write-Host "  Suffix         : $Suffix"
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
            searchReplicaCount=$SearchReplicaCount `
            searchPartitionCount=$SearchPartitionCount `
            openAiSku=$OpenAiSku `
            embeddingCapacity=$EmbeddingCapacity `
            gptCapacity=$GptCapacity `
            hostingPlanSku=$HostingPlanSku `
            embeddingSkuName=$EmbeddingSkuName `
            gptSkuName=$GptSkuName `
            suffix=$Suffix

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

# Fetch subscription ID once -- reused in Steps 4 and 6.
$subId = az account show --query id --output tsv

# --- Step 1: Resource Group ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host "[1/6] Resource Group" -ForegroundColor Yellow
az group create --name $ResourceGroup --location $Location --output none
if ($LASTEXITCODE -ne 0) {
    throw "Failed to create resource group '$ResourceGroup' (az exit code $LASTEXITCODE). See error output above."
}
Write-Host "       + $ResourceGroup created ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 2: Event Grid Provider ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host "[2/6] Event Grid Provider Registration" -ForegroundColor Yellow
az provider register --namespace Microsoft.EventGrid --wait
if ($LASTEXITCODE -ne 0) {
    throw "Failed to register Microsoft.EventGrid provider (az exit code $LASTEXITCODE). See error output above."
}
Write-Host "       + Microsoft.EventGrid registered ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 3: Bicep Infrastructure (with live per-resource logging) ---
Write-Host "[3/6] Infrastructure (Bicep)" -ForegroundColor Yellow
Write-Host "       Deploying 6 modules. This may take up to 20 minutes..." -ForegroundColor Gray
Write-Host ""

$deploymentName = "main-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
$sw = [System.Diagnostics.Stopwatch]::StartNew()

# Start deployment as a background job so we can poll operations
$deployJob = Start-Job -ScriptBlock {
    param($rg, $name, $file, $loc, $proj, $sSku, $sRep, $sPar, $oSku, $eCap, $gCap, $hSku, $eSkuN, $gSkuN, $sfx)
    az deployment group create `
        --resource-group $rg `
        --name $name `
        --template-file $file `
        --parameters `
            location=$loc `
            projectName=$proj `
            searchSku=$sSku `
            searchReplicaCount=$sRep `
            searchPartitionCount=$sPar `
            openAiSku=$oSku `
            embeddingCapacity=$eCap `
            gptCapacity=$gCap `
            hostingPlanSku=$hSku `
            embeddingSkuName=$eSkuN `
            gptSkuName=$gSkuN `
            suffix=$sfx `
        --output json
} -ArgumentList $ResourceGroup, $deploymentName, $bicepFile, $Location, $ProjectName, $SearchSku, $SearchReplicaCount, $SearchPartitionCount, $OpenAiSku, $EmbeddingCapacity, $GptCapacity, $HostingPlanSku, $EmbeddingSkuName, $GptSkuName, $Suffix

# Poll deployment operations for live per-resource status
$seen = @{}
$deployRunning = $true
# Give ARM time to register the deployment. On a redeploy the deployment resource
# registers almost immediately, so we can drop this to a very short delay.
if ($isRedeploy) {
    Start-Sleep -Seconds 3
} else {
    Start-Sleep -Seconds 10
}

while ($deployRunning) {
    # Check if job finished
    if ($deployJob.State -ne 'Running') {
        $deployRunning = $false
    }

    # Poll operations (suppress errors -- deployment may not be registered yet)
    try {
        $opsJson = az deployment operation group list `
            --resource-group $ResourceGroup `
            --name $deploymentName `
            --query "[?properties.targetResource.resourceName != null].{resource:properties.targetResource.resourceName, type:properties.targetResource.resourceType, status:properties.provisioningState, duration:properties.duration}" `
            --output json 2>$null
        if ($LASTEXITCODE -eq 0 -and $opsJson) {
            $ops = $opsJson | Out-String | ConvertFrom-Json
        } else {
            $ops = $null
        }
    } catch {
        $ops = $null
    }

    if ($ops) {
        foreach ($op in $ops) {
            $key = "$($op.resource)|$($op.status)"
            if (-not $seen.ContainsKey($key)) {
                $seen[$key] = $true
                $shortType = ($op.type -split '/')[-1]
                if ($op.status -eq 'Running' -or $op.status -eq 'Accepted') {
                    Write-Host "       ... $($op.resource) [$shortType] deploying..." -ForegroundColor Gray
                } elseif ($op.status -eq 'Succeeded') {
                    $duration = if ($op.duration) { " ($($op.duration))" } else { '' }
                    Write-Host "       + $($op.resource) [$shortType]$duration" -ForegroundColor Green
                } elseif ($op.status -eq 'Failed') {
                    Write-Host "       X $($op.resource) [$shortType] FAILED" -ForegroundColor Red
                }
            }
        }
    }

    if ($deployRunning) { Start-Sleep -Seconds 8 }
}

# Collect the job output (stdout + stderr)
$rawOutput = Receive-Job -Job $deployJob -Wait -ErrorVariable deployErrors 2>&1
$jobHadError = $deployJob.State -eq 'Failed'
Remove-Job -Job $deployJob

# Check for errors -- surface detailed deployment operation errors
if (-not $rawOutput -or $jobHadError) {
    Write-Host ""
    Write-Host "=== Deployment FAILED ===" -ForegroundColor Red
    # Show any stderr from the job
    if ($deployErrors) {
        foreach ($err in $deployErrors) {
            Write-Host "  $err" -ForegroundColor Red
        }
    }
    if ($rawOutput) {
        # rawOutput may contain mixed stdout/stderr -- show it all
        foreach ($line in $rawOutput) {
            Write-Host "  $line" -ForegroundColor Red
        }
    }
    # Fetch detailed per-resource errors from the deployment operations
    Write-Host ""
    Write-Host "--- Detailed deployment errors ---" -ForegroundColor Yellow
    try {
        $failedOps = az deployment operation group list `
            --resource-group $ResourceGroup `
            --name $deploymentName `
            --query "[?properties.provisioningState=='Failed'].{resource:properties.targetResource.resourceName, type:properties.targetResource.resourceType, error:properties.statusMessage.error}" `
            --output json 2>$null | ConvertFrom-Json
        if ($failedOps) {
            foreach ($fop in $failedOps) {
                Write-Host "  Resource : $($fop.resource) [$($fop.type)]" -ForegroundColor Red
                if ($fop.error) {
                    Write-Host "  Code     : $($fop.error.code)" -ForegroundColor Red
                    Write-Host "  Message  : $($fop.error.message)" -ForegroundColor Red
                    # Some errors have nested 'details' array
                    if ($fop.error.details) {
                        foreach ($detail in $fop.error.details) {
                            Write-Host "    Detail : [$($detail.code)] $($detail.message)" -ForegroundColor Red
                        }
                    }
                }
                Write-Host ""
            }
        } else {
            Write-Host "  (No operation-level details available. The deployment may not have started.)" -ForegroundColor Gray
        }
    } catch {
        Write-Host "  (Could not fetch operation details: $_)" -ForegroundColor Gray
    }
    Write-Error "Bicep deployment failed. See detailed errors above."
    exit 1
}

$deployOutput = $rawOutput | Where-Object { $_ -is [string] } | Out-String | ConvertFrom-Json
if (-not $deployOutput -or -not $deployOutput.properties) {
    Write-Host $rawOutput -ForegroundColor Red
    Write-Error "Bicep deployment failed -- could not parse ARM output."
    exit 1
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

# Wait for Function App to be ready (new Flex Consumption apps need time to start).
# On redeploy the app already exists and is Running, so one quick probe is enough.
if ($isRedeploy) {
    Write-Host "       Redeploy: skipping Function App readiness wait (app already exists)." -ForegroundColor Gray
} else {
    Write-Host "       Waiting for Function App to be ready..." -ForegroundColor Gray
    # az functionapp show --query "state" returns null for Flex Consumption (FC1) apps.
    # Use the ARM REST API directly which reliably returns "Running".
    $siteUrl = "https://management.azure.com/subscriptions/${subId}/resourceGroups/${ResourceGroup}/providers/Microsoft.Web/sites/${funcAppName}?api-version=2024-04-01"
    $readyWait = 0
    while ($readyWait -lt 120) {
        try {
            $siteJson = az rest --method GET --url $siteUrl --output json 2>$null
            if ($siteJson) {
                $status = ($siteJson | Out-String | ConvertFrom-Json).properties.state
                if ($status -eq 'Running') {
                    Write-Host "       Function App state is Running ($($readyWait)s)." -ForegroundColor Gray
                    break
                }
            }
        } catch {}
        Start-Sleep -Seconds 10
        $readyWait += 10
        Write-Host "       Waiting... $($readyWait)/120 s" -ForegroundColor Gray
    }
}

Write-Host "       Publishing via zip deploy (remote build)..." -ForegroundColor Gray
$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..')
Push-Location $repoRoot

# Create deployment zip, respecting .funcignore exclusions
$zipPath = Join-Path $env:TEMP "funcapp-deploy-$Suffix.zip"
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

# Read .funcignore patterns
$ignorePatterns = @()
$funcIgnorePath = Join-Path $repoRoot '.funcignore'
if (Test-Path $funcIgnorePath) {
    $ignorePatterns = Get-Content $funcIgnorePath | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { $_.Trim().TrimEnd('/') }
}

# Collect files, excluding .funcignore patterns
$allFiles = Get-ChildItem -Path $repoRoot -Recurse -File
$filesToInclude = $allFiles | Where-Object {
    $relativePath = $_.FullName.Substring($repoRoot.Path.Length + 1)
    $excluded = $false
    foreach ($pattern in $ignorePatterns) {
        if ($relativePath -like "$pattern*" -or $relativePath -like "*\$pattern*" -or $_.Name -eq $pattern) {
            $excluded = $true
            break
        }
    }
    -not $excluded
}

# Build the zip preserving directory structure
Add-Type -Assembly 'System.IO.Compression.FileSystem'
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, 'Create')
foreach ($file in $filesToInclude) {
    $relativePath = $file.FullName.Substring($repoRoot.Path.Length + 1).Replace('\', '/')
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $relativePath, 'Optimal') | Out-Null
}
$zip.Dispose()
Write-Host "       Package created: $([math]::Round((Get-Item $zipPath).Length / 1KB)) KB" -ForegroundColor Gray

$publishAttempt = 0
$publishSuccess = $false
while ($publishAttempt -lt 3 -and -not $publishSuccess) {
    $publishAttempt++
    Write-Host "       Publish attempt $publishAttempt/3..." -ForegroundColor Gray
    $prevEAP2 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    az functionapp deployment source config-zip `
        --name $funcAppName `
        --resource-group $ResourceGroup `
        --src $zipPath `
        --build-remote true `
        --output none 2>&1 | ForEach-Object { Write-Host "       $_" -ForegroundColor DarkGray }
    $deployExitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEAP2
    if ($deployExitCode -eq 0) {
        $publishSuccess = $true
    } else {
        Write-Host "       Publish attempt $publishAttempt failed. Waiting 30s before retry..." -ForegroundColor Yellow
        Start-Sleep -Seconds 30
    }
}
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
Pop-Location
if (-not $publishSuccess) {
    Write-Error "Code deployment failed after 3 attempts."
    exit 1
}
Write-Host "       + Code deployed ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green

# --- Step 5: Wait for functions to be loaded + get system keys ---
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ""
Write-Host "[5/6] Waiting for Functions to Load" -ForegroundColor Yellow

# Wait for functions to appear in the function list.
# On redeploy, functions re-register quickly; use shorter ceiling/cadence.
$funcMaxWait = if ($isRedeploy) { 60 } else { 180 }
$funcInterval = if ($isRedeploy) { 5 } else { 10 }
$funcWait = 0
while ($funcWait -lt $funcMaxWait) {
    $funcList = az functionapp function list --name $funcAppName --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null
    if ($funcList) {
        $funcCount = ($funcList -split "`n" | Where-Object {$_}).Count
        if ($funcCount -gt 0) {
            Write-Host "       + $funcCount functions loaded" -ForegroundColor Green
            break
        }
    }
    Start-Sleep -Seconds $funcInterval
    $funcWait += $funcInterval
    Write-Host "       Waiting for functions to load... $($funcWait)/$($funcMaxWait) s" -ForegroundColor Gray
}

# Now get the blob extension key
$maxWait = 120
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
    Write-Host "       Waiting for blobs_extension key... $($waited)/$($maxWait) s" -ForegroundColor Gray
}
if (-not $blobKey -or $blobKey -eq 'null') {
    Write-Warning "       Could not retrieve blob extension key after ${maxWait}s."
    Write-Warning "       Event Grid subscriptions skipped. Re-run deploy.ps1 with -Suffix to retry."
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
    # Warm up the Function App with a real EG-style validation handshake.
    # Flex Consumption apps scale to zero; sending a proper SubscriptionValidation
    # payload forces the blob extension handler to initialize (unlike a plain POST
    # with '{}' which only gets a 400 from the front-end without waking the worker).
    Write-Host "       Warming up Function App (EG handshake probe)..." -ForegroundColor Gray
    $warmupEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=${blobKey}"
    $warmupBody = '[{"id":"warmup","topic":"warmup","subject":"","data":{"validationCode":"warmup-ping"},"eventType":"Microsoft.EventGrid.SubscriptionValidationEvent","eventTime":"2026-01-01T00:00:00Z","dataVersion":"2"}]'
    $warmupHeaders = @{ 'aeg-event-type' = 'SubscriptionValidation' }
    $warmupAttempts = if ($isRedeploy) { 3 } else { 12 }
    $warmupInterval = if ($isRedeploy) { 5 } else { 10 }
    $warmupReady = $false
    for ($i = 1; $i -le $warmupAttempts; $i++) {
        try {
            $resp = Invoke-WebRequest -Uri $warmupEndpoint -Method POST -Body $warmupBody `
                -ContentType 'application/json' -Headers $warmupHeaders `
                -TimeoutSec 30 -UseBasicParsing -ErrorAction Stop
            Write-Host "       Function App is warm (HTTP $($resp.StatusCode))." -ForegroundColor Gray
            $warmupReady = $true
            break
        } catch {
            $status = $null
            if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
            if ($status) {
                Write-Host "       Function App is warm (HTTP $status)." -ForegroundColor Gray
                $warmupReady = $true
                break
            }
            Write-Host "       Waiting for Function App to respond... attempt $i/$warmupAttempts" -ForegroundColor Gray
            Start-Sleep -Seconds $warmupInterval
        }
    }
    if (-not $warmupReady) {
        Write-Warning "       Function App did not respond. Subscription creation may fail."
    }

    # --- System Topic ---
    # Construct resource ID directly -- deterministic format, avoids a network round-trip.
    $storageResourceId = "/subscriptions/$subId/resourceGroups/$ResourceGroup/providers/Microsoft.Storage/storageAccounts/$storageAccountName"
    $systemTopicName = "evgt-$ProjectName"
    $subscriptionId = $subId

    Write-Host "       Creating system topic: $systemTopicName" -ForegroundColor Gray
    # Use az rest PUT for idempotent create-or-update with explicit error handling
    $topicBody = @{
        location = $Location
        properties = @{
            source = $storageResourceId
            topicType = 'Microsoft.Storage.StorageAccounts'
        }
    } | ConvertTo-Json -Depth 5 -Compress
    # Write JSON to temp file to avoid Windows PowerShell double-quote stripping on native commands.
    # Use WriteAllText (UTF-8 no BOM) -- Set-Content -Encoding utf8 adds a BOM in PS 5.1 which
    # corrupts the JSON payload.
    $topicBodyFile = [System.IO.Path]::GetTempFileName()
    [System.IO.File]::WriteAllText($topicBodyFile, $topicBody)
    $topicUrl = "https://management.azure.com/subscriptions/${subscriptionId}/resourceGroups/${ResourceGroup}/providers/Microsoft.EventGrid/systemTopics/${systemTopicName}?api-version=2024-06-01-preview"
    $topicResult = az rest --method PUT --url $topicUrl --body "@$topicBodyFile" --headers "Content-Type=application/json" --output json 2>&1
    Remove-Item $topicBodyFile -ErrorAction SilentlyContinue
    if ($LASTEXITCODE -ne 0) {
        Write-Host "       System topic creation output:" -ForegroundColor Red
        $topicResult | ForEach-Object { Write-Host "         $_" -ForegroundColor Red }
        throw "Failed to create Event Grid system topic '$systemTopicName'."
    }
    $topicJson = $topicResult | Out-String | ConvertFrom-Json -ErrorAction SilentlyContinue
    $topicState = $topicJson.properties.provisioningState
    Write-Host "       + System topic '$systemTopicName' ($topicState)" -ForegroundColor Green

    # --- Event Subscription ---
    # Use ARM REST API directly (az rest PUT) instead of 'az eventgrid' CLI.
    # The CLI does synchronous webhook validation with a short timeout that
    # consistently fails on Flex Consumption blob extension webhooks ("response
    # code Unknown"). The ARM PUT API creates the subscription and handles
    # validation asynchronously — if the first attempt fails, EG retries
    # validation for up to 10 minutes before expiring the subscription.
    Write-Host "       Creating subscription: markdown-output -> MarkdownToSearchIndex" -ForegroundColor Gray
    $mdOutputEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=${blobKey}"
    $subName = 'markdown-output-sub'
    $subBody = @{
        properties = @{
            destination = @{
                endpointType = 'WebHook'
                properties = @{
                    endpointUrl = $mdOutputEndpoint
                }
            }
            filter = @{
                includedEventTypes = @('Microsoft.Storage.BlobCreated')
                subjectBeginsWith = '/blobServices/default/containers/markdown-output/'
            }
        }
    } | ConvertTo-Json -Depth 6 -Compress
    # Write JSON to temp file to avoid Windows PowerShell double-quote stripping on native commands.
    # Use WriteAllText (UTF-8 no BOM) -- Set-Content -Encoding utf8 adds a BOM in PS 5.1 which
    # corrupts the JSON payload.
    $subBodyFile = [System.IO.Path]::GetTempFileName()
    [System.IO.File]::WriteAllText($subBodyFile, $subBody)
    $subUrl = "https://management.azure.com/subscriptions/${subscriptionId}/resourceGroups/${ResourceGroup}/providers/Microsoft.EventGrid/systemTopics/${systemTopicName}/eventSubscriptions/${subName}?api-version=2024-06-01-preview"

    $subCreated = $false
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        Write-Host "       ARM PUT attempt $attempt/3..." -ForegroundColor Gray
        $subResult = az rest --method PUT --url $subUrl --body "@$subBodyFile" --headers "Content-Type=application/json" --output json 2>&1
        $subExitCode = $LASTEXITCODE
        $subJson = $null
        if ($subExitCode -eq 0) {
            $subJson = $subResult | Out-String | ConvertFrom-Json -ErrorAction SilentlyContinue
        }

        if ($subJson -and $subJson.properties) {
            $subState = $subJson.properties.provisioningState
            Write-Host "       Subscription state: $subState" -ForegroundColor Gray

            if ($subState -eq 'Succeeded') {
                $subCreated = $true
                break
            }
            # 'Creating' = ARM accepted the PUT and is validating the webhook async.
            # Poll until it transitions to Succeeded (or fails).
            if ($subState -eq 'Creating' -or $subState -eq 'Updating') {
                Write-Host "       Subscription provisioning (EG is validating webhook async)..." -ForegroundColor Gray
                $pollMax = 180
                $pollWait = 0
                while ($pollWait -lt $pollMax) {
                    Start-Sleep -Seconds 10
                    $pollWait += 10
                    $pollResult = az rest --method GET --url $subUrl --output json 2>$null
                    if ($LASTEXITCODE -eq 0 -and $pollResult) {
                        $pollJson = $pollResult | Out-String | ConvertFrom-Json -ErrorAction SilentlyContinue
                        if ($pollJson -and $pollJson.properties) {
                            $pollState = $pollJson.properties.provisioningState
                            if ($pollState -eq 'Succeeded') {
                                Write-Host "       + Subscription validated and active" -ForegroundColor Green
                                $subCreated = $true
                                break
                            } elseif ($pollState -eq 'Failed' -or $pollState -eq 'Canceled') {
                                Write-Host "       Subscription validation $pollState" -ForegroundColor Yellow
                                break
                            } else {
                                Write-Host "       Polling... $pollState ($($pollWait)/$($pollMax) s)" -ForegroundColor Gray
                            }
                        }
                    }
                }
                if ($subCreated) { break }
            }
        } else {
            # PUT returned an error — show it
            Write-Host "       ARM PUT failed (exit $subExitCode):" -ForegroundColor Yellow
            $subResult | ForEach-Object { Write-Host "         $_" -ForegroundColor Yellow }
        }

        if ($attempt -lt 3) {
            Write-Host "       Retrying in 30s..." -ForegroundColor Yellow
            Start-Sleep -Seconds 30
            # Re-warm the function before retry
            try {
                Invoke-WebRequest -Uri $warmupEndpoint -Method POST -Body $warmupBody `
                    -ContentType 'application/json' -Headers $warmupHeaders `
                    -TimeoutSec 30 -UseBasicParsing -ErrorAction SilentlyContinue | Out-Null
            } catch {}
        }
    }

    Remove-Item $subBodyFile -ErrorAction SilentlyContinue

    if (-not $subCreated) {
        Write-Host ""
        Write-Warning "       Event Grid subscription could not be validated after 3 attempts."
        Write-Warning "       This is a known issue with Flex Consumption apps and EG webhook validation."
        Write-Warning "       The subscription may still be provisioning asynchronously."
        Write-Host ""
        Write-Host "       To check status:" -ForegroundColor Gray
        Write-Host "         az eventgrid system-topic event-subscription list --system-topic-name $systemTopicName -g $ResourceGroup -o table" -ForegroundColor Gray
        Write-Host "       To retry:" -ForegroundColor Gray
        Write-Host "         .\deploy.ps1 -ResourceGroup $ResourceGroup -Location $Location -Suffix $Suffix" -ForegroundColor Gray
    } else {
        Write-Host "       + 1 Event Grid subscription created ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
    }
}

# --- Assign developer / operator RBAC roles (Cosmos + Search) ---
Write-Host ""
Write-Host "[X] Assigning RBAC roles to signed-in user..." -ForegroundColor Cyan
$rolesScript = Join-Path $PSScriptRoot '..\scripts\assign-roles.ps1'
if (Test-Path $rolesScript) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & $rolesScript -ResourceGroup $ResourceGroup
    $rolesExit = $LASTEXITCODE
    $sw.Stop()
    if ($rolesExit -ne 0) {
        Write-Host "       ! Role assignment script returned exit code $rolesExit (continuing)" -ForegroundColor Yellow
    } else {
        Write-Host "       + RBAC roles assigned ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
    }
} else {
    Write-Host "       - $rolesScript not found, skipping" -ForegroundColor Yellow
}

# --- Summary ---
$totalSw.Stop()
Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Deployment Complete ($($totalSw.Elapsed.ToString('mm\:ss')) total)" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Function App : $funcAppUrl"
Write-Host "  DomainCrawl  : POST ${funcAppUrl}/api/crawl"
Write-Host "  SearchQuery  : POST ${funcAppUrl}/api/search"
Write-Host "  Storage      : $storageAccountName"
Write-Host ""
Write-Host "  To test: POST /api/crawl to trigger a domain crawl" -ForegroundColor Gray
Write-Host ""
