# Minimal Windows Mode Script (Stylus + Web only)
# Run PowerShell as Administrator before executing

[CmdletBinding()]
param(
    [switch]$ApplyDynamic,   # If set, will disable dynamically-detected safe candidates
    [switch]$SessionOnly,    # If set, only stop services for this session (no startup changes)
    [switch]$StopSpurious,   # If set, will end spurious background processes (opt-in)
    [switch]$AggressiveProcesses, # Include Microsoft session apps (OneDrive/Teams/Widgets/Game Bar/Phone Link)
    [switch]$IncludeGameAndChat,  # Include Discord/Steam/Epic/Zoom/etc.
    [switch]$ConfirmEach,    # Prompt per process before stopping
    [switch]$Lean,           # Convenience: SessionOnly + StopSpurious + AggressiveProcesses + IncludeGameAndChat
    [switch]$WhatIf          # Preview dynamic changes
)

# Normalize convenience switch
if ($Lean) {
    $SessionOnly = $true
    $StopSpurious = $true
    $AggressiveProcesses = $true
    $IncludeGameAndChat = $true
}

# Create a System Restore point
$desc = "WinBloatRem $(Get-Date -Format 'yyyy-MM-dd_HH-mm-ss')"
if ($WhatIf) {
    Write-Host "[WhatIf] Would create system restore point: $desc" -ForegroundColor DarkYellow
} else {
    try {
        Checkpoint-Computer -Description $desc -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
        Write-Host "Created system restore point: $desc" -ForegroundColor Green
    } catch {
        Write-Host "Failed to create restore point: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Hint: Ensure System Protection is enabled on the OS drive and PowerShell is running as Administrator." -ForegroundColor Gray
    }
}

$servicesToDisable = @(
    # OEM and Bloat Services
    "OneSyncSvc_5511c",
    "CDPUserSvc_5511c",
    "IntelConnectService",
    "Intel Analytics Service",
    "IDBWM",
    "ZoomCptService",

    # Device and Telemetry
    "SensorService",
    "SensorDataService",
    "DiagTrack",
    "DPS",
    "MapsBroker",
    "CDPSvc",
    "DeviceAssociationService",
    "DevicePickerUserSvc_5511c",
    "DisplayEnhancementService",
    "DolbyDAXAPI",

    # Background/UX/UWP
    # "StateRepository",            # avoid disabling to keep UWP infra stable
    "SstpSvc",
    "SSDPSRV",
    # "BrokerInfrastructure",       # avoid disabling to keep shell infra stable
    # moved ShellHWDetection to Manual below
    "WindowsMediaPlayerNetworkSharingService",
    "PrintWorkflowUserSvc_5511c",
    "Fax",
    "AdobeARMservice",

    # Identity/Provisioning
    "CredentialEnrollmentManagerUserSvc_5511c",
    "ConsentUxUserSvc_5511c",
    "UnistoreSvc_5511c",
    "UserDataSvc_5511c",
    "CaptureService_5511c",
    "CloudBackupRestoreSvc_5511c",
    "PrintWorkflowUserSvc_5511c",

    # Optional Background Tasks
    "TrkWks",
    "TimeBrokerSvc",
    "spooler",
    "hns"
)

$servicesToManual = @(
    "UsoSvc",
    "WpnService",
    "WpnUserService",
    "wuauserv",
    "Schedule",
    "CoreMessagingRegistrar",
    "Dhcp",
    "GroupPolicyClient",

    # AutoPlay / device notifications kept Manual
    "ShellHWDetection",

    # Keep audio and mic functional but not auto-starting
    "AudioEndpointBuilder",
    "Audiosrv",

    # Camera stack
    "FrameServer",
    "camsvc",

    # Stylus / Surface / Tablet input
    "SurfaceService",
    "SurfaceIntegrationService",
    "TabletInputService",
    "hidserv",

    # Bluetooth services (stylus button pairing, peripherals)
    "bthserv",
    "BTAGService",
    "BthAvctpSvc",

    # UAC / elevation (needed for installers, IDEs)
    "Appinfo"
)

# Note: Microsoft Teams, OneNote, and Whiteboard are apps, not Windows services.
# Their auto-start should be controlled via Startup Apps or app settings. This script
# ensures background push (Wpn*) is Manual and avoids disabling services they might depend on.

