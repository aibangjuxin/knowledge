#!/usr/bin/env bash
# 10-fetch-source.sh —— S1 取源码：按上游坐标取回并验明正身。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions
require_no_placeholders

[[ "$UPSTREAM_TYPE" == "go-module" ]] \
  || die "UPSTREAM_TYPE=$UPSTREAM_TYPE 未实现，请按 01 篇 §6 决策树改本脚本"

mkdir -p "$WORK_DIR"
log "fetch $UPSTREAM_MODULE@$UPSTREAM_VERSION"
meta="$(go mod download -json "$UPSTREAM_MODULE@$UPSTREAM_VERSION")"

# 校验和必须与 versions.conf 里钉的一致，否则立即失败（供应链第一道闸）。
actual_sum="$(printf '%s' "$meta" | python3 -c 'import json,sys; print(json.load(sys.stdin)["Sum"])')"
[[ "$actual_sum" == "$UPSTREAM_SUM" ]] \
  || die "校验和不符: 期望 $UPSTREAM_SUM，实际 $actual_sum"

module_dir="$(printf '%s' "$meta" | python3 -c 'import json,sys; print(json.load(sys.stdin)["Dir"])')"
rm -rf "$SRC_DIR"
cp -R "$module_dir" "$SRC_DIR"
chmod -R u+w "$SRC_DIR"
log "source ready: $SRC_DIR"
