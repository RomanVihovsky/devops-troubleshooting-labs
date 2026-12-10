// azure-labs bootstrap - the one subscription-scoped deployment, run once by the learner (Owner):
//   ./lab bootstrap  ->  az stack sub create --name azlab-bootstrap ... (this file)
// Creates the lab resource groups, the platform services, the deployer identity, scoped role
// assignments and the monthly budget. Everything else in the course deploys at resource-group scope.
targetScope = 'subscription'

@description('Region for every lab resource (set by ./lab init).')
param location string

@description('Mail address for budget and alert notifications (tenant-specific input, ./lab init).')
param alertEmail string

@description('Monthly budget, in the billing currency of the subscription.')
@minValue(10)
param budgetAmount int = 60

@description('First day of the current month, yyyy-MM-01 (budgets start on a month boundary).')
param budgetStartDate string

@description('Create the budget. Some offer types do not support budgets; ./lab bootstrap --no-budget.')
param createBudget bool = true

@description('Short names of the lab resource groups (rg-azlab-<name>).')
param rgShortNames array = ['platform', 'net', 'app-dev', 'app-test', 'edge', 'data', 'policy', 'spike']

var tags = { 'azlab:managed': 'true' }
var suffix = uniqueString(subscription().id, 'azlab')
var labRgNames = [for n in rgShortNames: 'rg-azlab-${n}']

resource rgs 'Microsoft.Resources/resourceGroups@2025-04-01' = [
  for n in rgShortNames: {
    name: 'rg-azlab-${n}'
    location: location
    tags: union(tags, { 'azlab:lifecycle': n == 'platform' ? 'persistent' : 'course' })
  }
]

module platform 'platform.bicep' = {
  name: 'azlab-platform'
  scope: resourceGroup('rg-azlab-platform')
  dependsOn: [rgs]
  params: {
    location: location
    alertEmail: alertEmail
    suffix: suffix
    tags: tags
    labResourceGroups: filter(labRgNames, x => x != 'rg-azlab-platform')
  }
}

// Deployer (pipelines) and reaper get Contributor on the course RGs only - never on the subscription.
module access 'rg-access.bicep' = [
  for n in filter(rgShortNames, x => x != 'platform'): {
    name: 'azlab-access-${n}'
    scope: resourceGroup('rg-azlab-${n}')
    dependsOn: [rgs]
    params: {
      deployerPrincipalId: platform.outputs.deployerPrincipalId
      reaperPrincipalId: platform.outputs.reaperPrincipalId
    }
  }
]

resource budget 'Microsoft.Consumption/budgets@2026-06-01' = if (createBudget) {
  name: 'budget-azlab'
  properties: {
    category: 'Cost'
    amount: budgetAmount
    timeGrain: 'Monthly'
    timePeriod: { startDate: budgetStartDate }
    notifications: {
      actual50: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 50
        thresholdType: 'Actual'
        contactEmails: [alertEmail]
        contactGroups: [platform.outputs.actionGroupId]
      }
      actual80: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 80
        thresholdType: 'Actual'
        contactEmails: [alertEmail]
        contactGroups: [platform.outputs.actionGroupId]
      }
      actual100: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: [alertEmail]
        contactGroups: [platform.outputs.actionGroupId]
      }
      forecast100: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: [alertEmail]
        contactGroups: [platform.outputs.actionGroupId]
      }
    }
  }
}

output suffix string = suffix
output workspaceId string = platform.outputs.workspaceId
output workspaceCustomerId string = platform.outputs.workspaceCustomerId
output actionGroupId string = platform.outputs.actionGroupId
output deployerId string = platform.outputs.deployerId
output deployerClientId string = platform.outputs.deployerClientId
output deployerPrincipalId string = platform.outputs.deployerPrincipalId
output reaperId string = platform.outputs.reaperId
