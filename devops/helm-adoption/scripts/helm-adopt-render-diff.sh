#!/usr/bin/env bash
# helm-adopt-render-diff.sh —— Chart 保真度对比（接管前最重要的一步）
#
# 把 `helm template` 的渲染结果与集群里"线上实际对象"逐字段对比，按三类输出：
#   DIFF      chart 里写了、线上也有但值不同   → 接管时会被 chart 覆盖（chart 赢）
#   ADD       chart 里写了、线上没有            → 接管时会被加上
#   KEEP-LIVE 线上有、chart 没写               → 接管时保留（不会被删！见 docs/04、docs/10）
# 并单独检出不可变字段冲突（selector / clusterIP / PVC 规格等）。
#
# 用法示例：
#   scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns
#   scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns --live-dir ./backup-xxx/manifests
#   scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns -f values-prod.yaml --set replicas=3
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-render-diff.sh —— Chart 保真度对比（接管前只读检查，不改集群）

用法:
  helm-adopt-render-diff.sh -r RELEASE -c CHART -n NAMESPACE [选项]

必填:
  -r, --release NAME       Helm release 名（接管后将使用的名字）
  -c, --chart PATH         chart 目录或 .tgz
  -n, --namespace NS       命名空间

选项:
      --live-dir DIR       不从集群取线上对象，而用该目录下的 YAML 文件（备份目录 / 导出文件）
      --out DIR            把渲染结果、线上对象、报告写到该目录（默认用临时目录，结束删除）
  -l, --selector SEL       只报告带该 label 选择器的线上对象（对"线上有、chart 没有"的清单生效）
  -f, --values FILE        传给 helm template 的 values 文件（可多次）
      --set K=V            传给 helm template 的 --set（可多次）
      --no-ignore-defaults 不忽略服务器默认值噪声（Deployment/Service 的默认字段会大量出现）
      --show-keep          打印 KEEP-LIVE 明细（默认只计数）
      --report-only        只出报告，不以退出码表示"有差异"
      --keep-nodeport      不忽略 NodePort/ClusterIP 之类服务端分配字段
  -h, --help               显示本帮助

退出码:
  0  无 DIFF / ADD / 不可变冲突（保真度达标）
  1  存在 DIFF / ADD / 不可变冲突
  2  执行出错（helm template 失败、集群不可达等）

判定口径（重要）:
  * 接管（--take-ownership）时 Helm 的 patch 基准是"渲染结果"本身：
    - chart 声明的字段 → 覆盖线上值（DIFF 必须逐条确认）
    - chart 没声明的线上字段 → 保留（KEEP-LIVE 一般不用管；但若它本该由 chart 管，说明 chart 漏了）
    - 不可变字段冲突（selector / clusterIP / storageClassName …）→ 接管会直接失败，必须先修
  * 详细原理见 docs/04-chart-fidelity.md、docs/10-verification-recipes.md
EOF
}

RELEASE=""; CHART=""; NS=""; LIVE_DIR=""; OUT_DIR=""; SELECTOR=""
IGNORE_DEFAULTS=1; SHOW_KEEP=0; REPORT_ONLY=0; KEEP_NODEPORT=0
VALUES_FILES=(); SET_VALUES=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -c|--chart)   CHART="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    --live-dir)   LIVE_DIR="${2:-}"; shift 2 ;;
    --out)        OUT_DIR="${2:-}"; shift 2 ;;
    -l|--selector) SELECTOR="${2:-}"; shift 2 ;;
    -f|--values)  VALUES_FILES+=("${2:-}"); shift 2 ;;
    --set)        SET_VALUES+=("${2:-}"); shift 2 ;;
    --no-ignore-defaults) IGNORE_DEFAULTS=0; shift ;;
    --show-keep)  SHOW_KEEP=1; shift ;;
    --report-only) REPORT_ONLY=1; shift ;;
    --keep-nodeport) KEEP_NODEPORT=1; shift ;;
    *) echo "未知参数：$1（用 --help 看用法）" >&2; exit 2 ;;
  esac
done

