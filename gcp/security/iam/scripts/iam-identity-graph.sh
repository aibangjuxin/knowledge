#!/usr/bin/env bash
# =============================================================================
# Script Name : iam-identity-graph.sh
# Description :
#   画"身份图"并算「提权路径长度 N1」（只看 actAs/委派边，只读）。
#
#   图的边 = "A 能以 B 的身份行事"：
#     - 项目级 roles/iam.serviceAccountUser / serviceAccountTokenCreator
#       -> 指向项目内所有 SA（通配委派，最危险）
#     - SA 级 policy 上的同一批角色 / workloadIdentityUser
#       -> 指向该 SA
#   图的目标节点 = "拥有 owner-等效权限的主体"（owner / securityAdmin /
#     projectIamAdmin / serviceAccountAdmin ...）
#   N1 = 任意非特权主体到目标节点的最短边数。N1 越短越危险（2 = 一步 actAs）。
#
# Usage:
#   iam-identity-graph.sh [--project PROJECT] [--out DIR] [--max-sa N]
#                         [--no-sa-policies] [--json]
#
# Options:
#   --project PROJECT   目标项目（默认 gcloud config 的 project）
#   --out DIR           输出目录（默认 ./iam-graph-<project>-<timestamp>）
#   --max-sa N          最多抓多少个 SA 的 SA 级 policy（默认 100）
#   --no-sa-policies    跳过 SA 级 policy（只看项目级绑定，快）
#   --json              额外把 summary 打到 stdout
#
# 产出:
#   <out>/edges.csv       from -> to -> edge -> scope
#   <out>/graph.json      节点/边/提权路径
#   <out>/summary.json
#
# 依赖: gcloud（已认证）+ python3
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

PROJECT=""; OUT_DIR=""; MAX_SA=100; WITH_SA_POLICIES=1; JSON_OUT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)        PROJECT="$2"; shift 2 ;;
    --out)            OUT_DIR="$2"; shift 2 ;;
    --max-sa)         MAX_SA="$2"; shift 2 ;;
    --no-sa-policies) WITH_SA_POLICIES=0; shift ;;
    --json)           JSON_OUT=1; shift ;;
    -h|--help)        usage 0 ;;
    *) echo -e "${RED}未知参数: $1${NC}" >&2; usage 2 ;;
  esac
done

command -v gcloud >/dev/null 2>&1 || { echo -e "${RED}找不到 gcloud${NC}" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo -e "${RED}找不到 python3${NC}" >&2; exit 1; }
if [[ -z "$PROJECT" ]]; then PROJECT="$(gcloud config get-value project 2>/dev/null || true)"; fi
[[ -n "$PROJECT" && "$PROJECT" != "(unset)" ]] || { echo -e "${RED}未指定 --project 且无默认 project${NC}" >&2; exit 2; }

if [[ -z "$OUT_DIR" ]]; then OUT_DIR="./iam-graph-${PROJECT}-$(date +%Y%m%d-%H%M%S)"; fi
mkdir -p "$OUT_DIR/sa"

echo -e "${CYAN}==> 采集项目 IAM policy${NC}"
gcloud projects get-iam-policy "$PROJECT" --format=json > "$OUT_DIR/project-policy.json"
echo -e "${CYAN}==> 列出 Service Accounts${NC}"
gcloud iam service-accounts list --project "$PROJECT" --format=json > "$OUT_DIR/service-accounts.json" 2>/dev/null \
  || echo '[]' > "$OUT_DIR/service-accounts.json"

