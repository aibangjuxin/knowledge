#!/usr/bin/env bash
# helm-sa-debug.sh —— ServiceAccount（KSA）名字"被加前缀"的分层排查（对应 docs/09）
#
# 固定顺序：渲染层 → 记录层 → 集群层
#   1) helm template 渲染出的 SA 名 / 引用名是什么
#   2) 换 release 名渲染（rel-a vs rel-b）→ 名字是否随 .Release.Name 变化（模板问题？）
#   3) 模板里 fullname / Release.Name / serviceAccountName 出现在哪
#   4) release 记录（helm get manifest / get values）里的名字
#   5) 集群里是不是有"两份 SA"、Deployment 实际引用的 SA、身份属性（imagePullSecrets / 注解）
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-sa-debug.sh —— ServiceAccount 名字被加前缀 / Pod 起不来 的分层排查

用法:
  helm-sa-debug.sh -r RELEASE -c CHART -n NAMESPACE [选项]

必填:
  -r, --release NAME     release 名（集群里实际用的名字）
  -c, --chart PATH       chart 目录 / .tgz
  -n, --namespace NS     命名空间

选项:
      --deploy NAME      只关心某个 Deployment（默认列出 namespace 里所有 deploy/sts 的 SA 引用）
      --offline          不访问集群（只做渲染层 / 模板层 / 记录层中的离线部分）
  -h, --help             显示本帮助

退出码: 0 正常；1 发现问题（渲染名 != 引用名 / 发现两份 SA / Pod 引用找不到 SA）；2 参数错误

看什么（结论对照表，详见 docs/09 §2.1）:
  * 换 release 名渲染结果不同         → 名字里含 .Release.Name（模板问题；用 fullnameOverride 或单一 values 变量固定）
  * 换 release 名渲染结果相同         → 前缀来自别处（看集群里是否已有同名 SA、或 release 名本身）
  * 渲染里 SA 名 != Deployment 引用名 → 模板内部不一致（serviceaccount not found）
  * 集群里两份 SA                     → 老 SA（kubectl 时代）+ 新 SA（Helm 建的）→ 补身份属性、切引用、验完再删旧
EOF
}

RELEASE=""; CHART=""; NS=""; DEPLOY=""; OFFLINE=0

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -c|--chart) CHART="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    --deploy) DEPLOY="${2:-}"; shift 2 ;;
    --offline) OFFLINE=1; shift ;;
    *) echo "未知参数：$1（用 --help 看帮助）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$CHART" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }

require_cmd helm
require_yq_v4
if [ "$OFFLINE" = 0 ]; then require_cmd kubectl; fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-sa-debug.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# ============================================================
step "1. 渲染层：chart 渲染出的 ServiceAccount 与引用"
# ============================================================
helm template "$RELEASE" "$CHART" -n "$NS" > "$TMP/rendered.yaml" 2> "$TMP/err" || { err "helm template 失败："; sed 's/^/    /' "$TMP/err" >&2; exit 1; }
yq -r 'select(.kind == "ServiceAccount") | .metadata.name' "$TMP/rendered.yaml" 2>/dev/null | grep -v '^---$' | sort -u > "$TMP/sa-names.txt" || true
yq -r 'select(.spec.template.spec.serviceAccountName != null) | (.kind + "/" + .metadata.name + "  ->  " + .spec.template.spec.serviceAccountName)' "$TMP/rendered.yaml" 2>/dev/null | grep -v '^---$' | sort -u > "$TMP/sa-refs.txt" || true

if [ -s "$TMP/sa-names.txt" ]; then
  info "渲染出的 ServiceAccount："; sed 's/^/    - /' "$TMP/sa-names.txt"
else
  warn "chart 没渲染出任何 ServiceAccount"
fi
if [ -s "$TMP/sa-refs.txt" ]; then
  info "谁在引用 serviceAccountName："; sed 's/^/    - /' "$TMP/sa-refs.txt"
else
  note "没有任何对象设置 serviceAccountName（会用 namespace 的 default SA）"
fi