# Stop unnecessary services (no startup type changes)
foreach ($svc in $servicesToDisable) {
    try {
        if ($WhatIf) { Write-Host "[WhatIf] Would stop: $svc" -ForegroundColor DarkYellow }
        else {
            Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
            Write-Host "Stopped: $svc"
        }
    } catch {
        Write-Host "Failed or not found: $svc"
    }
}

# Set some to manual instead of disabling (skipped in SessionOnly)
foreach ($svc in $servicesToManual) {
    try {
        if ($SessionOnly) {
            if ($WhatIf) { Write-Host "[WhatIf] Would keep current startup (SessionOnly), no change for: $svc" -ForegroundColor DarkYellow }
            else { Write-Host "SessionOnly: no startup change for: $svc" }
        } else {
            if ($WhatIf) { Write-Host "[WhatIf] Would set to Manual: $svc" -ForegroundColor DarkYellow }
            else {
                Set-Service -Name $svc -StartupType Manual -ErrorAction SilentlyContinue
                Write-Host "Set to Manual: $svc"
            }
        }
    } catch {
        Write-Host "Failed or not found: $svc"
    }
}

# -------- Dynamic detection (opt-in) --------
function Get-CompanyFromPath([string]$Path) {
    if (-not $Path) { return $null }
    try {
        $exe = $Path.Trim('"')
        if ($exe -match '^(?<file>[^ ]+\.exe)') { $exe = $Matches['file'] }
        $fi = Get-Item -LiteralPath $exe -ErrorAction Stop
        return $fi.VersionInfo.CompanyName
    } catch { return $null }
}
function Get-DynamicDisableCandidates {
    # Protected core services that we never disable here
    $protected = @(
        # Networking / core OS
        'Dhcp','Dnscache','NlaSvc','WlanSvc','Netman','LanmanWorkstation','EventLog','RpcSs','Winmgmt','Schedule','PlugPlay','TimeBrokerSvc',
        # Update / policy
        'wuauserv','UsoSvc','BITS','GroupPolicyClient','gpsvc',
        # Storage / file system
        'ntfs','uds','defragsvc','LanmanServer',
        # Shell / UAC
        'Appinfo','BrokerInfrastructure','ShellHWDetection','StateRepository',
        # Audio / HID / Stylus / Camera / Bluetooth
        'Audiosrv','AudioEndpointBuilder','hidserv','SurfaceService','SurfaceIntegrationService','TabletInputService','FrameServer','camsvc','bthserv','BTAGService','BthAvctpSvc',
        # Printing optional kept unless user opts otherwise
        'Spooler',
        # Security
        'SecurityHealthService','wscsvc','WinDefend','WdNisSvc','SgrmBroker','mpssvc'
    )

    # Also protect anything we already decided to keep as Manual
    $protected += $servicesToManual

    $running = Get-CimInstance -ClassName Win32_Service | Where-Object { $_.State -eq 'Running' -and $_.StartMode -ne 'Disabled' }

    $candidates = foreach ($svc in $running) {
        $name = $svc.Name
        if ($protected -contains $name) { continue }

        # Skip if system drivers/shared processes or no path
        $path = $svc.PathName
        if (-not $path -or $path -match '^(?:system32|\%SystemRoot\%)' -and $svc.StartName -eq 'LocalSystem') {
            # still allow some OEM patterns below
            $isOem = $false
        }

        # Skip if many dependents rely on it
        try {
            $gs = Get-Service -Name $name -ErrorAction Stop
            if ($gs.DependentServices -and $gs.DependentServices.Count -gt 0) { continue }
        } catch {}

        # Prefer OEM/vendor or known background UX
        $company = Get-CompanyFromPath -Path $path
        $isOem = ($company -and $company -notlike '*Microsoft*') -or ($name -match '(Intel|Dell|HP|ASUS|Acer|Lenovo|Nahimic|Realtek|Killer|Alienware|Dragon|Corsair|MSI|NVIDIA|AMD)')
        $isBackground = $name -match '^(WMPNetworkSvc|Fax|SSDPSRV|MapsBroker|DiagTrack|CDPSvc|TrkWks)$'

        if ($isOem -or $isBackground) {
            [pscustomobject]@{
                Name        = $name
                DisplayName = $svc.DisplayName
                StartMode   = $svc.StartMode
                Company     = $company
                Reason      = if ($isOem) { 'OEM/Third-party background' } else { 'Windows optional background' }
            }
        }
    }
    return $candidates | Sort-Object Name -Unique
}

