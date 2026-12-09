# Multi-region deployment guide

Run this guide from `environments/ai-foundry-multi-region/`.
`workload/main.bicep` orchestrates multiple regions by reusing
`base/main.bicep`, `workload/services.bicep` and `routing/` templates.
`hub/main.bicep` is the separately owned Networking-team entrypoint.
The [hub package](hub/README.md) includes all its dependencies and can be
distributed separately. This guide coordinates the two deployments through JSON
handoffs; it is not a combined hub/workload deployment.

This Bicep-only path separates **ownership**, not just resource groups and folders. The workload entrypoint defaults to **private-only backend access**. The default hub entrypoint integrates with **existing** hub VNets and custom DNS servers; it does not deploy DNS VMs, appliances, Azure DNS Private Resolver, a firewall, or a new hub. An optional sandbox bootstrap is described below.

For a high-level outline of each team's scope, inputs and handoffs, start with the [Hub and workload deployment overview](DEPLOYMENT-OVERVIEW.md).

| Resource / operation | HubTeam Deployment | Workload Team deployment |
|---|---|---|
| Existing hub VNet and custom DNS server administration | Owns; referenced, not replaced by these templates | Receives hub ID and DNS IPs |
| Central Azure Private DNS zones and hub links | `hub/main.bicep` | No DNS zone or link writes |
| Hub-side peerings | `hub/main.bicep` | No hub-side peering writes |
| Regional Foundry spokes, routing VNet, subnets, NSGs, public IP | No writes | `workload/main.bicep`, `network` phase |
| Spoke-side hub peerings and direct routing-to-Foundry peerings | No writes | `network` phase |
| Foundry accounts, backing services, private endpoints | Reads approved endpoint metadata | `services` phase; no DNS zone groups |
| Endpoint A records in central DNS | `hub/Register-WorkloadDns.ps1` and `hub/dns-records.bicep` | Exports endpoint IDs |
| Foundry projects, connections, RBAC, capability hosts, models | No writes | `activate` phase |
| Inbound Application Gateway/WAF, APIM, APIs, managed identity | DNS registration only | APIM in `services`; private lockdown, APIs and AppGW in `activate` |
| Optional private monitoring | Four additional DNS zones with `enableObservabilityDns=true`, hub links and endpoint registration | [Observability deployment](observability/README.md): Log Analytics, Application Insights, AMPLS/PE, scoped telemetry access and diagnostics |

The Workload entrypoint deploys into the routing RG and targets existing regional network/workload RGs in the **same workload subscription**. The hub VNet and central DNS RG may be in different subscriptions in the same tenant. The HubTeam entrypoint deploys into the central DNS RG and scopes its peering module to the existing hub's RG.

Repeat the HubTeam package for additional hubs, sharing the appropriate central DNS zones. One Workload deployment selects one existing hub and can contain multiple regional spokes; use separate routing RGs/deployment configurations for independently managed hub groups.

## Optional sandbox hub bootstrap

When no existing hub is available, [`hub/bootstrap.bicep`](hub/bootstrap.bicep) creates a dedicated hub VNet, a delegated resolver subnet, and Azure DNS Private Resolver with one **static inbound endpoint**. It then invokes the normal HubTeam entrypoint to create central zones, hub links and optional hub-side peerings. The existing-hub path remains unchanged.

The example defaults are `10.4.0.0/16`, inbound subnet `10.4.0.0/28`, and resolver IP `10.4.0.4`. Review IPAM and regional availability first. Create an empty, dedicated hub RG in the chosen region, then review what-if before applying:

```powershell
az deployment group what-if --subscription $HubDnsSubscription --resource-group $DnsRg `
  --template-file .\hub\bootstrap.bicep
az deployment group create --subscription $HubDnsSubscription --resource-group $DnsRg `
  --name hub-bootstrap --template-file .\hub\bootstrap.bicep
```

Export its `handoff` using `hub/Export-Handoff.ps1`. The managed inbound IP supplies the custom DNS server address expected by Workload parameters. No outbound resolver endpoint/ruleset is created; those are unnecessary for this Azure-only centralized resolution scenario. External/on-premises DNS forwarding would need separate design. Resolver endpoints incur ongoing charges.

For an existing workload, use the actual deployed VNet/endpoint IDs rather than rerunning the Workload network/services phases. Complete both peering sides using narrowly scoped child-resource deployments, populate central records, and validate DNS explicitly against the resolver IP **without changing existing VNet DNS settings or removing old zone groups**. DNS cutover is a separate approved migration.

