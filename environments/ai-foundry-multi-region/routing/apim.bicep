targetScope = 'resourceGroup'

param location string = 'westus3'
param name string = 'apim-foundry-${uniqueString(subscription().id, resourceGroup().id)}'
param publisherEmail string
param outboundSubnetId string
param privateEndpointSubnetId string
param routingVnetId string
@description('Enable only for initial creation, before the private endpoint exists. Redeploy false after approval.')
param bootstrapPublicAccess bool = false
@description('Keep the lab DNS behavior by default. Disable for HubTeam-managed central DNS.')
param managePrivateDnsZone bool = true

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: name
  location: location
  sku: {
    name: 'StandardV2'
    capacity: 1
  }
  identity: { type: 'SystemAssigned' }
  properties: {
    publisherEmail: publisherEmail
    publisherName: 'Foundry routing proof of concept'
    developerPortalStatus: 'Disabled'
    publicNetworkAccess: bootstrapPublicAccess ? 'Enabled' : 'Disabled'
    virtualNetworkType: 'External'
    virtualNetworkConfiguration: { subnetResourceId: outboundSubnetId }
  }
}

resource zone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (managePrivateDnsZone) {
  name: 'privatelink.azure-api.net'
  location: 'global'
}

resource link 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = if (managePrivateDnsZone) {
  parent: zone
  name: 'routing-vnet'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: { id: routingVnetId }
  }
}

resource endpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: 'pe-routing-apim'
  location: location
  properties: {
    subnet: { id: privateEndpointSubnetId }
    privateLinkServiceConnections: [
      {
        name: 'apim-gateway'
        properties: {
          privateLinkServiceId: apim.id
          groupIds: ['Gateway']
        }
      }
    ]
  }
}

resource zoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = if (managePrivateDnsZone) {
  parent: endpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'apim'
        properties: { privateDnsZoneId: zone.id }
      }
    ]
  }
}

output name string = apim.name
output id string = apim.id
output hostname string = '${apim.name}.azure-api.net'
output principalId string = apim.identity.principalId
output privateEndpointId string = endpoint.id
