#!/bin/bash
# ---------------------------------------------------------------------------
# nginx add_header 空格 / 引号 行为验证脚本
#
# 用途：复现并验证「空格如何影响 add_header 的参数个数」，
#       对应文档：webservice/nginx/docs/nginx-conf-syntax-error.md
#
# 用法：
#   bash nginx-add-header-space-check.sh              # 自动选 nginx / docker
#   NGINX_IMAGE=nginx:1.25 bash nginx-add-header-space-check.sh
#   NGINX_BIN=/opt/homebrew/bin/nginx bash nginx-add-header-space-check.sh
#
# 退出码：0 = 全部用例的实际结果与预期一致；1 = 有偏差（说明 nginx 行为与文档不符）
# ---------------------------------------------------------------------------
set -uo pipefail

NGINX_BIN="${NGINX_BIN:-}"
NGINX_IMAGE="${NGINX_IMAGE:-nginx:alpine}"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

mk_conf() { # $1 = 文件名, $2 = 指令正文
  printf 'events {}\nhttp {\n  server {\n    listen 8080;\n    location / {\n%s\n      return 200 "ok\\n";\n    }\n  }\n}\n' "$2" > "$WORKDIR/$1.conf"
}

# 用例：名称|指令正文|预期结果(OK / 期望报错关键字)
CASES=(
  '01_baseline|add_header X-Foo bar;|OK'
  '02_extra_spaces|add_header    X-Foo    bar    ;|OK'
  '03_unquoted_2tok|add_header X-Foo bar baz;|invalid parameter'
  '04_hsts_unquoted|add_header Strict-Transport-Security max-age=63072000 includeSubDomains preload;|invalid number of arguments'
  '05_hsts_quoted|add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;|OK'
  '06_missing_value|add_header X-Foo;|invalid number of arguments'
  '07_four_args|add_header X-Foo bar always extra;|invalid number of arguments'
  '08_tab_sep|add_header	X-Foo	bar;|OK'
  '09_newline_value|add_header X-Foo bar
baz;|invalid parameter'
  '10_quoted_multiline|add_header X-Foo "bar
baz";|OK'
  '11_comment_no_semi|add_header X-Foo bar # comment|invalid number of arguments'
  '12_empty_template|add_header X-Foo ;|invalid number of arguments'
  '13_adjacent_quote|add_header X-Foo bar"baz";|OK'
  '14_semi_in_quotes|add_header X-Foo "a;b";|OK'
  '15_no_space_name|add_headerX-Foo "bar";|unknown directive'
  '16_three_args_always|add_header X-Foo bar always;|OK'
  '17_hash_unquoted|add_header X-Foo a#b;|OK'
  '18_space_before_semi|add_header X-Foo bar ;|OK'
  '19_value_in_quotes_ws|add_header X-Foo "a  b";|OK'
  '20_trailing_ws_quoted|add_header X-Foo "bar ";|OK'
  '21_always_case|add_header X-Foo bar Always;|invalid parameter'
  '22_two_headers|add_header X-A "a" add_header X-B "b";|invalid number of arguments'
  '23_var_with_space|add_header X-Foo "$http_x_y foo";|OK'
)

# ---- 选择运行方式 ----
MODE=""
if [ -n "$NGINX_BIN" ] && [ -x "$NGINX_BIN" ]; then
  MODE="local"
elif command -v nginx >/dev/null 2>&1; then
  NGINX_BIN="$(command -v nginx)"; MODE="local"
elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  MODE="docker"
else
  echo "❌ 需要可用的 nginx 或 docker（docker daemon 未运行？）" >&2
  exit 2
fi
echo "▶ 运行方式: $MODE  $( [ "$MODE" = docker ] && echo "image=$NGINX_IMAGE" || echo "bin=$NGINX_BIN" )"
echo

# ---- 生成用例文件 ----
for row in "${CASES[@]}"; do
  name="${row%%|*}"; rest="${row#*|}"; body="${rest%%|*}"; expect="${rest##*|}"
  printf '%b' "$body" > "$WORKDIR/$name.body"
  mk_conf "$name" "$(cat "$WORKDIR/$name.body")"
done

# ---- 逐个执行 nginx -t ----
rc=0
printf '%-24s %-34s %-8s %s\n' "用例" "实际结果" "预期" "结论"
printf '%s\n' "--------------------------------------------------------------------------------------------"
for row in "${CASES[@]}"; do
  name="${row%%|*}"; rest="${row#*|}"; expect="${rest##*|}"
  if [ "$MODE" = local ]; then
    out="$("$NGINX_BIN" -t -c "$WORKDIR/$name.conf" -e stderr 2>&1 | grep -v 'syntax is ok\|test is successful' | head -1)"
  else
    # --entrypoint nginx: 跳过镜像自带的 entrypoint 脚本，避免其输出污染结果
    out="$(docker run --rm --entrypoint nginx -v "$WORKDIR:/t:ro" "$NGINX_IMAGE" -t -c "/t/$name.conf" 2>&1 | grep -v 'syntax is ok\|test is successful' | head -1)"
  fi
  if [ -z "$out" ]; then actual="OK"; else actual="$(printf '%s' "$out" | sed 's|.*\[emerg\] ||; s| in /.*||')"; fi
  if [ "$expect" = "OK" ]; then
    [ "$actual" = "OK" ] && verdict="✅" || { verdict="❌"; rc=1; }
  else
    printf '%s' "$actual" | grep -q "$expect" && { verdict="✅"; } || { verdict="❌"; rc=1; }
  fi
  printf '%-24s %-34s %-8s %s\n' "$name" "$actual" "$expect" "$verdict"
done
echo
[ $rc -eq 0 ] && echo "✅ 全部用例与预期一致" || echo "❌ 存在与预期不一致的用例（nginx 版本差异？）"
exit $rc
