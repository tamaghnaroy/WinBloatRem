<#
.SYNOPSIS
  Dump process & service RAM usage (tables + CSV/JSON).
.DESCRIPTION
  - Processes: Name, Id, WorkingSet(MB), Private(MB), Paged(MB), CPU(s), StartTime, Path.
  - Services: Service -> PID mapping, Host image, WorkingSet(MB) of the host process,
              flag if shared host (svchost), optional proportional split per service.
  - Outputs pretty tables to console and writes CSV + JSON to an output directory.

.PARAMETER OutDir
  Directory to write CSV/JSON. Default: "$env:TEMP\RamScan-<timestamp>".

.PARAMETER PerServiceApprox
  If set, adds an *ApproxWS_MB* column that divides a host process Working Set (WS)
  among services sharing that PID (simple equal split; rough).

.NOTES
  Working Set (WS) = resident bytes currently in RAM.
  Private Bytes ≈ memory committed *exclusively* by a process (not shared).
  Conversions: MB = bytes / (1024*1024).
#>

[CmdletBinding()]
param(
  [string]$OutDir,
  [switch]$PerServiceApprox
)

# --- Helpers ---
function To-MB([long]$bytes) { [Math]::Round($bytes / 1MB, 2) }

function Get-ProcessRows {
  $procs = Get-Process | Sort-Object ProcessName
  foreach ($p in $procs) {
    $path = $null
    $start = $null
    try { $path = $p.Path } catch {}
    try { $start = $p.StartTime } catch {}
    [pscustomobject]@{
      Name        = $p.ProcessName
      Id          = $p.Id
      WS_MB       = To-MB $p.WorkingSet64
      Private_MB  = if ($p.PrivateMemorySize64) { To-MB $p.PrivateMemorySize64 } else { $null }
      Paged_MB    = if ($p.PagedMemorySize64)   { To-MB $p.PagedMemorySize64 }   else { $null }
      CPU_s       = $p.CPU
      StartTime   = $start
      Path        = $path
    }
  }
}

function Get-ServiceRows {
  # Pull Win32_Service (has ProcessId/StartMode) and current service status together
  $wmi = Get-CimInstance Win32_Service
  $svcByName = @{}
  foreach ($w in $wmi) { $svcByName[$w.Name] = $w }

  $procs = @{}
  foreach ($p in Get-Process -ErrorAction SilentlyContinue) { $procs[$p.Id] = $p }

  # Build rows
    $rows = foreach ($w in $wmi | Sort-Object Name) {
        $procId = [int]$w.ProcessId
        $p   = if ($procId -gt 0 -and $procs.ContainsKey($procId)) { $procs[$procId] } else { $null }
        $image = $null; $wsMB = $null
        if ($p) {
            try { $image = if ($p.Path) { $p.Path } else { $p.ProcessName } } catch { $image = $p.ProcessName }
            $wsMB = To-MB $p.WorkingSet64
        }
        [pscustomobject]@{
        ServiceName  = $w.Name
        DisplayName  = $w.DisplayName
        Status       = $w.State
        StartMode    = $w.StartMode
        PID          = if ($procId -gt 0) { $procId } else { $null }
        HostImage    = $image
        Host_WS_MB   = $wsMB
        IsSharedHost = if ($p -and $p.ProcessName -ieq 'svchost') { $true } else { $false }
        }
    }

  if ($PerServiceApprox) {
    # Equal-split Working Set among services sharing the same PID (very rough!)
    $byPid = $rows | Where-Object PID | Group-Object PID
    $split = @{}
    foreach ($g in $byPid) {
      $count = [double]$g.Count
      $ws    = ($g.Group | Select-Object -First 1).Host_WS_MB
      $per   = if ($count -gt 0 -and $ws) { [Math]::Round($ws / $count, 2) } else { $null }
      $split[$g.Name] = $per
    }
    $rows | ForEach-Object {
      $_ | Add-Member -NotePropertyName ApproxWS_MB -NotePropertyValue (if ($_.PID -and $split.ContainsKey([string]$_.PID)) { $split[[string]$_.PID] } else { $null })
      $_
    }
  }

  $rows
}

# --- Run ---
# Output directory
if (-not $OutDir) {
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $OutDir = Join-Path $env:TEMP "RamScan-$stamp"
}
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

Write-Host "Scanning processes and services..." -ForegroundColor Cyan

$procRows = Get-ProcessRows
$svcRows  = Get-ServiceRows

# --- Console: Top-N summaries ---
Write-Host "`nTop 50 Processes by Working Set (MB)" -ForegroundColor Yellow
$procRows | Sort-Object WS_MB -Descending | Select-Object -First 50 `
          | Format-Table Name, Id, WS_MB, Private_MB, Paged_MB, CPU_s -AutoSize

Write-Host "`nTop 50 Service Hosts by Working Set (MB)" -ForegroundColor Yellow
$svcRows | Where-Object Host_WS_MB `
         | Sort-Object Host_WS_MB -Descending | Select-Object -First 50 `
         | Format-Table ServiceName, PID, Host_WS_MB, IsSharedHost -AutoSize

# --- Totals (equations shown) ---
# WS_total_MB = Σ_i (WorkingSet64_i / 1MB)
$wsTotal = [Math]::Round(($procRows | Measure-Object WS_MB -Sum).Sum, 2)
$privTotal = [Math]::Round(($procRows | Measure-Object Private_MB -Sum).Sum, 2)
$pagedTotal = [Math]::Round(($procRows | Measure-Object Paged_MB -Sum).Sum, 2)
Write-Host "`nTotals (approx):" -ForegroundColor Green
Write-Host ("  Σ WS (MB)    = {0}" -f $wsTotal)
Write-Host ("  Σ Private (MB)= {0}" -f $privTotal)
Write-Host ("  Σ Paged (MB)  = {0}" -f $pagedTotal)

# --- Persist: CSV + JSON ---
$procCsv  = Join-Path $OutDir "Processes.csv"
$svcCsv   = Join-Path $OutDir "Services.csv"

$procRows | Export-Csv -Path $procCsv -NoTypeInformation -Encoding UTF8
$svcRows  | Export-Csv -Path $svcCsv -NoTypeInformation -Encoding UTF8

Write-Host "`nSaved:" -ForegroundColor Cyan
Write-Host "  $procCsv"
Write-Host "  $svcCsv"

# --- Tips ---
Write-Host "`nNotes:" -ForegroundColor Gray
Write-Host " - 'Host_WS_MB' for services shows the RAM of the *hosting process* (e.g., svchost)."
Write-Host " - With -PerServiceApprox, 'ApproxWS_MB' divides host WS equally among services sharing a PID (crude)."
Write-Host " - For precise per-service memory, Windows does not expose a true split for shared hosts."
