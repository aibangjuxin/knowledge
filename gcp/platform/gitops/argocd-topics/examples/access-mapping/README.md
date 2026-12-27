# examples/access-mapping/ · 声明式权限映射的可落地工件

> 这个目录把 [`gh-enterprise/28-declarative-access-mapping.md`](../../gh-enterprise/28-declarative-access-mapping.md)
> 里的方案变成**一个声明文件 + 两个能跑的脚本 + 一个执行器示例**。
>
> **一句话**：把「AD 组 → GitHub Team → 仓库权限」的映射从"点鼠标"变成"**写文件**"，
> 文件放在**受保护的独立配置仓**，项目开发者只读，改动必须双人审批。

---

## 1. 文件清单

| 文件 | 是什么 | 角色 |
|---|---|---|
| [`access-map.yaml`](./access-map.yaml) | ★ **声明源**：AD 组 ⇄ Team ⇄ 仓库/环境/机器身份 的唯一真相 | 声明（data） |
| [`validate-access-map.py`](./validate-access-map.py) | 静态校验：把 13 条护栏（V1–V13）变成断言 | 策略检查 |
| [`render-access-map.py`](./render-access-map.py) | `matrix` 渲染矩阵；`plan` 与 GitHub 现状**对账（drift）** | 观测 |
| [`github_access.tf`](./github_access.tf) | Terraform 形态的执行器示例（管结构，不管成员） | 执行器 |

## 2. 30 秒跑起来

```bash
cd argocd-topics/examples/access-mapping

# ① 静态校验（不连 GitHub）—— 提权护栏在这里被拦
python3 validate-access-map.py

# ② 渲染矩阵（人看的视图）
python3 render-access-map.py matrix

# ③ 与 GitHub 现状对账（需要 gh 已登录且对该 org 有 admin 权限）
python3 render-access-map.py plan
python3 render-access-map.py plan --strict    # 有漂移时退出码 1（可进 CI/定时任务）
```

## 3. 三个脚本的分工（对应"受管同步服务"的三个环节）

```
   声明（access-map.yaml）
        │
        ├──▶ validate-access-map.py   ← ① 策略层：这条声明允不允许？（V1–V13）
        │                                 ★ 拦的是"配成能给自己提权"
        │
        ├──▶ render-access-map.py matrix ← ② 观测层：人看一眼矩阵
        │
        └──▶ render-access-map.py plan   ← ③ 观测层：声明 vs 现实（drift）
                                            ★ D2=EXTRA 就是"有人绕过声明手工加了权限"

   执行器（github_access.tf / 自研 controller）
        └──▶ terraform plan → 审批 → terraform apply
```

> ★ **执行器不负责"判断该不该改"**，那是 ① 的事；
> **执行器也不负责"改完对不对"**，那是 ③ 的事。
> 三者分开，权限才不会集中到一个人/一个脚本手里。

## 4. ★ 最重要的三条边界

| 边界 | 说明 | 违反的后果 |
|---|---|---|
| **成员归 IdP，结构归声明** | Team **成员**由 AD 组同步；Terraform/执行器只管 Team 与仓库角色 | 两个写入者抢同一对象 → 互相删人 |
| **执行器不能改自己的授权边界** | 执行器身份**不能**有 `administration:write`、不能改 org owner、不能改映射文件 | 提权后门 |
| **审批人 ≠ 申请人 ≠ 执行器** | 三者必须是不同身份 | 自批自apply |

## 5. 校验规则速查（V1–V13）

| 编号 | 规则 | 挡住的提权手法 |
|---|---|---|
| V1 | 必填字段齐全 | 残缺声明被 apply |
| V2 | slug 合法（无 `@` / `.` / 连续 `-`） | 同步静默失效 |
| V3 | AD 组名 mail 风格且域一致 | 映射到错误的组 |
| V4 | level ↔ role 矩阵匹配 | 用 T1 的壳拿 T5 的权 |
| V5 | 只有 T5 能 admin；T5 ≤ 2 人 | 日常组拿到 admin |
| V6 | 人数上限 | 范围失控 |
| V7 | **禁止个人授权字段** | 把自己写进 members |
| V8 | 审批团队不得同时持有 bypass | 自批自放行 |
| V9 | 例外必须有到期日且不超上限 | 永久后门 / 过期后门 |
| V10 | 仓库必须有 team 覆盖 | 权限来源不明 |
| V11 | 申请方 ≠ 审批方 | 自批 |
| V12 | Environment 审批人必须是已声明 team 且 ≠ 申请方 | 无人审批 / 自批 |
| V13 | App 权限白名单；禁 `administration:write` | 机器身份越权 |

## 6. 漂移（drift）信号怎么读

| 信号 | 含义 | 处理 |
|---|---|---|
| `MISSING` | 声明里有，GitHub 上没有 | 有人该有的权限没生效 → 查同步 |
| ★ `EXTRA` | GitHub 上有，声明里没有 | **有人在 UI 上手工加了权限** → 立即查 audit log |
| `MISMATCH` | 角色不一致 | 权限被放大或缩小 → 查执行器是否半途失败 |
| ★ `EMPTY` | 审批团队 0 人 | **等于无人审批** → 立刻补人 |
| `OVERSIZE` | 人数超 `max_members` | 范围失控 |

## 7. 关联文档

| 主题 | 文档 |
|---|---|
| ★ **声明式权限映射方案（含威胁模型与落地顺序）** | [`gh-enterprise/28-declarative-access-mapping.md`](../../gh-enterprise/28-declarative-access-mapping.md) |
| ★ **受管同步服务 / IaC / 执行器 三个概念澄清** | [`gh-enterprise/29-concepts-managed-sync-iac-executor.md`](../../gh-enterprise/29-concepts-managed-sync-iac-executor.md) |
| Org 层权限治理（组分层、四层访问模型、基线） | [`../../../org-best-practices.md`](../../../org-best-practices.md) |
| Ruleset 也是声明式配置（下发 + 校验） | [`../rulesets/`](../rulesets/) · [`16-ruleset-install-runbook.md`](../../git-apps/16-ruleset-install-runbook.md) |
| Argo CD 的控制器模型（调谐型执行器的范本） | [`../../gh-enterprise/18-framework-github-first-gitops.md`](../../gh-enterprise/18-framework-github-first-gitops.md) |
