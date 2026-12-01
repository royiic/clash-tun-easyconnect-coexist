import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const templatePath = path.resolve(__dirname, "..", "clash-verge", "Script.template.js");
const rawTemplate = fs.readFileSync(templatePath, "utf8");

function loadMain(overrideConfig) {
  const code = overrideConfig
    ? rawTemplate.replace(
        /\/\*__COEXIST_CONFIG_START__\*\/[\s\S]*?\/\*__COEXIST_CONFIG_END__\*\//,
        JSON.stringify(overrideConfig)
      )
    : rawTemplate;
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(code, ctx);
  assert.equal(typeof ctx.main, "function", "main() must be defined");
  return (config, profileName) =>
    JSON.parse(JSON.stringify(ctx.main(structuredClone(config), profileName)));
}

const sampleCfg = {
  vpnDomain: "vpn.example.edu.cn",
  vpnGatewayIps: ["203.0.113.10"],
  intranetDomains: ["example.edu.cn", "intranet.example.org"],
  socksHost: "127.0.0.1",
  socksPort: 21080,
  proxyName: "Campus-VPN-SOCKS",
  groupName: "Campus-Intranet",
  directProcesses: ["zju-connect.exe", "EZ4Connect.exe"],
};

const main = loadMain(sampleCfg);

// Test 1: Profile without dns or tun blocks (e.g., minimal subscription)
{
  const out = main(
    {
      proxies: [{ name: "Node-A", type: "vmess" }],
      "proxy-groups": [{ name: "Proxy", type: "select", proxies: ["Node-A"] }],
      rules: ["MATCH,Proxy"],
    },
    "MinimalSub"
  );

  assert.equal(out.proxies[0].name, "Campus-VPN-SOCKS");
  assert.equal(out.proxies[0].port, 21080);
  assert.equal(out.proxies[0]["remote-dns-resolve"], true);
  assert.equal(out["proxy-groups"][0].name, "Campus-Intranet");
  assert.deepEqual(out["proxy-groups"][0].proxies, ["Campus-VPN-SOCKS", "DIRECT"]);
  assert.deepEqual(out.rules.slice(0, 5), [
    "DOMAIN,vpn.example.edu.cn,DIRECT",
    "PROCESS-NAME,zju-connect.exe,DIRECT",
    "PROCESS-NAME,EZ4Connect.exe,DIRECT",
    "DOMAIN-SUFFIX,example.edu.cn,Campus-Intranet",
    "DOMAIN-SUFFIX,intranet.example.org,Campus-Intranet",
  ]);
  assert.equal(out.dns.enable, true);
  assert.ok(out.dns["fake-ip-filter"].includes("vpn.example.edu.cn"));
  assert.equal(out.tun, undefined, "Should not fabricate tun block if absent");
}

// Test 2: Profile that already contains duplicate proxy/group/rules + existing dns & tun blocks
{
  const input = {
    proxies: [
      { name: "Campus-VPN-SOCKS", type: "socks5", server: "127.0.0.1", port: 1080 },
      { name: "Node-B", type: "ss" },
    ],
    "proxy-groups": [
      { name: "Campus-Intranet", type: "select", proxies: ["DIRECT"] },
      { name: "Auto", type: "url-test", proxies: ["Node-B"] },
    ],
    rules: [
      "DOMAIN,vpn.example.edu.cn,DIRECT",
      "DOMAIN-SUFFIX,example.edu.cn,Campus-Intranet",
      "MATCH,Auto",
    ],
    dns: {
      enable: true,
      "enhanced-mode": "fake-ip",
      nameserver: ["223.5.5.5"],
      "fake-ip-filter": ["*.lan", "vpn.example.edu.cn"],
    },
    tun: {
      enable: true,
      "route-exclude-address": ["192.0.2.1/32"],
    },
  };

  const out = main(input, "ExistingSub");
  assert.equal(out.proxies.filter((p) => p.name === "Campus-VPN-SOCKS").length, 1);
  assert.equal(out.proxies[0].port, 21080, "Existing proxy should be updated in place");
  assert.equal(out["proxy-groups"].filter((g) => g.name === "Campus-Intranet").length, 1);
  assert.equal(out.rules.filter((r) => r === "DOMAIN,vpn.example.edu.cn,DIRECT").length, 1);
  assert.deepEqual(out.dns.nameserver, ["223.5.5.5"], "Existing DNS settings must be preserved");
  assert.equal(out.dns["fake-ip-filter"].filter((d) => d === "vpn.example.edu.cn").length, 1);
  assert.deepEqual(out.tun["route-exclude-address"], ["192.0.2.1/32", "203.0.113.10/32"]);

  // Idempotency check: calling main() twice produces identical result
  const out2 = main(out, "ExistingSub");
  assert.deepEqual(out2, out);
}

// Test 3: Default template without overrides loads cleanly
{
  const defaultMain = loadMain(null);
  const res = defaultMain({ proxies: [], "proxy-groups": [], rules: [] }, "DefaultTest");
  assert.equal(res.proxies[0].name, "Campus-VPN-SOCKS");
  assert.ok(res.dns["fake-ip-filter"].includes("vpn.example.edu.cn"));
}

console.log("All Script.template.js unit tests passed!");
