#!/usr/bin/env bash
# 让 Pi 把 rex-md:// 链接渲染成可点击的 OSC 8 超链接。
#
# 背景：Pi 的 Markdown 渲染只允许 https?|mailto|file: 三类 scheme
#   - dist/utils/paths.js            -> resolveLinkUrl()
#   - dist/bundle/chunks/chunk-*.js  -> defaultLinkUrl()
# 其余一律降级为"纯文本 + 显示 URL"。Rex Markdown 扩展把本地 .md 链接改写成
# rex-md://open/<token>，所以必须把 rex-md 加进白名单。
#
# 升级 Pi 会重装 dist/，补丁必然丢失，因此：
#   1) ~/.pi/agent/settings.json 的 selfUpdateCommand 会在每次 pi update 后重跑本脚本
#   2) rex-markdown.ts 扩展每次 session_start 会自检，丢失时自动重打（需重启 Pi 生效）
#
# 用法：
#   bash patch-pi-link-scheme.sh           # 打补丁（幂等）
#   bash patch-pi-link-scheme.sh --check   # 只检查：exit 0 = 已打补丁，exit 1 = 未打补丁
set -euo pipefail

PI_DIR="${PI_PACKAGE_DIR:-$HOME/.local/lib/node_modules/@earendil-works/pi-coding-agent}"
if [ ! -d "$PI_DIR" ]; then
  PI_DIR="$(npm root -g 2>/dev/null)/@earendil-works/pi-coding-agent"
fi
if [ ! -d "$PI_DIR/dist" ]; then
  echo "pi package not found: $PI_DIR" >&2
  exit 2
fi

OLD='/^(https?|mailto|file):'
NEW='/^(https?|mailto|file|rex-md):'

# 全量检查：只要还有任何一个真实产物文件保留着旧白名单，就说明补丁丢了。
# 不能只看"是否存在某个含新串的文件"——升级后 dist 全是新文件，旧串一个都不剩。
if [ "${1:-}" = "--check" ]; then
  remaining="$(grep -rlF "$OLD" "$PI_DIR/dist" 2>/dev/null | grep -v '\.bak-rexmd$' | grep -v '\.map$' || true)"
  if [ -n "$remaining" ]; then
    echo "not patched"
    echo "$remaining" | sed 's|^|  |'
    exit 1
  fi
  if grep -rqF "$NEW" "$PI_DIR/dist" 2>/dev/null; then
    echo "patched"
    exit 0
  fi
  echo "unknown layout (no scheme whitelist found)"
  exit 2
fi

# 备份文件可能被老版本脚本误改（它们也含 OLD 串），先还原成原始串，
# 并且后续扫描一律跳过 .bak-rexmd 与 .map，避免污染 source map。
while IFS= read -r bak; do
  [ -n "$bak" ] || continue
  python3 - "$bak" "$NEW" "$OLD" <<'PY'
import sys
path, new, old = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding="utf-8").read()
if new in s and old not in s:
    open(path, "w", encoding="utf-8").write(s.replace(new, old))
    print("restored backup:", path)
PY
done < <(find "$PI_DIR/dist" -name '*.bak-rexmd' 2>/dev/null || true)

patched=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  [ -f "$file.bak-rexmd" ] || cp "$file" "$file.bak-rexmd"
  python3 - "$file" "$OLD" "$NEW" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding="utf-8").read()
open(path, "w", encoding="utf-8").write(s.replace(old, new))
print("patched:", path)
PY
  patched=$((patched+1))
done < <(grep -rlF "$OLD" "$PI_DIR/dist" 2>/dev/null | grep -v '\.bak-rexmd$' | grep -v '\.map$' || true)

if [ "$patched" -eq 0 ]; then
  echo "rex-md scheme already allowed (or Pi layout changed) — nothing to do."
else
  echo "done: patched $patched file(s) under $PI_DIR/dist — restart Pi to take effect."
fi
