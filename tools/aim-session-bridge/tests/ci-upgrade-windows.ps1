# Synthetic Windows installation; never use the real local application folder.
param([Parameter(Mandatory=$true)][string]$Archive)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$work = Join-Path ([IO.Path]::GetTempPath()) ('MM-upgrade-ci-' + [guid]::NewGuid().ToString('N'))
$oldLocal = $env:LOCALAPPDATA
$node = (Get-Command node.exe -ErrorAction Stop).Source
function Assert([bool]$condition,[string]$message) {
  if (-not $condition) { throw $message }
}
function Hash([string]$file) { return (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }
try {
  $package = Join-Path $work 'package'
  New-Item -ItemType Directory -Path $package -Force | Out-Null
  Expand-Archive -LiteralPath $Archive -DestinationPath $package -Force
  $env:LOCALAPPDATA = Join-Path $work 'isolated-localappdata'
  $root = Join-Path $env:LOCALAPPDATA 'MotorsportManagement\AiMBridge'
  $app = Join-Path $root 'app'
  $data = Join-Path $root 'data'
  $runtime = Join-Path $root 'runtime'
  foreach ($dir in @($app,$data,$runtime,(Join-Path $app 'windows'),(Join-Path $app 'lib'),(Join-Path $app 'native\vendor'))) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
  Copy-Item -LiteralPath $node -Destination (Join-Path $runtime 'node.exe')
  Set-Content -LiteralPath (Join-Path $app 'src.mjs') -Value 'const BRIDGE_VERSION = "p2.9.5.3.3";' -Encoding ASCII
  $stop = Join-Path $app 'windows\Stop-AiM-Bridge.ps1'
  Set-Content -LiteralPath $stop -Value 'exit 1' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $data 'config.json') -Value '{"synthetic":true}' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $data 'bridge-key.dpapi') -Value 'SYNTHETIC-NOT-A-KEY' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $data 'state.json') -Value '{"syntheticState":true}' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $app 'native\vendor\MatLabXRK.dll') -Value 'SYNTHETIC-NOT-A-DLL' -Encoding ASCII
  $preserved = @{}
  foreach ($file in @((Join-Path $data 'config.json'),(Join-Path $data 'bridge-key.dpapi'),(Join-Path $data 'state.json'),(Join-Path $app 'native\vendor\MatLabXRK.dll'))) {
    $preserved[$file] = Hash $file
  }
  $updater = Join-Path $package 'windows\Upgrade-BridgeHealth.ps1'
  $oldHash = Hash (Join-Path $app 'src.mjs')
  # Tamper with the packaged source; updater must reject before any copy.
  $source = Join-Path $package 'src.mjs'
  $bytes = [IO.File]::ReadAllBytes($source)
  Add-Content -LiteralPath $source -Value '// CI intentional corruption'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -ne 0) 'Corrupt package accepted'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq $oldHash) 'Corrupt update modified installation'
  [IO.File]::WriteAllBytes($source,$bytes)
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -ne 0) 'Failed stop did not block upgrade'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq $oldHash) 'Failed stop modified installation'
  Set-Content -LiteralPath $stop -Value 'exit 0' -Encoding ASCII
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -eq 0) 'Upgrade failed'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq (Hash $source)) 'Installed source hash mismatch'
  foreach ($file in $preserved.Keys) { Assert ((Hash $file) -eq $preserved[$file]) "Protected file changed: $file" }
  $backup = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-health-*')
  Assert ($backup.Count -eq 1) 'Expected exactly one successful-update backup'
  Assert ((Hash (Join-Path $backup[0].FullName 'src.mjs')) -eq $oldHash) 'Original code not backed up'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -eq 0) 'Repeated upgrade failed'
  Assert (@(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-health-*').Count -eq 1) 'Repeated upgrade created another backup'
  foreach ($file in $preserved.Keys) { Assert ((Hash $file) -eq $preserved[$file]) "Repeated upgrade changed: $file" }
  Write-Host 'PASS Windows upgrade: corruption and stop failure rejected; configuration, encrypted key sentinel, state, DLL sentinel and previous source preserved; idempotent.'
} finally {
  $env:LOCALAPPDATA = $oldLocal
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