Azure may omit `customDnsConfigs` when an existing endpoint already has a DNS zone group. For that explicit adoption case, `hub/Register-WorkloadDns.ps1 -ReadExistingZoneGroups` reads the endpoint's Azure-managed zone-group A-record metadata instead. It requires successful groups/configurations/records with matching FQDNs; it never queries public DNS or changes the existing group. The HubTeam identity additionally needs read access to these endpoint child resources.

[`tests/dns-probe.bicep`](tests/dns-probe.bicep) is an **optional temporary test VM**, not part of hub bootstrap. It needs a separately approved existing subnet, VM size and SSH public key. Its NIC NSG denies all inbound traffic; its public IP supplies outbound connectivity for Azure Run Command. Explicit DNS queries can test the hub before cutover. Remove its VM, OS disk, NIC, public IP and NSG after testing; do not delete the hub RG. VM/disk/IP charges apply while it exists.

On the temporary Linux probe, `tests/verify-hub-dns.py --server <inbound-ip> --records <central-records.json> --public-records <nic-fqdns.json>` checks private records and actual service hostnames over UDP/TCP, public-name resolution and HTTPS port reachability. It needs Python 3 and `dig`. Both JSON files are arrays: central records use `{ "zoneName": "...", "name": "...", "ipAddresses": ["..."] }`; public records use `{ "name": "<actual-fqdn>", "ipAddresses": ["..."] }` from approved endpoint NIC IP configurations' `privateLinkConnectionProperties.fqdns` and `privateIPAddress` (additional NIC read access is needed). Do not infer public names by stripping `privatelink.`: Storage web endpoints, for example, include an actual `zN` label. The probe does not change machine or VNet DNS settings.

### Existing-workload DNS cutover

Adding the hub is not the cutover. Schedule the following migration separately; do not rerun whole network templates against injected agent/APIM subnets.

1. **Both teams:** approve a maintenance window, including Application Gateway downtime. Snapshot each approved VNet's DNS, subnets and peerings, record current gateway health, and establish successful inference/authentication/streaming baselines. Confirm probe capacity and quota before changing DNS.
2. **HubTeam:** verify connected hub peerings, current endpoint A records, private/public service-name resolution and UDP/TCP 53 reachability to the resolver. Keep the hub VNet on Azure-provided DNS; do not point it at its own inbound endpoint.
3. **Workload:** change only the approved regional VNets' custom DNS settings to the hub resolver addresses, validating each stage, then change the routing VNet. Preserve existing endpoint zone groups and direct routing-to-region peerings for rollback. New VMs can prove DHCP-inherited DNS; existing consumers may need a service-specific refresh. An explicit `dig @<resolver>` query alone does not prove that a consumer adopted the VNet setting.
4. **Workload:** stop and start Application Gateway after changing its VNet DNS, then confirm it is Running with Healthy backends. This interrupts gateway traffic. For this solution's APIM Standard v2, the resource provider reports that the classic `apply-network-updates` action is unnecessary for DNS propagation and rejects it with `OperationNotAllowedForV2Tier`; do not repeatedly invoke that action or redeploy the service to force a refresh.
5. **Both teams:** verify actual service FQDNs, public DNS and private HTTPS reachability from each network, then repeat both regional and model-selecting inference routes, authentication rejection cases and complete SSE checks. These tests do not establish that an existing managed agent runtime refreshed its DNS; validate the real agent separately when one is in use, without deleting capability hosts as a DNS-refresh mechanism. Remove all temporary probe resources, compare final subnet/peering settings with the snapshots, and retain rollback evidence.

For rollback, restore only the original VNet DNS lists and repeat the required consumer refresh, including Application Gateway stop/start, before rerunning acceptance checks. Do not remove central DNS records or old zone groups during the migration.

If a regional VM probe is unavailable, an approved temporary Azure Container Instance can test resolver reachability from a dedicated subnet. Its custom DNS configuration is explicit, **not DHCP-inheritance evidence**. Azure also appends `168.63.129.16` to container DNS settings, so record the actual configuration and test the hub directly as well as system resolution. Remove the container and its temporary subnet afterward.

