#!/usr/bin/env bash
# 00-inventory-k8s-secrets.sh
# 盘点 GKE 集群中原生 Kubernetes Secret 及其消费方，输出迁移分级建议。
#
# 用法:
#   ./00-inventory-k8s-secrets.sh [-o OUTDIR] [-n NAMESPACE] [--include-system]
#
# 输出:
#   <OUTDIR>/secret-inventory.csv   明细: secret x key x 消费方 x 使用方式
#   <OUTDIR>/secret-summary.csv     汇总: 每个 secret 的引用数与迁移建议
#   <OUTDIR>/secret-owners.csv      无 owner 的 secret (待认领)
#
# 依赖: kubectl, jq
set -euo pipefail

OUTDIR="./inventory-$(date +%Y%m%d-%H%M%S)"
NAMESPACE=""
INCLUDE_SYSTEM=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    --include-system) INCLUDE_SYSTEM=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
command -v jq      >/dev/null || { echo "jq not found" >&2; exit 1; }

mkdir -p "$OUTDIR"
DETAIL="$OUTDIR/secret-inventory.csv"
REFS_TSV="$OUTDIR/.refs.tsv"
SUMMARY="$OUTDIR/secret-summary.csv"
OWNERS="$OUTDIR/secret-owners.csv"
META="$OUTDIR/.secrets.tsv"

echo "==> 收集 Secret 对象 ..."
if [[ -n "$NAMESPACE" ]]; then
  SECRETS_JSON=$(kubectl get secrets -n "$NAMESPACE" -o json)
else
  SECRETS_JSON=$(kubectl get secrets -A -o json)
fi

echo "==> 收集工作负载 (deploy/sts/ds/cronjob/job) ..."
if [[ -n "$NAMESPACE" ]]; then
  WL_JSON=$(kubectl get deploy,statefulset,daemonset,cronjob,job -n "$NAMESPACE" -o json)
else
  WL_JSON=$(kubectl get deploy,statefulset,daemonset,cronjob,job -A -o json)
fi

SYSTEM_TYPES='["kubernetes.io/service-account-token","kubernetes.io/dockerconfigjson","helm.sh/release.v1"]'

