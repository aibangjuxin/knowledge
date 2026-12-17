#!/usr/bin/env bash
# 06-preflight-check.sh
# 迁移前置条件检查 (集群 / 身份 / SPC / IAM / 审计 / 残留)。
#
# 用法:
#   ./06-preflight-check.sh -n my-namespace -c my-cluster -l asia-east1 \
#        -p my-project -k my-app-ksa -s my-secret-name
#
#   -n namespace   目标命名空间 (逗号分隔多个)
#   -c cluster     集群名 (默认当前 context)
#   -l location    集群区域
#   -p project     GSM 所在项目 (用于 gcloud 检查)
#   -k ksa         用于授权检查的 KSA 名称
#   -s secret      用于检查的 GSM Secret 名称
#
# 退出码: 0 = 无 FAIL; 1 = 存在 FAIL
set -uo pipefail

NS="my-namespace"
CLUSTER=""
LOCATION=""
PROJECT=""
KSA=""
SECRET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NS="$2"; shift 2 ;;
    -c|--cluster) CLUSTER="$2"; shift 2 ;;
    -l|--location) LOCATION="$2"; shift 2 ;;
    -p|--project) PROJECT="$2"; shift 2 ;;
    -k|--ksa) KSA="$2"; shift 2 ;;
    -s|--secret) SECRET="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

PASS=0; WARN=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS+1)); }
warn() { echo "  [WARN] $1"; WARN=$((WARN+1)); }
bad()  { echo "  [FAIL] $1"; FAIL=$((FAIL+1)); }

# GKE 版本比较: 用 sort -V 做版本序, 不能用 bash 的 [[ a < b ]] 字符串比较.
# 字符串比较会把 "1.27.9" 判为 >= "1.27.14" (因为 '9' > '1'), 导致低版本集群被误判为达标.
# version_lt A B -> A 的版本序是否小于 B
version_lt() {
  [[ "$1" == "$2" ]] && return 1
  [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]
}

echo "== 1. 集群连通性与版本 =="
if ! kubectl cluster-info >/dev/null 2>&1; then
  bad "kubectl 无法连接集群 (检查 kubeconfig / 当前 context)"
  echo; echo "汇总: PASS=$PASS WARN=$WARN FAIL=$FAIL"; exit 1
fi
ok "kubectl 可连接集群"

DESC_ARGS=(container clusters describe)
[[ -n "$CLUSTER" ]] && DESC_ARGS+=("$CLUSTER")
[[ -n "$LOCATION" ]] && DESC_ARGS+=(--location "$LOCATION")
DESC_ARGS+=(--format=json)

DESC=$(gcloud "${DESC_ARGS[@]}" 2>/dev/null || echo "{}")
VERSION=$(echo "$DESC" | jq -r '.currentMasterVersion // ""')
AUTOPILOT=$(echo "$DESC" | jq -r '.autopilot.enabled // false')
POOL=$(echo "$DESC" | jq -r '.workloadIdentityConfig.workloadPool // ""')
SM_ENABLED=$(echo "$DESC" | jq -r '.secretManagerConfig.enabled // false')
SM_ROTATION=$(echo "$DESC" | jq -r '.secretManagerConfig.rotationConfig.enabled // false')
SM_INTERVAL=$(echo "$DESC" | jq -r '.secretManagerConfig.rotationConfig.rotationInterval // ""')

echo "  cluster=$CLUSTER version=$VERSION autopilot=$AUTOPILOT"
if [[ -z "$VERSION" ]]; then
  warn "无法读取 GKE 版本 (gcloud 无权限?), 请人工确认 >= 1.32.2-gke.1059000"
elif version_lt "$VERSION" "1.32.2-gke.1059000"; then
  if version_lt "$VERSION" "1.27.14-gke.1042001"; then
    bad "GKE 版本 $VERSION 过低: add-on 需 >= 1.27.14-gke.1042001, 自动轮换需 >= 1.32.2-gke.1059000"
  else
    warn "GKE 版本 $VERSION 可用 add-on, 但不支持自动轮换 (需 >= 1.32.2-gke.1059000)"
  fi
