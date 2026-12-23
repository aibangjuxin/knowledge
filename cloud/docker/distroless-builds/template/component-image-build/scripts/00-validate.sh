#!/usr/bin/env bash
# 00-validate.sh —— G1 PR 闸的静态部分：实例化完整性与硬规范。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions
require_no_placeholders

# 基础镜像必须钉 digest，且禁止 debug variant 进生产。
[[ "$BASE_IMAGE" == *@sha256:* ]] || die "BASE_IMAGE 未钉 digest: $BASE_IMAGE"
[[ "$BASE_IMAGE" != *debug* ]] || die "BASE_IMAGE 是 debug variant，禁止进生产"
[[ "$BUILDER_IMAGE" == *@sha256:* ]] || die "BUILDER_IMAGE 未钉 digest: $BUILDER_IMAGE"

# 覆盖表 / replace 表：每条必须带原因、加入日期、删除条件。
check_table() {
  local name="$1"; shift
  local entry
  for entry in "$@"; do
    local fields
    IFS='|' read -ra fields <<< "$entry"
    [[ ${#fields[@]} -eq 4 ]] || die "$name 条目格式错误（须为 目标|原因|日期|删除条件）: $entry"
    [[ "${fields[2]}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
      || die "$name 条目加入日期格式错误: $entry"
    [[ -n "${fields[3]}" ]] || die "$name 条目缺删除条件: $entry"
  done
}
# 空数组在 set -u 下展开需防护。
check_table DEPENDENCY_OVERRIDES ${DEPENDENCY_OVERRIDES[@]+"${DEPENDENCY_OVERRIDES[@]}"}
check_table REPLACES ${REPLACES[@]+"${REPLACES[@]}"}

# 例外：到期日已过 = 门禁失败，逼人续期审批或真正修复。
today="$(date +%Y-%m-%d)"
while read -r expires; do
  [[ -n "$expires" ]] || continue
  if [[ "$expires" < "$today" ]]; then
    die "policy/exceptions.yaml 有已到期例外（expires: $expires），续期须重新审批"
  fi
done < <(grep -E '^\s+expires:' "$ROOT/policy/exceptions.yaml" | awk '{print $2}' || true)

log "validate OK: $COMPONENT_NAME $UPSTREAM_VERSION"
