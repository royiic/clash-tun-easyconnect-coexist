# Clash Verge Rev (Mihomo) TUN + EZ4Connect / zju-connect 共存方案

一套面向 Windows 用户的开源配置模板与自动化脚本，用于让 **Clash Verge Rev（Mihomo 内核）TUN 模式** 与 **校园/企业深信服 VPN（通过开源 `zju-connect` / `EZ4Connect` 替代官方 EasyConnect 客户端）** 稳定共存，并且写入 **全局扩展脚本（Global Extended Script）**，**切换或更新任何订阅都不会丢失配置**。

---

## 背景与原理

### 为什么官方 EasyConnect 会与 Clash TUN 冲突？
官方深信服 EasyConnect 会在 Windows 安装虚拟网卡与 NDIS/WFP 过滤驱动并接管全局路由/DNS，与 Clash 的 `Meta Tunnel`（Wintun）产生内核级驱动及路由冲突，常见现象为“开了 TUN 就连不上校园网，连了 VPN 就断外网”。

### 共存架构（参考 [zju-connect#57](https://github.com/Mythologyli/zju-connect/issues/57)）
用纯用户态、无虚拟网卡驱动的开源客户端 **[zju-connect](https://github.com/Mythologyli/zju-connect)** / **[EZ4Connect](https://github.com/chenx-dust/EZ4Connect)** 在本地暴露 SOCKS5 代理（如 `127.0.0.1:21080`），再通过 Clash 的三层协同配置实现共存：

```mermaid
flowchart LR
    App["浏览器 / 终端 / 桌面应用"] --> TUN["Clash Verge Rev (Mihomo TUN)"]
    TUN -- "内网域名 (*.example.edu.cn)" --> SOCKS["EZ4Connect / zju-connect<br/>SOCKS5 127.0.0.1:21080"]
    SOCKS -- "VPN 隧道连接 (网关 IP 已排除 TUN)" --> NIC["物理网卡 (WLAN / Ethernet)"]
    TUN -- "普通公网/代理流量" --> Proxy["Clash 代理节点 / DIRECT"]
    Proxy --> NIC
    NIC --> CampusVPN["校园 / 企业 VPN 网关"]
```

核心三件事缺一不可：
1. **TUN 路由排除（`config.yaml` → `tun.route-exclude-address`）**：将 VPN 网关真实 IP（`<VPN_IP>/32`）排除在 TUN 路由之外，避免 `zju-connect` 发往 VPN 网关的包被 TUN 劫持形成回环。
2. **Fake-IP DNS 绕过（`dns.fake-ip-filter`）**：将 VPN 网关域名加入 `fake-ip-filter`，确保解析到真实公网 IP 而非 `198.18.0.0/16`。
3. **全局扩展脚本分流（`profiles/Script.js`）**：以幂等、去重的方式注入本地 SOCKS5 节点、内网策略组及置顶分流规则（VPN 网关域名与 VPN 客户端进程直连，内网域名走本地 SOCKS5），切换或更新任何订阅都会自动生效且不会因重复节点名报错。

---

## 目录结构

```text
.
├── clash-verge/
│   └── Script.template.js           # Clash Verge Rev 全局扩展脚本模板（可直接手动粘贴）
├── config/
│   └── coexist.config.example.json  # 配置文件示例（复制为 coexist.config.json 后填写）
├── scripts/
│   ├── Install-ClashTunCoexist.ps1  # 一键安装脚本（自动解析真实 IP、备份、写入并重启）
│   ├── Diagnose-ClashTunCoexist.ps1 # 只读诊断脚本（检查 TUN、DNS、路由与端口状态）
│   └── Rollback-ClashTunCoexist.ps1 # 一键回滚脚本（从备份清单恢复原配置）
└── tests/
    └── test_script_template.mjs     # 全局扩展脚本单元测试（Node.js）
```

---

## 快速开始

### 前置条件
- Windows 10 / 11
- [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev)（已安装服务模式并开启 TUN）
- [EZ4Connect](https://github.com/chenx-dust/EZ4Connect) 或 [zju-connect](https://github.com/Mythologyli/zju-connect)（配置本地 SOCKS5 监听，例如 `127.0.0.1:21080`）

---

### 方式一：一键脚本配置（推荐）

#### 1. 创建本地配置文件
复制示例配置并填写真实的学校/公司 VPN 域名、内网域名后缀和本地 SOCKS5 端口（`coexist.config.json` 已在 `.gitignore` 中忽略，不会被提交）：

```powershell
Copy-Item .\config\coexist.config.example.json .\config\coexist.config.json
```

编辑 `.\config\coexist.config.json`：

```json
{
  "vpnDomain": "vpn.your-university.edu.cn",
  "vpnGatewayIps": [],
  "intranetDomains": [
    "your-university.edu.cn"
  ],
  "socksHost": "127.0.0.1",
  "socksPort": 21080,
  "proxyName": "Campus-VPN-SOCKS",
  "groupName": "Campus-Intranet",
  "directProcesses": [
    "zju-connect.exe",
    "EZ4Connect.exe"
  ],
  "clashVergeDataDir": ""
}
```

> `vpnGatewayIps` 留空时，安装脚本会自动解析 `vpnDomain` 的真实 IPv4；如果当前系统 DNS 返回的是 Clash Fake-IP（`198.18.x.x`），脚本会自动改用公共 DNS 查询真实网关 IP。

#### 2. 先预览（Dry-Run），确认无误后再写入

```powershell
# 预览将要修改的内容（不改动任何文件）
.\scripts\Install-ClashTunCoexist.ps1 -ConfigPath .\config\coexist.config.json -DryRun

# 正式写入（自动备份原 config.yaml 与 Script.js，并重启 Clash Verge）
# 如当前处于 Global 模式，可加上 -SwitchToRuleMode 一并切回 Rule 模式
.\scripts\Install-ClashTunCoexist.ps1 -ConfigPath .\config\coexist.config.json -SwitchToRuleMode
```

#### 3. 运行只读诊断验证

```powershell
.\scripts\Diagnose-ClashTunCoexist.ps1 -ConfigPath .\config\coexist.config.json
```

正常情况下应看到：
- `Clash Verge Core` / `TUN Adapter`：`PASS`
- `Proxy Mode`：`PASS (mode: rule)`
- `VPN DNS Resolution`：`PASS`（解析为真实 IP，而非 `198.18.x.x`）
- `Gateway Route (<IP>)`：`PASS`（直连物理网卡，不走 `Mihomo` TUN）

#### 4. 一键回滚

```powershell
.\scripts\Rollback-ClashTunCoexist.ps1
```

---

### 方式二：手动配置（不运行脚本）

1. **添加 TUN 网关排除**：
   打开 Clash Verge Rev → **设置** → **TUN 模式** → **排除路由地址（`route-exclude-address`）**，填入你的 VPN 网关真实 IP（如 `203.0.113.10/32`）。
2. **配置全局扩展脚本**：
   打开 Clash Verge Rev → **订阅** → 右上角 **全局扩展脚本（Global Extend Script）**，粘贴 [clash-verge/Script.template.js](clash-verge/Script.template.js) 并修改顶部的 `COEXIST_CONFIG` 字段保存即可。
3. **切换为规则模式**：
   确保 Clash Verge 处于 **规则（Rule）** 模式，并检查内网策略组（默认 `Campus-Intranet`）选中的是本地 SOCKS5 节点。

---

## 常见问题与排坑

- **配置好后内网依然打不开？**
  1. 检查 Clash Verge 是否停留在 **全局（Global）** 模式——全局模式下所有分流规则不会生效，必须切回 **规则（Rule）** 模式。
  2. 检查 `EZ4Connect` / `zju-connect` 是否已登录并在对应端口（如 `21080`）监听。
  3. 如果内网入口域名与主校域名后缀不同，请把所有内网域名后缀都加入 `intranetDomains`。
- **开启 TUN 后部分桌面应用 / Microsoft Store 应用连接异常？**
  检查是否**同时开启了 TUN 和系统代理**。部分桌面应用（尤其 Store 应用或 WebSocket 客户端）在“TUN + 系统代理双开 + Fake-IP”叠加下会出现路径冲突，建议优先尝试**仅开启 TUN、关闭系统代理**。
- **之前在单个订阅的扩展配置里写过同名节点/策略组会冲突吗？**
  不会。[Script.template.js](clash-verge/Script.template.js) 会按名称去重并原地更新节点、策略组、规则和 `fake-ip-filter`，避免 Mihomo 配置校验报重复定义错误。

---

## 本地测试

运行全局扩展脚本模板的自动化单元测试（需 Node.js 18+）：

```bash
node tests/test_script_template.mjs
```

---

## 致谢与参考

- [Mythologyli/zju-connect](https://github.com/Mythologyli/zju-connect) & [Issue #57](https://github.com/Mythologyli/zju-connect/issues/57)
- [chenx-dust/EZ4Connect](https://github.com/chenx-dust/EZ4Connect)
- [clash-verge-rev/clash-verge-rev](https://github.com/clash-verge-rev/clash-verge-rev)
- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)

## License

[MIT](LICENSE)
