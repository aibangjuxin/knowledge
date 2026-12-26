#!/usr/bin/env bash
# helm-adopt-take-ownership.sh —— 方案 A：helm upgrade --install --take-ownership
#
# 默认只做"服务器 dry-run"，不会写集群；加 --apply 才真正接管（会二次确认）。
#
# 它替你处理了 Helm 3 / Helm 4 的标志差异：
#   * --take-ownership   两边都一样（Helm >= 3.17）
#   * Helm 4 的 `helm upgrade --install` 默认走服务端 SSA（ServerSideApply=true）
#     → 本脚本默认显式加 --server-side=false（客户端三方合并，最稳），想要 SSA 用 --server-side server
#   * Helm 3 没有 --server-side / --force-conflicts，本脚本不会传
#   * Helm 4 的 --wait 是策略（watcher|hookOnly|legacy，默认 hookOnly）；Helm 3 是布尔 --wait
#   * Helm 4 的 `helm list` 没有 -a；Helm 3 需要 -a
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-take-ownership.sh —— 接管既有资源（方案 A）

用法:
  helm-adopt-take-ownership.sh -r RELEASE -c CHART -n NAMESPACE [选项]

必填:
  -r, --release NAME     release 名
  -c, --chart PATH       chart 目录 / .tgz
  -n, --namespace NS     命名空间

选项:
      --apply            真正执行接管（默认只做 server dry-run）
      --yes              跳过交互确认（配合 --apply）
      --server-side MODE  Helm 4 的 apply 模式：client（默认，→ --server-side=false）| server | auto
                          （Helm 3 没有这个开关，传了也会被忽略并提示）
      --force-conflicts   配合 --server-side server：SSA 冲突时强制覆盖（Helm 4）
      --allow-hooks       不自动加 --no-hooks（默认加：首次接管走 install 路径，hook 会被真正执行）
      --wait MODE         watcher | hookOnly（默认） | legacy | none —— 是否等资源就绪
      --timeout DUR       单步操作超时（默认 10m）
      --history-max N     revision 保留数（默认 20）
  -f, --values FILE      额外 values 文件（可多次）
      --set K=V           额外 --set（可多次）
      --skip-crds         不安装 crds/ 里的 CRD
      --backup-dir DIR    已做的备份目录（仅用于确认存在性检查）
      --skip-backup-check 明确跳过"必须先备份"的检查（不建议）
      --no-dry-run        跳过 dry-run 直接执行（配合 --apply；不建议）
  -h, --help             显示本帮助

例子:
  # 只看 dry-run 结果（不改集群）
  helm-adopt-take-ownership.sh -r myapp -c ./chart -n myapp-ns

  # 已备份 → 真正接管
  helm-adopt-take-ownership.sh -r myapp -c ./chart -n myapp-ns \
      --backup-dir ./helm-adopt-backup-myapp-ns-20260101-120000 --apply --yes

  # Helm 4 上想用 SSA 接管（冲突时强制以 chart 为准）
  helm-adopt-take-ownership.sh -r myapp -c ./chart -n myapp-ns --server-side server --force-conflicts --apply

退出码: 0 成功 / dry-run 通过；1 失败；2 参数错误
EOF
}

RELEASE=""; CHART=""; NS=""
APPLY=0; YES=0; MODE="client"; FORCE_CONFLICTS=0; ALLOW_HOOKS=0
WAIT_MODE="hookOnly"; TIMEOUT="10m"; HISTORY_MAX=20; SKIP_CRDS=0
BACKUP_DIR=""; SKIP_BACKUP_CHECK=0; NO_DRY_RUN=0
VALUES_FILES=(); SET_VALUES=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -c|--chart) CHART="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --yes) YES=1; shift ;;
    --server-side) MODE="${2:-}"; shift 2 ;;
    --force-conflicts) FORCE_CONFLICTS=1; shift ;;
    --allow-hooks) ALLOW_HOOKS=1; shift ;;
    --wait) WAIT_MODE="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    --history-max) HISTORY_MAX="${2:-}"; shift 2 ;;
    -f|--values) VALUES_FILES+=("${2:-}"); shift 2 ;;
    --set) SET_VALUES+=("${2:-}"); shift 2 ;;
    --skip-crds) SKIP_CRDS=1; shift ;;
    --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
    --skip-backup-check) SKIP_BACKUP_CHECK=1; shift ;;
    --no-dry-run) NO_DRY_RUN=1; shift ;;
    *) echo "未知参数：$1（用 --help 看用法）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$CHART" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }

require_cmd helm
require_yq_v4

# ---------- 1. 版本能力 ----------
step "1. 版本与能力"
info "helm: $(helm version --short 2>/dev/null)"
helm_has_take_ownership || die "--take-ownership 需要 Helm >= 3.17（当前 $(helm_version_num)）。请用手工打标方案：scripts/helm-adopt-label.sh"
ok "--take-ownership 可用"

HELM4=0; helm_has_server_side && HELM4=1

# ---------- 2. chart 静态检查 ----------
step "2. chart 渲染检查"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-take.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
T_ARGS=(template "$RELEASE" "$CHART" -n "$NS")
for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && T_ARGS+=(-f "$vf"); done
for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && T_ARGS+=(--set "$sv"); done
if helm "${T_ARGS[@]}" > "$TMP/rendered.yaml" 2> "$TMP/err"; then
  NOBJ=$(yq -r '.kind // ""' "$TMP/rendered.yaml" 2>/dev/null | grep -v '^---$' | grep -c . || true)
  ok "helm template 成功（$NOBJ 个对象）"
else
  err "helm template 失败："; sed 's/^/    /' "$TMP/err" >&2; exit 1
fi

# hook 检测
NHOOK=$(yq -r 'select(.metadata.annotations."helm.sh/hook" != null) | .metadata.name' "$TMP/rendered.yaml" 2>/dev/null | grep -c . || true)
if [ "${NHOOK:-0}" -gt 0 ] && [ "$ALLOW_HOOKS" = 1 ]; then
  warn "chart 里有 $NHOOK 个 hook，且你指定了 --allow-hooks：接管（install 路径）会真正执行 pre-install / post-install hook"
fi

# ---------- 3. 备份检查 ----------
step "3. 备份检查"
if [ -n "$BACKUP_DIR" ]; then
  if [ -d "$BACKUP_DIR/manifests" ]; then
    ok "备份目录存在：$BACKUP_DIR"
  else
    warn "备份目录缺少 manifests/ 子目录：$BACKUP_DIR（确认是不是 helm-adopt-backup.sh 生成的）"
  fi
else
  if [ "$APPLY" = 1 ] && [ "$SKIP_BACKUP_CHECK" != 1 ]; then
    die "接管前必须先备份（docs/05 阶段 2）。先跑 scripts/helm-adopt-backup.sh -n $NS -r $RELEASE，再用 --backup-dir 传入；确实不要备份则加 --skip-backup-check"
  fi
  if [ "$SKIP_BACKUP_CHECK" != 1 ]; then
    note "还没备份：真正执行前请先跑 scripts/helm-adopt-backup.sh -n $NS -r $RELEASE"
  fi
fi

# ---------- 4. 集群与 release 现状 ----------
step "4. 集群与 release 现状"
if kube_reachable; then
  ok "集群可达（context=$(kubectl config current-context 2>/dev/null || echo '?')）"
else
  die "集群不可达（kubectl get --raw=/version 失败）"
fi
kubectl get namespace "$NS" >/dev/null 2>&1 || die "命名空间不存在：$NS"

echo "  helm list（所有状态）:"
helm_list_all -n "$NS" 2>&1 | sed 's/^/    /' || true
if HAS_REL=$(helm_list_all -n "$NS" -o json 2>/dev/null | yq -r '.[] | select(.name=="'"$RELEASE"'") | .status' 2>/dev/null | head -1); [ -n "$HAS_REL" ]; then
  info "  同名 release \"$RELEASE\" 已存在，状态=$HAS_REL"
  case "$HAS_REL" in
    deployed) warn "已 deployed：本次不是接管，而是普通 upgrade（仍会带 --take-ownership，行为上等同普通升级）" ;;
    failed|pending-*)
      warn "残留状态 $HAS_REL：本次会走 upgrade 路径（不是 install 路径）—— 这通常意味着上一次接管半途失败，修好 chart 后重跑即可收敛" ;;
    uninstalled) info "状态 uninstalled：Helm 4 的 upgrade --install 会自动复用这个名字（等价 --replace）" ;;
  esac
