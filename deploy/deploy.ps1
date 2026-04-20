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
    [int]$EmbeddingCapacity = 50,
    [int]$GptCapacity = 50,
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
if (-not $Suffix) {
    $Suffix = -join ((48..57) + (97..122) | Get-Random -Count 4 | ForEach-Object { [char]$_ })
    Write-Host "  Generated suffix: $Suffix (pass -Suffix $Suffix to redeploy to same resources)" -ForegroundColor Magenta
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
Write-Host "       Deploying 6 modules. This may take 5-10 minutes..." -ForegroundColor Gray
Write-Host ""

$deploymentName = "main-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
$sw = [System.Diagnostics.Stopwatch]::StartNew()

# Start deployment as a background job so we can poll operations
$deployJob = Start-Job -ScriptBlock {
    param($rg, $name, $file, $loc, $proj, $sSku, $oSku, $eCap, $gCap, $hSku, $eSkuN, $gSkuN, $sfx)
    az deployment group create `
        --resource-group $rg `
        --name $name `
        --template-file $file `
        --parameters `
            location=$loc `
            projectName=$proj `
            searchSku=$sSku `
            openAiSku=$oSku `
            embeddingCapacity=$eCap `
            gptCapacity=$gCap `
            hostingPlanSku=$hSku `
            embeddingSkuName=$eSkuN `
            gptSkuName=$gSkuN `
            suffix=$sfx `
        --output json
} -ArgumentList $ResourceGroup, $deploymentName, $bicepFile, $Location, $ProjectName, $SearchSku, $OpenAiSku, $EmbeddingCapacity, $GptCapacity, $HostingPlanSku, $EmbeddingSkuName, $GptSkuName, $Suffix

# Poll deployment operations for live per-resource status
$seen = @{}
$deployRunning = $true
Start-Sleep -Seconds 20  # Give ARM time to register the deployment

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
            $ops = $opsJson | ConvertFrom-Json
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

# Wait for Function App to be ready (new Consumption apps need time to start)
Write-Host "       Waiting for Function App to be ready..." -ForegroundColor Gray
$readyWait = 0
while ($readyWait -lt 60) {
    try {
        $status = az functionapp show --name $funcAppName --resource-group $ResourceGroup --query "state" --output tsv 2>$null
        if ($status -eq 'Running') {
            # Also check HTTP reachability (ARM may say Running but app returns 503)
            try {
                $resp = Invoke-WebRequest -Uri "https://${funcAppName}.azurewebsites.net" -Method HEAD -TimeoutSec 10 -UseBasicParsing -ErrorAction SilentlyContinue
                if ($resp.StatusCode -lt 500) { break }
            } catch {
                $webErr = $_.Exception.Response.StatusCode.value__
                if ($webErr -and $webErr -lt 500) { break }
            }
        }
    } catch {}
    Start-Sleep -Seconds 10
    $readyWait += 10
    Write-Host "       Waiting... $($readyWait)/120 s" -ForegroundColor Gray
}
Write-Host "       Function App is responding." -ForegroundColor Gray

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
        # Match start of relative path or filename
        if ($relativePath -like "$pattern*" -or $relativePath -like "*\$pattern*" -or $_.Name -eq $pattern) {
            $excluded = $true
            break
        }
    }
    -not $excluded
}

# Build the zip preserving directory structure
# Compress-Archive with file list doesn't preserve paths, so use .NET ZipFile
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

# Wait for functions to appear in the function list
$funcWait = 0
while ($funcWait -lt 180) {
    $funcList = az functionapp function list --name $funcAppName --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null
    if ($funcList) {
        $funcCount = ($funcList -split "`n" | Where-Object {$_}).Count
        if ($funcCount -gt 0) {
            Write-Host "       + $funcCount functions loaded" -ForegroundColor Green
            break
        }
    }
    Start-Sleep -Seconds 10
    $funcWait += 10
    Write-Host "       Waiting for functions to load... $($funcWait)/180 s" -ForegroundColor Gray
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
    Write-Warning "       Event Grid subscriptions skipped. Re-run deploy.ps1 to retry."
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
    # Warm up the Function App before creating subscriptions
    # Flex Consumption apps scale to zero; Event Grid webhook validation fails if app is cold
    Write-Host "       Warming up Function App..." -ForegroundColor Gray
    $warmupEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=${blobKey}"
    $warmupReady = $false
    for ($i = 1; $i -le 12; $i++) {
        try {
            $resp = Invoke-WebRequest -Uri $warmupEndpoint -Method POST -Body '{}' -ContentType "application/json" `
                -TimeoutSec 30 -UseBasicParsing -ErrorAction Stop
            Write-Host "       Function App is warm (HTTP $($resp.StatusCode))." -ForegroundColor Gray
            $warmupReady = $true
            break
        } catch {
            $status = $null
            if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
            if ($status) {
                # Any HTTP response (even 4xx) means the app is awake
                Write-Host "       Function App is warm (HTTP $status)." -ForegroundColor Gray
                $warmupReady = $true
                break
            }
            Write-Host "       Waiting for Function App to respond... attempt $i/12" -ForegroundColor Gray
            Start-Sleep -Seconds 10
        }
    }
    if (-not $warmupReady) {
        Write-Warning "       Function App did not respond after 2 min. Subscription creation may fail."
    }

    $storageResourceId = az storage account show --name $storageAccountName --resource-group $ResourceGroup --query id --output tsv
    if ($LASTEXITCODE -ne 0 -or -not $storageResourceId) {
        throw "Failed to retrieve storage account resource ID for '$storageAccountName' (az exit code $LASTEXITCODE). See error output above."
    }
    $systemTopicName = "evgt-$ProjectName"

    Write-Host "       Creating system topic: $systemTopicName" -ForegroundColor Gray
    az eventgrid system-topic create `
        --name $systemTopicName `
        --resource-group $ResourceGroup `
        --location $Location `
        --topic-type Microsoft.Storage.StorageAccounts `
        --source $storageResourceId `
        --output none
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create Event Grid system topic '$systemTopicName' (az exit code $LASTEXITCODE). See error output above."
    }

    Write-Host "       Creating subscription: markdown-output -> MarkdownToSearchIndex" -ForegroundColor Gray
    $mdOutputEndpoint = "https://${funcAppName}.azurewebsites.net/runtime/webhooks/blobs?functionName=Host.Functions.MarkdownToSearchIndex&code=${blobKey}"
    $subCreated = $false
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        az eventgrid system-topic event-subscription create `
            --name "markdown-output-sub" `
            --system-topic-name $systemTopicName `
            --resource-group $ResourceGroup `
            --endpoint $mdOutputEndpoint `
            --endpoint-type WebHook `
            --included-event-types Microsoft.Storage.BlobCreated `
            --subject-begins-with "/blobServices/default/containers/markdown-output/"
        if ($LASTEXITCODE -eq 0) {
            $subCreated = $true
            break
        }
        if ($attempt -lt 3) {
            Write-Host "       Webhook validation failed (attempt $attempt/3). Retrying in 30s..." -ForegroundColor Yellow
            Start-Sleep -Seconds 30
        }
    }
    if (-not $subCreated) {
        throw "Failed to create Event Grid subscription 'markdown-output-sub' after 3 attempts. The Function App may not be responding to webhook validation. Re-run deploy.ps1 with -Suffix to retry."
    }

    Write-Host "       + 1 Event Grid subscription created ($($sw.Elapsed.ToString('mm\:ss')))" -ForegroundColor Green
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