SECRET_ROWS=$(
  echo "$SECRETS_JSON" |
  jq -r --argjson systypes "$SYSTEM_TYPES" --argjson inc "$INCLUDE_SYSTEM" '
    .items[]
    | select(($inc == 1) or ((.type // "Opaque") as $t | ($systypes | index($t) | not)))
    | [
        (.metadata.namespace // "-"),
        .metadata.name,
        (.type // "Opaque"),
        ((.data // {}) | keys | join(";")),
        ((.metadata.annotations // {})["owner"] // (.metadata.labels // {})["owner"] // ""),
        ((.metadata.annotations // {})["sensitive"] // (.metadata.labels // {})["sensitive"] // "")
      ] | @tsv'
)

REFS=$(
  echo "$WL_JSON" |
  jq -r '
    .items[]
    | . as $w
    | (($w.metadata.namespace) // "-") as $ns
    | ($w.kind) as $kind
    | ($w.metadata.name) as $name
    | ([ (.spec.template.spec.containers // [])
      , (.spec.template.spec.initContainers // [])
      , (.spec.jobTemplate.spec.template.spec.containers // [])
      , (.spec.jobTemplate.spec.template.spec.initContainers // [])
      ] | flatten | unique_by(.name)) as $containers
    | ([ (($w.spec.template.spec.volumes // [])[]? | select(.secret) | .secret.secretName)
        , (($w.spec.jobTemplate.spec.template.spec.volumes // [])[]? | select(.secret) | .secret.secretName)
        , (($w.spec.template.spec.volumes // [])[]? | select(.projected) | .projected.sources[]?.secret.name)
        , (($w.spec.jobTemplate.spec.template.spec.volumes // [])[]? | select(.projected) | .projected.sources[]?.secret.name)
        ] | map(select(. != null)) | unique) as $volsecrets
    | ([ ($w.spec.template.spec.imagePullSecrets // [])[]?.name
        , ($w.spec.jobTemplate.spec.template.spec.imagePullSecrets // [])[]?.name
        ] | map(select(. != null)) | unique) as $pullsecrets
    | ($containers | map(
        . as $c
        | ([ (.env // [])[] | select(.valueFrom.secretKeyRef)
              | ([$ns,$kind,$name,$c.name] + [.valueFrom.secretKeyRef.name, (.valueFrom.secretKeyRef.key // "*"), "env"]) ]
           + [(.envFrom // [])[] | select(.secretRef)
              | ([$ns,$kind,$name,$c.name] + [.secretRef.name, "*", "envFrom"]) ])
      ) | add // []) as $envrows
    | ( ($volsecrets[]? | [$ns,$kind,$name,"-",.,"*","volume"])
      , $envrows[]
      , ($pullsecrets[]? | [$ns,$kind,$name,"-",.,"*","imagePullSecrets"]) )
    | @tsv'
)

{
  printf 'namespace\tsecret\ttype\tkeys\towner\tsensitive\n'
  echo "$SECRET_ROWS"
} > "$META"

# 内部 TSV (供汇总 jq 使用) 与对外 CSV (供其它工具使用)
printf '%s\n' "$REFS" > "$REFS_TSV"

{
  printf 'namespace,kind,workload,container,secret,key,usage\n'
  awk -F'\t' 'NF>0 {
      out=""
      for (i=1;i<=NF;i++) { gsub(/"/,"\"\"",$i); out = out (i>1 ? "," : "") "\"" $i "\"" }
      print out
    }' "$REFS_TSV"
} > "$DETAIL"

# 汇总: 每个 secret 的引用数 / 用法 / 迁移建议
awk -F'\t' 'NR>1 { print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 }' "$META" > "$META.rows"
: # REFS_TSV 已是纯数据, 无需去表头

jq -Rn --rawfile meta "$META.rows" --rawfile refs "$REFS_TSV" '
  ($meta | split("\n") | map(select(length>0) | split("\t"))) as $m
  | ($refs | split("\n") | map(select(length>0) | split("\t"))) as $r
  | $m
  | map(
      . as $row
      | {
          namespace: $row[0], secret: $row[1], type: $row[2],
          keys: $row[3], owner: $row[4], sensitive: $row[5],
          ref_count: 0, usages: []
        }
    )
  | . as $base
  | reduce $r[] as $x ($base;
      ($x[6] // "unknown") as $u
      | map(
          if (.namespace == $x[0] and .secret == $x[4])
          then .ref_count = (.ref_count + 1) | .usages = (.usages + [$u])
          else . end))
  | map(
      . as $x
      | ($x.usages | unique) as $u
      | {
          namespace:$x.namespace, secret:$x.secret, type:$x.type, keys:$x.keys,
          owner:$x.owner, sensitive:$x.sensitive,
          ref_count:$x.ref_count, usages:($u|join("+")),
          recommended: (
            if ($u|length)==0 then "ORPHAN-无消费方-建议下线"
            elif ($u|index("env")) or ($u|index("envFrom")) then "B或C-env注入需改造"
            else "A-CSI文件挂载"
            end)
        })
  | (["namespace","secret","type","keys","owner","sensitive","ref_count","usages","recommended"] | @csv),
    (.[] | [.namespace,.secret,.type,.keys,.owner,.sensitive,(.ref_count|tostring),.usages,.recommended] | @csv)
' -r > "$SUMMARY"

# 无 owner 的 secret
{
  printf 'namespace,secret,type,keys\n'
  awk -F'\t' 'NR>1 && $5=="" {print $1 "," $2 "," $3 "," $4}' "$META"
} > "$OWNERS"

rm -f "$META" "$META.rows" "$REFS_TSV"

echo
echo "==> 明细:   $DETAIL"
echo "==> 汇总:   $SUMMARY"
echo "==> 无owner: $OWNERS"
echo
printf "  Secret 对象(已排除系统类型): %s\n" "$(echo "$SECRET_ROWS" | grep -c . || true)"
printf "  引用关系条数: %s\n" "$(echo "$REFS" | grep -c . || true)"
echo
echo "下一步: 人工补齐 owner / sensitive / 目标方案，产出迁移台账。"

