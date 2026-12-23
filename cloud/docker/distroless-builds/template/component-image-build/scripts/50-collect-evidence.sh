#!/usr/bin/env bash
# 50-collect-evidence.sh —— S5 证据归档：全部绑定镜像 digest。
# 用法：IMAGE_REF=<repository>@sha256:<digest> scripts/50-collect-evidence.sh
# 归档失败视同发布失败（01 篇六段式 S5 失败语义）。
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions

[[ -n "${IMAGE_REF:-}" && "$IMAGE_REF" == *@sha256:* ]] \
  || die "缺 IMAGE_REF（repository@sha256:digest）"
mkdir -p "$EVIDENCE_DIR"

# 最终依赖清单（不是上游那份）：覆盖生效后的 go.mod/go.sum。
cp "$SRC_DIR/go.mod" "$EVIDENCE_DIR/go.mod.resolved"
cp "$SRC_DIR/go.sum" "$EVIDENCE_DIR/go.sum.resolved"
cp "$ROOT/versions.conf" "$EVIDENCE_DIR/versions.conf.snapshot"
cp "$ROOT/policy/gate.yaml" "$EVIDENCE_DIR/gate.yaml.snapshot"
cp "$ROOT/policy/exceptions.yaml" "$EVIDENCE_DIR/exceptions.yaml.snapshot"

cat > "$EVIDENCE_DIR/manifest.txt" <<EOF
component: $COMPONENT_NAME
upstream: $UPSTREAM_MODULE@$UPSTREAM_VERSION
image: $IMAGE_REF
base_image: $BASE_IMAGE
builder_image: $BUILDER_IMAGE
git_revision: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
built_at: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

# 证据包校验和清单，上传对象存储后可核对完整性。
(cd "$EVIDENCE_DIR" && sha256sum ./* > SHA256SUMS)

log "evidence collected in $EVIDENCE_DIR"
log "TODO（实例化时接）：上传到对象存储并设置保留期；签名与 provenance 由 CI 生成"
