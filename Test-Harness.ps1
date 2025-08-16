<#!
.SYNOPSIS
  Minimal test harness to preview service states vs a desired JSON, without making changes.
.DESCRIPTION
  Loads a desired-services JSON file, inspects current service configuration,
  and prints a fixed-width table. Does not require admin and makes no changes.
.PARAMETER JsonPath
  Path to a JSON file in the format of desired-services.sample.json.
.PARAMETER Properties
  Optional ordered property list for output.
.EXAMPLE
  .\Test-Harness.ps1 -JsonPath .\desired-services.sample.json
#>
[CmdletBinding()]
param(
  [string]$JsonPath = (Join-Path $PSScriptRoot 'desired-services.sample.json'),
  [string[]]$Properties = @('Name','CurrentMode','DesiredMode','CurrentDelay','DesiredDelay','Exists','Note')
)

function Get-ServiceState([string]$Name) {
  try {
    $svc = Get-Service -Name $Name -ErrorAction Stop
    $cfg = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$Name'" -ErrorAction Stop
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    $delayed = Get-ItemProperty -Path $regPath -Name 'DelayedAutostart' -ErrorAction SilentlyContinue
    [pscustomobject]@{
      Name        = $svc.Name
      DisplayName = $svc.DisplayName
      StartMode   = $cfg.StartMode
      DelayedAuto = if ($delayed) { [int]$delayed.DelayedAutostart } else { 0 }
      State       = $svc.Status
    }
  } catch {
    $null
  }
}

if (-not (Test-Path -LiteralPath $JsonPath)) {
  throw "JSON file not found: $JsonPath"
}

$desired = Get-Content -LiteralPath $JsonPath -Raw | ConvertFrom-Json
if ($null -eq $desired) { throw "Could not parse JSON from $JsonPath" }

$rows = foreach ($d in $desired) {
  $name = [string]$d.Name
  $wantMode = [string]$d.StartMode
  $wantDelay = [int]$d.DelayedAuto
  $note = [string]$d.Note

  $cur = Get-ServiceState -Name $name
  if ($null -eq $cur) {
    [pscustomobject]@{
      Name= $name; CurrentMode=$null; DesiredMode=$wantMode; CurrentDelay=$null; DesiredDelay=$wantDelay; Exists=$false; Note=$note
    }
  } else {
    [pscustomobject]@{
      Name= $name; CurrentMode=$cur.StartMode; DesiredMode=$wantMode; CurrentDelay=[int]$cur.DelayedAuto; DesiredDelay=$wantDelay; Exists=$true; Note=$note
    }
  }
}

# Render output using the helper
$printer = Join-Path $PSScriptRoot 'Print-Result.ps1'
$rows | & $printer -Properties $Properties
