# Hub and workload deployment overview

The Foundry solution separates centralized networking from application infrastructure into two team-owned Bicep packages. The **Networking team** runs the Hub Deployment; the **Workload team** runs the Workload Deployment, including inbound Application Gateway/WAF and API Management.

These are coordinated deployments with explicit handoffs, not two independent, single-pass deployments. For commands, parameter examples and permissions, see the [team deployment runbook](DEPLOYMENT-GUIDE.md).

## Ownership at a glance

| Area | Hub Deployment | Workload Deployment |
|---|---|---|
| Existing hub networks and custom DNS servers | Networking team owns and operates them; templates reference them | Consumes the supplied hub ID and DNS server IPs |
| Central private DNS zones, hub links and endpoint A records | Creates and manages | No central DNS writes or private endpoint DNS zone groups |
| Hub-to-spoke connectivity | Creates the hub side of each peering | Creates the spoke side and direct routing-to-regional-spoke peerings |
| Regional Foundry infrastructure | Reads approved private endpoint metadata for DNS registration | Creates regional networks, Foundry accounts/projects and backing dependencies |
| Inbound routing | Registers APIM private endpoint DNS | Creates and manages Application Gateway/WAF, APIM, authentication and model routing |

## Hub Deployment

**Owner:** Networking team.

**Package:** the complete [`hub/`](hub/README.md) folder is self-contained and
can be distributed and deployed separately. Its modules, export helper and
DNS-registration scripts have no source dependency on the workload package.
The packages exchange versioned handoff JSON; deploying Workload never deploys Hub.

**Entrypoints:** [`hub/main.bicep`](hub/main.bicep) and the follow-up [`Register-WorkloadDns.ps1`](hub/Register-WorkloadDns.ps1).

### What it manages

- Central Azure Private DNS zones for Foundry, Storage, Cosmos DB, AI Search and APIM, with links to the existing hub VNet.
- Hub-side peerings to the routing and regional workload VNets.
- Static private endpoint A records, discovered from approved endpoint metadata and deployed through [`dns-records.bicep`](hub/dns-records.bicep).

The normal HubTeam entrypoint does **not** create or replace the hub VNet, custom DNS servers, DNS appliances or Private Resolver. The Networking team configures DNS forwarding on its existing infrastructure separately.

