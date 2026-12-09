import json
import os
from pathlib import Path
import socket
import time
import urllib.error
import urllib.parse
import urllib.request


def emit(event, **fields):
    print(json.dumps({"event": event, **fields}), flush=True)


emit("dns-configuration", nameServers=[
    line.split()[1]
    for line in Path("/etc/resolv.conf").read_text().splitlines()
    if line.startswith("nameserver ")
])
expected = json.loads(os.environ["EXPECTED_DNS"])
for hostname, addresses in expected.items():
    actual = sorted({entry[4][0] for entry in socket.getaddrinfo(hostname, 443, socket.AF_INET)})
    if set(actual) != set(addresses):
        raise RuntimeError(f"Unexpected DNS answer for {hostname}: {actual}, expected {addresses}")
    emit("private-dns", hostname=hostname, addresses=actual)

identity_url = "http://169.254.169.254/metadata/identity/oauth2/token?" + urllib.parse.urlencode({
    "api-version": "2018-02-01",
    "resource": "https://api.loganalytics.io",
    "client_id": os.environ["IDENTITY_CLIENT_ID"],
})
identity_request = urllib.request.Request(identity_url, headers={"Metadata": "true"})
with urllib.request.urlopen(identity_request, timeout=30) as response:
    bearer = json.load(response)["access_token"]

endpoint = "https://api.loganalytics.azure.com/v1/workspaces/" + os.environ["WORKSPACE_CUSTOMER_ID"] + "/query"


def query(kql):
    request = urllib.request.Request(
        endpoint,
        data=json.dumps({"query": kql}).encode(),
        headers={"Authorization": "Bearer " + bearer, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        result = json.load(response)
    if "error" in result:
        raise RuntimeError("Query returned an error: " + json.dumps(result["error"]))
    table = result["tables"][0]
    return [dict(zip([column["name"] for column in table["columns"]], row)) for row in table["rows"]]


for attempt in range(20):
    try:
        query("print PrivateQueryVerified=1")
        break
    except urllib.error.HTTPError as error:
        if error.code != 403 or attempt == 19:
            raise
        emit("waiting-for-read-role", attempt=attempt + 1, status=error.code)
        time.sleep(15)

emit("private-query-verified")
start = os.environ["NOT_BEFORE"]
required = {"AppRequests", "AppDependencies", "ApiManagementGatewayLogs", "AGWAccessLogs", "AGWFirewallLogs"}
expected_accounts = {name.lower() for name in json.loads(os.environ["EXPECTED_ACCOUNTS"])}
kql = f"""
union isfuzzy=true withsource=SourceTable AppRequests, AppDependencies, ApiManagementGatewayLogs,
    AGWAccessLogs, AGWFirewallLogs, AzureDiagnostics
| where TimeGenerated >= datetime({start})
| extend SourceResource=tostring(column_ifexists("Resource", "")),
    LogCategory=tostring(column_ifexists("Category", ""))
| summarize Records=count(), LastSeen=max(TimeGenerated) by SourceTable, SourceResource, LogCategory
"""
for attempt in range(30):
    try:
        records = query(kql)
    except urllib.error.HTTPError as error:
        body = error.read().decode()
        if error.code != 400 or ("Failed to resolve" not in body and "SEM0100" not in body):
            raise RuntimeError(f"Unexpected log-query HTTP {error.code}: {body}") from error
        records = []
        emit("waiting-for-log-tables", attempt=attempt + 1)
    if records:
        emit("ingestion-snapshot", records=records)
    tables = {row["SourceTable"].split(".")[-1] for row in records}
    regions = {
        row["SourceResource"].lower()
        for row in records
        if row["SourceTable"].split(".")[-1] == "AzureDiagnostics"
        and row["LogCategory"] in {"RequestResponse", "AzureOpenAIRequestUsage"}
    }
    if required.issubset(tables) and expected_accounts.issubset(regions):
        privacy = query(f"""
union AppRequests, AppDependencies, ApiManagementGatewayLogs, AzureDiagnostics
| where TimeGenerated >= datetime({start})
| extend Serialized=tostring(pack_all())
| summarize BodyCanaryRows=countif(Serialized contains "ROUTE_OK"),
    BearerRows=countif(Serialized contains "Bearer ey")
""")[0]
        if privacy["BodyCanaryRows"] or privacy["BearerRows"]:
            raise RuntimeError("Controlled prompt text or bearer credentials were found in telemetry")
        waf = query(f"""
AGWFirewallLogs
| where TimeGenerated >= datetime({start})
| extend Serialized=tostring(pack_all())
| summarize ScrubbedRows=countif(Serialized contains "******"),
    UnmaskedScannerRows=countif(Serialized contains "python-urllib")
""")[0]
        if not waf["ScrubbedRows"] or waf["UnmaskedScannerRows"]:
            raise RuntimeError("WAF field redaction was not confirmed")
        emit("telemetry-verified", records=records, privacy=privacy, waf=waf)
        break
    time.sleep(30)
else:
    raise RuntimeError("Not all gateway and regional Foundry telemetry arrived within the validation window")
