# Isolated full watcher acceptance test. Never updates or starts the installed Bridge.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$source = Split-Path -Parent $PSScriptRoot
$root = Join-Path $env:LOCALAPPDATA 'MotorsportManagement\AiMBridge'
$app = Join-Path $root 'app'
$node = Join-Path $root 'runtime\node.exe'
$state = Join-Path $root 'data\status.json'
if (-not (Test-Path -LiteralPath $node -PathType Leaf)) { throw 'Runtime Node del Bridge non trovato.' }
if (Test-Path -LiteralPath $state) {
  $status = Get-Content -LiteralPath $state -Raw | ConvertFrom-Json
  if ($status.PSObject.Properties['pid'] -and $status.pid) {
    $proc = Get-Process -Id ([int]$status.pid) -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match '^node$') { throw 'Bridge attivo. Arrestarlo dal menu Start prima del collaudo.' }
  }
}
$installedSrc = Join-Path $app 'src.mjs'
if (-not (Test-Path -LiteralPath $installedSrc -PathType Leaf)) { throw 'Sorgente Bridge installata non trovata.' }
if (-not (Select-String -LiteralPath $installedSrc -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.3";' -Quiet)) { throw 'Questo kit di collaudo richiede la P2.9.5.3.3 installata.' }
$modules = Join-Path $app 'node_modules'
if (-not (Test-Path -LiteralPath (Join-Path $modules 'aim-xrk') -PathType Container)) { throw 'Dipendenza aim-xrk non installata.' }
# Read only the installed DLL location, never the Bridge key.
$dll = $null
$config = Join-Path $root 'data\config.json'
if (Test-Path -LiteralPath $config) {
  $cfg = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
  if ($cfg.PSObject.Properties['aimDllPath'] -and $cfg.aimDllPath) { $dll = [string]$cfg.aimDllPath }
}
if (-not $dll -and $env:MM_AIM_DLL_PATH) { $dll = $env:MM_AIM_DLL_PATH }
$locator = Join-Path $app 'native\vendor\dll-path.txt'
if (-not $dll -and (Test-Path -LiteralPath $locator)) { $dll = (Get-Content -LiteralPath $locator -Raw).Trim() }
if (-not $dll) { $dll = Join-Path $app 'native\staging-x64\MatLabXRK.dll' }
if (-not [IO.Path]::IsPathRooted($dll)) { $dll = Join-Path $app $dll }
if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) { throw "DLL AiM non trovata: $dll" }
if ([IO.Path]::GetFileName($dll) -ne 'MatLabXRK.dll') { throw 'Usare una DLL gia installata con nome MatLabXRK.dll.' }

$xrz = 'C:\AIM_DATA\Magione_BATTAGLIA_a_1063.xrz'
$xrk = 'C:\AIM_DATA\Magione_BATTAGLIA_a_1063.xrk'
if (-not (Test-Path -LiteralPath $xrz -PathType Leaf)) { $xrz = (Read-Host 'Percorso file XRZ').Trim('"') }
if (-not (Test-Path -LiteralPath $xrk -PathType Leaf)) { $xrk = (Read-Host 'Percorso file XRK').Trim('"') }
foreach ($f in @($xrz,$xrk)) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "File non trovato: $f" } }
$work = Join-Path ([IO.Path]::GetTempPath()) ('MM-AiM-watcher-' + [guid]::NewGuid().ToString('N'))
$desktop = [Environment]::GetFolderPath('Desktop')
$report = Join-Path $desktop ('MM_AiM_Watcher_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.json')
if (-not (Test-Path -LiteralPath $desktop -PathType Container)) { throw 'Desktop non disponibile.' }
$oldKey = $env:MM_BRIDGE_KEY
try {
  $env:MM_BRIDGE_KEY = $null
  New-Item -ItemType Directory -Path $work -Force | Out-Null
  foreach ($d in @('lib','native','tests')) { New-Item -ItemType Directory -Path (Join-Path $work $d) -Force | Out-Null }
  # Use only the candidate's reviewed code; borrow the installed dependencies and
  # official DLL location, not the existing configuration, key, state or logs.
  $manifest = Get-Content -LiteralPath (Join-Path $source 'release-manifest.json') -Raw | ConvertFrom-Json
  if ($manifest.version -ne 'p2.9.5.3.4') { throw 'Versione pacchetto non valida.' }
  $needed = @('src.mjs','lib/aim-date.mjs','lib/aim-official-dll-provider.mjs','lib/aim-parser.mjs','lib/aim-parse-worker.mjs','lib/lap-normalization.mjs','lib/production-import-policy.mjs','lib/import-outcome.mjs','native/read-aim-official.ps1','tests/offline-watch-pair.mjs')
  foreach ($rel in $needed) {
    $expected = $manifest.files.PSObject.Properties[$rel]
    $from = Join-Path $source $rel
    if (-not $expected -or (Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash.ToLowerInvariant() -cne [string]$expected.Value) { throw "File candidato non valido: $rel" }
    Copy-Item -LiteralPath $from -Destination (Join-Path $work $rel)
  }
  Copy-Item -LiteralPath $modules -Destination (Join-Path $work 'node_modules') -Recurse
  Write-Host 'Collaudo integrato locale. Tre letture AiM reali, server simulato sul PC, nessun invio in produzione.'
  & $node (Join-Path $work 'tests\offline-watch-pair.mjs') $xrz $xrk $dll $report
  $code = $LASTEXITCODE
  if (Test-Path -LiteralPath $report) { Write-Host "Inviare il report: $report" }
  exit $code
} finally {
  $env:MM_BRIDGE_KEY = $oldKey
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
