#!/usr/bin/env bash
# =============================================================================
# Script Name : iam-bindings.sh
# Description :
#   查询 / 验证项目 IAM 绑定（只读）。
#   - 不带过滤：列出项目级所有绑定（角色 / 成员 / 条件）
#   - --member ：某主体在项目（+ --ancestors 的祖先链）上拥有哪些角色
#   - --role   ：某角色被授予给了哪些主体
#   - --verify ：断言"匹配结果非空"，用于 CI 门禁（不满足则 exit 1）
#
# Usage:
#   iam-bindings.sh [--project PROJECT] [--member PART] [--role PART]
#                   [--ancestors] [--json] [--verify]
#
# Options:
#   --project PROJECT  目标项目（默认 gcloud config 的 project）
#   --member PART      成员过滤（子串匹配，如 alice@example.com / serviceAccount:）
#   --role PART        角色过滤（子串匹配，如 owner / roles/iam.serviceAccountUser）
#   --ancestors        同时查询 org/folder 祖先链上的绑定（get-ancestors-iam-policy）
#   --json             输出 JSON
#   --verify           没有任何匹配 -> exit 1（用于"确认某角色/某成员已不存在"的门禁）
#
# 例:
#   ./iam-bindings.sh --project example-project --member alice@example.com --ancestors
#   ./iam-bindings.sh --project example-project --role roles/iam.serviceAccountUser
#   ./iam-bindings.sh --project example-project --member user:alice@example.com --role owner --verify
#
# 依赖: gcloud（已认证）+ python3
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

PROJECT=""; MEMBER=""; ROLE=""; WITH_ANCESTORS=0; JSON_OUT=0; VERIFY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)   PROJECT="$2"; shift 2 ;;
    --member)    MEMBER="$2"; shift 2 ;;
    --role)      ROLE="$2"; shift 2 ;;
    --ancestors) WITH_ANCESTORS=1; shift ;;
    --json)      JSON_OUT=1; shift ;;
    --verify)    VERIFY=1; shift ;;
    -h|--help)   usage 0 ;;
    *) echo -e "${RED}未知参数: $1${NC}" >&2; usage 2 ;;
  esac
done

command -v gcloud >/dev/null 2>&1 || { echo -e "${RED}找不到 gcloud${NC}" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo -e "${RED}找不到 python3${NC}" >&2; exit 1; }

if [[ -z "$PROJECT" ]]; then
  PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
fi
[[ -n "$PROJECT" && "$PROJECT" != "(unset)" ]] || { echo -e "${RED}未指定 --project 且 gcloud 没有默认 project${NC}" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo -e "${CYAN}==> 读取项目 IAM policy: $PROJECT${NC}" >&2
gcloud projects get-iam-policy "$PROJECT" --format=json > "$TMP/project-policy.json" || {
  echo -e "${RED}读取失败（权限不足？）${NC}" >&2; exit 1; }

AP_FILE=""
if [[ "$WITH_ANCESTORS" == "1" ]]; then
  echo -e "${CYAN}==> 读取祖先链 IAM policy ...${NC}" >&2
  if gcloud projects get-ancestors-iam-policy "$PROJECT" --format=json > "$TMP/ancestors-policy.json" 2>/dev/null; then
    AP_FILE="$TMP/ancestors-policy.json"
  else
    echo -e "${YELLOW}⚠  祖先链 policy 读取失败（可能无权限），仅显示项目级${NC}" >&2
  fi
fi

python3 - "$TMP/project-policy.json" "$AP_FILE" "$MEMBER" "$ROLE" "$JSON_OUT" "$VERIFY" "$PROJECT" <<'PY'
import json, sys

pp_path, ap_path, member_f, role_f, json_out, verify, project = sys.argv[1:8]
json_out = json_out == "1"
verify = verify == "1"

def load(p):
    if not p:
        return None
    try:
        with open(p, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None

rows = []   # (scope, role, member, condition)

policy = load(pp_path) or {}
for b in policy.get("bindings", []) or []:
    cond = b.get("condition") or {}
    ctxt = cond.get("title") or cond.get("expression") or ""
    for m in b.get("members", []) or []:
        rows.append(("project", b.get("role", ""), m, ctxt))

ap = load(ap_path)
if ap:
    items = ap if isinstance(ap, list) else [ap]
    for it in items:
        if not isinstance(it, dict):
            continue
        scope = it.get("resource") or it.get("name") or "ancestor"
        pol = it.get("policy") if isinstance(it.get("policy"), dict) else it
        for b in (pol.get("bindings", []) or []):
            cond = b.get("condition") or {}
            ctxt = cond.get("title") or cond.get("expression") or ""
            for m in b.get("members", []) or []:
                rows.append((scope, b.get("role", ""), m, ctxt))

def match(r):
    scope, role, member, cond = r
    if member_f and member_f not in member:
        return False
    if role_f and role_f not in role:
        return False
    return True

matched = [r for r in rows if match(r)]

if json_out:
    out = [{"scope": s, "role": r, "member": m, "condition": c} for (s, r, m, c) in matched]
    print(json.dumps(out, ensure_ascii=False, indent=2))
else:
    filt = []
    if member_f:
        filt.append("member~%s" % member_f)
    if role_f:
        filt.append("role~%s" % role_f)
    print("Project   : %s" % project)
    print("Filter    : %s" % (", ".join(filt) if filt else "(none, 全部)"))
    print("Matched   : %d / %d 条绑定" % (len(matched), len(rows)))
    print("")
    if matched:
        print("%-30s %-40s %s" % ("SCOPE", "ROLE", "MEMBER"))
        print("%-30s %-40s %s" % ("-" * 30, "-" * 40, "-" * 30))
        for (s, r, m, c) in sorted(matched, key=lambda x: (x[2], x[1])):
            c2 = ("   [cond: %s]" % c) if c else ""
            print("%-30s %-40s %s%s" % (s[:30], r[:40], m, c2))
    else:
        print("(无匹配)")

if verify:
    if matched:
        sys.exit(0)
    print("\n❌ VERIFY FAILED: 期望至少 1 条匹配，实际 0 条", file=sys.stderr)
    sys.exit(1)
PY
