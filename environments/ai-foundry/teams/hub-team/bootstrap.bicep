targetScope = 'resourceGroup'

@description('Optional sandbox bootstrap. The normal HubTeam entrypoint continues to use an existing hub.')
param location string = resourceGroup().location
param vnetName string = 'vnet-foundry-hub'
param addressPrefixes string[] = ['10.4.0.0/16']
param inboundSubnetPrefix string = '10.4.0.0/28'
param inboundIpAddress string = '10.4.0.4'
param resolverName string = 'dnsr-foundry-hub'
param spokeVirtualNetworkIds string[] = []

module network '../../../../iac-modules/bicep/vnet/v1/vnet.bicep' = {
  name: 'hub-network'
  params: {
    name: vnetName
    location: location
    addressSpace: addressPrefixes
    subnets: {
      resolver: {
        name: 'snet-dns-inbound'
        addressPrefixes: [inboundSubnetPrefix]
        delegations: [{
          name: 'dns-resolver'
          properties: { serviceName: 'Microsoft.Network/dnsResolvers' }
        }]
      }
    }
  }
}

resource resolver 'Microsoft.Network/dnsResolvers@2025-05-01' = {
  name: resolverName
  location: location
  properties: {
    virtualNetwork: { id: network.outputs.id }
  }
}

resource inbound 'Microsoft.Network/dnsResolvers/inboundEndpoints@2025-05-01' = {
  parent: resolver
  name: 'inbound'
  location: location
  properties: {
    ipConfigurations: [{
      privateIpAllocationMethod: 'Static'
      privateIpAddress: inboundIpAddress
      subnet: { id: network.outputs.subnetIds.resolver }
    }]
  }
}

module hub 'main.bicep' = {
  name: 'hub-dns-and-peerings'
  params: {
    hubVirtualNetworkId: network.outputs.id
    customDnsServerIps: [inbound.properties.ipConfigurations[0].privateIpAddress!]
    spokeVirtualNetworkIds: spokeVirtualNetworkIds
  }
}

output handoff object = hub.outputs.handoff
output resolverId string = resolver.id
output inboundEndpointId string = inbound.id
