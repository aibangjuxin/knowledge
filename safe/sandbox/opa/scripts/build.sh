#!/usr/bin/env bash
# 构建可直接下发的 OPA 策略 bundle，并跑通编译检查、单元测试与示例评估。
#
# 用法：
#   OPA=/path/to/opa bash scripts/build.sh
#
# 产物：
#   dist/sandbox-policy-bundle.tar.gz   —— 可直接给 OPA / Gatekeeper 加载的 bundle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPA="${OPA:-opa}"
SRC="$ROOT/bundle"
OUT="$ROOT/dist"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

command -v "$OPA" >/dev/null 2>&1 || { echo "找不到 opa 可执行文件：请设置 OPA=/path/to/opa"; exit 1; }

mkdir -p "$STAGE/policy" "$STAGE/tests" "$OUT"

# 1) 组装 bundle 目录：policy/ 与 tests/ 原样拷贝
cp -R "$SRC/policy/sandbox" "$STAGE/policy/sandbox"
cp "$SRC/tests/"*.rego "$STAGE/tests/"

# 2) 把配置数据编译进 data.json（bundle 的数据根是 data.sandbox.config）
python3 - "$SRC/data/sandbox/config.json" "$STAGE/data.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
with open(sys.argv[2], "w") as f:
    json.dump({"sandbox": {"config": cfg}}, f, ensure_ascii=False, indent=2)
PY

# 3) 写 manifest：策略根限定在 sandbox 包下
REV="$(date -u +%Y%m%dT%H%M%SZ)"
printf '{"roots": ["sandbox"], "rego_version": 1, "revision": "%s"}' "$REV" > "$STAGE/.manifest"

# 4) 打包（排除 macOS 的 ._ 伴生文件）
(cd "$STAGE" && COPYFILE_DISABLE=1 tar --exclude '._*' -czf "$OUT/sandbox-policy-bundle.tar.gz" .manifest data.json policy tests)

BUNDLE="$OUT/sandbox-policy-bundle.tar.gz"

echo "==> 编译检查"
"$OPA" check --bundle "$BUNDLE"

echo "==> 单元测试"
"$OPA" test --bundle "$BUNDLE"

echo "==> 示例评估"
for f in "$ROOT"/examples/*.json; do
	echo "--- $(basename "$f")"
	"$OPA" eval --bundle "$BUNDLE" --input "$f" --format pretty 'data.sandbox.action.decision'
done

echo "==> 完成：$BUNDLE"
