#!/usr/bin/env bash
# lib.sh —— 流水线公共函数。被其他脚本 source，不要直接执行。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT/work}"
EVIDENCE_DIR="${EVIDENCE_DIR:-$ROOT/evidence/out}"
SRC_DIR="$WORK_DIR/src"

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo "==> $*"; }

load_versions() {
  # versions.conf 是可执行 bash，靠 CODEOWNERS 评审把关（见 01 篇 §4.3）。
  # shellcheck disable=SC1091
  source "$ROOT/versions.conf"
}

require_no_placeholders() {
  # 占位符 __XXX__ 残留 = 模板未实例化完，直接失败，不许带病构建。
  local hits
  # 只查生效配置；vex 示例文件与文档里的占位符是说明性的，不阻断构建。
  hits="$(grep -rn '__[A-Z][A-Z_]*__' \
    "$ROOT/versions.conf" "$ROOT/policy/gate.yaml" "$ROOT/policy/exceptions.yaml" \
    2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*#' || true)"
  if [[ -n "$hits" ]]; then
    echo "$hits" >&2
    die "仍有未替换的占位符，先完成实例化（见 README 检查清单）"
  fi
}

candidate_tag() {
  # 候选标签：<上游版本>-r<日期>.<序号>-candidate
  # 序号由 CI 注入 BUILD_SEQ，本地默认 0。
  echo "${UPSTREAM_VERSION}-r$(date +%Y%m%d).${BUILD_SEQ:-0}-candidate"
}

formal_tag() {
  echo "${UPSTREAM_VERSION}-r$(date +%Y%m%d).${BUILD_SEQ:-0}"
}
