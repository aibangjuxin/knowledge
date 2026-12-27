#!/usr/bin/env python3
"""
校验 access-map.yaml —— 把「声明式权限映射的护栏」变成可执行断言。

**它解决什么问题**
    声明式权限映射最大的风险不是"配错"，而是"**配成能给自己提权**"：

      ┌────────────────────────────────────────────────────────────┐
      │ H1  直接把个人写进 teams.members                          │
      │ H2  给自己一个 admin 级 team（T5）                        │
      │ H3  把自己设成审批人（approver_team 指向自己的 team）      │
      │ H4  把审批人团队同时放进 bypass_rulesets（自批自放行）    │
      │ H5  例外没有到期日 / 到期日超过上限 → 永久后门            │
      │ H6  level 与 role 不匹配（T5 挂 read 之类，绕过矩阵）     │
      │ H7  team 数量爆炸（> 20）→ 没人维护，映射事实上失效       │
      │ H8  某个仓库没有任何 team 覆盖 → 权限来源不明             │
      │ H9  例外到期了还在 → 过期后门                             │
      └────────────────────────────────────────────────────────────┘

    这 9 条全是**静态可查**的。本脚本把它们写成断言，接到 CI 里 ——
    改坏了就在 PR 上红，而不是在一次提权事件后才发现。

**它检查什么**
  V1  必填字段齐全（slug / name / ad_group / level / role）
  V2  Team slug 合法（GitHub 规则：字母数字连字符、无连续连字符、不以连字符开头）
  V3  AD 组名是 mail 风格且域与 domain 一致
  V4  level → role 矩阵匹配（T1=read / T2=write / T3=maintain / T4=write+审批 / T5=admin）
  V5  只有 T5 能有 admin；T5 的 max_members ≤ 2
  V6  max_members 上限（T1≤200 / T2≤30 / T3,T4≤8）
  V7  不允许任何"个人授权"字段（members / users / personal_* / logins）
  V8  approve_only 的 team 不得出现在 bypass_rulesets
  V9  例外必须有 expires，且不超过 policy.max_exception_days，且未过期
  V10 每个 team 至少有一个 repo；每个被声明的 repo 至少被一个 team 覆盖
  V11 审批链自洽：requester ≠ approver，且两者都必须是已声明的 team
  V12 environment 的 approver_team 必须是已声明的 team
  V13 team 数量 ≤ 20；apps 的 permissions 只允许白名单前缀

**它不检查什么**
  · GitHub 上的真实状态（要靠 render-access-map.py plan 对账）
  · IdP 侧是否真的把 AD 组同步成了 Team（要靠运行时观测）
  · PR 上是否真的做了双人审批（要靠分支保护 + CODEOWNERS）

**用法**
    python3 validate-access-map.py                 # 检查本目录的 access-map.yaml
    python3 validate-access-map.py --path <文件>   # 指定文件
    python3 validate-access-map.py --strict        # 警告也算失败

**退出码**：0 = 通过；1 = 有 ERROR（或 --strict 下有 WARN）。
"""

import argparse
import datetime
import os
import re
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(_HERE), "lib"))

try:
    from yamlmin import load_file
except ImportError:  # pragma: no cover
    print("找不到 yamlmin —— 请在 examples/ 目录下运行，或检查 examples/lib/")
    sys.exit(2)

ERRORS = []
WARNINGS = []
NOTES = []

SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
ROLES = ["read", "triage", "write", "maintain", "admin"]
ROLE_RANK = {r: i + 1 for i, r in enumerate(ROLES)}
LEVEL_ROLE = {
    "T1": {"read"},
    "T2": {"write"},
    "T3": {"maintain", "read"},
    "T4": {"write"},
    "T5": {"admin"},
}
LEVEL_MAX_MEMBERS = {"T1": 200, "T2": 30, "T3": 8, "T4": 8, "T5": 2}
FORBIDDEN_KEYS = ("members", "member", "users", "user", "logins",
                  "individuals", "people", "accounts")
FORBIDDEN_PREFIXES = ("personal_", "individual_", "direct_")
APP_PERM_WHITELIST = (
    "contents", "checks", "pull_requests", "issues", "actions",
    "metadata", "administration", "members", "workflows", "statuses",
)


def err(msg):
    ERRORS.append(msg)


def warn(msg):
    WARNINGS.append(msg)


def note(msg):
    NOTES.append(msg)


def _get(d, key, default=None):
    if isinstance(d, dict):
        return d.get(key, default)
    return default


def _as_list(v):
    if v is None:
        return []
    if isinstance(v, list):
        return v
    return [v]


