@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0windows\Test-AiM-UpgradeOffline.ps1"
set "RC=%ERRORLEVEL%"
echo.
pause
exit /b %RC%
