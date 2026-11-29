# Static checks for the app and the Windows installer: formatting, analyzer
# lints, dart_code_linter metrics and unused code. Deprecation notices are
# listed but do not fail the run; every other diagnostic does.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$failures = [System.Collections.Generic.List[string]]::new()

function Invoke-Step([string]$Name, [scriptblock]$Command) {
  Write-Host "`n== $Name" -ForegroundColor Cyan
  & $Command
  if ($LASTEXITCODE -ne 0) { $failures.Add($Name) }
}

function Test-Analyzer([string]$Package) {
  $lines = @(dart analyze --format=machine . 2>&1 | ForEach-Object { "$_" })
  $exit = $LASTEXITCODE
  $diagnostics = @($lines | Where-Object { $_ -match '^(INFO|WARNING|ERROR)\|' })
  $deprecations = @($diagnostics | Where-Object { $_.Split('|')[2] -eq 'DEPRECATED_MEMBER_USE' })
  $problems = @($diagnostics | Where-Object { $_.Split('|')[2] -ne 'DEPRECATED_MEMBER_USE' })

  foreach ($group in $deprecations | Group-Object { $_.Split('|', 8)[7] }) {
    Write-Host "deprecated x$($group.Count): $($group.Name)" -ForegroundColor DarkYellow
  }
  foreach ($line in $problems) {
    $fields = $line.Split('|', 8)
    $file = [System.IO.Path]::GetRelativePath($Package, $fields[3].Replace('\\', '\'))
    Write-Host "$($fields[0].ToLower()) $file`:$($fields[4]):$($fields[5]) $($fields[7]) [$($fields[2].ToLower())]"
  }
  if ($diagnostics.Count -eq 0 -and $exit -ne 0) { $lines | Write-Host }
  Write-Host "$($problems.Count) problems, $($deprecations.Count) deprecations"
  $global:LASTEXITCODE = if ($problems.Count -gt 0 -or ($diagnostics.Count -eq 0 -and $exit -ne 0)) { 1 } else { 0 }
}

foreach ($package in @($root, (Join-Path $root 'installer'))) {
  $name = Split-Path -Leaf $package
  Push-Location $package
  try {
    Invoke-Step "$name · pub get" { flutter pub get --enforce-lockfile | Out-Null }
    Invoke-Step "$name · format" { dart format --output=none --set-exit-if-changed lib }
    Invoke-Step "$name · analyze" { Test-Analyzer $package }
    Invoke-Step "$name · metrics" { dart run dart_code_linter:metrics analyze lib --set-exit-on-violation-level=warning --fatal-style --fatal-performance --fatal-warnings }
    Invoke-Step "$name · unused code" { dart run dart_code_linter:metrics check-unused-code lib --fatal-unused }
    Invoke-Step "$name · unused files" { dart run dart_code_linter:metrics check-unused-files lib --fatal-unused }
  } finally {
    Pop-Location
  }
}

if ($failures.Count -gt 0) {
  Write-Host "`nFailed: $($failures -join ', ')" -ForegroundColor Red
  exit 1
}
Write-Host "`nAll checks passed." -ForegroundColor Green
