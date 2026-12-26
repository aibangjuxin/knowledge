#!/usr/bin/env bash
# helm-adopt-label.sh —— 方案 B：手工写归属三件套（Helm < 3.17 或需要批量/脚本化时）
#
# 三件套（Helm 的归属校验只看这三个键，docs/03 §1）：
#   label      app.kubernetes.io/managed-by=Helm
#   annotation meta.helm.sh/release-name=<release>
#   annotation meta.helm.sh/release-namespace=<namespace>
#
# 默认只打印"将要打标的对象清单"（不写集群）；加 --apply 才执行。
# 支持 --undo（把三件套撤掉）与 --verify（只核对当前状态）。
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
helm-adopt-label.sh —— 手工打 Helm 归属标记（方案 B）

用法:
  helm-adopt-label.sh -r RELEASE -n NAMESPACE [选择器] [选项]

必填:
  -r, --release NAME     release 名（写进 meta.helm.sh/release-name）
  -n, --namespace NS     命名空间（写进 meta.helm.sh/release-namespace）

选择要打标的对象（二选一，必填）:
  -l, --selector SEL     用 label 选择器（kubectl 语法）选对象 —— 推荐
      --all-in-ns        不加选择器，直接对该命名空间里 --kinds 的所有对象打标（危险，显式声明才允许）

选项:
      --kinds LIST       资源类型（默认 deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding）
      --apply            真正执行 kubectl label/annotate（默认只打印计划）
      --yes              跳过交互确认
      --undo             反向操作：去掉三件套（同样需要 --apply 才真正执行）
      --verify           只核对当前对象的归属状态，不打印打标计划
  -h, --help             显示本帮助

例子:
  # 1) 先看选择器会命中谁（只读）
  helm-adopt-label.sh -r myapp -n myapp-ns -l app.kubernetes.io/name=myapp

  # 2) 确认清单无误 → 打标
  helm-adopt-label.sh -r myapp -n myapp-ns -l app.kubernetes.io/name=myapp --apply --yes

  # 3) 之后跑普通 upgrade（无需 --take-ownership）
  #    helm upgrade myapp ./chart -n myapp-ns --install --no-hooks

退出码: 0 成功；1 有错误；2 参数错误

注意:
  * 选择器选错 = 把别人的对象抢过来（docs/03 §2.2）。脚本会逐个打印将被命中的对象，务必先看。
  * 打完标到 Helm 接管之间有一个"已带标记但 release 还不存在"的窗口期（docs/03 §4）。
EOF
}

RELEASE=""; NS=""; SELECTOR=""; ALL_IN_NS=0; KINDS="deploy,sts,ds,svc,ing,cm,secret,sa,pvc,hpa,job,cronjob,role,rolebinding"
APPLY=0; YES=0; UNDO=0; VERIFY=0

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -r|--release) RELEASE="${2:-}"; shift 2 ;;
    -n|--namespace) NS="${2:-}"; shift 2 ;;
    -l|--selector) SELECTOR="${2:-}"; shift 2 ;;
    --all-in-ns) ALL_IN_NS=1; shift ;;
    --kinds) KINDS="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --yes) YES=1; shift ;;
    --undo) UNDO=1; shift ;;
    --verify) VERIFY=1; shift ;;
    *) echo "未知参数：$1（用 --help 看帮助）" >&2; exit 2 ;;
  esac
done
[ -n "$RELEASE" ] || { usage >&2; exit 2; }
[ -n "$NS" ] || { usage >&2; exit 2; }
if [ -z "$SELECTOR" ] && [ "$ALL_IN_NS" != 1 ]; then
  die "必须给 -l/--selector 指定对象范围；确实要给整个命名空间的所有对象打标才加 --all-in-ns"
fi

require_cmd kubectl
kube_reachable || die "集群不可达"
kubectl get namespace "$NS" >/dev/null 2>&1 || die "命名空间不存在：$NS"

