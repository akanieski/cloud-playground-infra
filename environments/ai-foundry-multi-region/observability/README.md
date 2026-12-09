# Private observability

This optional, additive deployment adds one shared **Log Analytics workspace**
and **workspace-based Application Insights** in the routing region. It does not
redeploy VNets, Foundry accounts/projects, model routes or Application Gateway.
Its activation updates the repository-owned WAF policy to add log scrubbing;
review any out-of-band WAF customizations before deploying.

## What is collected

| Source | Destination | Data |
|---|---|---|
| APIM diagnostic settings | Log Analytics `ApiManagementGatewayLogs`, `AzureMetrics` | Gateway requests/status/latency and platform metrics |
| APIM managed-identity logger | Application Insights, stored in the same workspace | Correlated `AppRequests`/`AppDependencies`, errors and routing response headers |
| Application Gateway/WAF | Log Analytics `AGWAccessLogs`, `AGWFirewallLogs`, `AzureMetrics` | Access records, scrubbed firewall events and platform metrics |
| Both regional Foundry accounts | Log Analytics `AzureDiagnostics`, `AzureMetrics` | Audit, request/response metadata, per-request token usage and platform metrics |

APIM samples 100% of lab requests, uses `information` verbosity to include
successful requests/dependencies as well as failures, always logs errors, and captures **zero body bytes**
on all four frontend/backend request/response legs, and does not log caller
authorization/key headers. Do not add trace policies that emit prompts,
responses or credentials. The optional LLM payload-log category is not enabled.
Foundry's `Trace`/content logging is not enabled. WAF scrubbing masks structured
headers, cookies, query/form/JSON arguments and client IPs in its firewall logs,
without disabling request inspection. This is not a general DLP guarantee:
malformed bodies or a mismatched content type may evade structured scrubbing.
Access logs can still contain IP addresses and request URIs; protect workspace
access accordingly and never send secrets or prompts in URLs.

Retention defaults to 30 days; ingestion uses `PerGB2018` pay-as-you-go pricing.
Private endpoints also incur charges. No daily ingestion cap is set, to avoid
silently stopping incident telemetry; review volumes, cost budgets and retention.
This shared workspace receives metadata from both regions, so choose a different
topology if regional telemetry residency is required.

This enables gateway tracing, **not application/agent SDK instrumentation**,
agent-quality evaluations, availability tests, alert rules or notifications.
Storage/Cosmos/Search service-specific diagnostics are outside this first
monitoring increment. Model-based routing remains pinned with no retry enabled.

## Private access and ownership

- **Workload:** deploys the workspace, Application Insights, AMPLS, its private
  endpoint, the APIM logger and scoped `Monitoring Metrics Publisher` assignment.
- **HubTeam:** enables `enableObservabilityDns=true` in its normal entrypoint,
  adding four Monitor zones while reusing the existing Storage blob zone. It
  alone creates hub DNS links and registers endpoint A records.
- **Both:** validate DNS and private reachability before activating telemetry.

Both resources disable public ingestion and queries. AMPLS uses `PrivateOnly`
for ingestion and query and includes **both** resources. APIM authenticates
ingestion with its existing managed identity; Application Insights and workspace
local/key-based authentication are disabled.

APIM telemetry reaches AMPLS through the routing VNet private endpoint. Resource
diagnostic exports use Azure Monitor's secure Microsoft service channel, not the
APIM private endpoint; public-access disablement does not block those exports.
Existing backends remain private. This does not add a firewall or agent-subnet
egress containment.

Queries, including Logs views in the portal, require a private-connected client
with the hub DNS path and suitable RBAC. Do not reopen public queries for an
external laptop. AMPLS DNS uses shared Monitor endpoints: assess all clients
sharing this resolver before adopting `PrivateOnly`, not only this workload.

## Deployment order

Use the existing subscription, routing RG, approved PE subnet and actual names in
a local copy of `example.bicepparam`. These examples run from this directory.
The deployment identity needs Contributor-equivalent rights in the target RGs
and scoped role-assignment permission on the new Application Insights resource.
HubTeam separately needs its existing central DNS rights.

1. **Workload:** compile/validate and review what-if for `main.bicep` with
   `phase=services`; deploy incrementally. This creates only monitoring services,
   scoped publisher access and the new PE, without a DNS zone group.
