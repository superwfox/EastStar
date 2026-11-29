@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0sweep.ps1"
set "status=%ERRORLEVEL%"
pause
exit /b %status%
