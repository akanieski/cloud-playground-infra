# AI Foundry Multi-Region Private Networking

Bicep-only infrastructure for private regional Foundry stacks behind Application
Gateway/WAF and API Management, with separately owned hub DNS and optional private
Log Analytics/Application Insights. The original lab remains unchanged in
[`../ai-foundry/`](../ai-foundry/).

Start with the [deployment guide](DEPLOYMENT-GUIDE.md). For ownership, phases and
handoffs, see the [deployment overview](DEPLOYMENT-OVERVIEW.md).

## Architecture diagram

![Canonical multi-region Foundry architecture](assets/architecture-multi-region.png)

[Editable HTML diagram](assets/architecture-multi-region.html). The muted file
subtitles identify the separate workload and hub entrypoints. This is the
canonical target architecture, not a live deployment inventory: the illustrated
Firewall/NVA and agent-egress restrictions are not implemented by these templates.

## Structure

```text
ai-foundry-multi-region\
|-- base\
|   |-- main.bicep                  Regional VNet and subnet building block
|   `-- main.json                   Compiled regional network template
|-- workload\
|   |-- main.bicep                  Multi-region deployment entrypoint
|   |-- services.bicep              Regional Foundry and backing services
|   |-- services.json               Compiled regional service template
|   |-- project.bicep               Project activation
|   |-- example.bicepparam
|   `-- Deploy-Workload.ps1          Preview/apply wrapper
|-- routing\                       App Gateway/WAF, APIM and model routes
|-- hub\                           Standalone Networking-team package
|-- observability\                 Private monitoring services and diagnostics
|-- modules\                       Environment-specific modules and peerings
|-- tests\                         Local regression checks and optional probes
|-- assets\                        Supporting architecture assets
|-- Export-Handoff.ps1             Workload/monitoring handoff export
|-- DEPLOYMENT-GUIDE.md
|-- DEPLOYMENT-OVERVIEW.md
|-- MODEL-ROUTING-AND-RETRIES.md
`-- README.md
```

`workload/main.bicep` orchestrates the deployment. It invokes
[`base/main.bicep`](base/main.bicep) once per region for networking,
[`workload/services.bicep`](workload/services.bicep) for regional services, and
the routing templates for ingress. There is no separate ownership-wrapper folder.
The Networking team deploys the [standalone hub package](hub/README.md)
independently. The entire `hub/` folder can be distributed on its own: it includes
its modules, scripts, export helper and deployment instructions. Workload consumes
its JSON handoff and never invokes the hub templates.
Resource and deployment names are preserved by this source reorganization.

The five customized service/network modules live under `modules/`; unchanged
dependencies still come from the repository-wide `iac-modules/`. Do not replace
the environment-local modules with the upstream variants: they preserve
private-only service access, DNS handoffs and custom DNS configuration.

## Architecture and ownership

- **Hub:** a [separately deployable package](hub/README.md) for central private DNS zones linked to the hub, hub-side peerings, and
  reviewed endpoint A records. An optional
  [`hub/bootstrap.bicep`](hub/bootstrap.bicep) creates a sandbox hub and DNS Private
  Resolver inbound endpoint; the normal entrypoint uses an existing hub.
- **Base:** regional VNets with four service-specific private-endpoint subnet
  categories and an agent subnet delegated to `Microsoft.App/environments`.
  The workload orchestrator disables local DNS-zone creation.
- **Workload:** one Foundry account/project, Storage, Cosmos DB and AI Search per
  region, plus private endpoints and managed-identity permissions. Service and
  project activation are separate phases so central DNS can be registered first.
- **Routing:** public HTTPS Application Gateway/WAF fronts private APIM Standard
  v2. APIM ingress uses a private endpoint; its separate outbound integration
  subnet is delegated to `Microsoft.Web/serverFarms`. APIM authenticates callers
  with Entra ID and reaches Foundry using managed identity over direct regional
  VNet peerings.
- **Observability:** optional shared Log Analytics, workspace-based Application
  Insights and AMPLS/private endpoint, with public ingestion/query and local
  authentication disabled. See the [monitoring guide](observability/README.md).

For two regions, the core services handoff includes 19 private endpoint IDs:
nine per region and one for APIM. Monitoring adds its own endpoint handoff.
Spokes resolve service names through hub DNS; DNS is not an HTTP traffic proxy.
Peering is non-transitive, so direct routing-to-region peerings remain necessary.

## Deployment

Use PowerShell 7 and Azure CLI with Bicep 0.46 or newer. Run the
[deployment guide](DEPLOYMENT-GUIDE.md) from this environment directory.
Resource groups, providers, permissions, service capacity, model quota,
non-overlapping address spaces and reachable hub DNS are prerequisites.

1. Networking deploys `hub/main.bicep` and exports the hub/DNS handoff.
2. Workload runs `workload/Deploy-Workload.ps1 -Phase network`, then exports the
   spoke IDs so Networking can complete hub-side peerings.
3. After DNS connectivity is verified, Workload runs `-Phase services` and
   exports the endpoint handoff using `Export-Handoff.ps1`.
4. Networking reviews and registers endpoint DNS with
   `hub/Register-WorkloadDns.ps1`.
5. Workload runs `-Phase activate` to create projects/models and finish private
   APIM and App Gateway routing.
6. Optionally add [private observability](observability/README.md) using its
   separate services, DNS-registration and activation sequence.

The workload wrapper previews by default; `-Apply` is explicit. First APIM
creation also requires the explicit `-BootstrapApim` switch during `services`.
Omit that switch on later runs and close the temporary public gateway window
during activation. Supply the listener certificate through the documented
process-local secret variables, never tracked parameter files.

Do not invoke individual base/service templates against an active staged
deployment unless you have separately reviewed their parameters and ownership
switches. Their standalone DNS/project defaults are retained for compatibility;
the workload orchestrator explicitly disables them until the appropriate phase.
Do not run [`routing/connectivity.bicep`](routing/connectivity.bicep) on the
hub-managed path: it is an alternative routing-local DNS configuration.

## Routing and operational boundaries

The shared `POST /openai/v1/chat/completions` endpoint pins `gpt-5-mini` to
`miniRegion` and `gpt-5.4-nano` to `nanoRegion`. Explicit regional Mini routes
remain available. Unknown model names fail rather than falling back.
See [model pinning and regional retries](MODEL-ROUTING-AND-RETRIES.md) for policy
examples; that guide does not enable automatic retry or failover.

Keep regional service public access disabled, with empty public-IP rules and no
trusted-service bypasses. Use a private-connected runner for private data-plane
operations. The public App Gateway frontend is intentional; service private
ingress does not enforce delegated-agent egress containment. These templates do
not deploy a Firewall/NVA, forced-egress UDRs or cross-region state replication.
GlobalStandard deployments select regional endpoints, not guaranteed regional
inference compute residency.

Moving a backing service to another region recreates it without copying agent
files, threads or vector stores. Review migration and capability-host impact
separately. Do not delete injected subnets or blindly retry failed capability
hosts. A source-folder move does not require an Azure redeployment.

APIM body capture and caller authorization-header logging remain disabled.
Monitoring collects gateway/platform telemetry, not agent SDK instrumentation,
agent evaluations or alerts. Monitor queries require private connectivity and
Entra RBAC; do not reopen public access for an external laptop.

## Local checks

From this directory:

```powershell
.\tests\Test-Deployments.ps1
```

These compile templates and example parameters and exercise private-only
defaults, DNS ownership/staging, monitoring privacy, WAF scrubbing and handoff
conversion/export without deploying Azure resources. Live DNS, RBAC, inference
and agent/backing-service operations require separate private-connected checks.
Optional probe templates in `tests/` require explicit approval for deployment
and cleanup; they are not part of the normal infrastructure deployment.
