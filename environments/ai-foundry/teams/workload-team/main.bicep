targetScope = 'resourceGroup'

type RegionalNetwork = {
  location: string
  networkResourceGroupName: string
  workloadResourceGroupName: string
  vnetName: string
  addressPrefixes: string[]
  subnetAddressPrefixes: {
    cognitive_pep: string[]
    storage_pep: string[]
    cosmos_pep: string[]
    search_pep: string[]
    agent: string[]
  }
}

@allowed(['network', 'services', 'activate'])
param phase string
param baseName string = 'ai-foundry'
param environment string = 'dev'
@minLength(2)
param regions RegionalNetwork[]
param hubVirtualNetworkId string
@minLength(1)
param customDnsServerIps string[]
param routingLocation string = 'westus3'
param routingVnetName string = 'vnet-routing-tier'
param routingAddressPrefixes array = ['10.2.0.0/16']
param appGatewaySubnetPrefix string = '10.2.0.0/24'
param apimSubnetPrefix string = '10.2.1.0/24'
param privateEndpointSubnetPrefix string = '10.2.2.0/24'
param apimName string = 'apim-foundry-${uniqueString(subscription().id, resourceGroup().id)}'
param publisherEmail string
param tenantId string
param operatorObjectId string
param miniRegion string = 'westus3'
param nanoRegion string = 'centralus'
@description('Private-only by default, with no public IP rules or trusted-service bypasses. Keep false on redeploy; true is an explicit legacy lab opt-in outside the private-only architecture.')
param enablePublicNetworkAccess bool = false
param deployerIp string = ''
@description('Explicit first-creation opt-in only. Never needed when rerunning services after APIM activation.')
param bootstrapApimPublicAccess bool = false
@secure()
param certificateData string = ''
@secure()
param certificatePassword string = ''

var regionalVnetIds = [for region in regions: resourceId(subscription().subscriptionId, region.networkResourceGroupName, 'Microsoft.Network/virtualNetworks', region.vnetName)]
var routingVnetId = resourceId('Microsoft.Network/virtualNetworks', routingVnetName)
var backends = [for region in regions: {
  region: region.location
  accountName: 'ais-${baseName}-${environment}-${region.location}'
  endpoint: 'https://cog-acc-${baseName}-${environment}-${region.location}.openai.azure.com'
}]
var miniBackend = first(filter(backends, backend => backend.region == miniRegion))
var nanoBackend = first(filter(backends, backend => backend.region == nanoRegion))
var nanoWorkloadGroup = first(filter(regions, region => region.location == nanoRegion)).workloadResourceGroupName

module regionalNetworks '../../base/bicep/main.bicep' = [for region in regions: if (phase == 'network') {
  name: 'team-network-${region.location}'
  scope: resourceGroup(region.networkResourceGroupName)
  params: {
    baseName: baseName
    environment: environment
    location: region.location
    vnetName: region.vnetName
    vnetAddressSpace: region.addressPrefixes
    subnetAddressPrefixes: region.subnetAddressPrefixes
    customDnsServers: customDnsServerIps
    managePrivateDnsZones: false
  }
}]

module routingNetwork '../../routing/bicep/network.bicep' = if (phase == 'network') {
  name: 'team-routing-network'
  params: {
    location: routingLocation
    vnetName: routingVnetName
    addressPrefixes: routingAddressPrefixes
    appGatewaySubnetPrefix: appGatewaySubnetPrefix
    apimSubnetPrefix: apimSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
    customDnsServers: customDnsServerIps
  }
}

module regionalPeerings '../shared/peerings.bicep' = [for region in regions: if (phase == 'network') {
  name: 'team-peerings-${region.location}'
  scope: resourceGroup(region.networkResourceGroupName)
  params: {
    vnetName: region.vnetName
    remoteVirtualNetworkIds: [hubVirtualNetworkId, routingVnetId]
  }
  dependsOn: [regionalNetworks, routingNetwork]
}]

module routingPeerings '../shared/peerings.bicep' = if (phase == 'network') {
  name: 'team-routing-peerings'
  params: {
    vnetName: routingVnetName
    remoteVirtualNetworkIds: concat([hubVirtualNetworkId], regionalVnetIds)
  }
  dependsOn: [regionalNetworks, routingNetwork]
}

module services '../../workload/bicep/main.bicep' = [for region in regions: if (phase == 'services') {
  name: 'team-services-${region.location}'
  scope: resourceGroup(region.workloadResourceGroupName)
  params: {
    baseName: baseName
    environment: environment
    location: region.location
    baseResourceGroupName: region.networkResourceGroupName
    vnetName: region.vnetName
    managePrivateDnsZoneGroups: false
    deployFoundryProject: false
    enablePublicNetworkAccess: enablePublicNetworkAccess
    deployerIp: deployerIp
  }
}]

