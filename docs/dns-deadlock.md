> 归档自旧仓库 mihomo-config（2026-10）。当前配置的 DNS 设计见 README 第 3 节；本文保留完整排查过程，供复盘方法论参考。

# 故障复盘：一个 DoH 写法如何让全国内站点集体打不开

> 本文是一次真实故障的完整记录（macOS + Clash Verge Rev 2.5.7 + mihomo v1.19.32 + 大陆家宽）。
> 目的是把「看起来像网络故障、实际是配置故障」的排查路径固化下来。

## 1. 现象

- 百度、QQ、淘宝、163、B站、知乎、DeepSeek 等国内站点**全部超时**（约 5 秒后失败）；
- Google、GitHub、YouTube 等**境外站点正常**；
- 浏览器报 `SSL_ERROR_SYSCALL` / `Empty reply from server`；
- `curl https://www.baidu.com`：`http=000  t=5.0s`。

## 2. 误导性线索（先排除）

| 观察 | 第一直觉 | 实际结论 |
|---|---|---|
| 所有域名都解析到 `28.0.0.x` | DNS 被劫持 | 这是 TUN 的 fake-ip，正常 |
| `直连` 出口对所有公网 IP 都超时 | 直连拨号坏了 | **误判**：我挑的测试 IP（`223.5.5.5:443`、`1.1.1.1`、`180.101.50.242:443`）本身就不通 |
| 只有代理节点 IP 可达 | 上游网络白名单 | **误判**：同上，测试样本不可达而已 |

**教训**：判定「某条路径坏了」之前，必须先用**已知可达**的目标做对照，且要用关掉隧道的实验来分离变量。

真正的对照组：

```bash
# 关闭 TUN（可逆），直接测物理链路
curl https://www.baidu.com     # → 200，0.083s  ← 网络完全正常
dig www.baidu.com @114.114.114.114  # → 180.101.49.44 / 180.101.51.73
```

## 3. 决定性证据

内核 debug 日志（原文）：

```text
[Sniffer] Sniff tcp [28.0.0.1:55614]->[180.101.51.73:443] success, replace domain []-->[www.baidu.com]
[TCP] dial 直连 (match RuleSet/cn_domain) 28.0.0.1:55614 --> www.baidu.com:443
      error: dns resolve failed: couldn't find ip
```

同时看到直连路径的解析器在反复失败：

```text
re-creating the http client due to requesting https://dns.alidns.com:443/dns-query:
  Get "https://dns.alidns.com:443/dns-query?...": context deadline exceeded
re-creating the http client due to requesting https://doh.pub:443/dns-query:
  Get "https://doh.pub:443/dns-query?...": dns resolve failed: couldn't find ip
```

而**同一时刻**「直连出口到已知可达 IP」是通的，说明拨号器没问题，问题只在解析：

```text
直连 → http://180.101.51.73   →  {"delay": 14}      ✅ 14ms
直连 → http://223.5.5.5       →  {"message":"Timeout"}  ❌ 该 DoH 端点被运营商屏蔽（关掉 TUN 也一样）
```

## 4. 根因：自举死锁

订阅模板的原始写法：

```yaml
dns:
  default-nameserver:
    - https://223.5.5.5/dns-query        # 引导 DNS 走了加密 DNS
  direct-nameserver:
    - https://dns.alidns.com/dns-query   # 这一条是「域名」
    - https://doh.pub/dns-query
```

依赖关系（每条都是死路）：

1. 要解析 `www.baidu.com` 的直连地址 → 用 `direct-nameserver`；
2. `direct-nameserver` 是 `dns.alidns.com`，**它本身是域名** → 必须先被解析；
3. 解析它要靠 `default-nameserver`；
4. `default-nameserver` 写的是 `https://223.5.5.5/dns-query` —— 加密 DNS，需要 **443 端口**；
5. 该网络屏蔽公网 DoH（443）→ 引导失败 → 回到第 1 步，永远失败。

官方文档对这两个字段的定位（wiki.metacubex.one/config/dns）：

- `default-nameserver`：「默认 DNS, 用于解析 DNS 服务器的域名，**必须为 IP**」；
- `direct-nameserver`：「用于 direct 出口域名解析的 DNS 服务器，如果不填则遵循 nameserver-policy、nameserver 和 fallback」。

即：`default-nameserver` 是**引导层**，它的存在意义就是「在不依赖任何 DNS 的前提下」把别的 DNS 服务器解析出来；
一旦把引导层本身也换成需要加密通道/域名的解析方式，就失去引导能力。

## 5. 为什么很多人用同一份订阅却没事

- 他们的网络**没有屏蔽公网 DoH**，第 4 步能成功，死锁不成立；
- 或者他们没开 TUN / 只用系统代理，**根本不经过 `direct-nameserver` 这条路径**；
- 或者开了 `fallback`，绕开了 `direct-nameserver`。

所以这是一个**「配置缺陷 × 网络环境」才引爆**的故障——单看配置不容易发现。

## 6. 修复

```yaml
dns:
  # 引导层：只能是纯 IP
  default-nameserver:      [223.5.5.5, 119.29.29.29, 114.114.114.114]
  # 主解析：国内明文 UDP
  nameserver:              [223.5.5.5, 119.29.29.29, 114.114.114.114]
  # 兜底：经代理查 DoH（#RULES 让查询自身也走规则）
  fallback:                ["https://8.8.8.8/dns-query#RULES", "https://1.1.1.1/dns-query#RULES"]
  fallback-filter:         {geoip: true, geoip-code: CN, ipcidr: [240.0.0.0/4, 0.0.0.0/32]}
  # 直连出口：明文 UDP
  direct-nameserver:       [223.5.5.5, 119.29.29.29, 114.114.114.114]
  # 节点域名：明文 UDP
  proxy-server-nameserver: [223.5.5.5, 119.29.29.29]
```

修复前后实测（TUN 全程开启，不重启、不断网）：

| 站点 | 修复前 | 修复后 |
|---|---|---|
| www.baidu.com | 超时 5.0s | **200 / 0.09s** |
| www.taobao.com | 超时 | 200 / 0.08s |
| www.bilibili.com | 超时 | 200 / 0.18s |
| www.163.com | 超时 | 200 / 0.11s |
| 连续 20 次百度 | 0/20 成功 | **20/20 成功** |
| 内核 `dns resolve failed` | 持续刷屏 | 0 次 |

## 7. 可复用的排查清单

1. **看日志而不是猜**：`/logs?level=debug`，找 `dial ... error:` 的具体原因；
2. **用已知可达目标做对照**：`curl -o /dev/null -w '%{http_code} %{time_total}'`；
3. **关掉隧道分离变量**：临时 `PATCH /configs {"tun":{"enable":false}}`，测完立刻恢复；
4. **确认「谁在覆盖谁」**：GUI 客户端的基座配置会覆盖 profile/merge，别改错地方；
5. **改完要验证持久性**：重启内核一次，确认是「源文件修好了」而不是「运行时热补丁」。
