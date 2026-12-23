#!/usr/bin/env bash
# 20-apply-overrides.sh —— S2 依赖治理：依赖缝 + 源码缝 + 断言。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions
[[ -d "$SRC_DIR" ]] || die "源码不存在，先跑 10-fetch-source.sh"
cd "$SRC_DIR"

# 依赖缝：主模块抬版本（require 是协商，MVS 选最大值）。
for entry in ${DEPENDENCY_OVERRIDES[@]+"${DEPENDENCY_OVERRIDES[@]}"}; do
  target="${entry%%|*}"
  log "override require $target"
  go mod edit -require="$target"
done

# replace 是强制手段，只在 require 被 MVS 顶掉或指向内部 fork 时用。
for entry in ${REPLACES[@]+"${REPLACES[@]}"}; do
  target="${entry%%|*}"
  log "replace $target"
  go mod edit -replace="$target"
done

# 源码缝：patches/ 下的补丁按文件名顺序应用。
shopt -s nullglob
for patch in "$ROOT"/patches/*.patch; do
  log "apply patch $(basename "$patch")"
  git apply --whitespace=nowarn "$patch" 2>/dev/null || patch -p1 < "$patch"
done

go mod tidy
go mod verify

# ★ 断言覆盖真的生效：tidy 会删掉不在依赖链里的 require，
#    跳过这步就会「以为修了，产物里还是旧版」（01 篇 §5.5 第 5 步）。
for entry in ${DEPENDENCY_OVERRIDES[@]+"${DEPENDENCY_OVERRIDES[@]}"}; do
  target="${entry%%|*}"
  module="${target%@*}"; want="${target##*@}"
  got="$(go list -m -f '{{.Version}}' "$module")"
  [[ "$got" == "$want" ]] \
    || die "覆盖未生效: $module 期望 $want，实际 $got（被 MVS 顶掉则改用 replace）"
  log "assert OK: $module $got"
done

log "overrides applied"
