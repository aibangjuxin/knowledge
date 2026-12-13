#!/usr/bin/env bash
#####################################################################
# 脚本说明：用现有凭据刷新 API Token，并原子写入本地状态文件
#
# 用法：./refresh-token.sh [OPTIONS]
#   -f, --force        强制刷新（忽略到期判断）
#   -s, --status       只打印当前状态，不刷新
#   -e, --env FILE     环境变量文件 (默认 .env)
#   -h, --help         显示帮助
#
# 依赖：bash 4+, curl, jq
# 配套文档：同目录 README.md
#####################################################################

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------- 默认配置（可用环境变量 / .env 覆盖） ----------------
ENV_FILE="${SCRIPT_DIR}/.env"

# 注意：下面这些是"叶子"配置，可以在 .env 里覆盖；
# 派生量（REFRESH_INTERVAL / STATE_FILE / LOCK_DIR）在 load_env 之后才算，
# 否则 .env 里的 STATE_DIR / REFRESH_INTERVAL_DAYS 不会生效。
STATE_DIR="${STATE_DIR:-${HOME}/.local/state/token-refresh}"
STATE_FILE=""
LOCK_DIR=""

REFRESH_INTERVAL_DAYS="${REFRESH_INTERVAL_DAYS:-10}"
REFRESH_INTERVAL=0
SKEW_SECONDS="${SKEW_SECONDS:-300}"
MAX_RETRIES="${MAX_RETRIES:-3}"
RETRY_BASE_DELAY="${RETRY_BASE_DELAY:-2}"
HTTP_TIMEOUT="${HTTP_TIMEOUT:-15}"

TOKEN_URL="${TOKEN_URL:-}"
HEALTH_URL="${HEALTH_URL:-}"
TOKEN_FIELD="${TOKEN_FIELD:-.access_token // .token // .jwt}"
REFRESH_FIELD="${REFRESH_FIELD:-.refresh_token // empty}"
EXPIRES_FIELD="${EXPIRES_FIELD:-.expires_in // .expire_seconds}"

FORCE=0
SHOW_STATUS=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# 日志一律写 stderr：stdout 只用来输出数据（比如 token 接口的响应），
# 否则调用方用 $(...) 捕获时会连日志一起吞进去。
log_info()  { printf "%b[INFO]%b %s\n"  "${GREEN}" "${NC}" "$*" >&2; }
log_warn()  { printf "%b[WARN]%b %s\n"  "${YELLOW}" "${NC}" "$*" >&2; }
log_error() { printf "%b[ERROR]%b %s\n" "${RED}" "${NC}" "$*" >&2; }

show_help() {
    cat << EOF
用法: $0 [OPTIONS]

选项:
    -f, --force        强制刷新
    -s, --status       打印当前状态
    -e, --env FILE     环境变量文件 (默认 ${ENV_FILE})
    -h, --help         本帮助

环境变量（写在 .env 里）:
    TOKEN_URL                 换取 token 的接口地址（必填）
    HEALTH_URL                健康检查地址（可选，刷新后校验）
    REFRESH_INTERVAL_DAYS     刷新周期，天（默认 10）
    SKEW_SECONDS              到期前多少秒进入刷新窗口（默认 300）
    STATE_DIR                 状态目录（默认 ~/.local/state/token-refresh）
    API_USERNAME/API_PASSWORD bootstrap 兜底凭据（可选）
    TOKEN_HEADER/TOKEN_PREFIX 健康检查用的请求头，默认 Authorization / Bearer
EOF
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -f|--force)  FORCE=1; shift ;;
            -s|--status) SHOW_STATUS=1; shift ;;
            -e|--env)    ENV_FILE="$2"; shift 2 ;;
            -h|--help)   show_help; exit 0 ;;
            *) log_error "未知参数: $1"; show_help; exit 1 ;;
        esac
    done
}

load_env() {
    if [ -f "${ENV_FILE}" ]; then
        set -a
        # shellcheck disable=SC1090
        source "${ENV_FILE}"
        set +a
        log_info "已加载环境变量文件: ${ENV_FILE}"
    else
        log_warn "环境变量文件不存在: ${ENV_FILE}"
    fi
}

