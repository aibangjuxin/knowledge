#!/usr/bin/env bash
# 03-verify-migration.sh
# 迁移后校验：残留 K8s Secret、CSI 挂载状态、env 残留、审计日志可用性。
#
# 用法:
#   ./03-verify-migration.sh [-n NAMESPACE] [-p PROJECT_ID] [-o OUTDIR] [--strict]
#   --strict: 存在残留项时返回非 0 退出码 (CI 用)
#
# 依赖: kubectl, jq, gcloud(可选)
set -uo pipefail

NAMESPACE=""
PROJECT=""
OUTDIR="./verify-$(date +%Y%m%d-%H%M%S)"
STRICT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    -p|--project) PROJECT="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    --strict) STRICT=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
command -v jq      >/dev/null || { echo "jq not found" >&2; exit 1; }
mkdir -p "$OUTDIR"

FAIL=0

if [[ -n "$NAMESPACE" ]]; then
  NS_ARG=(-n "$NAMESPACE")
else
  NS_ARG=(-A)
fi

echo "== 1. 检查残留的原生 Kubernetes Secret =="
RESIDUAL=$(kubectl get secrets "${NS_ARG[@]}" -o json |
  jq -r '.items[]
    | select(.type != "kubernetes.io/service-account-token"
             and .type != "kubernetes.io/dockerconfigjson"
             and .type != "helm.sh/release.v1")
    | [(.metadata.namespace//"-"), .metadata.name, (.type//"Opaque"),
       ((.data//{})|keys|join(";")),
       ((.metadata.labels//{})["migration"] // ""),
       ((.metadata.annotations//{})["owner"] // ((.metadata.labels//{})["owner"] // ""))]
    | @tsv')
{
  printf 'namespace\tsecret\ttype\tkeys\tmigration_label\towner\n'
  echo "$RESIDUAL"
} > "$OUTDIR/residual-secrets.tsv"
RC=$(echo "$RESIDUAL" | grep -c . || true)
echo "   残留 Secret 数: $RC  (明细: $OUTDIR/residual-secrets.tsv)"
if [[ "$RC" -gt 0 ]]; then FAIL=1; fi

echo "== 2. 检查 SecretProviderClass =="
SPC=$(kubectl get secretproviderclasses "${NS_ARG[@]}" -o json 2>/dev/null |
  jq -r '.items[]? | [(.metadata.namespace//"-"), .metadata.name, (.spec.provider//"-")] | @tsv')
{
  printf 'namespace\tspc\tprovider\n'
  echo "$SPC"
} > "$OUTDIR/secretproviderclasses.tsv"
BAD_PROVIDER=$(echo "$SPC" | awk -F'\t' '$3!="gke"' | grep -c . || true)
echo "   SPC 数: $(echo "$SPC" | grep -c . || true)  非 gke provider 数: $BAD_PROVIDER"
if [[ "$BAD_PROVIDER" -gt 0 ]]; then FAIL=1; fi

echo "== 3. 检查 CSI 挂载与遗留 env 注入 =="
WL=$(kubectl get deploy,statefulset,daemonset,cronjob,job "${NS_ARG[@]}" -o json)
CSI=$(echo "$WL" | jq -r '
  .items[] | (.metadata.namespace//"-") as $ns | .kind as $k | .metadata.name as $n
  | ( (.spec.template.spec.volumes // [])[]? | select(.csi.driver=="secrets-store-gke.csi.k8s.io")
      | [$ns,$k,$n,.csi.volumeAttributes.secretProviderClass] ) | @tsv')
ENVRES=$(echo "$WL" | jq -r '
  .items[] | (.metadata.namespace//"-") as $ns | .kind as $k | .metadata.name as $n
  | ( [.spec.template.spec.containers // [], .spec.template.spec.initContainers // []] | flatten
    | .[]? | (.env // [])[]? | select(.valueFrom.secretKeyRef)
    | [$ns,$k,$n,.valueFrom.secretKeyRef.name] ) | @tsv')
{
  printf 'namespace\tkind\tworkload\tsecretProviderClass\n'
  echo "$CSI"
} > "$OUTDIR/csi-volumes.tsv"
{
  printf 'namespace\tkind\tworkload\tresidual_secret\n'
  echo "$ENVRES"
} > "$OUTDIR/residual-env-secrets.tsv"
echo "   CSI 卷引用数: $(echo "$CSI" | grep -c . || true)"
echo "   残留 env 注入数: $(echo "$ENVRES" | grep -c . || true)  (明细: $OUTDIR/residual-env-secrets.tsv)"
if [[ "$(echo "$ENVRES" | grep -c . || true)" -gt 0 ]]; then FAIL=1; fi

echo "== 4. 检查 SecretSync（过渡项，需登记退出计划） =="
SYNC=$(kubectl get secretsync "${NS_ARG[@]}" -o json 2>/dev/null |
  jq -r '.items[]? | [(.metadata.namespace//"-"), .metadata.name, (.spec.secretProviderClassName//"-")] | @tsv' || true)
{
  printf 'namespace\tsecretsync\tspc\n'
  echo "$SYNC"
} > "$OUTDIR/secretsync-items.tsv"
NSYNC=$(echo "$SYNC" | grep -c . || true)
echo "   SecretSync 数: $NSYNC  (过渡项，不能计入 violation 关闭证据)"
if [[ "$NSYNC" -gt 0 ]]; then FAIL=1; fi

echo "== 5. 检查 CSI 挂载是否就绪 =="
NOTREADY=$(kubectl get pods "${NS_ARG[@]}" -o json |
  jq -r '.items[]? | select([.status.conditions[]? | select(.type=="Ready" and .status!="True")] | length > 0)
         | [(.metadata.namespace//"-"), .metadata.name, .status.phase] | @tsv')
echo "   非 Ready Pod 数: $(echo "$NOTREADY" | grep -c . || true)"

echo "== 6. 检查审计日志可用性（Data Access） =="
if [[ -n "$PROJECT" ]] && command -v gcloud >/dev/null; then
  CNT=$(gcloud logging read 'protoPayload.methodName="google.cloud.secretmanager.v1.SecretManagerService.AccessSecretVersion"' \
        --project="$PROJECT" --limit=5 --format='value(timestamp)' 2>/dev/null | grep -c . || true)
  echo "   最近 AccessSecretVersion 日志条数(最多5): $CNT"
  if [[ "$CNT" -eq 0 ]]; then
    echo "   !! 未查到访问日志：请确认已开启 Data Access 日志（默认关闭）"
    FAIL=1
  fi
else
  echo "   跳过（未提供 -p PROJECT_ID 或无 gcloud）"
fi

echo "== 7. GSM 侧 secret 数量 =="
if [[ -n "$PROJECT" ]] && command -v gcloud >/dev/null; then
  gcloud secrets list --project="$PROJECT" --format='value(name)' > "$OUTDIR/gsm-secrets.txt" 2>/dev/null || true
  echo "   GSM secret 数: $(grep -c . "$OUTDIR/gsm-secrets.txt" || true)"
fi

echo
if [[ $FAIL -eq 0 ]]; then
  echo "结论: 未发现残留项。"
else
  echo "结论: 存在残留项，见上方明细（明细分目录: $OUTDIR）。"
fi
if [[ $STRICT -eq 1 && $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0

