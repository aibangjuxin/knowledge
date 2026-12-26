#!/usr/bin/env bash
# helm-adopt-verify.sh —— 接管后验收（只读）
#
# 对应 docs/05 阶段 6（验证）+ 验收清单：
#   1) release 记录存在、状态 deployed、有 revision 1
#   2) chart 渲染的每个对象都存在，且归属三件套（managed-by / release-name / release-namespace）正确
#   3) Helm 记录的 manifest == 当前 chart 渲染结果（没人偷偷改过 chart / values）
#   4) 与接管前备份逐字段对比：除归属标记外还有没有别的改动
#   5) 幂等性：再跑一次 helm upgrade --dry-run=server 是否通过
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-verify.sh —— 接管后验收（只读）

用法:
  helm-adopt-verify.sh -r RELEASE -c CHART -n NAMESPACE [选项]

必填:
  -r, --release NAME     release 名
  -c, --chart PATH       chart 目录 / .tgz（用于渲染"应有的对象"）
  -n, --namespace NS     命名空间

选项:
      --backup-dir DIR   接管前备份目录（helm-adopt-backup.sh 的产物）→ 做"除归属标记外是否还有改动"的对比
  -f, --values FILE      传给 helm template 的 values 文件（可多次）
      --set K=V          传给 helm template 的 --set（可多次）
      --skip-idempotency 跳过 helm upgrade --dry-run=server 的幂等性检查
      --skip-manifest-check 跳过"release 记录的 manifest vs 当前渲染"的对比
      --strict           把"与备份有差异"也当作错误（默认只是警告）
  -h, --help             显示本帮助

退出码: 0 通过（可能有警告）；1 有错误
EOF
}

RELEASE=""; CHART=""; NS=""; BACKUP_DIR=""; SKIP_IDEM=0; SKIP_MANIFEST_CHECK=0; STRICT=0
VALUES_FILES=(); SET_VALUES=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -c|--chart) CHART="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
    -f|--values) VALUES_FILES+=("${2:-}"); shift 2 ;;
    --set) SET_VALUES+=("${2:-}"); shift 2 ;;
    --skip-idempotency) SKIP_IDEM=1; shift ;;
    --skip-manifest-check) SKIP_MANIFEST_CHECK=1; shift ;;
    --strict) STRICT=1; shift ;;
    *) echo "未知参数：$1（用 --help 看帮助）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$CHART" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }

require_cmd helm
require_cmd kubectl
require_yq_v4
kube_reachable || die "集群不可达"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-verify.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# ============================================================
step "1. Release 记录（第 1 层）"
# ============================================================
ST=$(helm_list_all -n "$NS" -o json 2>/dev/null | yq -r '.[] | select(.name=="'"$RELEASE"'") | .status' 2>/dev/null | head -1)
if [ -z "$ST" ]; then
  err "helm list 里没有 release \"$RELEASE\"（命名空间 $NS）→ 接管没有成功"
  summary_exit || true; exit 1
fi
if [ "$ST" = "deployed" ]; then ok "release \"$RELEASE\" 状态 deployed"
else err "release \"$RELEASE\" 状态是 $ST（期望 deployed）；helm history 看原因"; fi

helm history "$RELEASE" -n "$NS" 2>&1 | tail -n +1 | sed 's/^/    /' || true
FIRST=$(helm history "$RELEASE" -n "$NS" -o json 2>/dev/null | yq -r '.[0].revision // ""' 2>/dev/null | head -1)
[ -n "$FIRST" ] && ok "最早 revision = $FIRST（接管建立的基线；helm rollback 只能回到它，回不到接管前）"

# ============================================================
step "2. chart 渲染 + 归属三件套检查（第 2 层）"
# ============================================================
T_ARGS=(template "$RELEASE" "$CHART" -n "$NS" --include-crds)
for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && T_ARGS+=(-f "$vf"); done
for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && T_ARGS+=(--set "$sv"); done
helm "${T_ARGS[@]}" > "$TMP/rendered.yaml" 2> "$TMP/err" || { err "helm template 失败："; sed 's/^/    /' "$TMP/err" >&2; summary_exit || true; exit 1; }
split_yaml "$TMP/rendered.yaml" "$TMP/rendered"

N_OK=0; N_BAD=0; N_HOOK=0
# hook 对象（带 helm.sh/hook 注解）不按"归属三件套"检查、也不在 release 记录里：单独计数后排除
: > "$TMP/objs.txt"
while IFS= read -r rf; do
  [ -n "$rf" ] || continue
  if [ -n "$(yq_get "$rf" '.metadata.annotations["helm.sh/hook"]')" ]; then
    N_HOOK=$((N_HOOK + 1))
    note "跳过 hook 对象：$(yq_get "$rf" '.kind')/$(yq_get "$rf" '.metadata.name')（注解 helm.sh/hook=$(yq_get "$rf" '.metadata.annotations["helm.sh/hook"]')）"
  else
    printf '%s\n' "$rf" >> "$TMP/objs.txt"
  fi
