<#
.SYNOPSIS
  Installs a pinned Flutter SDK into this workspace, not onto the system drive.

.DESCRIPTION
  Downloads the official Flutter Windows archive, verifies its published SHA-256,
  and extracts it to .tools\flutter. The download is resumable, so re-running the
  script after an interrupted transfer continues instead of starting over.
#>
[CmdletBinding()]
param(
  [string]$Version = '3.35.5',
  [string]$Sha256 = '5fc01fbaa8d2c5d981e8ddcbcdba286454b119544e071bfe66ef764335330ec4',
  [switch]$KeepArchive
)

$ErrorActionPreference = 'Stop'

$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$ToolsRoot = Join-Path $WorkspaceRoot '.tools'
$CacheRoot = Join-Path $WorkspaceRoot '.cache'
$FlutterRoot = Join-Path $ToolsRoot 'flutter'
$Archive = Join-Path $CacheRoot "flutter_windows_$Version-stable.zip"
$Url = "https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_$Version-stable.zip"

foreach ($directory in @($ToolsRoot, $CacheRoot)) {
  if (-not (Test-Path -LiteralPath $directory)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
  }
}

if (Test-Path -LiteralPath (Join-Path $FlutterRoot 'bin\flutter.bat')) {
  Write-Host "Flutter already present at $FlutterRoot" -ForegroundColor Yellow
  Write-Host 'Delete that directory first if you want a clean reinstall.'
  exit 0
}

Write-Host "Downloading Flutter $Version (resumable)..."
& curl.exe --fail --location --retry 5 --retry-delay 5 --continue-at - --output $Archive $Url
if ($LASTEXITCODE -ne 0) {
  throw "Download failed with exit code $LASTEXITCODE. Re-run this script to resume."
}

Write-Host 'Verifying published SHA-256...'
$actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Archive).Hash.ToLowerInvariant()
if ($actual -ne $Sha256.ToLowerInvariant()) {
  throw "Checksum mismatch. Expected $Sha256 but measured $actual. The archive was not extracted."
}
Write-Host 'Checksum verified.' -ForegroundColor Green

Write-Host "Extracting to $ToolsRoot ..."
Expand-Archive -LiteralPath $Archive -DestinationPath $ToolsRoot -Force
if (-not (Test-Path -LiteralPath (Join-Path $FlutterRoot 'bin\flutter.bat'))) {
  throw 'Extraction did not produce .tools\flutter\bin\flutter.bat.'
}

if (-not $KeepArchive) {
  Remove-Item -LiteralPath $Archive -Force
  Write-Host 'Removed the downloaded archive to reclaim space.'
}

Write-Host ''
Write-Host "Flutter $Version installed at $FlutterRoot" -ForegroundColor Green
Write-Host 'Activate it in a shell with:'
Write-Host '  . .\tools\use-local-toolchain.ps1'
