#!/usr/bin/env bash
# ============================================================
# cors-preflight-check.sh
#
# 复现浏览器的跨域预检（OPTIONS）并逐条判定是否通过。
# 配套文档: nginx-cors-deep-dive.md（第 8 章 Debug 手册）
#
# 用法:
#   ./cors-preflight-check.sh <url> <origin> [method] [req-headers] [creds]
#
# 示例:
#   ./cors-preflight-check.sh https://api.aibang.com/v1/user https://www.aibang.com
#   ./cors-preflight-check.sh https://api.aibang.com/v1/user https://www.aibang.com POST authorization,content-type include
#   ./cors-preflight-check.sh https://api.aibang.com/v1/user https://evil.com
#
# 退出码: 0 = 预检通过; 1 = 预检不通过; 2 = 用法错误
# ============================================================
set -u

URL="$1"
ORIGIN="$2"
METHOD="$3"
HDRS="$4"
CREDS="$5"

[ -z "$URL" ] || [ -z "$ORIGIN" ] && {
  echo "用法: $0 <url> <origin> [method] [req-headers] [creds]"
  echo "  method  默认 GET"
  echo "  headers 默认 authorization,content-type"
  echo "  creds   可选 include，表示前端使用 credentials: include"
  exit 2
}

[ -z "$METHOD" ] && METHOD="GET"
[ -z "$HDRS" ] && HDRS="authorization,content-type"

HDR_FILE="$(mktemp)"
trap 'rm -f "$HDR_FILE"' EXIT

echo "=========================================================="
echo "URL    : $URL"
echo "Origin : $ORIGIN"
echo "Method : $METHOD"
echo "Headers: $HDRS"
echo "=========================================================="
echo
echo "--- 1) 预检 OPTIONS --------------------------------------"
curl -sk -X OPTIONS "$URL" \
  -H "Origin: $ORIGIN" \
  -H "Access-Control-Request-Method: $METHOD" \
  -H "Access-Control-Request-Headers: $HDRS" \
  -D "$HDR_FILE" -o /dev/null
cat "$HDR_FILE"
echo

STATUS="$(head -1 "$HDR_FILE" | awk '{print $2}')"
ACAO="$(grep -i '^access-control-allow-origin:' "$HDR_FILE" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r')"
ACAM="$(grep -i '^access-control-allow-methods:' "$HDR_FILE" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r')"
ACAH="$(grep -i '^access-control-allow-headers:' "$HDR_FILE" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r')"
ACAC="$(grep -i '^access-control-allow-credentials:' "$HDR_FILE" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r')"
VARY="$(grep -i '^vary:' "$HDR_FILE" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r')"

FAIL=0
check() {
  if [ "$2" = "ok" ]; then
    printf '  [ OK ] %s\n' "$1"
  else
    printf '  [FAIL] %s\n' "$1"
    FAIL=1
  fi
}

echo "--- 2) 逐条判定 -----------------------------------------"
case "$STATUS" in
  2*) check "预检状态码为 2xx (实际: $STATUS)" ok ;;
  *)  check "预检状态码为 2xx (实际: $STATUS)  -> 入口层需短路 OPTIONS" bad ;;
esac

if [ "$ACAO" = "$ORIGIN" ]; then
  check "Access-Control-Allow-Origin 精确等于 Origin ($ACAO)" ok
elif [ -z "$ACAO" ]; then
  check "缺少 Access-Control-Allow-Origin -> API 侧未配置或 Origin 不在白名单" bad
else
  check "Access-Control-Allow-Origin 值不匹配 (得到 '$ACAO', 期望 '$ORIGIN') -> 多半误用了 \$host" bad
fi

if [ "$CREDS" = "include" ]; then
  if [ "$ACAO" = "*" ]; then
    check "带凭据时 ACAO 不能是 '*'" bad
  else
    check "带凭据时 ACAO 不是通配符" ok
  fi
  if [ "$ACAC" = "true" ]; then
    check "Access-Control-Allow-Credentials: true" ok
  else
    check "缺少 Access-Control-Allow-Credentials: true" bad
  fi
fi

if echo "$ACAM" | grep -qi "$METHOD"; then
  check "Access-Control-Allow-Methods 含 $METHOD" ok
else
  check "Access-Control-Allow-Methods 未含 $METHOD (得到 '$ACAM')" bad
fi

for H in $(echo "$HDRS" | tr ',' ' '); do
  if echo "$ACAH" | grep -qi "$H"; then
    check "Access-Control-Allow-Headers 含 $H" ok
  else
    check "Access-Control-Allow-Headers 未含 $H (得到 '$ACAH')" bad
  fi
done

if echo "$VARY" | grep -qi "origin"; then
  check "Vary: Origin 已设置" ok
else
  check "缺少 Vary: Origin -> 缓存可能串味" bad
fi

echo
echo "--- 3) 真实请求 -----------------------------------------"
curl -sk -X "$METHOD" "$URL" \
  -H "Origin: $ORIGIN" \
  -H "Authorization: Bearer dummy" \
  -D - -o /dev/null | grep -iE '^(HTTP/|access-control|vary|www-authenticate|location)'
echo
echo "=========================================================="
if [ "$FAIL" = "0" ]; then
  echo "结论: 预检通过"
else
  echo "结论: 预检不通过 —— 请对照 nginx-cors-deep-dive.md 第 8 章定位"
fi
exit "$FAIL"
