# AI Gateway: model pinning and regional retries

This is a configuration guide, not a deployment. The examples below do not change
the gateway, enable failover, create test APIs, or provision model capacity.
The lab already has model-based routing; the retry examples are optional.

## 1. Pin a model to a region

Clients use one endpoint: `POST /openai/v1/chat/completions`. API Management
(APIM), behind Application Gateway/WAF, reads the request's case-sensitive `model`
field and selects an allowlisted backend.

| Client model | Pinned endpoint region | Foundry deployment | Observed model version |
|---|---|---|---|
| `gpt-5-mini` | West US 3 | `routing-demo` | `2025-08-07` |
| `gpt-5.4-nano` | Central US | `routing-nano` | `2026-03-17` |

These are the lab's deployed mappings and versions at the time of writing, not
availability guarantees for a new environment. The deployments permit automatic
default-version upgrades, so recheck compatibility before enabling failover.

The existing [`model-routing.bicep`](routing/model-routing.bicep) accepts
this configuration. For example, a parameter file placed in this directory would
look like:

```bicep
using './routing/model-routing.bicep'

param apimName = 'apim-foundry-3eo2fxxuqgt2y'
param mini = {
  model: 'gpt-5-mini'
  region: 'westus3'
  accountName: 'ais-ukg-foundry-dev-westus3'
  endpoint: 'https://cog-acc-ukg-foundry-dev-westus3.openai.azure.com'
  deploymentName: 'routing-demo'
}
param nano = {
  model: 'gpt-5.4-nano'
  region: 'centralus'
  accountName: 'ais-ukg-foundry-dev-centralus'
  endpoint: 'https://cog-acc-ukg-foundry-dev-centralus.openai.azure.com'
  deploymentName: 'routing-nano'
}
```

The selection and validation are implemented in
[`model-routing-policy.xml`](routing/model-routing-policy.xml):

- `model=gpt-5-mini` selects West US 3, regardless of a caller's region header or
  query parameter. The policy does not use caller-supplied backend URLs.
- `model=gpt-5.4-nano` selects Central US.
- Missing, non-string or unknown models are rejected with HTTP 400, not routed to
  an arbitrary default. Invalid JSON is rejected by APIM or earlier by the WAF.
- APIM changes the outgoing `model` to the regional deployment name, for example
  `routing-demo`, while preserving the other request fields.
- The policy inherits the service-level Entra authorization policy, then uses
  APIM's managed identity for Foundry. Preserve both controls when adapting it.
- Service FQDNs resolve to private endpoints through the central DNS path.
  Public access remains disabled on APIM and the regional backends.

**Strict pinning means no cross-region fallback.** If the pinned backend returns
429, return that error rather than use another region. The existing explicit
regional URLs also remain pinned; changing the shared API does not change them.

**Endpoint pinning is not a compute-residency guarantee.** The lab uses
GlobalStandard deployments. A requirement to process inference within a specific
region needs a supported regional deployment option and validated service/data
residency commitments, not just this routing policy.

### Demonstrate the model-to-region selection

The following is an example to run yourself, not a test executed by this guide.
It sends two small inference requests and would incur normal model usage charges.
Use PowerShell 7 from the lab working directory, where the approved public demo
certificate is saved as `routing-state\routing-demo-trust.pem`. For another
environment, use its trusted certificate/CA; do not bypass TLS verification.

```powershell
$gateway = 'https://aigw-3eo2fxxuqgt2y.westus3.cloudapp.azure.com'
$token = az account get-access-token `
  --subscription fe53f2b0-130a-4d0d-aeb6-da1b23a853cc `
  --resource https://cognitiveservices.azure.com `
  --query accessToken --output tsv --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'Could not acquire the caller token' }

