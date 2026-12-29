#!/usr/bin/env bash
# =============================================================================
# api-cli-session.sh — 面向「Swagger / OpenAPI + 浏览器会话 Cookie 登录」的
#                       命令行 API 客户端参考实现
#
#   用法:
#     export BASE_URL=https://api.example.com
#     export API_USER=me@example.com
#     ./api-cli-session.sh login          # 交互式输入密码, 登录并保存会话
#     ./api-cli-session.sh get  /api/v1/orders
#     ./api-cli-session.sh post /api/v1/orders '{"item":"widget"}'
#     ./api-cli-session.sh status          # 查看会话是否仍有效
#     ./api-cli-session.sh logout
#
#   依赖: curl (>=7.60), python3 (仅用于解析 CSRF), 可选 jq
#   设计原则:
#     - Cookie jar 落在 $XDG_CACHE_HOME, 权限 600, 绝不进仓库
#     - 密码不进入 argv (避免 ps 泄露), 临时文件 600 + trap 清理
#     - 每个子命令都复用同一份会话, 一次登录多次调用
# =============================================================================
set -euo pipefail
umask 077

# ---------- 配置 (全部可用环境变量覆盖) ----------
BASE_URL=${BASE_URL:-}
LOGIN_PATH=${LOGIN_PATH:-/login}
LOGIN_METHOD=${LOGIN_METHOD:-POST}          # POST | PUT
USER_FIELD=${USER_FIELD:-username}
PASS_FIELD=${PASS_FIELD:-password}
CSRF_FIELD=${CSRF_FIELD:-csrf_token}        # 登录表单里的 CSRF 字段名
CSRF_COOKIE=${CSRF_COOKIE:-}                 # 双提交 cookie 名 (可空)
CSRF_HEADER=${CSRF_HEADER:-X-CSRF-Token}    # 写操作要带的 CSRF 头
SESSION_CHECK_PATH=${SESSION_CHECK_PATH:-/} # 登录后用于探测会话的路径
COOKIE_JAR=${COOKIE_JAR:-${XDG_CACHE_HOME:-$HOME/.cache}/api-cli-session/cookies.txt}
CURL_OPTS=${CURL_OPTS:---compressed}
TIMEOUT=${TIMEOUT:-30}

# ---------- 内部函数 ----------
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
log()  { printf '==> %s\n' "$*" >&2; }

jar_dir() { dirname "$COOKIE_JAR"; }

ensure_jar() {
  mkdir -p "$(jar_dir)"
  touch "$COOKIE_JAR"
  chmod 600 "$COOKIE_JAR"
}

# 从登录页 HTML 里抠出 CSRF 值:
#   1) <input name="csrf_token" value="..."> / <meta name="csrf_token" content="...">
#   2) 兜底: 页面 JS 里的 "csrfToken": "..."
extract_csrf_from_html() {
  local html=$1 field=$2
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$html" | python3 -c '
import re, sys
from html.parser import HTMLParser

html = sys.stdin.read()
field = sys.argv[1]

class P(HTMLParser):
    def __init__(self):
        super().__init__()
        self.value = None
    def handle_starttag(self, tag, attrs):
        if self.value is not None:
            return
        d = dict(attrs)
        if d.get("name") != field:
            return
        if tag == "input":
            self.value = d.get("value", "")
        elif tag == "meta":
            self.value = d.get("content", "")

p = P()
try:
    p.feed(html)
except Exception:
    pass
if not p.value:
    m = re.search(r"[\"\x27]?csrf[-_ ]?token[\"\x27]?\s*[:=]\s*[\"\x27]([A-Za-z0-9._\-]{6,})", html, re.I)
    if m:
        p.value = m.group(1)
if p.value:
    print(p.value)
' "$field"
  else
    printf '%s' "$html" | grep -oiE "name=[\"\x27]?$field[\"\x27]?[^>]*value=[\"\x27]?[A-Za-z0-9._-]+" | head -1 |
      sed -E "s/.*value=[\"\x27]?//"
  fi
}

# 从 cookie jar 里读某个 cookie 的值
cookie_value() {
  local name=$1
  [ -s "$COOKIE_JAR" ] || return 0
  awk -v n="$name" '$6 == n { v = $7 } END { if (v != "") print v }' "$COOKIE_JAR"
}

# 当前会话的 CSRF 值: 优先双提交 cookie, 其次登录页解析结果缓存
current_csrf() {
  if [ -n "$CSRF_COOKIE" ]; then
    local v; v="$(cookie_value "$CSRF_COOKIE")"
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  fi
  if [ -s "${COOKIE_JAR}.csrf" ]; then cat "${COOKIE_JAR}.csrf"; return 0; fi
  return 0
}

