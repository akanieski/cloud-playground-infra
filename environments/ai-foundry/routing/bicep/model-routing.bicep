type ModelRoute = {
  model: string
  region: string
  accountName: string
  endpoint: string
  deploymentName: string
}

param apimName string
param mini ModelRoute
param nano ModelRoute

var substitutions = {
  '{mini-model}': mini.model
  '{mini-region}': mini.region
  '{mini-account}': mini.accountName
  '{mini-endpoint}': mini.endpoint
  '{mini-deployment}': mini.deploymentName
  '{nano-model}': nano.model
  '{nano-region}': nano.region
  '{nano-account}': nano.accountName
  '{nano-endpoint}': nano.endpoint
  '{nano-deployment}': nano.deploymentName
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

// Deploy after apis.bicep has installed the service-level Entra policy.
resource api 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: 'inference-model-routing'
  properties: {
    displayName: 'Foundry inference - model routing'
    path: 'openai/v1'
    protocols: ['https']
    subscriptionRequired: false
    apiType: 'http'
  }
}

resource operation 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: api
  name: 'chat-completions'
  properties: {
    displayName: 'Chat completions by model'
    method: 'POST'
    urlTemplate: '/chat/completions'
    request: {
      representations: [{ contentType: 'application/json' }]
    }
  }
}

resource policy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: api
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: reduce(items(substitutions), loadTextContent('model-routing-policy.xml'), (xml, item) => replace(xml, item.key, item.value))
  }
}

output path string = '/openai/v1/chat/completions'
