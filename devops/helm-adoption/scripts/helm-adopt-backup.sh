#!/usr/bin/env bash
# helm-adopt-backup.sh —— 接管前备份（只读集群，写本地目录）
#
# 产出（默认 ./helm-adopt-backup-<ns>-<时间戳>/）：
#   meta.env                     本次备份的元信息（ns / release / helm 版本 / context / server 版本）
#   manifests/<Kind>__<name>.yaml  清理过的对象清单（去掉 resourceVersion/uid/managedFields/status → 可直接 kubectl apply 恢复）
#   raw/<Kind>__<name>.yaml         kubectl 原样输出（留证 / 归档）
#   content/<kind>-<name>.json     ConfigMap.data / Secret.data 的原始内容（内容型资源的"真相来源"）
#   inventory.tsv                  Kind<TAB>Name<TAB>managed-by<TAB>release-name<TAB>release-namespace
#
# 用法示例：
#   scripts/helm-adopt-backup.sh -n myapp-ns -r myapp
#   scripts/helm-adopt-backup.sh -n myapp-ns -r myapp --out /tmp/backups --kinds deploy,svc,cm,secret
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-backup.sh —— 接管前备份

用法:
  helm-adopt-backup.sh -n NAMESPACE [-r RELEASE] [选项]

必填:
  -n, --namespace NS     命名空间

选项:
  -r, --release NAME     期望接管的 release 名（只写进 meta.env，方便后续脚本引用）
  -o, --out DIR          备份根目录（默认当前目录）；实际目录为 <DIR>/helm-adopt-backup-<ns>-<时间戳>/
      --kinds LIST       要备份的资源类型（默认 deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding）
  -l, --selector SEL     只备份带该 label 选择器的对象
      --no-secrets       不导出 Secret 的 data（只留 manifests 里的 yaml）
      --with-cluster     额外导出 CRD 与集群级对象（量可能很大）
  -h, --help             显示本帮助

退出码: 0 成功；1 失败

说明:
  * ConfigMap / Secret 内容是"接管时最容易被 chart 覆盖"的部分，本脚本把它们单独导成 json —— 这是 docs/05 阶段 2.3。
  * 备份的意义是"逐字段比对 + 手工回退"，不是 Helm 回滚（Helm 的 rollback 回不到接管前）。
  * 恢复/回退用 scripts/helm-adopt-rollback.sh。
EOF
}

NS=""; RELEASE=""; OUT_ROOT="."; SELECTOR=""; NO_SECRETS=0; WITH_CLUSTER=0
KINDS="deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding"

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -o|--out) OUT_ROOT="${2:-}"; shift 2 ;;
    --kinds) KINDS="${2:-}"; shift 2 ;;
    -l|--selector) SELECTOR="${2:-}"; shift 2 ;;
    --no-secrets) NO_SECRETS=1; shift ;;
    --with-cluster) WITH_CLUSTER=1; shift ;;
    *) echo "未知参数：$1（用 --help 看用法）" >&2; exit 2 ;;
  esac
done
[ -n "$NS" ] || { usage >&2; exit 2; }

require_cmd kubectl
require_cmd helm
require_yq_v4
kube_reachable || die "集群不可达；先检查 kubeconfig / context"
kubectl get namespace "$NS" >/dev/null 2>&1 || die "命名空间不存在：$NS"

TS=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="$OUT_ROOT/helm-adopt-backup-${NS}-${TS}"
mkdir -p "$BACKUP_DIR/manifests" "$BACKUP_DIR/raw" "$BACKUP_DIR/content"

step "备份目标：$BACKUP_DIR"

# ---------- meta ----------
{
  echo "NAMESPACE=$NS"
  echo "RELEASE=$RELEASE"
  echo "TIMESTAMP=$TS"
  echo "HELM_VERSION=$(helm version --short 2>/dev/null || true)"
  echo "KUBE_CONTEXT=$(kubectl config current-context 2>/dev/null || true)"
  echo "SERVER_VERSION=$(kubectl get --raw=/version 2>/dev/null | (yq -r '.gitVersion' 2>/dev/null || cat) | head -1)"
  echo "KINDS=$KINDS"
  echo "SELECTOR=$SELECTOR"
} > "$BACKUP_DIR/meta.env"

