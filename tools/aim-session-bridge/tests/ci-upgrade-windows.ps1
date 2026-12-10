# Synthetic Windows installation; never use the real local application folder.
param([Parameter(Mandatory=$true)][string]$Archive)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$work = Join-Path ([IO.Path]::GetTempPath()) ('MM-upgrade-ci-' + [guid]::NewGuid().ToString('N'))
$oldLocal = $env:LOCALAPPDATA
$node = (Get-Command node.exe -ErrorAction Stop).Source
$fixtureProcesses = @()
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
  Set-Content -LiteralPath (Join-Path $app 'src.mjs') -Value @'
const BRIDGE_VERSION = "p2.9.5.3.3";
import {spawn} from "node:child_process";
import {writeFileSync} from "node:fs";
import {dirname,join} from "node:path";
const child=spawn(process.execPath,["-e","setInterval(()=>{},1000)"],{windowsHide:true,stdio:"ignore"});
writeFileSync(join(dirname(process.argv[3]),"child-"+process.pid+".txt"),String(child.pid));
setInterval(()=>{},1000);
'@ -Encoding ASCII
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
  # Exercise the packaged operator rehearsal before any fixture process starts.
  $rehearsalReport = Join-Path $work 'offline-upgrade-report.json'
  & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $package 'windows\Test-AiM-UpgradeOffline.ps1') -ReportPath $rehearsalReport
  Assert ($LASTEXITCODE -eq 0) 'Offline upgrade rehearsal failed'
  $rehearsal = Get-Content -LiteralPath $rehearsalReport -Raw | ConvertFrom-Json
  Assert ($rehearsal.pass -eq $true -and @($rehearsal.checks.PSObject.Properties).Count -eq 12) 'Offline rehearsal report incomplete'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq $oldHash) 'Rehearsal modified real fixture'
  Write-Host 'PASS packaged offline upgrade rehearsal: actual updater, verified backup and code restore, original installation unchanged.'
  # Two exact matching processes are ambiguous and must block the upgrade.
  $installedNode = Join-Path $runtime 'node.exe'
  $args = ('"{0}" --config "{1}"' -f (Join-Path $app 'src.mjs'),(Join-Path $data 'config.json'))
  $bridgeA = Start-Process -FilePath $installedNode -ArgumentList $args -PassThru -WindowStyle Hidden
  $fixtureProcesses += $bridgeA
  $bridgeB = Start-Process -FilePath $installedNode -ArgumentList $args -PassThru -WindowStyle Hidden
  $fixtureProcesses += $bridgeB
  $unrelated = Start-Process -FilePath $installedNode -ArgumentList '-e "setInterval(()=>{},1000)"' -PassThru -WindowStyle Hidden
  $fixtureProcesses += $unrelated
  $childAPath = Join-Path $data ("child-" + $bridgeA.Id + ".txt")
  $childBPath = Join-Path $data ("child-" + $bridgeB.Id + ".txt")
  for ($i=0; $i -lt 40; $i++) {
    if ((Test-Path -LiteralPath $childAPath) -and (Test-Path -LiteralPath $childBPath)) { break }
    Start-Sleep -Milliseconds 250
  }
  Assert ((Test-Path -LiteralPath $childAPath) -and (Test-Path -LiteralPath $childBPath)) 'Fixture startup failed'
  $childBId = [int](Get-Content -LiteralPath $childBPath -Raw)
  # A stale status points to an unrelated Node process using the same runtime.
  Set-Content -LiteralPath (Join-Path $data 'status.json') -Value ('{"pid":' + $unrelated.Id + '}') -Encoding ASCII
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -ne 0) 'Ambiguous stop did not block upgrade'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq $oldHash) 'Failed stop modified installation'
  Assert ($null -ne (Get-Process -Id $bridgeA.Id -ErrorAction SilentlyContinue)) 'Ambiguous stop killed Bridge A'
  Assert ($null -ne (Get-Process -Id $bridgeB.Id -ErrorAction SilentlyContinue)) 'Ambiguous stop killed Bridge B'
  & taskkill.exe /PID $bridgeA.Id /T /F
  Assert ($LASTEXITCODE -eq 0) 'Could not stop fixture A'
  $bridgeA.WaitForExit(5000) | Out-Null
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -eq 0) 'Upgrade failed'
  Assert ($null -eq (Get-Process -Id $bridgeB.Id -ErrorAction SilentlyContinue)) 'Bridge B still running'
  Assert ($null -eq (Get-Process -Id $childBId -ErrorAction SilentlyContinue)) 'Bridge child survived stop'
  Assert ($null -ne (Get-Process -Id $unrelated.Id -ErrorAction SilentlyContinue)) 'Unrelated Node process killed'
  Assert ((Hash (Join-Path $app 'src.mjs')) -eq (Hash $source)) 'Installed source hash mismatch'
  foreach ($file in $preserved.Keys) { Assert ((Hash $file) -eq $preserved[$file]) "Protected file changed: $file" }
  $backup = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-health-*')
  Assert ($backup.Count -eq 1) 'Expected exactly one successful-update backup'
  Assert ((Hash (Join-Path $backup[0].FullName 'src.mjs')) -eq $oldHash) 'Original code not backed up'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater
  Assert ($LASTEXITCODE -eq 0) 'Repeated upgrade failed'
  Assert (@(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-health-*').Count -eq 1) 'Repeated upgrade created another backup'
  foreach ($file in $preserved.Keys) { Assert ((Hash $file) -eq $preserved[$file]) "Repeated upgrade changed: $file" }
  Write-Host 'PASS Windows upgrade: corruption and ambiguous stop rejected; real process tree stopped, unrelated PID preserved; configuration, encrypted key sentinel, state, DLL sentinel and previous source preserved; idempotent.'
} finally {
  foreach ($fixture in $fixtureProcesses) {
    if (-not $fixture.HasExited) { & taskkill.exe /PID $fixture.Id /T /F 2>&1 | Out-Null }
  }
  $env:LOCALAPPDATA = $oldLocal
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
