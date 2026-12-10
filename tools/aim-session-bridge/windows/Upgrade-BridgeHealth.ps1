$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0
$sourceRoot = Split-Path -Parent $PSScriptRoot
$root = Join-Path $env:LOCALAPPDATA "MotorsportManagement\AiMBridge"
$app = Join-Path $root "app"
$data = Join-Path $root "data"
$node = Join-Path $root "runtime\node.exe"
$files = @("src.mjs", "config.example.json", "windows\Status-AiM-Bridge.ps1", "windows\Stop-AiM-Bridge.ps1", "windows\Run-AiM-Bridge.ps1", "lib\aim-parse-worker.mjs", "lib\aim-official-dll-provider.mjs", "lib\import-outcome.mjs")
foreach ($required in @((Join-Path $app "src.mjs"), (Join-Path $app "windows\Stop-AiM-Bridge.ps1"), (Join-Path $data "config.json"), (Join-Path $data "bridge-key.dpapi"), $node)) {
  if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Installazione Multi-Car non trovata o incompleta: $required" }
}
foreach ($file in $files) {
  if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $file) -PathType Leaf)) { throw "File aggiornamento mancante: $file" }
}
# Verify the release manifest before stopping or changing the installed Bridge.
$manifestPath = Join-Path $sourceRoot "release-manifest.json"
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "Manifest aggiornamento mancante. Estrarre lo ZIP completo." }
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($manifest.version -ne "p2.9.5.3.4" -or -not $manifest.files) { throw "Manifest aggiornamento non valido." }
foreach ($file in $files) {
  $relative = $file.Replace('\','/')
  $property = $manifest.files.PSObject.Properties[$relative]
  if (-not $property -or [string]$property.Value -notmatch '^[a-f0-9]{64}$') { throw "Hash mancante: $file" }
  $actual = (Get-FileHash -LiteralPath (Join-Path $sourceRoot $file) -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($actual -cne [string]$property.Value) { throw "Integrita' pacchetto non valida: $file" }
}
if (-not (Select-String -LiteralPath (Join-Path $sourceRoot "src.mjs") -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.4";' -Quiet)) { throw "Versione sorgente non corretta." }
$installedSource = Join-Path $app "src.mjs"
if (Select-String -LiteralPath $installedSource -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.4";' -Quiet) {
  Write-Host "Versione P2.9.5.3.4 gia' installata. Nessuna modifica."
  exit 0
}
if (-not ((Select-String -LiteralPath $installedSource -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.2.4";' -Quiet) -or (Select-String -LiteralPath $installedSource -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.1";' -Quiet) -or (Select-String -LiteralPath $installedSource -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.2";' -Quiet) -or (Select-String -LiteralPath $installedSource -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.3";' -Quiet))) {
  throw "Versione installata non supportata da questo aggiornamento. Nessun downgrade o reinstallazione automatica."
}
foreach ($script in @("src.mjs", "lib\aim-parse-worker.mjs", "lib\aim-official-dll-provider.mjs", "lib\import-outcome.mjs")) {
  & $node --check (Join-Path $sourceRoot $script)
  if ($LASTEXITCODE -ne 0) { throw "Controllo sintassi Node fallito: $script" }
}
# Use the validated candidate stop script, not the legacy PID-only script.
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sourceRoot "windows\Stop-AiM-Bridge.ps1")
if ($LASTEXITCODE -ne 0) { throw "Arresto Bridge fallito. Aggiornamento annullato." }
# Hold the same singleton object as the launcher during replacement. The
# existing launcher holds an object handle (not mutex ownership).
$updateMutex = $null
for ($i=0; $i -lt 40; $i++) {
  $created = $false
  $updateMutex = New-Object System.Threading.Mutex($false, "Local\MotorsportManagementAiMBridge", [ref]$created)
  if ($created) { break }
  $updateMutex.Dispose()
  $updateMutex = $null
  Start-Sleep -Milliseconds 250
}
if ($null -eq $updateMutex) { throw "Launcher ancora attivo. Aggiornamento annullato." }
try {
# Catch a new process started between the initial stop and singleton acquisition.
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sourceRoot "windows\Stop-AiM-Bridge.ps1")
if ($LASTEXITCODE -ne 0) { throw "Verifica finale arresto fallita. Aggiornamento annullato." }
$backup = Join-Path $root ("backup-health-" + (Get-Date -Format "yyyyMMdd-HHmmss") + "-" + [guid]::NewGuid().ToString("N").Substring(0,8))
New-Item -ItemType Directory -Path $backup -Force | Out-Null
foreach ($file in $files) {
  $old = Join-Path $app $file
  $dest = Join-Path $backup $file
  New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
  if (Test-Path -LiteralPath $old) { Copy-Item -LiteralPath $old -Destination $dest -Force }
}
try {
  foreach ($file in $files) { Copy-Item -LiteralPath (Join-Path $sourceRoot $file) -Destination (Join-Path $app $file) -Force }
  foreach ($file in $files) {
    $expected = [string]$manifest.files.PSObject.Properties[$file.Replace('\','/')].Value
    $actual = (Get-FileHash -LiteralPath (Join-Path $app $file) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -cne $expected) { throw "Verifica file installato fallita: $file" }
  }
  foreach ($script in @("src.mjs", "lib\aim-parse-worker.mjs", "lib\aim-official-dll-provider.mjs", "lib\import-outcome.mjs")) {
    & $node --check (Join-Path $app $script)
    if ($LASTEXITCODE -ne 0) { throw "Controllo sintassi installata fallito: $script" }
  }
} catch {
  foreach ($file in $files) {
    $saved = Join-Path $backup $file
    if (Test-Path -LiteralPath $saved) { Copy-Item -LiteralPath $saved -Destination (Join-Path $app $file) -Force }
    elseif (Test-Path -LiteralPath (Join-Path $app $file)) { Remove-Item -LiteralPath (Join-Path $app $file) -Force }
  }
  throw
}
Write-Host "Upgrade P2.9.5.3.4 completato. Config, chiave DPAPI e dati invariati."
Write-Host "Backup: $backup"
Write-Host "Il Bridge resta fermo. Avviarlo dopo aver verificato il deploy web."

} finally { $updateMutex.Dispose() }