else
  ok "没有同名 release 记录 → 走 install 路径（首次接管）"
fi

# ---------- 5. 组装命令 ----------
step "5. 组装接管命令"
CMD=(helm upgrade "$RELEASE" "$CHART" --install --take-ownership -n "$NS")
CMD+=(--history-max "$HISTORY_MAX" --timeout "$TIMEOUT")
if [ "$ALLOW_HOOKS" != 1 ]; then CMD+=(--no-hooks); fi
if [ "$SKIP_CRDS" = 1 ]; then CMD+=(--skip-crds); fi

if [ "$HELM4" = 1 ]; then
  case "$MODE" in
    client) CMD+=(--server-side=false) ;;
    server) CMD+=(--server-side=true) ;;
    auto)   CMD+=(--server-side=auto) ;;
    *) die "--server-side 只接受 client|server|auto（收到：$MODE）" ;;
  esac
  [ "$FORCE_CONFLICTS" = 1 ] && CMD+=(--force-conflicts)
  case "$WAIT_MODE" in
    watcher)  CMD+=(--wait) ;;                  # --wait 裸写 = watcher（等资源就绪）
    hookOnly|none) : ;;                          # Helm 4 默认就是 hookOnly → 不用传
    legacy)   CMD+=(--wait=legacy) ;;
    *) die "--wait 只接受 watcher|hookOnly|legacy|none（收到：$WAIT_MODE）" ;;
  esac
else
  if [ "$MODE" != "client" ]; then
    warn "Helm 3 没有 --server-side / --force-conflicts 开关，已忽略（Helm 3 的接管就是客户端三方合并）"
  fi
  case "$WAIT_MODE" in
    watcher) CMD+=(--wait) ;;
    hookOnly|none) : ;;
    legacy) warn "Helm 3 没有 --wait=legacy，已忽略" ;;
  esac
fi
for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && CMD+=(-f "$vf"); done
for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && CMD+=(--set "$sv"); done

print_cmd() { printf '  '; printf '%q ' "$@"; printf '\n'; }
info "命令："
print_cmd "${CMD[@]}"

if [ "$HELM4" = 1 ] && [ "$MODE" = "server" ] && [ "$FORCE_CONFLICTS" != 1 ]; then
  warn "SSA 模式且没加 --force-conflicts：线上字段被其它 field manager 以不同值持有时会报 conflict（实测错误形如：Apply failed with N conflict: conflict with \"kubectl-patch\" using apps/v1: .spec.replicas）"
fi

# ---------- 6. server dry-run ----------
if [ "$NO_DRY_RUN" = 1 ]; then
  warn "已跳过 server dry-run（--no-dry-run）"
