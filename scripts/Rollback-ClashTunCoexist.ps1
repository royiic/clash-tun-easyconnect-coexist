<#
.SYNOPSIS
    Restores Clash Verge Rev's config.yaml and profiles\Script.js from the latest backup manifest.

.EXAMPLE
    .\scripts\Rollback-ClashTunCoexist.ps1

.EXAMPLE
    .\scripts\Rollback-ClashTunCoexist.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [string]$ClashVergeDir,
    [switch]$NoRestart,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$vergeDir = $ClashVergeDir
if (-not $vergeDir) {
    foreach ($cand in @(
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev"),
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev-dev")
    )) {
        if (Test-Path $cand) { $vergeDir = $cand; break }
    }
}
if (-not $vergeDir -or -not (Test-Path $vergeDir)) {
    throw "Clash Verge Rev data directory not found. Pass -ClashVergeDir explicitly."
}

$manifestPath = Join-Path $vergeDir "coexist-backup-latest.json"
if (-not (Test-Path $manifestPath)) {
    throw "Backup manifest not found: $manifestPath"
}

$manifest = Get-Content -Path $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

Write-Host "=== Rollback Plan (Manifest $($manifest.timestamp)) ===" -ForegroundColor Cyan
Write-Host "Restore config.yaml : $($manifest.configYamlBak) -> $($manifest.configYaml)"
if ($manifest.scriptJsBak) {
    Write-Host "Restore Script.js   : $($manifest.scriptJsBak) -> $($manifest.scriptJs)"
}

if ($DryRun) {
    Write-Host "`n[DRY-RUN] No files were modified." -ForegroundColor Yellow
    exit 0
}

if (-not (Test-Path $manifest.configYamlBak)) {
    throw "Backup file missing: $($manifest.configYamlBak)"
}
Copy-Item -Path $manifest.configYamlBak -Destination $manifest.configYaml -Force

if ($manifest.scriptJsBak) {
    if (-not (Test-Path $manifest.scriptJsBak)) {
        throw "Backup file missing: $($manifest.scriptJsBak)"
    }
    Copy-Item -Path $manifest.scriptJsBak -Destination $manifest.scriptJs -Force
}

Write-Host "[OK] Restored Clash Verge Rev configuration from backup." -ForegroundColor Green

if (-not $NoRestart) {
    $clashExe = @(
        "C:\Program Files\Clash Verge\clash-verge.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\Clash Verge\clash-verge.exe")
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if ($clashExe) {
        Get-Process -Name "clash-verge" -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep -Seconds 2
        Start-Process -FilePath $clashExe
        Start-Sleep -Seconds 4
        Write-Host "[OK] Restarted Clash Verge Rev." -ForegroundColor Green
    }
}
