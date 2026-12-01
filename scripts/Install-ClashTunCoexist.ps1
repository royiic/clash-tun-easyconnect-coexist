<#
.SYNOPSIS
    Configures Clash Verge Rev (Mihomo) TUN mode to coexist with EZ4Connect / zju-connect.

.DESCRIPTION
    1. Resolves your VPN gateway domain to its real IPv4 address (automatically bypassing
       Clash Fake-IP 198.18.0.0/15 by querying public DNS when needed).
    2. Backs up Clash Verge Rev's config.yaml and profiles\Script.js with a rollback manifest.
    3. Adds the VPN gateway IP/32 to config.yaml -> tun.route-exclude-address.
    4. Installs a deduplicated, idempotent Global Extended Script (profiles\Script.js) so
       intranet split-routing survives subscription switches and updates.
    5. Optionally switches mode to rule (when -SwitchToRuleMode is passed) and restarts Clash Verge.

.EXAMPLE
    .\scripts\Install-ClashTunCoexist.ps1 -ConfigPath .\config\coexist.config.json

.EXAMPLE
    .\scripts\Install-ClashTunCoexist.ps1 -VpnDomain vpn.example.edu.cn -IntranetDomains example.edu.cn -DryRun
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$VpnDomain,
    [string[]]$VpnGatewayIps,
    [string[]]$IntranetDomains,
    [string]$SocksHost,
    [int]$SocksPort = 0,
    [string]$ProxyName,
    [string]$GroupName,
    [string[]]$DirectProcesses,
    [string]$ClashVergeDir,
    [switch]$SwitchToRuleMode,
    [switch]$NoRestart,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Test-IsFakeIp {
    param([string]$Ip)
    if ($Ip -match '^198\.(18|19)\.') { return $true }
    return $false
}

