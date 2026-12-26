# Clash / mihomo 订阅配置

一套面向 **sublinkX** 的 Clash 配置，同时提供可直接当订阅使用的独立版本。
目标：三台设备（OpenWrt + OpenClash、macOS + Clash Verge、手机 + Clash Mi）共用同一份节点、分组、规则与 DNS 逻辑，只需维护一次。

[![validate](https://github.com/chenyuyou/clash-config/actions/workflows/validate.yml/badge.svg)](https://github.com/chenyuyou/clash-config/actions/workflows/validate.yml)

---

## 0. 快速选择

| 你要做什么 | 用哪个文件 |
|---|---|
| **在校园网**（要用学校 IP 登录数据库） | **`sublinkx-campus.yaml`** |
| **在校外 / 家里** | **`sublinkx-offcampus.yaml`** |
| **3x-ui 全局路由规则 HTTPS URL** | **`3x-ui-rules.yaml`**（只含分组/规则集/规则，适配 3x-ui 注入机制） |
| 直接导入客户端 / 自建托管 | `mihomo.yaml`（先填 `proxy-providers.SUB.url`，或多台 VPS 拆成多个 provider） |
| **多台 VPS、多条订阅需要聚合 + 协议转换** | 两段式：sublinkX 用 `sublinkx-nodes-only.yaml` 只生成节点，`mihomo.yaml` 负责分组（见 §5.4） |

> 两份 sublinkX 模板只有「学术期刊」分组的默认值不同：校园版直连，校外版走代理。其余完全一致。
> 学术域名清单在 `rules/academic.txt`，由 rule-provider 自动拉取，改列表即可，不用改模板。

## 1. 文件说明

| 文件 | 用途 | 节点来源 |
|---|---|---|
| `sublinkx-campus.yaml` | **sublinkX 模板 · 校园网**：学术期刊默认直连 | 由 sublinkX 覆盖写入 `proxies` |
| `sublinkx-offcampus.yaml` | **sublinkX 模板 · 校外**：学术期刊默认走代理 | 同上 |
| `3x-ui-rules.yaml` | **3x-ui 全局路由规则专用**：只含 `proxy-groups` / `rule-providers` / `rules` | 由 3x-ui 注入本机节点与 `PROXY` |
| `mihomo.yaml` | 独立订阅版（`proxy-providers` 拉取节点，可配多个 VPS 源） | `proxy-providers` |
| `rules/academic.txt` | 学术域名清单（100+ 条），由 rule-provider 拉取 | — |

两份文件的分组、规则、DNS 设计完全一致，差异只在节点注入方式。

---

## 2. 为什么不写设备级字段

订阅会同时喂给三个客户端，端口、TUN、控制器的默认值各不相同：

- OpenClash 默认也占 7890，写死 `mixed-port` 会撞端口
- TUN 由各客户端自己的开关管理，订阅里写 `tun` 会被覆盖甚至冲突
- `external-controller` / `secret` 是每台设备本地的，写进订阅会随链接分发给所有人

因此订阅里**只保留通用部分**：

```
proxy-providers / proxies
dns
sniffer
proxy-groups
rules
rule-providers
```

---

## 3. DNS 设计

### 3.1 模式

- `enhanced-mode: fake-ip`，`fake-ip-range: 198.18.0.0/16`
- 段必须避开真实公网地址空间：`28.0.0.0/8` 是已分配公网段，当 fake-ip 用会在真实访问 28.x 时产生难排查的冲突；`198.18.0.0/16` 属 RFC 2544 基准测试段，不会冲突
- 客户端拿到的 198.18.x 只是占位，真实解析发生在内核里，本地不缓存真实结果

### 3.2 fake-ip 例外

`fake-ip-filter` 里放了国内域名规则集与局域网域名，这些**不分配 fake-ip**，直接返回真实地址：

```
rule-set:cn_domain / private_domain / microsoftcn_domain / applecn_domain / steamcn_domain
*.lan  *.local  *.arpa  localhost.*  ntp.*  time.*
```

效果：国内域名拿到真实 IP，连接按 IP 规则直连；国外域名拿 fake-ip，按域名规则走代理。

### 3.3 上游解析器

```yaml
default-nameserver: [119.29.29.29, 114.114.114.114]      # 自举用，必须是纯 IP
direct-nameserver:  [119.29.29.29, 114.114.114.114]
proxy-server-nameserver: [119.29.29.29, 114.114.114.114]
nameserver:
  - "https://8.8.8.8/dns-query#默认代理"                  # 国外：DoH 经代理
nameserver-policy:
  "rule-set:cn_domain,...":                               # 国内：明文优先，DoH 兜底
    - 119.29.29.29
    - 114.114.114.114
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query
  "rule-set:fakeipfilter_!cn":
    - "https://8.8.8.8/dns-query#默认代理&disable-qtype-65=true"
```

**关键点：`nameserver-policy` 的优先级高于 `direct-nameserver`。**
早期在 `direct-nameserver` 里改国内 DNS 却不生效，就是因为 policy 仍然指向 DoH。

### 3.4 为什么国内用明文而不是 DoH

实测部分网络对公网 DoH（443）做了阻断：TCP 能连上，TLS/HTTP 无返回；`223.5.5.5` 的 UDP 53 也不通，只有 `119.29.29.29` / `114.114.114.114` 可用。

所以国内解析采用**明文优先 + DoH 兜底**：

- 在家用宽带（DoH 被阻断）：明文立即响应
- 在手机流量或其他网络（DoH 可用）：明文和 DoH 都能用

---

## 4. 分流规则设计

### 4.1 顺序原则：域名优先，IP 兜底

```
AND,(cn!_domain),(DST-PORT,443),(NETWORK,UDP) → REJECT   # 封海外 QUIC
private_ip / private_domain → DIRECT
ai / youtube / google / github / onedrive / microsoft / apple / telegram / tiktok / netflix / wallet / steam → 对应分组
cn!_domain → 默认代理
google_ip / apple_ip / telegram_ip / netflix_ip → 对应分组
cn_ip → DIRECT
IP-CIDR6 fc00::/7 → DIRECT
IP-CIDR6 ::/0 → REJECT
MATCH → 漏网之鱼
```

- 带域名的连接在域名阶段就完成分流，IP 规则只服务**没有域名的纯 IP 连接**
- Telegram / Netflix 等都有自己的域名规则，排在 `cn!_domain` 之前，不会被截胡
- 把 `cn!_domain` 挪到 IP 规则之后没有收益，反而会让 IP 规则对域名连接多做一次解析

### 4.2 为什么封海外 QUIC

`UDP 443` 的 HTTP/3 部分节点不支持转发，容易出现"网络时好时坏"。在规则最前面直接 REJECT，强制浏览器回退 TCP，行为稳定。国内站点的 QUIC 不受影响。

### 4.3 直连目标统一用 `DIRECT`

### 4.4 学术期刊（两套场景）

期刊站点需要校园网 IP 授权登录，因此单独设一个分组，域名清单独立维护：

```yaml
rule-providers:
  academic:
    type: http
    behavior: classical      # 用 classical + DOMAIN-SUFFIX，domain 行为是精确匹配
    format: text
    url: "https://raw.githubusercontent.com/chenyuyou/clash-config/main/rules/academic.txt"
    path: ./rules/academic.txt
    interval: 1800         # 拉取失败半小时内自愈，不用等一天
    proxy: 默认代理        # raw.githubusercontent 被墙，必须经代理拉取

rules:
  - DOMAIN-SUFFIX,scholar.google.com,默认代理   # Google Scholar 必须走代理
  - RULE-SET,academic,学术期刊
```

清单覆盖 WoS / Clarivate、ScienceDirect / Elsevier / Scopus、Springer / Nature、Wiley、T&F、SAGE、OUP、Cambridge、IEEE / ACM、JSTOR / ProQuest / EBSCO、PubMed / NIH、arXiv / bioRxiv、ResearchGate / SSRN、CNKI / 万方 / 维普 等。

两份模板的区别只在分组默认值：

| 文件 | 场景 | 「学术期刊」组默认 |
|---|---|---|
| `sublinkx-campus.yaml` | 校园网 | `DIRECT`（用学校 IP 登录） |
| `sublinkx-offcampus.yaml` | 校外 | `默认代理` |

两种模式都可以在面板里随时切换该组出口，不需要改配置。

**维护方式**：直接编辑 `rules/academic.txt` 并 push，客户端每 30 分钟自动更新；只有改模板本身才需要重新粘贴到 sublinkX。

> 首次应用配置时，若规则集仍是 0 条（学术站走代理），说明那次拉取失败了，最迟 30 分钟后会自动重试成功；也可以重新更新一次订阅立即触发。

## 5. 分组设计

### 5.1 只有美国出口

实际节点全部从同一美国机房出口（拿到的 IP 属同一 AS）。节点名里的「港/日/台/澳」是机场的标签，不代表真实落地，因此：

- 只保留美国相关分组，删除港/日/台/新等空组
- US 过滤正则里额外包含「澳」，否则这些节点进不了美国组

### 5.2 直连选项

按需保留 `直连`，不做全局开关：

| 组 | 默认策略 | 直连 | 说明 |
|---|---|---|---|
| Apple | **`DIRECT`** | ✅ 默认 | iCloud / App Store 等国内可达；Apple Intelligence 单独走 `AI` |
| Microsoft / OneDrive | **`DIRECT`** | ✅ 默认 | 国内直连更省流量；Copilot 等 AI 规则已排在前面不受影响，需要时可手动切回代理 |
| 学术期刊 | **`DIRECT`** | ✅ 默认 | 识别校园网 IP 登录数据库（`scholar.google.com` 已强制走 `Google`）；校外手动切回代理 |
| Steam | `美国自动` / `⚡ 自动优选` | ✅ 可选 | `steam@cn` 下载本就直连，商店/社区默认走代理，避免打不开 |
| 默认代理 / 漏网之鱼 | `美国自动` / `⚡ 自动优选` | ✅ 可选 | 兜底逃生口 |
| AI / 银行服务 / 证券券商 / 支付金融 / 虚拟货币 | `美国故转`（`mihomo.yaml`） / `PROXY`（`3x-ui-rules.yaml`） | ❌ | 敏感账号避免因延迟抖动乱跳 IP |
| YouTube / Google / GitHub / Telegram / TikTok / NETFLIX | `美国自动` / `⚡ 自动优选` | ❌ | 直连必然失败，避免误点 |

原则：直连只在**默认或手动选中**时生效。`fallback`（故障转移）组节点全挂仍然是失败，不会自动落到直连，因此不存在静默泄露真实 IP 的问题。

### 5.2.1 自动 vs 手动策略

- **`select`（手动）**：选定某个具体节点或 `DIRECT` 后**不会自动跳到其他 VPS**（节点挂了也不会自己换）；只有当你选中的选项本身是 `美国自动` / `美国故转` 这类子组时，才会跟着子组变化。
- **`fallback`（故转 / 故障转移）**：固定优先用列表里第一个健康节点，只有它健康检查失败才切到下一个，平时不乱跳 IP，适合 AI、银行、券商、支付、虚拟货币。
- **`url-test`（自动优选）**：按延迟挑选最快健康节点（`interval: 300`、`tolerance: 50`、`lazy: true`），适合日常海外应用与流媒体。

### 5.3 两种节点注入方式

**独立版（`mihomo.yaml`）**

```yaml
proxy-groups:
  - {name: 美国故转, type: fallback, include-all: true, filter: "..."}
```

**sublinkX 版（`sublinkx-campus.yaml` / `sublinkx-offcampus.yaml`）**

sublinkX 的处理逻辑（源码 `node/clash.go` 的 `DecodeClash`）：

1. 把模板 YAML 解析成 map
2. `config["proxies"] = 解析出的节点列表`（覆盖模板里的值）
3. 把所有节点名**追加**到每个非 relay 组的 `proxies` 列表末尾

因此 sublinkX 版：

- 节点段写 `proxies: ~`
- 各组不需要 `include-all` / `filter`，节点由程序追加

---

### 5.4 两段式：sublinkX 只做节点源（多订阅聚合推荐）

多台 VPS 各自一条订阅、又需要协议转换时，sublinkX 仍然值得用；但**不要让它生成分组**。
`sublinkX` 的 `DecodeClash` 会把节点名追加到模板里每一个非 relay 组的 `proxies` 末尾，
结果服务组（AI、YouTube……）里直接出现原始节点，策略层形同虚设。

改成两段式：

```
多条 VPS 订阅 ──sublinkX（聚合 + 协议转换）──> 仅节点订阅 URL
                                                    │
mihomo.yaml（分组逻辑）──proxy-providers 拉取──────┘
```

1. 在 sublinkX 里新建模板，内容就是本仓库的 [`sublinkx-nodes-only.yaml`](sublinkx-nodes-only.yaml)：
   ```yaml
   proxies: []
   proxy-groups: []   # 必须存在，否则 sublinkX 的类型断言会 panic
   ```
2. 生成订阅后验证输出只有节点：
   ```bash
   curl -s "<仅节点订阅地址>" | head -20   # 应只有 proxies:，没有 proxy-groups
   ```
3. 把地址填进 `mihomo.yaml` 的 `proxy-providers.SUB.url`
4. 分组仍由本仓库维护：服务组只含策略层，原始节点只出现在 `美国手动 / 美国自动 / 美国故转 / 全部手动 / 全部自动` 里

已验证：mihomo 接受带 `proxy-groups: []` 的 provider 文件（`mihomo -t` 通过）。

## 6. IPv6 策略

### 6.1 配置层

```yaml
ipv6: false          # 顶层：不做 v6 出站
dns.ipv6: false      # DNS：不返回 AAAA，应用不会主动尝试 v6
```

规则层保留兜底：

```yaml
- IP-CIDR6,fc00::/7,DIRECT,no-resolve
- IP-CIDR6,::/0,REJECT,no-resolve
```

### 6.2 客户端能力差异

- **Clash Verge**：`tun.inet6-address` 不会传给内核（已实测：日志里 IPv6 地址列表为空），因此**无法接管 v6**。`ipv6` 开关由应用设置控制，Merge 里写无效。
- **OpenClash / Clash Mi**：直接读配置，`inet6-address` 可生效。
- 在没有 v6 接管能力的客户端上，v6 流量会从物理网卡直出。**最稳妥的做法是在路由器关闭 IPv6**。

---

## 7. 防泄露设计

### 7.1 已覆盖

| 机制 | 作用 |
|---|---|
| TUN + 全量 IPv4 路由 | 所有公网 IPv4 进内核判断，不依赖应用是否读系统代理 |
| `dns-hijack: any:53` | 53 端口查询全部交给内核，包括不读系统代理的 CLI |
| fake-ip | 本地不缓存真实解析结果 |
| 国外 DNS 走代理 DoH | 本地 DNS 看不到海外域名查询 |
| 封海外 QUIC | 避免 UDP 443 绕过 TCP 代理 |
| 无 AAAA / 无全局 v6 | 消除 IPv6 旁路 |

### 7.2 已知残留风险（配置无法消除）

1. **共用机房 IP**：所有节点同一出口，容易被风控识别为代理。这不是"泄露"，是"被识别"，只能通过独享/住宅 IP 改善。
2. **WebRTC STUN**：浏览器发起 STUN 时，如果目标 IP 命中 `cn_ip → DIRECT`，会从物理网卡直出，对端看到真实 IP。需要在浏览器关闭非代理 UDP（Chrome 策略 `WebRtcIPHandlingPolicy=disable_non_proxied_udp` 或扩展）。
3. **应用自带 DoH / HTTPDNS**：不做 53 查询，绕过 DNS 策略。连接仍会进 TUN 按 IP 规则走，但不享受域名分流。
4. **账号层面的地区判定**：某些 Google 服务按账号国家判定，与出口 IP 无关。

---

## 8. 各客户端设置

| 客户端 | 必须确认的开关 |
|---|---|
| Clash Verge | 设置 → Clash 设置 → **DNS 覆写：关闭**；TUN 打开；**IPv6：关闭**（应用设置里，Merge 无效） |
| OpenClash | 全局设置 → **自定义 DNS：使用配置**；透明代理/TUN 按需 |
| Clash Mi | 直接导入订阅即可 |

---

## 9. 部署

### 9.1 sublinkX（主用方式）

1. sublinkX 后台 → 模板管理 → 新建/编辑 Clash 模板
2. 按场景粘贴 `sublinkx-campus.yaml` 或 `sublinkx-offcampus.yaml` 全文，保存
3. 订阅设置里选择该模板，输出格式 **Clash**
4. 把生成的订阅链接分别导入三台设备

> sublinkX 的模板存在容器 `/app/template`，README 提示"需要备份的就是 db 和 template"，改完记得备份该目录。

### 9.2 独立订阅方式

1. 把 `mihomo.yaml` 中 `proxy-providers.SUB.url` 换成真实机场订阅地址
2. 放到自建订阅服务或直接导入客户端

---

## 10. 验证 RUNBOOK

### 10.1 客户端加载后

```bash
# 国内：应返回真实 IP（不是 198.18.x）
nslookup www.baidu.com

# 国内访问：应在 200ms 内
curl -o /dev/null -s -w '%{http_code} %{time_total}\n' https://www.baidu.com/

# 出口：应为节点所在国家
curl -s https://ipinfo.io/json | grep -E '"ip"|"country"'

# 规则数 / 规则集是否加载
curl -s -H 'Authorization: Bearer <secret>' http://127.0.0.1:9090/rules | head
```

### 10.2 分流是否生效

```bash
curl -s -H 'Authorization: Bearer <secret>' http://127.0.0.1:9090/connections \
 | jq -r '.connections[] | [.metadata.host, .rulePayload, (.chains|join("<-"))] | @tsv'
```

预期：

- 国内域名 → `cn_ip` → `DIRECT`
- 国外域名 → `google_domain` / `ai_domain` / `MATCH` → 节点

### 10.3 泄露自检

| 项目 | 预期 |
|---|---|
| `ipleak.net` IP | 节点所在国家 |
| `ipleak.net` DNS | 与节点地区一致，不出现国内运营商 DNS |
| `browserleaks.com/webrtc` | 不出现真实公网 IP |
| `test-ipv6.com` | 未检测到 IPv6 |

---

## 11. 常见故障排查

| 现象 | 排查方向 |
|---|---|
| 国内网站打不开 / 解析失败 | DNS 的 `nameserver-policy` 是否仍指向被封的 DoH |
| 分组为空 | sublinkX 是否把节点写进了 `proxies`；组名过滤正则是否匹配节点命名 |
| 规则集加载失败（`ruleCount=0`） | 客户端网络拉不到 GitHub raw，换镜像源 |
| 客户端报 YAML 解析错误 | 检查粘贴是否引入乱码；`proxies: ~` 是否被误改 |
| 某些国内站变慢 | 是否给 IP 规则加了 `no-resolve`，导致不在 `cn_domain` 的域名无法命中 `cn_ip` |

---

## 12. 变更记录

- **2026-12-26**
  - 新增 `3x-ui-rules.yaml`：适配 3x-ui「全局路由规则 HTTPS URL」（仅含 `proxy-groups` / `rule-providers` / `rules`）
  - `mihomo.yaml` 与 `3x-ui-rules.yaml`：`Microsoft` / `OneDrive` / `Apple` / `学术期刊` 全部默认 `DIRECT`（保留手动切回代理选项）；吸收 Hrules 敏感账号场景拆分（`银行服务` / `证券券商` / `支付金融` / `虚拟货币`）与 `network_test` / `apple_intelligence_route` / AI 细化规则；敏感组默认稳定策略（`美国故转` / `PROXY`）
  - `mihomo.yaml`：直连目标统一改为内置 `DIRECT`，移除未使用的 `延迟辅助` 与过时注释；`rule-providers` 补齐 `path` 与 `proxy`；`academic` 补入 `dns.nameserver-policy` 与 `fake-ip-filter`
  - `scripts/validate.sh` 默认校验目标从 `config.yaml` 改为 `mihomo.yaml`
- **2026-12-13**
  - 服务组默认改为 `美国自动`（url-test），自动选中最快的健康节点；`美国故转` 作为兜底
- **2026-12-12**
  - 服务组按需提供直连：Apple 默认直连，Microsoft / Steam / OneDrive / 默认代理 / 漏网之鱼 可手动选直连；地区敏感服务（AI、YouTube 等）仍不提供
- **2026-12-11**
  - 新增 `sublinkx-nodes-only.yaml` 与 §5.4：sublinkX 只做节点聚合与协议转换，分组交给 `mihomo.yaml`，避免原始节点被追加进服务组
- **2026-12-10**
  - 从原 mihomo-config 仓库迁入：Clash Verge 配置内幕、DoH 死锁复盘、全局扩展脚本、`validate.sh` 与 CI

- **2026-11-28（修订 2）**
  - academic provider 的 `interval` 改为 1800：实测首次应用时拉取可能失败，24h 间隔太久

- **2026-11-28（修订）**
  - 学术列表改为 classical 格式（`DOMAIN-SUFFIX,xxx`）：实测 `behavior: domain` 只精确匹配，`www.` 子域不会命中
- **2026-11-28**
  - 仓库转为公开，新增 `rules/academic.txt`（100+ 条学术域名）
  - 学术规则改为 rule-provider 拉取，不再内联
  - 拆分为 `sublinkx-campus.yaml`（学术直连）与 `sublinkx-offcampus.yaml`（学术走代理）
- **2026-11-27**
  - 新增「学术期刊」分组（默认直连，28 条域名规则），覆盖 Web of Science、ScienceDirect、Springer、Wiley、IEEE、PubMed、arXiv 等
  - `config.yaml` 改名为 `sublinkx-template.yaml`，两份文件顶部加用途标记
  - README 增加「快速选择」说明
- **2026-11-26**
  - 初始版本：美国单区分组、DNS 明文优先 + DoH 兜底、封海外 QUIC、IPv6 REJECT 兜底
  - 面向 sublinkX 适配：`proxies: ~` + 组内不写 `include-all`/`filter`
  - 移除选择器中的「直连」，移除 `route-exclude-address-set`，移除 DoH 的 ECS 参数

---

## 13. 校验与相关文档

```bash
# 本地校验（自动寻找 Clash Verge 自带内核，也可用 MIHOMO_BIN 指定）
./scripts/validate.sh mihomo.yaml

# sublinkX 模板的 proxies 由 sublinkX 注入，单独加载会被内核判为无效，只做 lint
SKIP_KERNEL=1 ./scripts/validate.sh sublinkx-campus.yaml
SKIP_KERNEL=1 ./scripts/validate.sh sublinkx-offcampus.yaml
```

- CI：`.github/workflows/validate.yml`，每次 push 下载最新 mihomo 内核跑上述校验
- [docs/clash-verge-internals.md](docs/clash-verge-internals.md)：Clash Verge 的配置生成顺序，哪些字段改了不生效
- [docs/dns-deadlock.md](docs/dns-deadlock.md)：DoH 自举死锁的完整复盘
- [docs/config-checklist.md](docs/config-checklist.md)：配置体检清单（DNS 自举、fake-ip 段、TLS 指纹、no-resolve、IPv6）
- [docs/sublinkx-patch-runbook.md](docs/sublinkx-patch-runbook.md)：给 sublinkX 打补丁并用 Docker 部署的步骤、报错与回滚
- [examples/clash-verge-global-script.js](examples/clash-verge-global-script.js)：Clash Verge 全局扩展脚本（清理过时字段、逐节点注入 TLS 指纹、补 `no-resolve`）
