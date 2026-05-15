# Build zip with host.json change and deploy
$ErrorActionPreference = 'Stop'
$repoRoot = Get-Item 'C:\Kidambi\GitHub\nkidambi\AgenticRetrieval-AI-Search-Web-Crawler'
$zipPath = Join-Path $env:TEMP 'funcapp-deploy-cb3.zip'
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

$ignorePatterns = Get-Content (Join-Path $repoRoot.FullName '.funcignore') |
    Where-Object { $_ -and -not $_.StartsWith('#') } |
    ForEach-Object { $_.Trim().TrimEnd('/') }

$allFiles = Get-ChildItem -Path $repoRoot.FullName -Recurse -File
$filesToInclude = $allFiles | Where-Object {
    $rel = $_.FullName.Substring($repoRoot.FullName.Length + 1)
    $excluded = $false
    foreach ($p in $ignorePatterns) {
        if ($rel -like "$p*" -or $rel -like "*\$p*" -or $_.Name -eq $p) { $excluded = $true; break }
    }
    -not $excluded
}

Add-Type -Assembly 'System.IO.Compression.FileSystem'
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, 'Create')
foreach ($f in $filesToInclude) {
    $rel = $f.FullName.Substring($repoRoot.FullName.Length + 1).Replace('\', '/')
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $rel, 'Optimal') | Out-Null
}
$zip.Dispose()

Write-Host "Zip: $([math]::Round((Get-Item $zipPath).Length/1KB)) KB, files: $($filesToInclude.Count)"

# Verify host.json change is in the zip
$a = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
$hostEntry = $a.Entries | Where-Object { $_.FullName -eq 'host.json' }
if ($hostEntry) {
    $reader = [System.IO.StreamReader]::new($hostEntry.Open())
    $content = $reader.ReadToEnd()
    $reader.Close()
    if ($content -match '"maxDegreeOfParallelism"\s*:\s*1') {
        Write-Host "host.json: OK (maxDegreeOfParallelism = 1)"
    } else {
        Write-Host "host.json: WRONG VALUE - $content" -ForegroundColor Red
    }
}
$a.Dispose()

az functionapp deployment source config-zip `
    --name func-webcrawler-0qs1 `
    --resource-group nkidambi-cms-website-4 `
    --src $zipPath `
    --build-remote true
