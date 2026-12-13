#!/usr/bin/env bash
# 04-batch-inject-csi.sh
# 批量为 Deployment/StatefulSet/DaemonSet/ReplicaSet/Job/CronJob 清单注入 Secret Manager CSI 卷。
#
# 特点:
#   - 幂等: 重复执行不产生新 diff (按 volume name 去重/更新)
#   - 不动集群: 只改本地 YAML (保持 GitOps 单写入点)
#   - 默认 dry-run: 输出 unified diff; --apply 才真正写文件
#   - 保留注释: 使用 yq(mikefarah v4) + -c 紧凑序列缩进, diff 最小
#   - 三种模式:
#       shadow    只加卷与挂载 (Phase 0 影子挂载, 不动 env)
#       switch    加卷 + 删除 env.valueFrom.secretKeyRef (Phase 1 双读切换)
#       exclusive 加卷 + 删除 env/envFrom 的 Secret 引用 (Phase 2 独占)
#
# 映射清单 CSV (表头):
#   namespace,kind,name,spc,ksa,mount_path,volume_name
#   - namespace : 可空(清单未写 namespace 时按 kind+name 匹配)
#   - kind      : Deployment|StatefulSet|DaemonSet|ReplicaSet|Job|CronJob
#   - spc       : SecretProviderClass 名称
#   - ksa       : ServiceAccount 名称 (可空 = 不改)
#   - mount_path: 默认 /var/secrets
#   - volume_name: 默认 secrets-volume
#
# 用法:
#   ./04-batch-inject-csi.sh --dir ../myapp-manifests --mapping map.csv
#   ./04-batch-inject-csi.sh --dir ../myapp-manifests --mapping map.csv --mode switch --apply
set -euo pipefail

DIR="."
MAPPING=""
MODE="shadow"
MOUNT_PATH="/var/secrets"
VOLUME_NAME="secrets-volume"
APPLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dir) DIR="$2"; shift 2 ;;
    -m|--mapping) MAPPING="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --mount-path) MOUNT_PATH="$2"; shift 2 ;;
    --volume-name) VOLUME_NAME="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

command -v yq >/dev/null || { echo "yq (mikefarah v4) not found" >&2; exit 1; }
[[ -n "$MAPPING" && -f "$MAPPING" ]] || { echo "mapping csv not found: $MAPPING" >&2; exit 1; }
[[ -d "$DIR" ]] || { echo "dir not found: $DIR" >&2; exit 1; }

case "$MODE" in
  shadow|switch|exclusive) ;;
  *) echo "mode must be shadow|switch|exclusive" >&2; exit 1 ;;
esac

pod_path_for() {
  case "$1" in
    CronJob) echo '.spec.jobTemplate.spec.template.spec' ;;
    *)       echo '.spec.template.spec' ;;
  esac
}

# 构造 yq 更新表达式 (每个片段都必须返回整个文档, 否则 |= 会把文档替换成子节点)
build_updates() {
  local kind="$1" spc="$2" ksa="$3" mp="$4" vol="$5" mode="$6"
  local pp; pp=$(pod_path_for "$kind")
  local e=""

  if [[ -n "$ksa" ]]; then
    e+="$pp.serviceAccountName = \"$ksa\" | "
  fi

  e+="$pp.volumes = (($pp.volumes // []) | map(select(.name != \"$vol\")) + [{\"name\":\"$vol\",\"csi\":{\"driver\":\"secrets-store-gke.csi.k8s.io\",\"readOnly\":true,\"volumeAttributes\":{\"secretProviderClass\":\"$spc\"}}}])| "

  e+="$pp.containers[].volumeMounts = (($pp.containers[].volumeMounts // []) | map(select(.name != \"$vol\")) + [{\"name\":\"$vol\",\"mountPath\":\"$mp\",\"readOnly\":true}])| "

  e+="if ($pp | has(\"initContainers\")) then ($pp.initContainers[].volumeMounts = (($pp.initContainers[].volumeMounts // []) | map(select(.name != \"$vol\")) + [{\"name\":\"$vol\",\"mountPath\":\"$mp\",\"readOnly\":true}])) else . end| "

  if [[ "$mode" == "switch" || "$mode" == "exclusive" ]]; then
    e+="del($pp.containers[].env[] | select(.valueFrom.secretKeyRef))| "
    e+="if ($pp | has(\"initContainers\")) then (del($pp.initContainers[].env[] | select(.valueFrom.secretKeyRef))) else . end| "
    e+="del($pp.containers[] | select(has(\"env\") and (.env | length == 0)) | .env)| "
    e+="if ($pp | has(\"initContainers\")) then (del($pp.initContainers[] | select(has(\"env\") and (.env | length == 0)) | .env)) else . end| "
  fi

  if [[ "$mode" == "exclusive" ]]; then
    e+="del($pp.containers[].envFrom[] | select(.secretRef))| "
    e+="if ($pp | has(\"initContainers\")) then (del($pp.initContainers[].envFrom[] | select(.secretRef))) else . end| "
    e+="del($pp.containers[] | select(has(\"envFrom\") and (.envFrom | length == 0)) | .envFrom)| "
    e+="if ($pp | has(\"initContainers\")) then (del($pp.initContainers[] | select(has(\"envFrom\") and (.envFrom | length == 0)) | .envFrom)) else . end| "
  fi

  # 去掉结尾的 "| "
  echo "${e%| }"
}

