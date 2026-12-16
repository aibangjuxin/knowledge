#!/usr/bin/env bash
# =============================================================================
# Script Name : iam-who-can.sh
# Description :
#   有效权限反查（只读）——回答"谁真的能做这件事"，而不是"policy 里写了什么"。
#   三种模式（互斥）：
#     --who-can PERM[,PERM]   谁在项目范围内拥有这些权限（analyze-iam-policy --permissions）
#     --what-can IDENTITY     某主体（user:a@b.com / serviceAccount:...）拥有什么
#     --effective             用 Cloud Asset API 取资源的有效 IAM policy（含继承）
#
# Usage:
#   iam-who-can.sh --project PROJECT --who-can PERM[,PERM] [--resource NAME] [--json] [--raw]
#   iam-who-can.sh --project PROJECT --what-can IDENTITY [--resource NAME]
#   iam-who-can.sh --project PROJECT --effective [--resource NAME]
#
# Options:
#   --project PROJECT   目标项目（默认 gcloud config 的 project）
#   --who-can P[,...]   要反查的权限（如 iam.serviceAccounts.actAs,resourcemanager.projects.setIamPolicy）
#   --what-can ID       主体（如 user:alice@example.com 或 serviceAccount:x@p.iam.gserviceaccount.com）
#   --effective         取有效 IAM policy（gcloud asset get-effective-iam-policy）
#   --resource NAME     覆盖要分析/查询的资源完整名
#                       默认 //cloudresourcemanager.googleapis.com/projects/<PROJECT_NUMBER>
#   --out FILE          把 gcloud 原始 JSON 存到文件（默认 ./iam-who-can-<ts>.json）
#   --json              直接输出 gcloud 原始 JSON 到 stdout
#   --raw               不解析，原样打印
#
# 例:
#   ./iam-who-can.sh --project example-project --who-can iam.serviceAccounts.actAs
#   ./iam-who-can.sh --project example-project --who-can resourcemanager.projects.setIamPolicy
#   ./iam-who-can.sh --project example-project --what-can user:alice@example.com
#   ./iam-who-can.sh --project example-project --effective
#
# 注意: analyze-iam-policy 需要 cloudasset 权限（cloudasset.assets.analyzeIamPolicy）；
#       get-effective-iam-policy 需要 cloudasset.assets.exportIamPolicy 类权限。
#       返回结构随 API 版本变化，本脚本只做 best-effort 摘要，--json 可拿原始结构。
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'

usage() { sed -n '2,38p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

PROJECT=""; WHO_CAN=""; WHAT_CAN=""; EFFECTIVE=0; RESOURCE=""; OUT_FILE=""
JSON_OUT=0; RAW=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)   PROJECT="$2"; shift 2 ;;
    --who-can)   WHO_CAN="$2"; shift 2 ;;
    --what-can)  WHAT_CAN="$2"; shift 2 ;;
    --effective) EFFECTIVE=1; shift ;;
    --resource)  RESOURCE="$2"; shift 2 ;;
    --out)       OUT_FILE="$2"; shift 2 ;;
    --json)      JSON_OUT=1; shift ;;
    --raw)       RAW=1; shift ;;
    -h|--help)   usage 0 ;;
    *) echo -e "${RED}未知参数: $1${NC}" >&2; usage 2 ;;
  esac
done

command -v gcloud >/dev/null 2>&1 || { echo -e "${RED}找不到 gcloud${NC}" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo -e "${RED}找不到 python3${NC}" >&2; exit 1; }

MODE_COUNT=0
[[ -n "$WHO_CAN" ]] && MODE_COUNT=$((MODE_COUNT + 1))
[[ -n "$WHAT_CAN" ]] && MODE_COUNT=$((MODE_COUNT + 1))
[[ "$EFFECTIVE" == "1" ]] && MODE_COUNT=$((MODE_COUNT + 1))
if [[ "$MODE_COUNT" != "1" ]]; then
  echo -e "${RED}必须且只能指定 --who-can / --what-can / --effective 之一${NC}" >&2
  usage 2
fi

if [[ -z "$PROJECT" ]]; then PROJECT="$(gcloud config get-value project 2>/dev/null || true)"; fi
[[ -n "$PROJECT" && "$PROJECT" != "(unset)" ]] || { echo -e "${RED}未指定 --project 且无默认 project${NC}" >&2; exit 2; }

