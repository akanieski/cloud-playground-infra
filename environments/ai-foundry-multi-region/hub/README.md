# Standalone hub deployment

This folder is a self-contained Bicep package owned by the **Networking team**.
It can be copied or distributed separately from the multi-region workload.
All template and PowerShell dependencies are inside this folder; the receiving
team needs PowerShell 7, Azure CLI with Bicep 0.46 or newer, and Azure permissions.
No workload templates or repository-wide modules are required.

## Package contents

| Asset | Purpose |
|---|---|
| [`main.bicep`](main.bicep) | Existing-hub DNS zones, hub-only links and hub-side peerings |
| [`bootstrap.bicep`](bootstrap.bicep) | Optional sandbox hub VNet and DNS Private Resolver inbound endpoint, followed by the normal hub deployment |
| [`example.bicepparam`](example.bicepparam) | Existing-hub parameter example |
| [`Register-WorkloadDns.ps1`](Register-WorkloadDns.ps1) | Preview/apply reviewed private endpoint DNS registration |
| [`DnsRecords.ps1`](DnsRecords.ps1), [`dns-records.bicep`](dns-records.bicep) | Endpoint metadata conversion and static A-record deployment |
| [`Export-Handoff.ps1`](Export-Handoff.ps1) | Export successful hub deployment outputs |
| `modules/` | Hub-owned peering and optional bootstrap VNet helpers |

The local module and export-helper copies deliberately keep this package
independent. Workload deployments use their own helpers and never invoke the hub
templates. Resource names, DNS ownership metadata and handoff schema are unchanged.

## Scope and prerequisites

The normal entrypoint does not create or update the hub VNet or its subnets,
custom DNS servers, resolver infrastructure, or workload resources. It manages
central private DNS zones, links to the existing hub VNet, and only the hub sides
of peering. The Workload team owns spoke networks and their peering sides.

Deploy into the central DNS resource group. The existing hub may be in another
subscription in the same tenant. The Networking deployment identity needs DNS
write and hub-link permissions, hub-side peering permissions, and the narrowly
scoped remote VNet read/peer permissions required for the approved spokes.
Endpoint registration also requires read access to approved workload private
endpoints; adopting existing zone groups needs read access to those children.

Resource groups, providers, approved non-overlapping address ranges, regional
service capacity and DNS forwarding are prerequisites. Configure custom DNS to
forward the relevant public Azure service zones through a resolver/forwarder in
the zone-linked hub, retaining public resolution and CNAME chains. Both UDP and
TCP 53 must be reachable from the spokes. VNet peering is not transitive and this
package does not add a firewall, transit routing or forced egress.

## Deploy an existing hub

Run all commands below from this folder. Replace the subscription, resource group,
VNet and DNS placeholders with approved values. Initially leave
`spokeVirtualNetworkIds=[]` in the local parameter file.

```powershell
$HubDnsSubscription = '<central-dns-subscription-id>'
$DnsRg = '<central-dns-resource-group>'
Copy-Item .\example.bicepparam .\hub.local.bicepparam
# Edit hub.local.bicepparam with the existing hub ID and reachable DNS IPs.
New-Item -ItemType Directory -Force .\.state | Out-Null
az deployment group what-if --subscription $HubDnsSubscription --resource-group $DnsRg `
  --parameters .\hub.local.bicepparam
# After reviewing the preview:
az deployment group create --subscription $HubDnsSubscription --resource-group $DnsRg `
  --name hub-foundry-dns --parameters .\hub.local.bicepparam
.\Export-Handoff.ps1 -SubscriptionId $HubDnsSubscription -ResourceGroupName $DnsRg `
  -DeploymentName hub-foundry-dns -Path .\.state\hub.handoff.json
