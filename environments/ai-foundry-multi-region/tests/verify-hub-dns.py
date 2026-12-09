"""Verify an explicit hub resolver without changing the machine's DNS settings."""

import argparse
import ipaddress
import json
import socket
import subprocess
from datetime import datetime, timezone
from pathlib import Path


def query(server, name, tcp):
    command = [
        "dig", f"@{server}", name, "A", "+time=5", "+tries=2",
        "+noall", "+answer", "+comments",
    ]
    if tcp:
        command.append("+tcp")
    result = subprocess.run(command, capture_output=True, text=True, timeout=20)
    if result.returncode or "status: NOERROR" not in result.stdout:
        raise RuntimeError(f"DNS query failed for {name}: {result.stdout} {result.stderr}")
    addresses = set()
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) >= 5 and fields[3] == "A":
            addresses.add(str(ipaddress.IPv4Address(fields[4])))
    if not addresses:
        raise RuntimeError(f"No IPv4 answer for {name}")
    return addresses


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", required=True, type=ipaddress.IPv4Address)
    parser.add_argument("--records", required=True, type=Path)
    parser.add_argument("--public-records", required=True, type=Path)
    args = parser.parse_args()
    records = json.loads(args.records.read_text(encoding="utf-8-sig"))
    public_records = json.loads(args.public_records.read_text(encoding="utf-8-sig"))
    if not records or not public_records:
        raise RuntimeError("Expected central records and authoritative NIC FQDN metadata")
    cases = {}
    for record in public_records:
        cases.setdefault(record["name"], set()).update(record["ipAddresses"])
    checks = 0
    for record in records:
        if not record["zoneName"].startswith("privatelink."):
            raise RuntimeError(f"Unexpected private zone: {record['zoneName']}")
        cases.setdefault(f"{record['name']}.{record['zoneName']}", set()).update(record["ipAddresses"])
    for name, addresses in cases.items():
        expected = {str(ipaddress.IPv4Address(value)) for value in addresses}
        if not expected:
            raise RuntimeError("Expected endpoint IP set is empty")
        for tcp in (False, True):
            actual = query(str(args.server), name, tcp)
            if actual != expected:
                raise RuntimeError(f"Wrong answer for {name}: expected {expected}, got {actual}")
            checks += 1
    public = query(str(args.server), "www.microsoft.com", False)
    if any(not ipaddress.IPv4Address(value).is_global for value in public):
        raise RuntimeError("Public-name resolution returned a non-global address")
    targets = sorted({
        value for record in records
        if record["zoneName"] in ("privatelink.openai.azure.com", "privatelink.azure-api.net")
        for value in record["ipAddresses"]
    })
    for address in targets:
        with socket.create_connection((address, 443), timeout=10):
            pass
    proof = {
        "passed": True,
        "verifiedAt": datetime.now(timezone.utc).isoformat(),
        "resolver": str(args.server),
        "privateRecords": len(records),
        "authoritativePublicNames": len(public_records),
        "dnsQueries": checks,
        "protocols": ["UDP", "TCP"],
        "privateAndPublicAliases": True,
        "publicResolution": True,
        "reachableHttpsEndpoints": targets,
        "changedMachineDnsSettings": False,
    }
    print("HUB_DNS_PROOF:" + json.dumps(proof, separators=(",", ":")))


if __name__ == "__main__":
    main()
