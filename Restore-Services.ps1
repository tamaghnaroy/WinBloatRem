
<# ======================================================================
 Restore-Services.ps1
 Restores safe Windows service startup modes after aggressive "debloat" tweaks.
 - Production-safe: backs up current states (CSV + optional .reg), generates a rollback script
 - User-friendly: verbose, colored output, transcript, summary
 - Respectful of Windows defaults: keeps trigger-start services as Manual
 Usage examples:
   .\Restore-Services.ps1 -WhatIf              # preview changes
   .\Restore-Services.ps1 -IncludeTelemetry    # also restore DiagTrack
   .\Restore-Services.ps1 -DryRun              # same as -WhatIf
   .\Restore-Services.ps1 -Restart             # reboot after applying
====================================================================== #>

# Self-elevation handles admin if needed
[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='Medium')]
param(
  [switch]$DryRun,
  [switch]$IncludeTelemetry,
  [switch]$SkipRegBackup,
  [switch]$Restart,
  [string]$LogDir = "$env:ProgramData\ServiceRestore"
)

begin {
  # Self-elevation: relaunch as Administrator if needed
  $script:IsElevated = $false
  $wi = [Security.Principal.WindowsIdentity]::GetCurrent()
  $wp = New-Object Security.Principal.WindowsPrincipal($wi)
  if (-not $wp.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Not running as Administrator. Restarting with elevated privileges..." -ForegroundColor Yellow
    $hostExe = $null
    try { $hostExe = (Get-Process -Id $PID).Path } catch { $hostExe = (Join-Path $PSHOME 'powershell.exe') }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $hostExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $args"
    $psi.Verb = "runas"   # triggers UAC prompt
    try {
      [System.Diagnostics.Process]::Start($psi) | Out-Null
      # Successfully spawned elevated instance; exit this unelevated process
      exit
    } catch {
      Write-Warning "Elevation was cancelled. Continuing without elevation as requested. Some operations may fail."
      Write-Host "Manual command (run in elevated shell):" -ForegroundColor Yellow
      Write-Host "$($psi.FileName) $($psi.Arguments)" -ForegroundColor DarkYellow
      # Do NOT exit here; proceed and fail fast on privileged operations.
    }
  }
  else {
    $script:IsElevated = $true
  }

  function Set-ServiceStateNative {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
      [Parameter(Mandatory=$true)] [string]$Name,
      [Parameter(Mandatory=$true)] [ValidateSet('Auto','Manual','Disabled')] [string]$TargetMode,
      [ValidateSet(0,1)] [int]$TargetDelayed
    )
    # TargetMode in {Auto, Manual, Disabled}; TargetDelayed in {0,1}
    $map = @{ 'Auto'='Automatic'; 'Manual'='Manual'; 'Disabled'='Disabled' }
    $desired = $map[$TargetMode]

    try {
      $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$Name'" -ErrorAction Stop
    } catch {
      Write-Verbose "Service '$Name' not found: $($_.Exception.Message)"
      return $false
    }

    $ok = $true

    if ($PSCmdlet.ShouldProcess($Name, "ChangeStartMode -> $desired")) {
      try {
        $rv = Invoke-CimMethod -InputObject $svc -MethodName ChangeStartMode -Arguments @{ StartMode = $desired } -ErrorAction Stop
        if ($rv.ReturnValue -ne 0) {
          Write-Verbose "ChangeStartMode returned code $($rv.ReturnValue)"
          $ok = $false
        }
      } catch {
        Write-Verbose "ChangeStartMode failed: $($_.Exception.Message)"
        $ok = $false
      }
    }

    # Delayed AutoStart handling
    if ($TargetMode -eq 'Auto') {
      if ($PSCmdlet.ShouldProcess($Name, "Set DelayedAutoStart=$TargetDelayed")) {
        try {
          if ($TargetDelayed -eq 1) {
            & sc.exe config $Name start= delayed-auto | Out-Null
          } else {
            & sc.exe config $Name start= auto | Out-Null
            reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
          }
        } catch {
          Write-Verbose "Setting delayed autostart failed: $($_.Exception.Message)"
          $ok = $false
        }
      }
    } else {
      if ($PSCmdlet.ShouldProcess($Name, "Ensure DelayedAutostart=0")) {
        try {
          reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
        } catch {
          Write-Verbose "Clearing DelayedAutostart failed: $($_.Exception.Message)"
          $ok = $false
        }
      }
    }

    return [bool]$ok
  }

  if ($DryRun) { $script:WhatIfPreference = $true }

  # Prepare logging (may require elevation). If it fails while not elevated, exit.
  $script:TranscriptActive = $false
  try {
    if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    $Transcript = Join-Path $LogDir "ServiceRestore_${ts}.log"
    $BackupCsv  = Join-Path $LogDir "ServiceBackup_${ts}.csv"
    $RollbackPs1= Join-Path $LogDir "Rollback_${ts}.ps1"
    Start-Transcript -Path $Transcript | Out-Null
    $script:TranscriptActive = $true
  } catch {
    Write-Error "Failed to initialize logging under '$LogDir': $($_.Exception.Message)"
    if (-not $script:IsElevated) { exit 1 } else { throw }
  }

  # Define the desired state for services
  $services = @(
    @{ Name = 'hidserv';              StartMode = 'Auto';     DelayedAuto = 0; Note = 'Essential for HID devices (keyboards, mice)' },
    @{ Name = 'Schedule';             StartMode = 'Auto';     DelayedAuto = 0; Note = 'Task Scheduler' },
    @{ Name = 'Dhcp';                 StartMode = 'Auto';     DelayedAuto = 0; Note = 'Required for most network connections' },
    @{ Name = 'GroupPolicyClient';    StartMode = 'Auto';     DelayedAuto = 0; Note = 'Applies system policies' },
    @{ Name = 'AudioEndpointBuilder'; StartMode = 'Auto';     DelayedAuto = 0; Note = 'Core audio service' },
    @{ Name = 'Audiosrv';             StartMode = 'Auto';     DelayedAuto = 0; Note = 'Core audio service' },
    @{ Name = 'spooler';              StartMode = 'Auto';     DelayedAuto = 0; Note = 'Printing and Print-to-PDF' },
    @{ Name = 'bthserv';              StartMode = 'Auto';     DelayedAuto = 0; Note = 'Bluetooth Support' },
    @{ Name = 'AppXSvc';              StartMode = 'Manual';   DelayedAuto = 0; Note = 'Required for Microsoft Store apps' },
    @{ Name = 'CDPSvc';               StartMode = 'Manual';   DelayedAuto = 0; Note = 'Connected Devices Platform' },
    @{ Name = 'wuauserv';             StartMode = 'Manual';   DelayedAuto = 0; Note = 'Windows Update' },
    @{ Name = 'UsoSvc';               StartMode = 'Manual';   DelayedAuto = 0; Note = 'Update Orchestrator Service' },
    @{ Name = 'WpnService';           StartMode = 'Manual';   DelayedAuto = 0; Note = 'Windows Push Notifications' },
    @{ Name = 'ShellHWDetection';     StartMode = 'Manual';   DelayedAuto = 0; Note = 'AutoPlay for devices' },
    @{ Name = 'Appinfo';              StartMode = 'Manual';   DelayedAuto = 0; Note = 'Application Information (UAC)' }
  )

  if ($IncludeTelemetry) {
    $services += @{ Name = 'DiagTrack'; StartMode = 'Auto'; DelayedAuto = 0; Note = 'Diagnostics and Telemetry' }
  }

  $script:desired = $services

  function Get-ServiceState([string]$Name) {
    try {
      $service = Get-Service -Name $Name -ErrorAction Stop
      $config = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$Name'" -ErrorAction Stop
      $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
      $delayed = Get-ItemProperty -Path $regPath -Name 'DelayedAutostart' -ErrorAction SilentlyContinue

      return [pscustomobject]@{
        Name        = $service.Name
        DisplayName = $service.DisplayName
        StartMode   = $config.StartMode
        DelayedAuto = if ($delayed) { $delayed.DelayedAutostart } else { 0 }
        State       = $service.Status
      }
    } catch {
      return $null
    }
  }

  function Set-ServiceState([string]$Name, [string]$TargetMode, [int]$TargetDelayed) {
    # TargetMode in {"Auto","Manual","Disabled"} ; TargetDelayed in {0,1}
    $startupMap = @{ 'Auto'='Automatic'; 'Manual'='Manual'; 'Disabled'='Disabled' }
    $startupType = $startupMap[$TargetMode]

    if ($PSCmdlet.ShouldProcess($Name, "Set startup '$startupType' (Delayed=$TargetDelayed)")) {
      # Set base startup type
      Set-Service -Name $Name -StartupType $startupType -ErrorAction Stop

      # Delayed start only applies to Automatic
      if ($TargetMode -eq 'Auto') {
        if ($TargetDelayed -eq 1) {
          # Ensure delayed auto
          $null = & sc.exe config $Name start= delayed-auto
        } else {
          # Ensure regular auto (not delayed)
          $null = & sc.exe config $Name start= auto
          # Clean registry flag just in case
          reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
        }
      } else {
        # Manual/Disabled -> make sure delayed flag is 0
        reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
      }
    }
  }

  # Backup: capture current states for all desired services
  Write-Host "`n[1/4] Backing up current service states..." -ForegroundColor Yellow
  $backupRows = foreach ($d in $desired) {
    $s = Get-ServiceState -Name $d.Name
    if ($null -eq $s) {
      [pscustomobject]@{ Name=$d.Name; DisplayName=$null; StartMode=$null; DelayedAuto=$null; State=$null; Exists=$false }
    } else {
      [pscustomobject]@{
        Name        = $s.Name
        DisplayName = $s.DisplayName
        StartMode   = $s.StartMode
        DelayedAuto = $s.DelayedAuto
        State       = $s.State
        Exists      = $true
      }
    }
  }
  $backupRows | Export-Csv -NoTypeInformation -Path $BackupCsv

  if (-not $SkipRegBackup) {
    $regDir = Join-Path $LogDir "RegBackups"
    if (-not (Test-Path $regDir)) { New-Item -Path $regDir -ItemType Directory -Force | Out-Null }
    foreach ($row in $backupRows | Where-Object {$_.Exists}) {
      $regPath = "HKLM\System\CurrentControlSet\Services\$($row.Name)"
      $regOut  = Join-Path $regDir "$($row.Name)_$ts.reg"
      & reg.exe export $regPath $regOut /y | Out-Null
    }
  }

  # Generate rollback script (reads the CSV and restores previous modes)
  @"
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess=`$true)]
param([string]`$CsvPath = "`$PSScriptRoot\$(Split-Path -Leaf $BackupCsv)")
function Restore-FromCsv([string]`$Csv) {
  `$map = @{ 'Auto'='Automatic'; 'Manual'='Manual'; 'Disabled'='Disabled' }
  Import-Csv -Path `$Csv | ForEach-Object {
    if (`$_.Exists -ne 'True') { return }
    `$name = `$_.Name; `$mode = `$_.StartMode; `$delayed = [int]$_.DelayedAuto
    if (`$PSCmdlet.ShouldProcess(`$name, "Rollback to `$mode (Delayed=`$delayed)")) {
      Set-Service -Name `$name -StartupType `$map[`$mode] -ErrorAction SilentlyContinue
      if (`$mode -eq 'Auto') {
        if (`$delayed -eq 1) { sc.exe config `$name start= delayed-auto | Out-Null }
        else { sc.exe config `$name start= auto | Out-Null; reg.exe add "HKLM\System\CurrentControlSet\Services\`$name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null }
      } else {
        reg.exe add "HKLM\System\CurrentControlSet\Services\`$name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
      }
    }
  }
}
Restore-FromCsv -CsvPath `$CsvPath
"@ | Set-Content -Path $RollbackPs1 -Encoding UTF8

  Write-Host "[Backup] CSV saved: $BackupCsv" -ForegroundColor Green
  Write-Host "[Backup] Rollback script: $RollbackPs1" -ForegroundColor Green

  Write-Host "`n[2/4] Evaluating desired vs current states..." -ForegroundColor Yellow
}

