# Contract: Zip Deploy — Code Deployment

**Feature**: 009-azure-deploy-infra
**Date**: 2026-03-27 (updated from azd deploy to zip deploy)

## Overview

`az functionapp deployment source config-zip --build-remote true` replaces `func azure functionapp publish` as the code deployment mechanism in `deploy.ps1` Step 4. deploy.ps1 builds a zip file from the repo root using `.funcignore` exclusion patterns and .NET `ZipFile` (to preserve directory structure), then uploads it via Azure CLI zip deploy with remote build.

> **Note**: An intermediate approach using `azd deploy` was attempted but abandoned because `azd deploy` requires `azd provision` context. Since infrastructure is managed by standalone Bicep via `az deployment group create`, azd has no provisioning state to reference. `azure.yaml` exists in the repo for future full `azd up` adoption but is **not used** by the current deploy path.

## Preconditions

1. `.funcignore` exists at repo root with exclusion patterns
2. Function App is provisioned and in `Running` state (Bicep Step 3 complete)
3. Azure CLI (`az`) is installed and logged in
4. Function App is HTTP-responsive (deploy.ps1 waits up to 120s)

## Zip Creation

deploy.ps1 builds the zip preserving directory structure:

```powershell
# Read .funcignore patterns
$ignorePatterns = Get-Content .funcignore | Where-Object { $_ -and -not $_.StartsWith('#') }

# Collect files excluding .funcignore patterns
$filesToInclude = Get-ChildItem -Recurse -File | Where-Object { <pattern matching> }

# Build zip with .NET ZipFile (preserves directory paths)
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, 'Create')
foreach ($file in $filesToInclude) {
    [ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $relativePath, 'Optimal')
}
```

## Deploy Command

```powershell
az functionapp deployment source config-zip `
    --name $funcAppName `
    --resource-group $ResourceGroup `
    --src $zipPath `
    --build-remote true `
    --output none
```

## Package Contents (controlled by .funcignore)

**Included in zip** (~70 KB):
- `function_app.py`
- `host.json`
- `requirements.txt`
- `managers/**`
- `models/**`
- `prompts/**`
- `services/**`

**Excluded from zip**:
- `deploy/`, `docs/`, `specs/`, `.specify/`
- `__pycache__/`, `__azurite*`, `__blobstorage__/`
- `.git/`, `.github/`, `.vscode/`
- `local.settings.json`, `local.settings.sample.json`
- `.azure/`, `azure.yaml`
- `.venv/`, `.venv311/`
- `README.md`, `LICENSE`

## Remote Build

After zip upload, the Azure Functions platform runs:
1. Extracts zip to temporary build directory
2. Runs `pip install -r requirements.txt` (remote build on Linux)
3. Creates the deployment package
4. Loads functions from the package

## Postconditions

1. All 4 functions are loaded: `UrlToMarkdown`, `ProcessSingleUrl`, `MarkdownToSearchIndex`, `SearchQuery`
2. `az functionapp function list --name $funcAppName --resource-group $ResourceGroup` returns 4 entries
3. `$LASTEXITCODE` is 0 on success

## Error Handling

- deploy.ps1 retries up to 3 times with 30s wait between attempts
- `$ErrorActionPreference` is temporarily set to `'Continue'` during the `az` call to prevent Azure CLI WARNING messages (written to stderr) from terminating the script
- On 3 consecutive failures, deploy.ps1 exits with error code 1
- Event Grid subscription creation (Step 6) is skipped if code deployment fails
- Temporary zip file is cleaned up after deployment (success or failure)

## Flex Consumption (FC1) Specifics

For FC1, the zip is deployed via SCM site credentials. The `functionAppConfig.deployment.storage` setting in Bicep points to the `deploymentpackage` blob container for runtime package loading.

## Y1 / EP1 Specifics

For Consumption (Y1) and Elastic Premium (EP1), standard Kudu zip deployment is used. No SKU-specific configuration is needed — Azure detects the hosting plan automatically.
