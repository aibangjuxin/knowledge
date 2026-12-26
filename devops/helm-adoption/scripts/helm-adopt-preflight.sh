#!/usr/bin/env bash
# helm-adopt-preflight.sh —— 接管前置检查（只读，不改集群、不改 release）
#
# 把 docs/02（前置条件清单）+ docs/05（阶段 0/1 盘点）+ docs/07（必答问题）里
# 能自动化的部分一次性查完：
#   1) 本机 helm 版本到底支持哪些标志、默认 apply 模式是什么
#   2) 集群里是否已有同名 release 残留（deployed / failed / uninstalled）
#   3) 命名空间里对象的 Helm 归属状态（三件套）
#   4) 有没有第二方控制器（Argo CD / Flux / kustomize / kubectl patch ...）
#   5) chart 渲染出的对象集合 vs 线上；hook / resource-policy: keep / CRD
#   6) 给出一条适配当前 helm 版本的接管命令
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-preflight.sh —— 接管前置检查（只读）

用法:
  helm-adopt-preflight.sh -r RELEASE -n NAMESPACE [-c CHART] [选项]

必填:
  -r, --release NAME     Helm release 名（接管后将使用的名字）
  -n, --namespace NS     命名空间

选项:
  -c, --chart PATH       chart 目录 / .tgz（给出后会做"渲染 vs 线上"的对象集合对比、hook 检查）
  -l, --selector SEL     用 label 选择器限定"要接管的对象"（只影响盘点/孤儿清单的展示）
  -f, --values FILE      传给 helm template 的 values 文件（可多次）
      --set K=V          传给 helm template 的 --set（可多次）
      --kinds LIST       覆盖默认盘点的资源类型（逗号分隔，kubectl 写法）
      --offline          不访问集群（只做 helm 版本 / chart 静态检查；跳过集群与 release 检查）
  -h, --help             显示本帮助

退出码:
  0  可以进入下一步（可能有警告）
  1  有阻断性错误（必须先处理）
  2  参数错误

说明:
  * 本脚本只读：唯一会写的是自己的临时文件
  * 真正的"字段级保真度对比"请再跑 scripts/helm-adopt-render-diff.sh
EOF
}

RELEASE=""; NS=""; CHART=""; SELECTOR=""; OFFLINE=0
KINDS="deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding"
VALUES_FILES=(); SET_VALUES=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    -c|--chart) CHART="${2:-}"; shift 2 ;;
    -l|--selector) SELECTOR="${2:-}"; shift 2 ;;
    -f|--values) VALUES_FILES+=("${2:-}"); shift 2 ;;
    --set) SET_VALUES+=("${2:-}"); shift 2 ;;
    --kinds) KINDS="${2:-}"; shift 2 ;;
    --offline) OFFLINE=1; shift ;;
    *) echo "未知参数：$1（用 --help 看用法）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }

require_cmd helm
have yq || warn "未找到 yq（mikefarah/yq v4），部分检查会降级"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-preflight.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# ============================================================
step "1. 工具链与 Helm 能力"
# ============================================================
HV=$(helm version --short 2>/dev/null || echo '')
[ -n "$HV" ] || die "helm 不可用"
info "helm:    $HV"
info "kubectl: $(kubectl version --client 2>/dev/null | head -1 || echo '(未安装)')"
have yq && info "yq:      $(yq --version 2>/dev/null | head -1)"

if helm_has_take_ownership; then
  ok "--take-ownership: 支持（Helm $(helm_version_num)）"
else
  err "--take-ownership: 不支持（需要 Helm >= 3.17）。请走手工打标：scripts/helm-adopt-label.sh 或 docs/03"
fi

if helm_has_server_side; then
  info "--server-side / --force-conflicts: 支持（Helm 4 系）"
  info "默认 apply 模式（helm upgrade --install 走 install 路径时）: 服务端 SSA（ServerSideApply=true）"
  warn "Helm 4 默认用 SSA 接管：线上字段与 chart 不一致时会被其它 field manager 卡住（conflict）。"
  warn "  推荐首次接管显式加 --server-side=false（客户端三方合并，chart 值覆盖、线上独有字段保留）。"
  info "helm list: 默认列出所有状态（Helm 4 没有 -a 标志）"
  info "--wait 取值: watcher | hookOnly（默认） | legacy（--wait=false 已弃用，等价 hookOnly）"
else
  info "--server-side / --force-conflicts: 不支持（Helm 3 系无 SSA 开关，接管即客户端三方合并）"
  info "默认 apply 模式: 客户端三方合并（chart 声明的字段覆盖线上值；线上独有字段保留）"
  info "helm list: 需要 -a 才会列出 failed/uninstalled 等状态"
  info "--wait: 默认 false（不等待）"
