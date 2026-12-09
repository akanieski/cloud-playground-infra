param(
    [Parameter(Mandatory)][string] $HubHandoffFile,
    [Parameter(Mandatory)][string[]] $WorkloadHandoffFiles,
    [string] $StateDirectory = (Join-Path $PSScriptRoot '.state'),
    [switch] $ReadExistingZoneGroups,
    [switch] $Apply
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DnsRecords.ps1')
function Invoke-AzureJson {
    $result = & az @args --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) { throw "Azure command failed: az $($args -join ' ')" }
    if ($result) { ($result -join "`n") | ConvertFrom-Json -Depth 100 }
}
$hub = Get-Content -LiteralPath $HubHandoffFile -Raw | ConvertFrom-Json
if ($hub.schemaVersion -ne 1 -or !$hub.dnsSubscriptionId -or !$hub.dnsResourceGroupName -or !$hub.hubVirtualNetworkId -or !$hub.privateDnsZoneIds.Count) {
    throw 'Expected a version 1 HubTeam handoff'
}
$zonePrefix = "/subscriptions/$($hub.dnsSubscriptionId)/resourceGroups/$($hub.dnsResourceGroupName)/providers/Microsoft.Network/privateDnsZones/"
$zoneNames = @(
    foreach ($id in $hub.privateDnsZoneIds) {
        if (!$id.StartsWith($zonePrefix, [StringComparison]::OrdinalIgnoreCase)) { throw "Zone outside the HubTeam DNS scope: $id" }
        $zoneName = $id.Substring($zonePrefix.Length)
        if ($zoneName.Contains('/')) { throw "Invalid zone ID: $id" }
        $zoneName
    }
)
$endpointIds = @(
    foreach ($path in $WorkloadHandoffFiles) {
        $workload = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($workload.schemaVersion -ne 1 -or $workload.phase -ne 'services' -or $workload.hubVirtualNetworkId -ne $hub.hubVirtualNetworkId -or !$workload.privateEndpointIds.Count) {
            throw "Expected a services-phase handoff for this hub: $path"
        }
        $workload.privateEndpointIds
    }
) | Sort-Object -Unique
if (!$endpointIds.Count) { throw 'No approved endpoint IDs were supplied' }
$endpoints = @(
    foreach ($id in $endpointIds) {
        if ($id -notmatch '^/subscriptions/([0-9a-f-]{36})/resourceGroups/[^/]+/providers/Microsoft\.Network/privateEndpoints/[^/]+$') {
            throw "Invalid private endpoint ID: $id"
        }
        $endpointSubscription = $Matches[1]
        $endpoint = Invoke-AzureJson rest --method get --subscription $endpointSubscription --url "$id`?api-version=2024-05-01"
        if (!$endpoint.properties.customDnsConfigs.Count -and $ReadExistingZoneGroups) {
            Write-Host "Reading existing Azure-managed DNS zone-group metadata for $id"
            $groups = Invoke-AzureJson rest --method get --subscription $endpointSubscription --url "$id/privateDnsZoneGroups?api-version=2024-05-01"
            $endpoint.properties.customDnsConfigs = @(ConvertFrom-PrivateDnsZoneGroups -ZoneGroups @($groups.value))
        }
        $endpoint
    }
)
$records = @(ConvertTo-PrivateDnsRecords -Endpoints $endpoints -ZoneNames $zoneNames)
foreach ($zoneName in @($records.zoneName | Sort-Object -Unique)) {
    $existing = @(Invoke-AzureJson network private-dns record-set a list --subscription $hub.dnsSubscriptionId --resource-group $hub.dnsResourceGroupName --zone-name $zoneName)
    foreach ($record in @($records | Where-Object zoneName -eq $zoneName)) {
        $collision = @($existing | Where-Object name -eq $record.name)
        if ($collision.Count -and $collision[0].metadata.managedBy -ne 'foundry-hub-team') {
            throw "Refusing to overwrite an unmanaged DNS record: $zoneName/$($record.name). Review migration ownership first."
        }
    }
}
New-Item -ItemType Directory -Force -Path $StateDirectory | Out-Null
$template = Join-Path $StateDirectory 'dns-records.template.json'
$parameters = Join-Path $StateDirectory 'dns-records.parameters.json'
& az bicep build --file (Join-Path $PSScriptRoot 'dns-records.bicep') --outfile $template --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'DNS template compilation failed' }
@{
    '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters = @{ records = @{ value = $records } }
} | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $parameters
$arguments = @('--subscription', $hub.dnsSubscriptionId, '--resource-group', $hub.dnsResourceGroupName, '--template-file', $template, '--parameters', "@$parameters")
$preview = Invoke-AzureJson deployment group what-if @arguments --no-pretty-print
$preview | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath (Join-Path $StateDirectory 'dns-records.whatif.json')
if ($preview.status -ne 'Succeeded' -or @($preview.changes | Where-Object changeType -eq 'Delete').Count) { throw 'DNS what-if failed or would delete resources' }
$records | ConvertTo-Json -Depth 10 | Write-Output
if ($Apply) {
    $result = Invoke-AzureJson deployment group create @arguments --name "hub-dns-$(Get-Date -Format yyyyMMdd-HHmmss)"
    $result | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath (Join-Path $StateDirectory 'dns-records.deployment.json')
    if ($result.properties.provisioningState -ne 'Succeeded') { throw 'HubTeam DNS deployment did not succeed' }
} else {
    Write-Output 'Preview only. Review the saved DNS what-if; rerun with -Apply to deploy.'
}
