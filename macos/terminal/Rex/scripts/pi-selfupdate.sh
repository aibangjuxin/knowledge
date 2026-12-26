#!/usr/bin/env bash
# pi 自更新的包装脚本：先按 pi 默认方式安装新版本，再把 rex-md scheme 补丁重新打上。
#
# 由 ~/.pi/agent/settings.json 的 selfUpdateCommand 调用：
#   "selfUpdateCommand": ["bash", "/Users/lex/.local/share/rex-markdown/pi-selfupdate.sh", "{installSpec}"]
#
# {installSpec} 会被 pi 替换成 "@earendil-works/pi-coding-agent@<新版本>"。
set -euo pipefail

INSTALL_SPEC="${1:?usage: pi-selfupdate.sh <installSpec>}"
PREFIX="${PI_NPM_PREFIX:-$HOME/.local}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> installing $INSTALL_SPEC into $PREFIX"
npm install -g --ignore-scripts --min-release-age=0 --prefix "$PREFIX" "$INSTALL_SPEC"

echo "==> re-applying rex-md link-scheme patch"
bash "$HERE/patch-pi-link-scheme.sh"
