#!/usr/bin/env bash
# ============================================================
# cors-chain-probe.sh
#
# 链式调用（A->B->C）逐跳探针：定位"哪一跳先坏"。
# 配套文档: cors-chain-locate.md
#
# 用法:
#   ./cors-chain-probe.sh <origin> <method> <req-headers> <url1> [url2 ...]
#
# 示例:
#   ./cors-chain-probe.sh 'https://shop.aibang.com' POST 'authorization,content-type' \
#     'https://api.aibang.com/v1/orders' \
#     'https://mid.aibang.com/v1/settlement' \
#     'https://core.aibang.com/v1/inventory'
#
# 判读:
#   - 某一跳起出现 5xx/4xx -> 故障源就在这一跳或它下面一跳
#   - ACAO 出现次数 > 1      -> 链上多层都加了 CORS 头
#   - 耗时接近超时值          -> 命中读超时
#   - 2xx 但无 ACAO           -> 该跳没有 CORS 逻辑（若它被浏览器直连则需配置）
#
# 退出码: 0 = 全链路 2xx 且 CORS 头自洽; 1 = 存在异常跳; 2 = 用法错误
# ============================================================
set -u

ORIGIN=""
METHOD=""
HDRS=""
if [ "$#" -ge 3 ]; then
  ORIGIN="$1"
  METHOD="$2"
  HDRS="$3"
fi

if [ -z "$ORIGIN" ] || [ -z "$METHOD" ] || [ -z "$HDRS" ] || [ "$#" -lt 4 ]; then
  echo "用法: $0 <origin> <method> <req-headers> <url1> [url2 ...]"
  echo "  origin    浏览器发来的 Origin，例如 https://shop.aibang.com"
  echo "  method    真实请求方法，例如 GET / POST"
  echo "  headers   预检请求头，例如 authorization,content-type"
  exit 2
fi

shift 3

TMPDIR_CP="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_CP"' EXIT

get() {
  # get <header-file> <header-name>
  grep -i "^$2:" "$1" | head -1 | sed 's/^[^:]*: *//' | tr -d '\r'
}

verdict() {
  # verdict <url> <rstatus> <rtime> <pcount> <pacao> <rvary> <pstatus>
  V="$1"; RS="$2"; RT="$3"; PC="$4"; PA="$5"; RV="$6"; PS="$7"
  if [ "$RS" -ge 500 ] 2>/dev/null; then
    echo "  !! 服务端错误 $RS -> 故障源在这一跳或更下游"; return 1
  fi
  if [ "$RS" = "401" ] || [ "$RS" = "403" ]; then
    echo "  !! 鉴权失败 $RS -> 检查该跳是否透传了 Authorization / Cookie"; return 1
  fi
  if [ "$RS" = "302" ] || [ "$RS" = "301" ]; then
    echo "  !! 重定向 $RS -> SSO 拦截? 跨域重定向会被浏览器拒"; return 1
  fi
  if [ "$PC" -gt 1 ] 2>/dev/null; then
    echo "  !! 重复 ACAO (出现 $PC 次) -> 链上多层都加了 CORS 头"; return 1
  fi
  if [ -z "$PA" ] && [ "$RS" -ge 200 ] 2>/dev/null && [ "$RS" -lt 300 ]; then
    echo "  -- 2xx 但无 ACAO -> 该跳无 CORS 逻辑 (若它被浏览器直连, 需配置)"; return 0
  fi
  if [ -z "$PA" ]; then
    echo "  !! 响应无 ACAO -> 若被浏览器直连则是 CORS 头缺失"; return 1
  fi
  if [ -z "$RV" ]; then
    echo "  -- 缺 Vary: Origin -> 缓存串味风险"; return 0
  fi
  if echo "$RV" | grep -qi origin; then
    echo "  ok 状态=$RS 耗时=$RT ACAO=$PA Vary 含 Origin"
    return 0
  fi
  echo "  -- Vary 未包含 Origin ($RV) -> 缓存串味风险"; return 0
  echo "  ok 状态=$RS 耗时=$RT ACAO=$PA"
  return 0
}

printf '%-58s %-8s %-8s %-6s %-6s %s\n' "URL" "PREFLT" "REAL" "ACAO#" "VARY" "TIME"
printf '%s\n' "--------------------------------------------------------------------------------------------------------------"

BAD=0
for U in "$@"; do
  PF="$TMPDIR_CP/pf"
  RL="$TMPDIR_CP/rl"

  curl -sk -X OPTIONS "$U" \
    -H "Origin: $ORIGIN" \
    -H "Access-Control-Request-Method: $METHOD" \
    -H "Access-Control-Request-Headers: $HDRS" \
    -D "$PF" -o /dev/null

  PSTATUS="$(head -1 "$PF" | awk '{print $2}')"
  PACNT="$(grep -ic '^access-control-allow-origin:' "$PF")"
  PACAO="$(get "$PF" 'access-control-allow-origin')"
  PACAM="$(get "$PF" 'access-control-allow-methods')"
  PCAH="$(get "$PF" 'access-control-allow-headers')"
  PACAC="$(get "$PF" 'access-control-allow-credentials')"
  PVARY="$(get "$PF" 'vary')"

  RINFO="$(curl -sk -X "$METHOD" "$U" \
    -H "Origin: $ORIGIN" \
    -H "Authorization: Bearer dummy" \
    -H 'Content-Type: application/json' \
    -D "$RL" -o /dev/null -w '%{http_code} %{time_total}')"
  RSTATUS="$(echo "$RINFO" | awk '{print $1}')"
  RTIME="$(echo "$RINFO" | awk '{print $2}')"
  RACAOCNT="$(grep -ic '^access-control-allow-origin:' "$RL")"
  RACAO="$(get "$RL" 'access-control-allow-origin')"
  RVARY="$(get "$RL" 'vary')"

  printf '%-58s %-8s %-8s %-6s %-6s %s\n' \
    "$U" "$PSTATUS" "$RSTATUS" "$RACAOCNT" \
    "$( [ -n "$RVARY" ] && echo yes || echo no )" "$RTIME"

  echo "  预检: ACAO='$PACAO' ACAM='$PACAM' ACAH='$ACAH' ACAC='$PACAC' Vary='$PVARY'"
  echo "  实际: ACAO='$RACAO' (出现 $RACAOCNT 次) Vary='$RVARY'"
  verdict "$U" "$RSTATUS" "$RTIME" "$RACAOCNT" "$RACAO" "$RVARY" "$PSTATUS" || BAD=1
  echo "  ----"
done

echo "=============================================================================================================="
if [ "$BAD" = "0" ]; then
  echo "结论: 全链路 2xx 且 CORS 头自洽"
else
  echo "结论: 存在异常跳 -> 从下往上找第一个异常点，见 cors-chain-locate.md 第 5 章"
fi
exit "$BAD"