$dyn = Get-DynamicDisableCandidates
if ($dyn -and $dyn.Count -gt 0) {
    Write-Host "`nDynamic candidates to disable (running now):" -ForegroundColor Yellow
    $dyn | Select-Object Name,DisplayName,StartMode,Company,Reason | Format-Table -AutoSize | Out-Host

    if ($ApplyDynamic) {
        foreach ($row in $dyn) {
            $n = $row.Name
            try {
                if ($WhatIf) { Write-Host "[WhatIf] Would stop: $n ($($row.Reason))" -ForegroundColor DarkYellow }
                else {
                    Stop-Service -Name $n -Force -ErrorAction SilentlyContinue
                    Write-Host "[Dynamic] Stopped: $n ($($row.Reason))" -ForegroundColor Cyan
                }
            } catch {
                Write-Host "[Dynamic] Failed or not found: $n" -ForegroundColor Red
            }
        }
    } else {
        Write-Host "Use -ApplyDynamic to disable these automatically, or re-run with -WhatIf to preview." -ForegroundColor Gray
    }
} else {
    Write-Host "No dynamic disable candidates detected (or already minimized)." -ForegroundColor DarkGray
}

# -------- Optional: end spurious background processes (opt-in) --------
function Get-ProcessCompany([string]$Path) {
    try { return (Get-Item -LiteralPath $Path).VersionInfo.CompanyName } catch { return $null }
}

function Get-SpuriousProcesses {
    # Always-safe allow list (never stop)
    $allowNames = @(
        'Code','Code - Insiders','Windsurf','chrome','msedge','firefox','powershell','pwsh','cmd','conhost','explorer','notepad','windbg','devenv',
        'dllhost','RuntimeBroker','sihost','SearchHost','StartMenuExperienceHost','ctfmon','TextInputHost'
    )

    # Base OEM/3rd party pattern
    $oemPattern = '(Intel|Dell|HP|ASUS|Acer|Lenovo|Nahimic|Realtek|Killer|Alienware|Dragon|Corsair|MSI|NVIDIA|AMD|Logi|Razer|Synaptics)'

    # Optional Microsoft app processes (session apps)
    $msAppPatterns = @()
    if ($AggressiveProcesses) {
        $msAppPatterns = @(
            'OneDrive','OneDriveStandaloneUpdater','ms%-?teams','Teams','Widgets','WidgetService','GameBar','GameBarFTServer','GameBarPresenceWriter',
            'PhoneExperienceHost','YourPhone','Skype','ONENOTE','OneNote','Whiteboard','Clipchamp','Xbox','XblGameSave','XboxAppServices','SearchIndexer'
        )
    }

    # Optional chat/game/media launchers
    $chatGamePatterns = @()
    if ($IncludeGameAndChat) {
        $chatGamePatterns = @(
            'Discord','Slack','Steam','EpicGamesLauncher','Battle\.net','Origin','EA (App|Desktop)','GalaxyClient','Ubisoft.*Connect',
            'zoom','Zoom','ZoomBrowser','TeamsMachineUninstaller','Telegram','WhatsApp','Signal','Spotify','GitHubDesktop'
        )
    }

    $patterns = @($msAppPatterns + $chatGamePatterns)
    $procs = Get-Process | Where-Object { $_.Id -ne $PID }
    foreach ($p in $procs) {
        $name = $p.ProcessName
        if ($allowNames -contains $name) { continue }

        $path = $null
        try { $path = $p.Path } catch {}
        $company = if ($path) { Get-ProcessCompany -Path $path } else { $null }

        $isOem = ($company -and $company -notlike '*Microsoft*') -or ($name -match $oemPattern)
        $matchesExtra = $false
        foreach ($pat in $patterns) {
            if ($name -match $pat) { $matchesExtra = $true; break }
        }

        if ($isOem -or $matchesExtra) {
            [pscustomobject]@{ Name=$name; Id=$p.Id; Company=$company; CPU=$p.CPU; WS_MB=[math]::Round(($p.WorkingSet64/1MB),1) }
        }
    }
}