module apimService '../../routing/bicep/apim.bicep' = if (phase == 'services' || phase == 'activate') {
  name: 'team-routing-apim'
  params: {
    location: routingLocation
    name: apimName
    publisherEmail: publisherEmail
    routingVnetId: routingVnetId
    outboundSubnetId: '${routingVnetId}/subnets/snet-apim-outbound'
    privateEndpointSubnetId: '${routingVnetId}/subnets/snet-private-endpoints'
    bootstrapPublicAccess: phase == 'services' && bootstrapApimPublicAccess
    managePrivateDnsZone: false
  }
}

module bootstrapAuthorization '../../routing/bicep/apis.bicep' = if (phase == 'services') {
  name: 'team-routing-authorization'
  params: {
    apimName: apimService!.outputs.name
    tenantId: tenantId
    operatorObjectId: operatorObjectId
    backends: []
  }
}

module projects 'project.bicep' = [for region in regions: if (phase == 'activate') {
  name: 'team-project-${region.location}'
  scope: resourceGroup(region.workloadResourceGroupName)
  params: {
    baseName: baseName
    environment: environment
    location: region.location
  }
}]

module backendAccess '../../routing/bicep/backend-access.bicep' = [for region in regions: if (phase == 'activate') {
  name: 'team-gateway-access-${region.location}'
  scope: resourceGroup(region.workloadResourceGroupName)
  params: {
    accountName: 'ais-${baseName}-${environment}-${region.location}'
    apimPrincipalId: apimService!.outputs.principalId
  }
}]

module miniModels '../../routing/bicep/model.bicep' = [for region in regions: if (phase == 'activate') {
  name: 'team-mini-${region.location}'
  scope: resourceGroup(region.workloadResourceGroupName)
  params: {
    accountName: 'ais-${baseName}-${environment}-${region.location}'
  }
}]

module nanoModel '../../routing/bicep/model.bicep' = if (phase == 'activate') {
  name: 'team-nano-${nanoRegion}'
  scope: resourceGroup(nanoWorkloadGroup)
  params: {
    accountName: nanoBackend.accountName
    name: 'routing-nano'
    modelName: 'gpt-5.4-nano'
    modelVersion: '2026-03-17'
  }
}

module regionalApis '../../routing/bicep/apis.bicep' = if (phase == 'activate') {
  name: 'team-regional-apis'
  params: {
    apimName: apimService!.outputs.name
    tenantId: tenantId
    operatorObjectId: operatorObjectId
    backends: backends
  }
  dependsOn: [backendAccess, miniModels]
}

module modelRouting '../../routing/bicep/model-routing.bicep' = if (phase == 'activate') {
  name: 'team-model-routing'
  params: {
    apimName: apimService!.outputs.name
    mini: union(miniBackend, { model: 'gpt-5-mini', deploymentName: 'routing-demo' })
    nano: union(nanoBackend, { model: 'gpt-5.4-nano', deploymentName: 'routing-nano' })
  }
  dependsOn: [regionalApis, nanoModel]
}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' existing = {
  name: 'pip-routing-tier'
}

module appGateway '../../routing/bicep/appgateway.bicep' = if (phase == 'activate') {
  name: 'team-appgateway'
  params: {
    location: routingLocation
    subnetId: '${routingVnetId}/subnets/snet-appgateway'
    publicIpId: publicIp.id
    publicHostname: publicIp.properties.dnsSettings.fqdn
    apimHostname: apimService!.outputs.hostname
    certificateData: certificateData
    certificatePassword: certificatePassword
  }
  dependsOn: [modelRouting]
}

output handoff object = union({
  schemaVersion: 1
  phase: phase
  hubVirtualNetworkId: hubVirtualNetworkId
  spokeVirtualNetworkIds: concat(regionalVnetIds, [routingVnetId])
}, phase == 'services' ? {
  privateEndpointIds: [apimService!.outputs.privateEndpointId]
} : {}, phase == 'activate' ? {
  gatewayEndpoint: appGateway!.outputs.endpoint
} : {})

output regionalHandoffs array = [for (region, i) in regions: union({
  location: region.location
}, phase == 'services' ? {
  privateEndpointIds: services[i]!.outputs.privateEndpointIds
} : {}, phase == 'activate' ? {
  projectEndpoint: projects[i]!.outputs.endpoint
} : {})]
