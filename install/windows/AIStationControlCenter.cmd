@echo off
setlocal
set "SCRIPT=%~dp0AIStationControlCenter.ps1"
set "LAUNCHER=%~dp0AIStationLauncher.exe"
if not exist "%SCRIPT%" (
  echo AI Station Control Center script was not found: "%SCRIPT%"
  exit /b 1
)
if exist "%LAUNCHER%" (
  start "" "%LAUNCHER%" %*
) else (
  start "" /b "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "%SCRIPT%" %*
)
exit /b 0
