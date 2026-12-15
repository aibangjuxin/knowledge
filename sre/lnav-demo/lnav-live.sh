#!/usr/bin/env bash
# lnav 直接跟踪模拟服务的 stdout（lnav -e 会执行命令并把输出当成日志看）
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"
PORT="${PORT:-8088}"
exec lnav -I "$DIR/lnav-config" -e "python3 app.py --port $PORT --format json"