# ---------- 子命令 ----------
cmd_login() {
  [ -n "$BASE_URL" ] || die "请先设置 BASE_URL"
  ensure_jar

  local user=${API_USER:-} pass=${API_PASS:-} page csrf
  [ -n "$user" ] || user="$(read -rp '用户名: ' user; printf '%s' "$user")"

  # 密码: 优先环境变量, 其次交互式隐藏输入; 绝不放进 argv
  if [ -z "$pass" ]; then
    if [ -t 0 ]; then
      printf '密码(不回显): ' >&2; IFS= read -rs pass; printf '\n' >&2
    else
      die "非交互环境请通过 API_PASS 环境变量提供密码"
    fi
  fi

  # 1) 抓登录页, 拿 CSRF token 和初始 cookie
  page="$(curl -sS $CURL_OPTS -m "$TIMEOUT" -c "$COOKIE_JAR" -b "$COOKIE_JAR" "$BASE_URL$LOGIN_PATH")"
  csrf="$(extract_csrf_from_html "$page" "$CSRF_FIELD")"
  [ -n "$csrf" ] || csrf="$(current_csrf)"
  if [ -n "$csrf" ]; then
    printf '%s' "$csrf" > "${COOKIE_JAR}.csrf"
  else
    log "警告: 登录页里没找到 CSRF 字段 '$CSRF_FIELD', 将不带 CSRF 提交"
  fi

  # 2) 提交登录表单 (密码走临时文件, 避免出现在进程列表里)
  TMP_PASS="$(mktemp)"; trap 'rm -f "$TMP_PASS"' EXIT
  printf '%s' "$pass" > "$TMP_PASS"; chmod 600 "$TMP_PASS"

  local code
  code="$(curl -sS $CURL_OPTS -m "$TIMEOUT" -o /dev/null -w '%{http_code}' \
        -c "$COOKIE_JAR" -b "$COOKIE_JAR" \
        -X "$LOGIN_METHOD" \
        --data-urlencode "$USER_FIELD=$user" \
        --data-urlencode "$PASS_FIELD@$TMP_PASS" \
        ${csrf:+--data-urlencode "$CSRF_FIELD=$csrf"} \
        "$BASE_URL$LOGIN_PATH")"

  rm -f "$TMP_PASS"; TMP_PASS=""; trap - EXIT

  case "$code" in
    200|302|303) : ;;
    401|403)    die "登录失败 (HTTP $code): 用户名/密码/CSRF 不正确" ;;
    *)          die "登录异常 (HTTP $code)" ;;
  esac

  # 3) 验证会话是否真的建立 (有些服务登录失败也回 302)
  local probe
  probe="$(curl -sS $CURL_OPTS -m "$TIMEOUT" -o /dev/null -w '%{http_code}' -b "$COOKIE_JAR" "$BASE_URL$SESSION_CHECK_PATH")"
  case "$probe" in
    401|403) die "登录未生效 (探测接口返回 $probe), 请检查登录地址/字段名" ;;
  esac
  log "登录成功 (HTTP $code), 会话已保存到 $COOKIE_JAR"
  [ "$probe" = "404" ] && log "提示: 探测路径 $SESSION_CHECK_PATH 返回 404, 建议设成真实存在的接口"

  # 登录后刷新 CSRF (服务端可能轮换 token)
  local csrf2; csrf2="$(current_csrf)"
  [ -n "$csrf2" ] && printf '%s' "$csrf2" > "${COOKIE_JAR}.csrf"
  return 0
}

cmd_get() {
  local path=${1:?用法: get <path>}
  [ -s "$COOKIE_JAR" ] || die "还没有会话, 先执行 login"
  local csrf; csrf="$(current_csrf)"
  curl -sS $CURL_OPTS -m "$TIMEOUT" --fail-with-body \
    -b "$COOKIE_JAR" ${csrf:+-H "$CSRF_HEADER: $csrf"} \
    "$BASE_URL$path"
}

cmd_post() {
  local path=${1:?用法: post <path> [json-body]}
  local body=${2:-}
  [ -s "$COOKIE_JAR" ] || die "还没有会话, 先执行 login"
  local csrf; csrf="$(current_csrf)"
  if [ -n "$body" ]; then
    curl -sS $CURL_OPTS -m "$TIMEOUT" --fail-with-body \
      -b "$COOKIE_JAR" ${csrf:+-H "$CSRF_HEADER: $csrf"} \
      -H 'Content-Type: application/json' \
      -d "$body" "$BASE_URL$path"
  else
    curl -sS $CURL_OPTS -m "$TIMEOUT" --fail-with-body \
      -b "$COOKIE_JAR" ${csrf:+-H "$CSRF_HEADER: $csrf"} \
      -X POST "$BASE_URL$path"
  fi
}

cmd_status() {
  [ -s "$COOKIE_JAR" ] || { echo "no session"; return 1; }
  local code
  code="$(curl -sS -m "$TIMEOUT" -o /dev/null -w '%{http_code}' -b "$COOKIE_JAR" "$BASE_URL$SESSION_CHECK_PATH")"
  case "$code" in
    401|403) echo "session expired (HTTP $code)"; return 1 ;;
    404)     echo "session 状态未知: 探测路径 $SESSION_CHECK_PATH 不存在 (HTTP 404)" ;;
    *) echo "session alive (HTTP $code)" ;;
  esac
  awk '!/^#/ && NF >= 7 { printf "  %s = %s\n", $6, ($1 ~ /^#HttpOnly_/ ? "<redacted>" : $7) }' "$COOKIE_JAR"
}

cmd_logout() {
  rm -f "$COOKIE_JAR" "${COOKIE_JAR}.csrf"
  log "本地会话已清除"
}

cmd_raw() {
  [ -s "$COOKIE_JAR" ] || die "还没有会话, 先执行 login"
  curl -sS $CURL_OPTS -m "$TIMEOUT" -b "$COOKIE_JAR" "$@"
}

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

main() {
  local cmd=${1:-help}; shift || true
  case "$cmd" in
    login)  cmd_login "$@" ;;
    get)    cmd_get "$@" ;;
    post)   cmd_post "$@" ;;
    status) cmd_status ;;
    logout) cmd_logout ;;
    raw)    cmd_raw "$@" ;;
    help|-h|--help) usage ;;
    *) die "未知子命令: $cmd (试试 help)" ;;
  esac
}

main "$@"
