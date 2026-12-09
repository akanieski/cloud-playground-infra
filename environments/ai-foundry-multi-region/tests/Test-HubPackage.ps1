$ErrorActionPreference = 'Stop'
$environmentRoot = Split-Path $PSScriptRoot
$state = Join-Path $PSScriptRoot ".state\$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force -Path $state | Out-Null
try {
    Copy-Item -LiteralPath (Join-Path $environmentRoot 'hub') -Destination $state -Recurse
    $package = Join-Path $state 'hub'
    foreach ($name in @('main', 'bootstrap', 'dns-records')) {
        & az bicep build --file (Join-Path $package "$name.bicep") --outfile (Join-Path $state "$name.json") --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Isolated hub compilation failed: $name" }
    }
    & az bicep build-params --file (Join-Path $package 'example.bicepparam') --outfile (Join-Path $state 'hub.parameters.json') --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Isolated hub parameter compilation failed' }
    Write-Output 'Passed: hub package compiles after copying only its folder, without workload or repository modules.'
} finally {
    Get-ChildItem -LiteralPath $state -File -Recurse -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
    Get-ChildItem -LiteralPath $state -Directory -Recurse -Force | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
    Remove-Item -LiteralPath $state
}
