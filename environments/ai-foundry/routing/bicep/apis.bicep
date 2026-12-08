param apimName string
param tenantId string
param operatorObjectId string
@description('Region, accountName and endpoint discovered from the two Foundry deployments.')
param backends array

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource authentication 'Microsoft.ApiManagement/service/policies@2024-05-01' = {
  parent: apim
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(
      replace(loadTextContent('authentication-policy.xml'), '{tenant-id}', tenantId),
      '{operator-id}', operatorObjectId
    )
  }
}

resource apis 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for backend in backends: {
  parent: apim
  name: 'inference-${backend.region}'
  properties: {
    displayName: 'Foundry inference - ${backend.region}'
    path: backend.region
    protocols: ['https']
    subscriptionRequired: false
    apiType: 'http'
    serviceUrl: backend.endpoint
  }
  dependsOn: [authentication]
}]

resource operations 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for (backend, i) in backends: {
  parent: apis[i]
  name: 'chat-completions'
  properties: {
    displayName: 'Regional chat completions'
    method: 'POST'
    urlTemplate: '/openai/deployments/routing-demo/chat/completions'
  }
}]

resource policies 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = [for (backend, i) in backends: {
  parent: apis[i]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(
      replace(
        replace(loadTextContent('regional-policy.xml'), '{backend-url}', backend.endpoint),
        '{region}', backend.region
      ),
      '{account-name}', backend.accountName
    )
  }
}]
