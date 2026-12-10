// Phase 0 gate (d): Front Door Premium -> App Service B1 origin over Private Link.
// Open question from PLAN §12: does a Basic (B1) plan work as an AFD Private Link origin?
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param suffix string
@description('App Service plan SKU under test (B1 first; P0v3 is the fallback).')
param planSku string = 'B1'

var tags = { 'azlab:managed': 'true', 'azlab:gate': 'edge' }

resource plan 'Microsoft.Web/serverfarms@2025-03-01' = {
  name: 'asp-spike-${toLower(planSku)}'
  location: location
  tags: tags
  kind: 'linux'
  sku: { name: planSku }
  properties: { reserved: true }
}

resource app 'Microsoft.Web/sites@2025-03-01' = {
  name: 'app-azlab-spike-${suffix}'
  location: location
  tags: tags
  kind: 'app,linux'
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    publicNetworkAccess: 'Disabled'
    siteConfig: { linuxFxVersion: 'PYTHON|3.12', minTlsVersion: '1.2', ftpsState: 'Disabled' }
  }
}

resource profile 'Microsoft.Cdn/profiles@2025-04-15' = {
  name: 'afd-azlab-spike-${suffix}'
  location: 'global'
  tags: tags
  sku: { name: 'Premium_AzureFrontDoor' }
  properties: { originResponseTimeoutSeconds: 60 }
}

resource endpoint 'Microsoft.Cdn/profiles/afdEndpoints@2025-04-15' = {
  parent: profile
  name: 'ep-spike-${take(suffix, 8)}'
  location: 'global'
  properties: { enabledState: 'Enabled' }
}

resource originGroup 'Microsoft.Cdn/profiles/originGroups@2025-04-15' = {
  parent: profile
  name: 'og-app'
  properties: {
    loadBalancingSettings: { sampleSize: 4, successfulSamplesRequired: 3, additionalLatencyInMilliseconds: 50 }
    healthProbeSettings: { probePath: '/', probeRequestType: 'HEAD', probeProtocol: 'Https', probeIntervalInSeconds: 30 }
    sessionAffinityState: 'Disabled'
  }
}

resource origin 'Microsoft.Cdn/profiles/originGroups/origins@2025-04-15' = {
  parent: originGroup
  name: 'app-v1'
  properties: {
    hostName: app.properties.defaultHostName
    originHostHeader: app.properties.defaultHostName
    httpPort: 80
    httpsPort: 443
    priority: 1
    weight: 1000
    enabledState: 'Enabled'
    enforceCertificateNameCheck: true
    sharedPrivateLinkResource: {
      privateLink: { id: app.id }
      groupId: 'sites'
      privateLinkLocation: location
      requestMessage: 'azlab spike: Front Door origin'
    }
  }
}

resource route 'Microsoft.Cdn/profiles/afdEndpoints/routes@2025-04-15' = {
  parent: endpoint
  name: 'rt-default'
  dependsOn: [origin]
  properties: {
    originGroup: { id: originGroup.id }
    supportedProtocols: ['Https']
    patternsToMatch: ['/*']
    forwardingProtocol: 'HttpsOnly'
    linkToDefaultDomain: 'Enabled'
    httpsRedirect: 'Disabled'
    enabledState: 'Enabled'
  }
}

output appId string = app.id
output appHost string = app.properties.defaultHostName
output edgeHost string = endpoint.properties.hostName