if [[ "$WITH_SA_POLICIES" == "1" ]]; then
  echo -e "${CYAN}==> 抓取 SA 级 IAM policy (最多 $MAX_SA 个)${NC}"
  idx=0
  while IFS= read -r sa_email; do
    [[ -z "$sa_email" ]] && continue
    if [[ $idx -ge "$MAX_SA" ]]; then
      echo -e "${YELLOW}   已达到 --max-sa $MAX_SA，剩余跳过${NC}"
      break
    fi
    gcloud iam service-accounts get-iam-policy "$sa_email" --format=json \
      > "$OUT_DIR/sa/$(printf '%05d' "$idx").json" 2>/dev/null \
      || echo '{}' > "$OUT_DIR/sa/$(printf '%05d' "$idx").json"
    printf '%s\n' "$sa_email" > "$OUT_DIR/sa/$(printf '%05d' "$idx").sa"
    idx=$((idx + 1))
  done < <(python3 - "$OUT_DIR/service-accounts.json" <<'PY'
import json, sys
try:
    for s in json.load(open(sys.argv[1], encoding="utf-8")):
        e = s.get("email")
        if e:
            print(e)
except Exception:
    pass
PY
)
  echo -e "    已抓取 $idx 个 SA 的 policy"
fi

echo -e "${CYAN}==> 构图并计算提权路径${NC}"
python3 - "$OUT_DIR" "$JSON_OUT" "$WITH_SA_POLICIES" "$PROJECT" <<'PY'
import csv, json, os, sys
from collections import deque

out_dir = sys.argv[1]
json_out = sys.argv[2] == "1"
with_sa = sys.argv[3] == "1"
PROJECT = sys.argv[4] if len(sys.argv) > 4 else ""

DELEGABLE = {
    "roles/iam.serviceAccountUser",
    "roles/iam.serviceAccountTokenCreator",
    "roles/iam.workloadIdentityUser",
}
OWNER_EQUIV = {
    "roles/owner",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.securityAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/resourcemanager.organizationAdmin",
    "roles/iam.organizationRoleAdmin",
}
META = {
    "roles/iam.securityAdmin",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/resourcemanager.organizationAdmin",
    "roles/iam.organizationRoleAdmin",
    "roles/iam.denyAdmin",
    "roles/orgpolicy.policyAdmin",
    "roles/iam.principalAccessBoundaryAdmin",
}


