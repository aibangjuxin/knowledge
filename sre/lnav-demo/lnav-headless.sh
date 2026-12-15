#!/usr/bin/env bash
# 无界面（headless）模式演示：lnav -n 可以当日志分析工具用
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"
FILES=()
for f in logs/app.jsonl logs/app.txt logs/loadgen.log logs/loadgen-text.log; do
    [ -e "$f" ] && FILES+=("$f")
done
L=(lnav -n -I "$DIR/lnav-config" "${FILES[@]}")

echo "### 1) lnav 识别到的日志格式"
lnav -n -I "$DIR/lnav-config" -c \
  ';SELECT log_format, count(*) AS n FROM all_logs GROUP BY log_format' \
  "${FILES[@]}"

echo
echo "### 2) 各文件按级别计数"
"${L[@]}" -c ';SELECT log_level, count(*) AS n FROM all_logs GROUP BY log_level ORDER BY n DESC'

echo
echo "### 3) HTTP 状态码分布（自定义 JSON 格式定义的列）"
"${L[@]}" -c ';SELECT http_status, count(*) AS n FROM example_app_json GROUP BY http_status ORDER BY n DESC'

echo
echo "### 4) 最慢的 5 个请求"
"${L[@]}" -c ';SELECT log_time, path, duration_ms FROM example_app_json WHERE duration_ms IS NOT NULL ORDER BY duration_ms DESC LIMIT 5'

echo
echo "### 5) 每分钟请求数"
"${L[@]}" -c ';SELECT strftime("%H:%M", log_time) AS minute, count(*) AS n FROM all_logs GROUP BY minute ORDER BY minute'
