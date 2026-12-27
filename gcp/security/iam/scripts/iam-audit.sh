#!/usr/bin/env bash
# =============================================================================
# Script Name : iam-audit.sh
# Description :
#   GCP 项目级 IAM 权限审计（只读）。对应 gcp/security/iam/project-iam-tighten-design*.md
#   的「四象限」与「三张图」：主体(A) / 角色(B) / 作用域(C) / 机制(D)
#   + 爆炸半径评分 + Findings 清单。
#
#   不改任何权限；只采集 + 本地分析，产出可复算、可回滚的基线快照目录。
#
# Usage:
#   iam-audit.sh [--project PROJECT] [--out DIR] [--with-ancestors]
#                [--no-keys] [--no-orgpolicy] [--no-deny]
#                [--from-dir DIR] [--json] [--selftest]
#
# Options:
#   --project PROJECT  目标项目（默认取 gcloud config 的 project）
#   --out DIR          快照输出目录（默认 ./iam-audit-<project>-<timestamp>）
#   --with-ancestors   额外抓 org/folder 继承链的 IAM policy（强烈建议）
#   --no-keys          跳过逐 SA 的 key 盘点（SA 多时提速）
#   --no-orgpolicy     跳过 org policy 检查
#   --no-deny          跳过 IAM Deny Policy 检查
#   --from-dir DIR     跳过采集，直接对已有快照目录重跑分析（离线复算）
#   --json             额外把 summary.json 打到标准输出
#   --selftest         用内置 fixture 跑一遍分析并断言（不访问 GCP）
#
# 依赖: gcloud（已认证，需能 getIamPolicy / list serviceAccounts）+ python3
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

PROJECT=""; OUT_DIR=""; WITH_ANCESTORS=0; WITH_KEYS=1; WITH_ORGPOLICY=1; WITH_DENY=1
FROM_DIR=""; JSON_OUT=0; SELFTEST=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)        PROJECT="$2"; shift 2 ;;
    --out)            OUT_DIR="$2"; shift 2 ;;
    --with-ancestors) WITH_ANCESTORS=1; shift ;;
    --no-keys)        WITH_KEYS=0; shift ;;
    --no-orgpolicy)   WITH_ORGPOLICY=0; shift ;;
    --no-deny)        WITH_DENY=0; shift ;;
    --from-dir)       FROM_DIR="$2"; shift 2 ;;
    --json)           JSON_OUT=1; shift ;;
    --selftest)       SELFTEST=1; shift ;;
    -h|--help)        usage 0 ;;
    *) echo -e "${RED}未知参数: $1${NC}" >&2; usage 2 ;;
  esac
done

