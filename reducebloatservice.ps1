# Minimal Windows Mode Script (Stylus + Web only)
# Run PowerShell as Administrator before executing

$servicesToDisable = @(
    # OEM and Bloat Services
    "OneSyncSvc_5511c",
    "CDPUserSvc_5511c",
    "BluetoothUserService_5511c",
    "IntelConnectService",
    "IntelAudioService",
    "Intel Analytics Service",
    "IDBWM",
    "SurfaceService",
    "SurfaceIntegrationService",
    "ZoomCptService",

    # Audio (disable only if no sound needed)
    "AudioEndpointBuilder",
    "Audiosrv",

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

    # Bluetooth Services
    "bthserv",
    "BTAGService",
    "BthAvctpSvc",

    # Background/UX/UWP
    "StateRepository",
    "SstpSvc",
    "SSDPSRV",
    "ShellHWDetection",
    "BrokerInfrastructure",
    "WindowsMediaPlayerNetworkSharingService",
    "PrintWorkflowUserSvc_5511c",
    "Fax",
    "AppXSvc",
    "Appinfo",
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
    "hns",
    "hidserv"
)

$servicesToManual = @(
    "UsoSvc",
    "WpnService",
    "WpnUserService",
    "wuauserv",
    "Schedule",
    "CoreMessagingRegistrar",
    "Dhcp",
    "GroupPolicyClient"
)

# Disable unnecessary services
foreach ($svc in $servicesToDisable) {
    try {
        Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
        Write-Host "Disabled: $svc"
    } catch {
        Write-Host "Failed or not found: $svc"
    }
}

# Set some to manual instead of disabling
foreach ($svc in $servicesToManual) {
    try {
        Set-Service -Name $svc -StartupType Manual -ErrorAction SilentlyContinue
        Write-Host "Set to Manual: $svc"
    } catch {
        Write-Host "Failed or not found: $svc"
    }
}

Write-Host "Minimal mode activated. Stylus + Web support intact." -ForegroundColor Green
