#!/usr/bin/env bash
# 校验 config.yaml：DNS lint + YAML 语法 + 官方内核 mihomo -t
#
# 用法：
#   ./scripts/validate.sh [配置文件]
#   MIHOMO_BIN=/path/to/mihomo ./scripts/validate.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="${1:-$SCRIPT_DIR/../config.yaml}"
FAIL=0

echo "校验文件: $CONF"
[ -f "$CONF" ] || { echo "❌ 文件不存在"; exit 1; }

# ---------------------------------------------------------------------------
# 1) lint：本仓库存在的意义，就是抓「把域名形式的 DoH 写进引导/直连解析器」这类错误
# ---------------------------------------------------------------------------
echo
echo "── [1/3] DNS lint ──"
if ! python3 - "$CONF" <<'PY'
import re, sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()
KEYS = ("default-nameserver", "direct-nameserver", "proxy-server-nameserver")

def unq(s):
    s = s.split(" #")[0]          # 去掉行内注释
    return s.strip().strip('"\'')

found = {k: [] for k in KEYS}
cur = None
for line in lines:
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    if s.startswith("- "):
        if cur:
            found[cur].append(unq(s[2:]))
        continue
    cur = None
    for k in KEYS:
        m = re.match(r"^%s\s*:\s*(.*)$" % re.escape(k), s)
        if not m:
            continue
        rest = m.group(1).strip()
        if rest.startswith("["):                      # 行内 flow 写法
            for item in rest.strip("[]").split(","):
                if item.strip():
                    found[k].append(unq(item))
        elif rest:                                     # key: value
            found[k].append(unq(rest))
        else:                                          # key: 换行列表
            cur = k
        break

IPV4 = re.compile(r"^\d{1,3}(\.\d{1,3}){3}$")
HOST = re.compile(r"^https?://([^/:?#]+)", re.I)

bad = []
for k in KEYS:
    for v in found[k]:
        m = HOST.match(v)
        if m and not IPV4.match(m.group(1)):
            bad.append("%s: %s   ← DoH 用了「域名」形式，会形成自举死锁" % (k, v))
    print("  %-24s %s" % (k + ":", found[k] or "(未配置)"))

if bad:
    print("\n❌ DNS lint 未通过：")
    for b in bad:
        print("   -", b)
    sys.exit(1)
print("\n✅ DNS lint 通过：引导 / 直连 / 节点域名 三处解析器均未使用「域名形式的 DoH」")
PY
then FAIL=1; fi

# ---------------------------------------------------------------------------
# 2) YAML 语法（装了 pyyaml 才做）
# ---------------------------------------------------------------------------
echo
echo "── [2/3] YAML 语法 ──"
if python3 -c "import yaml" 2>/dev/null; then
  if ! python3 -c "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
assert isinstance(d, dict), '根节点必须是映射'
print('  ✅ YAML 解析通过（顶层键 %d 个）' % len(d))
" "$CONF"; then FAIL=1; fi
else
  echo "  ⏭  未安装 pyyaml，跳过（python3 -m pip install pyyaml 可启用）"
fi

# ---------------------------------------------------------------------------
# 3) 官方内核校验
# ---------------------------------------------------------------------------
if [ "${SKIP_KERNEL:-0}" = "1" ]; then
  echo "── [3/3] mihomo -t ──"
  echo "  ⏭  SKIP_KERNEL=1，跳过"
else
echo
echo "── [3/3] mihomo -t ──"
CORE="${MIHOMO_BIN:-}"
if [ -z "$CORE" ]; then
  for c in "$(command -v mihomo 2>/dev/null)" \
           "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo" \
           "$SCRIPT_DIR/../mihomo"; do
    if [ -n "$c" ] && [ -x "$c" ]; then CORE="$c"; break; fi
  done
fi

if [ -z "$CORE" ]; then
  echo "  ⏭  未找到内核。可设置 MIHOMO_BIN=/path/to/mihomo，"
  echo "     或从 https://github.com/MetaCubeX/mihomo/releases 下载后命名为 mihomo 放在仓库根目录"
else
  TMPD="$(mktemp -d)"
  echo "  内核: $CORE"
  echo "        $("$CORE" -v 2>&1 | head -1)"
  "$CORE" -t -f "$CONF" -d "$TMPD" > "$TMPD/out.log" 2>&1
  if grep -q "test is successful" "$TMPD/out.log"; then
    echo "  ✅ 内核校验通过"
  else
    echo "  ❌ 内核校验失败："
    tail -20 "$TMPD/out.log" | sed 's/^/     /'
    FAIL=1
  fi
  if grep -q "level=error" "$TMPD/out.log"; then
    echo "  ⚠️  内核输出了 error 级日志："
    grep "level=error" "$TMPD/out.log" | sed 's/^/     /'
    FAIL=1
  fi
  rm -rf "$TMPD"
fi
fi

echo
if [ "$FAIL" -eq 0 ]; then
  echo "🎉 全部校验通过"
else
  echo "💥 存在未通过项，见上文"
fi
exit "$FAIL"
