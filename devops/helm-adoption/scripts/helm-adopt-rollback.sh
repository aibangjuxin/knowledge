#!/usr/bin/env bash
# helm-adopt-rollback.sh —— 接管后"回到 kubectl 时代"的回退（默认安全模式：不删对象、不碰 PVC）
#
# 为什么不用 docs 旧版"删对象 → helm uninstall → kubectl apply"：
#   * 删 PVC / 删 StatefulSet 再重建 = 数据丢失风险 + 业务中断（README 的约束是"数据卷不能丢、服务不能中断"）
#   * helm uninstall 会按 manifest 删掉所有被管对象
#
# 安全模式做三件事（都不删业务对象）：
#   1) kubectl apply 备份里的 manifests/ → 把字段恢复成接管前的样子（对象原地更新，Pod 不会被重建，除非模板变了）
#   2) 去掉这些对象上的 Helm 归属三件套（managed-by / release-name / release-namespace）
#   3) 删掉 Helm 的 release 记录 Secret（owner=helm,name=<release>）→ Helm 不再"认领"这套对象
#
# 另有 --hard 模式（旧办法：删对象→删记录→kubectl apply），会中断业务，仅在无状态资源上考虑。
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-rollback.sh —— 接管后回退到"Helm 不管这些对象"的状态

用法:
  helm-adopt-rollback.sh -r RELEASE -n NAMESPACE --backup-dir DIR [--apply] [选项]

必填:
  -r, --release NAME     release 名
  -n, --namespace NS     命名空间
      --backup-dir DIR   接管前备份目录（helm-adopt-backup.sh 的产物，需含 manifests/）

选项:
      --apply            真正执行（默认只打印计划）
      --yes              跳过交互确认
      --hard             旧式回退：先删对象再重建（⚠ 会中断业务，PVC 可能丢数据）。默认不用
      --keep-release     只恢复对象 + 去标记，不删 release 记录（归档留证用）
  -h, --help             显示本帮助

回退后状态:
  * 对象：字段回到备份时的样子；不再带 Helm 归属标记
  * Helm：release 记录被删 → helm list 看不到该 release；之后可以重新接管
  * 注意：Helm rollback 回不到接管前（revision 1 = 接管后的状态），只能用备份回退

退出码: 0 成功；1 失败
EOF
}

RELEASE=""; NS=""; BACKUP_DIR=""; APPLY=0; YES=0; HARD=0; KEEP_RELEASE=0

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --yes) YES=1; shift ;;
    --hard) HARD=1; shift ;;
    --keep-release) KEEP_RELEASE=1; shift ;;
    *) echo "未知参数：$1（用 --help 看帮助）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }
[ -n "$BACKUP_DIR" ] || { usage >&2; exit 2; }