else
  ok "GKE 版本 $VERSION 满足 add-on + 自动轮换要求"
fi

echo "== 2. Secret Manager add-on =="
if [[ "$SM_ENABLED" == "true" ]]; then
  ok "add-on 已启用"
  if [[ "$SM_ROTATION" == "true" ]]; then
    ok "自动轮换已启用 (interval=$SM_INTERVAL)"
  else
    warn "自动轮换未启用 (轮换将需改 SPC + 滚动发布)"
  fi
else
  bad "add-on 未启用: gcloud container clusters update $CLUSTER --location $LOCATION --enable-secret-manager --enable-secret-manager-rotation"
fi

echo "== 3. Workload Identity Federation =="
if [[ -n "$POOL" ]]; then
  ok "WI Federation 已启用 (pool=$POOL)"
else
  bad "未检测到 workloadIdentityConfig.workloadPool, Standard 集群需 --workload-pool=PROJECT_ID.svc.id.goog"
fi

echo "== 4. 节点 metadata server (仅 Standard) =="
if [[ "$AUTOPILOT" == "true" ]]; then
  warn "Autopilot 集群: 不要添加 nodeSelector iam.gke.io/gke-metadata-server-enabled"
else
  LABELED=$(kubectl get nodes -o json 2>/dev/null | jq -r '[.items[] | select(.metadata.labels["iam.gke.io/gke-metadata-server-enabled"]=="true")] | length')
  TOTAL=$(kubectl get nodes -o json 2>/dev/null | jq -r '.items | length')
  if [[ "$LABELED" -gt 0 ]]; then
    ok "$LABELED/$TOTAL 节点已启用 metadata server"
    if [[ "$LABELED" -lt "$TOTAL" ]]; then
      warn "仍有 $((TOTAL-LABELED)) 个节点未启用 metadata server, 业务 Pod 不要调度到这些节点"
    fi
  else
    bad "没有节点启用 metadata server: gcloud container node-pools update ... --workload-metadata-config=GCE_METADATA"
  fi
fi

echo "== 5. SecretProviderClass =="
if kubectl get crd secretproviderclasses.secrets-store.csi.x-k8s.io >/dev/null 2>&1; then
  ok "SecretProviderClass CRD 存在"
else
  bad "SecretProviderClass CRD 不存在 (add-on 未安装或 API 未就绪)"
