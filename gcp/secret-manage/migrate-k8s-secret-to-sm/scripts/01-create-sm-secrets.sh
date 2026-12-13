#!/usr/bin/env bash
# 01-create-sm-secrets.sh
# 幂等地在 Google Secret Manager 中创建 secret、写入版本、并给 KSA principal 授予读权限。
#
# 输入 CSV（表头必需）:
#   project,secret_name,location,namespace,ksa,value_file,labels
#   - location: global 或区域名（如 asia-east1）
#   - value_file: 明文值所在文件路径（可选；为空则只创建不写版本）
#   - labels: k=v,k=v（可选）
#
# 用法:
#   ./01-create-sm-secrets.sh manifest.csv [--apply]
#   默认 dry-run，只打印将要执行的命令；加 --apply 才真正执行。
#
# 依赖: gcloud, jq
set -euo pipefail

APPLY=0
MANIFEST=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    -m|--manifest) MANIFEST="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) MANIFEST="$1"; shift ;;
  esac
done

[[ -n "$MANIFEST" && -f "$MANIFEST" ]] || { echo "manifest csv not found: $MANIFEST" >&2; exit 1; }
command -v gcloud >/dev/null || { echo "gcloud not found" >&2; exit 1; }

run() {
  if [[ $APPLY -eq 1 ]]; then
    echo "+ $*"
    "$@"
  else
    echo "DRY-RUN: $*"
  fi
}

sed -e '1s/^\xEF\xBB\xBF//' "$MANIFEST" > "$MANIFEST.tmp" && mv "$MANIFEST.tmp" "$MANIFEST"

HEADER=$(head -1 "$MANIFEST")
if [[ "$HEADER" != *"project"* || "$HEADER" != *"secret_name"* ]]; then
  echo "CSV 表头需包含 project,secret_name,location,namespace,ksa" >&2
  exit 1
fi

PROJECT_NUMBER_CACHE=""
project_number() {
  local p="$1"
  if [[ -z "$PROJECT_NUMBER_CACHE" || "$PROJECT_NUMBER_CACHE" != "$p:"* ]]; then
    local n
    n=$(gcloud projects describe "$p" --format='value(projectNumber)' 2>/dev/null || echo "")
    PROJECT_NUMBER_CACHE="$p:$n"
  fi
  echo "${PROJECT_NUMBER_CACHE#*:}"
}

tail -n +2 "$MANIFEST" | while IFS=, read -r PROJECT SECRET LOCATION NS KSA VALUE_FILE LABELS; do
  PROJECT=$(echo "$PROJECT" | tr -d '\r' | tr -d '"')
  SECRET=$(echo "$SECRET" | tr -d '\r' | tr -d '"')
  LOCATION=$(echo "$LOCATION" | tr -d '\r' | tr -d '"')
  NS=$(echo "$NS" | tr -d '\r' | tr -d '"')
  KSA=$(echo "$KSA" | tr -d '\r' | tr -d '"')
  VALUE_FILE=$(echo "$VALUE_FILE" | tr -d '\r' | tr -d '"')
  LABELS=$(echo "$LABELS" | tr -d '\r' | tr -d '"')

  [[ -z "$PROJECT" || -z "$SECRET" ]] && continue
  [[ "$PROJECT" == "#"* ]] && continue

  echo
  echo "=== $SECRET (project=$PROJECT, location=${LOCATION:-global}, ns=$NS, ksa=$KSA)"

  if [[ "$LOCATION" == "global" || -z "$LOCATION" ]]; then
    exists=$(gcloud secrets describe "$SECRET" --project="$PROJECT" --format='value(name)' 2>/dev/null || echo "")
    if [[ -z "$exists" ]]; then
      CREATE_ARGS=(gcloud secrets create "$SECRET" --project="$PROJECT" --replication-policy=automatic)
      [[ -n "$LABELS" ]] && CREATE_ARGS+=(--labels="$LABELS")
      run "${CREATE_ARGS[@]}"
    else
      echo "  secret 已存在，跳过创建"
    fi
  else
    exists=$(gcloud secrets describe "$SECRET" --project="$PROJECT" --location="$LOCATION" --format='value(name)' 2>/dev/null || echo "")
    if [[ -z "$exists" ]]; then
      CREATE_ARGS=(gcloud secrets create "$SECRET" --project="$PROJECT" --location="$LOCATION" --replication-policy=automatic)
      [[ -n "$LABELS" ]] && CREATE_ARGS+=(--labels="$LABELS")
      run "${CREATE_ARGS[@]}"
    else
      echo "  secret 已存在，跳过创建"
    fi
  fi

  if [[ -n "$VALUE_FILE" && -f "$VALUE_FILE" ]]; then
    bytes=$(wc -c < "$VALUE_FILE" | tr -d ' ')
    echo "  写入版本（$bytes 字节，内容不回显）"
    if [[ "$LOCATION" == "global" || -z "$LOCATION" ]]; then
      run gcloud secrets versions add "$SECRET" --project="$PROJECT" --data-file="$VALUE_FILE"
    else
      run gcloud secrets versions add "$SECRET" --project="$PROJECT" --location="$LOCATION" --data-file="$VALUE_FILE"
    fi
  else
    echo "  未提供 value_file，跳过版本写入"
  fi

  if [[ -n "$NS" && -n "$KSA" ]]; then
    POOL_PROJECT_ID="$PROJECT"
    PN=$(project_number "$POOL_PROJECT_ID")
    MEMBER="principal://iam.googleapis.com/projects/$PN/locations/global/workloadIdentityPools/$POOL_PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"
    if [[ "$LOCATION" == "global" || -z "$LOCATION" ]]; then
      POLICY=$(gcloud secrets get-iam-policy "$SECRET" --project="$PROJECT" --format=json 2>/dev/null || echo '{"bindings":[]}')
    else
      POLICY=$(gcloud secrets get-iam-policy "$SECRET" --project="$PROJECT" --location="$LOCATION" --format=json 2>/dev/null || echo '{"bindings":[]}')
    fi
    if echo "$POLICY" | jq -e --arg m "$MEMBER" '.bindings[]? | select(.role=="roles/secretmanager.secretAccessor") | .members[]? | select(.==$m)' >/dev/null 2>&1; then
      echo "  IAM 绑定已存在，跳过"
    else
      echo "  绑定 secretAccessor -> $MEMBER"
      if [[ "$LOCATION" == "global" || -z "$LOCATION" ]]; then
        run gcloud secrets add-iam-policy-binding "$SECRET" --project="$PROJECT" --role=roles/secretmanager.secretAccessor --member="$MEMBER"
      else
        run gcloud secrets add-iam-policy-binding "$SECRET" --project="$PROJECT" --location="$LOCATION" --role=roles/secretmanager.secretAccessor --member="$MEMBER"
      fi
    fi
  else
    echo "  未提供 namespace/ksa，跳过 IAM 绑定"
  fi
done

echo
echo "完成。"

