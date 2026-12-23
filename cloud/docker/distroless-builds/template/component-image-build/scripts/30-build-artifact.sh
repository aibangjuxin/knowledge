#!/usr/bin/env bash
# 30-build-artifact.sh —— S3 构建产物：组装候选镜像（只产候选，不推正式标签）。
# 环境变量：PUSH=1 时推送候选到仓库；BUILD_SEQ 由 CI 注入。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions
[[ -d "$SRC_DIR" ]] || die "源码不存在，先跑 10/20 脚本"

tag="$(candidate_tag)"
ref="$IMAGE_REPOSITORY:$tag"
log "build candidate $ref (platforms: $PLATFORMS)"

push_flag=(--load)
if [[ "${PUSH:-0}" == "1" ]]; then
  push_flag=(--push)
  # 多架构必须推送才能拿到统一 digest；单架构本地 --load 即可。
fi

mkdir -p "$EVIDENCE_DIR"
docker buildx build \
  --platform "$PLATFORMS" \
  --metadata-file "$EVIDENCE_DIR/build-metadata.json" \
  --file "$ROOT/docker/Dockerfile.runtime" \
  --build-arg "BUILDER_IMAGE=$BUILDER_IMAGE" \
  --build-arg "BASE_IMAGE=$BASE_IMAGE" \
  --build-arg "MAIN_PACKAGE=$MAIN_PACKAGE" \
  --build-arg "BINARY_NAME=$BINARY_NAME" \
  --label "org.opencontainers.image.version=$UPSTREAM_VERSION" \
  --label "org.opencontainers.image.revision=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)" \
  --tag "$ref" \
  "${push_flag[@]}" \
  "$ROOT"

echo "$ref" > "$EVIDENCE_DIR/candidate-ref.txt"
if [[ "${PUSH:-0}" == "1" ]]; then
  # 扫描与晋级只认 digest：从 buildx metadata 提取并落盘供后续步骤用。
  digest="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["containerimage.digest"])' \
    "$EVIDENCE_DIR/build-metadata.json")"
  echo "$IMAGE_REPOSITORY@$digest" > "$EVIDENCE_DIR/candidate-digest.txt"
  log "candidate digest: $IMAGE_REPOSITORY@$digest"
fi
log "candidate ready: $ref"
log "下一步：40-scan-and-gate.sh（扫描对象必须是 digest，不是 tag）"
