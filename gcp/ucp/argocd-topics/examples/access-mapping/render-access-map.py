#!/usr/bin/env python3
"""
render-access-map.py —— 声明式权限映射的两个视图：**矩阵** 与 **漂移**。

**为什么需要它**
    声明式体系只保证"声明是对的"。真正的风险在**声明与现实不一致**：

      ┌──────────────────────────────────────────────────────────────┐
      │ D1  MISSING  声明里有，GitHub 上没有   → 有人该有的权限没有 │
      │ D2  EXTRA    GitHub 上有，声明里没有   → ★ 有人偷偷给自己加了权限 │
      │ D3  MISMATCH 角色不一致                → 权限被放大/缩小了   │
      │ D4  EMPTY    审批团队 0 人             → 等于无人审批         │
      │ D5  OVERSIZE 团队人数超 max_members    → 范围失控            │
      └──────────────────────────────────────────────────────────────┘

    ★ D2 是最危险的一条：它意味着**有人在 GitHub UI 上手工加了权限，
      绕过了声明与审批**。所以 plan 必须定期跑，并且差异要告警。

**用法**
    python3 render-access-map.py matrix          # team × repo 矩阵（人看的，不连 GitHub）
    python3 render-access-map.py plan            # 与 GitHub 现状对账（需要 gh 登录）
    python3 render-access-map.py plan --strict   # 有漂移时退出码 1（可进 CI）
    python3 render-access-map.py plan --org <org>

**退出码**
    matrix: 恒 0
    plan:   0 = 无漂移；1 = --strict 且存在漂移；2 = 环境问题（没有 gh / 没登录）

**依赖**
    · Python 3.8+（标准库）
    · yamlmin（随本仓库 examples/lib/ 提供）
    · gh CLI（仅 plan 需要，且需要已登录且对目标 org 有 admin 权限）
"""

import argparse
import json
import os
import subprocess
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(_HERE), "lib"))

try:
    from yamlmin import load_file
except ImportError:  # pragma: no cover
    print("找不到 yamlmin —— 请在 examples/ 目录下运行，或检查 examples/lib/")
    sys.exit(2)

ROLES = ["read", "triage", "write", "maintain", "admin"]
PERM_TO_ROLE = [
    ("admin", "admin"),
    ("maintain", "maintain"),
    ("push", "write"),
    ("triage", "triage"),
    ("pull", "read"),
]


def _get(d, key, default=None):
    if isinstance(d, dict):
        return d.get(key, default)
    return default


def _as_list(v):
    if v is None:
        return []
    return v if isinstance(v, list) else [v]