done <<< "$(find "$TMP/rendered" -type f -name '*.yml' | sort)"
[ "$N_HOOK" -gt 0 ] && info "chart 里有 $N_HOOK 个 hook 对象（不参与归属检查；见 docs/11 §3）"
OBJ_FILES=$(cat "$TMP/objs.txt")
while IFS= read -r rf; do
  [ -n "$rf" ] || continue
  kind=$(yq_get "$rf" '.kind'); name=$(yq_get "$rf" '.metadata.name')
  onamespace=$(yq_get "$rf" '.metadata.namespace'); [ -n "$onamespace" ] || onamespace="$NS"
  if ! jo=$(kubectl get "$kind/$name" -n "$onamespace" -o json 2>/dev/null); then
    err "$kind/$name 在 $onamespace 不存在（chart 渲染了它）"; N_BAD=$((N_BAD + 1)); continue
  fi
  mb=$(printf '%s' "$jo" | yq -r '.metadata.labels."app.kubernetes.io/managed-by" // ""')
  rn=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-name" // ""')
  rns=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-namespace" // ""')
  if [ "$mb" = "Helm" ] && [ "$rn" = "$RELEASE" ] && [ "$rns" = "$NS" ]; then
    N_OK=$((N_OK + 1)); ok "$kind/$name 归属正确（managed-by=Helm, release=$RELEASE, ns=$NS）"
  else
    N_BAD=$((N_BAD + 1))
    err "$kind/$name 归属不对：managed-by='${mb:-<无>}' release-name='${rn:-<无>}' release-namespace='${rns:-<无>}'"
  fi
  if [ -n "$(printf '%s' "$jo" | yq -r '.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration" // ""')" ]; then
    note "$kind/$name 还带 kubectl.kubernetes.io/last-applied-configuration（旧的 kubectl apply 痕迹；不致命，建议清掉，见 docs/11）"
  fi
done <<< "$OBJ_FILES"
info "归属检查：通过 $N_OK，失败 $N_BAD"

# ============================================================
step "3. Helm 记录的 manifest vs 当前 chart 渲染"
# ============================================================
if [ "$SKIP_MANIFEST_CHECK" = 0 ]; then
  helm get manifest "$RELEASE" -n "$NS" > "$TMP/release-manifest.yaml" 2>/dev/null || true
  split_yaml "$TMP/release-manifest.yaml" "$TMP/release"
  MISMATCH=0
  while IFS= read -r rf; do
    [ -n "$rf" ] || continue
    bn=$(basename "$rf")
    kind=$(yq_get "$rf" '.kind'); name=$(yq_get "$rf" '.metadata.name')
    rl="$TMP/release/$bn"
    if [ ! -f "$rl" ]; then warn "$kind/$name 在 chart 里有、在 release 记录的 manifest 里没有（chart 改过？）"; MISMATCH=$((MISMATCH + 1)); continue; fi
    render_props "$rf" "$(norm_expr_no_helm_meta)" > "$TMP/a.props"
    render_props "$rl" "$(norm_expr_no_helm_meta)" > "$TMP/b.props"
    D=$(classify_props "$TMP/a.props" "$TMP/b.props" | grep -cv '^SAME' || true)
    if [ "${D:-0}" -gt 0 ]; then
      MISMATCH=$((MISMATCH + 1))
      warn "$kind/$name 当前渲染与 release 记录有 $D 处不同（例子："
      classify_props "$TMP/a.props" "$TMP/b.props" | grep -v '^SAME' | head -5 | sed 's/^/      /'
      warn "   → chart/values 在接管后被改过，或接管用的 values 与现在不同；跑一次 helm upgrade 让记录追平"
    fi
  done <<< "$OBJ_FILES"
  # release 里有而 chart 没有的
  for rl in "$TMP/release"/*.yml; do
    [ -f "$rl" ] || continue
    if [ ! -f "$TMP/rendered/$(basename "$rl")" ]; then
      warn "release 记录的 manifest 里有 $(yq_get "$rl" '.kind')/$(yq_get "$rl" '.metadata.name')，但当前 chart 不再渲染它（下次 upgrade 会尝试删除）"
      MISMATCH=$((MISMATCH + 1))
    fi
  done
  if [ "$MISMATCH" = 0 ]; then ok "release 记录与当前 chart 渲染一致"; fi
fi

# ============================================================
step "4. 与接管前备份逐字段对比（除归属标记外是否还有改动）"
# ============================================================
if [ -n "$BACKUP_DIR" ]; then
  if [ ! -d "$BACKUP_DIR/manifests" ]; then
    err "备份目录缺少 manifests/：$BACKUP_DIR"
  else
    N_SAME=0; N_CHANGED=0; TOTAL_CHANGED=0
    for bf in "$BACKUP_DIR/manifests"/*.yaml; do
      [ -f "$bf" ] || continue
      kind=$(yq_get "$bf" '.kind'); name=$(yq_get "$bf" '.metadata.name')
      onamespace=$(yq_get "$bf" '.metadata.namespace'); [ -n "$onamespace" ] || onamespace="$NS"
      if ! kubectl get "$kind/$name" -n "$onamespace" -o yaml > "$TMP/live.yaml" 2>/dev/null; then
        err "$kind/$name 现在不存在（接管前备份里有）"; TOTAL_CHANGED=$((TOTAL_CHANGED + 1)); continue
      fi
      EXPR=$(norm_expr_no_helm_meta)
      render_props "$bf" "$EXPR" > "$TMP/bk.props"
      render_props "$TMP/live.yaml" "$EXPR" > "$TMP/live.props"
      classify_props "$TMP/bk.props" "$TMP/live.props" > "$TMP/cls.txt"
      ND=$(grep -c '^DIFF' "$TMP/cls.txt" || true)
      NA=$(grep -c '^ADD' "$TMP/cls.txt" || true)
      NL=$(grep -c '^LIVEONLY' "$TMP/cls.txt" || true)
      if [ "${ND:-0}" -eq 0 ] && [ "${NA:-0}" -eq 0 ] && [ "${NL:-0}" -eq 0 ]; then
        N_SAME=$((N_SAME + 1)); ok "$kind/$name 与备份一致（忽略归属标记 / 集群生成字段）"
      else
        N_CHANGED=$((N_CHANGED + 1)); TOTAL_CHANGED=$((TOTAL_CHANGED + ND + NA + NL))
        warn "$kind/$name 与备份有差异：改动=$ND 被去掉=$NA 新增=$NL"
        if [ "${ND:-0}" -gt 0 ]; then grep '^DIFF' "$TMP/cls.txt" | head -10 | while IFS=$'\t' read -r _ k a b; do note "改动  $k : 备份=$a  现在=$b"; done; fi
        if [ "${NA:-0}" -gt 0 ]; then grep '^ADD' "$TMP/cls.txt" | head -10 | while IFS=$'\t' read -r _ k a; do note "被去掉 $k（备份=$a）"; done; fi
        if [ "${NL:-0}" -gt 0 ]; then grep '^LIVEONLY' "$TMP/cls.txt" | head -10 | while IFS=$'\t' read -r _ k b; do note "新增  $k = $b"; done; fi
      fi
    done
    if [ "$N_CHANGED" = 0 ]; then
      ok "备份对比：$N_SAME 个对象全部一致（接管没有引入非预期改动）"
    else
      if [ "$STRICT" = 1 ]; then err "备份对比：$N_CHANGED 个对象与备份不一致（共 $TOTAL_CHANGED 处）"
      else warn "备份对比：$N_CHANGED 个对象与备份不一致（共 $TOTAL_CHANGED 处）—— 确认这些正是你预期由 chart 覆盖的字段"; fi
    fi
  fi
else
  note "没给 --backup-dir：跳过'与接管前对比'。建议带上：--backup-dir <helm-adopt-backup-xxx>"
fi

# ============================================================
step "5. 幂等性：再跑一次 helm upgrade --dry-run=server"
# ============================================================
if [ "$SKIP_IDEM" = 0 ]; then
  UP_ARGS=(upgrade "$RELEASE" "$CHART" -n "$NS" --dry-run=server --no-hooks)
  for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && UP_ARGS+=(-f "$vf"); done
  for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && UP_ARGS+=(--set "$sv"); done
  if helm "${UP_ARGS[@]}" > "$TMP/idem.log" 2>&1; then
    ok "dry-run 通过（chart 与当前 release 状态相容）"
  else
    err "helm upgrade --dry-run=server 失败："
    tail -5 "$TMP/idem.log" | sed 's/^/    /' >&2
  fi
  note "Helm 的 dry-run 不打印 patch 明细；要确认'再 upgrade 一次不会改东西'，用："
  note "  scripts/helm-adopt-render-diff.sh -r $RELEASE -c $CHART -n $NS   （此时线上已有归属标记，结果应全为一致）"
fi

summary_exit || exit 1
exit 0
