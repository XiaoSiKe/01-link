// 零一畅联 · 仅作为当前订阅的扩展脚本。保存前先备份原脚本。
// 如只需要福大直连，请将 repairTLS 改为 false。
// 默认沿用订阅分流。仅在确实误走直连时填写自己已有的代理组名。
function apply01Link(config) {
  const repairTLS = true;
  // 选填。只在原有 fake-ip 黑名单上追加微信域名，不改变已有分流规则。
  const wechatRealIP = false;
  const group = "";
  // 选填。按顺序填现有自动组名、主节点名、备用节点名。只支持同一服务器的两个内联节点。
  const failover = [];
  if (!config || !Array.isArray(config.rules) || !config.rules.length) {
    throw new Error("01 Link 需要一份已有分流规则的完整订阅");
  }
  if (wechatRealIP) {
    const dns = config.dns;
    if (!dns || dns.enable === false || dns["enhanced-mode"] !== "fake-ip" ||
        ![undefined, "blacklist"].includes(dns["fake-ip-filter-mode"]) ||
        !Array.isArray(dns["fake-ip-filter"])) {
      throw new Error("01 Link 微信例外需要已配置的 fake-ip 黑名单，请保留现有 DNS 设置");
    }
    const filters = new Set(dns["fake-ip-filter"]);
    for (const suffix of ["+.weixin.qq.com", "+.wxqcloud.qq.com", "+.wx.qq.com", "+.weixin.com",
                          "+.wxapp.tc.qq.com", "+.mmbiz.qpic.cn", "+.wx.qpic.cn"]) {
      filters.add(suffix);
    }
    config = Object.assign({}, config, {
      dns: Object.assign({}, dns, {"fake-ip-filter": [...filters]})
    });
  }
  if (!Array.isArray(failover)) throw new Error("01 Link 接管参数应为列表");
  if (failover.length) {
    const [name, primary, backup] = failover;
    const groups = config["proxy-groups"] || [];
    const proxies = config.proxies || [];
    const matches = groups.filter(g => g.name === name);
    const auto = matches[0];
    const pair = [primary, backup].map(n => proxies.filter(p => p.name === n));
    if (failover.length !== 3 || new Set(failover).size !== 3 ||
        !failover.every(n => typeof n === "string" && n.trim()) ||
        matches.length !== 1 || !["url-test", "fallback"].includes(auto.type) ||
        !Array.isArray(auto.proxies) || auto.proxies.length !== 2 ||
        ![primary, backup].every(n => auto.proxies.includes(n)) ||
        auto.use || auto["include-all"] || auto["include-all-proxies"] ||
        auto["include-all-providers"] || auto.filter || auto["exclude-filter"] ||
        auto["exclude-type"] || !auto.url || !pair.every(nodes => nodes.length === 1) ||
        !pair[0][0].server || pair[0][0].server !== pair[1][0].server ||
        pair.some(nodes => nodes[0]["dialer-proxy"])) {
      throw new Error("01 Link 需要带探测地址的双节点自动组，两个节点须使用相同服务器地址");
    }
    const nextGroup = Object.assign({}, auto, {
      type: "fallback", proxies: [primary, backup], interval: 6, timeout: 4000, lazy: false
    });
    delete nextGroup.tolerance;
    config = Object.assign({}, config, {
      "proxy-groups": groups.map(g => g === auto ? nextGroup : g)
    });
  }
  const first = ["DOMAIN-SUFFIX,fzu.edu.cn,DIRECT"];
  if (group) {
    const groups = config["proxy-groups"] || [];
    if (/[,\r\n]/.test(group) || !groups.some(g => g.name === group)) {
      throw new Error("01 Link 找不到指定的代理组，请核对组名");
    }
    for (const host of ["chatgpt.com", "openai.com", "oaistatic.com",
                        "oaiusercontent.com", "oaistatsig.com", "chatgpt.livekit.cloud"]) {
      first.push("DOMAIN-SUFFIX," + host + "," + group);
    }
  }
  for (const rule of first) {
    const prefix = rule.split(",").slice(0, 2).join(",") + ",";
    if (config.rules.some(r => typeof r === "string" &&
        r.replace(/\s*,\s*/g, ",").startsWith(prefix) && r.replace(/\s*,\s*/g, ",") !== rule)) {
      throw new Error("01 Link 与现有同域名规则冲突，请先人工核对");
    }
  }
  const rules = first.concat(config.rules.filter(r => !first.includes(r)));
  if (!repairTLS) return Object.assign({}, config, { rules });

  // 不丢弃已有 HTTP、QUIC、端口或跳过列表。旧格式请先在本地手工合并。
  const old = config.sniffer || {};
  const sniff = old.sniff || {};
  const tls = sniff.TLS || {};
  if (typeof old !== "object" || Array.isArray(old) || old.sniffing ||
      old["port-whitelist"] || Array.isArray(sniff) ||
      typeof sniff !== "object" || Array.isArray(tls) || typeof tls !== "object") {
    throw new Error("01 Link 需要新版 sniffer.sniff.TLS 配置，详见兼容说明");
  }
  function merge(list, extra) {
    if (list == null) list = [];
    if (!Array.isArray(list)) throw new Error("01 Link 遇到了非列表配置，请手工合并");
    const result = list.slice();
    for (const item of extra) {
      if (!result.some(v => String(v) === String(item))) result.push(item);
    }
    return result;
  }
  const skip = [
    "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
    "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4",
    "::1/128", "fc00::/7", "fe80::/10", "ff00::/8", "geoip:cn"
  ];
  // 本地识别订阅内的 IPv4 节点，避免触碰它们的连接。不要输出配置。
  for (const p of config.proxies || []) {
    if (p && /^(\d{1,3}\.){3}\d{1,3}$/.test(p.server) &&
        p.server.split(".").every(part => Number(part) <= 255 && String(Number(part)) === part)) {
      skip.push(p.server + "/32");
    }
  }
  const next = Object.assign({}, old, {
    enable: true,
    "parse-pure-ip": true,
    "skip-dst-address": merge(old["skip-dst-address"], skip),
    "skip-domain": merge(old["skip-domain"], ["cloudflare-ech.com"]),
    sniff: Object.assign({}, sniff, {
      TLS: Object.assign({}, tls, {
        ports: merge(tls.ports, [443]),
        "override-destination": true
      })
    })
  });
  // 新建嗅探配置时只允许 TLS 改写目标。
  if (next["override-destination"] == null) next["override-destination"] = false;
  return Object.assign({}, config, { rules, sniffer: next });
}

function main(config) {
  return apply01Link(config);
}
