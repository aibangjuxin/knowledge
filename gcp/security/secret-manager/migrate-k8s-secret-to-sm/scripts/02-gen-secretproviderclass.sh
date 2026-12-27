#!/usr/bin/env bash
# 02-gen-secretproviderclass.sh
# 依据清单生成 SecretProviderClass (provider: gke) 清单。
#
# 输入 CSV:
#   namespace,spc_name,secret_project,secret_name,location,version,path
#   - location: global 或区域名
#   - version: 具体版本号 (如 1) 或 latest
#   - path:     容器内文件名 (如 password.txt)
#   - 同一个 spc_name 可以有多行 (多密钥)
#
# 用法:
#   ./02-gen-secretproviderclass.sh manifest.csv [-o OUTDIR] [--apply]
#   默认 dry-run (只打印 YAML)；--apply 则执行 kubectl apply。
#
# 依赖: kubectl (仅 --apply 时), 可选 yq
set -euo pipefail

MANIFEST=""
OUTDIR="./spc-$(date +%Y%m%d-%H%M%S)"
APPLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -m|--manifest) MANIFEST="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) MANIFEST="$1"; shift ;;
  esac
done

[[ -n "$MANIFEST" && -f "$MANIFEST" ]] || { echo "manifest csv not found: $MANIFEST" >&2; exit 1; }

sed -e '1s/^\xEF\xBB\xBF//' "$MANIFEST" > "$MANIFEST.tmp" && mv "$MANIFEST.tmp" "$MANIFEST"
mkdir -p "$OUTDIR"

# 按 spc_name 分组
# 注意: 不要用 GROUPS 作为变量名 (bash 内置组 ID 数组)
SPC_LIST=$(tail -n +2 "$MANIFEST" | awk -F, '{gsub(/\r/,"",$2); print $2}' | sort -u)

while read -r SPC; do
  [[ -z "$SPC" ]] && continue
  NS=$(awk -F, -v s="$SPC" 'gsub(/\r/,"",$2); $2==s {gsub(/\r/,"",$1); print $1; exit}' "$MANIFEST")
  FILE="$OUTDIR/secretproviderclass-$SPC.yaml"

  {
    echo "apiVersion: secrets-store.csi.x-k8s.io/v1"
    echo "kind: SecretProviderClass"
    echo "metadata:"
    echo "  name: $SPC"
    echo "  namespace: $NS"
    echo "spec:"
    echo "  provider: gke"
    echo "  parameters:"
    echo "    secrets: |"
    tail -n +2 "$MANIFEST" | awk -F, -v s="$SPC" '
      function clean(v){ gsub(/\r/,"",v); gsub(/^"|"$/,"",v); return v }
      {
        gsub(/\r/,"",$0)
        if (clean($2) != s) next
        proj=clean($3); name=clean($4); loc=clean($5); ver=clean($6); p=clean($7)
        if (ver == "") ver="latest"
        if (p == "") p=name
        if (loc == "global" || loc == "")
          rn="projects/" proj "/secrets/" name "/versions/" ver
        else
          rn="projects/" proj "/locations/" loc "/secrets/" name "/versions/" ver
        printf "    - resourceName: \"%s\"\n", rn
        printf "      path: \"%s\"\n", p
      }'
  } > "$FILE"

  echo "--- $FILE"
  cat "$FILE"

  if [[ $APPLY -eq 1 ]]; then
    echo ">>> kubectl apply -f $FILE -n $NS"
    kubectl apply -f "$FILE" -n "$NS"
  fi
done <<< "$SPC_LIST"

echo
echo "生成目录: $OUTDIR"
[[ $APPLY -eq 0 ]] && echo "(dry-run) 加 --apply 可直接 apply"