def gh_json(args):
    """调 gh CLI 并解析 JSON。失败时退出码 2（环境问题，不是漂移）。"""
    try:
        proc = subprocess.run(["gh"] + args, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        print("找不到 gh CLI —— plan 命令需要 GitHub CLI 且已登录", file=sys.stderr)
        sys.exit(2)
    if proc.returncode != 0:
        print("gh " + " ".join(args) + " 失败：" + proc.stderr.strip(), file=sys.stderr)
        sys.exit(2)
    try:
        return json.loads(proc.stdout or "[]")
    except json.JSONDecodeError:
        print("gh " + " ".join(args) + " 返回的不是合法 JSON", file=sys.stderr)
        sys.exit(2)


def effective_role(perms):
    """从 GitHub 的 permissions 字典推出最高角色。"""
    for key, role in PERM_TO_ROLE:
        if (perms or {}).get(key):
            return role
    return "none"


def load_map(path):
    doc = load_file(path)
    teams = []
    for t in _as_list(_get(doc, "teams")):
        teams.append({
            "slug": _get(t, "slug"),
            "name": _get(t, "name"),
            "level": _get(t, "level"),
            "role": _get(t, "role"),
            "ad_group": _get(t, "ad_group"),
            "max_members": _get(t, "max_members"),
            "approve_only": bool(_get(t, "approve_only", False)),
            "repos": [str(x) for x in _as_list(_get(t, "repos"))],
        })
    return doc, teams


def cmd_matrix(args, doc, teams):
    org = _get(doc, "org", "?")
    repo_names = []
    for t in teams:
        for r in t["repos"]:
            if r != "*" and r not in repo_names:
                repo_names.append(r)
    repo_names.sort()

    print("\n组织：" + org + "    Team 数：" + str(len(teams)) + "    仓库数：" + str(len(repo_names)) + "\n")
    header = "{:<34}{:<5}{:<10}".format("TEAM", "LVL", "ROLE") + "".join("{:<20}".format(r[:18]) for r in repo_names)
    print(header)
    print("-" * len(header))
    for t in teams:
        cells = []
        for r in repo_names:
            if "*" in t["repos"] or r in t["repos"]:
                cells.append("{:<20}".format(t["role"]))
            else:
                cells.append("{:<20}".format("-"))
        print("{:<34}{:<5}{:<10}".format(t["slug"], t["level"], t["role"]) + "".join(cells))

    print("\n── AD 组绑定 ──")
    for t in teams:
        flag = "  ← 审批团队" if t["approve_only"] else ""
        print("  {:<34} ⇄ {}{}".format(t["slug"], t["ad_group"], flag))

    print("\n── 环境审批 ──")
    for env in _as_list(_get(doc, "environments")):
        print("  {:<20} approver={}  wait={}min".format(
            str(_get(env, "name")),
            str(_get(env, "approver_team")),
            _get(env, "wait_timer_minutes", 0),
        ))

    print("\n── 机器身份 ──")
    for app in _as_list(_get(doc, "apps")):
        perms = ", ".join(str(p) for p in _as_list(_get(app, "permissions")))
        print("  {:<20} {}".format(str(_get(app, "name")), perms))
    return 0


def cmd_plan(args, doc, teams):
    org = args.org or _get(doc, "org")
    print("正在读取 " + str(org) + " 的现状（需要 gh 已登录）…\n")

    all_repos = [r["name"] for r in gh_json(["repo", "list", org, "--limit", "500", "--json", "name"])]

    drift = []      # (kind, team, repo, expected, actual)
    empties = []
    oversize = []

    for t in teams:
        slug = t["slug"]
        try:
            info = gh_json(["api", "orgs/" + org + "/teams/" + slug])
        except SystemExit:
            print("团队 " + str(slug) + " 不存在 —— 声明与现实不一致（MISSING team）")
            drift.append(("MISSING_TEAM", slug, "-", "-", "-"))
            continue
        members = info.get("members_count", 0)
        if members == 0:
            empties.append(slug)
        max_m = t["max_members"]
        if max_m is not None and members > int(max_m):
            oversize.append((slug, members, max_m))

        actual = {}
        for r in gh_json(["api", "orgs/" + org + "/teams/" + slug + "/repos", "--paginate"]):
            actual[r["name"]] = effective_role(r.get("permissions"))

        declared_repos = all_repos if "*" in t["repos"] else list(t["repos"])

        for repo in declared_repos:
            got = actual.get(repo)
            if got is None:
                drift.append(("MISSING", slug, repo, t["role"], "-"))
            elif got != t["role"]:
                drift.append(("MISMATCH", slug, repo, t["role"], got))

        for repo, got in sorted(actual.items()):
            if repo not in declared_repos:
                # ★ 声明外多出来的权限 = 高危（有人绕过声明手工加的）
                drift.append(("EXTRA", slug, repo, "-", got))

    print("── 漂移 ──")
    if not drift:
        print("  ✓ 无漂移：声明与 GitHub 现状一致")
    for kind, slug, repo, exp, act in drift:
        mark = "★" if kind == "EXTRA" else " "
        print("  {} {:<14} {:<32} {:<26} 期望={:<8} 实际={}".format(mark, kind, slug, repo, exp, act))

    print("\n── 空团队（审批团队 0 人 = 无人审批）──")
    if not empties:
        print("  ✓ 无空团队")
    for s in empties:
        print("  ★ EMPTY " + str(s))

    print("\n── 人数超限 ──")
    if not oversize:
        print("  ✓ 无超限")
    for s, got, mx in oversize:
        print("  ★ OVERSIZE {}: {} > {}".format(s, got, mx))

    total = len(drift) + len(empties) + len(oversize)
    print("\n合计：" + str(total) + " 个差异")
    if args.strict and total:
        return 1
    return 0


def main():
    ap = argparse.ArgumentParser(description="渲染 / 对账声明式权限映射")
    ap.add_argument("command", choices=["matrix", "plan"])
    ap.add_argument("--path", default=os.path.join(_HERE, "access-map.yaml"))
    ap.add_argument("--org", default=None)
    ap.add_argument("--strict", action="store_true")
    args = ap.parse_args()

    if not os.path.exists(args.path):
        print("找不到 " + args.path, file=sys.stderr)
        return 2
    doc, teams = load_map(args.path)

    if args.command == "matrix":
        return cmd_matrix(args, doc, teams)
    return cmd_plan(args, doc, teams)


if __name__ == "__main__":
    sys.exit(main())