# ---------- 对象清单 ----------
if [ -n "$SELECTOR" ]; then
  kubectl get "$KINDS" -n "$NS" -l "$SELECTOR" -o name 2>/dev/null | sort > "$BACKUP_DIR/.objs" || true
else
  kubectl get "$KINDS" -n "$NS" -o name 2>/dev/null | sort > "$BACKUP_DIR/.objs" || true
fi

printf 'Kind\tName\tmanaged-by\trelease-name\trelease-namespace\n' > "$BACKUP_DIR/inventory.tsv"
N_OBJ=0

while IFS= read -r res; do
  [ -n "$res" ] || continue
  jo=$(kubectl get "$res" -n "$NS" -o json 2>/dev/null) || continue
  kind=$(printf '%s' "$jo" | yq -r '.kind // ""' 2>/dev/null)
  name=$(printf '%s' "$jo" | yq -r '.metadata.name // ""' 2>/dev/null)
  [ -n "$kind" ] && [ -n "$name" ] || continue
  base="${kind}__${name}"

  # raw：原样留证
  kubectl get "$res" -n "$NS" -o yaml > "$BACKUP_DIR/raw/$base.yaml" 2>/dev/null || true

  # manifests：清理集群专属字段，得到可直接 kubectl apply 的版本
  yq 'del(.metadata.creationTimestamp, .metadata.resourceVersion, .metadata.uid, .metadata.generation, .metadata.managedFields, .metadata.selfLink, .status)' \
    "$BACKUP_DIR/raw/$base.yaml" > "$BACKUP_DIR/manifests/$base.yaml" 2>/dev/null || cp "$BACKUP_DIR/raw/$base.yaml" "$BACKUP_DIR/manifests/$base.yaml"

  # inventory
  mb=$(printf '%s' "$jo" | yq -r '.metadata.labels."app.kubernetes.io/managed-by" // ""' 2>/dev/null)
  rn=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-name" // ""' 2>/dev/null)
  rns=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-namespace" // ""' 2>/dev/null)
  printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$name" "${mb:--}" "${rn:--}" "${rns:--}" >> "$BACKUP_DIR/inventory.tsv"

  # 内容型资源：单独导出 data
  case "$kind" in
    ConfigMap)
      kubectl get "$res" -n "$NS" -o jsonpath='{.data}' > "$BACKUP_DIR/content/configmap-${name}.json" 2>/dev/null || true
      kubectl get "$res" -n "$NS" -o jsonpath='{.binaryData}' > "$BACKUP_DIR/content/configmap-${name}.binaryData.json" 2>/dev/null || true
      ;;
    Secret)
      if [ "$NO_SECRETS" = 0 ]; then
        kubectl get "$res" -n "$NS" -o jsonpath='{.data}' > "$BACKUP_DIR/content/secret-${name}.b64.json" 2>/dev/null || true
      fi
      ;;
  esac
  N_OBJ=$((N_OBJ + 1))
done < "$BACKUP_DIR/.objs"
rm -f "$BACKUP_DIR/.objs"

if [ "$WITH_CLUSTER" = 1 ]; then
  info "导出 CRD / 集群级对象 …"
  kubectl get crd -o yaml > "$BACKUP_DIR/raw/cluster-crds.yaml" 2>/dev/null || true
  kubectl get clusterrole,clusterrolebinding -o yaml > "$BACKUP_DIR/raw/cluster-rbac.yaml" 2>/dev/null || true
fi

step "备份完成"
info "对象数：$N_OBJ"
info "位置：  $BACKUP_DIR"
info "  manifests/  干净的恢复清单（kubectl apply -f 用）"
info "  raw/        原样输出"
info "  content/    ConfigMap / Secret 的 data 原始内容"
info "  inventory.tsv  归属状态表"
echo
info "下一步："
info "  # 接管前字段级对比（离线，用备份做 live 来源）"
info "  scripts/helm-adopt-render-diff.sh -r ${RELEASE:-<release>} -c <chart> -n $NS --live-dir $BACKUP_DIR/manifests"
info "  # 接管后验收（会对比这份备份，确认'除归属标记外无改动'）"
info "  scripts/helm-adopt-verify.sh -r ${RELEASE:-<release>} -c <chart> -n $NS --backup-dir $BACKUP_DIR"
info "  # 需要回退时"
info "  scripts/helm-adopt-rollback.sh -r ${RELEASE:-<release>} -n $NS --backup-dir $BACKUP_DIR --apply"
