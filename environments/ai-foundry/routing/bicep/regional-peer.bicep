param regionalVnetName string
param routingVnetId string

resource regional 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: regionalVnetName
}

resource peer 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = {
  parent: regional
  name: 'to-routing-tier'
  properties: {
    remoteVirtualNetwork: { id: routingVnetId }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}
