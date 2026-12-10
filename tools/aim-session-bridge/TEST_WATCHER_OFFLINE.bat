@echo off
setlocal
cd /d "%~dp0"
echo Motorsport Management - AiM Bridge collaudo integrato offline
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\Test-AiM-WatcherOffline.ps1"
set "CODE=%ERRORLEVEL%"
echo.
echo Il Bridge installato non viene aggiornato. Invia il report JSON creato sul Desktop.
pause
exit /b %CODE%
