#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Stores Cloudflare credentials and registers a scheduled DDNS task.

.EXAMPLE
  .\install-cloudflare-ddns-task.ps1
#>
[CmdletBinding()]
param(
    [string] $ZoneName = 'bergenion.online',
    [string] $RecordName = 'home',
    [bool] $Proxied = $false,
    [string] $TaskName = 'CloudflareDDNS',
    [int] $IntervalMinutes = 5,
    [string] $InstallDir = "$env:ProgramData\CloudflareDDNS"
)

$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script in an elevated PowerShell session (Run as administrator).'
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceScript = Join-Path $scriptDir 'cloudflare-ddns.ps1'
if (-not (Test-Path $sourceScript)) {
    throw "cloudflare-ddns.ps1 was not found next to this installer: $sourceScript"
}

Write-Host 'Cloudflare API token (input is hidden):' -ForegroundColor Cyan
$secureToken = Read-Host -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)
try {
    $token = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
}
finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
}

if ([string]::IsNullOrWhiteSpace($token)) {
    throw 'API token cannot be empty.'
}

Write-Host "Zone ID for $ZoneName (press Enter to auto-detect on each run):" -ForegroundColor Cyan
$zoneId = Read-Host
$zoneId = $zoneId.Trim()

if (-not (Test-Path $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

$targetScript = Join-Path $InstallDir 'cloudflare-ddns.ps1'
Copy-Item -Path $sourceScript -Destination $targetScript -Force

[System.Environment]::SetEnvironmentVariable('CF_API_TOKEN', $token, 'Machine')
if ([string]::IsNullOrWhiteSpace($zoneId)) {
    [System.Environment]::SetEnvironmentVariable('CF_ZONE_ID', $null, 'Machine')
}
else {
    [System.Environment]::SetEnvironmentVariable('CF_ZONE_ID', $zoneId, 'Machine')
}

$proxiedSwitch = if ($Proxied) { '-Proxied:$true' } else { '-Proxied:$false' }
$actionArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$targetScript`" -ZoneName $ZoneName -RecordName $RecordName $proxiedSwitch"

$action = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument $actionArgs

$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
    -RepetitionDuration ([TimeSpan]::MaxValue)

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2)

$principal = New-ScheduledTaskPrincipal `
    -UserId 'SYSTEM' `
    -LogonType ServiceAccount `
    -RunLevel Highest

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Force | Out-Null

Start-ScheduledTask -TaskName $TaskName

Write-Host ''
Write-Host 'Installed successfully.' -ForegroundColor Green
Write-Host "Script:      $targetScript"
Write-Host "Task:        $TaskName (every $IntervalMinutes min)"
Write-Host "Record:      $RecordName.$ZoneName"
Write-Host "Log:         $env:ProgramData\CloudflareDDNS\ddns.log"
Write-Host ''
Write-Host 'Check result:' -ForegroundColor Cyan
Write-Host "  Get-ScheduledTaskInfo -TaskName $TaskName"
Write-Host "  Get-Content `"$env:ProgramData\CloudflareDDNS\ddns.log`" -Tail 5"
