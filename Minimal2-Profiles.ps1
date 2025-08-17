<#
.SYNOPSIS
  Two-profile Windows trim: Markets (default) and Everything.

.DESCRIPTION
  - Aggressive by default: session-only changes, dynamic OEM/background service trim,
    plus spurious process trim (OEM + MS session + chat/game).
  - Profiles:
      * Markets   = RAM-first baseline for Bloomberg + IDE + OneNote (does NOT auto-launch apps unless -Launch)
      * Everything = Start ALL non-disabled services, no trims
  - Manual only: does NOT install/run at startup.
  - Safety: Before stopping ANY service, create a System Restore Point (continues if it fails).

.NOTES
  Version: 3.1
#>

[CmdletBinding()]
param(
  [ValidateSet('Markets','Everything')]
  [string]$Profile = 'Markets',
  [switch]$Launch,              # Optional: launch profile apps (Markets: Code/OneNote; Everything: browser/Teams)
  [switch]$SwitchOffEverything, # Quick revert: force Markets (ignores -Profile)
  [switch]$WhatIf
)

# ---------------- Self-elevation: relaunch as Administrator if needed ----------------
# Rebuild the argument list safely so named params/switches survive elevation.
function Quote-Arg([string]$s) {
  if ($null -eq $s) { return '""' }
  if ($s -notmatch '\s' -and $s -notmatch '[`"\\]') { return $s }
  return '"' + ($s -replace '\\','\\' -replace '`"', '\"') + '"'
}
function Build-ArgVector {
  param([hashtable]$Bound, [object[]]$Unbound)
  $argsOut = @()
  foreach ($k in $Bound.Keys) {
    $v = $Bound[$k]
    if ($v -is [switch] -or ($v -is [bool] -and $v)) {
      $argsOut += "-$k"
    } elseif ($v -is [bool]) {
      # false switch -> omit
    } else {
      $argsOut += "-$k"
      $argsOut += Quote-Arg ([string]$v)
    }
  }
  foreach ($u in $Unbound) { $argsOut += Quote-Arg ([string]$u) }
  $argsOut
}

$wi = [Security.Principal.WindowsIdentity]::GetCurrent()
$wp = [Security.Principal.WindowsPrincipal]::new($wi)
if (-not $wp.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host "Not running as Administrator. Restarting with elevated privileges..." -ForegroundColor Yellow
  try {
    $hostExe = (Get-Process -Id $PID).Path
  } catch {
    $hostExe = Join-Path $PSHOME 'powershell.exe'
  }
  $argv = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"") + (Build-ArgVector -Bound $PSBoundParameters -Unbound $args)
  $psi = [System.Diagnostics.ProcessStartInfo]::new()
  $psi.FileName  = $hostExe
  $psi.Arguments = ($argv -join ' ')
  $psi.Verb      = "runas"   # triggers UAC prompt
  try {
    [System.Diagnostics.Process]::Start($psi) | Out-Null
    exit
  } catch {
    Write-Warning "Elevation was cancelled. Continuing without elevation. Some operations may fail."
    Write-Host "Manual (run in elevated shell):" -ForegroundColor Yellow
    Write-Host ($psi.FileName + ' ' + $psi.Arguments) -ForegroundColor DarkYellow
  }
}

# ---------------- Aggressive defaults (session-only behavior) ----------------
$SessionOnly = $true

# ---------------- Helpers ----------------
function Split-ImageAndArgs([string]$PathName) {
  if (-not $PathName) { return @($null,$null) }
  $s = $PathName.Trim()
  if ($s.StartsWith('"')) {
    $end = $s.IndexOf('"',1)
    if ($end -gt 1) { return @($s.Substring(1,$end-1), $s.Substring($end+1).Trim()) }
  }
  $parts = $s.Split(' ',2)
  $second = $null
  if ($parts.Count -gt 1) { $second = $parts[1] }
  return @($parts[0], $second)
}

function Get-CompanyFromPath([string]$PathName) {
  $img,$args = Split-ImageAndArgs $PathName
  if (-not $img) { return $null }
  try { (Get-Item -LiteralPath $img -ErrorAction Stop).VersionInfo.CompanyName } catch { $null }
}