# 载入 .env 之后重新计算派生配置
apply_derived_config() {
    REFRESH_INTERVAL=$((REFRESH_INTERVAL_DAYS * 86400))
    STATE_FILE="${STATE_FILE:-${STATE_DIR}/token.json}"
    LOCK_DIR="${LOCK_DIR:-${STATE_DIR}/refresh.lock}"
}

require_cmd() {
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || { log_error "缺少依赖: $c"; exit 1; }
    done
}

# token 指纹：只暴露 8 位哈希，日志里不出现明文
fingerprint() {
    if [ -z "${1:-}" ]; then echo "<empty>"; return; fi
    printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-8 \
        || printf '%s' "$1" | sha256sum | cut -c1-8
}

# base64url 解码（兼容 macOS / Linux）
b64url_decode() {
    local s="$1"
    s="${s//-/+}"
    s="${s//_//}"
    case $(( ${#s} % 4 )) in
        2) s="${s}==" ;;
        3) s="${s}=" ;;
    esac
    printf '%s' "$s" | base64 -D 2>/dev/null || printf '%s' "$s" | base64 -d 2>/dev/null
}

# 从 JWT payload 里取 exp（不验签，只用于判断到期）
jwt_exp() {
    local payload
    payload="$(printf '%s' "$1" | cut -d. -f2)"
    [ -z "${payload}" ] && return 1
    b64url_decode "${payload}" | jq -r '.exp // empty' 2>/dev/null
}

# ---------------- 并发锁（mkdir 原子性，macOS 没有 flock） ----------------
acquire_lock() {
    mkdir -p "${STATE_DIR}"
    chmod 700 "${STATE_DIR}" 2>/dev/null || true
    local tries=0 pid=""
    while ! mkdir "${LOCK_DIR}" 2>/dev/null; do
        pid=""
        [ -f "${LOCK_DIR}/pid" ] && pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
        # 进程已不存在，或锁目录里根本没有 pid 文件（上次崩在两步之间）-> 视为残留锁
        if [ -z "${pid}" ] || ! kill -0 "${pid}" 2>/dev/null; then
            log_warn "清理残留锁 (pid=${pid:-unknown})"
            rm -rf "${LOCK_DIR}"
            continue
        fi
        tries=$((tries + 1))
        if [ "${tries}" -gt 60 ]; then
            log_error "等待锁超时（另一个实例可能正在刷新）"
            exit 1
        fi
        sleep 1
    done
    echo $$ > "${LOCK_DIR}/pid"
    trap 'rm -rf "${LOCK_DIR}"' EXIT INT TERM
}

# ---------------- 状态读写 ----------------
state_exists() { [ -f "${STATE_FILE}" ]; }

read_state() {
    if state_exists; then
        jq -c '.' "${STATE_FILE}" 2>/dev/null || echo ""
    else
        echo ""
    fi
}

write_state() {
    # $1=token $2=refresh_token $3=expires_at $4=generation
    local token="$1" rtoken="$2" expires_at="$3" generation="$4"
    local now tmp
    now=$(date +%s)
    mkdir -p "${STATE_DIR}"
    chmod 700 "${STATE_DIR}" 2>/dev/null || true

    # 保留上一代，方便回滚
    if state_exists; then
        cp -f "${STATE_FILE}" "${STATE_FILE}.bak" 2>/dev/null || true
        chmod 600 "${STATE_FILE}.bak" 2>/dev/null || true
    fi

    tmp="$(mktemp "${STATE_DIR}/.token.XXXXXX")"
    chmod 600 "${tmp}"
    jq -n \
        --arg  t "${token}" \
        --arg  rt "${rtoken}" \
        --arg  fp "$(fingerprint "${token}")" \
        --argjson ea "${expires_at:-null}" \
        --argjson gen "${generation}" \
        --argjson now "${now}" \
        '{access_token: $t,
          refresh_token: (if $rt == "" then null else $rt end),
          issued_at: $now,
          expires_at: $ea,
          last_refresh_at: $now,
          generation: $gen,
          token_fingerprint: $fp}' > "${tmp}"
    mv -f "${tmp}" "${STATE_FILE}"      # 同目录 rename，原子替换
    log_info "状态已写入: ${STATE_FILE}"
}

