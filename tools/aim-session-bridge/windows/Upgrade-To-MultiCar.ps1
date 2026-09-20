$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

$sourceRoot = Split-Path -Parent $PSScriptRoot
$installRoot = Join-Path $env:LOCALAPPDATA "MotorsportManagement\AiMBridge"
$appRoot = Join-Path $installRoot "app"
$dataRoot = Join-Path $installRoot "data"
$configPath = Join-Path $dataRoot "config.json"
$bridgeSecretPath = Join-Path $dataRoot "bridge-key.dpapi"
$legacyDeviceSecretPath = Join-Path $dataRoot "device-key.dpapi"
$stopScript = Join-Path $appRoot "windows\Stop-AiM-Bridge.ps1"
$startScript = Join-Path $appRoot "windows\Start-AiM-Bridge.ps1"

if (-not (Test-Path -LiteralPath $installRoot)) { throw "AiM Bridge esistente non trovato: $installRoot" }

Write-Host "============================================================"
Write-Host " Motorsport Management - Upgrade Multi-Car P2.9.5.2.4"
Write-Host "============================================================"

if (Test-Path -LiteralPath $stopScript) {
  Write-Host "==> Arresto bridge"
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stopScript | Out-Null
  Start-Sleep -Seconds 1
}

Write-Host "==> Aggiornamento file applicazione"
New-Item -ItemType Directory -Force -Path $appRoot,$dataRoot | Out-Null
Get-ChildItem -LiteralPath $sourceRoot -Force |
  Where-Object { $_.Name -notin @('node_modules','config.json','.mm-aim-bridge-state.json','.mm-aim-bridge-status.json','runtime') } |
  ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $appRoot -Recurse -Force }

Write-Host "==> Configurazione Bridge Key"
Write-Host "La chiave resta cifrata con Windows DPAPI ed e' leggibile solo dal tuo account Windows."
$secure = Read-Host "Incolla la Bridge Key generata dalla piattaforma" -AsSecureString
$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try {
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
  if ([string]::IsNullOrWhiteSpace($plain) -or $plain.Length -lt 20) { throw "Bridge Key non valida o troppo corta." }
}
finally {
  if ($ptr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
  $plain = $null
}
$secure | ConvertFrom-SecureString | Set-Content -LiteralPath $bridgeSecretPath -Encoding ASCII

Write-Host "==> Migrazione config Device Key -> Bridge Key"
if (-not (Test-Path -LiteralPath $configPath)) { throw "Config non trovato: $configPath" }
$raw = [System.IO.File]::ReadAllText($configPath).TrimStart([char]0xFEFF)
$config = $raw | ConvertFrom-Json
if ($config.PSObject.Properties['deviceKey']) { $config.PSObject.Properties.Remove('deviceKey') }
if ($config.PSObject.Properties['deviceKeyEnv']) { $config.PSObject.Properties.Remove('deviceKeyEnv') }
$config | Add-Member -NotePropertyName bridgeKey -NotePropertyValue "" -Force
$config | Add-Member -NotePropertyName bridgeKeyEnv -NotePropertyValue "MM_BRIDGE_KEY" -Force
$config | Add-Member -NotePropertyName machineName -NotePropertyValue $env:COMPUTERNAME -Force
$config | Add-Member -NotePropertyName routingRetrySeconds -NotePropertyValue 60 -Force
$json = $config | ConvertTo-Json -Depth 10
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($configPath,$json,$utf8NoBom)

if (Test-Path -LiteralPath $legacyDeviceSecretPath) {
  Move-Item -LiteralPath $legacyDeviceSecretPath -Destination ($legacyDeviceSecretPath + '.legacy') -Force
}

Write-Host "==> Upgrade completato"
Write-Host "La baseline/state precedente e' stata conservata. Nessun XRK storico viene riattivato."
Write-Host "Il bridge resta fermo finche' non viene avviato esplicitamente."
Write-Host "Dopo il collaudo usa 'AiM Bridge - Avvia'."
