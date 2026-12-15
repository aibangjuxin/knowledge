#!/usr/bin/env bash
# 把本目录的自定义 lnav 格式安装到用户级配置目录，之后任何目录都能用
#   lnav ~/.config/lnav/formats/installed/
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${LNAV_CONFIG:-$HOME/.config/lnav}/formats/installed"
mkdir -p "$DEST"
cp "$DIR/lnav-config/formats/installed/"*.json "$DEST/"
echo "✔ 已安装到 $DEST："
ls -1 "$DEST" | sed 's/^/  - /'
