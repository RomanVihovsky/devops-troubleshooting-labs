// Platform services in rg-azlab-platform: kept for the whole course, near-zero cost.
//   law-azlab-<sfx>    Log Analytics, 30-day retention, 0.2 GB/day cap (cost guardrail)
//   ag-azlab           action group: mail to the learner
//   id-azlab-deploy    user-assigned identity for the Azure DevOps federated service connection
//   logic-azlab-reaper hourly: deletes expired deployment stacks (tag azlab:expires) in the lab RGs
targetScope = 'resourceGroup'

param location string
param alertEmail string
param suffix string
param tags object
@description('Course resource groups the reaper sweeps (it holds Contributor on each).')
param labResourceGroups array

var readerRoleId = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'

resource law 'Microsoft.OperationalInsights/workspaces@2025-02-01' = {
  name: 'law-azlab-${suffix}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    workspaceCapping: { dailyQuotaGb: json('0.2') }
    features: { enableLogAccessUsingOnlyResourcePermissions: true }
  }
}

resource ag 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-azlab'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'azlab'
    enabled: true
    emailReceivers: [
      { name: 'learner', emailAddress: alertEmail, useCommonAlertSchema: true }
    ]
  }
}

resource deployer 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-azlab-deploy'
  location: location
  tags: tags
}

// Pipelines read platform resources (workspace, action group) but never change them.
resource deployerReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, deployer.id, readerRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', readerRoleId)
    principalId: deployer.properties.principalId
    principalType: 'ServicePrincipal'
    description: 'azlab: pipelines read the platform RG'
  }
}

resource reaper 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-azlab-reaper'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    definition: loadJsonContent('reaper.workflow.json')
    parameters: {
      subscriptionId: { value: subscription().subscriptionId }
      resourceGroups: { value: labResourceGroups }
    }
  }
}

output workspaceId string = law.id
output workspaceCustomerId string = law.properties.customerId
output actionGroupId string = ag.id
output deployerId string = deployer.id
output deployerClientId string = deployer.properties.clientId
output deployerPrincipalId string = deployer.properties.principalId
output reaperId string = reaper.id
output reaperPrincipalId string = reaper.identity.principalId
