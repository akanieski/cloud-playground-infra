param(
    [Parameter(Mandatory)][string] $SubscriptionId,
    [Parameter(Mandatory)][string] $ResourceGroupName,
    [Parameter(Mandatory)][string] $ParametersFile,
    [Parameter(Mandatory)][ValidateSet('network', 'services', 'activate')][string] $Phase,
    [string] $StateDirectory = (Join-Path $PSScriptRoot '.state'),
    [switch] $BootstrapApim,
    [switch] $Apply
)
$ErrorActionPreference = 'Stop'
if ($BootstrapApim -and $Phase -ne 'services') { throw '-BootstrapApim is only valid for initial services creation' }
New-Item -ItemType Directory -Force -Path $StateDirectory | Out-Null
$template = Join-Path $StateDirectory 'workload.template.json'
$parameters = Join-Path $StateDirectory "workload-$([guid]::NewGuid().ToString('N')).parameters.json"
function Invoke-AzureJson {
    $result = & az @args --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) { throw "Azure command failed: az $($args -join ' ')" }
    if ($result) { ($result -join "`n") | ConvertFrom-Json -Depth 100 }
}
try {
    & az bicep build --file (Join-Path $PSScriptRoot 'main.bicep') --outfile $template --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Workload template compilation failed' }
    & az bicep build-params --file $ParametersFile --outfile $parameters --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Workload parameter compilation failed' }
    $document = Get-Content -LiteralPath $parameters -Raw | ConvertFrom-Json -AsHashtable
    $p = $document.parameters
    $p.phase = @{ value = $Phase }
    $p.bootstrapApimPublicAccess = @{ value = [bool]$BootstrapApim }
    $locations = @($p.regions.value.location)
    if ($locations.Count -lt 2 -or @($locations | Sort-Object -Unique).Count -ne $locations.Count) {
        throw 'Configure at least two distinct regional locations'
    }
    $defaults = (Get-Content -LiteralPath $template -Raw | ConvertFrom-Json -AsHashtable).parameters
    foreach ($selector in @('miniRegion', 'nanoRegion')) {
        $region = if ($p.ContainsKey($selector)) { $p[$selector].value } else { $defaults[$selector].defaultValue }
        if ($locations -notcontains $region) { throw "$selector does not match a configured region" }
    }
    if (!$p.customDnsServerIps.value.Count -or $p.hubVirtualNetworkId.value -notmatch '^/subscriptions/[0-9a-f-]{36}/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/[^/]+$') {
        throw 'Supply the hub ID and custom DNS IPs from the HubTeam handoff'
    }
    foreach ($address in $p.customDnsServerIps.value) {
        $parsed = $null
        if (![System.Net.IPAddress]::TryParse([string]$address, [ref]$parsed) -or $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
            throw "Invalid custom DNS IPv4 address: $address"
        }
    }
    if ($Phase -eq 'activate' -and ([string]::IsNullOrWhiteSpace($p.certificateData.value) -or [string]::IsNullOrWhiteSpace($p.certificatePassword.value))) {
        throw 'Activation requires APPGW_CERTIFICATE_DATA and APPGW_CERTIFICATE_PASSWORD via the local parameter file'
    }
    $document | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $parameters
    $arguments = @('--subscription', $SubscriptionId, '--resource-group', $ResourceGroupName, '--template-file', $template, '--parameters', "@$parameters")
    $preview = Invoke-AzureJson deployment group what-if @arguments --no-pretty-print
    if ($preview.status -ne 'Succeeded' -or @($preview.changes | Where-Object changeType -eq 'Delete').Count) {
        throw 'Workload what-if failed or would delete resources'
    }
    $preview.changes | Select-Object changeType, resourceId | Format-Table | Out-Host
    if ($Apply) {
        $name = "workload-$Phase-$(Get-Date -Format yyyyMMdd-HHmmss)"
        $result = Invoke-AzureJson deployment group create @arguments --name $name
        if ($result.properties.provisioningState -ne 'Succeeded') { throw "Workload $Phase deployment did not succeed" }
        Write-Output "Succeeded: $name. Export its handoff with Export-Handoff.ps1."
    } else {
        Write-Output 'Preview only. Review the changes; rerun with -Apply to deploy.'
    }
} finally {
    if (Test-Path -LiteralPath $parameters) { Remove-Item -LiteralPath $parameters }
}