function Ensure-Appinfo {
  try {
    $svc = Get-Service -Name Appinfo -ErrorAction Stop
    $wmi = Get-CimInstance Win32_Service -Filter "Name='Appinfo'" -ErrorAction SilentlyContinue
    if ($wmi -and $wmi.StartMode -eq 'Disabled') {
      if ($WhatIf) { Write-Host "[WhatIf] Would set Appinfo -> Manual" -ForegroundColor DarkYellow }
      else { Set-Service Appinfo -StartupType Manual -ErrorAction SilentlyContinue }
    }
    if ($svc.Status -ne 'Running') {
      if ($WhatIf) { Write-Host "[WhatIf] Would start Appinfo" -ForegroundColor DarkYellow }
      else { Start-Service Appinfo -ErrorAction SilentlyContinue }
    }
  } catch {}
}

# Restore point (called exactly once before the first stop)
$script:RestorePointTaken = $false
function Create-RestorePoint-Once([string]$Tag) {
  if ($script:RestorePointTaken) { return }
  $script:RestorePointTaken = $true
  try {
    $desc = "Minimal2Profiles-$Tag-$(Get-Date -Format 'yyyyMMdd_HHmmss')"
    if ($WhatIf) { Write-Host "[WhatIf] Would create restore point: $desc" -ForegroundColor DarkYellow }
    else {
      Checkpoint-Computer -Description $desc -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
      Write-Host "Restore point created: $desc" -ForegroundColor Green
    }
  } catch {
    Write-Warning "Restore point failed (continuing): $($_.Exception.Message)"
  }
}

# ---------------- Baselines ----------------
$CriticalKeep = @(
  'RpcSs','EventLog','ProfSvc','PlugPlay','DcomLaunch',
  'Dhcp','Dnscache','NlaSvc','Netman','MpsSvc','BFE',
  'LanmanWorkstation',
  'Winmgmt',           # used by this script
  'Appinfo','seclogon'
)

# Patterns to stop during Markets (session only); wildcards for per-user services
$ServicesToDisablePattern = @(
  # OEM & extras
  'IntelConnectService','Intel Analytics Service','IDBWM','ZoomCptService','AdobeARMservice',
  # Device/telemetry/background UX
  'SensorService','SensorDataService','DiagTrack','DPS','MapsBroker','CDPSvc','DeviceAssociationService','DisplayEnhancementService',
  'WindowsMediaPlayerNetworkSharingService','Fax','hns',
  # Per-user UWP/UX noise
  'OneSyncSvc*','CDPUserSvc*','CredentialEnrollmentManagerUserSvc*','ConsentUxUserSvc*',
  'UnistoreSvc*','UserDataSvc*','CaptureService*','CloudBackupRestoreSvc*','DevicePickerUserSvc*',
  'PrintWorkflowUserSvc*',
  # Optional discovery / printing
  'SSDPSRV','Spooler', "MapsBroker","DiagTrack","RemoteRegistry",
  "Fax","XblAuthManager","XblGameSave","XboxNetApiSvc",
  "RetailDemo","PhoneSvc","Widgets","WidgetService" 
)

$UnnecessaryServices = @(
  # Gaming / Consumer
  "BcastDVRUserService_*","GameInputSvc","XblAuthManager","XblGameSave","XboxGipSvc","XboxNetApiSvc","WMPNetworkSvc","RetailDemo"
  # Telemetry
  "DiagTrack","DPS","WdiServiceHost","WdiSystemHost","WerSvc","wercplsupport","dmwappushservice","diagsvc"
  # Cloud / Office / Edge
  "ClickToRunSvc","MicrosoftEdgeElevationService","edgeupdate","edgeupdatem","OneDrive Updater Service","FileSyncHelper","Microsoft.SharePoint"
  # Location / Sensors
  "lfsvc","SensorDataService","SensorService","SensrSvc","WbioSrvc"
  # Printing & Imaging
  "Spooler","PrintNotify","PrintWorkflowUserSvc_*","PrintDeviceConfigurationService","PrintScanBrokerService","StiSvc","WiaRpc"
  # Smart card / NFC
  "SCardSvr","ScDeviceEnum","SCPolicySvc","SEMgrSvc"
  # Backup / Shadow Copy
  "SDRSVC","wbengine","swprv","VSS"
  # Misc
  "MapsBroker","SharedAccess","RemoteRegistry","RemoteAccess","RasAuto","RasMan","TermService","UmRdpService",
  "PhoneSvc","PhoneExperienceHost","WalletService","WebClient","workfolderssvc","TrkWks"
  # Optional heavy hitters
  "DoSvc","SysMain","WSearch","WSLService"
  # Defender (only if you replace AV)
  "WinDefend","WdNisSvc","MDCoreSvc"
)

