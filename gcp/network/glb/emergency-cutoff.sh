#!/usr/bin/env bash
#
# emergency-cutoff.sh - 临时切断 GCP 公网入口（GLB + Cloud Armor）用户流量。
#
# 原理：在**已挂在 backend service 上的** Cloud Armor security policy 里，
#       插入一条 priority 最小的 deny 规则（expression=true），在边缘直接拒绝所有请求。
#       不改 DNS、不改 IP、不改证书、不动后端实例；回滚 = 删掉这一条规则。
#
# 用法：
#   ./emergency-cutoff.sh status  --policy example-armor-policy
#   ./emergency-cutoff.sh block   --policy example-armor-policy [--priority 1] [--action deny-404]
#   ./emergency-cutoff.sh block   --backend-service example-backend-service   # 自动找 policy
#   ./emergency-cutoff.sh unblock --policy example-armor-policy [--priority 1]
#   ./emergency-cutoff.sh block   --policy P --action redirect --redirect-url https://maintenance.example.com/
#
# 选项：
#   --policy NAME        Cloud Armor security policy 名称
#   --backend-service BS backend service 名称（用它反查 policy）
#   --priority N         规则优先级，默认 1（合法范围 0~2147483646；0 = 最高优先级；
#                        2147483647 保留给默认 allow 规则，不能用；同 policy 内 priority 必须唯一）
#   --action ACT         deny-404 | deny-403 | redirect   （默认 deny-404）
#   --redirect-url URL   --action redirect 时必填
#   --project P          项目 ID（默认取 gcloud 当前配置）
#   --dry-run            只打印将要执行的 gcloud 命令
#   --yes                跳过交互确认
#
# 依赖：gcloud（已登录）。仅做 Cloud Armor 规则级别的最小改动。
#
set -euo pipefail

ACTION=""
POLICY=""
BACKEND_SERVICE=""
PRIORITY=1
RULE_ACTION="deny-404"
REDIRECT_URL=""
PROJECT=""
DRY_RUN=0
ASSUME_YES=0
BACKUP_DIR="${BACKUP_DIR:-/tmp/gcp-emergency-cutoff}"

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    status|block|unblock) ACTION="$1"; shift ;;
    --policy) POLICY="$2"; shift 2 ;;
    --backend-service) BACKEND_SERVICE="$2"; shift 2 ;;
    --priority) PRIORITY="$2"; shift 2 ;;
    --action) RULE_ACTION="$2"; shift 2 ;;
    --redirect-url) REDIRECT_URL="$2"; shift 2 ;;
    --project) PROJECT="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

[[ -n "$ACTION" ]] || usage
if [[ -n "$PROJECT" ]]; then export CLOUDSDK_CORE_PROJECT="$PROJECT"; fi

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "[dry-run] gcloud $*"
  else
    gcloud "$@"
  fi
}

# ---------------------------------------------------------------- 解析 policy
if [[ -z "$POLICY" ]]; then
  if [[ -n "$BACKEND_SERVICE" ]]; then
    POLICY=$(gcloud compute backend-services describe "$BACKEND_SERVICE" \
               --format="value(securityPolicy)" 2>/dev/null || true)
    if [[ -z "$POLICY" || "$POLICY" == "None" ]]; then
      echo "ERROR: backend service '$BACKEND_SERVICE' 没有挂 Cloud Armor policy。" >&2
      echo "       需要先 gcloud compute backend-services update $BACKEND_SERVICE --security-policy=<POLICY>" >&2
      exit 2
    fi
    echo "[info] backend service '$BACKEND_SERVICE' -> policy '$POLICY'"
  else
    echo "ERROR: 需要 --policy 或 --backend-service 之一。" >&2
    exit 2
  fi
fi

echo "[info] policy    = $POLICY"
echo "[info] priority  = $PRIORITY"
echo "[info] rule act  = $RULE_ACTION"

