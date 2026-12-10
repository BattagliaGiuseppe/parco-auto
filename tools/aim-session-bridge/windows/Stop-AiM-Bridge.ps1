$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$installRoot = Join-Path $env:LOCALAPPDATA 'MotorsportManagement\AiMBridge'
$node = Join-Path $installRoot 'runtime\node.exe'
$src = Join-Path $installRoot 'app\src.mjs'
$config = Join-Path $installRoot 'data\config.json'
# Never trust a stale status PID or terminate other Node applications.
# The installed launcher's full executable and source/config arguments must match.
function Has-Argument([string]$line,[string]$value) {
  $escaped = [regex]::Escape($value)
  return [regex]::IsMatch($line, ('(?:^|\s)(?:"' + $escaped + '"|' + $escaped + ')(?=\s|$)'), [Text.RegularExpressions.RegexOptions]::IgnoreCase)
}
function Find-Bridge {
  $matchesFound = @()
  foreach ($proc in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='node.exe'")) {
    if (-not [string]::Equals([string]$proc.ExecutablePath,$node,[StringComparison]::OrdinalIgnoreCase)) { continue }
    if ([string]::IsNullOrWhiteSpace($proc.CommandLine)) { throw 'Impossibile verificare il processo Node del Bridge.' }
    if ((Has-Argument $proc.CommandLine $src) -and (Has-Argument $proc.CommandLine $config) -and (Has-Argument $proc.CommandLine '--config')) {
      $matchesFound += $proc
    }
  }
  return $matchesFound
}
try {
  $found = @(Find-Bridge)
  if ($found.Count -gt 1) { throw 'Piu processi Bridge identificati. Arresto automatico annullato.' }
  if ($found.Count -eq 0) { Write-Host 'AiM Bridge non risulta in esecuzione.'; exit 0 }
  $target = $found[0]
  $again = @(Find-Bridge)
  if ($again.Count -ne 1 -or $again[0].ProcessId -ne $target.ProcessId -or $again[0].CreationDate -ne $target.CreationDate) {
    throw 'Identita del processo cambiata. Arresto annullato.'
  }
  # Terminate the identified Bridge and its isolated parser/native descendants.
  & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID ([string]$target.ProcessId) /T /F
  $code = $LASTEXITCODE
  if ($code -ne 0) { throw 'Arresto albero processi non riuscito.' }
  for ($i=0; $i -lt 20; $i++) {
    if (@(Find-Bridge).Count -eq 0) { Write-Host "AiM Bridge arrestato (PID $($target.ProcessId))."; exit 0 }
    Start-Sleep -Milliseconds 250
  }
  throw 'Bridge ancora in esecuzione.'
} catch {
  Write-Error $_.Exception.Message -ErrorAction Continue
  exit 1
}
