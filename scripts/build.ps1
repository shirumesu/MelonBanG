param(
  [switch]$Development,
  # .env.service.json of the project when not given.
  [string]$ConfigurationFile
)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path $PSScriptRoot
$ConfigurationFile = if ($ConfigurationFile) {
  # Relative to the caller's folder, which the build leaves.
  $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigurationFile)
} else {
  Join-Path $projectDirectory '.env.service.json'
}
$flutterCommand = if ($env:FLUTTER_ROOT) { Join-Path $env:FLUTTER_ROOT 'bin/flutter.bat' } else { 'flutter' }
Push-Location $projectDirectory
try {
  $version = (Select-String -LiteralPath 'pubspec.yaml' -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value
  $buildArguments = @('build', 'windows', '--release', "--dart-define=MELONBANG_VERSION=$version")
  if (Test-Path -LiteralPath $ConfigurationFile) {
    try {
      $configuration = Get-Content -LiteralPath $ConfigurationFile -Raw | ConvertFrom-Json
    } catch {
      throw 'Service configuration must be a valid JSON object; use .env.service.example.json as the template.'
    }
    if (-not ($configuration -is [pscustomobject])) {
      throw 'Service configuration must be a JSON object.'
    }
    if (-not $Development) {
      foreach ($key in @('BANGUMI_CLIENT_ID', 'DANDANPLAY_APP_ID', 'DANDANPLAY_APP_SECRET')) {
        $value = $configuration.PSObject.Properties[$key].Value
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
          throw "Missing build setting $key. Fill $ConfigurationFile or use -Development for a build with optional services disabled."
        }
      }
    }
    $buildArguments += '--dart-define-from-file=' + $ConfigurationFile
  } elseif (-not $Development) {
    throw 'Copy .env.service.example.json to .env.service.json and fill the service registrations, or pass -ConfigurationFile. Use -Development to build without them.'
  }
  & $flutterCommand @buildArguments
  if ($LASTEXITCODE -ne 0) { throw 'Windows build failed.' }
  $releaseDirectory = Join-Path $projectDirectory 'build/windows/x64/runner/Release'
  # The app and its plugins link the MSVC runtime dynamically; ship it so a
  # system without the Visual C++ Redistributable can start the app.
  $visualStudio = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
  $redistribution = Get-ChildItem -LiteralPath "$visualStudio\VC\Redist\MSVC" -Directory |
    Where-Object Name -Match '^\d+(\.\d+)+$' | Sort-Object { [version]$_.Name } | Select-Object -Last 1
  $runtimeDirectory = Get-ChildItem -LiteralPath (Join-Path $redistribution.FullName 'x64') -Directory -Filter 'Microsoft.VC*.CRT' | Select-Object -First 1
  foreach ($runtime in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
    Copy-Item -LiteralPath (Join-Path $runtimeDirectory.FullName $runtime) -Destination $releaseDirectory
  }
  Copy-Item -LiteralPath (Join-Path $projectDirectory 'LICENSE') -Destination $releaseDirectory
  Copy-Item -LiteralPath (Join-Path $projectDirectory 'THIRD_PARTY.md') -Destination $releaseDirectory
  $licensesDirectory = Join-Path $releaseDirectory 'licenses'
  New-Item -ItemType Directory -Force $licensesDirectory | Out-Null
  # Each package's LICENSE, wherever pub resolved it (git, hosted or path).
  $packageConfigDirectory = [Uri]::new((Join-Path $projectDirectory '.dart_tool') + [IO.Path]::DirectorySeparatorChar)
  $packageConfig = Get-Content -LiteralPath (Join-Path $projectDirectory '.dart_tool/package_config.json') -Raw | ConvertFrom-Json
  foreach ($pluginName in @('media_kit_video', 'melon_libtorrent')) {
    $package = $packageConfig.packages | Where-Object name -EQ $pluginName
    $packageRoot = [Uri]::new($packageConfigDirectory, $package.rootUri).LocalPath
    Copy-Item -LiteralPath (Join-Path $packageRoot 'LICENSE') -Destination (Join-Path $licensesDirectory "$pluginName.txt")
  }
  Write-Output (Join-Path $releaseDirectory 'melonbang.exe')
} finally { Pop-Location }
