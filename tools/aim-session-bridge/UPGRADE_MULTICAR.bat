@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\Upgrade-To-MultiCar.ps1"
if errorlevel 1 (
  echo.
  echo UPGRADE FALLITO. Leggi il messaggio sopra.
  pause
  exit /b 1
)
echo.
echo Upgrade completato. Il bridge NON e' stato avviato automaticamente.
pause
