#Requires -Version 5.1
<#
.SYNOPSIS
  Updates a Cloudflare A record when the public IP changes.

.PARAMETER ZoneName
  DNS zone, e.g. bergenion.online

.PARAMETER RecordName
  Hostname without zone (home) or FQDN (home.bergenion.online).

.PARAMETER Proxied
  Cloudflare proxy (orange cloud). Use $false for SSH/RDP.
#>
[CmdletBinding()]
param(
    [string] $ZoneName = 'bergenion.online',
    [string] $RecordName = 'home',
    [bool] $Proxied = $false,
    [string] $LogPath = "$env:ProgramData\CloudflareDDNS\ddns.log"
)

$ErrorActionPreference = 'Stop'

function Write-DdnsLog {
    param([string] $Message)
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
    $dir = Split-Path -Parent $LogPath
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}

function Get-CfHeaders {
    $token = [Environment]::GetEnvironmentVariable('CF_API_TOKEN', 'Machine')
    if ([string]::IsNullOrWhiteSpace($token)) {
        $token = $env:CF_API_TOKEN
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'CF_API_TOKEN is not set. Run install-cloudflare-ddns-task.ps1 or set a machine environment variable.'
    }
    return @{
        Authorization = "Bearer $token"
        'Content-Type' = 'application/json'
    }
}

function Get-Fqdn {
    if ($RecordName -match '\.') {
        return $RecordName.ToLowerInvariant()
    }
    return ('{0}.{1}' -f $RecordName, $ZoneName).ToLowerInvariant()
}

function Get-ZoneId {
    param($Headers)
    $zoneId = [Environment]::GetEnvironmentVariable('CF_ZONE_ID', 'Machine')
    if (-not [string]::IsNullOrWhiteSpace($zoneId)) {
        return $zoneId
    }

    $uri = "https://api.cloudflare.com/client/v4/zones?name=$ZoneName"
    $response = Invoke-RestMethod -Uri $uri -Headers $Headers -Method Get
    if (-not $response.success -or $response.result.Count -lt 1) {
        throw "Zone '$ZoneName' was not found or token lacks Zone Read permission."
    }
    return $response.result[0].id
}

function Get-PublicIp {
    $endpoints = @(
        'https://api.ipify.org',
        'https://ifconfig.me/ip',
        'https://icanhazip.com'
    )
    foreach ($endpoint in $endpoints) {
        try {
            $ip = (Invoke-RestMethod -Uri $endpoint -TimeoutSec 15).ToString().Trim()
            if ($ip -match '^\d{1,3}(\.\d{1,3}){3}$') {
                return $ip
            }
        }
        catch {
            continue
        }
    }
    throw 'Could not detect public IP address.'
}

try {
    $headers = Get-CfHeaders
    $fqdn = Get-Fqdn
    $zoneId = Get-ZoneId -Headers $headers
    $publicIp = Get-PublicIp

    $encodedName = [Uri]::EscapeDataString($fqdn)
    $listUri = "https://api.cloudflare.com/client/v4/zones/$zoneId/dns_records?type=A&name=$encodedName"
    $list = Invoke-RestMethod -Uri $listUri -Headers $headers -Method Get

    if (-not $list.success) {
        throw "Failed to list DNS records for $fqdn."
    }

    $body = @{
        type    = 'A'
        name    = $fqdn
        content = $publicIp
        ttl     = 1
        proxied = $Proxied
    } | ConvertTo-Json

    if ($list.result.Count -eq 0) {
        $createUri = "https://api.cloudflare.com/client/v4/zones/$zoneId/dns_records"
        $result = Invoke-RestMethod -Uri $createUri -Headers $headers -Method Post -Body $body
        if (-not $result.success) {
            throw "Failed to create A record for $fqdn."
        }
        Write-DdnsLog "Created $fqdn -> $publicIp"
        Write-Output "Created $fqdn -> $publicIp"
        exit 0
    }

    $record = $list.result[0]
    if ($record.content -eq $publicIp -and [bool]$record.proxied -eq $Proxied) {
        Write-DdnsLog "No change: $fqdn already points to $publicIp"
        Write-Output "No change: $fqdn already points to $publicIp"
        exit 0
    }

    $updateUri = "https://api.cloudflare.com/client/v4/zones/$zoneId/dns_records/$($record.id)"
    $result = Invoke-RestMethod -Uri $updateUri -Headers $headers -Method Put -Body $body
    if (-not $result.success) {
        throw "Failed to update A record for $fqdn."
    }

    Write-DdnsLog "Updated $fqdn: $($record.content) -> $publicIp"
    Write-Output "Updated $fqdn: $($record.content) -> $publicIp"
}
catch {
    Write-DdnsLog "ERROR: $($_.Exception.Message)"
    Write-Error $_.Exception.Message
    exit 1
}