require_cmd kubectl
require_cmd helm
require_yq_v4
kube_reachable || die "集群不可达"
kubectl get namespace "$NS" >/dev/null 2>&1 || die "命名空间不存在：$NS"
[ -d "$BACKUP_DIR/manifests" ] || die "备份目录缺少 manifests/：$BACKUP_DIR"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-rollback.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# ---------- 1. 备份里的对象 ----------
step "1. 备份里的对象（$BACKUP_DIR/manifests）"
: > "$TMP/backup-objs.txt"
for bf in "$BACKUP_DIR/manifests"/*.yaml "$BACKUP_DIR/manifests"/*.yml; do
  [ -f "$bf" ] || continue
  k=$(yq_get "$bf" '.kind'); n=$(yq_get "$bf" '.metadata.name')
  [ -n "$k" ] && [ -n "$n" ] || continue
  printf '%s/%s\n' "$k" "$n" >> "$TMP/backup-objs.txt"
  if kubectl get "$k/$n" -n "$NS" >/dev/null 2>&1; then
    printf '  [存在] %s/%s\n' "$k" "$n"
  else
    printf '  %s[缺失]%s %s/%s （apply 时会重建；如果是 PVC/StatefulSet 需人工确认数据）\n' "$C_YELLOW" "$C_RESET" "$k" "$n"
  fi
done

# ---------- 2. Helm release 记录里"多出来"的对象 ----------
step "2. Helm release 记录里、但备份里没有的对象（接管期间 Helm 新建/渲染的）"
EXTRA="$TMP/extra.txt"; : > "$EXTRA"
if helm_list_all -n "$NS" -o json 2>/dev/null | yq -r '.[] | select(.name=="'"$RELEASE"'") | .name' 2>/dev/null | grep -q .; then
  helm get manifest "$RELEASE" -n "$NS" > "$TMP/rel-manifest.yaml" 2>/dev/null || true
  split_yaml "$TMP/rel-manifest.yaml" "$TMP/rel"
  for rf in "$TMP/rel"/*.yml; do
    [ -f "$rf" ] || continue
    k=$(yq_get "$rf" '.kind'); n=$(yq_get "$rf" '.metadata.name')
    if ! grep -qx "$k/$n" "$TMP/backup-objs.txt"; then
      printf '%s/%s\n' "$k" "$n" >> "$EXTRA"
    fi
  done
fi
if [ -s "$EXTRA" ]; then
  warn "以下对象在 Helm 记录里但不在备份里 —— 回退后它们会变成孤儿（要留还是要删由你决定）："
  sed 's/^/    - /' "$EXTRA"
else
  ok "没有多出来的对象"
fi

# ---------- 3. 计划 ----------
step "3. 回退计划（$([ "$HARD" = 1 ] && echo 'hard 模式 ⚠' || echo '安全模式（不删对象）')）"
if [ "$HARD" = 1 ]; then
  cat <<EOF
  ⚠ --hard 模式会：
      a) kubectl delete 备份里的每一个对象（PVC / StatefulSet 可能丢数据、业务中断）
      b) 删除 Helm release 记录
      c) kubectl apply 备份 manifests 重建对象
  仅适用于"无状态、可重建"的资源。
EOF
  info "  [1] kubectl delete <备份里的对象> -n $NS"
  info "  [2] 删除 release 记录 Secret（owner=helm,name=$RELEASE）"
  info "  [3] kubectl apply -f $BACKUP_DIR/manifests"
else
  info "  [1] kubectl apply -f $BACKUP_DIR/manifests        # 原地恢复字段（不删对象；PVC 数据不动）"
  info "  [2] 去掉备份里每个对象上的 Helm 归属标记（label + 2 个 annotation）"
  if [ "$KEEP_RELEASE" = 1 ]; then
    info "  [3] 保留 release 记录（--keep-release）"
  else
    info "  [3] kubectl delete secret -n $NS -l owner=helm,name=$RELEASE   # 删除 release 记录"
  fi
  info "      （若 HELM_DRIVER=configmap/sql，请自行清理对应存储）"
fi

if [ "$APPLY" != 1 ]; then
  step "未加 --apply：只打印计划（没有写任何东西）"
  exit 0
fi

if [ "$YES" != 1 ]; then
  printf '确认执行回退？(yes/NO) '
  read -r ans
  [ "$ans" = "yes" ] || { info "已取消"; exit 0; }
fi

# ---------- 4. 执行 ----------
step "4. 执行回退"

if [ "$HARD" = 1 ]; then
  while IFS= read -r obj; do
    [ -n "$obj" ] || continue
    kubectl delete "$obj" -n "$NS" --ignore-not-found --wait=true >/dev/null 2>&1 || warn "删除失败 $obj"
  done < "$TMP/backup-objs.txt"
  ok "已删除备份里的对象"
fi

# 先 apply 恢复字段（安全模式：原地更新；hard 模式：重建）
if kubectl apply -f "$BACKUP_DIR/manifests" > "$TMP/apply.log" 2>&1; then
  ok "kubectl apply 备份 manifests 成功"
else
  err "kubectl apply 备份 manifests 失败："
  tail -10 "$TMP/apply.log" | sed 's/^/    /' >&2
  exit 1
fi

# 去 Helm 归属标记
while IFS= read -r obj; do
  [ -n "$obj" ] || continue
  kubectl label "$obj" -n "$NS" app.kubernetes.io/managed-by- >/dev/null 2>&1 || true
  kubectl annotate "$obj" -n "$NS" meta.helm.sh/release-name- meta.helm.sh/release-namespace- >/dev/null 2>&1 || true
done < "$TMP/backup-objs.txt"
ok "已去掉 Helm 归属标记"

# 删 release 记录
if [ "$KEEP_RELEASE" != 1 ]; then
  if kubectl delete secret -n "$NS" -l "owner=helm,name=$RELEASE" >/dev/null 2>&1; then
    ok "已删除 release 记录 Secret（owner=helm,name=$RELEASE）"
  else
    warn "删除 release 记录 Secret 失败（可能本来就不存在）"
  fi
fi

# ---------- 5. 复查 ----------
step "5. 复查"
info "helm list（应看不到 $RELEASE，除非 --keep-release）："
helm_list_all -n "$NS" 2>&1 | sed 's/^/    /' || true
while IFS= read -r obj; do
  [ -n "$obj" ] || continue
  if kubectl get "$obj" -n "$NS" >/dev/null 2>&1; then
    mb=$(kubectl get "$obj" -n "$NS" -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by}' 2>/dev/null || true)
    if [ -z "$mb" ]; then ok "$obj 存在，已无 managed-by 标记"
    else err "$obj 仍带 managed-by=$mb"; fi
  else
    err "$obj 不存在"
  fi
done < "$TMP/backup-objs.txt"

if [ -s "$EXTRA" ]; then
  warn "别忘了处理孤儿对象（见步骤 2 的清单）：它们仍在集群里，但既不属于 Helm 也不在备份里"
fi

summary_exit || exit 1
step "完成"
info "现在可以重新走了：scripts/helm-adopt-preflight.sh -r $RELEASE -n $NS"
