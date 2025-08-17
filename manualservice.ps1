$svc = 'RpcSs'
Get-CimInstance Win32_Service -Filter "Name='$svc'" |
  Select-Object Name, State, StartMode, ServiceType, StartName, DisplayName

# If StartMode = Disabled and it’s not a driver, re-enable:
Set-Service -Name $svc -StartupType Manual
Start-Service -Name $svc