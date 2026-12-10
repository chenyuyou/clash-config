// 全局扩展脚本 (Clash Verge → 设置 → 全局扩展脚本)
// 作用：把订阅自带的、已经过时或与 mihomo 现行规范不符的写法就地修好。
// 特点：能「删除」字段（Merge 只能覆盖），且订阅更新冲不掉。
//
// 处理项：
//   1. 删除已被 mihomo 移除的 global-client-fingerprint（v1.19.32 起内核启动会报 error）
//      —— 改为逐节点注入 client-fingerprint
//   2. 给 ipcidr 规则补 no-resolve，避免匹配前的多余 DNS 查询
//   3. 补 speedtest 直连规则（测速必须直连才测得准）
//   4. fake-ip 段避开真实公网地址空间（28.0.0.0/8 → 198.18.0.0/16）
//   5. 本机无 IPv6 时关闭 DNS 的 AAAA 返回，避免无意义等待
//
// 说明：本脚本不依赖任何节点信息，可安全分享。

function main(config, profileName) {
  var FP = "chrome";
  var TLS_TYPES = ["vless", "vmess", "trojan", "hysteria", "hysteria2", "tuic"];

  // ---- 1. 全局 TLS 指纹：内核已移除，改为逐节点注入 ----
  delete config["global-client-fingerprint"];
  delete config["client-fingerprint"];

  if (config.proxies && config.proxies.length) {
    for (var i = 0; i < config.proxies.length; i++) {
      var p = config.proxies[i];
      if (!p || !p.type) continue;
      if (TLS_TYPES.indexOf(String(p.type).toLowerCase()) >= 0 && !p["client-fingerprint"]) {
        p["client-fingerprint"] = FP;
      }
    }
  }
  if (config["proxy-providers"]) {
    var names = Object.keys(config["proxy-providers"]);
    for (var j = 0; j < names.length; j++) {
      var pp = config["proxy-providers"][names[j]];
      if (!pp) continue;
      if (!pp.override) pp.override = {};
      if (!pp.override["client-fingerprint"]) pp.override["client-fingerprint"] = FP;
    }
  }

  // ---- 2/3. 规则整形 ----
  var IP_SETS = ["private_ip", "cn_ip", "google_ip", "telegram_ip", "netflix_ip", "apple_ip"];
  if (config.rules && config.rules.length) {
    for (var k = 0; k < config.rules.length; k++) {
      var r = config.rules[k];
      if (typeof r !== "string") continue;
      if (/no-resolve/i.test(r)) continue;
      var parts = r.split(",");
      if (parts[0] === "RULE-SET" && IP_SETS.indexOf(parts[1]) >= 0) {
        config.rules[k] = "RULE-SET," + parts[1] + "," + parts[2] + ",no-resolve";
      } else if (parts[0] === "GEOIP") {
        config.rules[k] = r + ",no-resolve";
      }
    }
    // 测速域名必须直连
    if (config["rule-providers"] && config["rule-providers"]["speedtest_domain"]) {
      var hasSpeed = false;
      for (var m = 0; m < config.rules.length; m++) {
        if (typeof config.rules[m] === "string" && config.rules[m].indexOf("RULE-SET,speedtest_domain,") === 0) {
          hasSpeed = true;
          break;
        }
      }
      if (!hasSpeed) config.rules.unshift("RULE-SET,speedtest_domain,直连");
    }
  }

  // ---- 4/5. DNS 整形 ----
  if (config.dns) {
    if (config.dns["fake-ip-range"] === "28.0.0.1/8") {
      config.dns["fake-ip-range"] = "198.18.0.1/16";
    }
    config.dns.ipv6 = false; // 本机无 IPv6 时不必返回 AAAA
  }

  if (typeof console !== "undefined" && console && console.log) {
    console.log("[fix-script] applied for profile: " + profileName);
  }
  return config;
}
