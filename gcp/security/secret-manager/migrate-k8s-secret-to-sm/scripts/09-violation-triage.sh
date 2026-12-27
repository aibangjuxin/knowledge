#!/usr/bin/env bash
# 09-violation-triage.sh
# Discovery 深化：Secret 类型分流 + Violation 命中定位（Policy Controller / Gatekeeper）。
#
# 用法:
#   ./09-violation-triage.sh [-o OUTDIR] [-n NAMESPACE] [--include-system]
#
# 输出:
#   <OUTDIR>/secret-type-triage.csv   每个 Secret 的类型分类与是否纳入迁移
#   <OUTDIR>/violation-hits.csv       准入策略命中的对象（rule_id + 对象）
#   <OUTDIR>/env-injection.csv        仍以 env/envFrom 注入 Secret 的工作负载
#
# 依赖: kubectl, jq
# 注意: 本脚本只读取元数据，绝不输出密钥明文（只输出 key 名单与长度）。
set -uo pipefail

OUTDIR="./triage-$(date +%Y%m%d-%H%M%S)"
NAMESPACE=""
INCLUDE_SYSTEM=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    --include-system) INCLUDE_SYSTEM=1; shift ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
command -v jq      >/dev/null || { echo "jq not found" >&2; exit 1; }

mkdir -p "$OUTDIR"
TRIAGE="$OUTDIR/secret-type-triage.csv"
HITS="$OUTDIR/violation-hits.csv"
ENVCSV="$OUTDIR/env-injection.csv"

if [[ -n "$NAMESPACE" ]]; then
  NS_ARG=(-n "$NAMESPACE")
else
  NS_ARG=(-A)
fi

echo "==> 1/4 收集 Secret 对象 ..."
SECRETS_JSON=$(kubectl get secrets "${NS_ARG[@]}" -o json 2>/dev/null || echo '{"items":[]}')

echo "==> 2/4 收集工作负载引用方式 ..."
WL_JSON=$(kubectl get deploy,statefulset,daemonset,cronjob,job "${NS_ARG[@]}" -o json 2>/dev/null || echo '{"items":[]}')

REFS=$(
  echo "$WL_JSON" | jq -r '
    .items[] | . as $w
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
        ] | map(select(. != null)) | unique) as $volsecrets
    | ($containers | map(
        . as $c
        | ([ (.env // [])[] | select(.valueFrom.secretKeyRef)
              | ([$ns,$kind,$name,$c.name] + [.valueFrom.secretKeyRef.name, "env"]) ]
           + [(.envFrom // [])[] | select(.secretRef)
              | ([$ns,$kind,$name,$c.name] + [.secretRef.name, "envFrom"]) ]))
      | add // []) as $envrows
    | ( ($volsecrets[]? | [$ns,$kind,$name,"-",.,"volume"])
      , $envrows[] )
    | @tsv'
)

echo "==> 3/4 类型分流 ..."
# category: MIGRATE / IMAGE_PULL_SECRET / SYSTEM / CONFIG_CANDIDATE
TRIAGE_ROWS=$(
  echo "$SECRETS_JSON" | jq -r --argjson inc "$INCLUDE_SYSTEM" --arg refs "$REFS" '
    ($refs | split("\n") | map(select(length>0) | split("\t"))) as $refs
    | .items[]
    | . as $s
    | ($s.type // "Opaque") as $t
    | select(($inc == 1) or (
        ($t != "kubernetes.io/service-account-token")
        and ($t != "kubernetes.io/dockerconfigjson")
        and ($t != "helm.sh/release.v1")))
    | ($s.data // {}) as $d
    | ($d | keys) as $keys
    | ([ $refs[] | select(.[4] == $s.metadata.name and .[0] == $s.metadata.namespace) | .[5] ] | unique) as $usages
    | (($s.metadata.annotations // {})["owner"] // ($s.metadata.labels // {})["owner"] // "") as $owner
    | (if ($keys | length) == 0 then "EMPTY"
       elif ($usages | length) == 0 then "ORPHAN"
       else ($usages | join("+")) end) as $usage
    | (if ($usages | index("env")) or ($usages | index("envFrom")) then "env-injection" else "" end) as $envflag
    | ([$s.metadata.namespace, $s.metadata.name, $t, ($keys | join(";")),
        $owner, $usage, $envflag] | @tsv)'
)

ENV_ROWS=$(echo "$REFS" | awk -F'\t' '$6=="env" || $6=="envFrom" {print $1"\t"$2"\t"$3"\t"$4"\t"$5"\t"$6}')

{
  printf 'namespace,secret,type,keys,owner,usage,env_injection\n'
  echo "$TRIAGE_ROWS" | awk -F'\t' 'NF>0 {
      out=""
      for (i=1;i<=NF;i++) { gsub(/"/,"\"\"",$i); out = out (i>1 ? "," : "") "\"" $i "\"" }
      print out }'
} > "$TRIAGE"

{
  printf 'namespace,kind,workload,container,secret,usage\n'
  echo "$ENV_ROWS" | awk -F'\t' 'NF>0 {
      out=""
      for (i=1;i<=NF;i++) { gsub(/"/,"\"\"",$i); out = out (i>1 ? "," : "") "\"" $i "\"" }
      print out }'
} > "$ENVCSV"

echo "==> 4/4 拉取准入策略命中（Policy Controller / Gatekeeper） ..."
CONSTRAINTS_JSON=$(kubectl get constraints -o json 2>/dev/null || echo '{"items":[]}')
HITS_ROWS=$(
  echo "$CONSTRAINTS_JSON" | jq -r '
    .items[] | . as $c
    | ($c.status.violations // [])[]
    | [($c.kind // "-"), ($c.metadata.name // "-"), (.kind // "-"),
       (.metadata.namespace // "-"), (.metadata.name // "-"),
       ($c.spec.enforcementAction // "audit"), (.message // "")] | @tsv'
)

{
  printf 'rule_kind,rule_name,object_kind,namespace,object_name,enforcement_action,message\n'
  echo "$HITS_ROWS" | awk -F'\t' 'NF>0 {
      out=""
      for (i=1;i<=NF;i++) { gsub(/"/,"\"\"",$i); out = out (i>1 ? "," : "") "\"" $i "\"" }
      print out }'
} > "$HITS"

echo
echo "==> 汇总 =="
echo "  类型分流:  $TRIAGE"
echo "  命中清单:  $HITS"
echo "  env 注入:  $ENVCSV"
echo
printf "  Secret 对象(已排除系统类型): %s\n" "$(echo "$TRIAGE_ROWS" | grep -c . || true)"
printf "  其中仍以 env/envFrom 注入:  %s\n" "$(echo "$ENV_ROWS" | grep -c . || true)"
printf "  准入命中条目:                %s\n" "$(echo "$HITS_ROWS" | grep -c . || true)"
printf "  imagePullSecrets(dockerconfigjson) 个数: %s\n" \
  "$(echo "$SECRETS_JSON" | jq -r '[.items[] | select(.type=="kubernetes.io/dockerconfigjson")] | length')"
printf "  空 Secret(无 key) 个数:                 %s\n" \
  "$(echo "$TRIAGE_ROWS" | awk -F'\t' '$3!="" && $4==""' | grep -c . || true)"
echo
echo "下一步: 对照 [10-discovery-and-triage.md](../10-discovery-and-triage.md) §1 的处置矩阵补齐"
echo "        must_fix / owner / 敏感度分级 / 迁移批次。"
