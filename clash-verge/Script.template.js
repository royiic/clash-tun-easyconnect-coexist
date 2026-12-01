// Clash Verge Rev Global Extended Script (全局扩展脚本)
// Clash TUN (Mihomo) + EZ4Connect / zju-connect Coexistence Template
//
// Usage:
//   1. Edit COEXIST_CONFIG below (or generate automatically with scripts/Install-ClashTunCoexist.ps1).
//   2. Paste into Clash Verge Rev -> Profiles (订阅) -> Global Extend Script (全局扩展脚本).
//   3. Ensure Clash Verge Rev is running in Rule (规则) mode and vpnGatewayIps are excluded
//      in config.yaml -> tun.route-exclude-address.
//
// This script is idempotent and deduplicated: switching or updating any subscription
// will preserve campus/intranet routing without duplicate proxy/group validation errors.

var COEXIST_CONFIG = /*__COEXIST_CONFIG_START__*/{
  vpnDomain: "vpn.example.edu.cn",
  vpnGatewayIps: [
    // Example: "203.0.113.10/32" (replace with your real VPN gateway IP/32)
  ],
  intranetDomains: [
    "example.edu.cn"
  ],
  socksHost: "127.0.0.1",
  socksPort: 21080,
  proxyName: "Campus-VPN-SOCKS",
  groupName: "Campus-Intranet",
  directProcesses: [
    "zju-connect.exe",
    "EZ4Connect.exe"
  ]
}/*__COEXIST_CONFIG_END__*/;

function normalizeCidr(entry) {
  if (typeof entry !== "string") {
    return "";
  }
  var trimmed = entry.trim();
  if (!trimmed) {
    return "";
  }
  if (trimmed.indexOf("/") === -1) {
    return trimmed + "/32";
  }
  return trimmed;
}

function main(config, profileName) {
  if (!config || typeof config !== "object") {
    return config;
  }

  var cfg = COEXIST_CONFIG;
  var proxyName = cfg.proxyName || "Campus-VPN-SOCKS";
  var groupName = cfg.groupName || "Campus-Intranet";
  var socksHost = cfg.socksHost || "127.0.0.1";
  var socksPort = Number(cfg.socksPort) || 21080;

  // 1. Upsert local SOCKS5 proxy provided by zju-connect / EZ4Connect
  var vpnProxy = {
    name: proxyName,
    type: "socks5",
    server: socksHost,
    port: socksPort,
    "remote-dns-resolve": true
  };
  var proxies = Array.isArray(config.proxies) ? config.proxies : [];
  var filteredProxies = [];
  for (var i = 0; i < proxies.length; i++) {
    if (proxies[i] && proxies[i].name !== proxyName) {
      filteredProxies.push(proxies[i]);
    }
  }
  config.proxies = [vpnProxy].concat(filteredProxies);

  // 2. Upsert intranet selector group (default to local VPN SOCKS5, fallback to DIRECT)
  var vpnGroup = {
    name: groupName,
    type: "select",
    proxies: [proxyName, "DIRECT"]
  };
  var groups = Array.isArray(config["proxy-groups"]) ? config["proxy-groups"] : [];
  var filteredGroups = [];
  for (var j = 0; j < groups.length; j++) {
    if (groups[j] && groups[j].name !== groupName) {
      filteredGroups.push(groups[j]);
    }
  }
  config["proxy-groups"] = [vpnGroup].concat(filteredGroups);

  // 3. Build and prepend deduplicated coexistence rules
  var coexistRules = [];
  if (cfg.vpnDomain && typeof cfg.vpnDomain === "string" && cfg.vpnDomain.trim()) {
    coexistRules.push("DOMAIN," + cfg.vpnDomain.trim() + ",DIRECT");
  }

  var processes = Array.isArray(cfg.directProcesses) ? cfg.directProcesses : [];
  for (var p = 0; p < processes.length; p++) {
    if (typeof processes[p] === "string" && processes[p].trim()) {
      var procRule = "PROCESS-NAME," + processes[p].trim() + ",DIRECT";
      if (coexistRules.indexOf(procRule) === -1) {
        coexistRules.push(procRule);
      }
    }
  }

  var domains = Array.isArray(cfg.intranetDomains) ? cfg.intranetDomains : [];
  for (var d = 0; d < domains.length; d++) {
    if (typeof domains[d] === "string" && domains[d].trim()) {
      var domRule = "DOMAIN-SUFFIX," + domains[d].trim() + "," + groupName;
      if (coexistRules.indexOf(domRule) === -1) {
        coexistRules.push(domRule);
      }
    }
  }

  var rules = Array.isArray(config.rules) ? config.rules : [];
  var filteredRules = [];
  for (var k = 0; k < rules.length; k++) {
    var ruleStr = typeof rules[k] === "string" ? rules[k].trim() : "";
    if (coexistRules.indexOf(ruleStr) === -1) {
      filteredRules.push(rules[k]);
    }
  }
  config.rules = coexistRules.concat(filteredRules);

  // 4. Ensure VPN gateway domain bypasses Fake-IP DNS resolution
  if (!config.dns || typeof config.dns !== "object") {
    config.dns = {
      enable: true,
      ipv6: true,
      "enhanced-mode": "fake-ip",
      "fake-ip-range": "198.18.0.1/16",
      "fake-ip-range6": "2001:2::0/64"
    };
  }
  var defaultFakeIpFilter = [
    "*.lan",
    "*.local",
    "*.localhost",
    "*.test",
    "localhost.ptlogin2.qq.com",
    "+.stun.*.*",
    "+.stun.*.*.*",
    "+.stun.*.*.*.*",
    "lens.l.google.com",
    "*.srv.nintendo.net",
    "+.stun.playstation.net",
    "xbox.*.*.microsoft.com",
    "*.*.xboxlive.com",
    "+.msftncsi.com",
    "+.msftconnecttest.com"
  ];
  var fakeIpFilter = Array.isArray(config.dns["fake-ip-filter"]) && config.dns["fake-ip-filter"].length > 0
    ? config.dns["fake-ip-filter"].slice()
    : defaultFakeIpFilter.slice();

  if (cfg.vpnDomain && typeof cfg.vpnDomain === "string" && cfg.vpnDomain.trim()) {
    var vpnHost = cfg.vpnDomain.trim();
    if (fakeIpFilter.indexOf(vpnHost) === -1) {
      fakeIpFilter.push(vpnHost);
    }
  }
  config.dns["fake-ip-filter"] = fakeIpFilter;

  // 5. Keep VPN gateway IPs excluded from TUN routes if a tun block exists in the profile
  if (config.tun && typeof config.tun === "object") {
    var exclude = Array.isArray(config.tun["route-exclude-address"])
      ? config.tun["route-exclude-address"].slice()
      : [];
    var gatewayIps = Array.isArray(cfg.vpnGatewayIps) ? cfg.vpnGatewayIps : [];
    for (var g = 0; g < gatewayIps.length; g++) {
      var cidr = normalizeCidr(gatewayIps[g]);
      if (cidr && exclude.indexOf(cidr) === -1) {
        exclude.push(cidr);
      }
    }
    config.tun["route-exclude-address"] = exclude;
  }

  return config;
}
