#!/usr/bin/env bash
# 40-scan-and-gate.sh —— S4 扫描与门禁（G2 候选闸）。
# 用法：IMAGE_REF=<repository>@sha256:<digest> scripts/40-scan-and-gate.sh
# 环境变量：SCANNER=trivy|grype（主力扫描器，须与 policy/gate.yaml 一致）
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_versions

[[ -n "${IMAGE_REF:-}" ]] || die "缺 IMAGE_REF（必须是 repository@sha256:digest）"
[[ "$IMAGE_REF" == *@sha256:* ]] || die "IMAGE_REF 必须按 digest 引用，tag 不可作扫描对象"
mkdir -p "$EVIDENCE_DIR"

# SBOM：归层、去重、审计的共同事实源（gate.yaml require_sbom）。
if command -v syft >/dev/null; then
  log "generate SBOM"
  syft "$IMAGE_REF" -o "cyclonedx-json=$EVIDENCE_DIR/sbom.cyclonedx.json"
else
  die "缺 syft：SBOM 是门禁前置条件（或改用 Artifact Analysis 生成后下载到 evidence/out/）"
fi

# 主力扫描器：有修复的 Critical/High 阻断（gate.yaml block 规则）。
# 无修复的走 exceptions.yaml 流程，不在这里放行也不在这里堵死：
# 扫描报告归档后由分诊决定，例外过滤从 exceptions.yaml 生成。
case "${SCANNER:-}" in
  trivy)
    trivy image --severity CRITICAL,HIGH --ignore-unfixed \
      --exit-code 1 --format json \
      --output "$EVIDENCE_DIR/scan-trivy.json" "$IMAGE_REF"
    ;;
  grype)
    grype "$IMAGE_REF" --only-fixed --fail-on high \
      -o "json=$EVIDENCE_DIR/scan-grype.json"
    ;;
  artifact-analysis)
    log "Artifact Analysis 在推送后异步扫描：请在 CI 中轮询结果并按 gate.yaml 判定，报告下载到 $EVIDENCE_DIR/"
    ;;
  *)
    die "SCANNER 未设置或未知（trivy|grype|artifact-analysis），须与 policy/gate.yaml 的 scanner.primary 一致"
    ;;
esac

# Go 可达性：源码模式调用图分析，区分 affected 与 informational。
if command -v govulncheck >/dev/null && [[ -d "$SRC_DIR" ]]; then
  log "govulncheck (source mode)"
  (cd "$SRC_DIR" && govulncheck ./...) | tee "$EVIDENCE_DIR/govulncheck.txt"
else
  die "缺 govulncheck 或源码：L2 可达性检查是门禁前置条件（gate.yaml require_govulncheck）"
fi

log "gate passed: $IMAGE_REF"