# =============================================================================
# 分析逻辑（Python）：读快照目录 -> 打印报告 + 写 summary.json
# =============================================================================
analyze() {
  local dir="$1"
  python3 - "$dir" "$JSON_OUT" <<'PY'
import json, os, re, sys
from datetime import datetime, timezone

out_dir = sys.argv[1]
json_out = sys.argv[2] == "1"


def load(name, default):
    p = os.path.join(out_dir, name)
    if not os.path.exists(p):
        return default
    try:
        with open(p, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return default


meta          = load("meta.json", {})
ancestors     = load("ancestors.json", [])
policy        = load("project-policy.json", {})
anc_policies  = load("ancestors-policy.json", [])
sas           = load("service-accounts.json", [])
sa_keys       = load("sa-keys.json", [])
org_policies  = load("org-policies.json", [])
deny_policies = load("deny-policies.json", [])

project_id     = meta.get("projectId") or meta.get("name", "").split("/")[-1] or "unknown"
project_number = str(meta.get("projectNumber") or "")
project_domain = (project_id + ".iam.gserviceaccount.com") if project_id else ""
now            = datetime.now(timezone.utc)

# ---------------------------------------------------------------- 常量表
BASIC_ROLES = {"roles/owner", "roles/editor", "roles/viewer"}
ROLE_STRENGTH = {
    "roles/owner": 5,
    "roles/editor": 4,
    "roles/iam.securityAdmin": 5,
    "roles/resourcemanager.projectIamAdmin": 5,
    "roles/iam.serviceAccountAdmin": 5,
    "roles/resourcemanager.organizationAdmin": 5,
    "roles/iam.organizationRoleAdmin": 5,
    "roles/iam.serviceAccountUser": 4,
    "roles/iam.serviceAccountTokenCreator": 4,
    "roles/iam.workloadIdentityUser": 4,
    "roles/iam.securityReviewer": 1,
    "roles/viewer": 1,
    "roles/browser": 1,
}
DELEGABLE_ROLES = {
    "roles/iam.serviceAccountUser",
    "roles/iam.serviceAccountTokenCreator",
    "roles/iam.workloadIdentityUser",
}
OWNER_EQUIV_ROLES = {
    "roles/owner",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.securityAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/resourcemanager.organizationAdmin",
    "roles/iam.organizationRoleAdmin",
}
META_ROLES = {
    "roles/iam.securityAdmin",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/resourcemanager.organizationAdmin",
    "roles/iam.organizationRoleAdmin",
    "roles/iam.denyAdmin",
    "roles/orgpolicy.policyAdmin",
    "roles/iam.principalAccessBoundaryAdmin",
    "roles/iam.workforcePoolAdmin",
    "roles/iam.workloadIdentityPoolAdmin",
}


def role_strength(role):
    if role in ROLE_STRENGTH:
        return ROLE_STRENGTH[role]
    low = role.lower()
    if low.startswith("roles/iam.") or low.startswith("roles/resourcemanager."):
        return 4
    if any(k in low for k in ("admin", "owner")):
        return 4
    if any(k in role for k in ("Accessor", "Writer", "Creator", "Editor", "Encrypter", "Decrypter", "Publisher", "Subscriber")):
        return 3
    if any(k in role for k in ("Viewer", "Reader", "Lister", "Browser")):
        return 1
    return 2


def classify(m):
    """返回 (类别, 子类)"""
    if m in ("allUsers", "allAuthenticatedUsers"):
        return ("anonymous", "anonymous")
    if m.startswith("user:"):
        return ("user", "user")
    if m.startswith("group:"):
        return ("group", "group")
    if m.startswith("deleted:"):
        return ("deleted", "deleted")
    if m.startswith("principal:") or m.startswith("principalSet:"):
        return ("principal", "workloadIdentity")
    if m.startswith("serviceAccount:"):
        email = m.split(":", 1)[1]
        domain = email.split("@", 1)[1] if "@" in email else ""
        if "gcp-sa-" in domain or domain.endswith("-system.iam.gserviceaccount.com"):
            return ("serviceAgent", "serviceAgent")
        if email.endswith("@developer.gserviceaccount.com"):
            return ("defaultSA", "defaultSA")
        if project_domain and domain == project_domain:
            return ("sa", "ownSA")
        return ("sa", "crossProjectSA")
    return ("other", "other")


PWEIGHT = {
    "anonymous": 5, "deleted": 4, "user": 4, "group": 3,
    "sa": 3, "defaultSA": 3, "serviceAgent": 2, "principal": 2, "other": 2,
}


def pweight(cls, sub):
    if cls == "sa":
        return 3 if sub == "crossProjectSA" else 2
    return PWEIGHT.get(cls, 2)


# ---------------------------------------------------------------- 拆 bindings
bindings = []
for b in policy.get("bindings", []) or []:
    role = b.get("role", "")
    members = b.get("members", []) or []
    cond = b.get("condition")
    cond_txt = ""
    if cond:
        cond_txt = cond.get("title") or cond.get("expression") or "condition"
    for m in members:
        cls, sub = classify(m)
        bindings.append({
            "role": role, "member": m, "cls": cls, "sub": sub,
            "condition": cond_txt,
        })

# 祖先链 bindings（若已采集）
anc_bindings = []
for item in anc_policies or []:
    pol = item.get("policy", item) if isinstance(item, dict) else {}
    resource = item.get("resource", "") if isinstance(item, dict) else ""
    for b in (pol.get("bindings", []) or []):
        role = b.get("role", "")
        for m in b.get("members", []) or []:
            anc_bindings.append({"role": role, "member": m, "resource": resource})

# 现有 SA 集合（用于识别"被引用但已删除"的 SA）
sa_emails = set()
for s in sas or []:
    e = s.get("email") or ""
    if e:
        sa_emails.add(e)

# ---------------------------------------------------------------- 统计
total_bindings = len(bindings)
cls_counts = {}
for b in bindings:
    cls_counts[b["cls"]] = cls_counts.get(b["cls"], 0) + 1

basic_counts = {r: 0 for r in BASIC_ROLES}
for b in bindings:
    if b["role"] in basic_counts:
        basic_counts[b["role"]] += 1

role_member_counts = {}
role_members = {}
for b in bindings:
    role_member_counts[b["role"]] = role_member_counts.get(b["role"], 0) + 1
    role_members.setdefault(b["role"], set()).add(b["member"])

individual_users = [b for b in bindings if b["cls"] == "user"]
anonymous_bindings = [b for b in bindings if b["cls"] == "anonymous"]
delegable_bindings = [b for b in bindings if b["role"] in DELEGABLE_ROLES]
cond_bindings = [b for b in bindings if b["condition"]]
meta_role_bindings = [b for b in bindings if b["role"] in META_ROLES]
cross_project = [b for b in bindings if b["sub"] == "crossProjectSA"]
default_sa_bindings = [b for b in bindings if b["sub"] == "defaultSA"]
service_agent_bindings = [b for b in bindings if b["cls"] == "serviceAgent"]

# 被引用但已删除的 SA（仅针对本项目域内的 SA；若 sas 未采集则跳过）
deleted_sa_refs = []
if sa_emails:
    for b in bindings:
        if b["sub"] == "ownSA":
            email = b["member"].split(":", 1)[1]
            if email not in sa_emails:
                deleted_sa_refs.append(b)

# 角色列表
roles_seen = sorted(role_member_counts.keys())

# ---------------------------------------------------------------- 风险打分
def score_of(b):
    s = role_strength(b["role"]) * pweight(b["cls"], b["sub"]) * 2  # 项目级 scope=2
    if b["role"] in DELEGABLE_ROLES:
        s = s * 1.5
    if b["condition"]:
        s = s * 0.7   # 有条件 -> 稍降（不是充分条件，仅降权提示）
    return round(s, 1)


scored = sorted(
    (dict(b, score=score_of(b)) for b in bindings),
    key=lambda x: -x["score"],
)

# ---------------------------------------------------------------- SA key 统计
key_stats = {"sa_total": len(sas or []), "sa_with_keys": 0, "key_total": 0,
             "oldest_days": 0, "old_keys": []}
WARN_DAYS = int(os.environ.get("IAM_KEY_WARN_DAYS", "90") or 90)
for entry in sa_keys or []:
    keys = entry.get("keys", []) or []
    if keys:
        key_stats["sa_with_keys"] += 1
    for k in keys:
        key_stats["key_total"] += 1
        va = k.get("validAfterTime") or ""
        age = None
        try:
            if va:
                dt = datetime.fromisoformat(va.replace("Z", "+00:00"))
                age = int((now - dt).total_seconds() // 86400)
        except Exception:
            age = None
        if age is not None:
            key_stats["oldest_days"] = max(key_stats["oldest_days"], age)
            if age >= WARN_DAYS:
                key_stats["old_keys"].append({
                    "sa": entry.get("sa", ""), "keyId": k.get("keyId", ""), "ageDays": age,
                })

# ---------------------------------------------------------------- org policy
key_creation_state = "unknown"
for op in org_policies or []:
    c = ""
    if isinstance(op, dict):
        c = op.get("constraint") or ""
        if not c and isinstance(op.get("name"), str):
            c = op["name"]
    lc = c.lower()
    if "disableserviceaccountkeycreation" in lc:
        bp = op.get("booleanPolicy") or {}
        enforced = bp.get("enforced")
        if enforced is None:
            enforced = op.get("enforced")
        if enforced is True:
            key_creation_state = "ENFORCED"
        elif enforced is False:
            key_creation_state = "NOT_ENFORCED"
        else:
            key_creation_state = "SET_UNKNOWN"

# ---------------------------------------------------------------- deny policies
deny_list = []
for d in deny_policies or []:
    if isinstance(d, dict):
        deny_list.append(d.get("name") or d.get("displayName") or "(unnamed)")

# ---------------------------------------------------------------- findings
findings = []


def add(sev, fid, title, detail=""):
    findings.append({"sev": sev, "id": fid, "title": title, "detail": detail})


if basic_counts.get("roles/owner", 0) or basic_counts.get("roles/editor", 0):
    add("P0", "F1", "Basic Role (Owner/Editor) 仍在项目级授予",
        "owner=%d editor=%d；Basic Role 不支持 IAM Conditions，且等价于全项目权限"
        % (basic_counts.get("roles/owner", 0), basic_counts.get("roles/editor", 0)))

if anonymous_bindings:
    add("P0", "F2", "存在匿名主体绑定 (allUsers / allAuthenticatedUsers)",
        ", ".join("%s->%s" % (b["role"], b["member"]) for b in anonymous_bindings[:5]))

meta_to_user = [b for b in meta_role_bindings if b["cls"] in ("user", "group") or b["sub"] == "crossProjectSA"]
if meta_to_user:
    add("P0", "F3", "元权限（能改 IAM 本身）授予给了个人/组/跨项目主体",
        ", ".join("%s->%s" % (b["role"], b["member"]) for b in meta_to_user[:6]))

proj_delegable = [b for b in delegable_bindings if not b["condition"]]
if proj_delegable:
    add("P0", "F4", "可委派身份角色（actAs/签发 token/WI）在项目级无条件授予",
        "共 %d 条；建议收窄到单个 SA（SA 级 policy）" % len(proj_delegable))

if individual_users:
    add("P1", "F5", "存在直接授予个人账号（user:）的绑定",
        "%d 条；建议改为组（group:）" % len(individual_users))

if key_stats["key_total"]:
    add("P1", "F6", "存在 user-managed SA Key（永久凭据，不可撤销除非删 key）",
        "SA=%d key=%d 最老=%d 天 超 %d 天=%d" % (
            key_stats["sa_with_keys"], key_stats["key_total"],
            key_stats["oldest_days"], WARN_DAYS, len(key_stats["old_keys"])))

if default_sa_bindings:
    add("P1", "F7", "默认 compute Service Account 被授予了项目级角色",
        ", ".join("%s->%s" % (b["role"], b["member"]) for b in default_sa_bindings[:5]))

if key_creation_state != "ENFORCED":
    add("P1", "F8", "未检测到禁用 SA Key 创建的 Org Policy (iam.disableServiceAccountKeyCreation)",
        "状态=%s；这是防止 Key 再生产的能力级开关" % key_creation_state)

if not deny_list:
    add("P2", "F9", "项目上没有 IAM Deny Policy",
        "Deny 是 Allow 之上的兜底层；删不动的宽授权可用 Deny 兜住")

if deleted_sa_refs:
    add("P1", "F10", "存在指向已删除 SA 的绑定（孤儿绑定）",
        ", ".join("%s->%s" % (b["role"], b["member"]) for b in deleted_sa_refs[:5]))

if cross_project:
    add("P2", "F11", "存在跨项目主体（其他项目 SA / 外部身份）被授予本项目角色",
        "%d 条；需确认信任方向与必要性" % len(cross_project))

if service_agent_bindings:
    add("P2", "F12", "Service Agent 被授予了本项目角色",
        "%d 条；通常应为平台自动授予，人工补授需复核" % len(service_agent_bindings))

anc_high_risk = [b for b in anc_bindings if b["role"] in (BASIC_ROLES | OWNER_EQUIV_ROLES | DELEGABLE_ROLES)]
if anc_high_risk:
    add("P1", "F13", "祖先链（org/folder）上存在高危角色绑定 —— 项目级删不掉",
        "%d 条；收敛必须先解决上级" % len(anc_high_risk))

if total_bindings and len(cond_bindings) == 0:
    add("P2", "F14", "没有任何带 IAM Condition 的绑定",
        "缺少时间/资源/来源维度限制（建议把永久授权换成可过期授权）")

sev_rank = {"P0": 0, "P1": 1, "P2": 2}
findings.sort(key=lambda f: (sev_rank.get(f["sev"], 9), f["id"]))

# ---------------------------------------------------------------- summary
summary = {
    "project": project_id,
    "projectNumber": project_number,
    "generatedAt": now.isoformat(),
    "bindingsTotal": total_bindings,
    "principalClasses": cls_counts,
    "basicRoleCounts": basic_counts,
    "rolesSeen": roles_seen,
    "roleMemberCounts": role_member_counts,
    "conditionsCount": len(cond_bindings),
    "delegableCount": len(delegable_bindings),
    "individualUserCount": len(individual_users),
    "anonymousCount": len(anonymous_bindings),
    "crossProjectCount": len(cross_project),
    "deletedSaRefCount": len(deleted_sa_refs),
    "saTotal": key_stats["sa_total"],
    "saKeys": {
        "saWithKeys": key_stats["sa_with_keys"],
        "keyTotal": key_stats["key_total"],
        "oldestDays": key_stats["oldest_days"],
        "oldKeys": key_stats["old_keys"],
        "warnDays": WARN_DAYS,
    },
    "keyCreationPolicy": key_creation_state,
    "denyPolicies": deny_list,
    "ancestorBindings": len(anc_bindings),
    "topScores": scored[:10],
    "findings": findings,
}

# ---------------------------------------------------------------- 打印报告
def hr(title):
    print("\n-- %s %s" % (title, "-" * max(2, 56 - len(title))))


print("=" * 64)
print("  GCP Project IAM Audit (read-only)")
print("=" * 64)
print("Project            : %s (%s)" % (project_id, project_number or "n/a"))
if ancestors:
    chain = " > ".join("%s:%s" % (a.get("type", "?"), a.get("id", "?")) for a in ancestors)
    print("Ancestors          : %s" % chain)
else:
    print("Ancestors          : (未采集)")
print("Snapshot           : %s" % out_dir)
print("Time               : %s" % now.strftime("%Y-%m-%d %H:%M:%S UTC"))

hr("A. 主体 Principal")
print("bindings 总数      : %d" % total_bindings)
print("主体类型分布       : %s" % ", ".join("%s=%d" % (k, v) for k, v in sorted(cls_counts.items())))
print("个人账号直授       : %d" % len(individual_users))
print("默认 SA 绑定       : %d" % len(default_sa_bindings))
print("ServiceAgent 绑定  : %d" % len(service_agent_bindings))
print("跨项目主体         : %d" % len(cross_project))
print("匿名主体           : %d" % len(anonymous_bindings))
print("已删除 SA 引用     : %d" % len(deleted_sa_refs))
if individual_users:
    for b in individual_users[:10]:
        print("    - %-34s %s" % (b["role"], b["member"]))

hr("B. 角色 Role")
print("Basic Role         : owner=%d editor=%d viewer=%d" % (
    basic_counts.get("roles/owner", 0), basic_counts.get("roles/editor", 0), basic_counts.get("roles/viewer", 0)))
print("可委派身份角色绑定 : %d" % len(delegable_bindings))
print("元权限角色绑定     : %d" % len(meta_role_bindings))
print("带条件的绑定       : %d / %d" % (len(cond_bindings), total_bindings))
print("出现的角色数       : %d" % len(roles_seen))
for r in sorted(role_member_counts, key=lambda x: -role_member_counts[x])[:8]:
    print("    - %-46s %d 个主体" % (r, role_member_counts[r]))

hr("C. 作用域 Scope")
print("项目级绑定         : %d" % total_bindings)
print("祖先链绑定         : %d" % len(anc_bindings))
if anc_high_risk:
    seen = set()
    for b in anc_high_risk:
        key = (b["role"], b["member"])
        if key in seen:
            continue
        seen.add(key)
        print("    ⚠ 继承: %-34s %s" % (b["role"], b["member"]))
        if len(seen) >= 10:
            break

hr("D. 机制 Mechanism")
print("SA 总数            : %d" % key_stats["sa_total"])
print("使用 key 的 SA     : %d    user-managed key 总数: %d" % (key_stats["sa_with_keys"], key_stats["key_total"]))
print("最老 key           : %d 天" % key_stats["oldest_days"])
print("超 %d 天的 key     : %d" % (WARN_DAYS, len(key_stats["old_keys"])))
print("Key 创建策略       : %s (iam.disableServiceAccountKeyCreation)" % key_creation_state)
print("Deny policies      : %d %s" % (len(deny_list), ("-> " + ", ".join(deny_list[:3])) if deny_list else "(无)"))

hr("E. 风险评分 TOP 10")
for b in scored[:10]:
    cond = (" [cond]" if b["condition"] else "")
    print("  %5.1f  %-34s %-44s%s" % (b["score"], b["role"], b["member"], cond))

hr("F. Findings (%d)" % len(findings))
for f in findings:
    print("  [%s] %-4s %s" % (f["sev"], f["id"], f["title"]))
    if f["detail"]:
        print("        %s" % f["detail"])

print("\n" + "=" * 64)
print(" 汇总: bindings=%d  P0=%d P1=%d P2=%d" % (
    total_bindings,
    sum(1 for f in findings if f["sev"] == "P0"),
    sum(1 for f in findings if f["sev"] == "P1"),
    sum(1 for f in findings if f["sev"] == "P2"),
))
print("=" * 64)

with open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8") as fh:
    json.dump(summary, fh, ensure_ascii=False, indent=2)
print("summary.json 已写入: %s" % os.path.join(out_dir, "summary.json"))

if json_out:
    print("\n--- SUMMARY JSON ---")
    print(json.dumps(summary, ensure_ascii=False, indent=2))
PY
}

# =============================================================================
# 自测：用内置 fixture 跑分析并断言（不访问 GCP）
# =============================================================================
selftest() {
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  python3 - "$tmp" <<'PY'
import json, os, sys
d = sys.argv[1]
def w(name, obj):
    with open(os.path.join(d, name), "w", encoding="utf-8") as fh:
        json.dump(obj, fh, ensure_ascii=False)
w("meta.json", {"projectId": "example-project", "projectNumber": "123456789"})
w("ancestors.json", [
    {"id": "example-project", "type": "project"},
    {"id": "1234", "type": "folder"},
    {"id": "999", "type": "organization"},
])
w("project-policy.json", {"bindings": [
    {"role": "roles/owner", "members": ["user:alice@example.com"]},
    {"role": "roles/iam.serviceAccountUser", "members": ["group:devs@example.com"]},
    {"role": "roles/viewer", "members": ["serviceAccount:app-sa@example-project.iam.gserviceaccount.com"]},
    {"role": "roles/editor", "members": ["serviceAccount:deleted-sa@example-project.iam.gserviceaccount.com"]},
    {"role": "roles/secretmanager.secretAccessor", "members": ["serviceAccount:app-sa@example-project.iam.gserviceaccount.com"],
     "condition": {"title": "expire-2026", "expression": "request.time < timestamp('2026-01-01T00:00:00Z')"}},
    {"role": "roles/iam.securityAdmin", "members": ["serviceAccount:other@other-project.iam.gserviceaccount.com"]},
    {"role": "roles/owner", "members": ["serviceAccount:gke-node@example-project.iam.gserviceaccount.com"]},
]})
w("service-accounts.json", [
    {"email": "app-sa@example-project.iam.gserviceaccount.com"},
    {"email": "gke-node@example-project.iam.gserviceaccount.com"},
])
w("sa-keys.json", [
    {"sa": "app-sa@example-project.iam.gserviceaccount.com",
     "keys": [{"keyId": "k1", "validAfterTime": "2020-01-01T00:00:00Z"}]},
])
w("org-policies.json", [
    {"constraint": "constraints/iam.disableServiceAccountKeyCreation", "booleanPolicy": {"enforced": False}},
])
w("deny-policies.json", [])
w("ancestors-policy.json", [
    {"resource": "//cloudresourcemanager.googleapis.com/folders/1234",
     "policy": {"bindings": [{"role": "roles/resourcemanager.projectIamAdmin", "members": ["group:platform@example.com"]}]}},
])
PY
  analyze "$tmp" 0 > "$tmp/report.txt" 2>&1 || { echo "❌ 分析执行失败"; cat "$tmp/report.txt"; return 1; }

  python3 - "$tmp" <<'PY'
import json, os, sys
d = sys.argv[1]
s = json.load(open(os.path.join(d, "summary.json"), encoding="utf-8"))
errors = []
def chk(cond, msg):
    if not cond:
        errors.append(msg)

chk(s["project"] == "example-project", "project 名字解析错误")
chk(s["bindingsTotal"] == 7, "bindingsTotal 期望 7，实际 %s" % s["bindingsTotal"])
chk(s["basicRoleCounts"] == {"roles/owner": 2, "roles/editor": 1, "roles/viewer": 1},
    "basicRoleCounts 异常: %s" % s["basicRoleCounts"])
chk(s["principalClasses"].get("user") == 1, "user 计数应为 1")
chk(s["principalClasses"].get("group") == 1, "group 计数应为 1")
chk(s["principalClasses"].get("sa") == 5, "sa 计数应为 5（app-sa 2 条 + deleted-sa + gke-node + 跨项目 1）")
chk(s["delegableCount"] == 1, "delegableCount 应为 1")
chk(s["conditionsCount"] == 1, "conditionsCount 应为 1")
chk(s["deletedSaRefCount"] == 1, "应识别 1 条已删除 SA 的孤儿绑定")
chk(s["crossProjectCount"] == 1, "crossProjectCount 应为 1")
chk(s["keyCreationPolicy"] == "NOT_ENFORCED", "org policy 应为 NOT_ENFORCED，实际 %s" % s["keyCreationPolicy"])
chk(s["saKeys"]["keyTotal"] == 1, "key 总数应为 1")
chk(s["ancestorBindings"] == 1, "祖先链绑定应为 1")
ids = {f["id"] for f in s["findings"]}
for needed in ("F1", "F3", "F4", "F5", "F6", "F8", "F9", "F10", "F11", "F13"):
    chk(needed in ids, "缺少 finding %s" % needed)
chk(s["topScores"], "topScores 为空")
chk(s["topScores"][0]["score"] >= s["topScores"][-1]["score"], "topScores 未按分数降序")

if errors:
    print("❌ SELFTEST FAILED:")
    for e in errors:
        print("   -", e)
    sys.exit(1)
print("✅ SELFTEST OK  (bindings=7, findings=%d, top=%s)" % (len(s["findings"]), s["topScores"][0]["score"]))
PY
}

# =============================================================================
# 主流程
# =============================================================================
if [[ "$SELFTEST" == "1" ]]; then
  selftest
  exit 0
fi

command -v python3 >/dev/null 2>&1 || { echo -e "${RED}找不到 python3${NC}" >&2; exit 1; }

if [[ -n "$FROM_DIR" ]]; then
  [[ -d "$FROM_DIR" ]] || { echo -e "${RED}--from-dir 不存在: $FROM_DIR${NC}" >&2; exit 2; }
  echo -e "${CYAN}==> 离线复算: $FROM_DIR${NC}"
  analyze "$FROM_DIR"
  exit 0
fi

command -v gcloud >/dev/null 2>&1 || { echo -e "${RED}找不到 gcloud${NC}" >&2; exit 1; }
if [[ -z "$PROJECT" ]]; then
  PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
fi
[[ -n "$PROJECT" && "$PROJECT" != "(unset)" ]] || { echo -e "${RED}未指定 --project 且 gcloud 没有默认 project${NC}" >&2; exit 2; }

if [[ -z "$OUT_DIR" ]]; then
  OUT_DIR="./iam-audit-${PROJECT}-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$OUT_DIR"
export IAM_KEY_WARN_DAYS="${IAM_KEY_WARN_DAYS:-90}"

echo -e "${CYAN}==> 采集快照 -> $OUT_DIR${NC}"
gcloud projects describe "$PROJECT" --format=json > "$OUT_DIR/meta.json" || {
  echo -e "${RED}无法读取项目 $PROJECT（权限不足或项目不存在）${NC}" >&2; exit 1; }
gcloud projects get-ancestors "$PROJECT" --format=json > "$OUT_DIR/ancestors.json" 2>/dev/null \
  || echo '[]' > "$OUT_DIR/ancestors.json"
gcloud projects get-iam-policy "$PROJECT" --format=json > "$OUT_DIR/project-policy.json"

if [[ "$WITH_ANCESTORS" == "1" ]]; then
  echo -e "    抓取祖先链 IAM policy ..."
  gcloud projects get-ancestors-iam-policy "$PROJECT" --format=json > "$OUT_DIR/ancestors-policy.json" 2>/dev/null \
    || { echo '[]' > "$OUT_DIR/ancestors-policy.json"; echo -e "${YELLOW}    WARN: 祖先链 policy 获取失败（可能无权限）${NC}"; }
else
  echo '[]' > "$OUT_DIR/ancestors-policy.json"
fi

echo -e "    列出 Service Accounts ..."
gcloud iam service-accounts list --project "$PROJECT" --format=json > "$OUT_DIR/service-accounts.json" 2>/dev/null \
  || { echo '[]' > "$OUT_DIR/service-accounts.json"; echo -e "${YELLOW}    WARN: service-accounts 读取失败${NC}"; }

if [[ "$WITH_KEYS" == "1" ]]; then
  echo -e "    盘点 user-managed SA keys ..."
  mkdir -p "$OUT_DIR/keys"
  local_i=0
  while IFS= read -r sa_email; do
    [[ -z "$sa_email" ]] && continue
    gcloud iam service-accounts keys list --iam-account="$sa_email" --managed-by=user --format=json \
      > "$OUT_DIR/keys/$(printf '%05d' "$local_i").json" 2>/dev/null || echo '[]' > "$OUT_DIR/keys/$(printf '%05d' "$local_i").json"
    printf '%s\n' "$sa_email" > "$OUT_DIR/keys/$(printf '%05d' "$local_i").sa"
    local_i=$((local_i + 1))
  done < <(python3 - "$OUT_DIR/service-accounts.json" <<'PY2'
import json, sys
try:
    for s in json.load(open(sys.argv[1], encoding="utf-8")):
        e = s.get("email")
        if e:
            print(e)
except Exception:
    pass
PY2
)
  python3 - "$OUT_DIR" <<'PY3'
import json, os, sys
d = sys.argv[1]
kdir = os.path.join(d, "keys")
out = []
if os.path.isdir(kdir):
    for fn in sorted(os.listdir(kdir)):
        if not fn.endswith(".json"):
            continue
        base = fn[:-5]
        sap = os.path.join(kdir, base + ".sa")
        sa = open(sap, encoding="utf-8").read().strip() if os.path.exists(sap) else base
        try:
            keys = json.load(open(os.path.join(kdir, fn), encoding="utf-8"))
        except Exception:
            keys = []
        if keys:
            out.append({"sa": sa, "keys": keys})
json.dump(out, open(os.path.join(d, "sa-keys.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)
print("    有 key 的 SA: %d" % len(out))
PY3
else
  echo '[]' > "$OUT_DIR/sa-keys.json"
fi

if [[ "$WITH_ORGPOLICY" == "1" ]]; then
  echo -e "    检查 org policy ..."
  gcloud org-policies list --project="$PROJECT" --format=json > "$OUT_DIR/org-policies.json" 2>/dev/null \
    || { echo '[]' > "$OUT_DIR/org-policies.json"; echo -e "${YELLOW}    WARN: org-policies 读取失败（无权限？）${NC}"; }
else
  echo '[]' > "$OUT_DIR/org-policies.json"
fi

if [[ "$WITH_DENY" == "1" ]]; then
  echo -e "    检查 IAM Deny Policy ..."
  PNUM="$(python3 - "$OUT_DIR/meta.json" <<'PY4'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("projectNumber", ""))
except Exception:
    print("")
PY4
)"
  if [[ -n "$PNUM" ]]; then
    gcloud iam policies list \
      --attachment-point="cloudresourcemanager.googleapis.com/projects/${PNUM}" \
      --kind=denypolicies --format=json > "$OUT_DIR/deny-policies.json" 2>/dev/null \
      || { echo '[]' > "$OUT_DIR/deny-policies.json"; echo -e "${YELLOW}    WARN: deny policies 读取失败${NC}"; }
  else
    echo '[]' > "$OUT_DIR/deny-policies.json"
  fi
else
  echo '[]' > "$OUT_DIR/deny-policies.json"
fi

echo -e "${CYAN}==> 本地分析${NC}"
analyze "$OUT_DIR"
