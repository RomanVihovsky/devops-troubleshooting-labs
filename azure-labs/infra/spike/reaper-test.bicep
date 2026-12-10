// Phase 0 gate (f): a free resource in a stack that ./lab tags as already expired; the reaper must delete it.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

resource rt 'Microsoft.Network/routeTables@2026-03-01' = {
  name: 'rt-reaper-test'
  location: location
  tags: { 'azlab:managed': 'true', 'azlab:gate': 'reaper' }
  properties: { routes: [] }
}

output routeTableId string = rt.id