$StopDisable_Update = @(
  'UsoSvc'     # Update Orchestrator
  'wuauserv'   # Windows Update
  'DoSvc'      # Delivery Optimization (optional)
)

# Mounting / media change detection
$StopDisable_Mounting = @(
  'ShellHWDetection'  # AutoPlay & media change detection
)

# Bluetooth
$StopDisable_Bluetooth = @(
  'bthserv'        # Bluetooth Support Service
  'BTAGService'    # Bluetooth Audio Gateway
  'BthAvctpSvc'    # AVCTP service (BT A2DP, etc.)
)

$ServicesToDisablePatterns = ($ServicesToDisablePattern + $UnnecessaryServices + $StopDisable_Update + $StopDisable_Mounting + $StopDisable_Bluetooth) | Sort-Object -Unique

# Set-to-manual patterns (no-op while SessionOnly = $true; kept for future)
$ServicesToManualPatterns = @(
  'Schedule','CoreMessagingRegistrar','gpsvc',
  # media/camera set Manual; started by Everything if needed
  'AudioEndpointBuilder','Audiosrv','FrameServer','camsvc',
  # pen/tablet/bluetooth kept Manual; Markets normally won’t start them
  'hidserv','SurfaceService','SurfaceIntegrationService','TabletInputService',
  'Appinfo'
)

# Profiles
$Profiles = @{
  Markets = @{
    Start  = $CriticalKeep
    Stop   = $ServicesToDisablePatterns
    Launch = @(
      # @{File='Code.exe'; Args=$null; Admin=$false},
      # @{File='onenote.exe'; Args=$null; Admin=$false}
      # @{File='bbcomm.exe'; Args=$null; Admin=$false} # add if desired
    )
    Note   = 'Markets baseline: RAM-first (Bloomberg/IDE/OneNote ready after manual launch).'
  }
  Everything = @{
    StartAll = $true
    Stop     = @()
    Launch   = @(
      # @{File='msedge.exe'; Args=$null; Admin=$false},  # change to your browser
      #@{File='explorer.exe'; Args='msteams:'; Admin=$false}
    )
    Note     = 'Everything: start ALL non-disabled services; no trims.'
  }
}


# ---------------- Expansions & actions ----------------
function Expand-ServicePatterns([string[]]$Patterns) {
  $out = New-Object System.Collections.Generic.HashSet[string]
  foreach ($pat in $Patterns) {
    $targets = Get-Service -Name $pat -ErrorAction SilentlyContinue
    foreach ($t in $targets) { $null = $out.Add($t.Name) }
  }
  ,@($out)  # forces array context
}


function Ensure-Running([string[]]$Names) {
  foreach ($n in $Names) {
    $targets = Get-Service -Name $n -ErrorAction SilentlyContinue
    foreach ($s in $targets) {
      if (-not $SessionOnly) {
        if ($WhatIf) {
          Write-Host ("[WhatIf] Would set Manual: {0}" -f $s.Name) -ForegroundColor DarkYellow
        } else {
          try { Set-Service -Name $s.Name -StartupType Manual -ErrorAction SilentlyContinue } catch {}
        }
      }
      if ($s.Status -ne 'Running') {
        if ($WhatIf) {
          Write-Host ("[WhatIf] Would start: {0}" -f $s.Name) -ForegroundColor DarkYellow
        } else {
          try { Start-Service -Name $s.Name -ErrorAction SilentlyContinue } catch {}
        }
      }
    }
  }
}