# ---------- 选对象 ----------
TMP=$(mktemp -d "${TMPDIR:-/tmp}/helm-adopt-label.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

if [ -n "$SELECTOR" ]; then
  kubectl get "$KINDS" -n "$NS" -l "$SELECTOR" -o name 2>/dev/null | sort > "$TMP/objs.txt" || true
else
  kubectl get "$KINDS" -n "$NS" -o name 2>/dev/null | sort > "$TMP/objs.txt" || true
fi

N=$(wc -l < "$TMP/objs.txt" | tr -d ' ')
if [ "$N" = 0 ]; then
  err "选择器没有命中任何对象（kinds=$KINDS${SELECTOR:+ selector=$SELECTOR} ns=$NS）"
  exit 1
fi

step "命中 $N 个对象${SELECTOR:+（selector: $SELECTOR）}，命名空间 $NS"
printf '  %-40s %-14s %-12s %-14s %s\n' "OBJ" "MANAGED-BY" "RELEASE" "RELEASE-NS" "当前状态"
while IFS= read -r res; do
  [ -n "$res" ] || continue
  jo=$(kubectl get "$res" -n "$NS" -o json 2>/dev/null) || continue
  mb=$(printf '%s' "$jo" | yq -r '.metadata.labels."app.kubernetes.io/managed-by" // ""' 2>/dev/null || true)
  rn=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-name" // ""' 2>/dev/null || true)
  rns=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-namespace" // ""' 2>/dev/null || true)
  case "$mb:$rn:$rns" in
    "Helm:$RELEASE:$NS") st="已是我方标记" ;;
    "Helm:$RELEASE:")    st="缺 release-namespace" ;;
    *":$RELEASE:"*)
                         if [ -n "$mb" ] || [ -n "$rns" ]; then st="标记不完整"; else st="待打标"; fi ;;
    *)
      if [ -n "$rn" ] && [ "$rn" != "$RELEASE" ]; then st="属于别的 release: $rn"; else st="待打标"; fi ;;
  esac
  if [ "$st" != "待打标" ] && [ "$st" != "已是我方标记" ]; then
    warn "$res —— $st"
  fi
  printf '  %-40s %-14s %-12s %-14s %s\n' "$res" "${mb:-<无>}" "${rn:-<无>}" "${rns:-<无>}" "$st"
done < "$TMP/objs.txt"

# ---------- verify 模式 ----------
if [ "$VERIFY" = 1 ]; then
  BAD=0
  while IFS= read -r res; do
    [ -n "$res" ] || continue
    jo=$(kubectl get "$res" -n "$NS" -o json 2>/dev/null) || continue
    mb=$(printf '%s' "$jo" | yq -r '.metadata.labels."app.kubernetes.io/managed-by" // ""' 2>/dev/null || true)
    rn=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-name" // ""' 2>/dev/null || true)
    rns=$(printf '%s' "$jo" | yq -r '.metadata.annotations."meta.helm.sh/release-namespace" // ""' 2>/dev/null || true)
    if [ "$mb" = "Helm" ] && [ "$rn" = "$RELEASE" ] && [ "$rns" = "$NS" ]; then
      ok "$res 三件套齐全"
    else
      err "$res 三件套不全：managed-by=${mb:-<无>} release-name=${rn:-<无>} release-namespace=${rns:-<无>}"
      BAD=$((BAD + 1))
    fi
  done < "$TMP/objs.txt"
  summary_exit || exit 1
  exit 0
fi

# ---------- 计划 ----------
if [ "$UNDO" = 1 ]; then
  step "计划：撤销以下对象上的 Helm 归属标记（label 与两个 annotation）"
else
  step "计划：给以下对象写入 Helm 归属标记"
  info "  label      app.kubernetes.io/managed-by=Helm"
  info "  annotation meta.helm.sh/release-name=$RELEASE"
  info "  annotation meta.helm.sh/release-namespace=$NS"
fi

if [ "$APPLY" != 1 ]; then
  step "未加 --apply：只打印计划（没有写集群）"
  info "确认清单无误后重跑并加 --apply（可加 --yes 跳过确认）"
  exit 0
fi

if [ "$YES" != 1 ]; then
  printf '确认对上面 %s 个对象 %s 归属标记？(yes/NO) ' "$N" "$([ "$UNDO" = 1 ] && echo '撤销' || echo '写入')"
  read -r ans
  [ "$ans" = "yes" ] || { info "已取消"; exit 0; }
fi

step "执行"
FAILED=0
while IFS= read -r res; do
  [ -n "$res" ] || continue
  if [ "$UNDO" = 1 ]; then
    if kubectl label "$res" -n "$NS" app.kubernetes.io/managed-by- >/dev/null 2>&1 \
       && kubectl annotate "$res" -n "$NS" meta.helm.sh/release-name- meta.helm.sh/release-namespace- >/dev/null 2>&1; then
      ok "已撤销 $res"
    else
      err "撤销失败 $res"; FAILED=$((FAILED + 1))
    fi
  else
    if kubectl label "$res" -n "$NS" app.kubernetes.io/managed-by=Helm --overwrite >/dev/null 2>&1 \
       && kubectl annotate "$res" -n "$NS" meta.helm.sh/release-name="$RELEASE" meta.helm.sh/release-namespace="$NS" --overwrite >/dev/null 2>&1; then
      ok "已打标 $res"
    else
      err "打标失败 $res"; FAILED=$((FAILED + 1))
    fi
  fi
done < "$TMP/objs.txt"

if [ "$FAILED" -gt 0 ]; then err "$FAILED 个对象操作失败"; exit 1; fi
step "完成 —— 下一步"
if [ "$UNDO" = 1 ]; then
  info "  scripts/helm-adopt-preflight.sh -r $RELEASE -n $NS   # 复查归属状态"
else
  info "  scripts/helm-adopt-take-ownership.sh -r $RELEASE -c <chart> -n $NS   # 不带 --take-ownership 也能过校验"
  info "  # 或直接： helm upgrade $RELEASE <chart> -n $NS --install --no-hooks"
  info "  scripts/helm-adopt-verify.sh -r $RELEASE -c <chart> -n $NS"
fi