fi

# ============================================================
if [ "$OFFLINE" = 1 ]; then
  step "2. 集群检查（--offline：已跳过）"
else
  step "2. 集群与命名空间"
  if ! kube_reachable; then
    err "集群不可达（kubectl get --raw=/version 失败）。检查 kubeconfig/context，或加 --offline"
  else
    SERVER_V=$(kubectl get --raw=/version 2>/dev/null | yq -r '.gitVersion' 2>/dev/null | head -1)
    [ -n "$SERVER_V" ] || SERVER_V="unknown"
    ok "集群可达：context=$(kubectl config current-context 2>/dev/null || echo '?')  server=$SERVER_V"
    if kubectl get namespace "$NS" >/dev/null 2>&1; then
      ok "命名空间存在：$NS"
    else
      err "命名空间不存在：$NS"
    fi
  fi
fi

# ============================================================
step "3. Release 记录（第 1 层：Helm 是不是已经'认识'这个 release）"
# ============================================================
if [ "$OFFLINE" = 0 ] && kube_reachable; then
  echo "--- helm list（所有状态）---"
  helm_list_all -n "$NS" 2>&1 | sed 's/^/  /' || true
  ST=$(helm_list_all -n "$NS" -o json 2>/dev/null | yq -r '.[] | select(.name=="'"$RELEASE"'") | .status' 2>/dev/null | head -1)
  if [ -n "$ST" ]; then
    case "$ST" in
      deployed)
        warn "release \"$RELEASE\" 已存在且状态 deployed —— 这不是'无 release 记录'的接管场景。"
        warn "  此时应走普通 helm upgrade（或先看 scripts/helm-adopt-verify.sh）；带 --take-ownership 重跑也能收敛但会多一个 revision。" ;;
      failed|pending-install|pending-upgrade|pending-rollback)
        warn "release \"$RELEASE\" 有残留记录（status=$ST）——重跑 helm upgrade --install 会走 upgrade 路径而不是 install 路径"
        warn "  失败残留通常是上一次接管半途失败（部分对象已被打标）。修好 chart 后带 --take-ownership 重跑即可收敛。";;
      uninstalled|superseded|*)
        info "release \"$RELEASE\" 已有记录（status=$ST）" ;;
    esac
  else
    ok "没有同名 release 记录（第 1 层缺失 → 用 --install 走首次安装路径）"
  fi
  echo "--- 直接的 release Secret（第 1 层存储）---"
  kubectl get secret -n "$NS" -l "owner=helm,name=$RELEASE" \
    -o custom-columns=NAME:.metadata.name,STATUS:.metadata.labels.status,VERSION:.metadata.labels.version 2>/dev/null | sed 's/^/  /' || true
fi

