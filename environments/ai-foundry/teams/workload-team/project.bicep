param baseName string
param environment string
param location string

var storageName = replace(toLower('st${baseName}${environment}${location}'), '-', '')

resource cognitive 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: 'ais-${baseName}-${environment}-${location}'
}
resource storage 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageName
}
resource cosmos 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' existing = {
  name: 'cosmos-${baseName}-${environment}-${location}'
}
resource search 'Microsoft.Search/searchServices@2024-06-01-preview' existing = {
  name: 'srch-${baseName}-${environment}-${location}'
}

module project '../../../../iac-modules/bicep/foundry_project/v1/foundry_project.bicep' = {
  name: 'activate-foundry-project'
  params: {
    baseName: baseName
    environment: environment
    location: location
    cognitiveAccountName: cognitive.name
    storageAccountName: storage.name
    storageBlobEndpoint: storage.properties.primaryEndpoints.blob
    cosmosAccountName: cosmos.name
    cosmosDbDocumentEndpoint: cosmos.properties.documentEndpoint
    aiSearchName: search.name
    aiSearchEndpoint: 'https://${search.name}.search.windows.net'
    enableCapabilityHost: true
  }
}

output endpoint string = 'https://${cognitive.properties.customSubDomainName}.services.ai.azure.com/api/projects/${project.outputs.projectName}'
