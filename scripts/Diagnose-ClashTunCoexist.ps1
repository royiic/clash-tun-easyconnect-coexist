<#
.SYNOPSIS
    Read-only diagnostic check for Clash Verge Rev (Mihomo) TUN + EZ4Connect / zju-connect coexistence.

.EXAMPLE
    .\scripts\Diagnose-ClashTunCoexist.ps1 -ConfigPath .\config\coexist.config.json

.EXAMPLE
    .\scripts\Diagnose-ClashTunCoexist.ps1 -VpnDomain vpn.example.edu.cn -SocksPort 21080
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$VpnDomain,
    [string[]]$VpnGatewayIps,
    [int]$SocksPort = 0,
    [string]$ProxyName,
    [string]$GroupName,
    [string]$ClashVergeDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "SilentlyContinue"

$cfg = [ordered]@{
    vpnDomain         = ""
    vpnGatewayIps     = @()
    socksHost         = "127.0.0.1"
    socksPort         = 21080
    proxyName         = "Campus-VPN-SOCKS"
    groupName         = "Campus-Intranet"
    clashVergeDataDir = ""
}

if ($ConfigPath -and (Test-Path $ConfigPath)) {
    $raw = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($raw.vpnDomain) { $cfg.vpnDomain = [string]$raw.vpnDomain }
    if ($raw.vpnGatewayIps) { $cfg.vpnGatewayIps = @($raw.vpnGatewayIps | ForEach-Object { [string]$_ }) }
    if ($raw.socksHost) { $cfg.socksHost = [string]$raw.socksHost }
    if ($raw.socksPort) { $cfg.socksPort = [int]$raw.socksPort }
    if ($raw.proxyName) { $cfg.proxyName = [string]$raw.proxyName }
    if ($raw.groupName) { $cfg.groupName = [string]$raw.groupName }
    if ($raw.clashVergeDataDir) { $cfg.clashVergeDataDir = [string]$raw.clashVergeDataDir }
}
if ($VpnDomain) { $cfg.vpnDomain = $VpnDomain }
if ($VpnGatewayIps -and $VpnGatewayIps.Count -gt 0) { $cfg.vpnGatewayIps = @($VpnGatewayIps) }
if ($SocksPort -gt 0) { $cfg.socksPort = $SocksPort }
if ($ProxyName) { $cfg.proxyName = $ProxyName }
if ($GroupName) { $cfg.groupName = $GroupName }
if ($ClashVergeDir) { $cfg.clashVergeDataDir = $ClashVergeDir }

$vergeDir = $cfg.clashVergeDataDir
if (-not $vergeDir) {
    foreach ($cand in @(
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev"),
        (Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev-dev")
    )) {
        if (Test-Path $cand) { $vergeDir = $cand; break }
    }
}

$results = [System.Collections.Generic.List[object]]::new()
function Add-Check {
    param([string]$Check, [string]$Status, [string]$Detail)
    $results.Add([PSCustomObject]@{
        Check  = $Check
        Status = $Status
        Detail = $Detail
    })
}

# 1. Processes & Service
$mihomo = Get-Process -Name "verge-mihomo" -ErrorAction SilentlyContinue
$vergeProc = Get-Process -Name "clash-verge" -ErrorAction SilentlyContinue
if ($mihomo -and $vergeProc) {
    Add-Check "Clash Verge Core" "PASS" "clash-verge & verge-mihomo running"
} else {
    Add-Check "Clash Verge Core" "FAIL" "clash-verge or verge-mihomo not running"
}

$svc = Get-Service -Name "clash_verge_service" -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq "Running") {
    Add-Check "Clash Verge Service" "PASS" "Running (required for TUN)"
} else {
    Add-Check "Clash Verge Service" "WARN" "clash_verge_service not running"
}

# 2. TUN Adapter
$tunAdapter = Get-NetAdapter | Where-Object {
    ($_.InterfaceDescription -match 'Meta Tunnel|Wintun' -or $_.Name -match '^Mihomo') -and $_.Status -eq 'Up'
} | Select-Object -First 1
if ($tunAdapter) {
    Add-Check "TUN Adapter" "PASS" "$($tunAdapter.Name) ($($tunAdapter.InterfaceDescription)) is Up"
} else {
    Add-Check "TUN Adapter" "WARN" "No active Mihomo/Wintun adapter detected"
}

# 3. config.yaml & verge.yaml
if ($vergeDir -and (Test-Path (Join-Path $vergeDir "config.yaml"))) {
    $cfgYaml = Get-Content (Join-Path $vergeDir "config.yaml") -Raw -Encoding UTF8
    if ($cfgYaml -match '(?m)^mode:\s*rule\s*$') {
        Add-Check "Proxy Mode" "PASS" "mode: rule"
    } elseif ($cfgYaml -match '(?m)^mode:\s*global\s*$') {
        Add-Check "Proxy Mode" "WARN" "mode: global (split-routing rules are bypassed in global mode; switch to rule)"
    } else {
        Add-Check "Proxy Mode" "INFO" "Non-standard mode detected in config.yaml"
    }

    if ($cfgYaml -match 'route-exclude-address:\s*\r?\n\s*-\s*\d+\.\d+\.\d+\.\d+') {
        Add-Check "TUN Route Exclude" "PASS" "route-exclude-address entries present in config.yaml"
    } else {
        Add-Check "TUN Route Exclude" "FAIL" "No IPv4 CIDR found under tun.route-exclude-address in config.yaml"
    }
} else {
    Add-Check "Clash Verge Dir" "FAIL" "Could not find config.yaml"
}