References: [Application Gateway DNS and stop/start requirements](https://learn.microsoft.com/azure/application-gateway/configuration-infrastructure#dns-servers-for-name-resolution), [APIM Standard v2 outbound integration](https://learn.microsoft.com/azure/api-management/integrate-vnet-outbound), [container custom DNS behavior](https://learn.microsoft.com/azure/container-instances/container-instances-custom-dns).

## Prerequisites and boundaries

- PowerShell 7, Azure CLI with Bicep **0.46 or newer**. The examples target Azure public cloud.
- Resource groups, an existing hub, reachable custom DNS servers, and non-overlapping IPAM-approved address spaces. The example uses West US 3 `10.0.0.0/16`, Central US `10.3.0.0/16`, routing `10.2.0.0/16`, and illustrative hub DNS IPs `10.100.0.4/5`. Replace these, subscription placeholders, administrative email, and Entra IDs.
- A short globally unique `baseName`; generated Storage names must remain at most 24 characters. Regional service names follow the lab conventions. This entrypoint keeps backing dependencies in their Foundry region.
- Check current Foundry/Agent Service support, service capacity and model quota before deployment. `activate` creates `routing-demo` (`gpt-5-mini`, `2025-08-07`) in each region and `routing-nano` (`gpt-5.4-nano`, `2026-03-17`) in `nanoRegion`. Both use GlobalStandard capacity 10, default filtering and default-version upgrades. Select `miniRegion`/`nanoRegion` from the configured regions and recheck model lifecycle before long-term use.
- Use a private-connected deployment runner with the correct DNS resolution for activation and data-plane operations. Foundry, Storage, Cosmos DB and Search public access defaults to **disabled**, with no public-IP rules or trusted-service bypasses. Keep `enablePublicNetworkAccess=false` on redeployment; stale `deployerIp` values are ignored. The explicit legacy public opt-in is outside this private-only architecture.
- A password-protected listener PFX whose SAN matches the generated gateway hostname, supplied through secure environment variables at activation. Clients must trust a demo self-signed certificate explicitly; production needs a trusted certificate and renewal.

### Custom DNS is a real prerequisite

The HubTeam owns **central Azure Private DNS zones** and links them to the hub VNet. All workload VNets use the HubTeam-provided custom DNS IPs. The custom DNS infrastructure must forward the relevant **public service zones** (for example `openai.azure.com`, `services.ai.azure.com`, `cognitiveservices.azure.com`, `azure-api.net`, the six Storage service zones, `documents.azure.com`, and `search.windows.net`) to an Azure DNS forwarder/resolver in a zone-linked hub.

An Azure-hosted DNS forwarder in that hub can query `168.63.129.16`; an on-premises server needs an Azure forwarder or Private Resolver inbound endpoint, not direct forwarding to that Azure virtual IP. DNS must retain public-name resolution and the service CNAME chain. Permit both UDP/TCP 53 from the spokes to the approved DNS servers and verify forwarding before creating service runtimes. Server/appliance-specific forwarding configuration is intentionally not automated by Bicep.

VNet peering is **not transitive**. This path retains direct routing-VNet-to-regional-spoke peerings for APIM-to-Foundry traffic. Hub peering supplies hub/custom-DNS connectivity; it does not introduce NVA transit, forced egress, route tables, VPN/ExpressRoute gateway transit, or automatic regional failover.

References: [private endpoint custom DNS integration](https://learn.microsoft.com/azure/private-link/private-endpoint-dns-integration), [virtual network peering permissions](https://learn.microsoft.com/azure/virtual-network/virtual-network-manage-peering).

### Backend private-access boundary

The nine regional private endpoints cover Foundry `account`, Storage `blob/file/queue/table/dfs/web`, Cosmos DB `Sql` and Search `searchService`. APIM has its own `Gateway` private endpoint. Private clients continue using the normal service FQDNs; central DNS resolves them to those private addresses. AppGW/WAF remains the intentional public HTTPS entry point, while the activated APIM gateway and regional backends reject public network access.

For an existing deployment, snapshot service network settings, verify approved endpoint connections and central DNS, then use **service-level management-plane updates** to set public access to `Disabled`, clear IP rules and set trusted-service bypasses to `None`. Wait for each service's asynchronous update and read back its final settings. Do not rerun network/capability-host stacks just to harden access, remove endpoints/zone groups, or reopen public access to accommodate an external deployment machine.

Afterward, exercise both model routes through AppGW/APIM and confirm direct public access is rejected. Separately test authenticated Storage/Cosmos/Search operations and a real agent from a private-connected client when available. Model inference alone does not validate backing-service operations or delegated-agent runtime connectivity. Public-access disablement protects service ingress; it does **not** add firewall-enforced egress or restrictive NSG/UDR policy to the delegated agent subnet.

### Permissions

Use separate identities, not subscription Owner for both teams:

- **HubTeam:** DNS write access in the central DNS RG, hub-side peering write access in the hub RG, hub VNet join permission for DNS links, and read access to the approved workload private endpoints. DNS registration reads ARM `customDnsConfigs`; it does not write private endpoint resources.
- **Workload:** Contributor-equivalent access in its routing, regional network and workload RGs, plus the scoped role-assignment permissions required by the existing Foundry project and APIM backend-access modules. No central DNS write permission is needed.
- **Both:** peering creation may also require the remote VNet's `read` / `Microsoft.Network/virtualNetworks/peer/action` permissions, scoped to approved VNets. Owning only one side's peering **does not mean zero permissions on the remote VNet**. Have the platform administrator grant the minimal remote peering actions rather than broad remote Network Contributor.
- Resource-group creation, provider registration and organization-policy approvals remain platform prerequisites, not implicit side effects of either entrypoint.

## Deployment and handoff sequence

Strict DNS separation requires a handshake, not two unattended single-pass deployments:

1. **HubTeam: prepare DNS.** Deploy `hub/main.bicep` with existing hub ID/DNS IPs and no spokes yet; export the hub handoff.
2. **Workload: network.** Create its regional/routing networks and its sides of peering. Export the network handoff.
3. **HubTeam: connect.** Set `spokeVirtualNetworkIds` in its local parameters from that handoff and redeploy its entrypoint. This creates only the hub sides of peering. Confirm DNS-server reachability and forwarding.
4. **Workload: services.** Create accounts/backing dependencies, all nine PEs per region, APIM and its PE. Project capability hosts are deferred. Export the services handoff.
5. **HubTeam: DNS registration.** Read the approved endpoint IDs, discover current private FQDN/IP metadata, review the generated A-record what-if, then apply it. Confirm the full private resolution path from the deployment runner and workload/routing VNets.
6. **Workload: activate.** Create project connections/RBAC/capability hosts and models, disable public APIM gateway access, configure APIs and AppGW/WAF. Both explicit regional routes and the shared model-selecting endpoint are preserved.

The Foundry account itself can create its implicit capability host during `services`; existing hub connectivity/custom DNS must therefore already be healthy. The final **project** capability host waits until central endpoint DNS is registered.

### Local preparation

Run these examples from the environment root. Create local copies and edit placeholders; `.state` directories and `*.local.bicepparam` are ignored.

```powershell
Copy-Item .\hub\example.bicepparam .\hub\hub.local.bicepparam
Copy-Item .\workload\example.bicepparam .\workload\workload.local.bicepparam
New-Item -ItemType Directory -Force .\.state | Out-Null
$HubDnsSubscription = '<central-dns-subscription-id>'
$WorkloadSubscription = '<workload-subscription-id>'
$DnsRg = '<central-dns-resource-group>'
$RoutingRg = 'rg-routing-tier'
```

### HubTeam: initial deployment

```powershell
az deployment group what-if --subscription $HubDnsSubscription --resource-group $DnsRg `
  --parameters .\hub\hub.local.bicepparam
az deployment group create --subscription $HubDnsSubscription --resource-group $DnsRg `
  --name hub-foundry-dns --parameters .\hub\hub.local.bicepparam
.\hub\Export-Handoff.ps1 -SubscriptionId $HubDnsSubscription -ResourceGroupName $DnsRg `
  -DeploymentName hub-foundry-dns -Path .\.state\hub.handoff.json
```

Give the hub ID and DNS server IPs from this handoff to the Workload team; use them in its local parameters. Keep the DNS subscription/RG and zone-ID list for the HubTeam DNS registration step.

### Workload: network, then hand back the spoke IDs

The wrapper compiles parameters, checks region selection/DNS inputs and certificate prerequisites, runs what-if, and refuses deletes. **Without `-Apply`, it only previews.** It does not modify global Azure CLI defaults.

```powershell
.\workload\Deploy-Workload.ps1 -SubscriptionId $WorkloadSubscription `
  -ResourceGroupName $RoutingRg -ParametersFile .\workload\workload.local.bicepparam `
  -Phase network -Apply
```

The wrapper prints the actual timestamped deployment name. Export that name, not a guessed one:

```powershell
.\Export-Handoff.ps1 -SubscriptionId $WorkloadSubscription -ResourceGroupName $RoutingRg `
  -DeploymentName '<printed-network-deployment-name>' -Path .\.state\workload-network.handoff.json
```

The HubTeam now copies `spokeVirtualNetworkIds` from the network handoff into its `hub.local.bicepparam`, reviews what-if, and repeats its deployment. Do not start `services` until both peering directions and custom DNS are working.

### Workload: services

**First APIM creation only:** add `-BootstrapApim`, because Standard v2 requires public gateway access during initial creation before its PE is established. No AppGW is created in this phase; the service-level Entra policy is installed and no inference APIs are created yet. Close this bootstrap window promptly after DNS registration. On subsequent `services` runs, **omit `-BootstrapApim`**; the default is false and never silently reopens an activated private gateway.

```powershell
.\workload\Deploy-Workload.ps1 -SubscriptionId $WorkloadSubscription `
  -ResourceGroupName $RoutingRg -ParametersFile .\workload\workload.local.bicepparam `
  -Phase services -BootstrapApim -Apply
.\Export-Handoff.ps1 -SubscriptionId $WorkloadSubscription -ResourceGroupName $RoutingRg `
  -DeploymentName '<printed-services-deployment-name>' -Path .\.state\workload-services.handoff.json
```

For two regions, the exported manifest contains **19 endpoint IDs**: nine per regional workload and one APIM endpoint. `Export-Handoff.ps1` combines the root and regional deployment outputs; use it rather than exporting only `outputs.handoff.value`.

### HubTeam: register endpoint DNS

Transfer only the reviewed handoff JSON, not credentials. Run under the HubTeam identity:

```powershell
.\hub\Register-WorkloadDns.ps1 -HubHandoffFile .\.state\hub.handoff.json `
  -WorkloadHandoffFiles .\.state\workload-services.handoff.json
# Review hub\.state\dns-records.whatif.json, then explicitly apply:
.\hub\Register-WorkloadDns.ps1 -HubHandoffFile .\.state\hub.handoff.json `
  -WorkloadHandoffFiles .\.state\workload-services.handoff.json -Apply
```

The script requires successful, approved PEs and DNS metadata, accepts only the central zone IDs from the matching hub contract, aggregates duplicate FQDN IPs, and rejects invalid/unmapped records. It never uses public DNS as a fallback. It also refuses to overwrite an existing A record not marked `managedBy=foundry-hub-team`; adoption/migration must be reviewed separately. If Azure supplies no `customDnsConfigs`, explicitly opt into reading ready existing zone-group metadata with `-ReadExistingZoneGroups`, or stop and provide independently reviewed parameters to `hub/dns-records.bicep`.

These are **HubTeam-managed static A records**, not automatic workload zone groups. Re-export/register after PE replacement or address changes, before activation. Supply all endpoints contributing to a shared FQDN in the same run. Old records for removed endpoints are not automatically deleted; the HubTeam owns reviewed cleanup.

### Workload: activate

Get the generated public-IP FQDN from `pip-routing-tier` and supply a matching certificate. Read PFX/password from your secret store into process-local `APPGW_CERTIFICATE_DATA` (base64 PFX) and `APPGW_CERTIFICATE_PASSWORD`; do not paste them into tracked parameter files, shell history, or handoffs.

```powershell
.\workload\Deploy-Workload.ps1 -SubscriptionId $WorkloadSubscription `
  -ResourceGroupName $RoutingRg -ParametersFile .\workload\workload.local.bicepparam `
  -Phase activate -Apply
```

The runner deletes its compiled parameter file in `finally`, including on failure. Clear the two process environment variables after use. Export the successful activation handoff for gateway/project endpoints. Validate Entra authorization, private APIM blocking, AppGW backend health, both regional/model routes and SSE from an approved client before declaring the environment ready. GlobalStandard chooses regional endpoints, not guaranteed regional inference compute residency.

## Existing environments and source validation

This is **not an automatic migration** of the existing sandbox. Resource conditions disabled in incremental deployments do not delete previously deployed DNS zones, links, or PE zone groups. Do not run these examples against live RGs expecting ownership to move automatically. Review naming, state, old DNS ownership, subnet injection, peerings and a no-outage migration plan separately. Do not delete an injected agent subnet or retry a failed capability-host deployment blindly.

Do not run the lab's `routing/connectivity.bicep` on this team-owned path: it intentionally creates routing-local DNS zones for the standalone lab. Likewise, keep `managePrivateDnsZones=false`, `managePrivateDnsZoneGroups=false`, and APIM `managePrivateDnsZone=false` in this path.

Run the focused local checks (no Azure deployment or sign-in required):

```powershell
.\tests\Test-Deployments.ps1
```

They compile both entrypoints and example parameters, verify the compiled DNS/staging ownership switches and legacy defaults, and exercise DNS handoff conversion/export, including malformed metadata and multi-region endpoint aggregation. Live what-if, RBAC, DNS forwarding and activation still require your actual hub IDs, DNS servers, permissions and region capacity.