2. **Workload:** export that deployment's standard services-type endpoint
   handoff using `..\Export-Handoff.ps1`. It contains the **additional
   monitoring PE**, not replacements for the original 19 endpoint IDs.
3. **HubTeam:** review/deploy `..\hub\main.bicep` with
   `enableObservabilityDns=true` and its existing hub/DNS inputs. For DNS-only
   adoption, leave `spokeVirtualNetworkIds=[]` and use incremental deployment to
   preserve existing peerings without rewriting them. Export its updated
   handoff. No hub or spoke VNet/subnet redeployment is necessary.
4. **HubTeam:** pass the new handoffs to `..\hub\Register-WorkloadDns.ps1`; review its
   what-if, then use `-Apply`. The existing helper preserves unmanaged records
   and uses current approved endpoint metadata, not guessed Monitor IPs.
5. **Both:** validate the AMPLS ingestion/query FQDNs through the hub resolver and
   private HTTPS reachability. Preserve existing DNS records and peerings.
6. **Workload:** review/deploy the same monitoring template with `phase=activate`.
   It configures WAF scrubbing before firewall export, APIM tracing and all four
   resource diagnostic settings. It does not deploy the core workload stack.

For example, after preparing a local parameter file:

```powershell
az deployment group what-if --subscription $Subscription --resource-group $RoutingRg `
  --parameters .\monitoring.local.bicepparam
az deployment group create --subscription $Subscription --resource-group $RoutingRg `
  --name monitoring-services --parameters .\monitoring.local.bicepparam
..\Export-Handoff.ps1 -SubscriptionId $Subscription -ResourceGroupName $RoutingRg `
  -DeploymentName monitoring-services -Path .\monitoring.handoff.json
# Complete HubTeam DNS registration and private validation before activation.
az deployment group what-if --subscription $Subscription --resource-group $RoutingRg `
  --parameters .\monitoring.local.bicepparam phase=activate
az deployment group create --subscription $Subscription --resource-group $RoutingRg `
  --name monitoring-activate --parameters .\monitoring.local.bicepparam phase=activate
```

For existing deployments, read back network/authentication settings and verify
log delivery rather than treating a successful ARM deployment as ingestion
proof. Generate a small authorized request through each existing model route,
record its request ID and check the matching request/dependency and Foundry
records from a private-connected query client. Logs can take time to appear.
Verify that APIM bodies/credentials are absent and WAF fields are scrubbed.

The optional `..\tests\monitor-probe.bicep` deploys a short-lived, private
Container Instance with no listening ports, an inbound-deny NSG and a temporary
identity scoped to `Log Analytics Reader` on this workspace. Get separate
approval for its compute charges and an unused delegated test subnet prefix.
Its NSG blocks `AzurePlatformDNS` using the tag's required wildcard port: ACI appends the platform resolver
even with custom DNS, so this prevents public DNS fallback during private checks.
Supply expected DNS answers from the actual PE metadata, the workspace customer
ID, expected Foundry account names and a UTC start timestamp. The probe checks
DNS, private authenticated queries, actual ingestion and the controlled
`ROUTE_OK`/scanner test's redaction; it prints only aggregate evidence.
Generate that controlled traffic through the existing routes after activation.
Always remove its container, delegated test subnet, NSG, role assignment and
identity using the exact IDs in its `cleanup` output. This probe is not part of
the normal monitoring deployment.

Example queries, from the workspace:

```kusto
AppRequests
| where TimeGenerated > ago(1h)
| project TimeGenerated, OperationId, Name, ResultCode, DurationMs, Success
| order by TimeGenerated desc
```

```kusto
AzureDiagnostics
| where TimeGenerated > ago(1h)
| where ResourceProvider == "MICROSOFT.COGNITIVESERVICES"
| summarize Records=count() by Resource, Category
```

## References

- [APIM Application Insights and managed-identity logging](https://learn.microsoft.com/azure/api-management/api-management-howto-app-insights)
- [Azure Monitor private-link design and diagnostic exports](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design)
- [AMPLS configuration and required DNS zones](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-configure)
- [ACI custom DNS and the appended platform resolver](https://learn.microsoft.com/azure/container-instances/container-instances-custom-dns)
- [Foundry diagnostic logging and token usage](https://learn.microsoft.com/azure/foundry/how-to/diagnostic-logging)
- [WAF sensitive-data protection](https://learn.microsoft.com/azure/web-application-firewall/ag/waf-sensitive-data-protection-configure)