```

`.state/`, `*.local.json` and `*.local.bicepparam` are ignored by this package's
own `.gitignore`. Keep credentials and certificate material out of handoffs.

## Workload handoffs

The packages coordinate through reviewed JSON, not cross-folder template calls.

1. **Hub to Workload:** supply the exported version 1 handoff containing
   `hubVirtualNetworkId`, `customDnsServerIps`, `dnsSubscriptionId`,
   `dnsResourceGroupName` and `privateDnsZoneIds`. Workload uses the hub ID and
   DNS IPs; Networking retains ownership of central DNS.
2. **Workload to Hub, network phase:** receive its `spokeVirtualNetworkIds`,
   populate those IDs in `hub.local.bicepparam`, review what-if and redeploy
   `main.bicep` to create the hub-side peerings. Workload creates the opposite
   sides. Confirm DNS reachability before its services phase.
3. **Workload to Hub, services phase:** receive a successful version 1
   services-phase handoff with the same hub ID and the approved
   `privateEndpointIds`. The Workload team's export must merge regional outputs:
   the core two-region example has 19 endpoint IDs.
4. **Hub to Workload, activation gate:** register endpoint DNS below and confirm
   private name resolution. Only then should Workload activate projects and
   gateway routing.

Transfer only reviewed handoff files, not subscription credentials or certificates.
The Networking team does not deploy or activate the workload.

### Register endpoint DNS

Place the received services handoff in `.state` and run:

```powershell
.\Register-WorkloadDns.ps1 -HubHandoffFile .\.state\hub.handoff.json `
  -WorkloadHandoffFiles .\.state\workload-services.handoff.json
# Review .state\dns-records.whatif.json before applying:
.\Register-WorkloadDns.ps1 -HubHandoffFile .\.state\hub.handoff.json `
  -WorkloadHandoffFiles .\.state\workload-services.handoff.json -Apply
```

Registration reads current, approved endpoint metadata; it never falls back to
public DNS or writes workload private endpoints. If Azure omits `customDnsConfigs`
for an endpoint with an existing DNS zone group, explicitly opt into
`-ReadExistingZoneGroups`. Unmapped or malformed metadata is rejected, as are
collisions with A records not marked `managedBy=foundry-hub-team`.

These are static hub-owned records. Re-export and register after endpoint/IP
changes, including all endpoints contributing to a shared FQDN. Stale records
are not automatically removed; Networking owns reviewed cleanup.

### Optional monitoring DNS

For private observability, redeploy `main.bicep` with
`enableObservabilityDns=true` and export a fresh hub handoff. This adds four
Monitor zones and reuses the Storage blob zone; it does not deploy Log Analytics,
Application Insights, AMPLS or their endpoint.

Register the separate monitoring services handoff using the same helper. It
adds a monitoring endpoint, not replacements for the core workload endpoints.
Supply core and monitoring handoff files together when they contribute to shared
FQDNs. Confirm private DNS before the Workload team activates telemetry.
Monitoring ingestion/query public access must remain disabled.

## Optional sandbox bootstrap

When no existing hub is available, `bootstrap.bicep` creates a dedicated hub VNet,
a delegated resolver subnet and a DNS Private Resolver with one static inbound
endpoint. It then invokes the local `main.bicep`; its `handoff` has the same
contract as the existing-hub path.

Review the defaults (`10.4.0.0/16`, inbound subnet `10.4.0.0/28`, resolver IP
`10.4.0.4`) against IPAM and regional capacity. Use a dedicated, approved hub RG.
The example below assumes `$HubDnsSubscription` and `$DnsRg` are set as above.

```powershell
az deployment group what-if --subscription $HubDnsSubscription --resource-group $DnsRg `
  --template-file .\bootstrap.bicep
az deployment group create --subscription $HubDnsSubscription --resource-group $DnsRg `
  --name hub-bootstrap --template-file .\bootstrap.bicep
.\Export-Handoff.ps1 -SubscriptionId $HubDnsSubscription -ResourceGroupName $DnsRg `
  -DeploymentName hub-bootstrap -Path .\.state\hub.handoff.json
```

Create `.state` first if you skipped the existing-hub preparation. Resolver
endpoints incur ongoing charges. This bootstrap does not deploy an outbound
resolver, DNS VMs or workload resources, and does not change existing spoke DNS.
Keep the hub VNet on Azure-provided DNS rather than pointing it at its own inbound
endpoint. Existing workload DNS cutover needs separate approval and consumer
refresh planning; successful hub deployment alone is not a cutover.
