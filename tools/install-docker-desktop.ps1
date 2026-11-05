<#
.SYNOPSIS
  Installs Docker Desktop with its program files and WSL disks on this drive.

.DESCRIPTION
  Must run in an elevated PowerShell session. Two steps need administrator rights
  once per machine: enabling the WSL 2 platform, and an all-users Docker Desktop
  install. All-users mode is required because only it honours --installation-dir;
  per-user mode always installs under %LOCALAPPDATA% on the system drive.

  What still lands on the system drive and cannot be redirected:
    - WSL platform components and the Linux kernel (a few hundred MB)
    - Docker Desktop settings, credentials, and logs under %APPDATA%/%LOCALAPPDATA%

  The large data (container images, volumes, build cache) lives in the WSL disks
  created under -DataRoot on this drive.
#>
[CmdletBinding()]
param(
  [string]$InstallDir,
  [string]$DataRoot,
  [string]$Sha256,
  [switch]$KeepInstaller
)

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsPrincipal]::new(
  [Security.Principal.WindowsIdentity]::GetCurrent()
)
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'This script needs an elevated PowerShell session. Right-click PowerShell and choose "Run as administrator", then run it again.'
}

$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $InstallDir) { $InstallDir = Join-Path $WorkspaceRoot '.tools\docker' }
if (-not $DataRoot) { $DataRoot = Join-Path $WorkspaceRoot '.docker-data' }
$CacheRoot = Join-Path $WorkspaceRoot '.cache'
$Installer = Join-Path $CacheRoot 'DockerDesktopInstaller.exe'
$Url = 'https://desktop.docker.com/win/main/amd64/Docker%20Desktop%20Installer.exe'

foreach ($directory in @($CacheRoot, $InstallDir, $DataRoot)) {
  if (-not (Test-Path -LiteralPath $directory)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
  }
}

function Invoke-Native {
  # Windows PowerShell 5.1 turns native stderr into terminating errors when
  # $ErrorActionPreference is Stop. Run through cmd so only the exit code matters.
  param([Parameter(Mandatory = $true)][string]$CommandLine)
  & cmd.exe /d /c "$CommandLine >nul 2>&1"
  return $LASTEXITCODE
}

Write-Host '== Step 1: WSL 2 platform ==' -ForegroundColor Cyan
if ((Invoke-Native 'wsl.exe --status') -ne 0) {
  Write-Host 'WSL is not installed. Installing it without a Linux distribution (Docker provides its own)...'
  & cmd.exe /d /c 'wsl.exe --install --no-distribution'
  $installCode = $LASTEXITCODE
  if ($installCode -ne 0) {
    throw "wsl --install failed with exit code $installCode. Restart Windows and run this script again."
  }
  if ((Invoke-Native 'wsl.exe --status') -ne 0) {
    Write-Host ''
    Write-Host 'WSL was installed but Windows must restart before it can be used.' -ForegroundColor Yellow
    Write-Host 'Restart Windows, open an administrator PowerShell, and run this script again.' -ForegroundColor Yellow
    exit 3010
  }
}
[void](Invoke-Native 'wsl.exe --update')
Write-Host 'WSL 2 platform present.' -ForegroundColor Green

Write-Host ''
Write-Host '== Step 2: Download Docker Desktop ==' -ForegroundColor Cyan
Write-Host 'Downloading the official installer (resumable)...'
& curl.exe --fail --location --retry 5 --retry-delay 5 --continue-at - --output $Installer $Url
if ($LASTEXITCODE -ne 0) {
  throw "Installer download failed with exit code $LASTEXITCODE. Re-run this script to resume."
}

if ($Sha256) {
  $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Installer).Hash.ToLowerInvariant()
  if ($actual -ne $Sha256.ToLowerInvariant()) {
    throw "Installer checksum mismatch. Expected $Sha256 but measured $actual. Nothing was installed."
  }
  Write-Host 'Installer checksum verified.' -ForegroundColor Green
}
else {
  Write-Host 'No -Sha256 supplied, so the installer was not verified.' -ForegroundColor Yellow
  Write-Host 'Published checksums: https://docs.docker.com/desktop/release-notes/'
}

Write-Host ''
Write-Host '== Step 3: Install with workspace paths ==' -ForegroundColor Cyan
Write-Host "  program files : $InstallDir"
Write-Host "  WSL disks     : $DataRoot"
$arguments = @(
  'install'
  '--quiet'
  '--accept-license'
  '--backend=wsl-2'
  '--no-windows-containers'
  "--installation-dir=$InstallDir"
  "--wsl-default-data-root=$DataRoot"
)
$process = Start-Process -FilePath $Installer -ArgumentList $arguments -Wait -PassThru
if ($process.ExitCode -ne 0) {
  throw "Docker Desktop installer exited with code $($process.ExitCode)."
}

if (-not $KeepInstaller) {
  Remove-Item -LiteralPath $Installer -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host 'Docker Desktop installed.' -ForegroundColor Green
Write-Host 'Next steps:'
Write-Host '  1. Start Docker Desktop from the Start menu and accept the terms.'
Write-Host '  2. Wait until the whale icon reports Engine running.'
Write-Host '  3. Verify with: docker version'
Write-Host ''
Write-Host 'If Docker Desktop reports it needs a restart, restart Windows before using it.' -ForegroundColor Yellow