process {
  $results = New-Object System.Collections.Generic.List[object]
  $total   = $desired.Count
  $i = 0

  foreach ($d in $desired) {
    $i++
    $pct = [int](($i / $total) * 100)
    Write-Progress -Activity "Restoring services" -Status "$($d.Name) ($i of $total)" -PercentComplete $pct

    $current = Get-ServiceState -Name $d.Name
    if ($null -eq $current) {
      Write-Host "[SKIP] $($d.Name): Not found on this system." -ForegroundColor DarkGray
      $results.Add([pscustomobject]@{
        Name=$d.Name; Action="Skip"; Reason="NotFound"; FromMode=$null; ToMode=$d.StartMode; FromDelay=$null; ToDelay=$d.DelayedAuto; Success=$false
      }) | Out-Null
      continue
    }

    $needsMode  = $current.StartMode -ne $d.StartMode
    $needsDelay = ($d.StartMode -eq 'Auto') -and ([int]$current.DelayedAuto -ne [int]$d.DelayedAuto)

    if (-not $needsMode -and -not $needsDelay) {
      Write-Host ("[OK]    {0,-20} already {1} (Delayed={2}) - {3}" -f $d.Name,$current.StartMode,$current.DelayedAuto,$d.Note) -ForegroundColor Green
      $results.Add([pscustomobject]@{
        Name=$d.Name; Action="NoChange"; Reason="Compliant"; FromMode=$current.StartMode; ToMode=$d.StartMode; FromDelay=$current.DelayedAuto; ToDelay=$d.DelayedAuto; Success=$true
      }) | Out-Null
      continue
    }

    try {
      Write-Host ("[FIX]   {0,-20} {1}->{2} (Delayed {3}->{4}) - {5}" -f $d.Name,$current.StartMode,$d.StartMode,$current.DelayedAuto,$d.DelayedAuto,$d.Note) -ForegroundColor Yellow
      $opOk = Set-ServiceStateNative -Name $d.Name -TargetMode $d.StartMode -TargetDelayed $d.DelayedAuto
      if (-not $script:IsElevated -and -not $opOk) {
        Write-Error "Operation failed without elevation. Exiting as requested."
        exit 1
      }
      # Re-read to verify
      $after = Get-ServiceState -Name $d.Name
      $ok = ($after.StartMode -eq $d.StartMode) -and ([int]$after.DelayedAuto -eq [int]$d.DelayedAuto)
      if ($ok) {
        Write-Host ("[DONE]  {0,-20} now {1} (Delayed={2})" -f $d.Name,$after.StartMode,$after.DelayedAuto) -ForegroundColor Cyan
      } else {
        Write-Host ("[WARN]  {0,-20} verify manually: now {1} (Delayed={2})" -f $d.Name,$after.StartMode,$after.DelayedAuto) -ForegroundColor DarkYellow
      }
      $results.Add([pscustomobject]@{
        Name=$d.Name; Action="Update"; Reason=($(if ($ok) {"Changed"} else {"Verify"})); FromMode=$current.StartMode; ToMode=$d.StartMode; FromDelay=$current.DelayedAuto; ToDelay=$d.DelayedAuto; Success=$ok
      }) | Out-Null
    } catch {
      Write-Host ("[FAIL]  {0,-20} {1}" -f $d.Name,$_.Exception.Message) -ForegroundColor Red
      if (-not $script:IsElevated) {
        Write-Error "A privileged operation failed while not elevated. Exiting."
        exit 1
      }
      $results.Add([pscustomobject]@{
        Name=$d.Name; Action="Update"; Reason=$_.Exception.Message; FromMode=$current.StartMode; ToMode=$d.StartMode; FromDelay=$current.DelayedAuto; ToDelay=$d.DelayedAuto; Success=$false
      }) | Out-Null
    }
  }

  # Save results
  $ResultsCsv = Join-Path $LogDir "Results_${ts}.csv"
  $results | Export-Csv -NoTypeInformation -Path $ResultsCsv

  Write-Host "`n[3/4] Summary" -ForegroundColor Yellow
  $summary = $results | Group-Object Action | Select-Object Name,Count
  $summary | Format-Table -AutoSize | Out-Host
  Write-Host "Detailed results: $ResultsCsv" -ForegroundColor DarkCyan

  Write-Host "`n[4/4] Notes" -ForegroundColor Yellow
  Write-Host "- Windows Update services are left as Manual (Trigger Start) to respect defaults." -ForegroundColor Gray
  if (-not $IncludeTelemetry) {
    Write-Host "- Telemetry (DiagTrack) not changed. Use -IncludeTelemetry to restore it." -ForegroundColor Gray
  }
  Write-Host "- A reboot is recommended so delayed-start semantics take effect." -ForegroundColor Gray

} end {
  if ($script:TranscriptActive) {
    try { Stop-Transcript | Out-Null } catch { }
  }
  if ($Restart) {
    if ($PSCmdlet.ShouldProcess("System", "Restart in 5 seconds")) {
      Write-Host "Rebooting in 5 seconds..." -ForegroundColor Yellow
      Start-Sleep -Seconds 5
      shutdown.exe /r /t 0
    }
  } else {
    Write-Host "`n=== Done. Review the log and reboot when convenient. ===" -ForegroundColor Yellow
  }
}