# ============================================================
step "4. 对象盘点与 Helm 归属状态（第 2 层：三件套）"
# ============================================================
if [ "$OFFLINE" = 0 ] && kube_reachable && kubectl get namespace "$NS" >/dev/null 2>&1; then
  SEL_ARGS=(); if [ -n "$SELECTOR" ]; then SEL_ARGS=(-l "$SELECTOR"); fi
  if [ "${#SEL_ARGS[@]}" -gt 0 ]; then
    kubectl get "$KINDS" -n "$NS" "${SEL_ARGS[@]}" -o name > "$TMP/objs.txt" 2>/dev/null || true
  else
    kubectl get "$KINDS" -n "$NS" -o name > "$TMP/objs.txt" 2>/dev/null || true
  fi
  TOTAL=$(wc -l < "$TMP/objs.txt" | tr -d ' ')
  info "命名空间 $NS 里查到 $TOTAL 个候选对象（$KINDS${SELECTOR:+ ; selector=$SELECTOR}）"
  if [ "$TOTAL" = 0 ]; then
    note "没有查到对象：检查 -n、--selector、--kinds，或确认资源真的在这个命名空间"
  fi
  printf '  %-34s %-14s %-10s %-16s %s\n' "KIND/NAME" "MANAGED-BY" "RELEASE" "RELEASE-NS" "判定"
  while IFS= read -r res; do
    [ -n "$res" ] || continue
    jo=$(kubectl get "$res" -n "$NS" -o json 2>/dev/null) || continue
    mb=$(printf '%s' "$jo" | yq -r '.metadata.labels."app.kubernetes.io/managed-by" // ""' 2>/dev/null)
    rn=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-name" // ""' 2>/dev/null)
    rns=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-namespace" // ""' 2>/dev/null)
    verdict="待接管(无标记)"
    if [ "$mb" = "Helm" ] && [ "$rn" = "$RELEASE" ] && [ "$rns" = "$NS" ]; then
      verdict="已是本 release 的（会走更新）"
    elif [ -n "$rn" ] && [ "$rn" != "$RELEASE" ]; then
      verdict="属于别的 release: $rn"
      warn "$res 已带归属标记，但属于 release \"$rn\" —— 接管会把它抢过来（确认那个 release 是否还活着）"
    elif [ -n "$rn" ] || [ -n "$mb" ]; then
      verdict="归属标记不完整"
      warn "$res 归属标记不完整（managed-by='$mb' release-name='$rn' release-namespace='$rns'）"
    fi
    printf '  %-34s %-14s %-10s %-16s %s\n' "$res" "${mb:-<无>}" "${rn:-<无>}" "${rns:-<无>}" "$verdict"
  done < "$TMP/objs.txt"

  # ---- 第二方控制器检测 ----
  step "4b. 有没有第二个控制器在写这些对象（field manager 分布）"
  : > "$TMP/managers.txt"
  while IFS= read -r res; do
    [ -n "$res" ] || continue
    kubectl get "$res" -n "$NS" --show-managed-fields -o json 2>/dev/null \
      | yq -r '.metadata.managedFields[]?.manager // ""' 2>/dev/null | grep -v '^$' >> "$TMP/managers.txt" || true
  done < "$TMP/objs.txt"
  if [ -s "$TMP/managers.txt" ]; then
    sort "$TMP/managers.txt" | uniq -c | sort -rn | sed 's/^/  /'
    OTHER=$(sort -u "$TMP/managers.txt" | grep -vE '^(helm|Helm|kubectl|kubectl-client-side-apply|kubectl-patch|kubectl-label|kubectl-annotate|kubectl-scale|kubectl-edit|kubectl-rollout|kubectl-create|kubectl-set-last-applied|kube-controller-manager|kube-apiserver|kube-scheduler|kubelet|Go-http-client|unknown|argocd-controller|argocd-application-controller|flux|kustomize-controller)$' || true)
    if [ -n "$OTHER" ]; then
      warn "发现其它 field manager：$(printf '%s' "$OTHER" | tr '\n' ' ')"
      warn "  → 这些可能是 GitOps 控制器 / Operator / 自动化脚本在写同一批对象；接管前先确认谁才是唯一写者（docs/06 §5、docs/07 §3.3）"
    else
      ok "没有明显的外部控制器（只见 helm / kubectl / kube 系统组件）"
    fi
    if grep -q '^argocd' "$TMP/managers.txt" 2>/dev/null || grep -q '^flux' "$TMP/managers.txt" 2>/dev/null || grep -q 'kustomize-controller' "$TMP/managers.txt" 2>/dev/null; then
      err "命中了 GitOps 控制器的 field manager —— 不要让 Helm 和 GitOps 同时管同一批对象（docs/06 方案 D）"
    fi
  else
    note "没有取到 managedFields（对象可能刚被创建，或权限不足）"
  fi
fi

