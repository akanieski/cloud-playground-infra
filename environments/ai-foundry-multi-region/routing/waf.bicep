targetScope = 'resourceGroup'

param name string = 'waf-routing-tier'
param location string = 'westus3'

var scrubbedVariables = [
  'RequestHeaderNames'
  'RequestCookieNames'
  'RequestArgNames'
  'RequestPostArgNames'
  'RequestJSONArgNames'
  'RequestIPAddress'
]

resource policy 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2024-05-01' = {
  name: name
  location: location
  properties: {
    policySettings: {
      state: 'Enabled'
      mode: 'Prevention'
      requestBodyCheck: true
      requestBodyInspectLimitInKB: 128
      logScrubbing: {
        state: 'Enabled'
        scrubbingRules: [for variable in scrubbedVariables: {
          state: 'Enabled'
          matchVariable: variable
          selectorMatchOperator: 'EqualsAny'
        }]
      }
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

output id string = policy.id