fi
for ns in ${NS//,/ }; do
  SPCS=$(kubectl get secretproviderclasses -n "$ns" -o json 2>/dev/null | jq -r '.items | length')
  if [[ "$SPCS" -gt 0 ]]; then
    BADP=$(kubectl get secretproviderclasses -n "$ns" -o json 2>/dev/null | jq -r '[.items[] | select(.spec.provider != "gke")] | length')
    if [[ "$BADP" -gt 0 ]]; then
      bad "namespace $ns 有 $BADP 个 SPC 的 provider 不是 gke"
    else
      ok "namespace $ns 有 $SPCS 个 SPC (provider=gke)"
    fi
  else
    warn "namespace $ns 没有 SPC"
  fi
done

echo "== 6. 挂载约定检查 =="
BADNODE=$(kubectl get deploy,statefulset,daemonset -A -o json 2>/dev/null | jq -r '[.items[] | select(.spec.template.spec.nodeSelector["iam.gke.io/gke-metadata-server-enabled"] != null)] | length')
if [[ "$BADNODE" -gt 0 ]]; then
  warn "有 $BADNODE 个工作负载设置了 metadata-server nodeSelector (Autopilot 集群需移除)"
else
  ok "未发现 metadata-server nodeSelector"
fi

echo "== 7. GSM 侧 (需要 gcloud + 项目权限) =="
if [[ -n "$PROJECT" ]] && command -v gcloud >/dev/null; then
  if [[ -n "$SECRET" ]]; then
    if gcloud secrets describe "$SECRET" --project="$PROJECT" >/dev/null 2>&1; then
      ok "Secret $SECRET 存在"
      VERSIONS=$(gcloud secrets versions list "$SECRET" --project="$PROJECT" --format='value(name)' 2>/dev/null | wc -l | tr -d ' ')
      if [[ "$VERSIONS" -gt 0 ]]; then
        ok "Secret 有 $VERSIONS 个版本"
      else
        bad "Secret 没有任何版本"
      fi
    else
      bad "Secret $SECRET 不存在"
    fi

    if [[ -n "$KSA" ]]; then
      PN=$(gcloud projects describe "$PROJECT" --format='value(projectNumber)' 2>/dev/null)
      MEMBER="principal://iam.googleapis.com/projects/$PN/locations/global/workloadIdentityPools/$PROJECT.svc.id.goog/subject/ns/$NS/sa/$KSA"
      POLICY=$(gcloud secrets get-iam-policy "$SECRET" --project="$PROJECT" --format=json 2>/dev/null || echo '{"bindings":[]}')
      if echo "$POLICY" | jq -e --arg m "$MEMBER" '.bindings[]? | select(.role=="roles/secretmanager.secretAccessor") | .members[]? | select(.==$m)' >/dev/null 2>&1; then
        ok "KSA $KSA 已获得 secretAccessor"
      else
        bad "KSA $KSA 未获得 secretAccessor (或 principal 用了 project id 而非 project number)"
      fi
      if echo "$POLICY" | jq -e '.bindings[]? | select(.role | test("secretmanager.admin|secretmanager.editor"))' >/dev/null 2>&1; then
        warn "存在 admin/editor 级别的 Secret 绑定, 建议下沉到最小权限"
      fi
      if echo "$POLICY" | jq -e '.bindings[]?.members[]? | select(startswith("deleted:"))' >/dev/null 2>&1; then
        warn "存在已删除主体的残留绑定, 建议清理"
      fi
    fi
  else
    warn "未指定 -s, 跳过 Secret 存在性检查"
  fi

  LOGS=$(gcloud logging read 'protoPayload.methodName="google.cloud.secretmanager.v1.SecretManagerService.AccessSecretVersion"' --project="$PROJECT" --limit=3 --format='value(timestamp)' 2>/dev/null | grep -c . || true)
  if [[ "$LOGS" -gt 0 ]]; then
    ok "Data Access 审计日志可用 (最近读到 $LOGS 条 AccessSecretVersion)"
  else
    warn "未读到 AccessSecretVersion 日志: 请确认已开启 Data Access 日志 (默认关闭)"
  fi
else
  warn "未指定 -p 或无 gcloud, 跳过 GSM 侧检查"
fi

echo "== 8. 残留与集群健康 =="
RESIDUAL=$(kubectl get secrets -A -o json 2>/dev/null | jq -r '[.items[] | select(.type != "kubernetes.io/service-account-token" and .type != "kubernetes.io/dockerconfigjson" and .type != "helm.sh/release.v1")] | length')
echo "  当前承载敏感值的 K8s Secret 数量: $RESIDUAL"
NOTREADY=$(kubectl get pods -A -o json 2>/dev/null | jq -r '[.items[] | select([.status.conditions[]? | select(.type=="Ready" and .status!="True")] | length > 0)] | length')
if [[ "$NOTREADY" -gt 0 ]]; then
  warn "$NOTREADY 个 Pod 非 Ready, 迁移前请先确认集群健康"
else
  ok "所有 Pod 均 Ready"
fi

echo
echo "汇总: PASS=$PASS WARN=$WARN FAIL=$FAIL"
[[ $FAIL -gt 0 ]] && exit 1
exit 0

