#!/usr/bin/env bash
# 用 nsjail 启动工具沙箱。策略细节见 nsjail-sandbox.cfg。
#
# 用法: nsjail-sandbox.sh <cmd> [args...]
set -euo pipefail

CFG="${SANDBOX_NJAIL_CFG:-$(dirname "$0")/nsjail-sandbox.cfg}"

if [[ $# -eq 0 ]]; then
  echo "用法: $0 <cmd> [args...]" >&2
  exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
  echo "提示: 以 root 运行时会使用 root 能力集，注意 drop 掉多余 capability" >&2
fi

exec nsjail --config "$CFG" -- "$@"