function Stop-Services {
  param(
    [string[]]$Names
  )
  if ($Names -and $Names.Count -gt 0) { Create-RestorePoint-Once "BeforeStopServices" }
  foreach ($n in $Names) {
    $targets = Get-Service -Name $n -ErrorAction SilentlyContinue
    foreach ($s in $targets) {
      if ($WhatIf) {
        Write-Host ("[WhatIf] Would stop: {0}" -f $s.Name) -ForegroundColor DarkYellow
      } else {
        # Special handling for Defender services
        if ($s.Name -in @('WinDefend','WdNisSvc','MDCoreSvc')) {
          try {
            Write-Host ("Attempting to disable Defender service: {0}" -f $s.Name) -ForegroundColor Yellow
            # Try to disable real-time monitoring first
            if ($s.Name -eq 'WinDefend') {
              Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction SilentlyContinue
            }
            # Force stop with sc command
            $result = & sc.exe stop $s.Name 2>&1
            if ($LASTEXITCODE -eq 0) {
              Write-Host ("Stopped (forced): {0}" -f $s.Name) -ForegroundColor Cyan
            } else {
              Write-Host ("Skip/Fail: {0} - {1}" -f $s.Name, $result) -ForegroundColor DarkGray
            }
          } catch {
            Write-Host ("Skip/Fail: {0} - {1}" -f $s.Name, $_.Exception.Message) -ForegroundColor DarkGray
          }
        } else {
          try {
            Stop-Service -Name $s.Name -Force -ErrorAction Stop
            Write-Host ("Stopped: {0}" -f $s.Name) -ForegroundColor Cyan
          } catch {
            Write-Host ("Skip/Fail: {0} - {1}" -f $s.Name, $_.Exception.Message) -ForegroundColor DarkGray
          }
        }
      }
    }
  }
}

function Set-Manual([string[]]$Names) {
  foreach ($n in $Names) {
    $targets = Get-Service -Name $n -ErrorAction SilentlyContinue
    foreach ($s in $targets) {
      if ($SessionOnly) { continue }
      if ($WhatIf) {
        Write-Host ("[WhatIf] Would set Manual: {0}" -f $s.Name) -ForegroundColor DarkYellow
      } else {
        try { Set-Service -Name $s.Name -StartupType Manual -ErrorAction SilentlyContinue } catch {}
      }
    }
  }
}


# Dynamic service candidates (OEM/background)
function Get-DynamicDisableCandidates {
  $protected = ($CriticalKeep + (Expand-ServicePatterns $ServicesToManualPatterns)) | Sort-Object -Unique
  $running = Get-CimInstance Win32_Service | Where-Object { $_.State -eq 'Running' -and $_.StartMode -ne 'Disabled' }
  foreach ($svc in $running) {
    $name = $svc.Name
    if ($protected -contains $name) { continue }
    try {
      $gs = Get-Service -Name $name -ErrorAction Stop
      if ($gs.DependentServices -and $gs.DependentServices.Count -gt 0) { continue }
    } catch {}
    $company = Get-CompanyFromPath $svc.PathName
    $isOem = ($company -and $company -notlike '*Microsoft*') -or ($name -match '(Intel|Dell|HP|ASUS|Acer|Lenovo|Nahimic|Realtek|Killer|Alienware|Dragon|Corsair|MSI|NVIDIA|AMD)')
    $isBackground = $name -match '^(WMPNetworkSvc|Fax|SSDPSRV|MapsBroker|DiagTrack|CDPSvc|TrkWks)$'
    if ($isOem -or $isBackground) { $svc }
  }
}