# 渲染名 vs 引用名 一致性
INC=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  ref=$(printf '%s' "$line" | sed 's/.*  ->  //')
  if ! grep -qx "$ref" "$TMP/sa-names.txt" 2>/dev/null; then
    err "引用名不一致：$line —— chart 里没有这个 SA（Pod 会报 serviceaccount \"$ref\" not found）"
    INC=$((INC + 1))
  fi
done < "$TMP/sa-refs.txt"
if [ "$INC" = 0 ] && [ -s "$TMP/sa-refs.txt" ]; then ok "渲染出的 SA 名 与 Deployment 引用名一致"; fi

# ============================================================
step "2. 决定性测试：换 release 名再渲染一次"
# ============================================================
helm template rel-a "$CHART" -n "$NS" 2>/dev/null | yq -r '.metadata.name // ""' 2>/dev/null | grep -v '^---$' | grep -v '^$' | sort -u > "$TMP/names-a.txt" || true
helm template rel-b "$CHART" -n "$NS" 2>/dev/null | yq -r '.metadata.name // ""' 2>/dev/null | grep -v '^---$' | grep -v '^$' | sort -u > "$TMP/names-b.txt" || true
if diff -q "$TMP/names-a.txt" "$TMP/names-b.txt" >/dev/null 2>&1; then
  ok "两个 release 名渲染出的对象名相同 → 名字与 .Release.Name 无关（前缀不是模板拼的）"
  note "若集群里名字确实带前缀，看第 5 步：很可能是集群里有另一份 SA / 另一个 release 建的"
else
  info "两个 release 名渲染出的对象名不同 → 名字里含 .Release.Name（模板行为，不是 bug）"
  diff "$TMP/names-a.txt" "$TMP/names-b.txt" | grep '^[<>]' | head -10 | sed 's/^/    /' || true
  note "想固定名字：values 里设 fullnameOverride（或把 SA 名收敛到一个 values 变量）→ docs/09 §3.2"
fi

# ============================================================
step "3. 模板层：名字是怎么拼的"
# ============================================================
{
  echo "--- fullname 定义 ---"
  grep -rn 'define ".*fullname"' "$CHART/templates/" 2>/dev/null || echo "(没有 fullname helper)"
  echo "--- 用了 Release.Name 的地方 ---"
  grep -rn 'Release\.Name' "$CHART/templates/" 2>/dev/null | head -20 || true
  echo "--- serviceAccountName 引用点 ---"
  grep -rn -B1 'serviceAccountName' "$CHART/templates/" 2>/dev/null | head -30 || true
  echo "--- values 里的名字开关 ---"
  grep -n 'fullnameOverride\|nameOverride\|serviceAccount' "$CHART/values.yaml" 2>/dev/null | head -20 || true
} | sed 's/^/  /'

# ============================================================
step "4. 记录层：release 记录里的名字"
# ============================================================
if [ "$OFFLINE" = 0 ] && kube_reachable; then
  helm get manifest "$RELEASE" -n "$NS" 2>/dev/null > "$TMP/rel-manifest.yaml" || true
  if [ -s "$TMP/rel-manifest.yaml" ]; then
    yq -r 'select(.kind == "ServiceAccount") | .metadata.name' "$TMP/rel-manifest.yaml" 2>/dev/null | grep -v '^---$' | sort -u > "$TMP/rel-sa.txt" || true
    if [ -s "$TMP/rel-sa.txt" ]; then info "release 记录里的 SA："; sed 's/^/    - /' "$TMP/rel-sa.txt"; else info "release 记录里没有 ServiceAccount"; fi
    if [ -s "$TMP/sa-names.txt" ] && [ -s "$TMP/rel-sa.txt" ]; then
      if diff -q "$TMP/sa-names.txt" "$TMP/rel-sa.txt" >/dev/null 2>&1; then ok "记录里的 SA 名 == 当前渲染的 SA 名"
      else warn "记录里的 SA 名 ≠ 当前渲染：有人改过 chart/values，或 release 是旧版本渲染的"; diff "$TMP/sa-names.txt" "$TMP/rel-sa.txt" | grep '^[<>]' | sed 's/^/    /' || true; fi
    fi
    info "生效的 values（helm get values -a，截取 serviceAccount/fullname 相关）："
    helm get values "$RELEASE" -n "$NS" -a 2>/dev/null | grep -iE 'serviceAccount|fullname|nameOverride' | head -10 | sed 's/^/    /' || true
  else
    warn "取不到 release 记录（helm get manifest 为空）：release \"$RELEASE\" 存在吗？"
  fi
  helm history "$RELEASE" -n "$NS" 2>&1 | tail -5 | sed 's/^/    /' || true
