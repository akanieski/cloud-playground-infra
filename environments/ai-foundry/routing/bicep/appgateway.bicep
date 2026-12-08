targetScope = 'resourceGroup'

param location string = 'westus3'
param name string = 'agw-routing-tier'
param subnetId string
param publicIpId string
param publicHostname string
param apimHostname string
@secure()
param certificateData string
@secure()
param certificatePassword string

resource waf 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2024-05-01' = {
  name: 'waf-routing-tier'
  location: location
  properties: {
    policySettings: {
      state: 'Enabled'
      mode: 'Prevention'
      requestBodyCheck: true
    }
    managedRules: {
      managedRuleSets: [
        {
          ruleSetType: 'OWASP'
          ruleSetVersion: '3.2'
        }
      ]
    }
  }
}

var gatewayId = resourceId('Microsoft.Network/applicationGateways', name)
var reference = {
  frontend: '${gatewayId}/frontendIPConfigurations/public'
  port: '${gatewayId}/frontendPorts/https'
  certificate: '${gatewayId}/sslCertificates/demo'
  listener: '${gatewayId}/httpListeners/https'
  pool: '${gatewayId}/backendAddressPools/apim'
  settings: '${gatewayId}/backendHttpSettingsCollection/apim-https'
  probe: '${gatewayId}/probes/apim-health'
}

resource gateway 'Microsoft.Network/applicationGateways@2024-05-01' = {
  name: name
  location: location
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
    }
    autoscaleConfiguration: {
      minCapacity: 1
      maxCapacity: 2
    }
    enableHttp2: true
    globalConfiguration: {
      enableRequestBuffering: true
      enableResponseBuffering: false
    }
    firewallPolicy: { id: waf.id }
    sslPolicy: {
      policyType: 'Predefined'
      policyName: 'AppGwSslPolicy20220101S'
    }
    gatewayIPConfigurations: [
      {
        name: 'appgateway'
        properties: { subnet: { id: subnetId } }
      }
    ]
    frontendIPConfigurations: [
      {
        name: 'public'
        properties: { publicIPAddress: { id: publicIpId } }
      }
    ]
    frontendPorts: [
      {
        name: 'https'
        properties: { port: 443 }
      }
    ]
    sslCertificates: [
      {
        name: 'demo'
        properties: {
          data: certificateData
          password: certificatePassword
        }
      }
    ]
    httpListeners: [
      {
        name: 'https'
        properties: {
          frontendIPConfiguration: { id: reference.frontend }
          frontendPort: { id: reference.port }
          protocol: 'Https'
          hostName: publicHostname
          requireServerNameIndication: true
          sslCertificate: { id: reference.certificate }
        }
      }
    ]
    backendAddressPools: [
      {
        name: 'apim'
        properties: {
          backendAddresses: [{ fqdn: apimHostname }]
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: 'apim-https'
        properties: {
          port: 443
          protocol: 'Https'
          cookieBasedAffinity: 'Disabled'
          pickHostNameFromBackendAddress: true
          requestTimeout: 120
          probe: { id: reference.probe }
        }
      }
    ]
    probes: [
      {
        name: 'apim-health'
        properties: {
          protocol: 'Https'
          path: '/status-0123456789abcdef'
          pickHostNameFromBackendHttpSettings: true
          interval: 30
          timeout: 15
          unhealthyThreshold: 3
          match: { statusCodes: ['200'] }
        }
      }
    ]
    requestRoutingRules: [
      {
        name: 'apim'
        properties: {
          priority: 100
          ruleType: 'Basic'
          httpListener: { id: reference.listener }
          backendAddressPool: { id: reference.pool }
          backendHttpSettings: { id: reference.settings }
        }
      }
    ]
  }
}

output endpoint string = 'https://${publicHostname}'
output id string = gateway.id
