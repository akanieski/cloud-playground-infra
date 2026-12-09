param(
    [Parameter(Mandatory)][string] $SubscriptionId,
    [Parameter(Mandatory)][string] $ResourceGroupName,
    [Parameter(Mandatory)][string] $DeploymentName,
    [Parameter(Mandatory)][string] $Path
)
$ErrorActionPreference = 'Stop'
$result = & az deployment group show --subscription $SubscriptionId --resource-group $ResourceGroupName --name $DeploymentName `
    --query '{state:properties.provisioningState,outputs:properties.outputs}' --output json --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'Could not read the team deployment' }
$deployment = ($result -join "`n") | ConvertFrom-Json -Depth 100
if ($deployment.state -ne 'Succeeded' -or $deployment.outputs.handoff.value.schemaVersion -ne 1) {
    throw 'Only successful team deployments with a version 1 handoff can be exported'
}
$handoff = $deployment.outputs.handoff.value
if ($deployment.outputs.PSObject.Properties.Name -contains 'regionalHandoffs') {
    $handoff | Add-Member -NotePropertyName regions -NotePropertyValue @($deployment.outputs.regionalHandoffs.value)
    if ($handoff.phase -eq 'services') {
        $ids = @($handoff.privateEndpointIds) + @($handoff.regions | ForEach-Object { $_.privateEndpointIds })
        $handoff.privateEndpointIds = @($ids | Sort-Object -Unique)
    }
}
$handoff | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $Path
Write-Output "Handoff exported to $Path"