[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$CHART" ]   || { usage >&2; exit 2; }
[ -n "$NS" ]      || { usage >&2; exit 2; }

require_cmd helm
require_yq_v4
if [ -z "$LIVE_DIR" ]; then require_cmd kubectl; fi

# ---------- 工作目录 ----------
if [ -n "$OUT_DIR" ]; then
  WORK="$OUT_DIR"; mkdir -p "$WORK"
  CLEANUP=0
else
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-diff.XXXXXX")
  CLEANUP=1
fi
# shellcheck disable=SC2329
cleanup() { if [ "$CLEANUP" = 1 ]; then rm -rf "$WORK"; fi; }
trap cleanup EXIT

RENDERED="$WORK/rendered.yaml"
mkdir -p "$WORK/rendered" "$WORK/live"
REPORT="$WORK/report.txt"
: > "$REPORT"

# ---------- 1. 渲染 chart ----------
step "1. 渲染 chart：helm template $RELEASE $CHART -n $NS"
TEMPLATE_ARGS=(template "$RELEASE" "$CHART" -n "$NS" --include-crds)
for vf in "${VALUES_FILES[@]:-}"; do [ -n "$vf" ] && TEMPLATE_ARGS+=(-f "$vf"); done
for sv in "${SET_VALUES[@]:-}"; do [ -n "$sv" ] && TEMPLATE_ARGS+=(--set "$sv"); done
if ! helm "${TEMPLATE_ARGS[@]}" > "$RENDERED" 2> "$WORK/template.err"; then
  err "helm template 失败："
  cat "$WORK/template.err" >&2
  exit 2
fi
if [ ! -s "$RENDERED" ]; then
  warn "helm template 没有渲染出任何对象（chart 为空？）"
fi
split_yaml "$RENDERED" "$WORK/rendered"
RENDERED_COUNT=$(find "$WORK/rendered" -type f -name '*.yml' | wc -l | tr -d ' ')
info "渲染出 $RENDERED_COUNT 个对象 → $WORK/rendered/"

# ---------- 2. 准备"线上"对象 ----------
LIVE_SRC=""
if [ -n "$LIVE_DIR" ]; then
  step "2. 线上对象来源：目录 $LIVE_DIR（离线模式）"
  [ -d "$LIVE_DIR" ] || die "目录不存在：$LIVE_DIR"
  LIVE_SRC="$WORK/live-raw.yaml"
  : > "$LIVE_SRC"
  find "$LIVE_DIR" -maxdepth 2 -type f \( -name '*.yaml' -o -name '*.yml' \) -print0 2>/dev/null \
    | sort -z | while IFS= read -r -d '' f; do cat "$f" >> "$LIVE_SRC"; printf '\n---\n' >> "$LIVE_SRC"; done
  split_yaml "$LIVE_SRC" "$WORK/live"
  info "线上对象：$(find "$WORK/live" -type f -name '*.yml' | wc -l | tr -d ' ') 个（来自目录）"
else
  step "2. 线上对象来源：集群（kubectl get）"
  kube_reachable || { err "集群不可达（kubectl get --raw=/version 失败）。离线对比请用 --live-dir。"; exit 2; }
  info "集群可读；按渲染出的对象逐个从集群取实时状态"
fi

# ---------- 3. 逐对象对比 ----------
step "3. 逐对象对比（chart vs 线上）"

NEW_COUNT=0; MATCHED=0; DIFF_TOTAL=0; ADD_TOTAL=0; KEEP_TOTAL=0; IMMUTABLE_TOTAL=0; DEFAULT_TOTAL=0; ERROR_OBJ=0; HOOK_COUNT=0

fmt_val() { # 缩短长值
  local v="$1"
  if [ "${#v}" -gt 120 ]; then v="${v:0:117}..."; fi
  printf '%s' "$v"
}

emit() { printf '%s\n' "$*" >> "$REPORT"; }

# 列出 chart 渲染出的全部对象（按文件名排序，稳定输出）
OBJ_FILES=$(find "$WORK/rendered" -type f -name '*.yml' | sort)
while IFS= read -r rf; do
  [ -n "$rf" ] || continue
  kind=$(yq_get "$rf" '.kind')
  name=$(yq_get "$rf" '.metadata.name')
  onamespace=$(yq_get "$rf" '.metadata.namespace')
  [ -n "$onamespace" ] || onamespace="$NS"
  label="$kind/$name"

  emit "────────────────────────────────────────────────────────────"
  emit "$label   (namespace: $onamespace)"

  # ---- hook 对象：不参与保真度对比（生命周期由 helm.sh/hook 控制；首次接管还带了 --no-hooks） ----
  if [ -n "$(yq_get "$rf" '.metadata.annotations["helm.sh/hook"]')" ]; then
    HOOK_COUNT=$((HOOK_COUNT + 1))
    emit "  HOOK   : 注解 helm.sh/hook=$(yq_get "$rf" '.metadata.annotations["helm.sh/hook"]') —— hook 对象不参与对比（见 docs/11 §3）"
    continue
  fi

  # ---- 定位线上对象 ----
  lf="$WORK/live/${kind}__${name}.yml"
  if [ -n "$LIVE_DIR" ]; then
    if [ ! -f "$lf" ]; then NEW_COUNT=$((NEW_COUNT + 1)); emit "  NEW  : 线上不存在（接管时会新建）"; continue; fi
  else
    if kubectl get "$kind/$name" -n "$onamespace" -o yaml > "$lf" 2> "$WORK/get.err"; then
      :
    else
      if grep -qi 'not found\|NotFound' "$WORK/get.err"; then
        rm -f "$lf"
        NEW_COUNT=$((NEW_COUNT + 1)); emit "  NEW  : 线上不存在（接管时会新建）"; continue
      else
        ERROR_OBJ=$((ERROR_OBJ + 1))
        err "$label 读取失败：$(head -1 "$WORK/get.err")"
        emit "  ERROR: 读取线上对象失败：$(head -1 "$WORK/get.err")"
        continue
      fi
    fi
  fi
  MATCHED=$((MATCHED + 1))

  # ---- 归属状态 ----
  l_mb=$(yq_get "$lf" '.metadata.labels["app.kubernetes.io/managed-by"]')
  l_rn=$(yq_get "$lf" '.metadata.annotations["meta.helm.sh/release-name"]')
  l_rns=$(yq_get "$lf" '.metadata.annotations["meta.helm.sh/release-namespace"]')
  if [ -z "$l_mb" ] && [ -z "$l_rn" ]; then
    emit "  ownership: （无 Helm 归属标记）"
  else
    emit "  ownership: managed-by=${l_mb:-<无>} release-name=${l_rn:-<无>} release-namespace=${l_rns:-<无>}"
    if [ -n "$l_rn" ] && [ "$l_rn" != "$RELEASE" ]; then
      warn "$label 当前属于另一个 release：$l_rn（接管会把它抢过来）"
    fi
  fi
  if [ -n "$(yq_get "$lf" '.metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"]')" ]; then
    emit "  note: 线上对象带 kubectl.kubernetes.io/last-applied-configuration（旧的 kubectl apply 痕迹，接管后建议清掉）"
  fi

  # ---- 归一化并扁平化 ----
  EXPR=$(norm_expr_no_helm_meta)
  # chart 没声明 nodePort 时，忽略线上由服务端分配的 nodePort
  if [ "$KEEP_NODEPORT" = 0 ]; then
    if [ -z "$(yq_get "$rf" '.spec.ports[0].nodePort')" ] && [ -z "$(yq_get "$rf" '.spec.ports[1].nodePort')" ]; then
      EXPR="$EXPR | del(.spec.ports[].nodePort)"
    fi
  fi
  render_props "$rf" "$EXPR" > "$WORK/chart.props"
  render_props "$lf" "$EXPR" > "$WORK/live.props"

  # ---- 分类 ----
  classify_props "$WORK/chart.props" "$WORK/live.props" > "$WORK/classified.txt"

  # ---- 汇总输出 ----
  n_diff=$(grep -c '^DIFF' "$WORK/classified.txt" || true)
  n_add=$(grep -c '^ADD' "$WORK/classified.txt" || true)
  n_keep=0; n_default=0; n_imm=0

  while IFS=$'\t' read -r cls k v1 v2; do
    [ -n "$cls" ] || continue
    case "$cls" in
      DIFF)
        if is_immutable_key "$k"; then
          n_imm=$((n_imm + 1)); IMMUTABLE_TOTAL=$((IMMUTABLE_TOTAL + 1))
          emit "  IMMUTABLE  ✘ $k : chart=$(fmt_val "$v1")  线上=$(fmt_val "$v2")"
        else
          emit "  DIFF   ~ $k : chart=$(fmt_val "$v1")  线上=$(fmt_val "$v2")"
        fi ;;
      ADD)
        if is_immutable_key "$k"; then
          n_imm=$((n_imm + 1)); IMMUTABLE_TOTAL=$((IMMUTABLE_TOTAL + 1))
          emit "  IMMUTABLE  ✘ $k : chart=$(fmt_val "$v1")  线上=<无>（不可变字段新增 = 会失败）"
        else
          emit "  ADD    + $k = $(fmt_val "$v1")"
        fi ;;
      LIVEONLY)
        if [ "$IGNORE_DEFAULTS" = 1 ] && is_server_default "$k" "$v1"; then
          n_default=$((n_default + 1)); DEFAULT_TOTAL=$((DEFAULT_TOTAL + 1))
        else
          n_keep=$((n_keep + 1)); KEEP_TOTAL=$((KEEP_TOTAL + 1))
          if [ "$SHOW_KEEP" = 1 ]; then emit "  KEEP-LIVE  = $k = $(fmt_val "$v1")"; fi
        fi ;;
    esac
  done < "$WORK/classified.txt"

  if [ "$n_add" -gt 0 ] || [ "$n_diff" -gt 0 ] || [ "$n_imm" -gt 0 ] || [ "$n_keep" -gt 0 ]; then
    emit "  小结: DIFF=$n_diff  ADD=$n_add  KEEP-LIVE=$n_keep  server-default(已忽略)=$n_default  IMMUTABLE=$n_imm"
  else
    emit "  小结: 一致（无差异；已忽略 server-default $n_default 项）"
  fi
  DIFF_TOTAL=$((DIFF_TOTAL + n_diff)); ADD_TOTAL=$((ADD_TOTAL + n_add))

  # 不可变字段冲突也是 diff 的一部分
  if [ "$n_diff" -gt 0 ]; then warn "$label 有 $n_diff 处 chart 会覆盖线上值（详见报告）"; fi
  if [ "$n_add" -gt 0 ]; then warn "$label 有 $n_add 处 chart 字段线上没有（接管会被加上）"; fi
  if [ "$n_imm" -gt 0 ]; then err "$label 有 $n_imm 处不可变字段冲突（接管会失败，必须先修 chart）"; fi
