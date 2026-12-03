# Org 最佳实践 · GitHub Enterprise 组织（google-cloud-project）与 AD Group 权限治理 & 多仓隔离

> **直接回答**：
> 「企业内已禁用个人账户自助登录，只有加入对应 AD Group 才有权限；
> 不加入 `gcp.projectid.infradevops@clienta.com` 就打不开 `https://intra.github.clienta/google-cloud-project`（404）。
> 我们需要让 **个人 ID 必须加入对应 AD Group，才能对指定的 Git Branch 执行对应操作**，
> 同时在 **同一个 Org 下存在多个 Repo 时，做好人类账户与机器账户的严格隔离**。」

> **一句话结论**
> ★ 把 GitHub Org 看成 **AD 的「权限投影」**，而不是第二个用户目录：
> **AD Group 是唯一的成员来源（SoT），GitHub Team 是权限载体，Base Permission 设为 `None` 实现多仓默认隔离，Repo Role 管仓库准入，Branch Ruleset / CODEOWNERS / Environment 管分支级操作。**
>
> 落地五条主线：
> ① **认证统一**：只走企业 SSO（SAML / LDAP）+ IdP 侧强 MFA，禁用自助注册与密码旁路；
> ② **准入单向同步**：AD Group → GitHub Team 单向同步（可审计、可对账、离职自动回收）；
> ③ **多仓默认零权限**：Org 默认仓库权限设为 **`No permission (none)`**，按 Project / 业务域建独立 AD 组与 Team，互不可见；
> ④ **分支精细受控**：`Repo Role` 只解决“能不能进仓”，**谁能对哪个 Git Branch 做什么（建分支 / push / force-push / 合并 PR / 部署）** 必须由 **Ruleset + CODEOWNERS + Environment** 引用 Team 来锁定；
> ⑤ **机器身份隔离**：每个业务域/仓库按最小权限独立安装 GitHub App（Selected repositories），绝不共用全局高权限 PAT 或超级机器人。

---

## 目录

