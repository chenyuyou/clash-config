# 配置体检清单

沉淀自一次「DoH 自举死锁」故障（2026-10，macOS + Clash Verge + mihomo）。完整复盘见
[dns-deadlock.md](dns-deadlock.md)，生成顺序与字段归属见 [clash-verge-internals.md](clash-verge-internals.md)。

## 1. 引导 / 直连 / 节点域名三处解析器必须是纯 IP

```yaml
# ❌ 死锁写法
default-nameserver: ["https://223.5.5.5/dns-query"]
direct-nameserver: ["https://dns.alidns.com/dns-query"]   # 域名，自己还得先被解析
```

**症状**：国内站点全部 `dns resolve failed: couldn't find ip`，境外走代理正常。
**验证**：`./scripts/validate.sh <配置>` 的 DNS lint 会直接报错。
**修法**：三处都改为明文 IP（`119.29.29.29`、`114.114.114.114`）。

## 2. fake-ip 段不得占用真实公网地址空间

- `28.0.0.0/8` 是**已分配的公网段**，当 fake-ip 用会在真实访问 28.x 时产生难排查的冲突
- 用 `198.18.0.0/16`（RFC 2544 基准测试段），也是 mihomo 默认值

**验证**：`dig @127.0.0.1 -p 1053 任意域名` 返回 `198.18.x.x`。

## 3. `global-client-fingerprint` 已被内核移除

mihomo v1.19.32 起该键会导致内核启动报错，改为**逐节点** `client-fingerprint`。
订阅下发的节点若没有该字段，用扩展脚本注入（见 [../examples/clash-verge-global-script.js](../examples/clash-verge-global-script.js)）。
`proxy-providers` 用 `override.client-fingerprint`。

**验证**：`mihomo -t` 的 error 行数应为 0。

## 4. ipcidr 规则补 `no-resolve`

`IP-CIDR`/`RULE-SET`（ipcidr 类型）未加 `no-resolve` 时，匹配前会先做一次 DNS 查询，既慢又可能引入解析失败。

## 5. 无 IPv6 网络时关闭 IPv6

顶层 `ipv6` 属 **Clash Verge App 掌管字段**：写在 profile / Merge 里会被 `authoritative.enforce()` 还原。
正确位置是 GUI 设置页或 App 基座 `config.yaml`，改完**退出并重新打开 App**（重启内核无效）。

```bash
ifconfig en0 | grep "inet6.*global"   # 无输出 = 没有全局 IPv6
```

## 6. 两条容易忽略的规则

- **测速域名必须直连**，否则测到的是代理带宽
- **公共网络建议 `allow-lan: false` + `bind-address: 127.0.0.1`**，避免同网段设备借用代理
