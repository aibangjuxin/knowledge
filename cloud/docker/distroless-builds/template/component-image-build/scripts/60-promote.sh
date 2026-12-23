#!/usr/bin/env bash
# 60-promote.sh —— G3 晋级闸：候选 digest → 正式标签指针。
# 用法：IMAGE_REF=<repository>@sha256:<digest> PROMOTE_CONFIRM=1 scripts/60-promote.sh
#
# 纪律：
#   - 晋级的是已通过 G2 的同一个 digest，不重新构建。
#   - P0/P1 修复晋级需人工确认（PROMOTE_CONFIRM=1 即确认动作，CI 中对应审批步骤）。
#   - 部署侧引用 digest；正式标签只是给人看的指针。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions

[[ -n "${IMAGE_REF:-}" && "$IMAGE_REF" == *@sha256:* ]] \
  || die "缺 IMAGE_REF（repository@sha256:digest）"
[[ "${PROMOTE_CONFIRM:-0}" == "1" ]] \
  || die "晋级需人工确认：确认 G2 已通过后以 PROMOTE_CONFIRM=1 重跑"

formal="$IMAGE_REPOSITORY:$(formal_tag)"
log "promote $IMAGE_REF -> $formal"
docker buildx imagetools create --tag "$formal" "$IMAGE_REF"

log "promoted: $formal"
log "部署请引用 digest: $IMAGE_REF（回滚 = 指回上一个正式 digest）"
