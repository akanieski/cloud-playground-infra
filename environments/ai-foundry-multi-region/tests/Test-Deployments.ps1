$ErrorActionPreference = 'Stop'
$environmentRoot = Split-Path $PSScriptRoot
$state = Join-Path $PSScriptRoot ".state\$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force -Path $state | Out-Null
$mockInstalled = $false
. (Join-Path $environmentRoot 'hub\DnsRecords.ps1')
function Assert-True([bool] $Condition, [string] $Message) {
    if (!$Condition) { throw $Message }
}
function Assert-Throws([scriptblock] $Action, [string] $Message) {
    $threw = $false
    try { & $Action | Out-Null } catch {
        $threw = $true
        if ($_.Exception.Message -notlike "*$Message*") { throw }
    }
    Assert-True $threw "Expected error containing: $Message"
}
function Get-TemplateResources($Template) {
    if ($Template.resources -is [System.Collections.IDictionary]) { @($Template.resources.Values) }
    else { @($Template.resources) }
}
function New-TestEndpoint([string] $Fqdn, [string[]] $Addresses = @('10.0.1.5')) {
    @{
        id = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test/providers/Microsoft.Network/privateEndpoints/test'
        properties = @{
            provisioningState = 'Succeeded'
            privateLinkServiceConnections = @(@{ properties = @{ privateLinkServiceConnectionState = @{ status = 'Approved' } } })
            customDnsConfigs = @(@{ fqdn = $Fqdn; ipAddresses = $Addresses })
        }
    }
}
try {
    & (Join-Path $PSScriptRoot 'Test-HubPackage.ps1')
    foreach ($name in @('hub\main', 'hub\dns-records', 'hub\bootstrap', 'tests\dns-probe', 'tests\monitor-probe', 'workload\main', 'observability\main')) {
        $out = Join-Path $state "$($name.Replace('\', '-')).json"
        & az bicep build --file (Join-Path $environmentRoot "$name.bicep") --outfile $out --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Compilation failed: $name" }
    }
    foreach ($name in @('hub', 'workload')) {
        & az bicep build-params --file (Join-Path $environmentRoot "$name\example.bicepparam") --outfile (Join-Path $state "$name.parameters.json") --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Parameter compilation failed: $name" }
    }
    & az bicep build-params --file (Join-Path $environmentRoot 'observability\example.bicepparam') --outfile (Join-Path $state 'observability.parameters.json') --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Monitoring parameter compilation failed' }
    $workload = Get-Content (Join-Path $state 'workload-main.json') -Raw | ConvertFrom-Json -AsHashtable
    $hub = Get-Content (Join-Path $state 'hub-main.json') -Raw | ConvertFrom-Json -AsHashtable
    $dns = Get-Content (Join-Path $state 'hub-dns-records.json') -Raw | ConvertFrom-Json -AsHashtable
    $recordResource = @(Get-TemplateResources $dns | Where-Object type -eq 'Microsoft.Network/privateDnsZones/A')[0]
    foreach ($propertyCopy in $recordResource.properties.copy) {
        Assert-True ($propertyCopy.name -ne $recordResource.copy.name) 'ARM resource and property copy names must not collide'
    }
    Assert-True (!$workload.resources.regionalNetworks.properties.parameters.managePrivateDnsZones.value) 'Workload must not create DNS zones'
    Assert-True (!$workload.resources.services.properties.parameters.managePrivateDnsZoneGroups.value) 'Workload must not write zone groups'
    Assert-True (!$workload.resources.services.properties.parameters.deployFoundryProject.value) 'Projects must wait for central DNS'
    Assert-True (!$workload.resources.apimService.properties.parameters.managePrivateDnsZone.value) 'APIM DNS belongs to HubTeam'
    Assert-True (!$workload.parameters.bootstrapApimPublicAccess.defaultValue) 'APIM bootstrap must be explicit'
    Assert-True ($workload.resources.apimService.properties.parameters.bootstrapPublicAccess.value.Contains("parameters('bootstrapApimPublicAccess')")) 'Services must not silently reopen APIM'
    $base = $workload.resources.regionalNetworks.properties.template
    $services = $workload.resources.services.properties.template
    Assert-True ($base.parameters.managePrivateDnsZones.defaultValue -and $services.parameters.managePrivateDnsZoneGroups.defaultValue -and $services.parameters.deployFoundryProject.defaultValue) 'Standalone lab defaults changed'
    $dnsModules = @(Get-TemplateResources $base | Where-Object { $_.name -like '*deploy-dns-*' })
    Assert-True ($dnsModules.Count -eq 4) 'Expected cognitive, storage, Cosmos and Search zone modules'
    foreach ($dnsModule in $dnsModules) {
        Assert-True ($dnsModule.condition.Contains('managePrivateDnsZones')) 'A DNS ownership gate is missing'
    }
    $storage = @(Get-TemplateResources $services | Where-Object name -eq 'deploy-storage')[0]
    Assert-True (!$workload.parameters.enablePublicNetworkAccess.defaultValue -and !$services.parameters.enablePublicNetworkAccess.defaultValue) 'Both workload entrypoints must default to private-only access'
    Assert-True ($workload.resources.services.properties.parameters.enablePublicNetworkAccess.value -eq "[parameters('enablePublicNetworkAccess')]") 'Team services must inherit the private-only switch'
    Assert-True ($services.variables.allowedIps.StartsWith("[if(parameters('enablePublicNetworkAccess'),") -and $services.variables.allowedIps.EndsWith(', createArray())]')) 'Private mode must discard stale deployer and extra public IPs'
    $privateModules = @(
        @{ name = 'deploy-storage'; ipParameter = 'allowedIps'; bypass = "if(parameters('publicNetworkAccessEnabled'), 'AzureServices', 'None')" }
        @{ name = 'deploy-cosmos'; ipParameter = 'ipRangeFilter'; bypass = '"networkAclBypass": "None"' }
        @{ name = 'deploy-search'; ipParameter = 'allowedIps'; bypass = "if(parameters('publicNetworkAccessEnabled'), 'AzureServices', 'None')" }
        @{ name = 'deploy-cognitive'; ipParameter = 'networkAclsIpRules'; bypass = "if(parameters('publicNetworkAccessEnabled'), parameters('networkAclsBypass'), 'None')" }
    )
    foreach ($privateModule in $privateModules) {
        $module = @(Get-TemplateResources $services | Where-Object name -eq $privateModule.name)[0]
        Assert-True ($module.properties.parameters.publicNetworkAccessEnabled.value -eq "[parameters('enablePublicNetworkAccess')]") "$($privateModule.name) must inherit the private-only switch"
        $moduleJson = $module.properties.template | ConvertTo-Json -Depth 100
        Assert-True ($moduleJson.Contains("if(parameters('publicNetworkAccessEnabled'), parameters('$($privateModule.ipParameter)'), createArray())")) "$($privateModule.name) must clear IP rules even if a direct caller supplies them in private mode"
        Assert-True ($moduleJson.Contains($privateModule.bypass)) "$($privateModule.name) must disable trusted-service bypasses in private mode"
    }
    Assert-True $storage.properties.parameters.enablePrivateEndpoints.value 'Storage PEs must exist without zone groups'
    $storageEndpoints = @(Get-TemplateResources $storage.properties.template | Where-Object type -eq 'Microsoft.Resources/deployments')
    Assert-True ($storageEndpoints.Count -eq 6) 'Expected six storage private endpoints'
    foreach ($endpoint in $storageEndpoints) {
        Assert-True ($endpoint.condition.Contains('enablePrivateEndpoints')) 'A DNS-free storage private endpoint is missing'
    }
    Assert-True ($workload.resources.projects.condition.Contains("'activate'")) 'Project activation phase is not gated'
    Assert-True ($workload.resources.appGateway.condition.Contains("'activate'")) 'Gateway activation phase is not gated'
    $hubWrites = @(Get-TemplateResources $hub | Where-Object { !$_.existing -and $_.type -ne 'Microsoft.Resources/deployments' })
    Assert-True (@($hubWrites | Where-Object { $_.type -notlike 'Microsoft.Network/privateDnsZones*' }).Count -eq 0) 'Hub must not deploy workload resources'
    $bootstrap = Get-Content (Join-Path $state 'hub-bootstrap.json') -Raw | ConvertFrom-Json -AsHashtable
    $bootstrapResources = @(Get-TemplateResources $bootstrap)
    Assert-True (@($bootstrapResources | Where-Object type -eq 'Microsoft.Network/dnsResolvers/inboundEndpoints').Count -eq 1) 'Bootstrap requires one inbound endpoint'
    Assert-True (@($bootstrapResources | Where-Object { $_.type -like '*/outboundEndpoints' -or $_.type -like 'Microsoft.Compute/*' }).Count -eq 0) 'Hub bootstrap must not add outbound endpoints or VMs'
    $monitoring = Get-Content (Join-Path $state 'observability-main.json') -Raw | ConvertFrom-Json -AsHashtable
    $foundation = $monitoring.resources.foundation.properties.template
    $gatewayMonitoring = $monitoring.resources.gateway.properties.template
    $foundationResources = @(Get-TemplateResources $foundation)
    $gatewayMonitoringResources = @(Get-TemplateResources $gatewayMonitoring)
    $monitorWorkspace = @($foundationResources | Where-Object type -eq 'Microsoft.OperationalInsights/workspaces')[0]
    $monitorInsights = @($foundationResources | Where-Object type -eq 'Microsoft.Insights/components')[0]
    foreach ($resource in @($monitorWorkspace, $monitorInsights)) {
        Assert-True ($resource.properties.publicNetworkAccessForIngestion -eq 'Disabled' -and $resource.properties.publicNetworkAccessForQuery -eq 'Disabled') 'Monitoring ingestion and queries must stay private'
    }
    Assert-True $monitorWorkspace.properties.features.disableLocalAuth 'Workspace local authentication must stay disabled'
    Assert-True $monitorInsights.properties.DisableLocalAuth 'Application Insights must require Entra authentication'
    $mode = @($foundationResources | Where-Object type -eq 'Microsoft.Insights/privateLinkScopes')[0].properties.accessModeSettings
    Assert-True ($mode.ingestionAccessMode -eq 'PrivateOnly' -and $mode.queryAccessMode -eq 'PrivateOnly') 'AMPLS must not permit public fallback'
    $monitorEndpoint = @($foundationResources | Where-Object name -eq 'monitoring-private-endpoint')[0]
    Assert-True (@($monitorEndpoint.properties.parameters.privateDnsZoneIds.value).Count -eq 0) 'Monitoring private endpoint DNS must remain HubTeam-owned'
    $monitorLogger = @($gatewayMonitoringResources | Where-Object type -eq 'Microsoft.ApiManagement/service/loggers')[0]
    Assert-True ($monitorLogger.properties.credentials.identityClientId -eq 'SystemAssigned') 'APIM telemetry must use its managed identity'
    $tracing = @($gatewayMonitoringResources | Where-Object type -eq 'Microsoft.ApiManagement/service/diagnostics')[0].properties
    Assert-True ($tracing.verbosity -eq 'information' -and $tracing.sampling.percentage -eq 100) 'Lab tracing must include successful requests and dependencies, not only errors'
    foreach ($side in @($tracing.frontend, $tracing.backend)) {
        Assert-True ($side.request.body.bytes -eq 0 -and $side.response.body.bytes -eq 0) 'Monitoring must not capture request or response bodies'
        Assert-True (@($side.request.headers).Count -eq 0) 'Monitoring must not log authorization/key request headers'
    }
    Assert-True (@($gatewayMonitoringResources | Where-Object type -in @('Microsoft.ApiManagement/service', 'Microsoft.Network/applicationGateways')).Count -eq 0) 'Monitoring must not redeploy the gateway services'
    $wafModule = @($gatewayMonitoringResources | Where-Object name -eq 'monitoring-waf-log-scrubbing')[0]
    $scrubbing = @(Get-TemplateResources $wafModule.properties.template)[0].properties.policySettings.logScrubbing
    Assert-True ($scrubbing.state -eq 'Enabled' -and $scrubbing.copy[0].name -eq 'scrubbingRules' -and $scrubbing.copy[0].input.selectorMatchOperator -eq 'EqualsAny') 'WAF exports require the supported scrubbingRules API shape without weakening inspection'
    $accountMonitoring = $monitoring.resources.regionalDiagnostics.properties.template
    $accountMonitoringResources = @(Get-TemplateResources $accountMonitoring)
    Assert-True (@($accountMonitoringResources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts').Count -eq 0) 'Monitoring must not redeploy Foundry accounts'
    Assert-True (@($accountMonitoringResources[0].properties.logs | Where-Object { $_.category -in @('Trace', 'ContentLogging') -or $_.categoryGroup }).Count -eq 0) 'Foundry content logging must not be enabled implicitly'
    $probe = Get-Content (Join-Path $state 'tests-dns-probe.json') -Raw | ConvertFrom-Json -AsHashtable
    $probeNsg = @(Get-TemplateResources $probe | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')[0]
    Assert-True ($probeNsg.properties.securityRules[0].properties.access -eq 'Deny') 'Probe must deny inbound traffic'
    $monitorProbe = Get-Content (Join-Path $state 'tests-monitor-probe.json') -Raw | ConvertFrom-Json -AsHashtable
    $monitorProbeNsg = @(Get-TemplateResources $monitorProbe | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')[0]
    $dnsFallback = @($monitorProbeNsg.properties.securityRules | Where-Object name -eq 'deny-platform-dns-fallback')[0].properties
    Assert-True ($dnsFallback.access -eq 'Deny' -and $dnsFallback.direction -eq 'Outbound' -and $dnsFallback.destinationAddressPrefix -eq 'AzurePlatformDNS' -and $dnsFallback.destinationPortRange -eq '*') 'Private monitoring validation must block platform DNS using the required wildcard port range'

    $zones = @('privatelink.openai.azure.com', 'privatelink.documents.azure.com', 'privatelink.azure-api.net')
    $endpoints = @(
        (New-TestEndpoint 'model.openai.azure.com' @('10.0.1.5'))
        (New-TestEndpoint 'model.privatelink.openai.azure.com.' @('10.3.1.5', '10.0.1.5'))
        (New-TestEndpoint 'cosmos-centralus.documents.azure.com' @('10.3.3.4'))
        (New-TestEndpoint 'gateway.azure-api.net' @('10.2.2.4'))
    )
    $records = @(ConvertTo-PrivateDnsRecords -Endpoints $endpoints -ZoneNames $zones)
    Assert-True ($records.Count -eq 3) 'Public/private FQDN aliases must merge, not create duplicate records'
    $model = @($records | Where-Object zoneName -eq 'privatelink.openai.azure.com')[0]
    Assert-True ($model.name -eq 'model' -and ($model.ipAddresses -join ',') -eq '10.0.1.5,10.3.1.5') 'Multi-endpoint IP aggregation failed'
    Assert-True (@($records | Where-Object name -eq 'cosmos-centralus').Count -eq 1) 'Regional Cosmos records must retain their regional label'
    Assert-Throws { ConvertTo-PrivateDnsRecords -Endpoints @((New-TestEndpoint 'model.unapproved.example')) -ZoneNames $zones } 'exactly one approved central zone'
    Assert-Throws { ConvertTo-PrivateDnsRecords -Endpoints @((New-TestEndpoint 'model.openai.azure.com' @('not-an-ip'))) -ZoneNames $zones } 'IPv4'
    Assert-Throws { ConvertTo-PrivateDnsRecords -Endpoints @((New-TestEndpoint 'model.openai.azure.com' @())) -ZoneNames $zones } 'No private IPs'
    $pending = New-TestEndpoint 'model.openai.azure.com'
    $pending.properties.privateLinkServiceConnections[0].properties.privateLinkServiceConnectionState.status = 'Pending'
    Assert-Throws { ConvertTo-PrivateDnsRecords -Endpoints @($pending) -ZoneNames $zones } 'not ready and approved'
    $missing = New-TestEndpoint 'model.openai.azure.com'
    $missing.properties.customDnsConfigs = @()
    Assert-Throws { ConvertTo-PrivateDnsRecords -Endpoints @($missing) -ZoneNames $zones } 'No DNS metadata'
    $zoneGroups = @(@{ properties = @{
        provisioningState = 'Succeeded'
        privateDnsZoneConfigs = @(@{ properties = @{
            provisioningState = 'Succeeded'
            privateDnsZoneId = '/subscriptions/test/resourceGroups/source/providers/Microsoft.Network/privateDnsZones/privatelink.openai.azure.com'
            recordSets = @(@{ provisioningState = 'Succeeded'; recordType = 'A'; recordSetName = 'model'; fqdn = 'model.privatelink.openai.azure.com'; ipAddresses = @('10.0.1.5') })
        } })
    } })
    $missing.properties.customDnsConfigs = @(ConvertFrom-PrivateDnsZoneGroups -ZoneGroups $zoneGroups)
    Assert-True (@(ConvertTo-PrivateDnsRecords -Endpoints @($missing) -ZoneNames $zones).Count -eq 1) 'Existing zone-group metadata must be usable without public DNS'
    $zoneGroups[0].properties.privateDnsZoneConfigs[0].properties.recordSets[0].fqdn = 'different.privatelink.openai.azure.com'
    Assert-Throws { ConvertFrom-PrivateDnsZoneGroups -ZoneGroups $zoneGroups } 'matching A record'
    $zoneGroups[0].properties.provisioningState = 'Updating'
    Assert-Throws { ConvertFrom-PrivateDnsZoneGroups -ZoneGroups $zoneGroups } 'not ready'

    $script:FakeAzureResponse = @{
        state = 'Succeeded'
        outputs = @{
            handoff = @{ value = @{ schemaVersion = 1; phase = 'services'; privateEndpointIds = @('apim-endpoint') } }
            regionalHandoffs = @{ value = @(
                @{ location = 'westus3'; privateEndpointIds = @(1..9 | ForEach-Object { "west-endpoint-$_" }) }
                @{ location = 'centralus'; privateEndpointIds = @(1..9 | ForEach-Object { "central-endpoint-$_" }) }
            ) }
        }
    }
    $mock = @{
        Executable = (Get-Command az -CommandType Application | Select-Object -First 1).Source
        Mode = 'export'
        Response = $script:FakeAzureResponse
    }
    Set-Item Function:\az -Value ({
        if ($args[0] -eq 'bicep') {
            & $mock.Executable @args
            $global:LASTEXITCODE = $LASTEXITCODE
            return
        }
        if ($mock.Mode -ne 'export') { throw "Unexpected Azure service call during local tests: $($args[0]) $($args[1])" }
        $global:LASTEXITCODE = 0
        $mock.Response | ConvertTo-Json -Depth 100
    }.GetNewClosure())
    $mockInstalled = $true
    $export = Join-Path $state 'services.handoff.json'
    & (Join-Path $environmentRoot 'Export-Handoff.ps1') -SubscriptionId 'test' -ResourceGroupName 'test' -DeploymentName 'test' -Path $export | Out-Null
    $handoff = Get-Content $export -Raw | ConvertFrom-Json
    Assert-True ($handoff.privateEndpointIds.Count -eq 19) 'Handoff export lost regional endpoint IDs'
    $mock.Response.state = 'Failed'
    Assert-Throws { & (Join-Path $environmentRoot 'Export-Handoff.ps1') -SubscriptionId 'test' -ResourceGroupName 'test' -DeploymentName 'test' -Path $export } 'Only successful team deployments'
    $mock.Mode = 'local-only'
    Assert-Throws {
        & (Join-Path $environmentRoot 'workload\Deploy-Workload.ps1') -SubscriptionId 'test' -ResourceGroupName 'test' `
            -ParametersFile (Join-Path $environmentRoot 'workload\example.bicepparam') -Phase network -BootstrapApim
    } 'only valid for initial services'
    $oldData = $env:APPGW_CERTIFICATE_DATA
    $oldPassword = $env:APPGW_CERTIFICATE_PASSWORD
    try {
        $env:APPGW_CERTIFICATE_DATA = $null
        $env:APPGW_CERTIFICATE_PASSWORD = $null
        Assert-Throws {
            & (Join-Path $environmentRoot 'workload\Deploy-Workload.ps1') -SubscriptionId 'test' -ResourceGroupName 'test' `
                -ParametersFile (Join-Path $environmentRoot 'workload\example.bicepparam') -StateDirectory $state -Phase activate
        } 'Activation requires'
        $secureParameters = @(Get-ChildItem -LiteralPath $state -File | Where-Object Name -Match '^workload-[0-9a-f]{32}\.parameters\.json$')
        Assert-True ($secureParameters.Count -eq 0) 'Compiled certificate parameters were not cleaned on failure'
    } finally {
        $env:APPGW_CERTIFICATE_DATA = $oldData
        $env:APPGW_CERTIFICATE_PASSWORD = $oldPassword
    }
    Write-Output 'Passed: Bicep/parameter compilation, private-only defaults, DNS ownership/staging, private monitoring/authentication/body-capture controls, WAF scrubbing API shape, DNS conversion failures, and 19-endpoint core handoff export.'
} finally {
    if ($mockInstalled) { Remove-Item Function:\az }
    Get-ChildItem -LiteralPath $state -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
    Remove-Item -LiteralPath $state
}
