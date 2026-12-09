targetScope = 'resourceGroup'

param location string = 'westus3'
param name string = 'aci-foundry-monitor-verify'
param vnetName string = 'vnet-routing-tier'
param subnetPrefix string
param dnsServerIp string
param workspaceName string
param workspaceCustomerId string
param expectedDns object
@minLength(1)
param expectedAccounts string[]
param notBefore string

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: vnetName
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
}

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${name}'
  location: location
}

resource reader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(workspace.id, identity.id, 'Log Analytics Reader')
  scope: workspace
  properties: {
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '73c42c96-874c-492b-b04d-ab87d138a893')
  }
}

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${name}'
  location: location
  properties: {
    securityRules: [{
      name: 'deny-inbound'
      properties: {
        priority: 100
        access: 'Deny'
        direction: 'Inbound'
        protocol: '*'
        sourcePortRange: '*'
        destinationPortRange: '*'
        sourceAddressPrefix: '*'
        destinationAddressPrefix: '*'
      }
    }, {
      name: 'deny-platform-dns-fallback'
      properties: {
        priority: 110
        access: 'Deny'
        direction: 'Outbound'
        protocol: '*'
        sourcePortRange: '*'
        destinationPortRange: '*'
        sourceAddressPrefix: '*'
        destinationAddressPrefix: 'AzurePlatformDNS'
      }
    }]
  }
}

resource subnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnet
  name: 'snet-monitor-validation'
  properties: {
    addressPrefix: subnetPrefix
    networkSecurityGroup: { id: nsg.id }
    delegations: [{
      name: 'containers'
      properties: { serviceName: 'Microsoft.ContainerInstance/containerGroups' }
    }]
  }
}

resource probe 'Microsoft.ContainerInstance/containerGroups@2023-05-01' = {
  name: name
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${identity.id}': {} }
  }
  properties: {
    osType: 'Linux'
    restartPolicy: 'Never'
    subnetIds: [{ id: subnet.id }]
    dnsConfig: { nameServers: [dnsServerIp] }
    containers: [{
      name: 'verify'
      properties: {
        image: 'mcr.microsoft.com/azure-cli:azurelinux3.0'
        command: [
          '/bin/sh'
          '-c'
          'echo ${base64(loadTextContent('monitor-probe.py'))} | base64 -d > /tmp/probe.py && python3 -u /tmp/probe.py'
        ]
        resources: {
          requests: { cpu: 1, memoryInGB: 2 }
        }
        environmentVariables: [
          { name: 'IDENTITY_CLIENT_ID', value: identity.properties.clientId }
          { name: 'WORKSPACE_CUSTOMER_ID', value: workspaceCustomerId }
          { name: 'EXPECTED_DNS', value: string(expectedDns) }
          { name: 'EXPECTED_ACCOUNTS', value: string(expectedAccounts) }
          { name: 'NOT_BEFORE', value: notBefore }
        ]
      }
    }]
  }
  dependsOn: [reader]
}

output cleanup object = {
  containerId: probe.id
  subnetId: subnet.id
  networkSecurityGroupId: nsg.id
  roleAssignmentId: reader.id
  identityId: identity.id
}