else
  note "--offline：跳过记录层"
fi

# ============================================================
step "5. 集群层：是不是有两份 SA、Deployment 到底引用谁"
# ============================================================
if [ "$OFFLINE" = 0 ] && kube_reachable; then
  info "namespace $NS 里所有 ServiceAccount："
  kubectl get sa -n "$NS" -o custom-columns=NAME:.metadata.name,CREATED:.metadata.creationTimestamp,MANAGED-BY:.metadata.labels.app\.kubernetes\.io/managed-by,RELEASE:.metadata.annotations.meta\.helm\.sh/release-name 2>/dev/null | sed 's/^/    /' || true

  info "Deployment / StatefulSet 实际引用的 serviceAccountName："
  if [ -n "$DEPLOY" ]; then
    kubectl get deploy/"$DEPLOY" -n "$NS" -o jsonpath='{.spec.template.spec.serviceAccountName}{"\n"}' 2>/dev/null | sed "s/^/    $DEPLOY -> /" || true
  else
    kubectl get deploy,sts -n "$NS" -o custom-columns=NAME:.metadata.name,SA:.spec.template.spec.serviceAccountName 2>/dev/null | sed 's/^/    /' || true
  fi

  # 身份属性（渲染出的 SA 名 & 集群里同名前缀的 SA 都看）
  info "SA 的身份属性（imagePullSecrets / 注解 / automount）："
  kubectl get sa -n "$NS" -o json 2>/dev/null > "$TMP/sa-all.json" || true
  yq -r '.items[] | [.metadata.name, (.imagePullSecrets // [] | map(.name) | join(",")), ((.metadata.annotations // {}) | keys | join(",")), (.automountServiceAccountToken // "-")] | @tsv' "$TMP/sa-all.json" 2>/dev/null | sed 's/^/    /' || true

  info "最近的 FailedCreate 事件（Pod 起不来时最直接的证据）："
  kubectl get events -n "$NS" --field-selector reason=FailedCreate --sort-by=.lastTimestamp 2>/dev/null | tail -5 | sed 's/^/    /' || true

  # 两份 SA 判定
  yq -r '.items[].metadata.name' "$TMP/sa-all.json" 2>/dev/null > "$TMP/cluster-sa.txt" || true
  RENDERED_SA=$(head -1 "$TMP/sa-names.txt" 2>/dev/null || true)
  if [ -n "$RENDERED_SA" ]; then
    DUP=$(grep -E "(^|-)${RENDERED_SA}\$" "$TMP/cluster-sa.txt" | grep -vx "$RENDERED_SA" || true)
    if [ -n "$DUP" ]; then
      warn "发现疑似'两份 SA'：渲染名=$RENDERED_SA，集群里另有：$(printf '%s' "$DUP" | tr '\n' ' ')"
      warn "  → 老 SA（kubectl 时代，带 imagePullSecrets / 云身份注解 / RBAC 绑定）+ 新 SA（Helm 建的光秃秃）"
      warn "  → 处理顺序：把老 SA 的身份属性补到新 SA → 切引用 → 验证 → 再删旧 SA（docs/09 §3.3）"
    fi
    if grep -qx "$RENDERED_SA" "$TMP/cluster-sa.txt"; then
      ok "集群里存在渲染名同名的 SA：$RENDERED_SA"
    else
      warn "集群里没有名为 $RENDERED_SA 的 SA（还没部署？或名字对不上）"
    fi
  fi
else
  note "--offline：跳过集群层"
fi

summary_exit || exit 1
