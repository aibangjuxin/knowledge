#!/usr/bin/env bash
# common.sh —— helm-adoption 脚本共用函数库（被同目录上级的脚本 source）
#
# 设计约束：
#   * 兼容 macOS 自带的 bash 3.2（不用关联数组 / mapfile / ${v,,}）
#   * 只依赖 helm / kubectl / yq(v4 mikefarah) / awk / sed
#   * 所有函数都是"无副作用或只读"的，写操作只在各脚本显式 --apply 时发生

SCRIPT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

# ---------- 颜色与日志 ----------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
else
  C_RESET=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''; C_DIM=''
fi

WARN_COUNT=0
ERROR_COUNT=0

info()  { printf '%s\n' "$*"; }
dim()   { printf '%s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }
step()  { printf '\n%s==> %s%s\n' "$C_BLUE$C_BOLD" "$*" "$C_RESET"; }
ok()    { printf '%s  [ok] %s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn()  { WARN_COUNT=$((WARN_COUNT + 1)); printf '%s  [warn] %s%s\n' "$C_YELLOW" "$*" "$C_RESET" >&2; }
err()   { ERROR_COUNT=$((ERROR_COUNT + 1)); printf '%s  [error] %s%s\n' "$C_RED" "$*" "$C_RESET" >&2; }
note()  { printf '%s    - %s%s\n' "$C_DIM" "$*" "$C_RESET"; }
die()   { printf '%s  [fatal] %s%s\n' "$C_RED$C_BOLD" "$*" "$C_RESET" >&2; exit 1; }

# 汇总：有任何 error → 退出码 1
summary_exit() {
  printf '\n%s小结：%d 个错误，%d 个警告%s\n' "$C_BOLD" "$ERROR_COUNT" "$WARN_COUNT" "$C_RESET"
  if [ "$ERROR_COUNT" -gt 0 ]; then return 1; fi
  return 0
}

# ---------- 命令存在性 ----------
have() { command -v "$1" >/dev/null 2>&1; }

require_cmd() {
  local c
  for c in "$@"; do
    have "$c" || die "缺少依赖命令：$c（请先安装并确保在 PATH 中）"
  done
}

require_yq_v4() {
  have yq || die "缺少依赖命令：yq（需要 mikefarah/yq v4：brew install yq）"
  case "$(yq --version 2>/dev/null)" in
    *mikefarah*) ;;
    *) die "检测到的 yq 不是 mikefarah/yq v4（$(yq --version 2>&1 | head -1)）。本套脚本需要 yq v4。" ;;
  esac
  local maj
  maj=$(yq --version 2>/dev/null | sed -E 's/.*version v?([0-9]+)\..*/\1/')
  [ "${maj:-0}" -ge 4 ] 2>/dev/null || die "yq 版本太老（需要 v4+）：$(yq --version 2>&1 | head -1)"
}

# ---------- Helm 版本能力探测 ----------
# helm version --short  → "v4.3.2+g8346aaa" / "v3.19.5+g4a19a5b"
helm_version_num() {
  helm version --short 2>/dev/null | head -1 | sed -E 's/^v//; s/[-+].*$//'
}
helm_major() { helm_version_num | cut -d. -f1; }
helm_minor() { helm_version_num | cut -d. -f2; }

# helm_ge MAJOR MINOR  → 当前 helm >= MAJOR.MINOR 时返回 0
helm_ge() {
  local maj min
  maj=$(helm_major); min=$(helm_minor)
  [ -n "$maj" ] || return 1
  [ "$maj" -gt "$1" ] && return 0
  [ "$maj" -eq "$1" ] && [ "$min" -ge "$2" ] && return 0
  return 1
}

# --take-ownership：Helm 3.17+ / 4.x
helm_has_take_ownership() { helm_ge 3 17; }
# --server-side / --force-conflicts：Helm 4 才引入（Helm 3 完全没有 SSA 开关）
helm_has_server_side()    { helm_ge 4 0; }
# helm list 的 -a/--all：Helm 3 需要；Helm 4 默认就列出所有状态（且没有 -a 标志！）
helm_list_needs_all_flag() { [ "$(helm_major)" = "3" ]; }
# --dry-run=client|server 字符串形式：Helm 3.13+ / 4.x
helm_has_dry_run_server() { helm_ge 3 13; }

# 版本感知的 "列出所有状态 release"
helm_list_all() {
  if helm_list_needs_all_flag; then
    helm list -a "$@"
  else
    helm list "$@"
  fi
}

# ---------- 集群可达性 ----------
kube_reachable() {
  have kubectl || return 1
  kubectl get --raw=/version --request-timeout=8s >/dev/null 2>&1
}