# Spurious processes (OEM + MS session + chat/game)
function Get-SpuriousProcesses {
  # --- ALLOW LIST (core + your tooling) ---
  # NOTE: Keep only what you truly want whitelisted.
  $allow = @(
    'Code','Code - Insiders'
    'Windsurf','language_server_windows_x64'
    'msedge','chrome','firefox'
    'powershell','pwsh','cmd','conhost'
    'explorer','notepad','devenv','dllhost'
    'RuntimeBroker','sihost','SearchHost','StartMenuExperienceHost'
    'ctfmon','TextInputHost'
  ) | Select-Object -Unique

  # --- OEM/Peripheral vendor name regex (case-insensitive, word-bounded) ---
  # Matches common OEM/utilities that are often optional.
  $oemPat = '(?i)\b(Intel|Dell|HP|ASUS|Acer|Lenovo|Nahimic|Realtek|Killer|Alienware|Dragon|Corsair|MSI|NVIDIA|AMD|Logi(?:c|tech)?|Razer|Synaptics)\b'

  # --- Microsoft/Windows optional apps/features (regex patterns) ---
  # De-duped and focused; use regexes, case-insensitive by default in -match.
  $ms = @(
    'OneDrive(?:StandaloneUpdater)?'
    'ms.*teams'          # legacy/variant Teams
    'Teams'              # new Teams
    'Widgets'            # Win11 Widgets
    'WidgetService'
    'GameBar(?:FTServer|PresenceWriter)?'
    'PhoneExperienceHost'  # Your Phone / Phone Link
    'PhoneLink'            # Phone Link UI process
    'YourPhone'
    'Skype'
    'ONENOTE|OneNote'
    'Whiteboard'
    'Clipchamp'
    'Xbox(?:AppServices||XblGameSave)?'
    'SearchIndexer'        # Indexer service host
    'SearchProtocolHost'
    # Add more Store-app patterns as you encounter them
  ) | Sort-Object -Unique

  # --- Chat/consumer apps (regex patterns) ---
  $chat = @(
    'Discord'
    'Slack'
    'Steam'
    'EpicGamesLauncher'
    'Battle\.net'
    'Origin'
    'EA(?: |Desktop|App)'
    'GalaxyClient'         # GOG
    'Ubisoft.*Connect'
    'zoom|Zoom|ZoomBrowser'
    'Telegram'
    'WhatsApp'
    'Signal'
    'Spotify'
    'GitHubDesktop'
  ) | Sort-Object -Unique

  # --- Explicit candidates you flagged as unnecessary (pruned for conflicts with $allow) ---
  $UnnecessaryProcesses = @(
    'Widgets'
    'WidgetService'
    'SearchIndexer'
    'SearchProtocolHost'
    'PhoneExperienceHost'
    'PhoneLink'
    'Microsoft.SharePoint'
    'OfficeClickToRun'
    'msedgewebview2'                 # Edge WebView runtime (not needed for plain Edge browsing)
    'WindowsCopilotRuntimeActions'
    'LockApp'
    'ShellExperienceHost'
    'UserOOBEBroker'
    'WmiPrvSE'                       # WMI provider host (optional unless you use monitoring/scripts)
    'wslservice'                     # WSL background service
    # Defender processes - REMOVED: Protected by Tamper Protection
    # 'MsMpEng'                        # Windows Defender AV
    # 'MpDefenderCoreService'
    # 'NisSrv'
    # 'SecurityHealthService'
  ) | Where-Object { $allow -notcontains $_ } | Select-Object -Unique

  # Merge all regex patterns (Microsoft/Windows optional + consumer apps)
  $patterns = @($ms + $chat + $UnnecessaryProcesses) | Sort-Object -Unique

  # Build a fast case-insensitive allow set
  $AllowSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  [void]$allow.ForEach({ $AllowSet.Add($_) })  # populate

  Get-Process -ErrorAction SilentlyContinue |
    Where-Object { $_.Id -ne $PID } |
    ForEach-Object {
      $p = $_

      # 1) Skip allowed processes by name match
      if ($AllowSet.Contains($p.ProcessName)) { return }

      # 2) If explicitly in your unnecessary list by exact name, surface it
      if ($UnnecessaryProcesses -contains $p.ProcessName) {
        [pscustomobject]@{
          Name  = $p.ProcessName
          Id    = $p.Id
          WS_MB = [math]::Round(($p.WorkingSet64/1MB),1)
          Flag  = 'ExplicitUnnecessary'
        }
        return
      }

      # 3) Else apply vendor/pattern heuristics
      $path    = $null
      try { $path = $p.Path } catch {}
      $company = $null
      if ($path) {
        try { $company = (Get-Item -LiteralPath $path -ErrorAction SilentlyContinue).VersionInfo.CompanyName } catch {}
      }

      $isOem = ($company -and $company -notlike '*Microsoft*') -or ($p.ProcessName -match $oemPat)

      $matches = $false
      foreach ($pat in $patterns) {
        if ($p.ProcessName -match $pat) { $matches = $true; break }
      }

      if ($isOem -or $matches) {
        [pscustomobject]@{
          Name  = $p.ProcessName
          Id    = $p.Id
          WS_MB = [math]::Round(($p.WorkingSet64/1MB),1)
          Flag  = if ($isOem -and $matches) { 'OEM+Pattern' } elseif ($isOem) { 'OEM' } else { 'Pattern' }
        }
      }
    }
}


