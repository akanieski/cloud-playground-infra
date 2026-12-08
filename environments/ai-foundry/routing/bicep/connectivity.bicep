param routingVnetName string = 'vnet-routing-tier'
@description('Discovered region, networkResourceGroup, vnetName, vnetId, dnsLabel and privateIp for each backend.')
param backends array

resource routingVnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: routingVnetName
}

@batchSize(1)
resource peers 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = [for backend in backends: {
  parent: routingVnet
  name: 'to-${backend.region}'
  properties: {
    remoteVirtualNetwork: { id: backend.vnetId }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}]

module reversePeers 'regional-peer.bicep' = [for backend in backends: {
  name: 'routing-peer-${backend.region}'
  scope: resourceGroup(backend.networkResourceGroup)
  params: {
    regionalVnetName: backend.vnetName
    routingVnetId: routingVnet.id
  }
}]

resource zone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.openai.azure.com'
  location: 'global'
}

resource link 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: zone
  name: 'routing-vnet'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: { id: routingVnet.id }
  }
}

resource records 'Microsoft.Network/privateDnsZones/A@2024-06-01' = [for backend in backends: {
  parent: zone
  name: backend.dnsLabel
  properties: {
    ttl: 60
    aRecords: [{ ipv4Address: backend.privateIp }]
  }
}]
