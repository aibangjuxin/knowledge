#!/usr/bin/env bash
#
# validate-xml.sh —— XML 校验脚本（well-formed + XSD + Schematron）
#
# 用法:
#   ./validate-xml.sh <file.xml> [--xsd schema.xsd] [--sch policy.sch] [--rng schema.rng]
#
# 示例:
#   ./validate-xml.sh examples/deploy/deploy-plan.xml \
#       --xsd examples/deploy/deploy-plan.xsd \
#       --sch examples/deploy/deploy-policy.sch
#
# 依赖: xmllint (libxml2)。macOS: brew install libxml2; Debian: apt install libxml2-utils
#
set -uo pipefail

usage() {
  cat <<'EOF'
用法: validate-xml.sh <file.xml> [--xsd FILE] [--sch FILE] [--rng FILE]

  --xsd FILE   用 XML Schema (XSD) 校验
  --sch FILE   用 Schematron 规则校验
  --rng FILE   用 RELAX NG schema 校验
  -h, --help   显示帮助
EOF
}

XML_FILE=""
XSD=""
SCH=""
RNG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --xsd) XSD="$2"; shift 2 ;;
    --sch) SCH="$2"; shift 2 ;;
    --rng) RNG="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) XML_FILE="$1"; shift ;;
  esac
done

if [[ -z "$XML_FILE" ]]; then
  echo "错误: 缺少 XML 文件参数" >&2
  usage
  exit 2
fi

if ! command -v xmllint >/dev/null 2>&1; then
  echo "错误: 未找到 xmllint, 请先安装 libxml2" >&2
  exit 127
fi

if [[ ! -f "$XML_FILE" ]]; then
  echo "错误: 文件不存在: $XML_FILE" >&2
  exit 2
fi

FAILED=0

echo "==> 1/3 良构性检查 (well-formed): $XML_FILE"
if xmllint --noout "$XML_FILE"; then
  echo "    OK: 良构"
else
  echo "    FAIL: 不是良构 XML" >&2
  exit 1
fi

if [[ -n "$XSD" ]]; then
  echo "==> 2/3 XSD 校验: $XSD"
  if xmllint --noout --schema "$XSD" "$XML_FILE"; then
    echo "    OK: 通过 XSD 校验"
  else
    echo "    FAIL: XSD 校验未通过" >&2
    FAILED=1
  fi
else
  echo "==> 2/3 XSD 校验: 跳过 (未指定 --xsd)"
fi

if [[ -n "$SCH" ]]; then
  echo "==> 3/3 Schematron 校验: $SCH"
  if xmllint --noout --schematron "$SCH" "$XML_FILE"; then
    echo "    OK: 通过 Schematron 校验"
  else
    echo "    FAIL: Schematron 校验未通过" >&2
    FAILED=1
  fi
else
  echo "==> 3/3 Schematron 校验: 跳过 (未指定 --sch)"
fi

if [[ -n "$RNG" ]]; then
  echo "==> 附加 RELAX NG 校验: $RNG"
  if xmllint --noout --relaxng "$RNG" "$XML_FILE"; then
    echo "    OK: 通过 RELAX NG 校验"
  else
    echo "    FAIL: RELAX NG 校验未通过" >&2
    FAILED=1
  fi
fi

exit $FAILED
