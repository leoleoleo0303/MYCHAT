<#
.SYNOPSIS
  Points Flutter, Dart, Pub, and Gradle at workspace-local directories on this drive.

.DESCRIPTION
  Dot-source this script in a PowerShell session before running flutter or dart:

    . .\tools\use-local-toolchain.ps1

  It only changes the current session. It never writes to the system PATH and never
  moves data to the system drive.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$FlutterRoot = Join-Path $WorkspaceRoot '.tools\flutter'
$FlutterBin = Join-Path $FlutterRoot 'bin'

if (-not (Test-Path -LiteralPath $FlutterBin -PathType Container)) {
  throw "Flutter SDK is missing at $FlutterRoot. Run tools\install-flutter.ps1 first."
}

# Keep every large cache on this drive instead of the system drive.
$env:PUB_CACHE = Join-Path $WorkspaceRoot '.cache\pub'
$env:GRADLE_USER_HOME = Join-Path $WorkspaceRoot '.cache\gradle'
$env:FLUTTER_ROOT = $FlutterRoot
$env:TMP = Join-Path $WorkspaceRoot '.cache\temp'
$env:TEMP = $env:TMP

foreach ($directory in @($env:PUB_CACHE, $env:GRADLE_USER_HOME, $env:TMP)) {
  if (-not (Test-Path -LiteralPath $directory)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
  }
}

# firebase_core's Windows plugin otherwise downloads a ~1 GB C++ SDK into every
# build directory. Reuse one extracted copy when it is present.
$FirebaseCppSdk = Join-Path $WorkspaceRoot '.cache\firebase\firebase_cpp_sdk_windows'
if (Test-Path -LiteralPath (Join-Path $FirebaseCppSdk 'include\firebase\version.h')) {
  $env:FIREBASE_CPP_SDK_DIR = $FirebaseCppSdk
}

# Put the workspace SDK ahead of anything already on PATH, without duplicating it.
$pathEntries = $env:Path -split ';' | Where-Object { $_ -and $_ -ne $FlutterBin }
$env:Path = (@($FlutterBin) + $pathEntries) -join ';'

# Flutter sends usage analytics by default; disable it for this session.
& (Join-Path $FlutterBin 'flutter.bat') --disable-analytics | Out-Null

Write-Host 'Workspace toolchain ready.' -ForegroundColor Green
Write-Host "  FLUTTER_ROOT      = $env:FLUTTER_ROOT"
Write-Host "  PUB_CACHE         = $env:PUB_CACHE"
Write-Host "  GRADLE_USER_HOME  = $env:GRADLE_USER_HOME"
Write-Host "  TEMP              = $env:TEMP"
if ($env:FIREBASE_CPP_SDK_DIR) {
  Write-Host "  FIREBASE_CPP_SDK  = $env:FIREBASE_CPP_SDK_DIR"
}