function Resolve-RealGatewayIps {
    param([string]$Domain)
    $ips = @()

    try {
        $sysRes = Resolve-DnsName -Name $Domain -Type A -ErrorAction Stop |
            Where-Object { $_.QueryType -eq 'A' -and $_.IPAddress } |
            Select-Object -ExpandProperty IPAddress -Unique
        $realSys = @($sysRes | Where-Object { -not (Test-IsFakeIp $_) })
        if ($realSys.Count -gt 0) {
            return $realSys
        }
        if (@($sysRes | Where-Object { Test-IsFakeIp $_ }).Count -gt 0) {
            Write-Host "[INFO] System DNS returned Clash Fake-IP for $Domain; querying public DNS for real gateway IP..." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "[WARN] System DNS lookup failed for $Domain, trying public DNS..." -ForegroundColor Yellow
    }

    foreach ($dnsServer in @("223.5.5.5", "119.29.29.29", "8.8.8.8")) {
        try {
            $pubRes = Resolve-DnsName -Name $Domain -Type A -Server $dnsServer -ErrorAction Stop |
                Where-Object { $_.QueryType -eq 'A' -and $_.IPAddress } |
                Select-Object -ExpandProperty IPAddress -Unique
            $realPub = @($pubRes | Where-Object { -not (Test-IsFakeIp $_) })
            if ($realPub.Count -gt 0) {
                $ips = $realPub
                break
            }
        } catch {
            continue
        }
    }
    return $ips
}

function Normalize-Cidr {
    param([string]$Entry)
    $trimmed = $Entry.Trim()
    if (-not $trimmed) { return "" }
    if ($trimmed -notmatch '/') { return "$trimmed/32" }
    return $trimmed
}

function Update-ConfigYamlTunExclude {
    param(
        [string]$YamlText,
        [string[]]$Cidrs,
        [switch]$SetRuleMode
    )

    $newline = if ($YamlText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = $YamlText -split "\r?\n"
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($l in $lines) { $list.Add($l) }

    if ($SetRuleMode) {
        for ($i = 0; $i -lt $list.Count; $i++) {
            if ($list[$i] -match '^\s*mode:\s*global\s*$') {
                $list[$i] = "mode: rule"
                break
            }
        }
    }

    $tunStart = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($list[$i] -match '^tun:\s*$') {
            $tunStart = $i
            break
        }
    }

    if ($tunStart -eq -1) {
        $list.Add("tun:")
        $list.Add("  route-exclude-address:")
        foreach ($c in $Cidrs) {
            $list.Add("  - $c")
        }
        return ($list -join $newline)
    }

    $tunEnd = $list.Count
    for ($i = $tunStart + 1; $i -lt $list.Count; $i++) {
        if ($list[$i] -match '^\S') {
            $tunEnd = $i
            break
        }
    }

    $excludeIdx = -1
    for ($i = $tunStart + 1; $i -lt $tunEnd; $i++) {
        if ($list[$i] -match '^(\s+)route-exclude-address:(.*)$') {
            $excludeIdx = $i
            break
        }
    }

    if ($excludeIdx -eq -1) {
        $insertAt = $tunEnd
        $list.Insert($insertAt, "  route-exclude-address:")
        $offset = 1
        foreach ($c in $Cidrs) {
            $list.Insert($insertAt + $offset, "  - $c")
            $offset++
        }
        return ($list -join $newline)
    }

    $indent = "  "
    if ($list[$excludeIdx] -match '^(\s+)route-exclude-address:') {
        $indent = $Matches[1]
    }

    $inlineVal = ""
    if ($list[$excludeIdx] -match 'route-exclude-address:\s*(.+)$') {
        $inlineVal = $Matches[1].Trim()
    }

    $existing = [System.Collections.Generic.List[string]]::new()
    $blockEnd = $excludeIdx + 1

    if ($inlineVal -eq "[]") {
        $list[$excludeIdx] = "${indent}route-exclude-address:"
    } elseif ($inlineVal -match '^\[(.+)\]$') {
        foreach ($item in ($Matches[1] -split ',')) {
            $clean = $item.Trim().Trim("'`"")
            if ($clean) { $existing.Add($clean) }
        }
        $list[$excludeIdx] = "${indent}route-exclude-address:"
    } else {
        while ($blockEnd -lt $tunEnd) {
            if ($list[$blockEnd] -match '^\s*-\s*(.+)$') {
                $clean = $Matches[1].Trim().Trim("'`"")
                if ($clean) { $existing.Add($clean) }
                $blockEnd++
            } elseif ($list[$blockEnd] -match '^\s*$') {
                $blockEnd++
            } else {
                break
            }
        }
    }

    $toAdd = @()
    foreach ($c in $Cidrs) {
        if ($existing -notcontains $c) {
            $toAdd += $c
        }
    }

    $insertPos = $blockEnd
    foreach ($c in $toAdd) {
        $list.Insert($insertPos, "${indent}- $c")
        $insertPos++
    }

    return ($list -join $newline)
}

# 1. Load defaults + optional config JSON + CLI overrides
$cfg = [ordered]@{
    vpnDomain         = ""
    vpnGatewayIps     = @()
    intranetDomains   = @()
    socksHost         = "127.0.0.1"
    socksPort         = 21080
    proxyName         = "Campus-VPN-SOCKS"
    groupName         = "Campus-Intranet"
    directProcesses   = @("zju-connect.exe", "EZ4Connect.exe")
    clashVergeDataDir = ""
}

if ($ConfigPath) {
    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found: $ConfigPath"
    }
    $rawJson = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($rawJson.vpnDomain) { $cfg.vpnDomain = [string]$rawJson.vpnDomain }
    if ($rawJson.vpnGatewayIps) { $cfg.vpnGatewayIps = @($rawJson.vpnGatewayIps | ForEach-Object { [string]$_ }) }
    if ($rawJson.intranetDomains) { $cfg.intranetDomains = @($rawJson.intranetDomains | ForEach-Object { [string]$_ }) }
    if ($rawJson.socksHost) { $cfg.socksHost = [string]$rawJson.socksHost }
    if ($rawJson.socksPort) { $cfg.socksPort = [int]$rawJson.socksPort }
    if ($rawJson.proxyName) { $cfg.proxyName = [string]$rawJson.proxyName }
    if ($rawJson.groupName) { $cfg.groupName = [string]$rawJson.groupName }
    if ($rawJson.directProcesses) { $cfg.directProcesses = @($rawJson.directProcesses | ForEach-Object { [string]$_ }) }
    if ($rawJson.clashVergeDataDir) { $cfg.clashVergeDataDir = [string]$rawJson.clashVergeDataDir }
}

if ($VpnDomain) { $cfg.vpnDomain = $VpnDomain }
if ($VpnGatewayIps -and $VpnGatewayIps.Count -gt 0) { $cfg.vpnGatewayIps = @($VpnGatewayIps) }
if ($IntranetDomains -and $IntranetDomains.Count -gt 0) { $cfg.intranetDomains = @($IntranetDomains) }
if ($SocksHost) { $cfg.socksHost = $SocksHost }
if ($SocksPort -gt 0) { $cfg.socksPort = $SocksPort }
if ($ProxyName) { $cfg.proxyName = $ProxyName }
if ($GroupName) { $cfg.groupName = $GroupName }
if ($DirectProcesses -and $DirectProcesses.Count -gt 0) { $cfg.directProcesses = @($DirectProcesses) }
if ($ClashVergeDir) { $cfg.clashVergeDataDir = $ClashVergeDir }

if (-not $cfg.vpnDomain -or $cfg.vpnDomain -eq "vpn.example.edu.cn") {
    throw "Please provide your real VPN gateway domain via -VpnDomain or a copy of config/coexist.config.example.json."
}
if ($cfg.intranetDomains.Count -eq 0) {
    throw "Please provide at least one intranet domain suffix via -IntranetDomains or config JSON."
}

# 2. Resolve VPN gateway IPs if not explicitly supplied
$resolvedCidrs = @()
if ($cfg.vpnGatewayIps.Count -eq 0) {
    $resolvedIps = @(Resolve-RealGatewayIps -Domain $cfg.vpnDomain)
    if ($resolvedIps.Count -eq 0) {
        throw "Could not resolve a real (non-Fake-IP) IPv4 address for '$($cfg.vpnDomain)'. Please pass -VpnGatewayIps explicitly."
    }
    foreach ($ip in $resolvedIps) {
        $resolvedCidrs += (Normalize-Cidr $ip)
    }
} else {
    foreach ($ip in $cfg.vpnGatewayIps) {
        $norm = Normalize-Cidr $ip
        if ($norm) { $resolvedCidrs += $norm }
    }
}
$resolvedCidrs = @($resolvedCidrs | Select-Object -Unique)
$cfg.vpnGatewayIps = $resolvedCidrs

# 3. Locate Clash Verge Rev data directory
$vergeDir = $cfg.clashVergeDataDir
if (-not $vergeDir) {
    $candidates = @(
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev"),
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev-dev")
    )
    foreach ($cand in $candidates) {
        if (Test-Path $cand) {
            $vergeDir = $cand
            break
        }
    }
}
if (-not $vergeDir -or -not (Test-Path $vergeDir)) {
    throw "Clash Verge Rev data directory not found. Pass -ClashVergeDir explicitly."
}

$configYamlPath = Join-Path $vergeDir "config.yaml"
$scriptJsPath = Join-Path $vergeDir "profiles\Script.js"
$repoRoot = Split-Path -Parent $PSScriptRoot
$templatePath = Join-Path $repoRoot "clash-verge\Script.template.js"

if (-not (Test-Path $configYamlPath)) { throw "Missing $configYamlPath" }
if (-not (Test-Path $templatePath)) { throw "Missing template: $templatePath" }

# 4. Prepare rendered config.yaml and Script.js
$origYaml = Get-Content -Path $configYamlPath -Raw -Encoding UTF8
$newYaml = Update-ConfigYamlTunExclude -YamlText $origYaml -Cidrs $resolvedCidrs -SetRuleMode:$SwitchToRuleMode

$jsConfigObj = [ordered]@{
    vpnDomain       = $cfg.vpnDomain
    vpnGatewayIps   = @($cfg.vpnGatewayIps)
    intranetDomains = @($cfg.intranetDomains)
    socksHost       = $cfg.socksHost
    socksPort       = [int]$cfg.socksPort
    proxyName       = $cfg.proxyName
    groupName       = $cfg.groupName
    directProcesses = @($cfg.directProcesses)
}
$jsConfigJson = $jsConfigObj | ConvertTo-Json -Depth 4
$templateContent = Get-Content -Path $templatePath -Raw -Encoding UTF8
$pattern = '(?s)/\*__COEXIST_CONFIG_START__\*/.*?/\*__COEXIST_CONFIG_END__\*/'
if ($templateContent -notmatch $pattern) {
    throw "Template marker not found in $templatePath"
}
$newScriptJs = [regex]::Replace(
    $templateContent,
    $pattern,
    "/*__COEXIST_CONFIG_START__*/$jsConfigJson/*__COEXIST_CONFIG_END__*/"
)

Write-Host "=== Clash TUN + EZ4Connect/zju-connect Coexistence Plan ===" -ForegroundColor Cyan
Write-Host "Clash Verge Dir : $vergeDir"
Write-Host "VPN Domain      : $($cfg.vpnDomain)"
Write-Host "Excluded CIDRs  : $($resolvedCidrs -join ', ')"
Write-Host "Intranet Suffix : $($cfg.intranetDomains -join ', ')"
Write-Host "SOCKS5 Endpoint : $($cfg.socksHost):$($cfg.socksPort)"
Write-Host "Proxy / Group   : $($cfg.proxyName) -> $($cfg.groupName)"
if ($SwitchToRuleMode) {
    Write-Host "Mode Change     : global -> rule"
}

if ($DryRun) {
    Write-Host "`n[DRY-RUN] No files were modified." -ForegroundColor Yellow
    exit 0
}

# 5. Back up existing files and save rollback manifest
$ts = Get-Date -Format "yyyyMMdd-HHmmss"
$configBak = "$configYamlPath.pre-tun-coexist-$ts.bak"
Copy-Item -Path $configYamlPath -Destination $configBak -Force

$scriptBak = ""
if (Test-Path $scriptJsPath) {
    $scriptBak = "$scriptJsPath.pre-tun-coexist-$ts.bak"
    Copy-Item -Path $scriptJsPath -Destination $scriptBak -Force
}

$manifestPath = Join-Path $vergeDir "coexist-backup-latest.json"
$manifest = [ordered]@{
    timestamp      = $ts
    clashVergeDir  = $vergeDir
    configYaml     = $configYamlPath
    configYamlBak  = $configBak
    scriptJs       = $scriptJsPath
    scriptJsBak    = $scriptBak
    vpnDomain      = $cfg.vpnDomain
    vpnGatewayIps  = @($cfg.vpnGatewayIps)
}
Write-Utf8NoBom -Path $manifestPath -Content ($manifest | ConvertTo-Json -Depth 4)

# 6. Write updated files
Write-Utf8NoBom -Path $configYamlPath -Content $newYaml
$profilesDir = Split-Path -Parent $scriptJsPath
if (-not (Test-Path $profilesDir)) {
    New-Item -ItemType Directory -Path $profilesDir -Force | Out-Null
}
Write-Utf8NoBom -Path $scriptJsPath -Content $newScriptJs

# 7. Optional JS syntax verification via Node if available
if (Get-Command node -ErrorAction SilentlyContinue) {
    & node -c $scriptJsPath
    if ($LASTEXITCODE -ne 0) {
        throw "Generated Script.js failed Node syntax check! Run Rollback-ClashTunCoexist.ps1."
    }
    Write-Host "[OK] Script.js syntax verified via Node." -ForegroundColor Green
}

Write-Host "[OK] Updated config.yaml and profiles\Script.js." -ForegroundColor Green
Write-Host "[OK] Backup manifest saved to $manifestPath" -ForegroundColor Green

# 8. Restart Clash Verge Rev unless -NoRestart is specified
if (-not $NoRestart) {
    $exeCandidates = @(
        "C:\Program Files\Clash Verge\clash-verge.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\Clash Verge\clash-verge.exe")
    )
    $clashExe = $exeCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($clashExe) {
        Write-Host "[INFO] Restarting Clash Verge Rev to reload global extended script..." -ForegroundColor Cyan
        Get-Process -Name "clash-verge" -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep -Seconds 2
        Start-Process -FilePath $clashExe
        Start-Sleep -Seconds 5
        Write-Host "[OK] Clash Verge Rev restarted. Run Diagnose-ClashTunCoexist.ps1 to verify." -ForegroundColor Green
    } else {
        Write-Host "[WARN] Could not locate clash-verge.exe automatically. Please restart Clash Verge Rev manually." -ForegroundColor Yellow
    }
}