# ---------------- 刷新判定 ----------------
# 返回 0 = 需要刷新；1 = 不需要
needs_refresh() {
    local state="$1" now last exp remain
    now=$(date +%s)

    [ -z "${state}" ] && { log_info "无本地 token，需要 bootstrap"; return 0; }

    last=$(printf '%s' "${state}" | jq -r '.last_refresh_at // 0')
    exp=$(printf '%s' "${state}" | jq -r '.expires_at // 0')

    if [ "${exp}" -eq 0 ] 2>/dev/null; then
        local tok e
        tok=$(printf '%s' "${state}" | jq -r '.access_token // empty')
        e=$(jwt_exp "${tok}" || true)
        [ -n "${e}" ] && exp="$e"
    fi

    if [ "${exp}" -gt 0 ] 2>/dev/null; then
        remain=$((exp - now))
        if [ "${remain}" -le "${SKEW_SECONDS}" ]; then
            log_info "token 剩余 ${remain}s，进入安全窗口(${SKEW_SECONDS}s)，需要刷新"
            return 0
        fi
    fi

    if [ $((now - last)) -ge "${REFRESH_INTERVAL}" ]; then
        log_info "距上次刷新已 $((now - last))s，达到周期 ${REFRESH_INTERVAL}s，需要刷新"
        return 0
    fi

    log_info "未到刷新点（距下次刷新还有 $((REFRESH_INTERVAL - (now - last)))s）"
    return 1
}

# ---------------- 调用 token 接口 ----------------
# $1 = json body；响应体输出到 stdout
call_token_api() {
    local body="$1" response http_code
    response=$(curl --silent --show-error --max-time "${HTTP_TIMEOUT}" \
        --write-out "\n%{http_code}" \
        --request POST \
        --header "Content-Type: application/json" \
        --header "Accept: application/json" \
        --data "${body}" \
        "${TOKEN_URL}" 2>&1) || {
            log_error "请求 token 接口失败"
            return 1
        }
    http_code=$(printf '%s' "${response}" | tail -n1)
    response=$(printf '%s' "${response}" | sed '$d')

    if [ "${http_code}" -lt 200 ] || [ "${http_code}" -ge 300 ]; then
        log_error "token 接口返回 HTTP ${http_code}: ${response}"
        return 1
    fi
    printf '%s' "${response}"
}

# 健康检查（可选）
health_check() {
    local token="$1" code
    [ -z "${HEALTH_URL}" ] && return 0
    code=$(curl --silent --output /dev/null --max-time "${HTTP_TIMEOUT}" \
        --write-out "%{http_code}" \
        --header "${TOKEN_HEADER:-Authorization}: ${TOKEN_PREFIX:-Bearer} ${token}" \
        "${HEALTH_URL}" 2>/dev/null || echo 000)
    if [ "${code}" -ge 200 ] && [ "${code}" -lt 300 ]; then
        return 0
    fi
    log_error "健康检查失败 (HTTP ${code})"
    return 1
}

# bootstrap：用长期凭据换第一个 token
bootstrap_login() {
    local resp=""
    if [ -n "${API_USERNAME:-}" ] && [ -n "${API_PASSWORD:-}" ]; then
        log_info "使用 bootstrap 凭据换取 token"
        resp=$(call_token_api "$(jq -n --arg u "${API_USERNAME}" --arg p "${API_PASSWORD}" \
            '{input_token_state:{token_type:"CREDENTIAL",username:$u,password:$p},
              output_token_status:{token_type:"JWT"}}')" || true)
    else
        log_warn "未配置 bootstrap 凭据 (API_USERNAME / API_PASSWORD)"
    fi
    printf '%s' "${resp}"
}

