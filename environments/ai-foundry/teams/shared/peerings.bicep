param vnetName string
param remoteVirtualNetworkIds string[]

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: vnetName
}

@batchSize(1)
resource peerings 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = [for remoteId in remoteVirtualNetworkIds: {
  parent: vnet
  name: 'to-${uniqueString(remoteId)}'
  properties: {
    remoteVirtualNetwork: { id: remoteId }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}]