if ($StopSpurious) {
    $cand = Get-SpuriousProcesses | Sort-Object WS_MB -Descending
    if ($cand -and $cand.Count -gt 0) {
        Write-Host "`nSpurious OEM/3rd-party processes:" -ForegroundColor Yellow
        $cand | Format-Table -AutoSize | Out-Host
        foreach ($c in $cand) {
            try {
                if ($WhatIf) {
                    Write-Host "[WhatIf] Would stop process: $($c.Name) (PID $($c.Id))" -ForegroundColor DarkYellow
                } else {
                    $proceed = $true
                    if ($ConfirmEach) {
                        $answer = Read-Host ("Stop process $($c.Name) (PID $($c.Id)) using ~${0} MB? [y/N]" -f $c.WS_MB)
                        if (-not $answer -or $answer.ToLower() -notin @('y','yes')) { $proceed = $false }
                    }
                    if ($proceed) {
                        Stop-Process -Id $c.Id -Force -ErrorAction Stop
                        Write-Host "Stopped process: $($c.Name) (PID $($c.Id))" -ForegroundColor Cyan
                    } else {
                        Write-Host "Skipped: $($c.Name) (PID $($c.Id))" -ForegroundColor Gray
                    }
                }
            } catch { Write-Host "Failed to stop: $($c.Name) (PID $($c.Id))" -ForegroundColor Red }
        }
    } else {
        Write-Host "No spurious OEM processes detected." -ForegroundColor DarkGray
    }
}

# -------- WhatIf: Estimate RAM Reclaim --------
if ($WhatIf) {
    try {
        # Collect planned service candidates: static + optional dynamic
        $plannedSvcNames = New-Object System.Collections.Generic.HashSet[string]
        foreach ($n in $servicesToDisable) {
            try {
                $ci = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$n'" -ErrorAction Stop
                if ($ci.State -eq 'Running') { [void]$plannedSvcNames.Add($n) }
            } catch {}
        }
        if ($ApplyDynamic -and $dyn) {
            foreach ($row in $dyn) { if ($row.Name) { [void]$plannedSvcNames.Add([string]$row.Name) } }
        }

        # Resolve service PIDs and working sets
        $svcPids = New-Object System.Collections.Generic.HashSet[int]
        $svcRows = @()
        foreach ($n in $plannedSvcNames) {
            try {
                $ci = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$n'" -ErrorAction Stop
                $svcPid = [int]$ci.ProcessId
                if ($svcPid -gt 0) {
                    [void]$svcPids.Add($svcPid)
                    $p = Get-Process -Id $svcPid -ErrorAction SilentlyContinue
                    if ($p) {
                        $svcRows += [pscustomobject]@{
                            Name   = $n
                            PID    = $svcPid
                            Image  = $p.ProcessName
                            WS_MB  = [math]::Round(($p.WorkingSet64/1MB),1)
                            Shared = ($p.ProcessName -ieq 'svchost')
                        }
                    }
                }
            } catch {}
        }
        $svcTotalMB = [math]::Round(($svcRows | Select-Object -ExpandProperty WS_MB | Measure-Object -Sum).Sum,1)
        $svcSharedMB = [math]::Round(($svcRows | Where-Object {$_.Shared} | Select-Object -ExpandProperty WS_MB | Measure-Object -Sum).Sum,1)

        # Process candidates (if any listed above)
        $procTotalMB = 0.0
        if ($StopSpurious) {
            $procCand = Get-SpuriousProcesses
            if ($procCand) { $procTotalMB = [math]::Round(($procCand | Select-Object -ExpandProperty WS_MB | Measure-Object -Sum).Sum,1) }
        }

        $grandTotal = [math]::Round(($svcTotalMB + $procTotalMB),1)
        Write-Host "`n[Estimate] Potential RAM reclaim (WhatIf):" -ForegroundColor Yellow
        Write-Host (" - Services: {0} MB (of which svchost/shared approx: {1} MB)" -f $svcTotalMB,$svcSharedMB) -ForegroundColor Gray
        if ($StopSpurious) { Write-Host (" - Processes: {0} MB (OEM/3rd-party)" -f $procTotalMB) -ForegroundColor Gray }
        Write-Host (" - Total: {0} MB (approx.)" -f $grandTotal) -ForegroundColor Cyan
    } catch {
        Write-Host "[Estimate] Unable to compute RAM estimate: $($_.Exception.Message)" -ForegroundColor DarkYellow
    }
}

Write-Host "Minimal mode activated. Stylus + Web support intact." -ForegroundColor Green