done <<< "$OBJ_FILES"

# ---------- 4. 线上有、chart 没有的对象（孤儿） ----------
ORPHANS="$WORK/orphans.txt"; : > "$ORPHANS"
if [ -z "$LIVE_DIR" ]; then
  KINDS="deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding"
  if [ -n "$SELECTOR" ]; then
    kubectl get "$KINDS" -n "$NS" -l "$SELECTOR" -o name 2>/dev/null | sort > "$ORPHANS" || true
  else
    kubectl get "$KINDS" -n "$NS" -o name 2>/dev/null | sort > "$ORPHANS" || true
  fi
  # 去掉 chart 里已经渲染的对象
  while IFS= read -r rf; do
    [ -n "$rf" ] || continue
    k=$(yq_get "$rf" '.kind'); nm=$(yq_get "$rf" '.metadata.name')
    lower=$(printf '%s' "$k" | tr '[:upper:]' '[:lower:]')
    grep -viE "^${lower}(\.|/|s/)?.*/${nm}$|^${lower}/${nm}$" "$ORPHANS" > "$ORPHANS.tmp" 2>/dev/null || cp "$ORPHANS" "$ORPHANS.tmp"
    mv "$ORPHANS.tmp" "$ORPHANS"
  done <<< "$OBJ_FILES"
  ORPHAN_N=$(wc -l < "$ORPHANS" | tr -d ' ')
  if [ "$ORPHAN_N" -gt 0 ]; then
    emit ""; emit "线上存在但 chart 未渲染的对象（$ORPHAN_N 个，仅供参考；多数属于不纳管范围）："
    head -50 "$ORPHANS" | while IFS= read -r line; do emit "  - $line"; done
  fi
