<#
.SYNOPSIS
  Runs a workspace-local PostgreSQL for development without Docker or a reboot.

.DESCRIPTION
  Uses the portable binaries in .tools\pgsql and keeps all data in .data\pg
  on this drive. The server listens on localhost only and uses SCRAM password auth.

    powershell -File tools\local-postgres.ps1 init     # first time: create cluster, role, db, schema
    powershell -File tools\local-postgres.ps1 start
    powershell -File tools\local-postgres.ps1 stop
    powershell -File tools\local-postgres.ps1 status
    powershell -File tools\local-postgres.ps1 migrate  # apply new infrastructure\postgres\migrations\*.sql once each

  init writes generated credentials to .data\postgres-credentials.txt (gitignored)
  and prints the DATABASE_URL to use in apps\server\.env.
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)][ValidateSet('init', 'start', 'stop', 'status', 'migrate')][string]$Action = 'status',
  [int]$Port = 5433
)

$ErrorActionPreference = 'Stop'

$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Bin = Join-Path $WorkspaceRoot '.tools\pgsql\bin'
$DataRoot = Join-Path $WorkspaceRoot '.data'
$DataDir = Join-Path $DataRoot 'pg'
$LogFile = Join-Path $DataRoot 'postgres.log'
$Credentials = Join-Path $DataRoot 'postgres-credentials.txt'
$Schema = Join-Path $WorkspaceRoot 'infrastructure\postgres\init\001-schema.sql'
$MigrationsDir = Join-Path $WorkspaceRoot 'infrastructure\postgres\migrations'

if (-not (Test-Path -LiteralPath (Join-Path $Bin 'postgres.exe'))) {
  throw "Portable PostgreSQL is missing at $Bin."
}