if ($vergeDir -and (Test-Path (Join-Path $vergeDir "verge.yaml"))) {
    $vergeYaml = Get-Content (Join-Path $vergeDir "verge.yaml") -Raw -Encoding UTF8
    $tunOn = $vergeYaml -match '(?m)^enable_tun_mode:\s*true\s*$'
    $sysProxyOn = $vergeYaml -match '(?m)^enable_system_proxy:\s*true\s*$'
    if ($tunOn -and $sysProxyOn) {
        Add-Check "Dual Proxy Check" "WARN" "Both TUN and System Proxy are enabled (may affect some Store/WebSocket apps)"
    } elseif ($tunOn) {
        Add-Check "Dual Proxy Check" "PASS" "TUN enabled, System Proxy disabled"
    } else {
        Add-Check "Dual Proxy Check" "INFO" "TUN mode disabled in verge.yaml"
    }
}

# 4. Generated clash-verge.yaml
$runtimeYamlPath = if ($vergeDir) { Join-Path $vergeDir "clash-verge.yaml" } else { "" }
if ($runtimeYamlPath -and (Test-Path $runtimeYamlPath)) {
    $runtimeText = Get-Content $runtimeYamlPath -Raw -Encoding UTF8
    $hasProxy = $runtimeText -match ("(?m)^-\s+name:\s*" + [regex]::Escape($cfg.proxyName) + "\s*$")
    $hasGroup = $runtimeText -match ("(?m)^-\s+name:\s*" + [regex]::Escape($cfg.groupName) + "\s*$")
    if ($hasProxy -and $hasGroup) {
        Add-Check "Runtime Proxy/Group" "PASS" "Found $($cfg.proxyName) and $($cfg.groupName) in clash-verge.yaml"
    } else {
        Add-Check "Runtime Proxy/Group" "WARN" "Missing $($cfg.proxyName) or $($cfg.groupName) in clash-verge.yaml (restart Clash Verge or verify proxyName/groupName)"
    }
}

# 5. Live DNS & Route check for VPN gateway
$ipsToCheck = @()
if ($cfg.vpnDomain) {
    $dnsAns = Resolve-DnsName -Name $cfg.vpnDomain -Type A -ErrorAction SilentlyContinue |
        Where-Object { $_.QueryType -eq 'A' -and $_.IPAddress } |
        Select-Object -ExpandProperty IPAddress -Unique
    if (-not $dnsAns) {
        Add-Check "VPN DNS Resolution" "FAIL" "Failed to resolve $($cfg.vpnDomain)"
    } elseif (@($dnsAns | Where-Object { $_ -match '^198\.(18|19)\.' }).Count -gt 0) {
        Add-Check "VPN DNS Resolution" "FAIL" "$($cfg.vpnDomain) resolved to Clash Fake-IP ($($dnsAns -join ', ')); check dns.fake-ip-filter"
    } else {
        Add-Check "VPN DNS Resolution" "PASS" "$($cfg.vpnDomain) -> $($dnsAns -join ', ') (real IP, not Fake-IP)"
        $ipsToCheck += $dnsAns
    }
}

foreach ($entry in $cfg.vpnGatewayIps) {
    $plainIp = ($entry -split '/')[0].Trim()
    if ($plainIp -and ($ipsToCheck -notcontains $plainIp)) {
        $ipsToCheck += $plainIp
    }
}

foreach ($ip in $ipsToCheck) {
    $route = Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -ne "" } |
        Select-Object -First 1
    if (-not $route) {
        Add-Check "Gateway Route ($ip)" "WARN" "No route returned by Find-NetRoute"
    } elseif ($route.InterfaceAlias -match 'Mihomo|Wintun|Meta') {
        Add-Check "Gateway Route ($ip)" "FAIL" "Traffic to $ip routes via TUN ($($route.InterfaceAlias))! Check tun.route-exclude-address"
    } else {
        Add-Check "Gateway Route ($ip)" "PASS" "Routes directly via $($route.InterfaceAlias) (NextHop: $($route.NextHop))"
    }
}

# 6. Local SOCKS5 listener (EZ4Connect / zju-connect)
$listener = Get-NetTCPConnection -LocalAddress $cfg.socksHost -LocalPort $cfg.socksPort -State Listen -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($listener) {
    Add-Check "VPN SOCKS5 Listener" "PASS" "$($cfg.socksHost):$($cfg.socksPort) listening (PID $($listener.OwningProcess))"
} else {
    Add-Check "VPN SOCKS5 Listener" "INFO" "$($cfg.socksHost):$($cfg.socksPort) not listening (start zju-connect / EZ4Connect when accessing intranet)"
}

Write-Host "`n=== Clash TUN + EZ4Connect/zju-connect Diagnostics ===" -ForegroundColor Cyan
$results | Format-Table -AutoSize

$failCount = @($results | Where-Object { $_.Status -eq "FAIL" }).Count
if ($failCount -gt 0) {
    exit 1
}
exit 0
