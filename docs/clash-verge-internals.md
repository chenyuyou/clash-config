# Clash Verge 的配置生成内幕：改哪里才会生效

排查配置问题时最常见的翻车方式是「改了一个文件，其实那个文件根本不起作用」。
本文基于 Clash Verge Rev 的实际源码（`src-tauri/src/config/{clash,mod}.rs`）整理，
说明配置是怎么被拼出来的、谁的优先级高、以及每个开关应该改哪里。

## 一、生成顺序

```
① 订阅 profile（含 Rules/Proxies/Groups 三类增强文件）
        ↓
② App 基座配置（~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/config.yaml）
        ↓
③ 内置脚本（verge_hy_alpn、verge_meta_guard 等）
        ↓
④ use_tun()：把 TUN 开关写进配置；开 TUN 时会补 dns.enable / enhanced-mode: fake-ip / fake-ip-range
        ↓
⑤ DNS 页面设置（dns_config.yaml）——仅当在 GUI 里打开了「DNS 设置」才生效
        ↓
⑥ 全局扩展配置 Merge  →  ⑦ 全局扩展脚本 Script
        ↓
⑧ 订阅自身的 Merge    →  ⑨ 订阅自身的 Script
        ↓
⑩ authoritative.enforce()  ← App 掌管的字段在这里被强制还原
        ↓
⑪ 其它收尾：allow-lan 的 bind-address 修正、清理失效的代理组、字段排序
```

**两条关键推论：**

1. **Merge / Script 在 App 基座之后执行**，所以它们可以覆盖基座里的 `dns`、`rules` 等；
2. 但 `authoritative.enforce()` 在最后一步会把「App 掌管的字段」还原，**Merge/Script 改这些字段只会白改**。

## 二、哪些字段是 App 掌管的（Merge/Script 改不动）

| 类别 | 字段 |
|---|---|
| 控制面 | `mode`、`secret`、`external-controller`（及 cors）、`mixed-port`、`socks-port`、`port`、`redir-port`、`tproxy-port`、`allow-lan`、`log-level`、**`ipv6`**、`unified-delay` |
| TUN | `tun.*` 中由 GUI 控制的键（开关、stack、mtu、dns-hijack 等） |
| DNS | 只有在 GUI 里**打开了「DNS 设置」**时，`dns_config.yaml` 里的字段才归 App 掌管 |

反过来，**下面这些是 Merge/Script 可以随意改的**：

- `dns`（当「DNS 设置」关闭时，也就是本项目推荐的状态）
- `rules`、`proxy-groups`、`proxies`、`proxy-providers`、`rule-providers`
- 一切不在上表里的顶层键

## 三、所以每个需求该改哪里

| 我想改… | 改哪里 | 为什么 |
|---|---|---|
| DNS（解析器、fake-ip 段、fallback） | 订阅 Merge，或全局 Merge | `dns` 不由 App 掌管（前提：不要打开 GUI 的 DNS 页面） |
| 规则、分组 | 全局/订阅的 Rules、Groups 增强文件 | 同上，且 `process_seq_items` 在很早的阶段就并进来了 |
| 删掉订阅里的某个字段 | 全局/订阅 **Script** | Merge 只能覆盖，删不掉 |
| 按条件改一批规则 | **Script** | Merge 只能整段替换数组 |
| `mode`、端口、`allow-lan`、`log-level` | GUI 设置页 | App 掌管，文件改了会被还原 |
| `ipv6` | GUI 设置页，**或直接改 `config.yaml`** | 见下一节 |
| TUN 参数（stack/mtu/dns-hijack） | GUI 的 TUN 设置页 | App 掌管 |

## 四、`config.yaml` 可以手改（且会保留）

App 基座不是每次从模板重新生成的。源码里 `IClashTemp::new()` 的逻辑是：

> 先读取 `config.yaml`；**只把模板里存在、而文件里缺失的键补进去**；已存在的键一律保留。

所以直接编辑 `config.yaml` 是有效的，例如关掉 IPv6：

```yaml
# ~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/config.yaml
ipv6: false        # 本机/本网络没有 IPv6 时建议关闭
```

这比改 profile 有效（`ipv6` 属 App 掌管字段，写在 profile/merge 里会被还原）。

**但必须重启 Clash Verge 应用本身，重启内核没用。** 理由在源码里：
`enhance()` 取配置走的是 `Config::clash().latest_arc()`，即 App 内存里那份 `IClashTemp`；
它只在 App 启动（或 GUI 保存设置）时调用 `IClashTemp::new()` 去读 `config.yaml`。
实测：改完 `config.yaml` 只点「重启内核」，生成出来的仍是旧值 `ipv6: true`；
退出并重新打开 Clash Verge 后，才变成 `ipv6: false`。

结论速查：

| 改动位置 | 生效方式 |
|---|---|
| profile / Merge / Script | 点「重启内核」（或触发一次配置重新生成） |
| `config.yaml`（App 基座） | **退出并重新打开 Clash Verge** |
| GUI 设置页 | 保存即生效 |

## 五、IPv6 该怎么理解

- **顶层 `ipv6`**：内核是否使用 IPv6（拨号、TUN、DNS 的总开关）。本机所在网络若没有 IPv6，开着它只会带来
  必然失败的 IPv6 拨号（日志里表现为 `dial tcp [2407:...]:443: connect: no route to host`）。
- **`dns.ipv6`**：DNS 是否返回 AAAA 记录。即使顶层开着，把它设为 `false` 也能让应用层的解析不返回 AAAA。

建议的组合：

| 网络环境 | 顶层 `ipv6` | `dns.ipv6` |
|---|---|---|
| 只有 IPv4（多数大陆家宽 / 本仓库默认） | `false` | `false` |
| 有原生 IPv6 且想用 | `true` | `true` |
| 有 IPv6 但不想让应用优先用 | `true` | `false` |

判断本机有没有 IPv6：

```bash
ifconfig en0 | grep "inet6.*global"     # 没有输出 = 没有全局 IPv6 地址
```

> 注意：关闭 IPv6 后，**IPv6-only 且需要直连**的主机会连不上（会立刻报 `dns resolve failed: couldn't find ip`）。
> 但本机既然没有 IPv6 路由，这类主机本来就连不上，只是错误信息不同而已。
> 走代理的流量不受影响：内核把域名交给代理，由代理解析，代理侧可以用 IPv6。

## 六、一个可复用的检查动作

改完配置后，确认「到底是文件生效了，还是只有热补丁生效了」：

```bash
# 1. 看运行态（内核 API）
curl -sS --unix-socket /var/run/clash-verge-service/users/501/verge-mihomo.sock \
     -H "Authorization: Bearer <secret>" http://localhost/configs | python3 -m json.tool | head

# 2. 让 Clash Verge 重新生成（GUI 点一次「重启内核」），然后复查同一个字段
#    若字段变回旧值 → 说明你改的文件不生效，需要换位置（对照上面的优先级表）
```