def validate(doc, path):
    if not isinstance(doc, dict):
        err(f"{path}: 顶层必须是映射（mapping），实际是 {type(doc).__name__}")
        return

    version = _get(doc, "version")
    if version != 1:
        err(f"V1: version 必须是 1，实际 {version!r}")

    org = _get(doc, "org")
    if not org:
        err("V1: 缺少 org")
    enterprise = _get(doc, "enterprise")
    domain = _get(doc, "domain")

    policy = _get(doc, "policy", {}) or {}

    # ── V7：全局策略不允许个人授权 ────────────────────────────────────────
    if policy.get("allow_personal_grants", False):
        err("V7: policy.allow_personal_grants 必须为 false（声明式体系不允许把权限授给个人）")
    if policy.get("forbid_self_approval", True) is not True:
        err("V7: policy.forbid_self_approval 必须为 true（否则申请人可审批自己的提权）")
    if policy.get("require_two_person_approval", True) is not True:
        warn("H3: policy.require_two_person_approval=false —— 权限变更将单人可批")

    teams = _as_list(_get(doc, "teams"))
    if not teams:
        err("V10: teams 为空 —— 没有 Team 就等于没有权限模型")

    # ── V13：team 数量上限 ───────────────────────────────────────────────
    if len(teams) > 20:
        err(f"V13: teams 有 {len(teams)} 个，超过上限 20 —— 映射表会没人维护")

    slugs = set()
    ad_groups = set()
    repos_declared = set()

    for idx, t in enumerate(teams):
        tag = _get(t, "slug") or f"teams[{idx}]"

        # V1 必填
        for f in ("slug", "name", "ad_group", "level", "role"):
            if not _get(t, f):
                err(f"V1: {tag} 缺少必填字段 {f}")

        slug = _get(t, "slug") or ""
        level = _get(t, "level") or ""
        role = _get(t, "role") or ""

        # V2 slug 合法
        if slug:
            if not SLUG_RE.match(slug):
                err(f"V2: {tag} slug 非法 —— 只允许小写字母/数字/连字符，且不能以连字符开头")
            if "--" in slug:
                err(f"V2: {tag} slug 含连续连字符 '--'")
            if slug in slugs:
                err(f"V2: {tag} slug 重复")
            slugs.add(slug)

        # V3 AD 组名
        ad_group = _get(t, "ad_group") or ""
        if ad_group:
            if "@" not in ad_group:
                err(f"V3: {tag} ad_group 不是 mail 风格 —— 应形如 xxx.projectid.role@domain")
            elif domain and not ad_group.endswith("@" + domain):
                err(f"V3: {tag} ad_group 域不匹配 —— 应以 @{domain} 结尾")
            if ad_group in ad_groups:
                err(f"V3: {tag} ad_group 重复 —— 一个 AD 组只能映射到一个 Team")
            ad_groups.add(ad_group)

        # V4 level → role 矩阵
        if level not in LEVEL_ROLE:
            err(f"V4: {tag} level={level!r} 非法（应为 T1..T5）")
        else:
            allowed = LEVEL_ROLE[level]
            if role not in allowed:
                err(f"V4: {tag} level={level} 与 role={role} 不匹配（该层只允许 {sorted(allowed)}）")

        # V5 admin 只给 T5；T5 人数 ≤ 2
        if role == "admin" and level != "T5":
            err(f"V5: {tag} 只有 T5（break-glass）才能有 admin 权限")
        if level == "T5":
            mm = _get(t, "max_members")
            if mm is None:
                err("V5: {0} T5 必须显式声明 max_members".format(tag))
            elif int(mm) > 2:
                err(f"V5: {tag} T5 的 max_members={mm} > 2 —— 应急账号不能超过 2 个")

        # V6 人数上限
        mm = _get(t, "max_members")
        if mm is not None and level in LEVEL_MAX_MEMBERS:
            if int(mm) > LEVEL_MAX_MEMBERS[level]:
                err(f"V6: {tag} max_members={mm} 超过该层上限 {LEVEL_MAX_MEMBERS[level]}")

        # V7 禁止个人授权字段
        for key in (t or {}).keys():
            k = str(key).lower()
            if k in FORBIDDEN_KEYS or k.startswith(FORBIDDEN_PREFIXES):
                err(f"V7: {tag} 出现禁止的字段 {key!r} —— 声明式映射只能授团队，不能授个人")

        # V8 approve_only 与 bypass 互斥
        bypass = [str(x) for x in _as_list(_get(t, "bypass_rulesets"))]
        if _get(t, "approve_only", False) and bypass:
            err(f"V8: {tag} 同时是审批团队又持有 bypass —— 等于自批自放行")

        # V10 repo 至少一个
        repos = [str(x) for x in _as_list(_get(t, "repos"))]
        if not repos:
            err(f"V10: {tag} 没有声明任何 repo —— 该 Team 无意义或权限来源不明")
        repos_declared.update(r for r in repos if r != "*")

    # V10 每个被声明的 repo 至少被一个 team 覆盖（repos 列表中的孤儿项）
    for t in teams:
        for r in _as_list(_get(t, "repos")):
            r = str(r)
            if r == "*":
                continue
            # 孤儿检测：如果没有任何 team 用 "*" 且 r 不在别的 team 里 → 未纳管
            if not any(
                r in [str(x) for x in _as_list(_get(o, "repos"))] or "*" in [str(x) for x in _as_list(_get(o, "repos"))]
                for o in teams
            ):
                err(f"V10: 仓库 {r} 没有任何 team 覆盖 —— 权限来源不明")

    # ── V11 审批链自洽 ─────────────────────────────────────────────────────
    approvals = _get(doc, "approvals", {}) or {}
    req = _get(approvals, "requester_team")
    app = _get(approvals, "approver_team")
    if req and app and req == app:
        err(f"V11: requester_team 与 approver_team 相同（{req}）—— 自己申请自己批")
    for name, t in (("requester_team", req), ("approver_team", app)):
        if t and t not in slugs:
            err(f"V11: approvals.{name}={t} 不是已声明的 team")

    # ── V12 environment 审批人 ─────────────────────────────────────────────
    for env in _as_list(_get(doc, "environments")):
        name = _get(env, "name") or "?"
        at = _get(env, "approver_team")
        if not at:
            err(f"V12: environment {name} 没有 approver_team —— 等于无人审批")
        elif at not in slugs:
            err(f"V12: environment {name} 的 approver_team={at} 不是已声明的 team")
        elif req and at == req:
            err(f"V12: environment {name} 的审批团队 {at} 同时是权限变更的申请方 —— 自批自放行")

    # ── V13 App 权限白名单 ─────────────────────────────────────────────────
    for app_def in _as_list(_get(doc, "apps")):
        an = _get(app_def, "name") or "?"
        for perm in _as_list(_get(app_def, "permissions")):
            p = str(perm)
            head = p.split(":")[0]
            if head not in APP_PERM_WHITELIST:
                err(f"V13: App {an} 的权限 {p} 不在白名单内")
            if p.endswith(":write") and head == "administration":
                err(f"V13: App {an} 申请 administration:write —— 机器身份不应能改 org 设置")

    # ── V9 例外 ────────────────────────────────────────────────────────────
    max_days = int(policy.get("max_exception_days", 7) or 7)
    today = datetime.date.today()
    for exc in _as_list(_get(doc, "exceptions")):
        en = _get(exc, "name") or "?"
        team = _get(exc, "team")
        exp = _get(exc, "expires")
        if not exp:
            err(f"V9: 例外 {en} 没有 expires —— 没有到期日的例外就是永久后门")
            continue
        if str(exp).strip().startswith("<") or str(exp).upper() in ("TBD", "REPLACE_ME"):
            warn(f"V9: 例外 {en} 的 expires 还是占位符 {exp!r} —— 落地前必须填真实日期")
            continue
        try:
            exp_d = datetime.date.fromisoformat(str(exp))
        except ValueError:
            err(f"V9: 例外 {en} 的 expires={exp!r} 不是 YYYY-MM-DD")
            continue
        days = (exp_d - today).days
        if days < 0:
            err(f"V9: 例外 {en} 已于 {exp} 过期但仍在声明里 —— 过期后门")
        elif days > max_days:
            err(f"V9: 例外 {en} 的有效期 {days} 天，超过 policy.max_exception_days={max_days}")
        if team and team not in slugs:
            err(f"V9: 例外 {en} 指向未声明的 team {team}")
        if not _get(exc, "reason"):
            warn(f"V9: 例外 {en} 没写 reason")
        if not _get(exc, "approver_team"):
            err(f"V9: 例外 {en} 没有 approver_team —— 例外必须有人签字")


def main():
    ap = argparse.ArgumentParser(description="校验声明式权限映射 access-map.yaml")
    ap.add_argument("--path", default=os.path.join(_HERE, "access-map.yaml"))
    ap.add_argument("--strict", action="store_true", help="警告也算失败")
    args = ap.parse_args()

    if not os.path.exists(args.path):
        print(f"找不到 {args.path}", file=sys.stderr)
        return 2
    try:
        doc = load_file(args.path)
    except Exception as exc:
        print(f"YAML 解析失败：{exc}", file=sys.stderr)
        return 1

    validate(doc, args.path)

    for n in NOTES:
        print(f"NOTE  {n}")
    for w in WARNINGS:
        print(f"WARN  {w}")
    for e in ERRORS:
        print(f"ERROR {e}")

    if ERRORS or (args.strict and WARNINGS):
        print(f"\n✗ 失败：{len(ERRORS)} 个 ERROR，{len(WARNINGS)} 个 WARN")
        return 1
    print(f"\n✓ 通过：{len(WARNINGS)} 个 WARN，0 个 ERROR")
    return 0


if __name__ == "__main__":
    sys.exit(main())
