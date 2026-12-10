// Phase 0 gate (e)/(c): Azure Firewall Basic + policy. Measures deploy/delete time and whether the
// firewall may live in a different resource group than its VNet (vnetResourceGroup != this RG).
targetScope = 'resourceGroup'

param location string = resourceGroup().location
@description('Create the VNet in this RG (true) or use an existing one in vnetResourceGroup (false).')
param createVnet bool = true
param vnetResourceGroup string = resourceGroup().name
param vnetName string = 'vnet-spike-fw'

var tags = { 'azlab:managed': 'true', 'azlab:gate': 'fw' }

resource vnet 'Microsoft.Network/virtualNetworks@2026-03-01' = if (createVnet) {
  name: vnetName
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: ['10.251.0.0/16'] }
    subnets: [
      { name: 'AzureFirewallSubnet', properties: { addressPrefix: '10.251.0.0/26' } }
      { name: 'AzureFirewallManagementSubnet', properties: { addressPrefix: '10.251.0.64/26' } }
    ]
  }
}

var fwSubnetId = resourceId(vnetResourceGroup, 'Microsoft.Network/virtualNetworks/subnets', vnetName, 'AzureFirewallSubnet')
var mgmtSubnetId = resourceId(vnetResourceGroup, 'Microsoft.Network/virtualNetworks/subnets', vnetName, 'AzureFirewallManagementSubnet')

resource pip 'Microsoft.Network/publicIPAddresses@2026-03-01' = {
  name: 'pip-afw-spike'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource pipMgmt 'Microsoft.Network/publicIPAddresses@2026-03-01' = {
  name: 'pip-afw-spike-mgmt'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource policy 'Microsoft.Network/firewallPolicies@2026-03-01' = {
  name: 'afwp-spike'
  location: location
  tags: tags
  properties: { sku: { tier: 'Basic' } }
}

resource fw 'Microsoft.Network/azureFirewalls@2026-03-01' = {
  name: 'afw-spike'
  location: location
  tags: tags
  dependsOn: [vnet]
  properties: {
    sku: { name: 'AZFW_VNet', tier: 'Basic' }
    firewallPolicy: { id: policy.id }
    ipConfigurations: [
      { name: 'ipconfig', properties: { subnet: { id: fwSubnetId }, publicIPAddress: { id: pip.id } } }
    ]
    managementIpConfiguration: {
      name: 'mgmt'
      properties: { subnet: { id: mgmtSubnetId }, publicIPAddress: { id: pipMgmt.id } }
    }
  }
}

output privateIp string = fw.properties.ipConfigurations[0].properties.privateIPAddress