else
  step "6. 服务器 dry-run（只读；只校验归属 / 模板渲染）"
  if "${CMD[@]}" --dry-run=server --debug > "$TMP/dryrun.log" 2>&1; then
    ok "dry-run 通过（exit 0）—— 只代表归属校验 + 模板渲染没问题"
    grep -E '^(COMPUTED VALUES|HOOKS|MANIFEST):' "$TMP/dryrun.log" | sed 's/^/    输出段落: /' || true
    note "注意：Helm 的 dry-run 只打印渲染结果（COMPUTED VALUES/HOOKS/MANIFEST），不打印 patch 明细，"
    note "      也不查 SSA 冲突 / field is immutable（实测：这两类错误 dry-run 都 exit 0，真 apply 才失败）。"
    note "      字段级差异请用 scripts/helm-adopt-render-diff.sh 或下面的 kubectl diff。"
  else
    err "dry-run 失败："
    grep -iE 'error|conflict|ownership|immutable|invalid|denied' "$TMP/dryrun.log" | head -20 | sed 's/^/    /' >&2 || true
    tail -5 "$TMP/dryrun.log" | sed 's/^/    /' >&2
    echo >&2
    case "$(cat "$TMP/dryrun.log")" in
      *"cannot reuse a name"*|*"cannot re-use a name"*)
        err "→ release 名被占用：确认 helm list 里那个同名 release 是否残留；或换名 / helm uninstall 清理" ;;
      *"cannot be imported into the current release"*)
        err "→ 归属校验失败（未加 --take-ownership 才会出现；或对象属于别的 release）" ;;
      *conflict*)
        err "→ SSA 字段冲突：加 --force-conflicts（chart 赢），或改用 --server-side client" ;;
      *immutable*)
        err "→ 不可变字段冲突：修 chart 对齐线上（docs/04 §2.2）" ;;
    esac
    exit 1
  fi

  # 6b. kubectl diff：在"不动集群"的前提下抓 field is immutable 的服务端校验
  if have kubectl && kube_reachable; then
    step "6b. kubectl diff（服务端校验；能抓 field is immutable）"
    helm "${T_ARGS[@]}" > "$TMP/rendered-for-diff.yaml" 2>/dev/null || true
    set +e
    kubectl diff -f "$TMP/rendered-for-diff.yaml" > "$TMP/kdiff.log" 2>&1
    KRC=$?
    set -e
    if [ "$KRC" = 0 ]; then
      ok "kubectl diff：线上与渲染结果一致（无差异）"
    elif [ "$KRC" = 1 ]; then
      warn "kubectl diff：存在字段差异（exit 1）—— 请对照 scripts/helm-adopt-render-diff.sh 的 DIFF/ADD 清单确认是否可接受"
    else
      if grep -qiE 'immutable|is invalid' "$TMP/kdiff.log"; then
        err "kubectl diff：服务端校验不通过（不可变字段冲突等）—— 不能接管，先修 chart："
        grep -iE 'immutable|is invalid' "$TMP/kdiff.log" | head -5 | sed 's/^/    /' >&2
        exit 1
      else
        warn "kubectl diff 执行失败（exit $KRC，可能权限/连接问题）—— 跳过"
        head -3 "$TMP/kdiff.log" | sed 's/^/    /' >&2 || true
      fi
    fi
  fi
fi

# ---------- 7. 真正执行 ----------
if [ "$APPLY" != 1 ]; then
  step "7. 未加 --apply：到此为止（没有写集群）"
  info "确认无误后重跑，加 --apply（建议同时加 --backup-dir <备份目录>）："
  info "  $0 -r $RELEASE -c $CHART -n $NS --apply --backup-dir ./helm-adopt-backup-..."
  exit 0
fi

step "7. 执行接管（写集群）"
if [ "$YES" != 1 ]; then
  printf '即将执行：\n'; print_cmd "${CMD[@]}"
  printf '确认接管 release "%s" 到命名空间 %s ？(yes/NO) ' "$RELEASE" "$NS"
  read -r ans
  [ "$ans" = "yes" ] || { info "已取消"; exit 0; }
fi

set +e
"${CMD[@]}"
RC=$?
set -e
if [ "$RC" != 0 ]; then
  err "接管命令失败（exit $RC）"
  info "当前状态："
  helm_list_all -n "$NS" 2>&1 | sed 's/^/    /' || true
  info "常见原因："
  info "  - SSA 冲突（Helm 4 默认）：加 --force-conflicts，或 --server-side client 重跑"
  info "  - 不可变字段冲突：修 chart（docs/04 §2.2）"
  info "  - 部分对象已被打标：这是正常的中间态，修好后用同一条命令重跑即可（幂等）"
  exit 1
fi

step "8. 接管返回成功 —— 下一步"
info "  helm list -n $NS"
info "  helm history $RELEASE -n $NS"
if [ -n "$BACKUP_DIR" ]; then
  info "  scripts/helm-adopt-verify.sh -r $RELEASE -c $CHART -n $NS --backup-dir $BACKUP_DIR"
else
  info "  scripts/helm-adopt-verify.sh -r $RELEASE -c $CHART -n $NS"
fi
info "（如果 dry-run 是通过但正式执行失败，看上面的错误提示；同一命令可反复重跑）"