TMP_WORK=$(mktemp -d)
trap 'rm -rf "$TMP_WORK"' EXIT

CHANGED=0
NOOP=0
SKIPPED=0

FILES=$(find "$DIR" -type f \( -name '*.yaml' -o -name '*.yml' \) | sort)

while IFS=, read -r NS KIND NAME SPC KSA MP VOL; do
  NS=$(echo "$NS" | tr -d '\r' | tr -d '"')
  KIND=$(echo "$KIND" | tr -d '\r' | tr -d '"')
  NAME=$(echo "$NAME" | tr -d '\r' | tr -d '"')
  SPC=$(echo "$SPC" | tr -d '\r' | tr -d '"')
  KSA=$(echo "$KSA" | tr -d '\r' | tr -d '"')
  MP=$(echo "$MP" | tr -d '\r' | tr -d '"')
  VOL=$(echo "$VOL" | tr -d '\r' | tr -d '"')

  [[ -z "$KIND" || -z "$NAME" || -z "$SPC" ]] && continue
  [[ "$KIND" == "#"* ]] && continue
  MP="${MP:-$MOUNT_PATH}"
  VOL="${VOL:-$VOLUME_NAME}"

  TARGET=""
  for f in $FILES; do
    if yq e "select(.kind == \"$KIND\" and .metadata.name == \"$NAME\") | .metadata.name" "$f" 2>/dev/null | grep -q .; then
      TARGET="$f"; break
    fi
  done

  if [[ -z "$TARGET" ]]; then
    echo "SKIP  未找到工作负载: $KIND/$NAME"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  if [[ -n "$NS" ]] && yq e "select(.kind == \"$KIND\" and .metadata.name == \"$NAME\" and .metadata.namespace == \"$NS\") | .metadata.name" "$TARGET" 2>/dev/null | grep -q .; then
    SEL="(.kind == \"$KIND\" and .metadata.name == \"$NAME\" and .metadata.namespace == \"$NS\")"
  else
    SEL="(.kind == \"$KIND\" and .metadata.name == \"$NAME\")"
  fi

  UPDATES=$(build_updates "$KIND" "$SPC" "$KSA" "$MP" "$VOL" "$MODE")
  EXPR="select($SEL) |= ($UPDATES)"

  cp "$TARGET" "$TMP_WORK/cur.yaml"
  if ! yq eval -i -c "$EXPR" "$TMP_WORK/cur.yaml" 2>"$TMP_WORK/err.txt"; then
    echo "ERROR $KIND/$NAME : yq 执行失败"
    cat "$TMP_WORK/err.txt" >&2
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  if diff -q "$TARGET" "$TMP_WORK/cur.yaml" >/dev/null 2>&1; then
    echo "NOOP  $KIND/$NAME  (已是目标状态)"
    NOOP=$((NOOP+1))
    continue
  fi

  echo "CHG   $KIND/$NAME  <- $TARGET"
  if [[ $APPLY -eq 1 ]]; then
    cp "$TMP_WORK/cur.yaml" "$TARGET"
  else
    diff -u "$TARGET" "$TMP_WORK/cur.yaml" || true
  fi
  CHANGED=$((CHANGED+1))
done < <(tail -n +2 "$MAPPING")

echo
if [[ $APPLY -eq 1 ]]; then
  echo "已写入 $CHANGED 个文件 (mode=$MODE, noop=$NOOP, skip=$SKIPPED)。请用 git diff 复核后再提交。"
else
  echo "dry-run 完成：变更 $CHANGED，已是目标状态 $NOOP，未找到 $SKIPPED (mode=$MODE)。加 --apply 才会写入文件。"
fi