| 章节 | 内容 | 一句话 |
|---|---|---|
| [0](#0-十条铁律) | 十条铁律 | 违反任何一条，半年后权限必然失控 |
| [1](#1-先定位404--403-到底是谁拦住了你) | 先定位 404 / 403 | 区分登录、企业层、Org 层、Repo/Branch 层 |
| [2](#2-身份模型ad-组与-github-org-的协同机制) | 身份模型（GHES vs GHEC） | AD 是成员权威，理清 SAML / LDAP / SCIM 边界 |
| [3](#3-核心授权链路个人-id--ad-group--github-team--git-branch) | **个人 ID → AD → Team → 分支** | 仓库级 Role + 分支级 Ruleset 两段式锁定 |
| [4](#4-多-repo-下的账户隔离与权限边界) | **多 Repo 账户隔离** | Base Permission=`none`、分域分仓、App/Secret 隔离 |
| [5](#5-权限矩阵与双人原则) | 权限矩阵与双人原则 | 谁能做什么、主干禁直推、Admin 双人制 |
| [6](#6-机器身份automation隔离与选型) | 机器身份（Automation） | GitHub App（按仓授权）> 独立机器用户 > 禁用 PAT |
| [7](#7-markdown-流程图与可复制模板库) | **流程图与 Markdown 模板** | Mermaid 链路图 + 4 套即拷即用的申请/建仓/Ruleset/应急模板 |
| [8](#8-安全基线清单18-条可勾选) | 安全基线清单 | 18 条可落地的检查项 |
| [9](#9-生命周期入职--转岗--离职与例外流程) | 生命周期管理 | 组变更多久生效、离职回收与 Break-glass 流程 |
| [10](#10-落地顺序m0m6防锁死) | 落地顺序 M0–M6 | 一条不会全员 404 的渐进路径 + 对账脚本 |
| [11](#11-排障手册) | 排障手册 | 404 / 403 / 组不同步 / 分支被拒决策树 |
| [12](#12-反模式清单与待拍板清单) | 反模式 & 待拍板清单 | 8 个必须禁止的做法 + 10 个需签字决策项 |

---

## 0. 十条铁律

| # | 铁律 | 为什么 |
|---|---|---|
| R1 | **AD Group 是唯一的人员授权源**；GitHub Org/Team 内不允许存在“AD 里没有的手工常驻成员” | 两套真相 = 离职漏回收 = 永久权限泄漏 |
| R2 | **权限只挂 GitHub Team，绝不挂个人 ID**（Repo Role / Ruleset / CODEOWNERS / Environment 审批人） | 个人会转岗离职，Team 绑定 AD 组可自动收回 |
| R3 | **同步方向严格单向**：`AD Group → GitHub Team`；手工改动会在下次对账/同步时被覆盖 | 双向同步 = 权限冲突与审计黑洞 |
| R4 | **Org 默认权限（Base Permission）必须为 `No permission (none)`** | 否则新老成员能看到全 Org 所有内部仓，多 Repo 隔离直接失效 |
| R5 | **两段式管分支**：Team 管“仓库准入”，**Ruleset + CODEOWNERS 管“分支操作”**；`main` 禁止任何人直接 push | 只有 `write` 权限而不配 Ruleset，等于任何人都能推烂主干 |
| R6 | **同 Org 多仓必须按域隔离**（人类分组隔离 + 机器 App 按 Selected Repositories 隔离 + Secret 隔离） | 避免 Project A 成员或 Bot 越权读写 Project B 仓库 |
| R7 | **认证只有一个入口**（企业 SSO + IdP MFA）；禁用自助注册与密码旁路 | 多一条登录路径 = 多一个绕过控制面的漏洞 |
| R8 | **Org Owner 与 Repo Admin 实行双人原则**，且至少 1 人不在日常业务开发组 | 防止单点误操作或内部越权篡改 Ruleset |
| R9 | **禁止个人 PAT 用于 CI/CD 与 GitOps**；统一用最小权限 GitHub App Installation Token | PAT 随人离职失效，且权限继承个人全集、泄漏难溯源 |
| R10 | **例外必须有明确到期时间**（工单 + 双人审批 + 临时 AD 组 + 到期自动移除 + 审计复盘） | 没有自动回收机制的临时提权 = 永久后门 |

---

## 1. 先定位：404 / 403 到底是谁拦住了你

你观察到的现象是：

> 加入 `gcp.projectid.infradevops@clienta.com` → 能打开 `https://intra.github.clienta/google-cloud-project`；
> 不加入 → **404**（而不是 403）。

**GitHub 状态码的核心设计原则**：
- 对**“你无权知道其存在”**的私有 Org 或私有 Repo，统一返回 **404**（防信息探测）；
- 对**“你能看到 Org/Repo，但当前操作权限不足”**（例如只有 `read` 却尝试 push，或被 Ruleset 拦截分支写入），返回 **403 / 拒绝推送**。

### 1.1 五层访问拦截模型（从登录到写分支）

```mermaid
flowchart TD
    U["企业员工个人 ID<br/>(例如 alice@clienta.com)"] --> L0{"L0 认证层<br/>IdP SSO (SAML/LDAP) + MFA"}
    L0 -- 失败 --> E0["被登录页拦截 / 无账号"]
    L0 -- 通过 --> L1{"L1 企业实例层<br/>是否已登录并激活 GHES 实例账号"}
    L1 -- 未激活/被禁用 --> E1["无法进入平台 / 看不到任何资源"]
    L1 -- 通过 --> L2{"L2 组织层 (Org)<br/>是否属于 google-cloud-project 的某一个 Team"}
    L2 -- 不在 Org 内 --> E2["访问 Org 或 Repo 直接返回 404"]
    L2 -- 在 Org 内 --> L3{"L3 仓库层 (Repo)<br/>Org Base Permission=None<br/>所在 Team 对该 Repo 有无 Role?"}
    L3 -- 无 Role --> E3["访问该 Repo 返回 404 (多仓隔离生效)"]
    L3 -- 有 read/write/maintain --> L4{"L4 分支与环境层 (Branch / Env)<br/>Ruleset + CODEOWNERS + Environment"}
    L4 -- 不满足分支规则 --> E4["操作被拒 (403 / Protected branch hook declined)"]
    L4 -- 满足规则 --> OK["允许执行对应 Git 分支操作 / 合并 / 部署"]
```

### 1.2 症状 → 根因对照表

| 症状 | 被拦在哪一层 | 最常见根因 | 快速验证命令 |
|---|---|---|---|
| 打不开 Org 首页（**404**） | **L2**（Org 层） | ① 没加入任何映射到该 Org 的 AD Group；② AD→Team 同步未配置或有延迟；③ AD 组名与映射表不一致 | `gh api /user/orgs` 看结果里有没有 `google-cloud-project` |
| 能进 Org，但打不开某个 Repo（**404**） | **L3**（Repo 层） | Org Base Permission 已设为 `none`，你所在的 AD 组/Team 没有被授权访问这个 Repo（**隔离生效的正常表现**） | `gh api /orgs/google-cloud-project/teams/<slug>/repos` |
| 能看代码（Repo 可见），但 push / 改设置报 **403** | **L3 / L4** | ① 所在 Team 只有 `read`，没有 `write`；② 分支受 Ruleset 保护（例如禁止直推 `main`、必须走 PR、未过 CR Check） | `gh api repos/google-cloud-project/<repo> --jq '.permissions'` |
| 登录时直接被 IdP 拒绝 | **L0**（认证层） | 账号未开通 GitHub 应用访问策略，或未通过 IdP MFA | 检查 AD FS / Entra ID 登录审计日志 |
| 账号被停用/离职后仍能推代码 | **L0 / L2 / L3** | ① 只删了 AD 组没停账号或同步脚本没跑；② 曾经给个人直接授过 Repo Collaborator；③ 残留个人 PAT / SSH Key | 查 `collaborators` 直授清单与 `audit-log` |

> 【推荐实现】**排障永远从 `gh api /user/orgs` 和 `gh api /user/teams` 开始**：
> 1. `/user/orgs` 里没有 `google-cloud-project` → 问题在 **L2（AD 组未同步进 Org）**；
> 2. `/user/orgs` 里有，但目标 Repo 404 → 问题在 **L3（该 Team 没绑这个 Repo）**；
> 3. Repo 能拉取但 push 失败 → 问题在 **L4（Repo Role 不足或命中了 Branch Ruleset）**。

---

## 2. 身份模型：AD 组与 GitHub Org 的协同机制

### 2.1 三权分立：谁管什么

| 维度 | 权威方（SoT） | GitHub 侧的角色 | 禁止做法 |
|---|---|---|---|
| **1. 身份与认证**（你是谁、密码/MFA） | 企业 IdP（AD / Entra ID / AD FS） | 作为 SP（Service Provider）信任 IdP | 允许员工自建本地密码账号 |
| **2. 组与成员资格**（你在哪个组） | **AD Group** | 由同步机制单向写入 **GitHub Team** | 在 GitHub 页面手工点 “Add member” 常驻加人 |
| **3. 仓库与分支授权**（能看/改哪个仓、哪个分支） | **GitHub Org**（Team → Repo Role + Ruleset） | 唯一的权限边界执行者 | 把权限直接绑定到个人 GitHub Username |

> ★ **关键认知**：GitHub 权限模型里没有“AD 组”这个原生对象，只有 **Team** 和 **User**。
> 因此，企业治理的核心工件是一张版本化的 **`AD Group ↔ GitHub Team ↔ Repo/Branch`** 映射契约。

### 2.2 同步机制对比（★ 务必分清 GHES 与 GHEC 的能力边界）

【官方保证 / 部署前验证项】很多团队在实施时容易把 **GitHub Enterprise Cloud (GHEC)** 的文档直接套用到内网自建的 **GitHub Enterprise Server (GHES)** 上，导致找不到配置开关。下表给出精确区分：

| 机制 | 适用平台 | 成员与组同步能力 | 离职/移出组回收 | 适用评估 |
|---|---|---|---|---|
| **SAML SSO + SCIM** | GHEC / GHES（SCIM 能力随 GHES 版本及 Enterprise 配置而异，见部署前验证） | SAML 管登录；SCIM 管账号供给、停用与组同步 | **实时/准实时**（IdP 移出组或停号即生效） | 若当前 GHES 版本与 IdP（如 Entra ID / Okta）支持 SCIM，这是**最优自动方案** |
| **SAML SSO + 自建 AD→Team 同步器（GitHub App）** | **GHES 内网最通用**（AD FS / 任意 LDAP/AD） | SAML 只负责登录与 MFA；由内部定时/事件驱动脚本（GitHub App）查询 AD 组并调用 GitHub Team API 增删成员 | **分钟级~小时级**（取决于同步周期 + 每日全量对账） | **当前内网 GHES（如 `intra.github.clienta`）最稳妥、不挑 IdP 版本的落地组合** |
| **GHES 内置 LDAP 认证 + LDAP Team Sync** | GHES（直连 AD LDAP） | **支持原生 LDAP Sync**：建 Team 时绑定 AD Group DN，GHES 周期性同步成员 | 取决于 LDAP Sync 周期（用户被移出 LDAP 组后移除 Team 成员） | 能用，但登录走 LDAP 密码而非 SAML MFA，且对用户首次登录前预创建账号支持有限 |
| **GHEC + EMU（Enterprise Managed Users）** | **仅限 GHEC（公有云托管版）** | 账号完全由 IdP 托管，彻底不存在个人账号 | **实时** | GHES 自建版**无此功能**，仅作未来上云参考 |

> 【部署前验证项】在正式实施前，请在你们的 `https://intra.github.clienta` 上核对三项事实：
> 1. GHES 当前版本号及认证模式（SAML SSO 还是 LDAP）→ 决定是否原生支持 SCIM / LDAP Team Sync；
> 2. 若走 SAML SSO：IdP（AD FS / Entra）是否开启了 SCIM Provisioning，还是需要部署轻量同步器（GitHub App 定时同步 AD Group → Team）；
> 3. **注意 2FA 归属**：在 GHES 启用 SAML SSO 或 LDAP 时，多因素认证（MFA）由 **IdP 侧强制执行**（SAML 模式下 GHES 内置 2FA 不会替代 IdP MFA；只有保留了本地应急 admin 账号时，才需对本地账号单独启用强 MFA）。

---

## 3. 核心授权链路：个人 ID → AD Group → GitHub Team → Git Branch

企业用户最核心的诉求是：
> **“个人 ID 必须先加入对应的 AD Group，才能对指定的 Git Branch 执行对应的操作。”**

在 GitHub 机制里，这必须拆成**两段式控制**来理解，缺一不可：

1. **第一段：Org/Repo 准入控制（AD Group → GitHub Team → Repo Role）**
   决定“你的个人 ID 能不能看见这个 Repo、能不能读取或发起写请求”。
2. **第二段：Git 分支操作控制（Branch Ruleset + CODEOWNERS + Environment）**
   决定“进入这个 Repo 之后，**你能对 `feature/*`、`release/*`、`main` 这些具体分支做什么操作**”。

### 3.1 推荐的 5 级 AD Group / Team 分层模型

| 层级 | 角色语义 | AD Group 示例 | GitHub Team Slug | Repo Role | 典型人数 | 分支与高危操作边界 |
|---|---|---|---|---|---|---|
| **T1 观察** | 只读审计 | `gcp.<proj>.viewer@clienta.com` | `gcp-<proj>-viewer` | `read` | 几十~几百 | 仅可克隆/看 PR/看 Ruleset，**不能建分支、不能 push** |
| **T2 开发** | 日常研发 | `gcp.<proj>.dev@clienta.com` | `gcp-<proj>-dev` | `write` | 5~30 | 可创建/push `feature/*`、`fix/*`、开 PR；**严禁直推/合并 `main` 和 `release/*`** |
| **T3 运维** | 架构/运维 | `gcp.<proj>.infradevops@clienta.com` | `gcp-<proj>-infradevops` | `maintain` | 3~8 | 可合并通过门禁的 PR、管理常规仓库标签/话题；**不能直接 push `main`，不能改 Ruleset/删仓** |
| **T4 发布** | 生产审批 | `gcp.<proj>.release@clienta.com` | `gcp-<proj>-release` | `write` + Env Reviewer | 3~5 | 负责在 **GitHub Environment（`production`）** 点击 Approve、作为 `prod` 路径 CODEOWNERS |
| **T5 应急** | 应急特权 | `gcp.<proj>.breakglass@clienta.com` | `gcp-<proj>-breakglass` | `admin`（限时） | ≤ 2 | 仅故障应急时临时入组；允许管理 Ruleset、或按审计工单执行有限 bypass |

> ★ **为什么 `maintain`（T3）不能直接替代 `admin`（T5）？**
> - 在 GitHub 官方权限模型中，`maintain` 角色允许管理仓库基础设置（如默认分支切换、合并策略开关、Issues/Labels），**但无权修改 Branch Protection / Rulesets、无权删除仓库、无权添加/修改仓库 Collaborators 和 Webhook/Secrets**。
> - 把 `T3 infradevops` 设为 `maintain` 而非 `admin`，就能天然实现 **“日常运维人员也不能私自关掉分支门禁或删库跑路”**！
> - 同时建议将 **Repo Settings / Ruleset 的日常配置托管权** 单独收口到平台管理组（或通过 GitOps PR 驱动配置，参见 `16-ruleset-install-runbook.md`）。

### 3.2 分支级精细化授权矩阵（解决“个人 ID 对 Git Branch 的操作管控”）

光给 Team 配 `write` 是危险的——在没有任何 Ruleset 保护时，`write` 权限意味着可以对**所有分支**直接 push 甚至 `git push --force`。
必须通过 **Repository / Organization Ruleset** 将分支操作按 Team 锁死：

| Git 分支模式 | 允许的操作与对应 AD Group（GitHub Team） | 禁止的操作（Ruleset 强制拦截） | 门禁与审批要求 |
|---|---|---|---|
| `feature/*` / `fix/*` / `chore/*` | • **T2 (`dev`) / T3 (`infradevops`)**：创建分支、push commit、删除自己的开发分支、发起 PR | • **T1 (`viewer`)**：完全禁止写入 | 无强制 review；建议启用 **Push Ruleset**（禁止提交大文件、禁止 `.key`/`.pem` 私钥文件） |
| `develop` / `staging`（若采用） | • **T2 (`dev`)**：通过 PR 合入<br/>• **T3 (`infradevops`)**：合并 PR | • **禁止任何人直接 push / force-push / 删除分支** | 至少过 **CR Check（GitHub App）** + 1 名 `T2/T3` 同事 Review |
| `release/*` | • **T3 (`infradevops`) / T4 (`release`)**：通过 PR 合入或切分 | • **T2 (`dev`) 禁止合并**<br/>• **所有人禁止直接 push / force-push / 删除** | 必须过 **CR Check** + `CODEOWNERS`（`T3/T4`）Review |
| `main`（主干 / 生产基线） | • **T2 (`dev`)**：仅可从 `feature/*` 提 PR 到 `main`<br/>• **T3 (`infradevops`) / T4 (`release`)**：在所有门禁变绿后点击 Merge | • **所有人（含 T3/T4）禁止直接 `git push` 到 `main`**<br/>• **禁止 force-push、禁止删除 `main`**<br/>• **禁止跳过状态检查** | ① 必须走 PR（禁止直接推送）<br/>② Required Status Check（`CR Check`）必须通过<br/>③ Required `CODEOWNERS` Review（Team）<br/>④ 线性历史 / 对话全部 Resolve<br/>⑤ 仅 `T5 breakglass` 在紧急工单下可配为条件 `bypass_actor` |

> ★ **一句话记忆**：
> **能不能进仓**看 **AD Group → Team → Repo Role**；
> **进仓后能不能改 `main`、能不能强推、谁来审 PR**，全看 **Ruleset + CODEOWNERS** 怎么引用这些 **Team**！

### 3.3 AD Group → GitHub Team 命名规范（避免同步静默失败）

**问题**：AD 组名常为邮件风格（如 `gcp.proj-a.infradevops@clienta.com`），而 **GitHub Team Slug 仅支持小写字母、数字和单个连字符 `-`**，不允许 `.`、`@`、`_` 或连续 `--`。

| 规则编号 | 规范内容 | 示例 |
|---|---|---|
| **R-N1** | **确定性 Slug 变换**：取 `@` 前部分（或全名标准化），将 `.`、`_`、`@` 统一转为 `-`，压缩连续 `-`，全部小写 | `gcp.proj-a.dev@clienta.com` → `gcp-proj-a-dev` |
| **R-N2** | **按业务域/Project 加前缀**：禁止建 `dev`、`admin` 这类无前缀通用 Team 名 | `gcp-proj-a-dev`、`gcp-proj-b-dev`（隔离清晰） |
| **R-N3** | **扁平 Team 结构，严禁 Team 嵌套** | 所有 Team 的 `Parent team` 设为 `(none)`，防止子 Team 隐式继承父 Team 权限造成撤权漏网 |
| **R-N4** | **Closed 可见性 + 元数据自描述** | `Privacy = Closed`；Team Description 强制写入：`AD: <group> \| Level: <T1-T5> \| Scope: <repos> \| Owner: <team-maintainer>` |
| **R-N5** | **权限取并集原则** | 同一员工属于多个 AD 组时，在 GitHub 上获得对应多个 Team 的**最大并集权限**；禁止把 T1 观察组的人误放进 T3 组 |

### 3.4 空团队陷阱（★ 必须防范的高危漏洞）

> **高危场景**：如果生产审批 Team `gcp-proj-a-release` 因 AD 组被误清空或同步失败导致成员数变为 **0**，
> GitHub Environment 的 Required Reviewers 或部分检查逻辑可能出现 **“无有效审批人可用”或审批流程彻底卡死/异常放行** 的风险。

**必须配置的三道护栏**：
1. **同步脚本保护阈值**：如果脚本检测到某 AD 组本次同步成员将**骤降为 0 或变化超过 50%**，自动**熔断拒绝执行删除**并触发告警（防 LDAP 查询超时返回空列表把全员踢出 Team）；
2. **CI / 巡检断言**：每日检查所有被 Ruleset / Environment 引用的 Team，确保 `members_count >= 1`（`breakglass` 应急组平时可为 0，但不应作为日常生产审批唯一组）；
3. **Maintainer 保底**：每个关键业务组设置至少 2 名 Team Maintainer / 负责人记录在元数据中。

```bash
# 巡检 Org 下所有 Team 成员数量（排查空团队）
gh api /orgs/google-cloud-project/teams --paginate \
  --jq '.[] | "\(.slug)\t\(.members_count)\t\(.privacy)"' | sort
```

---

## 4. 多 Repo 下的账户隔离与权限边界

在企业级 GitHub Org（`google-cloud-project`）中，下面往往同时存在几十个甚至上百个仓库（公共基础库、不同 GCP Project 的应用仓、不同环境的底座 Infra 仓、脚本仓、归档仓）。
**如果只解决“进 Org”，不做多 Repo 隔离，会导致严重的横向越权（Lateral Movement）风险。**

### 4.1 多 Repo 隔离全景图

```mermaid
flowchart LR
    subgraph Org["GitHub Org: google-cloud-project (Base Permission = None)"]
        direction TB
        subgraph Shared["公共与基线域 (Org-Wide Read)"]
            R_DOC["org-docs / runbooks<br/>(全员可读, 仅平台组可写)"]
        end

        subgraph ProjA["隔离域 A: GCP Project A"]
            RA_APP["gcp-proja-apps<br/>(Argo CD Application 清单)"]
            RA_INF["gcp-proja-infra<br/>(Terraform / Config Connector)"]
            APP_A["GitHub App: bot-proja<br/>仅授权 ProjA 仓库"]
            ENV_A["Environment: proja-prod<br/>Secret A + Reviewer: proja-release"]
        end

        subgraph ProjB["隔离域 B: GCP Project B"]
            RB_APP["gcp-projb-apps"]
            RB_INF["gcp-projb-infra"]
            APP_B["GitHub App: bot-projb<br/>仅授权 ProjB 仓库"]
            ENV_B["Environment: projb-prod<br/>Secret B + Reviewer: projb-release"]
        end
    end

    ADA["AD 组: gcp.proja.*"] -->|单向同步| TA["Team: gcp-proja-*"]
    ADB["AD 组: gcp.projb.*"] -->|单向同步| TB["Team: gcp-projb-*"]
    ADALL["AD 组: org.all.viewer"] -->|单向同步| TALL["Team: org-all-viewer"]

    TALL -->|read| R_DOC
    TA -->|write/maintain| RA_APP
    TA -->|maintain| RA_INF
    TB -->|write/maintain| RB_APP
    TB -->|maintain| RB_INF

    TA -. "无法访问 (404)" .-> ProjB
    TB -. "无法访问 (404)" .-> ProjA
    APP_A -. "Token 无权限访问" .-> ProjB
```

### 4.2 四个维度的账户与资源隔离规范

#### 维度一：人类账户的跨仓隔离（默认零权限 + 按域分仓）
1. **Org Base Permission 必须设为 `No permission (none)`**：
   - **绝对不要设为 `read`！** 一旦设为 `read`，Org 里任何一个人（哪怕只是临时看文档的实习生或外包）都能拉取 Org 下全部私有仓库的源码和配置。
   - 若确实有全员需要看的文档仓/规范仓，单独创建一个 `org-all-viewer` Team（映射到全员 AD 组），**只授予公共仓的 `read` 权限**。
2. **按“信任边界与变更主体”分仓，不混仓**：
   - **物理拆分 `apps` 仓与 `infra` 仓**：修改业务 Deployment/Helm 值的研发人员（`T2 dev`）**不应拥有**修改底层 VPC/IAM/GKE 集群（`infra` 仓）的写权限；
   - **不同 GCP Project / 敏感业务线独立建仓与建组**：`gcp-proja-*` 与 `gcp-projb-*` 使用各自前缀的 AD 组，彼此对对方的私密仓库不可见（访问返回 404）；
   - **归档仓物理隔离**：历史项目统一移入只读状态（Archived）并取消所有 Webhook / GitHub App 授权。
3. **内外部账号与个人空间隔离**：
   - 禁止 `Members can create repositories`（防止员工私建不受 Ruleset 保护的影子仓库）；
   - 禁止 `Forking` 私有仓库（防止代码被 Fork 到个人命名空间绕过审计与离职回收）；
   - 禁用 `Outside collaborators`（外部协作者），任何人员必须先录入企业 AD 并进入对应 AD Group。

#### 维度二：机器账户 / Automation 的跨仓隔离（杜绝“万能机器人”）
> ★ **核心原则**：不要让一个 GitHub App 或 Machine User 拥有“All repositories”的权限去同时服务 Project A 和 Project B！

| 机器身份类型 | 隔离策略 | 反例（禁止） |
|---|---|---|
| **GitHub App（Argo CD 拉仓 / CD Driver）** | 安装在 Org 时必须选 **`Only select repositories`**；按项目/安全域拆分为独立 App（如 `argocd-proja` 只选 `gcp-proja-*` 仓，`Contents: read`） | 一个 `global-argocd-app` 勾上 `All repositories` 且给了 `Contents: write` |
| **GitHub App（CR Check 门禁检查）** | 权限严格限制为 `Checks: write` + `Pull requests: read` + `Contents: read`，**绝不给 `Contents: write` 且绝不放进任何 Ruleset 的 `bypass_actors`** | 给 CR Check App 赋予绕过门禁或直接写代码权限 |
| **Machine User（仅极少数不支持 App 的旧工具）** | 每个隔离域建立独立的 AD 服务账号（如 `svc.proja.sync@clienta.com`），只加入对应项目的专属 Team，绝不跨项目复用 Token | 拿一个运维人员的个人账号/PAT 配到 10 个项目的 Jenkins/脚本里 |

#### 维度三：Secrets 与 Environment 的隔离
1. **禁止 Org Secrets 使用 `All repositories` 可见性**：
   - 跨仓共享的少数凭据，必须使用 `Selected repositories` + 专用 `secret-access` Team；
   - 业务/环境部署凭据一律下沉到 **Repository Secret** 或 **Environment Secret**（例如 `production` Environment 仅允许 `main` 分支部署且需 `T4 release` Team 审批）。
2. **多仓之间的 CODEOWNERS 独立性**：
   - `.github/CODEOWNERS` **作用于单仓内部路径**，多仓架构下每个 Repo 维护各自的 `.github/CODEOWNERS`，指向该 Repo 所属域的 Team（而非跨仓写死其它仓的路径）：
   ```text
   # 示例：gcp-proja-infra 仓库根目录下的 .github/CODEOWNERS
   *                  @google-cloud-project/gcp-proja-infradevops
   /clusters/prod/**  @google-cloud-project/gcp-proja-release
   /iam/**            @google-cloud-project/gcp-proja-release @google-cloud-project/platform-secops
   ```

#### 维度四：与 Argo CD 控制面的端到端隔离对齐
GitHub 侧的多 Repo 隔离必须和 Argo CD 侧的 **`AppProject` 隔离** 一一对齐（参见 [`04-appproject-rbac.md`](./argocd-topics/04-appproject-rbac.md) 与 [`24-gke-fleet-and-gcp-project-governance.md`](./argocd-topics/gh-enterprise/24-gke-fleet-and-gcp-project-governance.md)）：
- GitHub 侧：`gcp-proja-apps` Repo 只允许 `gcp.proja.*` AD 组修改；
- Argo CD 侧：`AppProject: proja` 的 `sourceRepos` **仅允许绑定 `gcp-proja-apps`**，`destinations` **仅允许下发到 Project A 的目标集群与 Namespace**。
- **效果**：即使 Project B 的仓库配置被恶意篡改，Argo CD 也会因 `AppProject` 边界而拒绝同步到 Project A 的集群——形成 **GitHub + Argo CD 双重隔离闭环**。

### 4.3 多 Repo 隔离架构元数据样例（`org-access-map.yaml`）

建议在平台管理仓（例如 `platform-gitops-governance`）中维护一份机器可读的声明式映射清单：

```yaml
# org-access-map.yaml —— AD Group ⇄ GitHub Team ⇄ Multi-Repo 隔离唯一权威配置
version: 2
org: google-cloud-project
org_settings:
  base_permission: none            # ★ 铁律：必须为 none，确保多仓默认隔离
  members_can_create_repos: false
  members_can_fork_private: false

# 全局只读公共组（仅访问公共文档/规范仓）
shared_groups:
  - ad_group: org.all.viewer@clienta.com
    team_slug: org-all-viewer
    repo_role: read
    repos:
      - org-docs
      - org-runbooks

# 按隔离域（Project / 业务线）声明独立映射
domains:
  - domain: proja
    repos:
      - name: gcp-proja-apps
        visibility: internal_or_private   # 私有仓，非授权 Team 访问直接 404
        default_branch: main
        github_apps:
          - name: argocd-proja-reader
            permissions: { contents: read }
        environments:
          - name: production
            branch_policy: ["main"]
            required_reviewer_teams: ["gcp-proja-release"]
      - name: gcp-proja-infra
        visibility: private
        default_branch: main
        github_apps:
          - name: cr-check-gate
            permissions: { checks: write, pull_requests: read, contents: read }
    teams:
      - ad_group: gcp.proja.viewer@clienta.com
        team_slug: gcp-proja-viewer
        level: T1
        repo_role: read
        repos: ["gcp-proja-apps", "gcp-proja-infra"]

      - ad_group: gcp.proja.dev@clienta.com
        team_slug: gcp-proja-dev
        level: T2
        repo_role: write
        repos: ["gcp-proja-apps"]          # ★ T2 开发仅写 apps，不能写 infra！

      - ad_group: gcp.proja.infradevops@clienta.com
        team_slug: gcp-proja-infradevops
        level: T3
        repo_role: maintain
        repos: ["gcp-proja-apps", "gcp-proja-infra"]

      - ad_group: gcp.proja.release@clienta.com
        team_slug: gcp-proja-release
        level: T4
        repo_role: write
        repos: ["gcp-proja-apps", "gcp-proja-infra"]
        env_reviewer_for: ["production"]

      - ad_group: gcp.proja.breakglass@clienta.com
        team_slug: gcp-proja-breakglass
        level: T5
        repo_role: admin
        repos: ["gcp-proja-apps", "gcp-proja-infra"]
        max_members: 2
        expires_with_ad_group: true
```

---

## 5. 权限矩阵与双人原则

### 5.1 全角色能力矩阵（结合 Ruleset 保护后）

| 操作能力 | T1 viewer (`read`) | T2 dev (`write`) | T3 infradevops (`maintain`) | T4 release (`write`+审批) | T5 breakglass (`admin`) | GitHub App (按域) |
|---|---|---|---|---|---|---|
| 查看所属域 Repo 代码 / PR | ✅ | ✅ | ✅ | ✅ | ✅ | 按安装仓 |
| 查看**其他隔离域**私有 Repo | ❌ (404) | ❌ (404) | ❌ (404) | ❌ (404) | 仅授权域 / Org Owner | ❌ |
| 创建 / push `feature/*` 分支 | ❌ | ✅ | ✅ | ✅ | ✅ | ❌ |
| 发起 Pull Request 到 `main` | ❌ | ✅ | ✅ | ✅ | ✅ | ❌ |
| **直接 `git push` 到 `main` / `release/*`** | ❌ | ❌ | ❌（受 Ruleset 拦截） | ❌（受 Ruleset 拦截） | ❌（仅应急工单旁路） | ❌ |
| 合并已过门禁（CR Check + Review）的 PR | ❌ | 按分支（`dev` 可/`main` 限 T3+） | ✅ | ✅ | ✅ | ❌ |
| 修改 Repo 基础常规设置（默认分支/标签） | ❌ | ❌ | ✅ (`maintain` 范围) | ❌ | ✅ | ❌ |
| 修改 Ruleset / 删库 / 加 Collaborator | ❌ | ❌ | ❌ | ❌ | ✅（须留审计记录） | ❌ |
| 审批生产部署（Environment Reviewer） | ❌ | ❌ | ❌ | ✅ | ✅（应急） | ❌ |
| 写入 Commit Status / CR Check | ❌ | ❌ | ❌ | ❌ | ❌ | ✅ (`Checks: write`) |

> ★ **与本仓库既有文档的对齐**：
> - `Argo CD` 拉仓凭据见 [`07-repository-githubapp.md`](./argocd-topics/07-repository-githubapp.md)（按域隔离 App Installation）；
> - `CR Check` 写入 check run 与 Ruleset 配置见 [`14-rulesets-and-gitapp-gate.md`](./argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) 与 [`16-ruleset-install-runbook.md`](./argocd-topics/git-apps/16-ruleset-install-runbook.md)；
> - `Environment` 审批人 Team 对接见 [`25-github-environments-and-deployment-protection.md`](./argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection.md)。

### 5.2 双人原则（Two-Person Rule）

| 敏感操作 | 控制要求 |
|---|---|
| 将员工加入 T3 / T4 / T5 对应 AD Group | 必须经业务/项目 Owner + 平台安全复核人**双人审批** |
| 修改 Org/Repo Ruleset 或 Environment 审批组 | 仅限 Org Owner 或配置管理自动化（改规则配置文件本身走 PR + 双人 Review） |
| 变更 Org 全局设置 / 提升 Org Owner | 仅 Org Owner 执行，Org Owner 总数控制在 **2~3 人**（含至少 1 位非日常业务开发者） |
| 删除或改变私有 Repo 可见性 | 仅 Org Owner + 事后 SIEM 审计告警 |

---

## 6. 机器身份（Automation）隔离与选型

> ★ **选型优先级**：**按域隔离的 GitHub App > 按域隔离的 Machine User（受 AD 组管控） > 个人 PAT（生产禁用）**

### 6.1 三种自动化身份对比

| 评估维度 | GitHub App（推荐） | 独立 Machine User | 个人 PAT |
|---|---|---|---|
| 是否与具体员工绑定 | ❌ 独立（App Installation） | ✅ 本质是受控虚拟用户 | ✅ 绑定员工个人 ID |
| 员工离职后是否中断业务 | ✅ 不受影响 | ⚠️ 若归属人员管理需转交 | ❌ **立即瘫痪** |
| **多 Repo 隔离粒度** | ✅ **可精确勾选 `Selected repositories` + 细粒度 API 权限** | ⚠️ 依赖其加入的 Team，容易越权 | ❌ **继承该员工在 Org 内的全部权限** |
| 审计日志识别度 | ✅ 明确显示 `app-name[bot]` | ⚠️ 看起来像普通用户操作 | ❌ 混在个人操作中无法区分人还是脚本 |
| 推荐用法 | **Argo CD 拉仓 / CR Check / CD Driver / 治理同步脚本** | 仅用于不支持 App 的旧协议工具（须单独 AD 账号隔离） | **禁止用于任何共享/生产 CI** |

### 6.2 各组件最小权限与隔离建议

| 组件 | 推荐身份 | 最小权限集 | 隔离范围 |
|---|---|---|---|
| **Argo CD（多域拉仓）** | 每个隔离域独立 GitHub App | `Contents: read`, `Metadata: read` | `Only select repositories`（仅选对应域 `*-apps` / `*-infra`） |
| **CR Check（门禁校验）** | `cr-check-gate` GitHub App | `Checks: write`, `Pull requests: read`, `Contents: read` | 装在受控业务仓；**禁止给 `Contents: write`，禁止进 `bypass_actors`** |
| **CD Driver（触发同步）** | `cd-driver` GitHub App | `Deployments: read/write`, `Contents: read` | 按环境拆分或严格校验 `environment` 与 `AppProject` 归属 |
| **AD↔Team 同步器** | Org 治理专用 GitHub App | Org `Members: write`（仅同步机器人持有） | 独立部署在安全平台侧，私钥托管于 KMS/Vault |

---

## 7. Markdown 流程图与可复制模板库

本节提供**端到端可视化流程图**与 **4 套可直接复制落地的 Markdown 模板**，帮助团队成员直观理解“个人 ID 进 AD 组 → 获批进仓 → 按 Ruleset 改分支”的全过程。

### 7.1 流程图：新成员申请权限到安全修改分支（时序图）

```mermaid
sequenceDiagram
    autonumber
    actor Dev as 员工个人 ID (alice)
    participant Ticket as 工单/模板审批
    participant AD as 企业 AD Group
    participant Sync as IdP/AD 同步器
    participant GH as GitHub Org / Team
    participant Rule as Branch Ruleset + CR Check
    participant Env as GitHub Environment

    Dev->>Ticket: 1. 填写《分支权限申请模板》(选域 + 层级 T2/T3)
    Ticket->>AD: 2. 审批通过，将 alice 加入 gcp.proja.dev@clienta.com
    AD->>Sync: 3. 触发/定时拉取 AD 组成员差异
    Sync->>GH: 4. 单向更新 Team: gcp-proja-dev (赋予 gcp-proja-apps write)
    Note over Dev,GH: 此时 alice 可见 gcp-proja-apps，但对 projb 仍为 404（隔离生效）

    Dev->>GH: 5. git checkout -b feature/add-svc & git push
    Dev->>GH: 6. 尝试直接 git push origin main
    GH-->>Dev: ❌ 被 Ruleset 拦截 (禁止直推 main)

    Dev->>GH: 7. 发起 Pull Request (feature/add-svc -> main)
    GH->>Rule: 8. 触发 CR Check App + 匹配 CODEOWNERS (Team)
    Rule-->>GH: 9. Check 绿灯 + 同事/T3 Team Review 批准
    GH->>GH: 10. 满足全部规则，PR 合并进 main

    GH->>Env: 11. 若涉及生产发布，挂起等待 production Environment
    Env->>AD: 12. 校验审批人属于 gcp-proja-release Team
    Env-->>GH: 13. T4 审批人 Approve → 触发 Argo CD / CD Driver 部署
```

### 7.2 模板 1：个人 ID 加入 AD Group / Git 分支权限申请模板（Markdown 工单模板）

可直接保存为平台工单模板或 GitHub Issue Template（`.github/ISSUE_TEMPLATE/access-request.md`）：

````markdown
## GitHub Org 分支与仓库权限申请单

> **原则提示**：GitHub Org 默认零权限（`none`），所有权限必须先加入对应 **AD Group**，并按项目域隔离申请。**不接受对个人账号直接授权。**

### 1. 申请人与目标域信息
- **申请人企业 ID / 邮箱**：`<username>@clienta.com`
- **GitHub 登录名（SAML 首次登录后可见）**：`<github-login>`
- **所属部门 / 业务项目（Domain / GCP Project）**：`<例如：proja>`
- **申请访问的仓库列表**：
  - [ ] `google-cloud-project/gcp-<proj>-apps`
  - [ ] `google-cloud-project/gcp-<proj>-infra`（⚠️ 高危仓库，需说明原因）
  - [ ] 其他：`<repo-name>`

### 2. 申请加入的 AD Group 与对应分支能力（单选或按需勾选）
- [ ] **T1 只读观察**：`gcp.<proj>.viewer@clienta.com` → 对应 Team `gcp-<proj>-viewer`（仅看代码/PR，不可改分支）
- [ ] **T2 日常开发**：`gcp.<proj>.dev@clienta.com` → 对应 Team `gcp-<proj>-dev`（可写 `feature/*`、提 PR；**不可直推/合并 `main`**）
- [ ] **T3 运维治理**：`gcp.<proj>.infradevops@clienta.com` → 对应 Team `gcp-<proj>-infradevops`（可合并通过门禁的 PR、管分支；不可改 Ruleset）
- [ ] **T4 生产审批**：`gcp.<proj>.release@clienta.com` → 对应 Team `gcp-<proj>-release`（拥有 `production` Environment Approve 权限）

### 3. 申请理由与有效期
- **业务背景 / 关联需求单**：`<Jira / CR 单号>`
- **权限期限**：
  - [ ] 长期（随在职/本岗位生命周期，转岗需清理）
  - [ ] 临时（到期自动移出 AD Group，截止日期：`YYYY-MM-DD`）

### 4. 审批确认（须满足双人/最小权限原则）
- **项目/仓库 Owner 确认**：`@<owner>`（确认申请人确实属于本隔离域，无跨项目越权）
- **AD 组管理员 / 安全复核（T3/T4 必填）**：`@<reviewer>`
````

---

### 7.3 模板 2：Org 下新建 Repo 权限与账户隔离初始化模板（Checklist 模板）

每次在 `google-cloud-project` 下新建一个 Repo 时，由平台管理员在建仓 PR / 工单中强制勾选以下模板：

````markdown
## 新建仓库（Repo Onboarding）权限与隔离检查清单

- **仓库名称**：`google-cloud-project/gcp-<proj>-<layer>`（例如 `gcp-proja-apps`）
- **所属隔离域（Domain / GCP Project）**：`<proj>`
- **仓库可见性**：`Private`（禁止使用 `Public`；非跨组公共资产禁止全员可读）
- **默认分支**：`main`

### 一、人类账户隔离配置（L2 / L3）
- [ ] 确认 Org `Base Permission` 为 `No permission (none)`（不依赖默认权限）。
- [ ] **未添加任何个人 Collaborator**，全部通过以下独立 Team 授权：
  - `gcp-<proj>-viewer` → `Read`
  - `gcp-<proj>-dev` → `Write`（仅限业务 `apps` 仓；`infra` 仓谨慎授予）
  - `gcp-<proj>-infradevops` → `Maintain`（非 `Admin`，防止私自改门禁）
  - `gcp-<proj>-release` → `Write` + 绑定为 `production` Environment Reviewer
- [ ] 仓库 Settings 已关闭 `Allow forking`（禁止 Fork 到个人空间）。

### 二、分支操作保护配置（L4 Ruleset & CODEOWNERS）
- [ ] 已添加 `.github/CODEOWNERS`，且所有 owner 均为 `@google-cloud-project/<team-slug>`，**无个人 ID**。
- [ ] 已绑定 Org/Repo **Branch Ruleset（保护 `main` 与 `release/*`）**：
  - [ ] 禁止直接推送（Require a pull request before merging）
  - [ ] 禁止 Force Push 与 Delete Branch
  - [ ] 开启 Required Status Checks（例如 `cr-check`）
  - [ ] 开启 Require review from Code Owners + 禁用审批人自批
  - [ ] `bypass_actors` **不包含** `CR Check` App，也不包含普通 `T2/T3` 人员
- [ ] 已启用 **Push Ruleset**（拦截 `.pem`/`.key`/超大二进制误提交）。

### 三、机器账户与 Secrets 隔离配置
- [ ] **GitHub App 安装范围**：仅勾选当前域的仓库（`Only select repositories`），绝不给全局读写 App。
  - 拉仓只读 App（如 Argo CD）：`argocd-<proj>-reader`（`Contents: read`）
  - 检查门禁 App：`cr-check-gate`（`Checks: write`, `PR: read`, `Contents: read`）
- [ ] **Secrets 隔离**：不使用 Org 级 `All repositories` Secret；生产凭据放入仓库级 `Environment: production`（限制仅 `main` 分支可用）。
- [ ] **Argo CD 联动核对**：若由 Argo CD 纳管，已在对应 `AppProject` 的 `sourceRepos` 精确登记本仓库 URL。
````

---

### 7.4 模板 3：Branch Ruleset 策略参考模板（JSON/YAML 逻辑骨架）

与 [`14-rulesets-and-gitapp-gate.md`](./argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) 对齐，下面是一个标准仓库在启用“必须经 AD Group 同步 Team + 走 PR 才可改 `main`”时的 Ruleset 核心结构模板（可用于 API / Terraform / GitOps 下发）：

```json
{
  "name": "protect-main-branch-by-team",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": {
      "include": ["refs/heads/main", "refs/heads/release/*"],
      "exclude": []
    }
  },
  "bypass_actors": [
    {
      "actor_id": 12345,
      "actor_type": "Team",
      "bypass_mode": "pull_request"
    }
  ],
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    {
      "type": "pull_request",
      "parameters": {
        "required_approving_review_count": 1,
        "dismiss_stale_reviews_on_push": true,
        "require_code_owner_review": true,
        "require_last_push_approval": true,
        "allowed_merge_methods": ["squash", "merge"]
      }
    },
    {
      "type": "required_status_checks",
      "parameters": {
        "strict_required_status_checks_policy": true,
        "required_status_checks": [
          { "context": "cr-check" }
        ]
      }
    }
  ]
}
```

> **字段速读**：
> - `deletion` + `non_fast_forward` + `pull_request`：把所有人的直接 `git push`、`git push --force`、删分支全部封死，**即使你是 AD `T3 infradevops` 成员，也必须提 PR 过审才能更新 `main`**；
> - `require_code_owner_review: true`：强制按 `.github/CODEOWNERS` 里写的 **Team** 审批；
> - `bypass_actors`：这里的 `actor_id: 12345` 只允许填 **`T5 breakglass` Team ID**（或特定发布自动化所需最小豁免），**严禁把 `CR Check` App 或日常 `T2 dev` 放进去**。

---

### 7.5 模板 4：Break-glass（应急提权）申请与事后复盘模板

````markdown
## Break-glass 应急临时提权工单（最长有效期 4 小时）

- **故障工单 / Incident ID**：`INC-YYYYMMDD-XXX`
- **受影响仓库与分支**：`google-cloud-project/gcp-<proj>-<repo>` (`main`)
- **申请提权人个人 ID**：`<username>@clienta.com`
- **应急目标组**：`gcp.<proj>.breakglass@clienta.com`（对应 Team `gcp-<proj>-breakglass`）
- **需要绕过的具体限制**：
  - [ ] 紧急合并未走常规等待窗的修复 PR
  - [ ] 临时修复损坏的 Ruleset / Environment 阻塞
- **预计开始时间**：`YYYY-MM-DD HH:MM` ｜ **强制回收时间**：`YYYY-MM-DD HH:MM`（≤ 4h）

### 审批与执行闭环
1. [ ] **双人批准**：值班平台 Owner `@<owner1>` + 安全/Backup 复核 `@<owner2>` 同意。
2. [ ] **授权执行**：将申请人临时加入 AD Group `gcp.<proj>.breakglass@clienta.com`，触发即时同步。
3. [ ] **到期回收**：故障恢复后 **立即移出 AD 组**，运行 `gh api /orgs/google-cloud-project/teams/gcp-<proj>-breakglass/members` 确认成员归零。
4. [ ] **事后审计（24 小时内补齐）**：导出对应时间段 Org `audit-log` 及绕过合并的 Commit SHA，附在工单评论区归档。
````

---

## 8. 安全基线清单（18 条，可勾选）

### 8.1 认证与登录（L0 / L1）

- [ ] **1.** 启用企业 SSO（SAML / LDAP），**IdP 侧强制开启 MFA**
- [ ] **2.** 关闭 GitHub 自助注册与普通员工密码登录路径
- [ ] **3.** 若使用 SAML SSO，同步配置会话有效期（如 8h），并与 IdP 会话超时对齐
- [ ] **4.** 对确实必须保留的本地 Fallback Admin 账号强制启用强 2FA 并离线托管凭据
- [ ] **5.** 开启 **IP Allow List**（GHES 内网或企业 VPN 网段限制，防凭据外泄后公网登录）
- [ ] **6.** 禁止用户自助加入任何 Org（关闭公开加入通道）

### 8.2 组织与多仓隔离（L2 / L3 / L4）

- [ ] **7.** Org **Default repository permission (Base permission) 设为 `No permission (none)`**（★ 多仓隔离基石）
- [ ] **8.** 关闭成员自助建仓（`Members can create repositories = false`）与 Public 建仓
- [ ] **9.** 禁止私有仓库 Fork（`Members can fork private repositories = false`）
- [ ] **10.** 禁用或严格审批 `Outside collaborators`（外部人员统一纳入外部 AD 域管理）
- [ ] **11.** 所有 Team 保持扁平（无 Parent Team）、`Privacy = Closed`、名称与 AD 组有确定性映射
- [ ] **12.** 所有仓库 `main` 与 `release/*` 分支启用 **Ruleset**（禁止直推/强推，必须 PR + Check + Team Review）
- [ ] **13.** 所有仓库配置 **`.github/CODEOWNERS`（仅引用 Team，不引用个人）**
- [ ] **14.** 生产部署启用 **GitHub Environment + Team Required Reviewers + Deployment Branch Policy**
- [ ] **15.** 开启 **Audit Log** 并实时转发至企业 SIEM；开启 Push Ruleset / Secret Scanning（若实例版本支持）

### 8.3 机器凭据与对账

- [ ] **16.** 禁用个人 PAT 用于 CI/CD 与 GitOps；统一改用 **按隔离域选定仓库安装的 GitHub App**
- [ ] **17.** Org Secrets 禁止勾选 `All repositories`，敏感凭据下沉至 `Environment` 或 `Selected repositories`
- [ ] **18.** 上线自动对账任务（AD Group vs GitHub Team 成员差异 = 0，空 Team 告警，Repo 个人直授 = 0）

---

## 9. 生命周期：入职 / 转岗 / 离职与例外流程

### 9.1 人员生命周期动作表

| 阶段 | AD 侧操作 | GitHub 侧自动变化 | SLA 与注意事项 |
|---|---|---|---|
| **入职** | 审批后加入对应业务域 AD Group（如 `gcp.proja.dev@clienta.com`） | 同步器 / SCIM 自动拉入 Org 并加入对应 Team | 分钟~小时级；确保只加入最小必须的域组 |
| **转岗** | 移出原项目组 `proja.*`，加入新项目组 `projb.*` | 同步后自动移出 `gcp-proja-*` Team，进入 `gcp-projb-*` Team | **禁止只加不删！** 推荐设置 ≤ 24h 过渡期，到期务必清理旧 AD 组 |
| **离职** | HR 触发 AD 账号禁用 + 清空所有 AD Group 成员资格 | SSO 登录立即失效；同步器将其移出所有 GitHub Team；**个人直授权限为 0** 故瞬间彻底失权 | **高危防线**：必须同时吊销该用户名下遗留的 PAT 与 SSH Key（GHES Admin/API 可巡检） |

### 9.2 离职回收最容易漏掉的 3 个死角

| 死角 | 为什么会漏 | 必须加的防线 |
|---|---|---|
| **历史遗留个人 Collaborator** | 曾经在 Repo 设置里手工加过某个个人账号，不经过 Team | 每日跑脚本扫描全部 Repo `/collaborators?affiliation=direct`，发现个人直授立即告警并清理 |
| **个人创建的 PAT / SSH Key** | 只移出了 Team 没删掉用户或没停用 SAML，如果某仓 Base Permission 没关就还能拉代码 | ① Base Permission=`none`；② 离职时调用 Enterprise API 吊销/挂起用户账号（Suspend User） |
| **共享的“机器个人号”** | 某员工离职，但他个人账号下的 PAT 正被某个脚本使用 | 彻底禁用个人 PAT 跑自动化，全部迁移至 GitHub App |

---

## 10. 落地顺序（M0–M6，防锁死）

> ⚠️ **实施铁则**：**先打通单向同步与可读基线，再把 Base Permission 收紧到 `none` 和关掉旧入口**。
> 切忌上来就直接把 Base Permission 改为 `none` 或一刀切关闭旧登录方式，否则会引发大面积 404 中断开发。

| 阶段 | 目标 | 核心动作 | 验收标准 |
|---|---|---|---|
| **M0 现状盘点** | 摸清家底 | 导出全部 Org 成员、Team、Repo 个人直授清单（Direct Collaborators）、现有 PAT/App/Secrets | 产出《现状权限台账》与待清理个人权限列表 |
| **M1 建组与公共只读** | 建立映射骨架 | 按项目域创建 T1–T5 AD Group 与扁平 GitHub Team；上线 `org-access-map.yaml` | 全部业务人员拥有对应域只读/开发 AD 组 |
| **M2 上线单向同步与防空熔断** | 跑通 AD→Team | 开启 SCIM 或部署 AD→Team 同步器（带骤降熔断保护）；验证加减 AD 组可自动反映到 Team | `gh api /user/teams` 与 AD 组误差为 0 |
| **M3 剥离个人授权与收紧 Base Permission** | **多仓隔离落地** | 将所有 Repo 的个人直授权限替换为 Team 授权；把 Org `Base Permission` 切换为 `none`；禁止私仓 Fork | `direct collaborators` 检查输出为空；Project A 成员访问 Project B 私有仓返回 404 |
| **M4 分支 Ruleset 与 App 隔离** | **分支门禁落地** | 启用保护 `main`/`release/*` 的 Ruleset + CODEOWNERS；按域拆分 GitHub App Installation（`Selected repositories`） | 任何人直推 `main` 被拒，必须走 PR + CR Check + Team Review |
| **M5 认证收口与机器身份清理** | 封堵旁路 | 确认 SAML SSO + IdP MFA 稳定后关闭自助注册/密码登录；下线自动化场景的个人 PAT | 所有自动化流量均由 App 身份产生 |
| **M6 持续对账与季度演练** | 长效治理 | 每日对账 AD vs Team、空 Team 巡检、每季度演练 1 次 Break-glass 提权与自动回收 | 周报差异 = 0，审计日志全量接入 SIEM |

### 10.1 M0 / M3 检查脚本：扫描是否存在违规的“个人直接授权（Direct Collaborators）”

```bash
#!/usr/bin/env bash
set -euo pipefail
ORG="google-cloud-project"

echo "Checking for direct (non-team) user collaborators in org: $ORG ..."
for repo in $(gh repo list "$ORG" --limit 200 --json name --jq '.[].name'); do
  # affiliation=direct 只列出绕过 Team 直接授给个人的仓库权限（理想结果应为空）
  direct=$(gh api "repos/$ORG/$repo/collaborators?affiliation=direct" --paginate \
    --jq '.[] | "\(.login)\trole=\(.role_name)"' 2>/dev/null || true)
  if [[ -n "$direct" ]]; then
    echo "⚠️  $repo has direct collaborators:"
    echo "$direct" | sed 's/^/    /'
  fi
done
```

### 10.2 M2 / M6 对账脚本：AD Group vs GitHub Team 成员一致性比对（示例）

```bash
#!/usr/bin/env bash
set -euo pipefail

ORG="google-cloud-project"
AD_GROUP_CN="gcp.proja.infradevops@clienta.com"
GH_TEAM_SLUG="gcp-proja-infradevops"
LDAP_URI="ldaps://ad.clienta.com"
BASE_DN="DC=corp,DC=clienta,DC=com"

# 1. 查询 AD 组成员（示例：具体 sAMAccountName / mail 映射字段按企业 AD 实际属性调整）
ldapsearch -x -H "$LDAP_URI" -D "svc-gitsync@clienta.com" -W \
  -b "$BASE_DN" "(&(objectClass=user)(memberOf=CN=$AD_GROUP_CN,OU=Groups,$BASE_DN))" sAMAccountName \
  | awk '/^sAMAccountName:/{print tolower($2)}' | sort -u > /tmp/ad_members.txt

# 2. 查询 GitHub Team 成员
gh api "orgs/$ORG/teams/$GH_TEAM_SLUG/members" --paginate \
  --jq '.[].login' | tr '[:upper:]' '[:lower:]' | sort -u > /tmp/gh_members.txt

# 3. 差异比对（实际生产脚本应带阈值熔断：若 ad_members 为空则报警并中止同步）
if diff -u /tmp/ad_members.txt /tmp/gh_members.txt; then
  echo "✅ $AD_GROUP_CN 与 $GH_TEAM_SLUG 成员完全一致"
else
  echo "⚠️ 发现成员差异（- 表示仅在 AD，+ 表示仅在 GitHub），请核查同步任务"
fi
```

> 【部署前验证项】上述 `ldapsearch` 过滤条件及返回属性（`sAMAccountName` vs `mail` vs `userPrincipalName`）必须与你们 **SAML NameID / GitHub Username 的映射规则** 保持完全一致；请先在只读测试环境核实企业 AD 的真实 Base DN 与组结构。

---

## 11. 排障手册

### 11.1 命令速查（定位 L0–L4 权限问题）

```bash
# 1. 我是谁？我能看到哪些 Org？（判断 L1 / L2）
gh api /user --jq '.login'
gh api /user/orgs --jq '.[].login'

# 2. 我被同步进了哪些 Team？（核对 AD Group -> Team 映射）
gh api /user/teams --paginate --jq '.[] | "\(.organization.login)/\(.slug)"'

# 3. 检查某 Team 到底被授权了哪些 Repo（排查多仓隔离是否误配）
gh api /orgs/google-cloud-project/teams/gcp-proja-dev/repos --paginate \
  --jq '.[] | "\(.name)\trole=\(.role_name)"'

# 4. 检查我对某个具体 Repo 的最终生效权限（所有 Team 并集后的结果）
gh api repos/google-cloud-project/gcp-proja-apps --jq '.permissions'

# 5. 检查 Org 全局安全基线配置（需要 Org Owner）
gh api /orgs/google-cloud-project \
  --jq '{default_repo_permission: .default_repository_permission, members_can_create_repos: .members_can_create_repositories, members_can_fork_private_repositories: .members_can_fork_private_repositories}'

# 6. 检查目标仓库生效的 Rulesets（分支级保护到底怎么生效的）
gh api repos/google-cloud-project/gcp-proja-apps/rulesets --paginate --jq '.[] | "\(.id)\t\(.name)\t\(.enforcement)"'
gh api repos/google-cloud-project/gcp-proja-apps/rulesets/<ruleset_id>

# 7. 检查目标仓库的 GitHub App Installation（机器身份是否隔离到位）
gh api /orgs/google-cloud-project/installations --jq '.installations[] | "\(.app_slug)\tselection=\(.repository_selection)"'
```

### 11.2 常见故障速查表

| 现象 | 根因 | 处理方式 |
|---|---|---|
| 加了 AD 组后打开 Org 仍然 **404** | AD→Team 同步未触发 / 组名拼写不符合 Slug 映射规则 / 同步器未覆盖该组 | 检查同步器日志与 `org-access-map.yaml`；核对 `gh api /user/orgs` |
| 能进 Org，但打开某项目 Repo **404** | Base Permission 为 `none`，且你的 AD 组没有被授予该 Repo 的权限 | 确认是否跨了隔离域；按模板 1 申请加入目标域的 AD 组 |
| 报错 `GH006: Protected branch update failed` | 尝试直接向受 Ruleset 保护的 `main`/`release/*` 推送 | 切回 `feature/*` 分支推送并提 PR，过 Check 与 Team Review 后合并 |
| 提示无权点击合并，但 Check 已绿 | 缺少 `CODEOWNERS` 指定 Team 的有效 Review，或 T2 `dev` 无权合并目标分支 | 核对 `.github/CODEOWNERS` 中引用的 Team 是否有非空成员 |
| Production Environment 没人能点 Approve | 引用的 `release` Team 成员数为 0（空团队陷阱）或审批人尝试自批 | 用 `gh api .../teams/<slug>/members` 检查成员数并补齐双人 |
| 员工离职后仍能在 GitHub 上看到操作记录 | 只移除了部分组，未 Suspend 账号且遗留了 Direct Collaborator | 跑 10.1 脚本清理直授权限，在 GHES 侧挂起该离职账号并吊销其 PAT/SSH Key |

---

## 12. 反模式清单与待拍板清单

### 12.1 反模式清单（8 条严格禁止）

| # | ❌ 反模式 | 导致的风险 | ✅ 正确做法 |
|---|---|---|---|
| 1 | Org `Base permission` 设为 `read` | 全 Org 所有项目源码与配置互相裸奔，无隔离可言 | 设为 **`none`**，公共仓单独建 `org-all-viewer` |
| 2 | 直接给个人账号授予 Repo `admin` / `write` | 离职不自动回收，绕开 AD 审计 | **100% 通过 AD 组 → GitHub Team 授权** |
| 3 | 只给 Team 配 `write`，不配 `main` Ruleset | 任何研发都能直接 `push` / `--force` 覆盖主干 | 必须配合 **Branch Ruleset + CODEOWNERS** 锁死分支操作 |
| 4 | 一个 `global-bot` GitHub App 勾上 `All repositories` | 某仓库凭据或配置漏洞直接波及全 Org 所有项目 | 按业务域拆分 App，且选 **`Only select repositories`** |
| 5 | `T3` 日常运维组直接给 Repo `admin` | 运维人员可直接删掉 Ruleset、修改 Webhook 或清空仓库 | 日常运维最高给 **`maintain`**，`admin` 收归平台/Break-glass |
| 6 | 把 `CR Check` App 放进 `bypass_actors` | 门禁校验者自身成了旁路，Ruleset 形同虚设 | 检查者绝不进 `bypass_actors` |
| 7 | 使用嵌套 Team（Parent/Child Team） | 权限沿层级隐式继承，撤掉父组子组仍残留 | **扁平 Team**，显式声明在 `org-access-map.yaml` |
| 8 | 个人 PAT 写入 CI/CD 或 Argo CD | 人员离职即故障，权限范围远超任务所需 | **GitHub App Installation Token** |

### 12.2 待拍板清单

| # | 待决策事项 | 推荐结论 | 拍板方 |
|---|---|---|---|
| Q1 | GHES 版本及当前 IdP（AD FS / Entra）是否原生支持 **SCIM 同步**？ | 支持则用 SAML+SCIM；不支持则用 **SAML + 轻量 AD→Team 同步器（带熔断）** | 平台方 + IdP 团队 |
| Q2 | Org `Base permission` 切换为 **`none`** 的切换窗口与通知节奏？ | 先按 M1–M2 建齐域组，再在 M3 统一切换为 `none` | 平台方 + 各域 TL |
| Q3 | 每个项目域是否统一拆分为 **`apps`（业务清单）** 与 **`infra`（底座/IAM）** 双仓以上结构？ | 是，实现 `T2 dev` 与 `T3 infradevops` 物理权限隔离 | 架构组 |
| Q4 | `infradevops` 是否统一下调为 **`maintain`**，将改 Ruleset 收归平台 GitOps 或 `repoadmin`？ | 是（强烈推荐，防止业务侧误关门禁） | 安全团队 + 平台方 |
| Q5 | Org Owner 最终名单与人数？ | **2~3 人**，必须包含至少 1 位非日常业务开发人员 | 管理层 + 安全团队 |
| Q6 | 各项目域的 GitHub App（Argo CD / CD Driver）是否按域拆分安装？ | 是，按 Project/安全域独立 App + `Selected repositories` | 平台方 |
| Q7 | 离职权限回收 SLA 要求？ | AD 禁用即时断 SSO，Team 同步与账号挂起 **≤ 4 小时** | HR + 安全团队 |
| Q8 | `org-access-map.yaml` 与 Ruleset 配置是否纳入 GitOps 仓库由 PR + 脚本自动执行？ | 是（声明式、可审计、可防漂移） | 平台方 |

---

## 附：与本仓库既有文档的映射

| 本文档主题 | 对应深入专题文档 |
|---|---|
| GitHub-first 五层控制面总体框架 | [`18-framework-github-first-gitops.md`](./argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) |
| 门禁：Rulesets、Push Ruleset 与 CR Check App | [`14-rulesets-and-gitapp-gate.md`](./argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) · [`16-ruleset-install-runbook.md`](./argocd-topics/git-apps/16-ruleset-install-runbook.md) |
| GitHub App 机器身份与最小权限设计 | [`07-repository-githubapp.md`](./argocd-topics/07-repository-githubapp.md) · [`11-github-app-concepts.md`](./argocd-topics/git-apps/11-github-app-concepts.md) |
| Environment 部署保护与 Team 审批闭环 | [`25-github-environments-and-deployment-protection.md`](./argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection.md) |
| Argo CD 侧的多域 `AppProject` RBAC 隔离 | [`04-appproject-rbac.md`](./argocd-topics/04-appproject-rbac.md) · [`24-gke-fleet-and-gcp-project-governance.md`](./argocd-topics/gh-enterprise/24-gke-fleet-and-gcp-project-governance.md) |
| 无 GitHub Actions 时的替代检查方案 | [`19-no-actions-alternative-matrix.md`](./argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) |
| Dex / LDAP 组 Claim 注意事项 | [`03-dex-ldap-sso.md`](./argocd-topics/03-dex-ldap-sso.md) |
| GitOps Makefile 与 Fleet 纳管模板 | [`26-makefile-in-gitops.md`](./argocd-topics/gh-enterprise/26-makefile-in-gitops.md) · [`27-cluster-onboarding-and-fleet-templates.md`](./argocd-topics/gh-enterprise/27-cluster-onboarding-and-fleet-templates.md) |

---

## 标注约定（沿用本仓库）

| 标注 | 含义 |
|---|---|
| **官方保证** | 已核对 GitHub Enterprise 权限/Ruleset 机制与本仓库实测规则 |
| **当前清单事实** | 从本仓库现有架构与文档中提取的事实 |
| **推荐实现** | 面向企业级多仓治理给出的落地架构建议（需团队拍板） |
| **部署前验证项** | 因企业 GHES 版本、IdP 类型（AD FS / Entra）及 AD 属性差异需现场核对 |
