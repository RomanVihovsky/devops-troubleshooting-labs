// Phase 0 gate (c): VPN Gateway VpnGw1AZ with BGP - deploy and delete times (expect 30-45 min).
targetScope = 'resourceGroup'

param location string = resourceGroup().location

var tags = { 'azlab:managed': 'true', 'azlab:gate': 'vpn' }

resource vnet 'Microsoft.Network/virtualNetworks@2026-03-01' = {
  name: 'vnet-spike-vpn'
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: ['10.253.0.0/16'] }
    subnets: [{ name: 'GatewaySubnet', properties: { addressPrefix: '10.253.0.0/27' } }]
  }
}

resource pip 'Microsoft.Network/publicIPAddresses@2026-03-01' = {
  name: 'pip-vgw-spike'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  zones: ['1', '2', '3']
  properties: { publicIPAllocationMethod: 'Static' }
}

resource vgw 'Microsoft.Network/virtualNetworkGateways@2026-03-01' = {
  name: 'vgw-spike'
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    vpnGatewayGeneration: 'Generation1'
    sku: { name: 'VpnGw1AZ', tier: 'VpnGw1AZ' }
    activeActive: false
    enableBgp: true
    bgpSettings: { asn: 65515 }
    ipConfigurations: [
      {
        name: 'default'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: { id: vnet.properties.subnets[0].id }
          publicIPAddress: { id: pip.id }
        }
      }
    ]
  }
}

output bgpPeeringAddress string = vgw.properties.bgpSettings.bgpPeeringAddress