foreach ($model in @('gpt-5-mini', 'gpt-5.4-nano')) {
  $body = @{
    model = $model
    messages = @(@{ role = 'user'; content = 'Reply with ROUTE_OK.' })
    max_completion_tokens = 512
    reasoning_effort = 'low'
  } | ConvertTo-Json -Depth 10 -Compress

  $body | curl.exe --silent --show-error --include `
    --cacert .\routing-state\routing-demo-trust.pem `
    --user-agent FoundryRoutingProof/1.0 `
    --header "Authorization: Bearer $token" `
    --header 'Content-Type: application/json' `
    --data-binary '@-' "$gateway/openai/v1/chat/completions"
  if ($LASTEXITCODE -ne 0) { throw "Request failed for $model" }
}
Remove-Variable token
```

Use an identity authorized by the gateway's Entra policy. The lab restricts callers
to its configured operator; an arbitrary tenant user or API key is not enough.
The explicit user-agent avoids the lab WAF's scanner-client signature.

Inspect the HTTP status as well as the response headers:

| Request model | Expected `X-Routing-Region` | Expected `X-Routing-Backend` |
|---|---|---|
| `gpt-5-mini` | `westus3` | `ais-ukg-foundry-dev-westus3` |
| `gpt-5.4-nano` | `centralus` | `ais-ukg-foundry-dev-centralus` |

`X-Routing-Model` reports the requested model alias. These headers describe
gateway routing, not where GlobalStandard ultimately executes inference.

## 2. Choose strict pinning OR a preferred region with failover

These are different policies:

| Mode | On a backend 429 | Appropriate when |
|---|---|---|
| Strict pinning | Return 429 from the selected region | A request must not be forwarded to another region |
| Preferred primary | Retry once against an approved equivalent deployment in another region | The application explicitly permits regional failover |

For the optional example below, Region A is West US 3 and Region B is Central US.
Both already contain `routing-demo`, with the same observed `gpt-5-mini` version.
The lab has `gpt-5.4-nano` only in Central US: leave it pinned. Never silently
substitute mini for nano, or vice versa, to make a retry succeed.

Before allowing failover, match the model/version, deployment API, deployment
names or explicit name mapping, supported request features, content-filter
configuration, identity permissions and data handling requirements. Confirm
capacity/quota independently; another endpoint does not guarantee independent
capacity or immunity from a shared service incident.

## 3. Optional policy: one backend 429 retry from A to B

This is a proposed replacement for the **`<backend>` section only** of the
existing model-routing API policy. It is not a complete standalone policy.
Keep its existing inbound validation, route selection, body rewrite,
managed-identity authentication and outbound headers. Do not apply it at global
scope or to explicitly regional APIs unless their contract permits failover.

```xml
<backend>
  <retry
      condition="@(context.Response != null &amp;&amp; context.Response.StatusCode == 429 &amp;&amp; (string)context.Variables[&quot;requested-model&quot;] == &quot;gpt-5-mini&quot;)"
      count="1"
      interval="1"
      first-fast-retry="true">
    <set-variable
        name="routing-attempt"
        value="@(context.Variables.GetValueOrDefault&lt;int&gt;(&quot;routing-attempt&quot;, 0) + 1)" />
    <choose>
      <when condition="@((int)context.Variables[&quot;routing-attempt&quot;] == 2)">
        <set-backend-service base-url="https://cog-acc-ukg-foundry-dev-centralus.openai.azure.com" />
        <set-variable name="routing-region" value="centralus" />
        <set-variable name="routing-account" value="ais-ukg-foundry-dev-centralus" />
        <set-variable name="routing-deployment" value="routing-demo" />
      </when>
    </choose>
    <forward-request
        timeout="120"
        buffer-request-body="true"
        buffer-response="false"
        fail-on-error-status-code="false" />
  </retry>
</backend>
```

APIM runs the child policies once before checking the retry condition:

1. The inbound policy selects A for mini and rewrites its outgoing model to
   `routing-demo`. Attempt 1 forwards that request normally.
2. Only an HTTP 429 **from the backend**, for the mini route, causes attempt 2.
   The gateway switches to B and replays the buffered request body.
3. If B also returns 429, that response and its `Retry-After` header pass through.
   There is no third attempt and no A-to-B-to-A loop.

Both deployments must be named `routing-demo` for this exact example: changing
`routing-deployment` after the inbound body rewrite does not itself rewrite the
already buffered JSON. If deployment names differ, adapt and test per-attempt
body mapping instead of changing only the backend hostname.

`count="1"` means one retry, or at most two upstream inference attempts.
`first-fast-retry="true"` makes the failover immediate; `interval="1"` is not
a one-second delay before that first retry. `buffer-request-body="true"` enables
body replay. `fail-on-error-status-code="false"` lets the retry inspect a 429
instead of handing it directly to `on-error`.

An APIM inbound rate-limit/token-limit 429 is different: it never reaches this
backend block, and must not be bypassed by regional failover.

The existing outbound headers use `routing-region` and `routing-account`, so they
will identify B after the proposed retry. For additional visibility, this optional
header can be added inside the existing `<outbound>` section:

```xml
<set-header name="X-Routing-Attempts" exists-action="override">
  <value>@(context.Variables.GetValueOrDefault&lt;int&gt;("routing-attempt", 1).ToString())</value>
</set-header>
```

### Streaming boundary

Keep `buffer-response="false"` for SSE. Failover is only possible when the backend
rejects the request before a successful stream is committed to the caller.
**Never replay after HTTP 200 headers or tokens have been sent.** An error inside
a 200 SSE stream, or a mid-stream disconnect, cannot be transparently converted
into a new regional completion. Surface the interruption to the client.

The retry condition examines the HTTP status, not error objects inside SSE
events. Verify the initial-429-then-streaming-success behavior on the actual
gateway before adopting this example; no live retry/fault-injection test was
performed for this documentation.

## 4. Recommended production retry policy

There is no universal retry count for every LLM workload. A conservative starting
point for interactive, stateless chat completions is:

| Concern | Recommended starting behavior |
|---|---|
| Gateway retries | At most one immediate failover to a healthy, approved same-model backend |
| Backend 429 | Use the alternate region if allowed; do not immediately retry the throttled backend |
| Backend cooldown | Honor `Retry-After` for that backend; do not hold the current request open for a long cooldown |
| Both regions unavailable | Return the final failure and applicable retry guidance; avoid an unbounded gateway queue |
| 400, 401, 403, 404 | Do not retry; correct the request, authorization or deployment configuration |
| 500, 502, 503, 504 or connection timeout | Consider separately, only for replay-safe operations; processing may already have occurred |
| Streaming | Retry only a rejection before successful response commitment; never replay partial output |
| Stateful agents and tool calls | Do not blindly replay across regions; threads, files and side effects may not be portable or idempotent |

Pair retries with token-rate and concurrency admission controls keyed to an
authenticated client/tenant and model. The lab's IP-based request counter is a
demo throttle, not production fairness for clients behind a shared gateway.

### Prevent retry storms and repeated hits on a throttled region

The simple XML example is **per-request failover only**. It does not remember
that A was throttled: the next new request starts at A again.

For production, consider APIM backend entities and a **per-model priority pool**:

- Give the primary backend priority 1 and its equivalent secondary priority 2.
  Lower-priority backends are selected when higher-priority members are unavailable
  because their circuit breakers have tripped; priority alone is not failover.
- Configure a 429 circuit breaker per model/backend, rather than inadvertently
  suppressing unrelated models sharing an account. A starting configuration is one
  429 in a 10-second observation interval, a 30-second fallback trip duration, and
  `acceptRetryAfter=true`. Tune using real traffic. The provider's `Retry-After`
  can override the fallback duration and can be much longer.
- Reference the pool with `set-backend-service backend-id="..."` and retain a
  bounded retry so the request that receives the first 429 can be reselected.
  This is an alternative backend configuration, not something the URL-switching
  example above already implements.
- Account for circuit-open/all-members-unavailable responses, including APIM 503,
  separately from a backend's 429. Do not add blanket retries for all errors.
- Backend pool/breaker state is approximate across gateway instances, not a
  globally synchronized rate limiter. Recheck behavior on the selected tier.
  Circuit breakers are not supported on Consumption; this lab uses Standard v2.
- When using a pool, report the actual serving backend in telemetry. Static
  primary-region response headers would be misleading after pool failover.

### Coordinate with client retries and deadlines

Choose an overall attempt and latency budget, not independent budgets at every
layer. A useful initial setup is the one gateway failover above and SDK automatic
retries disabled, for example `max_retries=0` in the OpenAI Python client.
Three client attempts combined with two gateway attempts can generate six
upstream attempts for one user action.

If clients own recovery after a final 429, use bounded exponential backoff with
full jitter and honor server retry guidance, including provider-specific
millisecond headers where applicable. When no guidance exists, a starting
schedule is a random delay up to 1, then 2, then 4 seconds, capped by the remaining
deadline and a small total attempt budget. Do not reduce a longer `Retry-After`
to this short schedule or automatically wait past the caller's deadline.

The sample retains the lab's 120-second APIM timeout for context, **not** as an
ideal universal setting. `forward-request timeout` limits waiting for response
headers, not total streamed generation time. The lab's Application Gateway backend
request timeout is also 120 seconds. Two sequential 120-second attempts do not
fit that same budget. Align client, AppGW and APIM deadlines, reserve time for
failover, and choose per-attempt limits using measured time-to-first-token and
model latency. Long-running reasoning workloads may need a different API pattern.

## 5. Review and validation before applying

Keep the public-access lockdown, private DNS/peering, backend TLS validation,
managed identity and caller authorization unchanged. Do not introduce a
caller-controlled backend URL or a public-access exception to implement retries.

In an approved staging environment, verify:

1. Both model aliases select their configured region; unsupported models and
   attempted region-header overrides do not escape the allowlist.
2. A controlled A=429/B=200 case makes exactly two upstream calls, preserves
   request fields/body and reports B as the serving region.
3. A=429/B=429 stops after two calls and preserves final retry guidance. A=200,
   an inbound APIM rate-limit 429, and non-retriable errors do not trigger failover.
4. Nano remains pinned, and explicit regional APIs remain unchanged.
5. SSE success remains unbuffered; partial-stream failures do not cause replay.
6. Under sustained throttling, circuit cooldown, overall deadlines and client
   retry budgets behave as intended. No authorization bypass is introduced.

Use controlled fault injection rather than deliberately exhausting real model
quota. Log request IDs, model alias, selected region/backend, attempt count,
latency and status, but not prompt bodies, generated content or bearer tokens.

## References

- [APIM retry policy, including switch-backend-on-429 example](https://learn.microsoft.com/azure/api-management/retry-policy)
- [APIM forward-request: request replay, timeouts and SSE buffering](https://learn.microsoft.com/azure/api-management/forward-request-policy)
- [APIM backend pools, priorities and circuit breakers](https://learn.microsoft.com/azure/api-management/backends)
- [Routing and operational boundaries](README.md#routing-and-operational-boundaries)
