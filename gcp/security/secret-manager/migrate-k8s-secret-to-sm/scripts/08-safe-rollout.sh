#!/usr/bin/env bash
# 08-safe-rollout.sh
# 批量灰度滚动: 逐个 rollout, 失败自动回滚, 观察窗口内检查 Pod 健康。
# 适用于"上百条 API 分批发布"的场景, 避免一次性重建大量 Pod 触发 GSM access 配额与雪崩。
#
# 批次清单 CSV (表头):
#   namespace,kind,name
#   kind: deployment | statefulset | daemonset
#
# 用法:
#   ./08-safe-rollout.sh -f batch.csv [--observe 300] [--timeout 600] [--dry-run]
#
#   --observe  观察窗口秒数 (默认 300)
#   --timeout  单个 rollout 等待超时秒数 (默认 600)
#   --dry-run  只打印将要执行的动作
#
# 退出码: 0 = 全部成功; 1 = 有失败(已自动回滚)
set -uo pipefail

BATCH=""; OBSERVE=300; TIMEOUT=600; DRYRUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -f|--batch) BATCH="$2"; shift 2 ;;
    --observe) OBSERVE="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --dry-run) DRYRUN=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

[[ -n "$BATCH" && -f "$BATCH" ]] || { echo "batch csv not found: $BATCH" >&2; exit 1; }
command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }

TOTAL=0; OK=0; FAILED=0; ROLLEDBACK=0

while IFS=, read -r NS KIND NAME; do
  NS=$(echo "$NS" | tr -d '\r' | tr -d '"')
  KIND=$(echo "$KIND" | tr -d '\r' | tr -d '"')
  NAME=$(echo "$NAME" | tr -d '\r' | tr -d '"')
  [[ -z "$KIND" || -z "$NAME" ]] && continue
  [[ "$KIND" == "#"* ]] && continue
  case "$KIND" in
    deployment) KIND=deployment ;;
    statefulset) KIND=statefulset ;;
    daemonset) KIND=daemonset ;;
    *) echo "跳过不支持的 kind: $KIND"; continue ;;
  esac

  TOTAL=$((TOTAL+1))
  echo ""
  echo "----- [$TOTAL] $KIND/$NAME (ns=$NS)"

  if [[ $DRYRUN -eq 1 ]]; then
    echo "  DRY-RUN: kubectl rollout restart $KIND/$NAME -n $NS"
    continue
  fi

  # 记录回滚点
  REV=$(kubectl get "$KIND" "$NAME" -n "$NS" -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}' 2>/dev/null || echo "")

  kubectl rollout restart "$KIND/$NAME" -n "$NS" >/dev/null 2>&1

  if kubectl rollout status "$KIND/$NAME" -n "$NS" --timeout="${TIMEOUT}s" >/dev/null 2>&1; then
    echo "  rollout OK, 观察 ${OBSERVE}s ..."
    sleep "$OBSERVE"
    NOTREADY=$(kubectl get pods -n "$NS" -l "" -o json 2>/dev/null | jq -r '[.items[] | select(.metadata.ownerReferences[]?.name=="'"$NAME"'") | select([.status.conditions[]? | select(.type=="Ready" and .status!="True")] | length > 0)] | length')
    if [[ "$NOTREADY" -gt 0 ]]; then
      echo "  [WARN] 有 $NOTREADY 个 Pod 未 Ready, 执行回滚"
      kubectl rollout undo "$KIND/$NAME" -n "$NS" >/dev/null 2>&1
      ROLLEDBACK=$((ROLLEDBACK+1))
      FAILED=$((FAILED+1))
    else
      echo "  [OK] 全部 Pod Ready"
      OK=$((OK+1))
    fi
  else
    echo "  [FAIL] rollout 超时/失败, 自动回滚"
    kubectl rollout undo "$KIND/$NAME" -n "$NS" >/dev/null 2>&1
    echo "  已回滚 (原 revision=$REV)"
    ROLLEDBACK=$((ROLLEDBACK+1))
    FAILED=$((FAILED+1))
  fi
done < <(tail -n +2 "$BATCH")

echo ""
echo "汇总: 总数=$TOTAL 成功=$OK 失败=$FAILED (已回滚=$ROLLEDBACK)"
[[ $FAILED -gt 0 ]] && exit 1
exit 0

