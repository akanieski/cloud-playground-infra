using './main.bicep'

// Replace the subscription, RG, VNet and DNS IPs with existing HubTeam values.
param hubVirtualNetworkId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-connectivity/providers/Microsoft.Network/virtualNetworks/vnet-hub'
param customDnsServerIps = ['10.100.0.4', '10.100.0.5']

// Populate from the Workload network handoff before the services phase.
param spokeVirtualNetworkIds = []
