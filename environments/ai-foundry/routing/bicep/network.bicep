targetScope = 'resourceGroup'

param location string = 'westus3'
param vnetName string = 'vnet-routing-tier'
param publicIpName string = 'pip-routing-tier'
param dnsLabel string = 'aigw-${uniqueString(subscription().id, resourceGroup().id)}'
param customDnsServers array = []
param addressPrefixes array = ['10.2.0.0/16']
param appGatewaySubnetPrefix string = '10.2.0.0/24'
param apimSubnetPrefix string = '10.2.1.0/24'
param privateEndpointSubnetPrefix string = '10.2.2.0/24'

resource appGatewayNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-routing-appgateway'
  location: location
  properties: {
    securityRules: [
      {
        name: 'Https'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '443'
        }
      }
      {
        name: 'GatewayManager'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'GatewayManager'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '65200-65535'
        }
      }
      {
        name: 'AzureLoadBalancer'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource apimNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-routing-apim-outbound'
  location: location
  properties: {
    securityRules: [
      {
        name: 'KeyVaultDependency'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureKeyVault'
          destinationPortRange: '443'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: vnetName
  location: location
  properties: union({
    addressSpace: {
      addressPrefixes: addressPrefixes
    }
    subnets: [
      {
        name: 'snet-appgateway'
        properties: {
          addressPrefix: appGatewaySubnetPrefix
          networkSecurityGroup: { id: appGatewayNsg.id }
        }
      }
      {
        name: 'snet-apim-outbound'
        properties: {
          addressPrefix: apimSubnetPrefix
          networkSecurityGroup: { id: apimNsg.id }
          delegations: [
            {
              name: 'Microsoft.Web-serverFarms'
              properties: { serviceName: 'Microsoft.Web/serverFarms' }
            }
          ]
        }
      }
      {
        name: 'snet-private-endpoints'
        properties: {
          addressPrefix: privateEndpointSubnetPrefix
          privateEndpointNetworkPolicies: 'Disabled'
        }
      }
    ]
  }, empty(customDnsServers) ? {} : {
    dhcpOptions: { dnsServers: customDnsServers }
  })
}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: publicIpName
  location: location
  sku: { name: 'Standard' }
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: { domainNameLabel: dnsLabel }
  }
}

output vnetId string = vnet.id
output appGatewaySubnetId string = '${vnet.id}/subnets/snet-appgateway'
output apimSubnetId string = '${vnet.id}/subnets/snet-apim-outbound'
output privateEndpointSubnetId string = '${vnet.id}/subnets/snet-private-endpoints'
output publicIpId string = publicIp.id
output hostname string = publicIp.properties.dnsSettings.fqdn
