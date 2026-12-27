#!/usr/bin/env python3
"""
校验 deploy-policy.yaml —— 把「Deploy Control 的护栏」变成可执行断言。

**它解决什么问题**
    策略文件配错的最大风险不是"报错"，而是"**配成一个门禁形同虚设的策略**"：

      ┌────────────────────────────────────────────────────────────┐
      │ D1  时区写成 UTC 偏移 → DST 切换那天窗口错位              │
      │ D2  窗口 end < start → 永远匹配不到（或永远匹配）          │
      │ D3  timeout 缺失 → 部署卡死没人管                          │
      │ D4  生产环境 overrunPolicy=ignore → 窗口形同虚设           │
      │ D5  可执行状态里混进 draft/reviewing → 未审批也能部署      │
      │ D6  生产目标没有必需验证 → "部署成功"= 没验证过            │
      │ D7  探针用 http 明文 / level 写错 → 验证形同虚设            │
      │ D8  explicitRevision=false → 同步到"当前版本"，可能不是审批版│
      │ D9  没开 CR 平台回写 / 没开对账 → 部署了但没人知道          │
      │ D10 并发配置不合理 → 同 app 并发互相踩                       │
      │ D11 没有完成通知 / 通知丢了没人兜底 → 部署永远卡在 Syncing   │
      └────────────────────────────────────────────────────────────┘

    这 10 条全是**静态可查**的。本脚本把它们写成断言，接到 CI 里。

**用法**
    python3 validate-deploy-policy.py
    python3 validate-deploy-policy.py --path <文件>
    python3 validate-deploy-policy.py --strict      # 警告也算失败

**退出码**：0 = 通过；1 = 有 ERROR（或 --strict 下有 WARN）。
"""

import argparse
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

HM = re.compile(r"^([01]?\d|2[0-3]):([0-5]\d)$")
IANA = re.compile(r"^[A-Za-z]+(/[A-Za-z_+\-0-9]+)+$")
DUR = re.compile(r"^(\d+)(s|m|h|d)$")

NON_EXECUTABLE = {"draft", "reviewing", "rejected", "cancelled", "expired", "unknown", "closed"}
VALID_OVERRUN = {"hard-stop", "grace", "ignore"}
VALID_LEVELS = {"L1", "L2", "L3"}


def err(msg):
    ERRORS.append(msg)


def warn(msg):
    WARNINGS.append(msg)


def _get(d, key, default=None):
    if isinstance(d, dict):
        return d.get(key, default)
    return default


def _as_list(v):
    if v is None:
        return []
    return v if isinstance(v, list) else [v]


def _minutes(hhmm):
    m = HM.match(str(hhmm))
    if not m:
        return None
    return int(m.group(1)) * 60 + int(m.group(2))


def _seconds(v):
    m = DUR.match(str(v).strip())
    if not m:
        return None
    n = int(m.group(1))
    unit = m.group(2)
    return n * {"s": 1, "m": 60, "h": 3600, "d": 86400}[unit]