# ---------- 文本 / YAML 工具 ----------
# 归一化 yq 表达式：删除"集群自动生成 / 无关"的字段，只留下"用户声明面"
# 用法：yq -o=props "$(norm_expr)" file.yaml
norm_expr() {
  cat <<'EOF'
del(.metadata.creationTimestamp, .metadata.uid, .metadata.resourceVersion, .metadata.generation, .metadata.managedFields, .metadata.selfLink, .status)
| del(.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
| del(.spec.clusterIP, .spec.clusterIPs)
EOF
}

# 额外表达式：去掉 Helm 归属标记（比较"接管前后"时用，否则会被误报为改动）
norm_expr_no_helm_meta() {
  cat <<'EOF'
del(.metadata.creationTimestamp, .metadata.uid, .metadata.resourceVersion, .metadata.generation, .metadata.managedFields, .metadata.selfLink, .status)
| del(.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
| del(.metadata.labels."app.kubernetes.io/managed-by")
| del(.metadata.annotations."meta.helm.sh/release-name", .metadata.annotations."meta.helm.sh/release-namespace")
| del(.spec.clusterIP, .spec.clusterIPs)
EOF
}

# 归一化 + 扁平化成 "key = value" 行（已排序，去注释）
# 用法：render_props <file.yaml> [yq 表达式]
render_props() {
  local f="$1" expr="${2:-$(norm_expr)}"
  yq -o=props "$expr" "$f" 2>/dev/null | grep -v '^#' | grep -v '^[[:space:]]*$' | sort
}

# 把多文档 YAML 拆成 <outdir>/<Kind>__<name>.yaml
# 用法：split_yaml <file.yaml> <outdir>
split_yaml() {
  local f="$1" d="$2"
  mkdir -p "$d"
  ( cd "$d" && yq -s '(.kind + "__" + .metadata.name)' "$f" >/dev/null 2>&1 ) || true
}

# 获取渲染/实时对象里的字段：yq_get <file> <expr>
yq_get() {
  local f="$1" e="$2"
  yq -r "$e // \"\"" "$f" 2>/dev/null | head -1
}

# 判断 live-only 行是否为"服务器默认值"噪声
# 用法：is_server_default <key> [value]
is_server_default() {
  local line="$1" value="${2:-}"
  # 带取值条件的默认值
  if [ "$line" = "spec.type" ] && [ "$value" = "ClusterIP" ]; then return 0; fi
  case "$line" in
    spec.progressDeadlineSeconds*) return 0 ;;
    spec.revisionHistoryLimit*) return 0 ;;
    spec.strategy.*) return 0 ;;
    spec.template.spec.dnsPolicy*) return 0 ;;
    spec.template.spec.restartPolicy*) return 0 ;;
    spec.template.spec.schedulerName*) return 0 ;;
    spec.template.spec.terminationGracePeriodSeconds*) return 0 ;;
    spec.template.spec.securityContext.*) return 0 ;;
    spec.template.spec.enableServiceLinks*) return 0 ;;
    spec.template.spec.containers.*.imagePullPolicy*) return 0 ;;
    spec.template.spec.containers.*.terminationMessagePath*) return 0 ;;
    spec.template.spec.containers.*.terminationMessagePolicy*) return 0 ;;
    spec.template.spec.containers.*.ports.*.protocol*) return 0 ;;
    spec.template.spec.containers.*.resources*) return 0 ;;
    spec.template.spec.initContainers.*.imagePullPolicy*) return 0 ;;
    spec.template.spec.initContainers.*.terminationMessagePath*) return 0 ;;
    spec.template.spec.initContainers.*.terminationMessagePolicy*) return 0 ;;
    spec.template.spec.initContainers.*.resources*) return 0 ;;
    spec.template.spec.volumes.*.configMap.defaultMode*) return 0 ;;
    spec.template.spec.volumes.*.secret.defaultMode*) return 0 ;;
    spec.internalTrafficPolicy*) return 0 ;;
    spec.ipFamilies.*) return 0 ;;
    spec.ipFamilyPolicy*) return 0 ;;
    spec.sessionAffinity*) return 0 ;;
    spec.ports.*.protocol*) return 0 ;;
    spec.ports.*.nodePort*) return 0 ;;
    *) return 1 ;;
  esac
}

# 不可变字段（只改就必然失败或需要重建资源）—— key 命中则返回 0
is_immutable_key() {
  local key="$1"
  case "$key" in
    spec.selector|spec.selector.*) return 0 ;;
    spec.clusterIP|spec.clusterIPs|spec.clusterIPs.*) return 0 ;;
    spec.storageClassName) return 0 ;;
    spec.accessModes|spec.accessModes.*) return 0 ;;
    spec.volumeMode|spec.volumeName) return 0 ;;
    spec.serviceName) return 0 ;;
    spec.podManagementPolicy) return 0 ;;
    spec.group|spec.names.*|spec.scope) return 0 ;;
    *) return 1 ;;
  esac
}

# 比较两份 "key = value" 扁平化清单（props），输出分类行：
#   DIFF<TAB>key<TAB>left值<TAB>right值   （两边都有但值不同）
#   SAME<TAB>key
#   ADD<TAB>key<TAB>left值                （只有左边有）
#   LIVEONLY<TAB>key<TAB>right值          （只有右边有）
# 用法：classify_props <left.props> <right.props>
classify_props() {
  local left="$1" right="$2"
  {
    sed 's/^/C\t/' "$left" 2>/dev/null || true
    sed 's/^/L\t/' "$right" 2>/dev/null || true
  } | awk -F'\t' -f "$SCRIPT_LIB_DIR/classify.awk"
}

# 打印脚本通用头部（帮助文本用）
print_version_banner() {
  printf '%s\n' "$1"
  printf '  helm:   %s\n' "$(helm version --short 2>/dev/null || echo '(未安装)')"
  printf '  kubectl: %s\n' "$(kubectl version --client 2>/dev/null | head -1 | sed 's/^Client Version: //' || echo '(未安装)')"
}
