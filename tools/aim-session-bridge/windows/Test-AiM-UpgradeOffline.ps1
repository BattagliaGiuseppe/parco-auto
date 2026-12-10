# Rehearse the actual updater on a temporary copy. Never start or update the real Bridge.
param([string]$ReportPath = '')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$source = Split-Path -Parent $PSScriptRoot
$originalLocal = $env:LOCALAPPDATA
$originalKey = $env:MM_BRIDGE_KEY
$real = Join-Path $originalLocal 'MotorsportManagement\AiMBridge'
$work = Join-Path ([IO.Path]::GetTempPath()) ('MM-upgrade-rehearsal-' + [guid]::NewGuid().ToString('N'))
if (-not $ReportPath) {
  $ReportPath = Join-Path ([Environment]::GetFolderPath('Desktop')) ('MM_AiM_Upgrade_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.json')
}
$report = [ordered]@{schema='mm_aim_offline_upgrade_v1';candidate='p2.9.5.3.4';mode='isolated_copy_no_production';checks=[ordered]@{};pass=$false}
$files = @('src.mjs','config.example.json','windows/Status-AiM-Bridge.ps1','windows/Stop-AiM-Bridge.ps1','windows/Run-AiM-Bridge.ps1','lib/aim-parse-worker.mjs','lib/aim-official-dll-provider.mjs','lib/import-outcome.mjs')
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function Check([string]$name,[bool]$ok) { $report.checks[$name]=$ok; if (-not $ok) { throw "Check failed: $name" } }
function Snapshot([string]$root,[string[]]$paths) {
  $out = @{}
  foreach ($rel in $paths) {
    $p = Join-Path $root $rel
    if (Test-Path -LiteralPath $p -PathType Leaf) { $out[$rel] = Hash $p }
    else { $out[$rel] = 'ABSENT' }
  }
  return $out
}
function Same($left,$right) {
  if ($left.Count -ne $right.Count) { return $false }
  foreach ($k in $left.Keys) { if (-not $right.ContainsKey($k) -or $left[$k] -cne $right[$k]) { return $false } }
  return $true
}
try {
  $app = Join-Path $real 'app'
  $node = Join-Path $real 'runtime\node.exe'
  Check 'installed_legacy_version' ((Test-Path -LiteralPath $node -PathType Leaf) -and (Select-String -LiteralPath (Join-Path $app 'src.mjs') -SimpleMatch 'const BRIDGE_VERSION = "p2.9.5.3.3";' -Quiet))
  # Refuse to touch any process in the real installation. No stop command
  # is issued against it; the operator must already have stopped it.
  $active = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='node.exe'" | Where-Object { [string]::Equals([string]$_.ExecutablePath,$node,[StringComparison]::OrdinalIgnoreCase) })
  Check 'installed_bridge_stopped' ($active.Count -eq 0)
  $protected = @('data/config.json','data/bridge-key.dpapi','data/state.json','runtime/node.exe')
  $allReal = @($files | ForEach-Object { 'app/' + $_ }) + $protected
  # Hash real protected files locally, never copy or report their contents/hashes.
  $realBefore = Snapshot $real $allReal
  $manifest = Get-Content -LiteralPath (Join-Path $source 'release-manifest.json') -Raw | ConvertFrom-Json
  Check 'candidate_manifest' ($manifest.version -eq 'p2.9.5.3.4')
  foreach ($rel in @($files + 'windows/Upgrade-BridgeHealth.ps1')) {
    $p = $manifest.files.PSObject.Properties[$rel]
    if (-not $p -or (Hash (Join-Path $source $rel)) -cne [string]$p.Value) { throw 'Candidate file integrity failed' }
  }
  Check 'candidate_hashes' $true
  $isolatedLocal = Join-Path $work 'local'
  $root = Join-Path $isolatedLocal 'MotorsportManagement\AiMBridge'
  $clone = Join-Path $root 'app'
  $data = Join-Path $root 'data'
  $runtime = Join-Path $root 'runtime'
  foreach ($dir in @($clone,$data,$runtime,(Join-Path $clone 'windows'),(Join-Path $clone 'lib'))) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  Copy-Item -LiteralPath $node -Destination (Join-Path $runtime 'node.exe')
  foreach ($rel in $files) {
    $p = Join-Path $app $rel
    if (Test-Path -LiteralPath $p -PathType Leaf) { Copy-Item -LiteralPath $p -Destination (Join-Path $clone $rel) }
  }
  # The clone contains only reviewed program files and synthetic protected data.
  Set-Content -LiteralPath (Join-Path $data 'config.json') -Value '{"synthetic":true}' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $data 'bridge-key.dpapi') -Value 'SYNTHETIC-NOT-A-KEY' -Encoding ASCII
  Set-Content -LiteralPath (Join-Path $data 'state.json') -Value '{"syntheticState":true}' -Encoding ASCII
  $legacy = Snapshot $clone $files
  $protectedBefore = Snapshot $root $protected
  $env:LOCALAPPDATA = $isolatedLocal
  $env:MM_BRIDGE_KEY = $null
  # Invoke the unmodified candidate updater. No Bridge process is launched.
  & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $source 'windows\Upgrade-BridgeHealth.ps1')
  Check 'upgrade_succeeded' ($LASTEXITCODE -eq 0)
  $updated = Snapshot $clone $files
  $valid = $true
  foreach ($rel in $files) { if ($updated[$rel] -cne [string]$manifest.files.PSObject.Properties[$rel].Value) { $valid=$false } }
  Check 'installed_candidate_hashes' $valid
  Check 'protected_clone_unchanged' (Same $protectedBefore (Snapshot $root $protected))
  $backups = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-health-*')
  Check 'one_backup_created' ($backups.Count -eq 1)
  $backup = $backups[0].FullName
  Check 'backup_matches_original_code' (Same $legacy (Snapshot $backup $files))
  # Rehearse a code-only restore using the actual backup, only in the clone.
  foreach ($rel in $files) {
    $dst = Join-Path $clone $rel
    $saved = Join-Path $backup $rel
    if (Test-Path -LiteralPath $saved -PathType Leaf) { Copy-Item -LiteralPath $saved -Destination $dst -Force }
    elseif (Test-Path -LiteralPath $dst -PathType Leaf) { Remove-Item -LiteralPath $dst -Force }
  }
  Check 'restore_original_code' (Same $legacy (Snapshot $clone $files))
  Check 'protected_clone_after_restore' (Same $protectedBefore (Snapshot $root $protected))
  Check 'real_installation_unchanged' (Same $realBefore (Snapshot $real $allReal))
  $report.pass = $true
} catch {
  $report.error = 'Rehearsal failed. Check console and failed check name.'
  Write-Host $_.Exception.Message
} finally {
  $env:LOCALAPPDATA = $originalLocal
  $env:MM_BRIDGE_KEY = $originalKey
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
  $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
  Write-Host "Report: $ReportPath"
}
if (-not $report.pass) { exit 1 }
exit 0