def load(p, default):
    try:
        with open(p, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return default


policy = load(os.path.join(out_dir, "project-policy.json"), {})
sas = load(os.path.join(out_dir, "service-accounts.json"), [])
sa_emails = [s.get("email") for s in (sas or []) if s.get("email")]

# ---------------- 从项目级 bindings 提取
edges = []          # (frm, to, edge, scope)
owner_equiv = set()
meta_holders = []
wildcard_delegation = []
member_to_roles = {}

for b in policy.get("bindings", []) or []:
    role = b.get("role", "")
    cond = b.get("condition") or {}
    ctxt = cond.get("title") or cond.get("expression") or ""
    for m in b.get("members", []) or []:
        member_to_roles.setdefault(m, set()).add(role)
        if role in OWNER_EQUIV:
            owner_equiv.add(m)
        if role in META:
            meta_holders.append({"member": m, "role": role, "condition": ctxt})
        if role in DELEGABLE:
            scope = "project" + ("|cond" if ctxt else "")
            wildcard_delegation.append({"member": m, "role": role, "condition": ctxt})
            for sa in sa_emails:
                edges.append((m, "serviceAccount:" + sa, role.split("/")[-1], scope))

# ---------------- SA 级 policy
sa_level = []
if with_sa and os.path.isdir(os.path.join(out_dir, "sa")):
    for fn in sorted(os.listdir(os.path.join(out_dir, "sa"))):
        if not fn.endswith(".json"):
            continue
        base = fn[:-5]
        sap = os.path.join(out_dir, "sa", base + ".sa")
        sa_email = open(sap, encoding="utf-8").read().strip() if os.path.exists(sap) else base
        pol = load(os.path.join(out_dir, "sa", fn), {})
        for b in (pol.get("bindings", []) or []):
            role = b.get("role", "")
            if role not in DELEGABLE:
                continue
            cond = b.get("condition") or {}
            ctxt = cond.get("title") or cond.get("expression") or ""
            for m in b.get("members", []) or []:
                edges.append((m, "serviceAccount:" + sa_email, role.split("/")[-1],
                              "sa-policy" + ("|cond" if ctxt else "")))
                sa_level.append({"sa": sa_email, "member": m, "role": role, "condition": ctxt})

# ---------------- 邻接表
adj = {}
for (frm, to, edge, scope) in edges:
    adj.setdefault(frm, []).append(to)

# ---------------- BFS：每个非特权主体 -> 最近 owner-equiv
sources = sorted(set(list(member_to_roles.keys()) + [e[0] for e in edges]))
paths = []


def bfs(src):
    if src in owner_equiv:
        return None  # 本身已 owner-equiv，N1 定义上跳过
    q = deque([(src, [src])])
    seen = {src}
    while q:
        node, path = q.popleft()
        for nxt in adj.get(node, []):
            if nxt in seen:
                continue
            seen.add(nxt)
            p = path + [nxt]
            if nxt in owner_equiv:
                return p
            if len(p) <= 4:
                q.append((nxt, p))
    return None


for s in sources:
    p = bfs(s)
    if p:
        paths.append({"from": s, "distance": len(p) - 1, "path": p})

paths.sort(key=lambda x: (x["distance"], x["from"]))
min_dist = min([p["distance"] for p in paths], default=None)

# ---------------- 写出
with open(os.path.join(out_dir, "edges.csv"), "w", newline="", encoding="utf-8") as fh:
    w = csv.writer(fh)
    w.writerow(["from", "to", "edge", "scope"])
    for e in sorted(set(edges)):
        w.writerow(e)

summary = {
    "project": sys.argv[4] if len(sys.argv) > 4 else "",
    "nodes": len(sources),
    "edges": len(set(edges)),
    "ownerEquivHolders": sorted(owner_equiv),
    "metaPermissionHolders": meta_holders,
    "wildcardDelegationCount": len(wildcard_delegation),
    "saPolicyDelegations": len(sa_level),
    "N1_minDistance": min_dist,
    "privilegePaths": [p for p in paths if p["distance"] <= 3][:20],
    "pathCount": len(paths),
}
json.dump(summary, open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8"),
          ensure_ascii=False, indent=2)
json.dump({"edges": list(set(edges)), "ownerEquiv": sorted(owner_equiv)},
          open(os.path.join(out_dir, "graph.json"), "w", encoding="utf-8"),
          ensure_ascii=False, indent=2)

# ---------------- 打印
print("=" * 64)
print("  IAM Identity Graph / Privilege Paths")
print("=" * 64)
print("Output           : %s" % out_dir)
print("节点(主体)       : %d   边(可身份借用) : %d" % (len(sources), len(set(edges))))
print("owner-等效主体   : %d" % len(owner_equiv))
print("元权限持有者     : %d" % len(meta_holders))
print("通配委派(项目级) : %d 条  <-- 项目级 actAs/tokenCreator/WI" % len(wildcard_delegation))
print("SA 级委派        : %d 条" % len(sa_level))
print("")
print("-- 提权路径（最短路） %s" % ("-" * 30))
print("N1 (最短提权路径长度) : %s" % (min_dist if min_dist is not None else "无（未发现 1~3 步路径）"))
for p in paths[:15]:
    print("  [%d 步] %s" % (p["distance"], " -> ".join(p["path"])))
if len(paths) > 15:
    print("  ... 共 %d 条" % len(paths))
print("")
print("-- 元权限持有者（能改 IAM 本身） %s" % ("-" * 20))
for h in meta_holders[:20]:
    c = ("  [cond: %s]" % h["condition"]) if h["condition"] else ""
    print("  %-30s %s%s" % (h["role"], h["member"], c))
if len(meta_holders) > 20:
    print("  ... 共 %d 条" % len(meta_holders))
print("")
print("产物: edges.csv / graph.json / summary.json")

if json_out:
    print("\n--- SUMMARY JSON ---")
    print(json.dumps(summary, ensure_ascii=False, indent=2))
PY
