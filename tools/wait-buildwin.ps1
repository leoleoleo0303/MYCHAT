$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$logPath = Join-Path $repoRoot '.cache\buildwin.log'

for ($attempt = 0; $attempt -lt 4; $attempt++) {
    if ($attempt -gt 0) {
        Start-Sleep -Seconds 5
    }

    if ((Test-Path -LiteralPath $logPath -PathType Leaf) -and
        (Select-String -LiteralPath $logPath -Pattern 'BUILD EXIT' -SimpleMatch -Quiet)) {
        Get-Content -LiteralPath $logPath -Tail 15 | ForEach-Object {
            $_.Substring(0, [Math]::Min($_.Length, 240))
        }
        return
    }
}

Write-Output 'BUILD PENDING'
