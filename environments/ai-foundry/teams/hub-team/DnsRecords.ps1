function ConvertFrom-PrivateDnsZoneGroups {
    param([Parameter(Mandatory)][object[]] $ZoneGroups)
    if (!$ZoneGroups.Count) { throw 'No existing DNS zone-group metadata was supplied' }
    foreach ($group in $ZoneGroups) {
        if ($group.properties.provisioningState -ne 'Succeeded' -or !$group.properties.privateDnsZoneConfigs.Count) {
            throw 'Existing DNS zone group is not ready'
        }
        foreach ($config in $group.properties.privateDnsZoneConfigs) {
            if ($config.properties.provisioningState -ne 'Succeeded' -or !$config.properties.recordSets.Count) {
                throw 'Existing DNS zone configuration has no ready record metadata'
            }
            $zoneName = ($config.properties.privateDnsZoneId -split '/')[-1]
            foreach ($record in $config.properties.recordSets) {
                if ($record.provisioningState -ne 'Succeeded' -or $record.recordType -ne 'A' -or
                    !$record.recordSetName -or ([string]$record.fqdn).TrimEnd('.') -ine "$($record.recordSetName).$zoneName") {
                    throw 'Existing DNS zone-group record is not a ready, matching A record'
                }
                @{ fqdn = $record.fqdn; ipAddresses = @($record.ipAddresses) }
            }
        }
    }
}

function ConvertTo-PrivateDnsRecords {
    param(
        [Parameter(Mandatory)][object[]] $Endpoints,
        [Parameter(Mandatory)][string[]] $ZoneNames
    )
    $records = @{}
    if (!$Endpoints.Count -or !$ZoneNames.Count) { throw 'Endpoints and central DNS zones must not be empty' }
    foreach ($endpoint in $Endpoints) {
        $connections = @($endpoint.properties.privateLinkServiceConnections) + @($endpoint.properties.manualPrivateLinkServiceConnections)
        $connections = @($connections | Where-Object { $null -ne $_ })
        if ($endpoint.properties.provisioningState -ne 'Succeeded' -or !$connections.Count -or @($connections | Where-Object { $_.properties.privateLinkServiceConnectionState.status -ne 'Approved' }).Count) {
            throw "Private endpoint is not ready and approved: $($endpoint.id)"
        }
        if (!$endpoint.properties.customDnsConfigs.Count) {
            throw "No DNS metadata for $($endpoint.id). Supply independently reviewed records to dns-records.bicep; do not guess an IP or use public DNS."
        }
        foreach ($config in $endpoint.properties.customDnsConfigs) {
            $fqdn = ([string]$config.fqdn).TrimEnd('.').ToLowerInvariant()
            if ($fqdn -notmatch '^[a-z0-9-]+(\.[a-z0-9-]+)+$') { throw "Invalid endpoint DNS name: $fqdn" }
            $zoneMatches = @(
                foreach ($zone in $ZoneNames) {
                    if (!$zone.StartsWith('privatelink.', [StringComparison]::OrdinalIgnoreCase)) { throw "Unexpected central DNS zone: $zone" }
                    $suffix = ".$($zone.ToLowerInvariant())"
                    $publicSuffix = ".$($zone.Substring('privatelink.'.Length).ToLowerInvariant())"
                    if ($fqdn.EndsWith($suffix, [StringComparison]::Ordinal)) {
                        @{ zoneName = $zone; name = $fqdn.Substring(0, $fqdn.Length - $suffix.Length) }
                    } elseif ($fqdn.EndsWith($publicSuffix, [StringComparison]::Ordinal)) {
                        @{ zoneName = $zone; name = $fqdn.Substring(0, $fqdn.Length - $publicSuffix.Length) }
                    }
                }
            )
            if ($zoneMatches.Count -ne 1 -or [string]::IsNullOrWhiteSpace($zoneMatches[0].name)) {
                throw "Endpoint DNS name must match exactly one approved central zone: $fqdn"
            }
            $addresses = @($config.ipAddresses)
            if (!$addresses.Count) { throw "No private IPs for $fqdn" }
            foreach ($address in $addresses) {
                $parsed = $null
                if (![System.Net.IPAddress]::TryParse([string]$address, [ref]$parsed) -or $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
                    throw "Expected an IPv4 private endpoint address for $fqdn"
                }
            }
            $match = $zoneMatches[0]
            $key = "$($match.zoneName)/$($match.name)"
            if (!$records.ContainsKey($key)) {
                $records[$key] = @{ zoneName = $match.zoneName; name = $match.name; ipAddresses = @() }
            }
            $records[$key].ipAddresses = @(@($records[$key].ipAddresses) + $addresses | Sort-Object -Unique)
        }
    }
    @($records.Values | Sort-Object zoneName, name)
}
