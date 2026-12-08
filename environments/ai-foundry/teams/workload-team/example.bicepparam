using './main.bicep'

param phase = 'network'
// Choose a short, globally unique prefix for Foundry, Storage, Cosmos and Search.
param baseName = 'fndry01'
param environment = 'dev'
param hubVirtualNetworkId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-connectivity/providers/Microsoft.Network/virtualNetworks/vnet-hub'
param customDnsServerIps = ['10.100.0.4', '10.100.0.5']
param publisherEmail = 'platform@example.com'
param tenantId = '00000000-0000-0000-0000-000000000000'
param operatorObjectId = '00000000-0000-0000-0000-000000000000'
param regions = [
  {
    location: 'westus3'
    networkResourceGroupName: 'rg-foundry-network-dev-westus3'
    workloadResourceGroupName: 'rg-foundry-workload-dev-westus3'
    vnetName: 'vnet-foundry-dev-westus3'
    addressPrefixes: ['10.0.0.0/16']
    subnetAddressPrefixes: {
      cognitive_pep: ['10.0.1.0/24']
      storage_pep: ['10.0.2.0/24']
      cosmos_pep: ['10.0.3.0/24']
      search_pep: ['10.0.4.0/24']
      agent: ['10.0.10.0/24']
    }
  }
  {
    location: 'centralus'
    networkResourceGroupName: 'rg-foundry-network-dev-centralus'
    workloadResourceGroupName: 'rg-foundry-workload-dev-centralus'
    vnetName: 'vnet-foundry-dev-centralus'
    addressPrefixes: ['10.3.0.0/16']
    subnetAddressPrefixes: {
      cognitive_pep: ['10.3.1.0/24']
      storage_pep: ['10.3.2.0/24']
      cosmos_pep: ['10.3.3.0/24']
      search_pep: ['10.3.4.0/24']
      agent: ['10.3.10.0/24']
    }
  }
]

// The runner requires these for activate, then removes compiled secret parameters.
param certificateData = readEnvironmentVariable('APPGW_CERTIFICATE_DATA', '')
param certificatePassword = readEnvironmentVariable('APPGW_CERTIFICATE_PASSWORD', '')
