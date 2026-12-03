<#
.SYNOPSIS
  Creates Flutter desktop plugin links as directory junctions, for Windows
  machines where Developer Mode (symlink permission) is not enabled.

.DESCRIPTION
  Flutter links every Windows/Linux plugin into
  <platform>\flutter\ephemeral\.plugin_symlinks. On Windows that needs
  symlink permission, otherwise `flutter pub get` / `flutter build windows`
  stop with "Building with plugins requires symlink support".

  The proper fix is Settings > System > For developers > Developer Mode.
  When that is not possible, junctions work the same for Flutter and need no
  privilege:

    flutter pub get                      # may fail with the symlink error
    .\tools\link-flutter-plugins.ps1     # create the missing junctions
    flutter pub get                      # now succeeds
    flutter build windows

  Existing links are kept; only missing ones are created.
#>
[CmdletBinding()]
param(
  [string]$ClientRoot = ''
)

$ErrorActionPreference = 'Stop'
# $PSScriptRoot is not available in param defaults on Windows PowerShell 5.1.
if (-not $ClientRoot) { $ClientRoot = Join-Path $PSScriptRoot '..\apps\client' }
$ClientRoot = (Resolve-Path -LiteralPath $ClientRoot).Path
$DependenciesFile = Join-Path $ClientRoot '.flutter-plugins-dependencies'
if (-not (Test-Path -LiteralPath $DependenciesFile)) {
  throw "$DependenciesFile is missing. Run 'flutter pub get' in $ClientRoot first."
}

$plugins = (Get-Content -LiteralPath $DependenciesFile -Raw | ConvertFrom-Json).plugins

foreach ($platform in @('windows', 'linux')) {
  $platformDir = Join-Path $ClientRoot $platform
  if (-not (Test-Path -LiteralPath $platformDir)) { continue }
  $linkRoot = Join-Path $platformDir 'flutter\ephemeral\.plugin_symlinks'
  New-Item -ItemType Directory -Force -Path $linkRoot | Out-Null
  foreach ($plugin in @($plugins.$platform)) {
    if ($null -eq $plugin) { continue }
    $link = Join-Path $linkRoot $plugin.name
    if (Test-Path -LiteralPath $link) { continue }
    $target = $plugin.path.TrimEnd('\', '/')
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
      throw "Plugin directory not found: $target"
    }
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    Write-Host "linked $platform/$($plugin.name)"
  }
}
Write-Host 'Plugin junctions are ready.' -ForegroundColor Green