# 执行一次刷新（带重试）
do_refresh() {
    local state="$1" attempt=1 delay resp token new_refresh expires_in expires_at generation old_token rtoken

    old_token=$(printf '%s' "${state}" | jq -r '.access_token // empty')
    generation=$(( $(printf '%s' "${state}" | jq -r '.generation // 0') + 1 ))
    rtoken=$(printf '%s' "${state}" | jq -r '.refresh_token // empty')

    while [ "${attempt}" -le "${MAX_RETRIES}" ]; do
        if [ -n "${rtoken}" ]; then
            log_info "用 refresh_token 换取新 token (fp=$(fingerprint "${rtoken}"))"
            resp=$(call_token_api "$(jq -n --arg rt "${rtoken}" \
                '{grant_type:"refresh_token", refresh_token:$rt}')" || true)
            if [ -z "${resp}" ]; then
                log_warn "refresh 路径失败，尝试 bootstrap 兜底"
                resp=$(bootstrap_login || true)
            fi
        else
            resp=$(bootstrap_login || true)
        fi

        if [ -n "${resp}" ]; then
            token=$(printf '%s' "${resp}" | jq -r "${TOKEN_FIELD} // empty")
            if [ -n "${token}" ] && [ "${token}" != "null" ]; then
                new_refresh=$(printf '%s' "${resp}" | jq -r "${REFRESH_FIELD} // empty")
                [ "${new_refresh}" = "null" ] && new_refresh=""
                expires_in=$(printf '%s' "${resp}" | jq -r "${EXPIRES_FIELD} // empty")
                expires_at=""
                if [ -n "${expires_in}" ] && [ "${expires_in}" != "null" ]; then
                    expires_at=$(( $(date +%s) + expires_in ))
                fi
                local jexp
                jexp=$(jwt_exp "${token}" || true)
                [ -n "${jexp}" ] && expires_at="$jexp"

                if [ "${token}" = "${old_token}" ]; then
                    log_warn "服务端返回相同 token，跳过落盘"
                    return 0
                fi
                if ! health_check "${token}"; then
                    log_error "新 token 校验失败，保留旧 token，不落盘"
                    return 1
                fi
                write_state "${token}" "${new_refresh}" "${expires_at}" "${generation}"
                log_info "刷新成功 fp=$(fingerprint "${token}") generation=${generation} expires_at=${expires_at:-unknown}"
                return 0
            fi
            log_error "响应中没有 token 字段"
        fi

        attempt=$((attempt + 1))
        [ "${attempt}" -gt "${MAX_RETRIES}" ] && break
        delay=$((RETRY_BASE_DELAY * (2 ** (attempt - 2))))
        log_warn "${delay}s 后重试 (${attempt}/${MAX_RETRIES})"
        sleep "${delay}"
    done

    log_error "刷新失败（已重试 ${MAX_RETRIES} 次）"
    return 1
}

print_status() {
    local state exp remain
    state=$(read_state)
    if [ -z "${state}" ]; then
        echo "无本地 token (state file: ${STATE_FILE})"
        return 1
    fi
    exp=$(printf '%s' "${state}" | jq -r '.expires_at // 0')
    remain=""
    if [ "${exp}" -gt 0 ] 2>/dev/null; then remain=$((exp - $(date +%s))); fi
    printf '%s' "${state}" | jq --arg remain "${remain}" --arg file "${STATE_FILE}" \
        '{state_file: $file,
          access_token_prefix: (.access_token[0:6]),
          last_refresh_at: .last_refresh_at,
          expires_at: .expires_at,
          seconds_remaining: ($remain | tonumber?),
          generation: .generation}'
}

main() {
    parse_args "$@"
    require_cmd curl jq

    load_env
    apply_derived_config
    [ -z "${TOKEN_URL}" ] && { log_error "未配置 TOKEN_URL"; exit 2; }

    if [ "${SHOW_STATUS}" -eq 1 ]; then
        print_status
        exit $?
    fi

    acquire_lock

    local state
    state=$(read_state)

    if [ "${FORCE}" -eq 0 ]; then
        if ! needs_refresh "${state}"; then
            exit 0
        fi
    else
        log_info "强制刷新"
    fi

    do_refresh "${state}"
}

main "$@"
