targetScope = 'resourceGroup'

@allowed(['services', 'activate'])
@description('Create private monitoring first; activate loggers only after HubTeam registers and verifies endpoint DNS.')
param phase string
param location string = 'westus3'
param workspaceName string = 'log-foundry-${uniqueString(resourceGroup().id)}'
param applicationInsightsName string = 'appi-foundry-${uniqueString(resourceGroup().id)}'
param privateLinkScopeName string = 'ampls-foundry-${uniqueString(resourceGroup().id)}'
param privateEndpointName string = 'pe-foundry-monitoring'
param privateEndpointSubnetId string
param hubVirtualNetworkId string
param apimName string
param appGatewayName string = 'agw-routing-tier'
param wafPolicyName string = 'waf-routing-tier'
@minLength(1)
param regions {
  location: string
  workloadResourceGroupName: string
  accountName: string
}[]
@minValue(30)
@maxValue(730)
param retentionInDays int = 30

module foundation 'resources.bicep' = if (phase == 'services') {
  name: 'monitoring-services'
  params: {
    location: location
    workspaceName: workspaceName
    applicationInsightsName: applicationInsightsName
    privateLinkScopeName: privateLinkScopeName
    privateEndpointName: privateEndpointName
    privateEndpointSubnetId: privateEndpointSubnetId
    apimName: apimName
    retentionInDays: retentionInDays
  }
}

module gateway 'gateway.bicep' = if (phase == 'activate') {
  name: 'monitoring-gateway'
  params: {
    location: location
    workspaceName: workspaceName
    applicationInsightsName: applicationInsightsName
    apimName: apimName
    appGatewayName: appGatewayName
    wafPolicyName: wafPolicyName
  }
}

module regionalDiagnostics 'foundry.bicep' = [for region in regions: if (phase == 'activate') {
  name: 'monitoring-${region.location}'
  scope: resourceGroup(region.workloadResourceGroupName)
  params: {
    accountName: region.accountName
    workspaceId: resourceId('Microsoft.OperationalInsights/workspaces', workspaceName)
  }
}]

output handoff object = phase == 'services' ? {
  schemaVersion: 1
  phase: 'services'
  hubVirtualNetworkId: hubVirtualNetworkId
  spokeVirtualNetworkIds: [first(split(privateEndpointSubnetId, '/subnets/'))]
  privateEndpointIds: [foundation!.outputs.privateEndpointId]
} : {
  schemaVersion: 1
  phase: 'activate'
  workspaceId: resourceId('Microsoft.OperationalInsights/workspaces', workspaceName)
  applicationInsightsId: resourceId('Microsoft.Insights/components', applicationInsightsName)
}
