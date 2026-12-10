// Role assignments on ONE course resource group (deployed once per RG by main.bicep).
//   id-azlab-deploy : Contributor + Role Based Access Control Administrator, the latter with a
//                     condition: it may only grant/remove the data-plane and helper roles listed below
//   reaper (Logic App MI) : Contributor, to delete expired deployment stacks
targetScope = 'resourceGroup'

param deployerPrincipalId string
param reaperPrincipalId string

var contributor = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
var rbacAdmin = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'

// Roles the pipelines may assign inside the lab (constrained delegation)
var assignable = [
  '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1' // Storage Blob Data Reader
  'ba92f5b4-2d11-453d-a403-e96b0029c9fe' // Storage Blob Data Contributor
  '4d97b98b-1d4f-4787-a291-c67834d212e7' // Network Contributor
  '4a9ae827-6dc8-4573-8ac7-8239d42aa03f' // Tag Contributor
  '749f88d5-cbae-40b8-bcfc-e573ddc772fa' // Monitoring Contributor
  '92aaf0da-9dab-42b6-94a3-d43ce8d16293' // Log Analytics Contributor
  '3913510d-42f4-4e42-8a64-420c390055eb' // Monitoring Metrics Publisher
  '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
]
var roleList = join(assignable, ', ')
var condition = '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${roleList}})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${roleList}}))'

resource deployerContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, deployerPrincipalId, contributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributor)
    principalId: deployerPrincipalId
    principalType: 'ServicePrincipal'
    description: 'azlab: pipelines deploy the course stacks'
  }
}

resource deployerRbac 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, deployerPrincipalId, rbacAdmin)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', rbacAdmin)
    principalId: deployerPrincipalId
    principalType: 'ServicePrincipal'
    condition: condition
    conditionVersion: '2.0'
    description: 'azlab: pipelines may assign only the listed data-plane/helper roles'
  }
}

resource reaperContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, reaperPrincipalId, contributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributor)
    principalId: reaperPrincipalId
    principalType: 'ServicePrincipal'
    description: 'azlab: TTL reaper deletes expired stacks'
  }
}
