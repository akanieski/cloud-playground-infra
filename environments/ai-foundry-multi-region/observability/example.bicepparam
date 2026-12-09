using 'main.bicep'

param phase = 'services'
param location = 'westus3'
param workspaceName = 'log-ai-foundry-dev'
param applicationInsightsName = 'appi-ai-foundry-dev'
param privateLinkScopeName = 'ampls-ai-foundry-dev'
param privateEndpointSubnetId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-routing-tier/providers/Microsoft.Network/virtualNetworks/vnet-routing-tier/subnets/snet-private-endpoints'
param hubVirtualNetworkId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub'
param apimName = 'replace-with-existing-apim'
param regions = [
  {
    location: 'westus3'
    workloadResourceGroupName: 'rg-ai-foundry-workload-dev-westus3'
    accountName: 'ais-ai-foundry-dev-westus3'
  }
  {
    location: 'centralus'
    workloadResourceGroupName: 'rg-ai-foundry-workload-dev-centralus'
    accountName: 'ais-ai-foundry-dev-centralus'
  }
]
