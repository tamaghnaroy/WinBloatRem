<#
.SYNOPSIS
    A dynamic and reversible tool for tuning Windows services to create a minimal environment.
.DESCRIPTION
    This script provides an interactive menu to apply different levels of service optimization,
    from safe bloatware removal to more aggressive tuning for advanced users.
    Crucially, it automatically backs up the original service settings, allowing for a
    one-click restore to the system's default state.
.NOTES
    Author: Tamaghna Roy
    Version: 2.0
    Run this script with Administrator privileges.
#>

#Requires -RunAsAdministrator

# --- CONFIGURATION ---
# Define the path for the backup file. It will be created in the same directory as the script.
$backupFile = Join-Path $PSScriptRoot "ServiceBackup.csv"

# Define the tuning profiles. Each service has a 'Name' and a 'Note' explaining its function.
$tuningProfiles = @{
    # Level 1: Safest changes. Mostly third-party bloatware and telemetry.
    Safe = @(
        @{ Name = "DiagTrack";                  Note = "Microsoft Telemetry" },
        @{ Name = "AdobeARMservice";            Note = "Adobe Acrobat Updater" },
        @{ Name = "IntelConnectService";        Note = "Intel Bloatware" },
        @{ Name = "IntelAudioService";          Note = "Intel Bloatware" },
        @{ Name = "ZoomCptService";             Note = "Zoom Sharing Service" },
        @{ Name = "MapsBroker";                 Note = "Windows Maps Service" }
    )
    # Level 2: Disables non-essential Windows features. Still very low risk.
    Balanced = @(
        @{ Name = "Fax";                        Note = "Faxing capabilities" },
        @{ Name = "PrintWorkflowUserSvc_5511c"; Note = "Support for UWP printing" },
        @{ Name = "ShellHWDetection";           Note = "AutoPlay for new devices" },
        @{ Name = "spooler";                    Note = "Printing and Print to PDF. Disable if not needed." },
        @{ Name = "WMPNetworkSvc";              Note = "Windows Media Player library sharing" }
    )
    # Level 3: Aggressive changes. Can impact functionality. FOR ADVANCED USERS.
    # Disabling these can break stylus buttons, auto-rotation, and even system stability.
    Aggressive = @(
        @{ Name = "bthserv";                    Note = "Core Bluetooth. Breaks Bluetooth devices." },
        @{ Name = "hidserv";                    Note = "Human Interface Devices. Breaks stylus buttons/extra features." },
        @{ Name = "SensorService";              Note = "Sensors like accelerometer. Breaks auto-rotation." },
        @{ Name = "CDPUserSvc_5511c";           Note = "Connected Devices Platform. Affects device discovery." },
        @{ Name = "UsoSvc";                     Note = "Windows Update Orchestrator. Stops automatic updates." },
        @{ Name = "wuauserv";                   Note = "Windows Update service. Stops automatic updates." }
    )
}

# --- FUNCTIONS ---

function Set-ServiceStateNative {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Name,

        [Parameter(Mandatory=$true)]
        [ValidateSet('Auto','Manual','Disabled')]
        [string]$TargetMode,

        [ValidateSet(0,1)]
        [int]$TargetDelayed = 0
    )

    $map = @{ 'Auto'='Automatic'; 'Manual'='Manual'; 'Disabled'='Disabled' }
    $desired = $map[$TargetMode]

    try {
        $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$Name'" -ErrorAction Stop
        Write-Verbose "Found service '$Name'"
    } catch {
        Write-Verbose "Service '$Name' not found: $($_.Exception.Message)"
        return $false
    }

    $success = $true

    if ($PSCmdlet.ShouldProcess($Name, "ChangeStartMode -> $desired")) {
        try {
            $rv = Invoke-CimMethod -InputObject $svc -MethodName ChangeStartMode -Arguments @{ StartMode = $desired } -ErrorAction Stop
            if ($rv.ReturnValue -ne 0) {
                Write-Verbose "ChangeStartMode returned code $($rv.ReturnValue)"
                $success = $false
            } else {
                Write-Verbose "StartMode set to '$desired'"
            }
        } catch {
            Write-Verbose "ChangeStartMode failed: $($_.Exception.Message)"
            $success = $false
        }
    }

    # Delayed AutoStart handling
    if ($TargetMode -eq 'Auto') {
        if ($PSCmdlet.ShouldProcess($Name, "Set DelayedAutoStart=$TargetDelayed")) {
            try {
                if ($TargetDelayed -eq 1) {
                    & sc.exe config $Name start= delayed-auto | Out-Null
                    Write-Verbose "Configured delayed-auto start"
                } else {
                    & sc.exe config $Name start= auto | Out-Null
                    reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
                    Write-Verbose "Configured regular auto (DelayedAutostart=0)"
                }
            } catch {
                Write-Verbose "Setting delayed autostart failed: $($_.Exception.Message)"
                $success = $false
            }
        }
    } else {
        if ($PSCmdlet.ShouldProcess($Name, "Ensure DelayedAutostart=0")) {
            try {
                reg.exe add "HKLM\System\CurrentControlSet\Services\$Name" /v DelayedAutostart /t REG_DWORD /d 0 /f | Out-Null
                Write-Verbose "Cleared DelayedAutostart flag"
            } catch {
                Write-Verbose "Clearing DelayedAutostart failed: $($_.Exception.Message)"
                $success = $false
            }
        }
    }

    return [bool]$success
}

