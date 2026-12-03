@echo off
setlocal
echo Motorsport Management - Collaudo locale P2.9.5.3.4-C
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\Test-AiM-PairOffline.ps1"
set "RESULT=%ERRORLEVEL%"
echo Esito processo: %RESULT%
pause
exit /b %RESULT%
