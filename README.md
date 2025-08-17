# Minimal2-Profiles.ps1

A two-profile Windows service and process trimming tool designed for aggressive RAM optimization and system cleanup.

## Overview

This PowerShell script provides two distinct profiles for managing Windows services and processes:
- **Markets**: Aggressive trimming for maximum RAM efficiency (Bloomberg/IDE/OneNote ready)
- **Everything**: Start all non-disabled services with no trimming

## Features

- **Self-elevating**: Automatically requests Administrator privileges via UAC
- **System Restore Point**: Creates restore point before making changes (safety first)
- **Session-only changes**: Does not modify startup behavior by default
- **Dynamic trimming**: Intelligently identifies and stops OEM/background services
- **Process cleanup**: Removes spurious processes (OEM + MS session + chat/game apps)
- **Defender handling**: Special logic to handle Windows Defender services

## Profiles

### Markets Profile (Default)
**Purpose**: RAM-first baseline optimized for Bloomberg Terminal, IDEs, and OneNote

**What it does**:
- Stops unnecessary services (telemetry, gaming, cloud sync, etc.)
- Trims OEM/vendor background services dynamically
- Kills spurious processes (Discord, Teams, Xbox, etc.)
- Keeps critical system services running
- Attempts to stop Windows Defender services (with special handling)

**Target services stopped**:
- Gaming: Xbox services, GameBar, RetailDemo
- Telemetry: DiagTrack, DPS, WerSvc
- Cloud/Office: OneDrive, ClickToRun, Edge updaters
- Printing: Spooler, Print services
- Optional: Windows Update, Search Indexer, WSL

### Everything Profile
**Purpose**: Start ALL non-disabled services, no trimming

**What it does**:
- Starts every service that isn't explicitly disabled
- No service stopping or process killing
- Useful for reverting aggressive changes
- Good for compatibility testing

## Usage

### Command Line
```powershell
# Run Markets profile (default)
.\Minimal2-Profiles.ps1

# Run specific profile
.\Minimal2-Profiles.ps1 -Profile Markets
.\Minimal2-Profiles.ps1 -Profile Everything

# Quick revert to Markets (ignores -Profile parameter)
.\Minimal2-Profiles.ps1 -SwitchOffEverything

# Launch profile apps after applying (currently disabled in config)
.\Minimal2-Profiles.ps1 -Profile Markets -Launch

# Preview mode (shows what would be done without doing it)
.\Minimal2-Profiles.ps1 -WhatIf
```

### Double-click Execution
Use the provided batch file:
- **Run-Markets-Profile.bat** - Double-click to run Markets profile

## Profile Switching

### Markets → Everything
```powershell
.\Minimal2-Profiles.ps1 -Profile Everything
```
This will start all non-disabled services, effectively reversing the Markets trimming.

### Everything → Markets
```powershell
.\Minimal2-Profiles.ps1 -Profile Markets
# OR
.\Minimal2-Profiles.ps1 -SwitchOffEverything
```

### Quick Revert
```powershell
.\Minimal2-Profiles.ps1 -SwitchOffEverything
```
Forces Markets profile regardless of -Profile parameter.

## Safety Features

1. **System Restore Point**: Created before first service stop
2. **Error handling**: Continues on individual service failures
3. **Critical service protection**: Never stops essential Windows services
4. **Session-only**: Changes don't persist across reboots by default

## Windows Defender Handling

The script includes special logic for Windows Defender services:
- Attempts to disable real-time monitoring first
- Uses `sc.exe` command for forced stopping
- Handles Tamper Protection gracefully
- May require Tamper Protection to be disabled manually

## Configuration

### Adding Apps to Launch
Edit the `Launch` arrays in the `$Profiles` section:
```powershell
Launch = @(
  @{File='Code.exe'; Args=$null; Admin=$false},
  @{File='onenote.exe'; Args=$null; Admin=$false}
)
```

### Modifying Service Lists
- **$CriticalKeep**: Services that are never stopped
- **$ServicesToDisablePattern**: Services targeted for stopping
- **$UnnecessaryServices**: Additional services to stop

### Process Whitelist
Edit the `$allow` array in `Get-SpuriousProcesses` to protect processes from being killed.

## Requirements

- Windows 10/11
- PowerShell 5.1 or later
- Administrator privileges (script will self-elevate)

## Version

Current version: 3.1

## Warning

This script makes aggressive changes to running services and processes. While it creates a restore point, always:
1. Save your work before running
2. Test in a non-production environment first
3. Have a backup/recovery plan ready

The script is designed for power users who understand the implications of stopping system services.
