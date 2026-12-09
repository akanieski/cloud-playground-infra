targetScope = 'resourceGroup'

param location string
param workspaceName string
param applicationInsightsName string
param apimName string
param appGatewayName string
param wafPolicyName string

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
}

resource insights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: applicationInsightsName
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource appGateway 'Microsoft.Network/applicationGateways@2024-05-01' existing = {
  name: appGatewayName
}

module waf '../routing/waf.bicep' = {
  name: 'monitoring-waf-log-scrubbing'
  params: {
    name: wafPolicyName
    location: location
  }
}

resource logger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'foundry-application-insights'
  properties: {
    loggerType: 'applicationInsights'
    resourceId: insights.id
    description: 'Managed-identity request and dependency telemetry; no body capture'
    isBuffered: true
    credentials: {
      connectionString: insights.properties.ConnectionString
      identityClientId: 'SystemAssigned'
    }
  }
}

resource tracing 'Microsoft.ApiManagement/service/diagnostics@2024-05-01' = {
  parent: apim
  name: 'applicationinsights'
  properties: {
    loggerId: logger.id
    alwaysLog: 'allErrors'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    httpCorrelationProtocol: 'W3C'
    verbosity: 'information'
    logClientIp: false
    frontend: {
      request: { body: { bytes: 0 }, headers: [] }
      response: {
        body: { bytes: 0 }
        headers: ['X-Routing-Region', 'X-Routing-Backend', 'X-Routing-Model']
      }
    }
    backend: {
      request: { body: { bytes: 0 }, headers: [] }
      response: { body: { bytes: 0 }, headers: [] }
    }
  }
}

resource apimLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'foundry-observability'
  scope: apim
  properties: {
    workspaceId: workspace.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [{ category: 'GatewayLogs', enabled: true }]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

resource gatewayLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'foundry-observability'
  scope: appGateway
  properties: {
    workspaceId: workspace.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      { category: 'ApplicationGatewayAccessLog', enabled: true }
      { category: 'ApplicationGatewayFirewallLog', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
  dependsOn: [waf]
}
