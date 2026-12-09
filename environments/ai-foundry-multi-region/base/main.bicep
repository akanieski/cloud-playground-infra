// Regional networking building block, invoked by workload/main.bicep.
// The orchestrator supplies hub DNS and disables standalone DNS-zone creation.

targetScope = 'resourceGroup'

// ----------------------------------------------------------------------------
// Parameters
// ----------------------------------------------------------------------------

@description('Short project identifier used as a prefix for derived names.')
param baseName string = 'ai-foundry'

@description('Environment suffix (e.g. dev / prod).')
param environment string = 'dev'

@description('Azure region for the VNet + every regional resource. `westus3` is on Microsoft\'s list of Foundry Agent Service regions that support the private-networking Standard Setup, has 3 availability zones, and has broad Azure OpenAI model coverage.')
param location string = 'westus3'

@description('VNet name. Leave blank to use the convention vnet-<baseName>-<environment>-<location>.')
param vnetName string = ''

@description('VNet address space CIDR blocks.')
param vnetAddressSpace array = ['10.0.0.0/16']

@description('Create lab-owned DNS zones. Disable for HubTeam-owned central DNS.')
param managePrivateDnsZones bool = true

@description('Existing custom DNS server IPs supplied by the HubTeam.')
param customDnsServers array = []

@description('CIDRs for each subnet. Override together with vnetAddressSpace for non-overlapping regional networks.')
param subnetAddressPrefixes object = {
  cognitive_pep: ['10.0.1.0/24']
  storage_pep: ['10.0.2.0/24']
  cosmos_pep: ['10.0.3.0/24']
  search_pep: ['10.0.4.0/24']
  agent: ['10.0.10.0/24']
}

@description('Tags applied to every resource.')
param tags object = {
  environment: 'dev'
  workload: 'ai-foundry'
  stack: 'base'
  managed_by: 'bicep'
}

// ----------------------------------------------------------------------------
// Locals
// ----------------------------------------------------------------------------

var effectiveVnetName = empty(vnetName) ? 'vnet-${baseName}-${environment}-${location}' : vnetName

var cognitiveDnsZones = [
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
]

var storageDnsZones = [
  'privatelink.blob.${az.environment().suffixes.storage}'
  'privatelink.file.${az.environment().suffixes.storage}'
  'privatelink.queue.${az.environment().suffixes.storage}'
  'privatelink.table.${az.environment().suffixes.storage}'
  'privatelink.dfs.${az.environment().suffixes.storage}'
  'privatelink.web.${az.environment().suffixes.storage}'
]

var cosmosDnsZone = 'privatelink.documents.azure.com'
var searchDnsZone = 'privatelink.search.windows.net'

// Subnet map -- key = logical name used in outputs; value.name = Azure name.
var subnets = {
  cognitive_pep: {
    name: 'snet-cognitive-${baseName}-${environment}'
    addressPrefixes: subnetAddressPrefixes.cognitive_pep
  }
  storage_pep: {
    name: 'snet-storage-${baseName}-${environment}'
    addressPrefixes: subnetAddressPrefixes.storage_pep
  }
  cosmos_pep: {
    name: 'snet-cosmos-${baseName}-${environment}'
    addressPrefixes: subnetAddressPrefixes.cosmos_pep
  }
  search_pep: {
    name: 'snet-search-${baseName}-${environment}'
    addressPrefixes: subnetAddressPrefixes.search_pep
  }
  agent: {
    name: 'snet-agent-${baseName}-${environment}'
    addressPrefixes: subnetAddressPrefixes.agent
    delegations: [
      {
        name: 'Microsoft.App/environments'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

// ----------------------------------------------------------------------------
// Modules
// ----------------------------------------------------------------------------

module vnet '../modules/vnet/v1/vnet.bicep' = {
  name: 'deploy-vnet'
  params: {
    name: effectiveVnetName
    location: location
    addressSpace: vnetAddressSpace
    dnsServers: customDnsServers
    subnets: subnets
    tags: tags
  }
}

module cognitiveZones '../../../iac-modules/bicep/private_dns_zone/v1/dns_zone.bicep' = [for zone in cognitiveDnsZones: if (managePrivateDnsZones) {
  name: 'deploy-dns-${replace(zone, '.', '-')}'
  params: {
    zoneName: zone
    vnetId: vnet.outputs.id
    tags: tags
  }
}]

module storageZones '../../../iac-modules/bicep/private_dns_zone/v1/dns_zone.bicep' = [for zone in storageDnsZones: if (managePrivateDnsZones) {
  name: 'deploy-dns-${replace(zone, '.', '-')}'
  params: {
    zoneName: zone
    vnetId: vnet.outputs.id
    tags: tags
  }
}]

module cosmosZone '../../../iac-modules/bicep/private_dns_zone/v1/dns_zone.bicep' = if (managePrivateDnsZones) {
  name: 'deploy-dns-${replace(cosmosDnsZone, '.', '-')}'
  params: {
    zoneName: cosmosDnsZone
    vnetId: vnet.outputs.id
    tags: tags
  }
}

module searchZone '../../../iac-modules/bicep/private_dns_zone/v1/dns_zone.bicep' = if (managePrivateDnsZones) {
  name: 'deploy-dns-${replace(searchDnsZone, '.', '-')}'
  params: {
    zoneName: searchDnsZone
    vnetId: vnet.outputs.id
    tags: tags
  }
}

// ----------------------------------------------------------------------------
// Outputs
// ----------------------------------------------------------------------------

output vnetId string = vnet.outputs.id
output vnetName string = vnet.outputs.name
output subnetIds object = vnet.outputs.subnetIds
output subnetNames object = vnet.outputs.subnetNames
