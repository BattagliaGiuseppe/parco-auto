@echo off
setlocal
cd /d "%~dp0"
echo Motorsport Management - AiM Bridge P2.9.5.3.4
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\Upgrade-BridgeHealth.ps1"
if errorlevel 1 (
  echo.
  echo AGGIORNAMENTO NON COMPLETATO. Leggi il messaggio sopra.
  pause
  exit /b 1
)
echo.
echo Verifica il messaggio sopra. Se aggiornato, avvia AiM Bridge dal menu Start.
pause