# ============================================================
step "5. Chart 静态检查（渲染、hook、keep、CRD、对象集合对比）"
# ============================================================
if [ -n "$CHART" ]; then
  T_ARGS=(template "$RELEASE" "$CHART" -n "$NS" --include-crds)
  for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && T_ARGS+=(-f "$vf"); done
  for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && T_ARGS+=(--set "$sv"); done
  if helm "${T_ARGS[@]}" > "$TMP/rendered.yaml" 2> "$TMP/template.err"; then
    ok "helm template 渲染成功（$(yq -r '.kind // ""' "$TMP/rendered.yaml" 2>/dev/null | grep -v '^---$' | grep -c . || echo 0) 个对象）"
  else
    err "helm template 失败："
    sed 's/^/    /' "$TMP/template.err" >&2
    summary_exit || true
    exit 1
  fi

  # ---- hook 检测 ----
  yq -r 'select(.metadata.annotations."helm.sh/hook" != null) | (.metadata.annotations."helm.sh/hook" + "  " + .kind + "/" + .metadata.name)' "$TMP/rendered.yaml" 2>/dev/null | sort -u > "$TMP/hooks.txt" || true
  if [ -s "$TMP/hooks.txt" ]; then
    warn "chart 里有 hook 资源（$(wc -l < "$TMP/hooks.txt" | tr -d ' ') 个）："
    sed 's/^/    - /' "$TMP/hooks.txt"
    warn "  首次接管是 install 路径 → pre-install/post-install hook 会被真正执行；务必加 --no-hooks（docs/11 §3）"
  else
    ok "chart 没有 hook"
  fi

  # ---- resource-policy: keep ----
  yq -r 'select(.metadata.annotations."helm.sh/resource-policy" == "keep") | (.kind + "/" + .metadata.name)' "$TMP/rendered.yaml" 2>/dev/null | sort -u > "$TMP/keep.txt" || true
  if [ -s "$TMP/keep.txt" ]; then
    info "带 helm.sh/resource-policy: keep 的对象（uninstall 时会保留）："
    sed 's/^/    - /' "$TMP/keep.txt"
  else
    note "没有对象带 helm.sh/resource-policy: keep —— 确认 docs/07 §3.1：哪些资源在 helm uninstall 时必须保留？"
  fi

  # ---- CRD ----
  if [ -d "$CHART/crds" ]; then
    info "chart 有 crds/ 目录：$(find "$CHART/crds" -maxdepth 1 -type f -exec basename {} \; 2>/dev/null | tr '\n' ' ')"
    note "crds/ 里的 CRD 不被当普通 release 资源管理（只在不存在时创建、不跟随 upgrade、不进 manifest）"
  fi
  yq -r 'select(.kind == "CustomResourceDefinition") | "CRD/" + .metadata.name' "$TMP/rendered.yaml" 2>/dev/null | sort -u > "$TMP/crds-in-templates.txt" || true
  if [ -s "$TMP/crds-in-templates.txt" ]; then
    warn "templates/ 里渲染出了 CRD（会当普通资源接管，注意不可变字段）："
    sed 's/^/    - /' "$TMP/crds-in-templates.txt"
  fi

  # ---- 对象集合对比 ----
  if [ "$OFFLINE" = 0 ] && kube_reachable; then
    step "5b. 对象集合对比：chart 渲染 vs 线上"
    yq -r '(.kind // "") + "/" + (.metadata.name // "")' "$TMP/rendered.yaml" 2>/dev/null | grep -v '^/\|^---' | sort -u > "$TMP/chart-objs.txt" || true
    kubectl get "$KINDS" -n "$NS" -o json 2>/dev/null \
      | yq -r '.items[] | .kind + "/" + .metadata.name' 2>/dev/null | sort -u > "$TMP/live-objs.txt" || true
    MATCHED=$(comm -12 "$TMP/chart-objs.txt" "$TMP/live-objs.txt" | wc -l | tr -d ' ')
    NEW=$(comm -23 "$TMP/chart-objs.txt" "$TMP/live-objs.txt" | wc -l | tr -d ' ')
    EXTRA=$(comm -13 "$TMP/chart-objs.txt" "$TMP/live-objs.txt" | wc -l | tr -d ' ')
    info "chart 渲染 $(wc -l < "$TMP/chart-objs.txt" | tr -d ' ') 个：线上已有 $MATCHED；线上没有（会新建）$NEW；线上多出 $EXTRA"
    if [ "$NEW" -gt 0 ]; then
      warn "chart 里有 $NEW 个对象线上还不存在（接管时会新建）："
      comm -23 "$TMP/chart-objs.txt" "$TMP/live-objs.txt" | head -20 | sed 's/^/    + /'
      note "名字不一致是接管最高危的失败模式（会新建重复资源）→ 先查 docs/04 §4 / docs/09"
    fi
    if [ "$EXTRA" -gt 0 ]; then
      info "线上有 $EXTRA 个对象不在 chart 里（不会被接管，仅供参考）："
      comm -13 "$TMP/chart-objs.txt" "$TMP/live-objs.txt" | head -20 | sed 's/^/    - /'
    fi
  fi
fi

# ============================================================
step "6. 建议的下一步命令（按当前 helm 版本生成）"
# ============================================================
if helm_has_server_side; then
  info "  # 1) 字段级保真度对比（只读）"
  info "  scripts/helm-adopt-render-diff.sh -r $RELEASE -c ${CHART:-<chart-dir>} -n $NS"
  info "  # 2) 服务器 dry-run（只读，只校验归属/渲染；不查 SSA 冲突/immutable）"
  info "  helm upgrade $RELEASE ${CHART:-<chart-dir>} -n $NS --install --take-ownership --no-hooks --server-side=false --dry-run=server --debug"
  info "  # 3) 正式接管（Helm 4：显式 --server-side=false 最稳；失败可重跑）"
  info "  scripts/helm-adopt-take-ownership.sh -r $RELEASE -c ${CHART:-<chart-dir>} -n $NS --apply"
else
  info "  # 1) 字段级保真度对比（只读）"
  info "  scripts/helm-adopt-render-diff.sh -r $RELEASE -c ${CHART:-<chart-dir>} -n $NS"
  info "  # 2) 正式接管（Helm 3.17+：客户端三方合并，无 --server-side 标志）"
  info "  scripts/helm-adopt-take-ownership.sh -r $RELEASE -c ${CHART:-<chart-dir>} -n $NS --apply"
fi

summary_exit