def validate(doc):
    # ── D1 时区 ────────────────────────────────────────────────────────────
    tz = _get(doc, "timezone")
    if not tz:
        err("D1: 缺少 timezone")
    elif not IANA.match(str(tz)):
        err("D1: timezone 必须用 IANA 名（如 Asia/Shanghai），不能写 UTC 偏移 —— "
            "偏移会把 DST 规则写死")

    # ── D5 CR 门禁 ─────────────────────────────────────────────────────────
    cr = _get(doc, "cr", {}) or {}
    statuses = [str(s).lower() for s in _as_list(_get(cr, "allowedExecutableStatuses"))]
    if not statuses:
        err("D5: cr.allowedExecutableStatuses 为空 —— 没有可执行状态 = 什么都部署不了")
    for s in statuses:
        if s in NON_EXECUTABLE:
            err("D5: cr.allowedExecutableStatuses 含不可执行状态 %r —— 会让未审批的 CR 也能部署" % s)
    if _get(cr, "requireValidPeriod", False) is not True:
        err("D5: cr.requireValidPeriod 必须为 true —— "
            "不判 CR 有效期 = 过期 CR 也能部署")
    if int(_get(cr, "minApprovals", 0) or 0) < 1:
        err("D5: cr.minApprovals 至少为 1")
    if _get(cr, "forbidSelfApproval", False) is not True:
        warn("D5: cr.forbidSelfApproval=false —— 申请人可自批自己的 CR")

    # ── D2 / D4 窗口 ───────────────────────────────────────────────────────
    windows = _as_list(_get(doc, "windows"))
    if not windows:
        err("D2: 没有配置任何窗口 —— 部署将永远无法放行")
    window_len_min = {}
    for w in windows:
        env = _get(w, "env") or "?"
        start = _get(w, "start")
        end = _get(w, "end")
        sm, em = _minutes(start), _minutes(end)
        if sm is None:
            err("D2: 窗口 %s 的 start=%r 不是 HH:MM" % (env, start))
        if em is None:
            err("D2: 窗口 %s 的 end=%r 不是 HH:MM" % (env, end))
        if sm is not None and em is not None:
            if em <= sm:
                err("D2: 窗口 %s 的 end(%s) 必须晚于 start(%s)；跨天窗口需要显式建模，"
                    "不能靠 end<start 隐式表达" % (env, end, start))
            else:
                window_len_min[env] = em - sm
        if not _as_list(_get(w, "days")):
            err("D2: 窗口 %s 没有 days —— 永远匹配不到" % env)
        wtz = _get(w, "tz") or tz
        if wtz and not IANA.match(str(wtz)):
            err("D1: 窗口 %s 的 tz=%r 不是 IANA 名" % (env, wtz))
        policy = _get(w, "overrunPolicy")
        if policy not in VALID_OVERRUN:
            err("D4: 窗口 %s 的 overrunPolicy=%r 非法（应为 %s）"
                % (env, policy, sorted(VALID_OVERRUN)))
        elif str(env).lower() in ("prod", "prd", "production") and policy == "ignore":
            err("D4: 生产环境窗口 %s 的 overrunPolicy=ignore —— "
                "窗口形同虚设（没做完也能完成）" % env)

    # ── D3 timeout ─────────────────────────────────────────────────────────
    timeouts = _get(doc, "timeouts", {}) or {}
    for key in ("gate", "waiting", "sync", "verify"):
        if key not in timeouts:
            err("D3: 缺少 timeouts.%s —— 缺 deadline = 部署卡死没人管" % key)
        elif _seconds(timeouts[key]) is None:
            err("D3: timeouts.%s=%r 格式非法（应为 30s / 10m / 4h / 1d）" % (key, timeouts[key]))

    # ── D6 / D7 目标与验证 ─────────────────────────────────────────────────
    targets = _as_list(_get(doc, "targets"))
    if not targets:
        err("D6: 没有配置任何 target")
    apps = set()
    for t in targets:
        app = _get(t, "app")
        env = _get(t, "env") or "?"
        if not app:
            err("D6: target 缺少 app")
        elif app in apps:
            err("D6: app %s 重复声明 —— 同一 app 只能有一条 target 规则" % app)
        else:
            apps.add(app)
        for f in ("argocdProject", "cluster", "namespace"):
            if not _get(t, f):
                err("D6: target %s 缺少 %s" % (app, f))

        vers = _as_list(_get(t, "verifications"))
        required_l2 = any(
            str(_get(v, "level")) == "L2" and _get(v, "required", False) is True
            for v in vers
        )
        if str(env).lower() in ("prod", "prd", "production") and not required_l2:
            err("D6: 生产 target %s 没有必需的 L2 冒烟验证 —— "
                "\"部署成功\" 会等于\"没验证过\"" % app)

        for v in vers:
            lvl = _get(v, "level")
            if lvl not in VALID_LEVELS:
                err("D7: target %s 的验证 level=%r 非法（应为 L1/L2/L3）" % (app, lvl))
            vtype = _get(v, "type")
            url = _get(v, "url")
            if vtype == "http":
                if not url:
                    err("D7: target %s 的 http 验证缺 url" % app)
                elif str(url).startswith("http://"):
                    err("D7: target %s 的探针 %r 用了明文 http —— 生产探针必须 https" % (app, url))
            if _get(v, "required", False) is True and _get(v, "level") == "L1":
                warn("D7: target %s 把 L1 标成 required —— "
                    "L1 由 Argo CD 自己判定，不需要再声明一次" % app)

    # ── D8 Argo CD 交互 ───────────────────────────────────────────────────
    argocd = _get(doc, "argocd", {}) or {}
    if _get(argocd, "explicitRevision", False) is not True:
        err("D8: argocd.explicitRevision 必须为 true —— "
            "不显式指定 revision = 同步到\"当前版本\"，可能不是 CR 审批的那一版")
    if _get(argocd, "requireAutoSyncDisabled", False) is not True:
        warn("D8: argocd.requireAutoSyncDisabled=false —— "
            "Argo CD 自动同步开着的话，Deploy Control 挂了 = 无人管生产")

    # ── D10 并发 ──────────────────────────────────────────────────────────
    conc = _get(doc, "concurrency", {}) or {}
    if int(_get(conc, "perApp", 0) or 0) < 1:
        err("D10: concurrency.perApp 至少为 1")
    elif int(_get(conc, "perApp", 1)) > 1:
        warn("D10: concurrency.perApp > 1 —— 同一 app 并发部署会互相踩")
    if int(_get(conc, "workers", 0) or 0) < 1:
        err("D10: concurrency.workers 至少为 1")
    if int(_get(conc, "perCluster", 0) or 0) < 1:
        err("D10: concurrency.perCluster 至少为 1")

    # ── D9 回写 ────────────────────────────────────────────────────────────
    wb = _get(doc, "writeback", {}) or {}
    crp = _get(wb, "crPlatform", {}) or {}
    if _get(crp, "enabled", False) is True:
        err("D9: writeback.crPlatform.enabled=true —— "
            "CR 平台没有写接口，只能只读；结果出口是 GitHub + 账本")
    if _get(crp, "readOnly", False) is not True:
        err("D9: writeback.crPlatform.readOnly 必须为 true —— "
            "CR 平台对 Deploy Control 只读（没有写部署记录的接口）")
    gh = _get(wb, "github", {}) or {}
    if _get(gh, "deployment", False) is not True:
        err("D9: writeback.github.deployment 必须为 true —— "
            "CR 平台不能写，GitHub deployment 是唯一的外部 append-only 证据")
    owner = _get(gh, "deploymentOwner")
    if owner != "deploy-control":
        err("D9: writeback.github.deploymentOwner 必须为 deploy-control —— "
            "deployment 对象的唯一创建者是我们；Notifications 再写一遍会出现"
            "同一 revision 两个 deployment、状态互相矛盾")
    if _get(_get(wb, "ledger", {}) or {}, "enabled", False) is not True:
        err("D9: writeback.ledger.enabled 必须为 true —— 账本是幂等与对账的依据")
    if _get(_get(wb, "reconcile", {}) or {}, "enabled", False) is not True:
        err("D9: writeback.reconcile.enabled 必须为 true —— "
            "没有对账任务 = 回写丢了永远没人知道")

    # ── D11 完成通知 ────────────────────────────────────────────────────────
    nt = _get(doc, "notifications", {}) or {}
    if not nt:
        err("D11: 缺少 notifications 段 —— 没有完成通知通道，"
            "Deploy Control 不知道 Argo CD 什么时候做完")
    else:
        if not _get(nt, "service"):
            err("D11: notifications.service 必须指定 Argo CD Notifications 的 service 名")
        if not _get(nt, "endpoint"):
            err("D11: notifications.endpoint 必须写 —— Argo CD 要能访问到它")
        triggers = [str(t) for t in _as_list(_get(nt, "triggers"))]
        if not triggers:
            err("D11: notifications.triggers 为空 —— 收不到任何事件")
        for need in ("on-sync-succeeded", "on-sync-failed"):
            if need not in triggers:
                err("D11: notifications.triggers 缺少 %s —— "
                    "成功/失败两种结局都必须收到" % need)
        scope = _get(nt, "subscriptionScope")
        if scope not in ("AppProject", "Application", "AppSet"):
            err("D11: notifications.subscriptionScope=%r 非法" % scope)
        keys = [str(k) for k in _as_list(_get(nt, "correlationKeys"))]
        for need in ("app", "revision"):
            if need not in keys:
                err("D11: notifications.correlationKeys 缺少 %s —— "
                    "通知里没有 deploy_id，只能靠 (app, revision) 反查" % need)
        pf = _get(nt, "pollFallback", {}) or {}
        if _get(pf, "enabled", False) is not True:
            err("D11: notifications.pollFallback.enabled 必须为 true —— "
                "通知没有重试保证，轮询兜底是必需的第二条腿")


def main():
    ap = argparse.ArgumentParser(description="校验 Deploy Control 策略 deploy-policy.yaml")
    ap.add_argument("--path", default=os.path.join(_HERE, "deploy-policy.yaml"))
    ap.add_argument("--strict", action="store_true")
    args = ap.parse_args()

    if not os.path.exists(args.path):
        print("找不到 %s" % args.path, file=sys.stderr)
        return 2
    try:
        doc = load_file(args.path)
    except Exception as exc:
        print("YAML 解析失败：%s" % exc, file=sys.stderr)
        return 1

    validate(doc)

    for w in WARNINGS:
        print("WARN  %s" % w)
    for e in ERRORS:
        print("ERROR %s" % e)

    if ERRORS or (args.strict and WARNINGS):
        print("\n✗ 失败：%d 个 ERROR，%d 个 WARN" % (len(ERRORS), len(WARNINGS)))
        return 1
    print("\n✓ 通过：%d 个 WARN，0 个 ERROR" % len(WARNINGS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