PNUM="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)' 2>/dev/null || true)"
if [[ -z "$PNUM" ]]; then
  echo -e "${RED}无法取得 $PROJECT 的 projectNumber（权限不足？）${NC}" >&2; exit 1
fi
[[ -z "$RESOURCE" ]] && RESOURCE="//cloudresourcemanager.googleapis.com/projects/$PNUM"
if [[ -z "$OUT_FILE" ]]; then OUT_FILE="./iam-who-can-$(date +%Y%m%d-%H%M%S).json"; fi

echo -e "${CYAN}==> project=$PROJECT (number=$PNUM)  resource=$RESOURCE${NC}" >&2

set +e
if [[ -n "$WHO_CAN" ]]; then
  echo -e "${CYAN}==> analyze-iam-policy: who has [$WHO_CAN]${NC}" >&2
  gcloud asset analyze-iam-policy --project="$PROJECT" \
    --full-resource-name="$RESOURCE" \
    --permissions="$WHO_CAN" --format=json > "$OUT_FILE"
elif [[ -n "$WHAT_CAN" ]]; then
  echo -e "${CYAN}==> analyze-iam-policy: what can [$WHAT_CAN] do${NC}" >&2
  gcloud asset analyze-iam-policy --project="$PROJECT" \
    --full-resource-name="$RESOURCE" \
    --identity="$WHAT_CAN" --format=json > "$OUT_FILE"
else
  echo -e "${CYAN}==> get-effective-iam-policy: $RESOURCE${NC}" >&2
  gcloud asset get-effective-iam-policy --scope="projects/$PROJECT" \
    --names="$RESOURCE" --format=json > "$OUT_FILE"
fi
RC=$?
set -e
if [[ $RC -ne 0 ]]; then
  echo -e "${RED}gcloud 调用失败 (rc=$RC)。常见原因：缺少 cloudasset 权限 / API 未启用。${NC}" >&2
  exit $RC
fi

if [[ "$JSON_OUT" == "1" ]]; then
  cat "$OUT_FILE"
  exit 0
fi

if [[ "$RAW" == "1" ]]; then
  cat "$OUT_FILE"
  exit 0
fi

python3 - "$OUT_FILE" <<'PY'
import json, sys

path = sys.argv[1]
try:
    data = json.load(open(path, encoding="utf-8"))
except Exception as e:
    print("原始输出无法解析为 JSON：%s" % e)
    print(open(path, encoding="utf-8").read()[:4000])
    sys.exit(0)

def walk_identities(node, out, depth=0):
    """best-effort: 从任意嵌套里找 identities / members / roles / permissions"""
    if depth > 8:
        return
    if isinstance(node, dict):
        for k, v in node.items():
            if k in ("identities", "members") and isinstance(v, list):
                for x in v:
                    if isinstance(x, str):
                        out.append(x)
                    elif isinstance(x, dict):
                        for kk in ("name", "identity", "member", "principal"):
                            if isinstance(x.get(kk), str):
                                out.append(x[kk]); break
            else:
                walk_identities(v, out, depth + 1)
    elif isinstance(node, list):
        for x in node:
            walk_identities(x, out, depth + 1)

def walk_scalars(node, keys, out, depth=0):
    if depth > 8:
        return
    if isinstance(node, dict):
        for k, v in node.items():
            if k in keys and isinstance(v, (str, int, float)):
                out.append("%s=%s" % (k, v))
            else:
                walk_scalars(v, keys, out, depth + 1)
    elif isinstance(node, list):
        for x in node:
            walk_scalars(x, keys, out, depth + 1)

ids = []
walk_identities(data, ids)
seen = []
for i in ids:
    if i not in seen:
        seen.append(i)

print("=" * 64)
print("  结果摘要 (best-effort；用 --json 看原始结构)")
print("=" * 64)
print("Identities 命中 : %d" % len(seen))
for i in seen[:50]:
    print("  - %s" % i)
if len(seen) > 50:
    print("  ... 共 %d 个" % len(seen))

roles = []
walk_scalars(data, {"role", "permission", "permissions", "roleName"}, roles)
if roles:
    print("")
    print("Roles / Permissions:")
    for r in roles[:30]:
        print("  - %s" % r)
    if len(roles) > 30:
        print("  ... 共 %d 条" % len(roles))

if not seen and not roles:
    print("")
    print("未能从返回结构中提取摘要，下面是原始 JSON 片段：")
    txt = json.dumps(data, ensure_ascii=False, indent=2)
    print(txt[:4000])
PY
