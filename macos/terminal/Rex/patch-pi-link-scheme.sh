#!/usr/bin/env bash
# 让 Pi 1.11+ 继续把 rex-md:// 链接渲染成可点击的 OSC 8 超链接。
#
# 背景：Pi 1.11.0 起，Markdown 链接只允许 https?|mailto|file: 三类 scheme
# （dist/utils/paths.js -> resolveLinkUrl），其余一律降级为"纯文本 + 显示 URL"。
# Rex Markdown 扩展把本地 .md 链接改写成 rex-md://open/<token>，因此不再可点。
# 修法：把 rex-md 加进 scheme 白名单。
#
# 每次升级 Pi 后重新执行本脚本即可（幂等）。
set -euo pipefail

PI_DIR="$HOME/.local/lib/node_modules/@earendil-works/pi-coding-agent"

if [ ! -d "$PI_DIR" ]; then
  PI_DIR="$(npm root -g 2>/dev/null)/@earendil-works/pi-coding-agent"
fi

OLD='/^(https?|mailto|file):/i'
NEW='/^(https?|mailto|file|rex-md):/i'

patched=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  if grep -qF "$OLD" "$file"; then
    [ -f "$file.bak-rexmd" ] || cp "$file" "$file.bak-rexmd"
    python3 - "$file" "$OLD" "$NEW" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding="utf-8").read()
open(path, "w", encoding="utf-8").write(s.replace(old, new))
print("patched:", path)
PY
    patched=$((patched+1))
  fi
done < <(grep -rlF "$OLD" "$PI_DIR/dist" 2>/dev/null || true)

if [ "$patched" -eq 0 ]; then
  echo "rex-md scheme already allowed (or Pi layout changed) — nothing to do."
else
  echo "done: patched $patched file(s) under $PI_DIR/dist — restart Pi to take effect."
fi
