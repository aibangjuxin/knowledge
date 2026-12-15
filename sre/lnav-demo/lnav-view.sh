#!/usr/bin/env bash
# 打开 lnav 查看演示日志（自动带上自定义格式，多文件按时间合并）
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"
FILES=()
for f in logs/app.jsonl logs/app.txt logs/loadgen.log logs/loadgen-text.log; do
    [ -e "$f" ] && FILES+=("$f")
done
if [ "${#FILES[@]}" -eq 0 ]; then
    echo "还没有日志，先跑：./run-demo.sh start && ./run-demo.sh load 30" >&2
    exit 1
fi
exec lnav -I "$DIR/lnav-config" "${FILES[@]}" "$@"