For a sandbox without an existing hub, the optional [`bootstrap.bicep`](hub/bootstrap.bicep) creates a dedicated hub VNet and managed DNS Private Resolver inbound endpoint, then runs the normal HubTeam package. It does not change existing workload DNS settings. See [sandbox hub bootstrap](DEPLOYMENT-GUIDE.md#optional-sandbox-hub-bootstrap) for scope, costs and validation before a separately approved DNS cutover.

### Inputs and handoff

The initial deployment takes the existing hub VNet resource ID and reachable custom DNS server IPs. After the Workload network phase, it also takes the workload VNet IDs to create hub-side peerings.

Its exported handoff contains the hub ID, DNS server IPs, central DNS subscription/resource group and private DNS zone IDs. The Workload team consumes the hub ID and DNS IPs; the Networking team retains the central DNS metadata for endpoint registration.

### Scope and access

Deploy into the **central DNS resource group**. The peering module targets the existing hub's resource group, which may be in another subscription in the same tenant.

The deployment identity needs central DNS write permissions, hub-side peering permissions and permission to link the hub VNet. Endpoint registration additionally needs read access to approved workload private endpoints, but no write access to them.

## Workload Deployment

**Owner:** Workload team.

**Entrypoints:** [`workload/main.bicep`](workload/main.bicep), invoked through [`Deploy-Workload.ps1`](workload/Deploy-Workload.ps1).

### What it manages

- Regional spoke VNets, private endpoint subnets and delegated agent subnets.
- The routing VNet, subnets, network security groups and public IP.
- Spoke-side hub peerings and direct routing-to-regional-spoke peerings.
- Regional Foundry accounts and projects, Storage, Cosmos DB, AI Search and private endpoints.
- Project connections, managed-identity role assignments, capability hosts and model deployments.
- Application Gateway/WAF and APIM, including private connectivity, Entra authentication and regional/model-routing policies.

The Workload Deployment does **not** manage central DNS zones, records, links or hub-side peerings.

### Deployment phases

| Phase | Creates or configures | Handoff or dependency |
|---|---|---|
| `network` | Regional/routing networks, custom DNS settings and workload-owned peerings | Exports VNet IDs so Networking can complete hub-side peerings |
| `services` | Foundry accounts, backing services, private endpoints, APIM and its service-level authentication policy | Exports endpoint IDs so Networking can register central DNS; project creation is deferred |
| `activate` | Projects, connections, RBAC, project capability hosts, models, API routes and AppGW/WAF; disables APIM public gateway access | Requires working private DNS; exports gateway and regional project endpoints |

The Foundry account can create its implicit capability host during `services`, so hub connectivity and custom DNS forwarding must already be healthy. The final project capability host waits until endpoint DNS registration is complete.

### Inputs, scope and access

Supply the Hub Deployment's hub ID and DNS server IPs, regional network/workload resource group names, non-overlapping address ranges, region selections, Entra tenant/operator IDs and APIM publisher metadata. Activation also needs a securely supplied listener certificate matching the gateway hostname.

Deploy into the **routing resource group**, such as `rg-routing-tier`. The entrypoint targets existing regional network/workload resource groups in the same workload subscription. It supports multiple regions; the example configuration uses West US 3 and Central US.

The identity needs deployment permissions in those resource groups and scoped role-assignment permissions for managed identities. It does not need central DNS write access. Both teams may need narrowly scoped remote VNet read/peering actions to create their respective peering sides.

## Deployment order and team handoffs

1. **Networking: prepare DNS.** Deploy the central zones and hub links, then export the hub/DNS handoff.
2. **Workload: deploy `network`.** Use that handoff to configure DNS and create workload networks and peerings. Export their VNet IDs.
3. **Networking: connect the spokes.** Redeploy with those VNet IDs to create hub-side peerings. Confirm DNS-server reachability and forwarding.
4. **Workload: deploy `services`.** Create the services and private endpoints, then export the services handoff using [`Export-Handoff.ps1`](Export-Handoff.ps1).
5. **Networking: register endpoint DNS.** Review and apply the private endpoint A records. Confirm private resolution from the routing/workload networks and deployment runner.
6. **Workload: deploy `activate`.** Complete Foundry projects and inbound routing, then verify private connectivity, authorization and model inference.

For two regional workloads, the services handoff includes **19 private endpoint IDs**: nine per region and one for APIM. The export helper merges the regional outputs; exporting only the root handoff would omit regional endpoint IDs.

## Operational boundaries

- **Custom DNS:** forward the relevant public Azure service zones through an Azure DNS forwarder/resolver in the zone-linked hub, preserving public resolution and service CNAME chains. Configuring VNet DNS IPs alone is not sufficient.
- **Private backends:** Foundry, Storage, Cosmos DB and Search default to public network access disabled, empty IP rules and no trusted-service bypasses. Keep this setting for redeployments and use a private-connected runner. AppGW/WAF is the intentional public frontend; APIM remains private after activation. Private service ingress does not enforce delegated-subnet egress.
- **APIM bootstrap:** initial Standard v2 creation needs explicit `-BootstrapApim` during `services`. Close that temporary public gateway window during activation; omit the switch on subsequent services runs.
- **Static DNS lifecycle:** Networking must review and refresh records after private endpoint replacements or IP changes. Unmanaged record collisions are rejected; stale records are not automatically deleted.
- **Connectivity:** direct routing-to-regional-spoke peerings remain because peering is not transitive. This package does not deploy a Firewall/NVA, forced egress, gateway transit or automatic regional failover.
- **Multi-region:** regional backing dependencies remain separate. Model routing chooses a regional endpoint; GlobalStandard model deployments do not guarantee inference compute residency.
- **Existing environments:** these packages do not automatically migrate existing DNS ownership or delete old zone groups. Review migration separately, and do not mix the standalone routing DNS deployment with this centrally managed DNS path.
- **Secrets and prerequisites:** resource groups, providers, permissions, service capacity and reachable DNS are prerequisites. Keep credentials and certificate material out of tracked parameters and handoff files.

## Detailed instructions

Start with the [deployment guide](DEPLOYMENT-GUIDE.md) for executable commands, example parameters, DNS requirements, scoped permissions and local source checks. The [environment README](README.md) describes the Bicep-only component layout and operational boundaries.
