type PrivateDnsRecord = {
  zoneName: string
  name: string
  ipAddresses: string[]
}

@description('Reviewed records discovered from approved Workload private endpoint handoffs.')
@minLength(1)
param records PrivateDnsRecord[]

resource zones 'Microsoft.Network/privateDnsZones@2024-06-01' existing = [for record in records: {
  name: record.zoneName
}]

resource endpointRecords 'Microsoft.Network/privateDnsZones/A@2024-06-01' = [for (record, i) in records: {
  parent: zones[i]
  name: record.name
  properties: {
    ttl: 60
    metadata: { managedBy: 'foundry-hub-team' }
    aRecords: [for address in record.ipAddresses: { ipv4Address: address }]
  }
}]