fi

# ---------- 5. 报告 & 结论 ----------
step "4. 报告（含上方收集的逐对象对比）"
cat "$REPORT"
if [ -n "$OUT_DIR" ]; then info ""; info "报告已写入：$OUT_DIR/report.txt（渲染结果 $OUT_DIR/rendered/，线上对象 $OUT_DIR/live/）"; fi

step "结论"
info "对象：chart 渲染 $RENDERED_COUNT 个（其中 hook $HOOK_COUNT 个已跳过）；线上已存在且已对比 $MATCHED 个；线上不存在（将新建）$NEW_COUNT 个"
info "差异：DIFF=$DIFF_TOTAL  ADD=$ADD_TOTAL  不可变冲突=$IMMUTABLE_TOTAL  KEEP-LIVE（自动保留）=$KEEP_TOTAL  server-default(忽略)=$DEFAULT_TOTAL"
if [ "$DIFF_TOTAL" -eq 0 ] && [ "$ADD_TOTAL" -eq 0 ] && [ "$IMMUTABLE_TOTAL" -eq 0 ] && [ "$ERROR_OBJ" -eq 0 ]; then
  ok "保真度达标：接管不会改动 chart 已声明的线上字段"
  exit 0
else
  err "保真度未达标：请按报告修 chart（或明确接受这些改动）后再接管"
  err "修法见 docs/04-chart-fidelity.md §3；确认结论后可用 --report-only 只取报告"
  if [ "$REPORT_ONLY" = 1 ]; then exit 0; fi
  exit 1
fi