# ---------------------------------------------------------------- status
if [[ "$ACTION" == "status" ]]; then
  echo "--- rules in policy '$POLICY' ---"
  gcloud compute security-policies describe "$POLICY" --format=json 2>/dev/null \
    | jq -r '.rules[]? | "priority=\(.priority)\taction=\(.action)\texpression=\(.expression)\tdescription=\(.description // "")"' \
    || echo "(无法读取策略，检查权限或策略名)"
  echo
  echo -n "cutoff rule (priority=$PRIORITY) 是否存在："
  if gcloud compute security-policies describe "$POLICY" --format=json 2>/dev/null \
      | jq -e --argjson p "$PRIORITY" '.rules[]? | select(.priority==$p)' >/dev/null 2>&1; then
    echo "  YES —— 当前处于封锁状态（恢复：unblock）"
  else
    echo "  NO  —— 当前未封锁"
  fi
  exit 0
fi

# ---------------------------------------------------------------- block
if [[ "$ACTION" == "block" ]]; then
  EXISTING=$(gcloud compute security-policies describe "$POLICY" --format=json 2>/dev/null \
              | jq -r --argjson p "$PRIORITY" '.rules[]? | select(.priority==$p) | .expression' || true)
  if [[ -n "$EXISTING" ]]; then
    echo "ERROR: priority=$PRIORITY 已被占用（expression=$EXISTING）。" >&2
    echo "       请换一个还没被占用的 --priority（0 合法且是最高优先级；被保留的是 2147483647）。" >&2
    exit 2
  fi

  echo "[backup] 导出当前策略到 $BACKUP_DIR/"
  mkdir -p "$BACKUP_DIR"
  BACKUP_FILE="$BACKUP_DIR/$POLICY.$(date -u +%Y%m%dT%H%M%SZ).yaml"
  if [[ $DRY_RUN -eq 0 ]]; then
    gcloud compute security-policies export "$POLICY" --file-name="$BACKUP_FILE" --format=yaml
  else
    echo "[dry-run] gcloud compute security-policies export $POLICY --file-name=$BACKUP_FILE --format=yaml"
  fi

  ARGS=(compute security-policies rules create "$PRIORITY"
        --security-policy="$POLICY"
        --action="$RULE_ACTION"
        --expression="true"
        --description="EMERGENCY cutoff $(date -u +%FT%TZ) - remove after incident")
  if [[ "$RULE_ACTION" == "redirect" ]]; then
    [[ -n "$REDIRECT_URL" ]] || { echo "ERROR: --action redirect 需要 --redirect-url" >&2; exit 2; }
    ARGS+=(--redirect-type=302 --redirect-target="$REDIRECT_URL")
  fi

  echo "[action] 创建封锁规则："
  echo "  gcloud ${ARGS[*]}"
  if [[ $ASSUME_YES -eq 0 && $DRY_RUN -eq 0 ]]; then
    read -r -p "确认执行？(yes/no) " ans
    [[ "$ans" == "yes" ]] || { echo "已取消。"; exit 1; }
  fi
  run "${ARGS[@]}"

  echo
  echo "[ok] 已封锁。验证：curl -sI https://app.example.com/ | head -1   # 期望 404"
  echo "[ok] 回滚：$0 unblock --policy $POLICY --priority $PRIORITY --yes"
  exit 0
fi

# ---------------------------------------------------------------- unblock
if [[ "$ACTION" == "unblock" ]]; then
  echo "[action] 删除 priority=$PRIORITY 的封锁规则："
  echo "  gcloud compute security-policies rules delete $PRIORITY --security-policy=$POLICY"
  if [[ $ASSUME_YES -eq 0 && $DRY_RUN -eq 0 ]]; then
    read -r -p "确认执行？(yes/no) " ans
    [[ "$ans" == "yes" ]] || { echo "已取消。"; exit 1; }
  fi
  run compute security-policies rules delete "$PRIORITY" --security-policy="$POLICY"
  echo "[ok] 已解除封锁。验证：curl -sI https://app.example.com/ | head -1   # 期望 200"
  exit 0
fi

usage