function Start-AllNonDisabledServices {
  $svcs = Get-CimInstance Win32_Service | Where-Object { $_.StartMode -ne 'Disabled' -and $_.State -ne 'Running' }
  if ($svcs) {
    foreach ($s in $svcs) {
      if ($WhatIf) { Write-Host ("[WhatIf] Would start: {0}" -f $s.Name) -ForegroundColor DarkYellow }
      else { try { Start-Service -Name $s.Name -ErrorAction SilentlyContinue } catch {} }
    }
  }
}

# ---------------- Engines ----------------
function Apply-Markets {
  Ensure-Appinfo

  # 0) Set-manual patterns (no-op while $SessionOnly = $true; kept for future)
  Set-Manual (Expand-ServicePatterns $ServicesToManualPatterns)

  # 1) Minimal critical keep
  Ensure-Running $CriticalKeep

  # 2) Static stop set (take RP once, then stop)
  $staticStop = Expand-ServicePatterns $ServicesToDisablePatterns
  Stop-Services -Names $staticStop

  # 3) Profile-specific stops (additional to static)
  $p = $Profiles['Markets']
  if ($p.Stop) { Stop-Services -Names $p.Stop }

  # 4) Dynamic service trim (aggressive)
  $dyn = Get-DynamicDisableCandidates
  if ($dyn -and $dyn.Count -gt 0) {
    Write-Host ("Dynamic candidates: {0} - stopping..." -f $dyn.Count) -ForegroundColor Yellow
    # RP already taken if anything was stopped above; ensure once if not yet:
    Create-RestorePoint-Once "BeforeStopServices"
    foreach ($row in $dyn) {
      if ($WhatIf) {
        Write-Host ("[WhatIf] Would stop (dynamic): {0}" -f $row.Name) -ForegroundColor DarkYellow
      } else {
        try {
          Stop-Service -Name $row.Name -Force -ErrorAction Stop
          Write-Host ("Stopped (dynamic): {0}" -f $row.Name) -ForegroundColor Cyan
        } catch {
          Write-Host ("Skip/Fail (dynamic): {0} - {1}" -f $row.Name, $_.Exception.Message) -ForegroundColor DarkGray
        }
      }
    }
  }

  # 5) Spurious processes (aggressive)
  $sp = Get-SpuriousProcesses | Sort-Object WS_MB -Descending
  foreach ($proc in $sp) {
    if ($WhatIf) {
      Write-Host ("[WhatIf] Would stop process: {0} (PID {1})" -f $proc.Name, $proc.Id) -ForegroundColor DarkYellow
    } else {
      try {
        Stop-Process -Id $proc.Id -Force -ErrorAction Stop
        Write-Host ("Stopped: {0} ({1} MB)" -f $proc.Name, $proc.WS_MB) -ForegroundColor Cyan
      } catch {
        Write-Host ("Skip/Fail process: {0} - {1}" -f $proc.Name, $_.Exception.Message) -ForegroundColor DarkGray
      }
    }
  }

  Write-Host "Markets profile applied (aggressive, session-only)."
}

function Apply-Everything {
  Ensure-Appinfo
  # No trims, no stops; just start all non-disabled
  Start-AllNonDisabledServices
  Write-Host "Everything profile applied (all non-disabled services started)."
}

function Launch-ProfileApps([string]$Name) {
  $p = $Profiles[$Name]
  if (-not $p -or -not $p.Launch -or $p.Launch.Count -eq 0) { return }
  foreach ($app in $p.Launch) {
    try {
      $psi = [System.Diagnostics.ProcessStartInfo]::new()
      $psi.FileName  = $app.File
      if ($app.Args) { $psi.Arguments = $app.Args }
      if ($app.Admin) { $psi.Verb = 'runas' }
      if ($WhatIf) { Write-Host "[WhatIf] Would launch: $($app.File) $($app.Args)" -ForegroundColor DarkYellow }
      else { [System.Diagnostics.Process]::Start($psi) | Out-Null }
    } catch { Write-Warning "Launch failed ($($app.File)): $($_.Exception.Message)" }
  }
}

# ---------------- Orchestration ----------------
if ($SwitchOffEverything) {
  Apply-Markets
  if ($Launch) { Launch-ProfileApps 'Markets' }
  Write-Host "Done."
  return
}

switch ($Profile) {
  'Markets' {
    Apply-Markets
    if ($Launch) { Launch-ProfileApps 'Markets' }
  }
  'Everything' {
    Apply-Everything
    if ($Launch) { Launch-ProfileApps 'Everything' }
  }
}

Write-Host "Done."
Pause