# Function to back up the current state of services before changing them
function Backup-Services {
    param (
        [array]$serviceNames
    )

    if (Test-Path $backupFile) {
        Write-Host "[INFO] Backup file already exists. Skipping backup." -ForegroundColor Cyan
        return
    }

    Write-Host "[INFO] Creating a backup of original service settings..." -ForegroundColor Cyan
    $backupData = @()

    foreach ($serviceName in $serviceNames) {
        $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if ($service) {
            $backupData += [PSCustomObject]@{
                Name        = $service.Name
                StartupType = $service.StartupType
            }
        }
    }

    $backupData | Export-Csv -Path $backupFile -NoTypeInformation
    Write-Host "[SUCCESS] Backup created at '$backupFile'" -ForegroundColor Green
}

# Function to apply a selected tuning profile
function Apply-Profile {
    param (
        [string]$profileName
    )

_
    $servicesToDisable = $tuningProfiles[$profileName]
    if (!$servicesToDisable) {
        Write-Host "[ERROR] Profile '$profileName' not found." -ForegroundColor Red
        return
    }

    # Combine all profiles for a comprehensive backup on the first run
    $allServices = ($tuningProfiles.Values | ForEach-Object { $_.Name })
    Backup-Services -serviceNames $allServices

    Write-Host "`n[APPLYING PROFILE: $profileName]" -ForegroundColor Yellow
    foreach ($serviceInfo in $servicesToDisable) {
        $serviceName = $serviceInfo.Name
        $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue

        if ($service) {
            if ($service.StartType -eq "Disabled") {
                Write-Host "  - Skipping '$serviceName'. Already disabled." -ForegroundColor Gray
            } else {
                try {
                    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
                    Set-Service -Name $serviceName -StartupType Disabled -ErrorAction Stop
                    Write-Host "  - Disabled '$serviceName' ($($serviceInfo.Note))" -ForegroundColor Green
                } catch {
                    Write-Host "  - FAILED to disable '$serviceName'. May be protected." -ForegroundColor Red
                }
            }
        } else {
            Write-Host "  - Skipping '$serviceName'. Service not found." -ForegroundColor Gray
        }
    }
    Write-Host "[COMPLETE] Profile '$profileName' applied." -ForegroundColor Yellow
}

# Function to restore services from the backup file
function Restore-From-Backup {
    if (-not (Test-Path $backupFile)) {
        Write-Host "[ERROR] No backup file found at '$backupFile'. Cannot restore." -ForegroundColor Red
        return
    }

    Write-Host "[RESTORING] Reading from backup file..." -ForegroundColor Yellow
    $backupData = Import-Csv -Path $backupFile

    foreach ($entry in $backupData) {
        $serviceName = $entry.Name
        $originalStartup = $entry.StartupType

        $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if ($service) {
            try {
                Set-Service -Name $serviceName -StartupType $originalStartup -ErrorAction Stop
                Write-Host "  - Restored '$serviceName' to '$originalStartup'" -ForegroundColor Green
            } catch {
                Write-Host "  - FAILED to restore '$serviceName'." -ForegroundColor Red
            }
        } else {
            Write-Host "  - Skipping '$serviceName'. Service not found." -ForegroundColor Gray
        }
    }

    # Clean up the backup file after a successful restore
    Remove-Item $backupFile
    Write-Host "[COMPLETE] System services have been restored to their original settings. Backup file removed." -ForegroundColor Yellow
}

# --- MAIN SCRIPT MENU ---

do {
    Clear-Host
    Write-Host "=====================================" -ForegroundColor Magenta
    Write-Host "  Dynamic Windows Service Tuner"
    Write-Host "=====================================" -ForegroundColor Magenta
    Write-Host "Choose an option:"
    Write-Host " [1] Apply 'Safe' Profile (Bloatware & Telemetry)"
    Write-Host " [2] Apply 'Balanced' Profile (Non-essential Windows Features)"
    Write-Host " [3] Apply 'Aggressive' Profile (WARNING: May break functionality)"
    Write-Host "-------------------------------------"
    Write-Host " [R] Restore All Services from Backup"
    Write-Host " [Q] Quit"
    $choice = Read-Host "Enter your choice"

    switch ($choice) {
        '1' { Apply-Profile -profileName "Safe" }
        '2' { Apply-Profile -profileName "Balanced" }
        '3' {
            Write-Host "[WARNING] The 'Aggressive' profile can disable core functionality like Bluetooth, Stylus buttons," -ForegroundColor Red
            Write-Host "and automatic updates. Only proceed if you understand the risks." -ForegroundColor Red
            $confirm = Read-Host "Are you sure you want to continue? (y/n)"
            if ($confirm -eq 'y') {
                Apply-Profile -profileName "Aggressive"
            }
        }
        'r' { Restore-From-Backup }
        'q' { Write-Host "Exiting script."; break }
        default { Write-Host "Invalid option. Please try again." -ForegroundColor Red }
    }

    if ($choice -ne 'q') {
        Read-Host "`nPress Enter to return to the menu..."
    }

} while ($choice -ne 'q')