function Invoke-Pg {
  param([string]$Exe, [string[]]$Arguments)
  # Route through cmd so native stderr never becomes a terminating error in PS 5.1.
  $quoted = ($Arguments | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
  $output = & cmd.exe /d /c "`"$(Join-Path $Bin $Exe)`" $quoted 2>&1"
  return [pscustomobject]@{ Code = $LASTEXITCODE; Output = ($output -join "`n") }
}

function New-Secret {
  $bytes = New-Object byte[] 24
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  # URL-safe so it can be embedded in DATABASE_URL without percent-encoding.
  return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Test-Running {
  (Invoke-Pg 'pg_ctl.exe' @('status', '-D', $DataDir)).Code -eq 0
}

function Start-Cluster {
  if (Test-Running) { Write-Host 'PostgreSQL is already running.'; return }
  # The postmaster inherits pg_ctl's handles. Capturing them would make this
  # script wait for the server to exit, so send them to nul and read the log.
  & cmd.exe /d /c "`"$(Join-Path $Bin 'pg_ctl.exe')`" start -D `"$DataDir`" -l `"$LogFile`" -w -t 60 >nul 2>&1"
  if ($LASTEXITCODE -ne 0) {
    $tail = if (Test-Path -LiteralPath $LogFile) { (Get-Content -LiteralPath $LogFile -Tail 20) -join "`n" } else { '' }
    throw "pg_ctl start failed with exit code $LASTEXITCODE.`n$tail"
  }
  Write-Host "PostgreSQL started on localhost:$Port" -ForegroundColor Green
}

switch ($Action) {
  'init' {
    if (Test-Path -LiteralPath (Join-Path $DataDir 'PG_VERSION')) {
      throw "A cluster already exists at $DataDir. Use start, or delete that directory to re-initialize."
    }
    New-Item -ItemType Directory -Path $DataRoot -Force | Out-Null

    $superPassword = New-Secret
    $appPassword = New-Secret
    $url = "postgresql://mywechat:$appPassword@localhost:$Port/mywechat"
    # Persist credentials before any step that can fail, so a partial init never
    # leaves a cluster nobody can log in to.
    [IO.File]::WriteAllLines($Credentials, @(
        '# Local development only. Do not reuse these credentials anywhere else.',
        'POSTGRES_SUPERUSER=postgres',
        "POSTGRES_SUPERUSER_PASSWORD=$superPassword",
        "DATABASE_URL=$url"
      ))
    $pwFile = Join-Path $DataRoot 'superuser.pw'
    [IO.File]::WriteAllText($pwFile, $superPassword)
    try {
      $result = Invoke-Pg 'initdb.exe' @(
        '-D', $DataDir, '-U', 'postgres', '--pwfile', $pwFile,
        '--auth=scram-sha-256', '--encoding=UTF8', '--locale=C'
      )
      if ($result.Code -ne 0) { throw "initdb failed:`n$($result.Output)" }
    }
    finally {
      Remove-Item -LiteralPath $pwFile -Force -ErrorAction SilentlyContinue
    }

    Add-Content -LiteralPath (Join-Path $DataDir 'postgresql.conf') -Encoding ascii -Value @(
      '',
      '# Workspace development settings',
      "listen_addresses = 'localhost'",
      "port = $Port"
    )

    Start-Cluster

    $env:PGPASSWORD = $superPassword
    try {
      $psqlBase = @('-h', 'localhost', '-p', "$Port", '-U', 'postgres', '-v', 'ON_ERROR_STOP=1')
      $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-d', 'postgres', '-c',
          "CREATE ROLE mywechat LOGIN PASSWORD '$appPassword';"))
      if ($result.Code -ne 0) { throw "create role failed:`n$($result.Output)" }
      $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-d', 'postgres', '-c',
          'CREATE DATABASE mywechat OWNER mywechat;'))
      if ($result.Code -ne 0) { throw "create database failed:`n$($result.Output)" }
    }
    finally {
      Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    }

    # Apply the production fresh-install schema as the application owner, so the
    # same SQL that compose.production.yaml uses is exercised locally.
    $env:PGPASSWORD = $appPassword
    try {
      $result = Invoke-Pg 'psql.exe' @('-h', 'localhost', '-p', "$Port", '-U', 'mywechat',
        '-d', 'mywechat', '-v', 'ON_ERROR_STOP=1', '-q', '-f', $Schema)
      if ($result.Code -ne 0) { throw "schema load failed:`n$($result.Output)" }
    }
    finally {
      Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host 'Cluster initialized and schema loaded.' -ForegroundColor Green
    Write-Host "Credentials saved to $Credentials"
  }
  'migrate' {
    if (-not (Test-Running)) { Start-Cluster }
    $urlLine = Get-Content -LiteralPath $Credentials | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1
    if (-not $urlLine -or $urlLine -notmatch '^DATABASE_URL=postgresql://([^:]+):([^@]+)@[^/]+/(.+)$') {
      throw "DATABASE_URL not found in $Credentials"
    }
    $user = $Matches[1]; $appPassword = $Matches[2]; $database = $Matches[3]
    $psqlBase = @('-h', 'localhost', '-p', "$Port", '-U', $user, '-d', $database, '-v', 'ON_ERROR_STOP=1', '-q')
    $env:PGPASSWORD = $appPassword
    try {
      $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-c',
          'CREATE TABLE IF NOT EXISTS schema_migrations (version varchar(64) PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now());'))
      if ($result.Code -ne 0) { throw "schema_migrations setup failed:`n$($result.Output)" }
      $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-t', '-A', '-c', 'SELECT version FROM schema_migrations;'))
      if ($result.Code -ne 0) { throw "reading schema_migrations failed:`n$($result.Output)" }
      $applied = @($result.Output -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
      $migrations = Get-ChildItem -LiteralPath $MigrationsDir -Filter '*.sql' | Sort-Object Name
      foreach ($file in $migrations) {
        $version = [IO.Path]::GetFileNameWithoutExtension($file.Name)
        if ($applied -contains $version) { Write-Host "skip    $version"; continue }
        # -1 wraps the whole file in one transaction: it applies fully or not at all.
        $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-1', '-f', $file.FullName))
        if ($result.Code -ne 0) { throw "migration $version failed (rolled back):`n$($result.Output)" }
        $result = Invoke-Pg 'psql.exe' ($psqlBase + @('-c', "INSERT INTO schema_migrations(version) VALUES ('$version') ON CONFLICT DO NOTHING;"))
        if ($result.Code -ne 0) { throw "recording migration $version failed:`n$($result.Output)" }
        Write-Host "applied $version" -ForegroundColor Green
      }
    }
    finally {
      Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    }
  }
  'start' { Start-Cluster }
  'stop' {
    if (-not (Test-Running)) { Write-Host 'PostgreSQL is not running.'; return }
    $result = Invoke-Pg 'pg_ctl.exe' @('stop', '-D', $DataDir, '-m', 'fast', '-w')
    if ($result.Code -ne 0) { throw "pg_ctl stop failed:`n$($result.Output)" }
    Write-Host 'PostgreSQL stopped.'
  }
  'status' {
    if (Test-Running) { Write-Host "PostgreSQL is running on localhost:$Port" -ForegroundColor Green }
    else { Write-Host 'PostgreSQL is not running.' }
  }
}
