@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "Minimal2-Profiles.ps1" -Profile Markets
pause
