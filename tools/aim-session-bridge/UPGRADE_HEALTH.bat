@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\Upgrade-BridgeHealth.ps1"
if errorlevel 1 (
  echo UPGRADE FALLITO. Leggi il messaggio sopra.
  pause
  exit /b 1
)
echo Upgrade completato. Il bridge NON e' stato avviato automaticamente.
pause
