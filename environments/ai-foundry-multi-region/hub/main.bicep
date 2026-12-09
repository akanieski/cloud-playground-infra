targetScope = 'resourceGroup'

@description('Existing hub VNet. This deployment never PUTs the hub VNet or its subnets.')
param hubVirtualNetworkId string

@description('Existing reachable custom DNS forwarder/resolver IPs, handed to the Workload team.')
@minLength(1)
param customDnsServerIps string[]

@description('Workload network-phase handoff. Empty for initial DNS-zone preparation.')
param spokeVirtualNetworkIds string[] = []

@description('Prepare Azure Monitor private-link DNS before the optional observability activation.')
param enableObservabilityDns bool = false

var zoneNames = concat([
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
  'privatelink.blob.${az.environment().suffixes.storage}'
  'privatelink.file.${az.environment().suffixes.storage}'
  'privatelink.queue.${az.environment().suffixes.storage}'
  'privatelink.table.${az.environment().suffixes.storage}'
  'privatelink.dfs.${az.environment().suffixes.storage}'
  'privatelink.web.${az.environment().suffixes.storage}'
  'privatelink.documents.azure.com'
  'privatelink.search.windows.net'
  'privatelink.azure-api.net'
], enableObservabilityDns ? [
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
] : [])

resource zones 'Microsoft.Network/privateDnsZones@2024-06-01' = [for zoneName in zoneNames: {
  name: zoneName
  location: 'global'
}]

resource hubLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for (zoneName, i) in zoneNames: {
  parent: zones[i]
  name: 'hub-${uniqueString(hubVirtualNetworkId)}'
  location: 'global'
  properties: {
    registrationEnabled: false
    resolutionPolicy: 'Default'
    virtualNetwork: { id: hubVirtualNetworkId }
  }
}]

module hubPeerings 'modules/peerings.bicep' = {
  name: 'hub-peerings-${uniqueString(hubVirtualNetworkId)}'
  scope: resourceGroup(split(hubVirtualNetworkId, '/')[2], split(hubVirtualNetworkId, '/')[4])
  params: {
    vnetName: split(hubVirtualNetworkId, '/')[8]
    remoteVirtualNetworkIds: spokeVirtualNetworkIds
  }
}

var zoneIds = [for (zoneName, i) in zoneNames: zones[i].id]

output handoff object = {
  schemaVersion: 1
  hubVirtualNetworkId: hubVirtualNetworkId
  customDnsServerIps: customDnsServerIps
  dnsSubscriptionId: subscription().subscriptionId
  dnsResourceGroupName: resourceGroup().name
  privateDnsZoneIds: zoneIds
}
