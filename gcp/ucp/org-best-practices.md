# Org 最佳实践 · GitHub Enterprise 组织（google-cloud-project）与 AD Group 的权限治理

> **直接回答**：
> 「企业内已禁用个人账户登录，AD 组里才有权限；
> 不加入 `gcp.projectid.infradevops@clienta.com` 就打不开 `https://intra.github.clienta/google-cloud-project`（404）。
> 对于 Org 管理，**和 AD Group 结合的最佳实践方案应该是什么**？
> 我们不想让任何人都能改我们的 Git Branch，必须加入对应的组、对应权限之后才有对应能力。」

> **一句话结论**
> ★ 把 GitHub Org 看成 **AD 的一个「投影」**，而不是第二个用户目录：
> **AD 组是唯一的授权源（SoT），GitHub Team 是权限的载体，
> Repo / Ruleset / CODEOWNERS / Environment 只引用 Team，不引用人。**
>
> 落地只有四句话：
> ① **认证**只有一条路：SSO（AD/Entra）+ IdP 侧 MFA，GitHub 侧关闭密码/LDAP 直登；
> ② **成员**由 IdP 组 → GitHub Team **单向自动同步**（可审计、可回收、可对账）；
> ③ **权限**只挂在 Team 上，**永远不挂在个人**；
> ④ **例外**只有一种形态：**带时限的 break-glass 团队 + 事后审计**。

---

## 目录

| 章节 | 内容 | 一句话 |
|---|---|---|
| [0](#0-十条铁律) | 十条铁律 | 违反其中任何一条，半年后必然出事 |
| [1](#1-先定位404-到底是谁拦住了你) | 先定位 404 | 「看不到」有 4 个不同的层，别混 |
| [2](#2-身份模型谁是-source-of-truth) | 身份模型 | AD 是权威，GitHub 是映射表 |
| [3](#3-组--team--仓库三层映射) | 组 → Team → 仓库 | 权限载体是 Team，不是人 |
| [4](#4-org-内部结构最佳实践) | Org 内部结构 | 仓库分层、Team 结构、CODEOWNERS、Secrets |
| [5](#5-权限矩阵谁对什么能做什么) | 权限矩阵 | 每个角色能做什么、不能做什么 |
| [6](#6-机器身份automation-身份怎么给) | 机器身份 | App > 机器用户 > PAT 的优先级 |
| [7](#7-安全基线清单) | 安全基线清单 | 18 条可勾选的基线 |
| [8](#8-生命周期入职转岗离职) | 生命周期 | 组变更多久生效、离职怎么回收 |
| [9](#9-落地顺序-m0--m6) | 落地顺序 M0–M6 | 一条不会把自己锁死的路径 |
| [10](#10-排障手册) | 排障手册 | 404 / 403 / 组不同步 的决策树 |
| [11](#11-反模式清单) | 反模式清单 | 8 个必须禁止的做法 |
| [12](#12-待拍板清单) | 待拍板清单 | 需要你/安全团队签字的 10 件事 |

---

## 0. 十条铁律

| # | 铁律 | 为什么 |
|---|---|---|
| R1 | **AD 组是唯一的授权来源**；GitHub 里不允许存在「AD 里没有的手工成员」 | 两套真相 = 离职没回收 = 权限泄漏 |
| R2 | **权限只挂 Team，绝不挂个人**（repo role / ruleset / CODEOWNERS / 环境审批人） | 人会离职转岗，Team 不会 |
| R3 | **同步是单向的**：AD → GitHub；GitHub 里的手工改动视为「临时例外」，会被下次同步覆盖 | 双向同步 = 冲突地狱 |
| R4 | **每层访问都要单独判**：登录 → 企业成员 → 组织成员 → 仓库权限，4 层各管各的 | 你的 404 就是第 2/3 层没过 |
| R5 | **认证只有一个入口**（SSO）；禁用密码登录、禁用 GHES LDAP 直登、开启 2FA 强制 | 「多一条路 = 多一个洞」 |
| R6 | **admin 权限双人原则**，且至少 1 人不在日常开发组 | 防止单点作恶/误操作 |
| R7 | **组织设置（org settings / ruleset / Environment）由团队管，不给个人** | 否则「谁能改规则」变成不可审计的问题 |
| R8 | **禁止 PAT 用于 CI/自动化**；用 GitHub App installation token | PAT 过期、共享、泄漏难追溯 |
| R9 | **每次权限变更都要在 audit log 里有记录，且每周对账 AD 组 vs GitHub Team** | 没有对账就没有「及时回收」 |
| R10 | **例外必须有到期时间**（break-glass 团队 + 工单 + 到期自动回收） | 没有到期的例外 = 永久后门 |

---

## 1. 先定位：404 到底是谁拦住了你

你观察到的现象是：

> 加入 `gcp.projectid.infradevops@clienta.com` → 能打开 `https://intra.github.clienta/google-cloud-project`；
> 不加入 → **404**（而不是 403）。

**404 的关键含义**：GitHub 对「你无权知道其存在」的资源返回 **404**，对「你知道它存在但没权限」返回 **403**。
所以你的 404 = **你的身份在 GitHub 侧根本没有落进 org**，而不是「你进了 org 但权限不够」。

### 1.1 四层访问模型（必须分开看）

```
┌─────────────────────────────────────────────────────────────────┐
│ L0 账号层  能不能以「某个身份」登录 GitHub                          │
│    SAML(AD/Entra) 登录成功？ 2FA 通过？                           │
│    ★ 这一层过了，只说明"你是个 GitHub 用户"                        │
└───────────────────────┬─────────────────────────────────────────┘
                        ▼
┌─────────────────────────────────────────────────────────────────┐
│ L1 企业层  是不是 enterprise（企业账号）的成员                      │
│    ★ 企业成员才能看见"仅企业成员可见"的 org；否则 → 404            │
│      https://intra.github.clienta/enterprises/<ent-slug>             │
└───────────────────────┬─────────────────────────────────────────┘
                        ▼
┌─────────────────────────────────────────────────────────────────┐
│ L2 组织层  是不是 google-cloud-project 这个 org 的成员              │
│    ★ 私有 org 的非成员一律 → 404（GitHub 不告诉你 org 存不存在）    │
│    ★ 成员身份来自：IdP 组同步 / 手工邀请                         │
└───────────────────────┬─────────────────────────────────────────┘
                        ▼
┌─────────────────────────────────────────────────────────────────┐
│ L3 仓库层  在具体 repo 上有没有 role                              │
│    read / triage / write / maintain / admin（来自 Team 的授权）    │
│    ★ 这一层没过才会出现 403                                        │
└─────────────────────────────────────────────────────────────────┘
```

### 1.2 症状 → 原因对照表

| 症状 | 你在哪一层被拦 | 最可能的原因 | 验证方法 |
|---|---|---|---|
| **404**（org 页面打不开） | L1 或 L2 | ① IdP 组同步没开/没覆盖你的组；② 组名拼写不一致；③ 同步延迟；④ org 可见性设为 enterprise-only 而你不是企业成员 | `gh api /user/orgs` 看得到吗 |
| **403**（repo 打不开，但你明明在 org 里） | L3 | 该组对应的 Team 没有被授予这个 repo 的 role | `gh api /orgs/google-cloud-project/teams/<slug>/repos` |
| **404**（某个 repo 打不开，但 org 能进） | L3 | repo 私有 + 你所在的 Team 没被加进去 | `gh repo view <owner>/<repo>` |
| 登录被弹回 / 提示无权限 | L0 | SAML 断言里没有该 org 的 entitlement，或 IdP 侧组没放行 | 看 AD FS / Entra 的 SAML 日志 |
| 登录进去了但看不到任何 org | L1 | 不是 enterprise 成员（enterprise 成员资格本身也来自 IdP 组） | `gh api /user/orgs` 为空 |

> 【推荐实现】**排障第一步永远是 `gh api /user/orgs`**：
> 返回里有 `google-cloud-project` → 你已经过了 L2，问题在 L3（仓库权限）；
> 返回里没有 → 你的问题在 L1/L2（组同步 / 可见性），跟仓库权限无关。
> 这一条命令能省掉 80% 的扯皮。

### 1.3 你的场景对应的结论

> **现状（推断）**：你们的组 → GitHub Team 的映射**已经存在**（否则加了组也打不开 org），
> 但很可能是**手工维护或半自动**的。这正是本文要治理的对象：
> **把"手工把 AD 组的人加进 Team"变成"IdP 自动同步"，并给每一层配上可审计、可回收的对账。**

---

## 2. 身份模型：谁是 Source of Truth

### 2.1 三个源，必须分清

| 维度 | 权威方 | GitHub 侧的角色 | 反例（不要这样） |
|---|---|---|---|
| **认证**（你是谁、密码/MFA） | AD / Entra ID（IdP） | 只做 IdP 的一个 SP | 用 GitHub 自建账号 + 个人密码 |
| **组与成员资格**（你在哪个组） | AD 组 | 缓存 + 同步落点 | 在 GitHub 里手工加人 |
| **权限映射**（组 → 能干什么） | GitHub Org（Team → repo/ruleset） | 唯一的权限定义处 | 用个人账号直接给 repo 权限 |

> ★ 经典错误是**把 AD 组名直接写进 GitHub 权限里**。
> GitHub 权限模型里根本没有「组」这个概念，只有 **Team（团队）** 和 **个人**。
> 所以 **AD 组 → GitHub Team 的映射表，就是整个方案的核心工件**。

### 2.2 三种同步机制对比

| 机制 | 能做什么 | 能不能把 IdP 组同步成 GitHub Team | 适用 | 风险/限制 |
|---|---|---|---|---|
| **SAML SSO（含 group assertion）** | 认证 + 传递组信息 | GHES 3.13+ / GHEC 支持 **IdP group sync**（组 → Team） | 所有环境 | 需要 IdP 在 SAML 断言里带组；组多时断言会变大 |
| **SCIM** | 用户/组的供给与回收（provisioning） | ✅（SCIM group → Team，Entra/Okta 原生支持） | 需要**自动离职回收**时必选 | 需要 IdP 侧配 SCIM；GHES 需 3.10+ |
| **GHES 内置 LDAP 认证** | 认证（AD 直连）+ 限定可登录的域/组 | ❌ **不会**把 LDAP 组同步成 Team；只能"限制谁能登录" | 快速起步 / 无 IdP | ❌ 组变更不会自动反映到 Team；用户/密码路径多一条 |

> 【官方保证】GitHub Enterprise 的 **Team 才是权限主体**：
> repo 权限、ruleset bypass actor、required reviewer、CODEOWNERS 都接受 **Team**；
> 也接受个人，但**最佳实践一律用 Team**（本仓库 `14-rulesets-and-gitapp-gate.md` 里的 ruleset 例子已全部用 Team）。
>
> 【部署前验证项】**"IdP group → Team 自动同步"在你们这套 GHES 上的具体开关**，
> 请到 `https://intra.github.clienta/organizations/<org>/settings → Authentication (SSO) / Teams`
> 确认是否出现 **"Sync groups from identity provider" / "Group synchronization"** 相关配置。
> 不同版本措辞不同，**以实例界面为准**，不要照抄本文的菜单路径。

### 2.3 ★ 推荐的落地组合

| 场景 | 推荐组合 | 理由 |
|---|---|---|
| **GHES 内网自建**（你们这种 `intra.github.clienta`） | **SAML SSO（AD FS 或 Entra）+ IdP 组同步到 Team**；SCIM 作为增强（自动离职回收） | 不引入第二套账号；组变更自动落到 Team；离职自动移除 |
| 暂时没有 IdP 只能先用 AD | GHES LDAP 认证 + **一次性脚本把 AD 组映射成 Team**（脚本化、定期跑） | 至少让映射是**代码化**的，而不是手工点的 |
| 未来想迁 GHEC | **Entra ID + SCIM + Team sync** + EMU（Enterprise Managed Users） | EMU 下用户身份完全由 IdP 托管，GitHub 侧不能有个人账号 |

> ⚠️ **关于 EMU（Enterprise Managed Users）**：
> 它是 **GHEC 专属**能力，**GHES 自建版没有**。
> 如果未来要从 GHES 迁到 GHEC 且想要"彻底禁掉个人账号"，EMU 是最干净的模型；
> 但**在 GHES 上做不到"连个人账号都不存在"**，只能做到
> **"个人账号不能自己创建 / 不能绕过 SSO / 加不了任何组织"**（见 §7）。

---

## 3. 组 → Team → 仓库：三层映射

### 3.1 映射总图

```
AD 组（唯一权威）
   │  ① IdP 组同步（单向）
   ▼
GitHub Team（权限载体）─── ② repo role（read/triage/write/maintain/admin）
   │                              ③ ruleset bypass actor / required reviewer
   │                              ④ CODEOWNERS
   │                              ⑤ org secrets 可见性（secret team）
   ▼
具体仓库 / 分支 / Environment
```

> ★ **三处最容易做错**：
> 1. 把权限直接给个人 → 离职即泄漏（R2）；
> 2. Team 名字和 AD 组名对不上 → 同步了但没生效（命名规范见 §3.3）；
> 3. **Team 变空** → 审批人团队空了就等于"无人审批即可通过"（见 §4.4 空团队陷阱）。

### 3.2 推荐的组分层（5 级足够，别更多）

| 层级 | 语义 | AD 组示例 | GitHub Team slug | repo role | 人数规模 |
|---|---|---|---|---|---|
| **T1 观察** | 只读、可以看不能改 | `gcp.projectid.viewer@clienta.com` | `gcp-projectid-viewer` | read | 大（几十~几百） |
| **T2 开发** | 提 PR、改分支 | `gcp.projectid.dev@clienta.com` | `gcp-projectid-dev` | write | 中（10~30） |
| **T3 运维** | 改设置、合主干、管仓库 | `gcp.projectid.infradevops@clienta.com` | `gcp-projectid-infradevops` | maintain | 小（3~8） |
| **T4 发布** | 审批生产发布 | `gcp.projectid.release@clienta.com` | `gcp-projectid-release` | write + 环境审批人 | 小（3~5） |
| **T5 应急** | break-glass | `gcp.projectid.breakglass@clienta.com` | `gcp-projectid-breakglass` | admin（限时） | ≤ 2 |

> ★ **"能改分支"和"能改设置"必须是两个不同的组**。
> 你们现在的 `infradevops` 组同时拿到"改代码 + 改设置"，**风险偏高**：
> 建议至少把 **repo admin / org settings** 从 `infradevops` 里再切一层出来，
> 变成 `gcp.projectid.repoadmin@clienta.com`（≤3 人，含至少 1 个非日常开发）。

### 3.3 命名规范（⭐ 必做，否则同步必踩坑）

**问题**：AD 组名是 mail 风格 `gcp.projectid.infradevops@clienta.com`，
而 **GitHub Team slug 只允许字母/数字/连字符，不能有 `.` 和 `@`，且不能有连续连字符**。

**规则**：

| 规则 | 说明 |
|---|---|
| R-N1 | Team slug = AD 组名做**确定性变换**：`@` → `-`、`.` → `-`、`_` → `-`、压缩连续 `-`、去首尾 `-` |
| R-N2 | 前缀统一 `gcp-projectid-`（org + project id），保证全局唯一且可搜索 |
| R-N3 | **映射表进 Git 版本库**（见 §3.4），CI 校验"AD 组集合 == Team 集合" |
| R-N4 | 映射表**只增不删语义**要显式：`team.gh_org`、`team.gh_slug`、`ad_group`、`level`、`repos[]` |
| R-N5 | 一个人可属多个组 → 在 GitHub 里是多个 Team，**权限取并集**（这点在设计时就要想清楚，别让 T1 的人意外拿到 T3） |

### 3.4 映射表样例（放 Git 里，机器可读）

```yaml
# org-access-map.yaml  —— AD 组 ⇄ GitHub Team ⇄ 仓库权限 的唯一映射工件
version: 1
org: google-cloud-project
enterprise: clienta
# slug 变换规则：@ . _ → "-"，压缩连续 "-"
defaults:
  repo_role: read
  inherit_parent_team: false   # ★ 见 §4.2，建议全部 false
groups:
  - ad_group: gcp.projectid.viewer@clienta.com
    team_slug: gcp-projectid-viewer
    team_name: GCP · projectid · Viewer
    level: T1
    repo_role: read
    repos: ["*"]                 # 只读全量
  - ad_group: gcp.projectid.dev@clienta.com
    team_slug: gcp-projectid-dev
    team_name: GCP · projectid · Dev
    level: T2
    repo_role: write
    repos:
      - "gcp-projectid-apps"
      - "gcp-projectid-infra"
  - ad_group: gcp.projectid.infradevops@clienta.com
    team_slug: gcp-projectid-infradevops
    team_name: GCP · projectid · InfraDevOps
    level: T3
    repo_role: maintain
    repos:
      - "gcp-projectid-infra"
      - "gcp-projectid-apps"
  - ad_group: gcp.projectid.release@clienta.com
    team_slug: gcp-projectid-release
    team_name: GCP · projectid · Release
    level: T4
    repo_role: write
    approver_only: true          # 只作为 Environment required reviewer，不给日常写
  - ad_group: gcp.projectid.breakglass@clienta.com
    team_slug: gcp-projectid-breakglass
    team_name: GCP · projectid · BreakGlass
    level: T5
    repo_role: admin
    repos: ["*"]
    max_members: 2
    expires_with_ad_group: true  # ★ 组一撤，人立即失权（这就是"限时"的实现）
```

> ★ **"限时"的正确实现不是靠人记得回收，而是靠"组就是权限"**：
> 一旦 break-glass 权限挂在 Team 上，而 Team 成员由 AD 组同步，
> **撤掉 AD 组 = 立刻失权**，不需要额外的 TTL 机制。
> 需要额外 TTL 时，用"工单到期时间 + 自动同步脚本"补一刀（见 §8.4）。

### 3.5 谁来执行映射（三种落地方式）

| 方式 | 做法 | 优点 | 缺点 | 适用 |
|---|---|---|---|---|
| **A. IdP 原生组同步**（推荐） | 在 IdP（或 GHES/IdP 界面）配置 group → team 映射 | 无需自建、实时、官方支持 | 受 IdP 能力限制（组数量、断言大小） | 主力方案 |
| **B. 同步脚本**（兜底/对账） | 定期用 AD LDAP 查询组成员 → 比对 GitHub Team → 增删差异 | 精确可控、可做对账报告 | 有延迟、需自建 | 补 A 的缺口 + 每周对账 |
| **C. 纯手工** | 管理员手工加人 | 无 | ❌ **禁止**：离职不回收、无审计、必然出事 | 仅应急 |

**推荐组合：A 为主 + B 做对账 + C 只用于 break-glass。**

---

## 4. Org 内部结构最佳实践

### 4.1 仓库分层

```
google-cloud-project/
├── gcp-projectid-apps/        # 各 project 的应用清单（Argo CD Application/ApplicationSet）
├── gcp-projectid-infra/        # 集群纳管、IAM、Terraform/Config Connector
├── gcp-projectid-runbooks/     # 值班手册、故障预案（只读为主）
├── gcp-projectid-crd/          # 自定义 CRD / Operator
└── gcp-projectid-archive/      # 历史归档（只读，默认不部署）
```

**规则**：

| 规则 | 理由 |
|---|---|
| **按"谁能改"分仓，不按"业务域"分** | 权限边界 = 目录边界，reviewer 边界 = CODEOWNERS 边界 |
| **基础设施与业务应用分仓** | 基础设施仓 = 高危，改它的人更少（T3/T4） |
| **归档仓只读 + 无 webhook/无 Argo CD 同步** | 减少攻击面与噪音 |
| **每个 repo 有 `README` + `CODEOWNERS` + `SECURITY.md`** | 新人（和机器人）靠这三个文件自我定位 |
| **默认 branch = `main`**，保护分支只有 `main`（+ 必要的 `release/*`） | 分支一多，权限就多 |

### 4.2 Team 结构：建议**扁平**（一层）

GitHub 支持 **嵌套 Team**，子 Team 会**继承父 Team 的仓库权限**。
这在权限治理上是**反模式**：

| 问题 | 说明 |
|---|---|
| **权限不可直观审计** | "谁能 write 这个 repo" 要沿继承链往上算，UI 上看不全 |
| **撤销易漏** | 撤掉父组，子组还在 → 权限没掉 |
| **和 AD 映射冲突** | 1 个 AD 组 = 1 个 Team 最清晰；嵌套会让映射变成 1:N |

> 【推荐实现】**所有 Team 平级，权限在 `org-access-map.yaml` 里显式声明**；
> 若要表达"层级"，写在 **team name / description / 标签** 里，而不是用嵌套。

### 4.3 Team 命名与元数据规范

```
Team name:     GCP · projectid · Dev
Team slug:     gcp-projectid-dev
Description:   AD: gcp.projectid.dev@clienta.com | level: T2 | role: write | owner: @infra-lead
Privacy:       Closed        # ★ 默认 closed：非成员看不到成员列表
Parent team:   (none)        # ★ 不嵌套
```

| 元数据 | 规范 | 理由 |
|---|---|---|
| **Description** | 必须写 **AD 组名 + 层级 + 权限 + owner** | 任何人问"我能干什么"，看 description 就知道 |
| **Privacy = Closed** | 非成员看不到成员名单 | 减少内部人员结构暴露；GitHub Enterprise 支持 |
| **Team maintainer** | 每个 Team 至少 2 个 maintainer（不同人） | 避免"只有一个人能加成员"的死锁 |
| **Team 数量** | ≤ 20（超过就该重新分层） | 太多 Team = 映射表没人维护 |

### 4.4 ★ 空团队陷阱（最容易被忽略的坑）

> **场景**：`gcp-projectid-release` 是生产环境的 required reviewer。
> 某次 IdP 同步时该 AD 组被清空（或同步失败），
> → GitHub 上这个 Team **仍然存在但 0 人** →
> **Environment 的 required reviewer 变成"没有人需要批准" → 直接放行**。

**必须做的护栏**（三选一，建议全做）：

1. **每周对账脚本**：AD 组为空但 GitHub Team 非空（或反之）→ 告警；
2. **CI 校验**：ruleset / Environment 里引用的 Team 必须 `members_count > 0`；
3. **同名 Team 不允许长期空**：把"空 Team"列入月度巡检项。

```bash
# 检查 Team 是否为空
gh api /orgs/google-cloud-project/teams --paginate \
  --jq '.[] | "\(.slug)\t\(.members_count)"' | sort
# 期望：每个被 ruleset / Environment 引用的 Team 的 members_count >= 1
```

### 4.5 CODEOWNERS：用 Team，不用人

```
# .github/CODEOWNERS
# 语法：路径 @组织/团队名 或 @组织/团队名/子团队
*                              @google-cloud-project/gcp-projectid-dev
/gcp-projectid-infra/**         @google-cloud-project/gcp-projectid-infradevops
/gcp-projectid-infra/prod/**    @google-cloud-project/gcp-projectid-release
*.md                           @google-cloud-project/gcp-projectid-infradevops
```

> ★ **CODEOWNERS 里写个人的后果**：人离职后 review 规则静默失效，
> 且 GitHub 不会因为"人没了"而报错。**一律写 Team。**

### 4.6 Secrets 与机器身份

| 机制 | 用途 | 规范 |
|---|---|---|
| **Organization secret + secret team** | 需要跨仓共享的凭据 | 建专用 Team `gcp-projectid-secret-access`，**不要**把 secret 可见性直接给 dev 组 |
| **Repository secret** | 单仓凭据 | 默认 |
| **Environment secret** | 生产凭据 | 只挂 `production` 环境，配合 required reviewers |
| **Deploy key / machine user** | 只读拉取 | 仅当不是 GitHub App 时 |
| **GitHub App（首选）** | Argo CD / CR Check / CD Driver | **装在 org 上**，权限最小化，见 §6 |

### 4.7 Org 设置本身也要"锁"

| 设置 | 建议 | 作用 |
|---|---|---|
| **Members can create repositories** | 关 | 防止个人建仓绕过 review |
| **Members can create public repositories** | 关 | 防泄漏 |
| **Restrict outside collaborators** | 限制（按需开） | 外部协作者不能进 org |
| **Default repository permission** | `read`（或 none） | 新仓默认不给写 |
| **Repository creation for org members** | 限定到指定 Team | 只有 T2+ 能建仓 |
| **OAuth Apps / GitHub Apps** | 全部装到 org 并登记 owner | 防止僵尸 App |
| **Audit log** | 开启并接入 SIEM | 权限变更可追溯 |
| **IP allow list**（GHES） | 允许企业网段 | 防内网账号在公网被盗用 |
| **Forking** | 私有仓禁止 fork | 防代码外流 |
| **Repository deletion** | 仅 owner/admin，且受 audit 保护 | 防误删 |

---

## 5. 权限矩阵：谁对什么能做什么

### 5.1 矩阵表

| 能力 | T1 viewer | T2 dev | T3 infradevops | T4 release | T5 breakglass | GitHub App |
|---|---|---|---|---|---|---|
| 看代码 / issue | ✅ | ✅ | ✅ | ✅ | ✅ | 按需 |
| 提 PR | ❌ | ✅ | ✅ | ✅ | ✅ | ❌ |
| push 到 feature 分支 | ❌ | ✅ | ✅ | ✅ | ✅ | ❌ |
| push 到 `main` | ❌ | ❌ | ✅ | ✅ | ✅ | ❌ |
| 合并 PR | ❌ | ❌ | ✅ | ✅ | ✅ | ❌ |
| 改 repo 设置 / ruleset | ❌ | ❌ | ❌（只读可见） | ❌ | ✅ | ❌ |
| 改 org 设置 | ❌ | ❌ | ❌ | ❌ | ✅ | ❌ |
| 部署生产（Environment 审批） | ❌ | ❌ | 提交 | **审批** | 审批 | ❌ |
| 看 / 用组织 Secrets | ❌ | ❌ | 按 secret team | 按 secret team | ✅ | ❌ |
| 拉私有仓（只读） | ❌ | ✅ | ✅ | ✅ | ✅ | ✅ |
| 写 commit status / check | ❌ | ❌ | ❌ | ❌ | ❌ | ✅ |

> ★ **与本仓库既有方案的对齐**：
> - `Argo CD` 用 **GitHub App** 拉仓（只读），不占人的权限 → 见 `07-repository-githubapp.md`；
> - `CR Check` 用 **GitHub App** 写 check run → 见 `14-rulesets-and-gitapp-gate.md`；
> - **审批人 = Team（`gcp-projectid-release`）**，正好接上 `25-github-environments-and-deployment-protection.md` 的 Environment required reviewers；
> - **ruleset 的 bypass actor 用 Team**，见 `16-ruleset-install-runbook.md`。

### 5.2 双人原则（Two-Person Rule）的落地

| 敏感操作 | 要求 |
|---|---|
| 把人加进 T3/T4/T5 | 需要 Team maintainer + 另一个 maintainer 同意（两人机制） |
| 改 repo ruleset / Environment 审批人 | 只能 T5 或 org owner，且**必须有 PR 记录**（用 ruleset 保护自身） |
| 改 org 设置 | 仅 org owner，且 org owner 数量 ≤ 3 |
| 删除仓库 / 改可见性 | 仅 owner + 事后审计告警 |

> ★ **Org owner 的数量就是"能绕过一切的人"的数量**：建议 **3 人**
> （1 位安全/平台负责人 + 2 位 backup），并且**至少 1 位不是日常开发**。

---

## 6. 机器身份：automation 的身份怎么给

> ★ 优先级（从优到劣）：
> **GitHub App（装在 org 上） > 机器用户（machine user，属于某个 Team） > PAT（能用就禁用）**

### 6.1 三者对比

| 维度 | GitHub App | 机器用户 | PAT |
|---|---|---|---|
| 身份是否与人绑定 | ❌ 独立（App installation） | ✅ 是个人账号 | ✅ 是个人账号 |
| 人离职后是否仍可用 | ✅ 继续可用 | ❌ 会被同步移除 | ❌ 失效 |
| 权限粒度 | ✅ 按 installation + 权限集 | 继承人的全部权限（可能过宽） | 继承人的全部权限 |
| 审计可见性 | ✅ 事件带 App 身份 | 看起来像人 | 看起来像人 |
| 能否写 commit status / check | ✅ | ✅ | ✅ |
| 密钥管理 | private key / installation token | 用户名+token | token |
| **推荐** | ✅ **首选** | 次选（只读拉取） | ❌ 禁用 |

### 6.2 本方案里各组件的身份建议

| 组件 | 身份 | 权限集 | 装在 |
|---|---|---|---|
| Argo CD（拉仓） | GitHub App | Contents: read | org / 指定 repos |
| CR Check（写 check run） | GitHub App | Checks: write, PRs: read, Contents: read | org |
| CD Driver（触发同步） | 机器用户 或 App | 最小 API 权限 | org |
| Kustomize/Manifest 校验 | App | 只读 + webhook | repos |
| 备份/审计导出 | 机器用户 | read + audit log | org |

### 6.3 机器身份为什么比"人 + PAT"更安全（对 org 治理的意义）

1. **不随人员流动而失效**：AD 组撤了人也只是"人"失效，App 继续工作；
2. **不污染权限矩阵**：机器不需要 T3/T4 的写权限；
3. **审计可区分**："这是 CR Check 写的 check" vs "这是张三写的"；
4. **可最小权限**：installation 级授权能精确到"只读 contents"。

> ★ **反面做法**：给 Argo CD 一个 **T3 组成员的 PAT**。
> → 权限过大（能推分支、能改设置）、人会离职、token 泄漏无法定位。

---

## 7. 安全基线清单（18 条，可勾选）

### 7.1 认证与登录（L0）

- [ ] **1.** 启用 SAML SSO，**IdP 侧强制 MFA**（AD FS / Entra）
- [ ] **2.** 关闭 GitHub **密码登录**（GHES：Settings → Authentication → 关闭 password login）
- [ ] **3.** 关闭 **GHES LDAP 直登**（如果走 SAML；LDAP 只作为 IdP 后端）
- [ ] **4.** 开启 **2FA 强制**（GitHub 侧仍要求，配合 IdP MFA 双保险）
- [ ] **5.** 关闭"通过 email 创建新账号"（防止自助注册）
- [ ] **6.** 开启 **IP allow list**（GHES 自建实例强烈建议）
- [ ] **7.** 设置 **SAML 会话时长**（如 8h）与 IdP 侧一致
- [ ] **8.** **禁止个人账号自助加入 org**：关闭"任何用户可加入"公开设置

### 7.2 组织与仓库（L2/L3）

- [ ] **9.** Org 默认仓库权限 = `read` 或 `none`
- [ ] **10.** 关闭"成员可创建 public 仓库"；限制建仓到指定 Team
- [ ] **11.** 开启 **Audit log** 并接入集中日志/SIEM
- [ ] **12.** 所有仓库 **default branch 保护** + ruleset（bypass 用 Team）
- [ ] **13.** 所有仓库有 **CODEOWNERS（Team）**
- [ ] **14.** 生产用 **GitHub Environment + required reviewers（Team）**
- [ ] **15.** 私有仓 **禁止 fork**；开启 secret scanning / push protection（若版本支持）

### 7.3 凭据与机器身份

- [ ] **16.** **禁用 PAT 用于 CI**；所有自动化改用 GitHub App installation token
- [ ] **17.** 定期清理 **失效/过期 PAT、僵尸 OAuth App、未安装的 GitHub App**
- [ ] **18.** **Org secret 一律配 secret team**，secret team 成员从 AD 组同步

---

## 8. 生命周期：入职 / 转岗 / 离职

### 8.1 三个动作与三个系统的关系

| 动作 | AD | GitHub | 期望效果与延迟 |
|---|---|---|---|
| **入职** | 加入 AD 组 `...dev@clienta.com` | IdP 组同步 → 自动进 Team | 分钟级（自动同步）/ 天级（人工审核流程） |
| **转岗** | 从 `dev` 移到 `infradevops` | 同步后：旧 Team 出、新 Team 进 | 权限**取并集**，过渡期内可能短暂过大 → 建议先加后删（见 §8.2） |
| **离职** | AD 账号禁用 + 移出所有组 | 同步移除 Team 成员 → 仓库权限归零 | **小时级**（自动）；人工同步 = 高风险窗口 |

### 8.2 转岗的"先加后删"与"先删后加"

| 做法 | 风险 | 建议 |
|---|---|---|
| **先加后删**（推荐） | 短暂权限过大（双份） | 窗口 ≤ 24h；适合"先要干活" |
| **先删后加** | 短暂无权限（干活受阻） | 适合"先断后给"的安全优先场景 |
| **同步窗口** | — | 由 IdP 同步周期决定，两种都做不到"原子换人" |

### 8.3 ★ 离职回收是最容易出事的一环

| 风险 | 现象 | 防线 |
|---|---|---|
| **同步不生效** | 人离职了，GitHub 账号还在，Team 还在 | ① IdP 侧"离职即禁用"；② **每周对账**（见 §9 M5）；③ 离职流程里加一个 **GitHub 复核卡** |
| **机器账号没回收** | 机器用户的 PAT 仍有效 | 机器账号也放在 AD 组里同步 |
| **break-glass 残留** | 应急账号长期持有 admin | 挂在 AD 组 → 撤组即失效；每月审计一次成员列表 |

### 8.4 例外流程（唯一允许的"手工加人权"）

```
申请（工单） → 审批（org owner + 1） → 加入 gcp-projectid-breakglass（AD 组，≤2 人）
   → 授予仓库 admin（仅限故障相关仓）
   → 处理完毕立即移出 AD 组 → 自动失权
   → 审计日志留存（谁、何时、哪个仓、改了什么）
```

> ★ **不接受"临时给个人 admin、事后再说"**。没有到期机制的例外，就是下一个 R10 事故。

---

## 9. 落地顺序（M0–M6，防锁死）

> ⚠️ **顺序原则**：**先让"能进 org"这件事变得可预测，再收紧权限**。
> 一上来就关掉所有登录路径，最常见的结果是**全员 404、无法自救**。

| 阶段 | 目标 | 动作 | 验收标准 |
|---|---|---|---|
| **M0 盘点** | 知道现状 | 导出：全部 org/team/成员/仓库 role；全部 AD 组清单；现有 PAT / App / OAuth 列表 | 有一张"AD 组 → Team → 仓库"的现状表 |
| **M1 打通只读** | 所有人能进 org | 开启 IdP 组同步（只映射 T1 viewer）；保留一条 break-glass 路径 | 新人只靠 AD 组即可 `gh api /user/orgs` 看到本 org |
| **M2 建映射** | 权限结构化 | 建齐 5 个 Team；写入 `org-access-map.yaml`；仓库权限全部改成 Team 引用 | 无任何 repo 直接授予个人（脚本可查） |
| **M3 收紧认证** | 只有一个登录入口 | 关闭密码登录 / LDAP 直登 / 自助注册；开 2FA；开 IP allowlist | 只能走 SAML 登录；本地密码不可用 |
| **M4 门禁落地** | 改分支有闸门 | branch protection / ruleset（bypass = Team）；CODEOWNERS（Team）；Environment + required reviewers（Team） | 任何人改 `main` 必过 CR Check + T4 审批 |
| **M5 对账自动化** | 离职能自动回收 | 上线对账脚本（AD 组 vs Team）；CI 校验映射表与空 Team | 每周报告：差异 = 0；告警可达 |
| **M6 复盘与固化** | 变成制度 | 把映射表 + 命名规范 + 例外流程写进 onboarding/offboarding 手册；季度演练 break-glass | 新人 1 小时内完成入组 + 拿到正确权限 |

### 9.1 M2 的自动化检查脚本（示例）

```bash
#!/usr/bin/env bash
# 校验：仓库权限是否还授给了个人（应输出为空）
ORG=google-cloud-project
for repo in $(gh repo list "$ORG" --limit 200 --json name --jq '.[].name'); do
  gh api "repos/$ORG/$repo/collaborators" --paginate \
    --jq '.[] | select(.permissions.admin==true or .permissions.push==true or .permissions.maintain==true) | "\(.login)\t\(.permissions)"' \
    | sed "s/^/$repo\t/"
done
```

### 9.2 M5 的对账脚本（示例）

```bash
# AD 组 → GitHub Team 差异对账（示意：ldapsearch + gh api）
ad_group=gcp.projectid.infradevops@clienta.com
team=gcp-projectid-infradevops

# AD 侧
ldapsearch -x -H ldap://ad.clienta.com -D "svc\\gitsync@clienta.com" -W \
  -b "DC=abjx,DC=com" "(memberOf=CN=$ad_group,OU=Groups,DC=abjx,DC=com)" member \
  | awk '/^member:/{print $2}' | tr ',' '\\n' | sed 's/.*CN=//;s/)$//' | sort -u > /tmp/ad.txt

# GitHub 侧
gh api "orgs/$ORG/teams/$team/members" --paginate --jq '.[].login' | tr '[:upper:]' '[:lower:]' | sort -u > /tmp/gh.txt

diff /tmp/ad.txt /tmp/gh.txt && echo "✅ 一致" || echo "⚠️ 有差异（需人工判定方向）"
```

> 【部署前验证项】`ldapsearch` 的 filter 语法与 base DN **必须按你们 AD 的实际结构改**，
> 先用 `ldapsearch -b <base> -s base '(objectClass=*)'` 摸清 OU 与组 DN。

---

## 10. 排障手册

### 10.1 决策树

```
症状：打不开 https://intra.github.clienta/google-cloud-project
 │
 ├─ 能登录 GitHub 首页吗？
 │    ├─ 不能 → L0：SAML/2FA/账号未创建
 │    └─ 能 ↓
 │
 ├─ gh api /user/orgs 里有 google-cloud-project 吗？
 │    ├─ 有 → L3：仓库权限问题 → 查 Team 的 repo 授权
 │    └─ 没有 ↓
 │
 ├─ gh api /user/orgs 里连别的 org 都没有？
 │    ├─ 有别的 org → L2：你的组没同步到这个 org
 │    └─ 没有 → L1：不是 enterprise 成员 → 查 enterprise 成员资格来源
 │
 └─ 组织可见性设置
      → org settings → 可见性 = "Enterprise members only"？
         → 你的 enterprise 成员资格同步了吗？
```

### 10.2 命令速查

```bash
# 我是谁 / 我能看到哪些 org
gh api /user
gh api /user/orgs

# 我在哪些 Team 里（权限来源）
gh api /user/teams --paginate --jq '.[].slug'

# Team 详情 + 成员数（查空团队）
gh api /orgs/google-cloud-project/teams/gcp-projectid-dev

# Team 的成员
gh api /orgs/google-cloud-project/teams/gcp-projectid-dev/members --paginate --jq '.[].login'

# Team 在哪些仓库上有什么权限
gh api /orgs/google-cloud-project/teams/gcp-projectid-dev/repos --paginate \
  --jq '.[] | "\(.name)\t\(.permissions.admin)\t\(.permissions.push)\t\(.permissions.pull)"'

# 我对某个 repo 的实际权限
gh api repos/google-cloud-project/gcp-projectid-infra --jq '.permissions'

# org 设置里的成员可见性 / 成员谁能建仓（需要 owner）
gh api /orgs/google-cloud-project --jq '.members_can_create_repositories, .default_repository_permission'

# 分支保护实际生效情况（★ 验收必须用这个，不要只看 rulesets 列表）
gh api repos/google-cloud-project/gcp-projectid-infra/branches/main/protection

# ruleset 内容（列表接口不返回 rules，要按 id 再查）
gh api repos/google-cloud-project/gcp-projectid-infra/rulesets --jq '.[].id'
gh api repos/google-cloud-project/gcp-projectid-infra/rulesets/<id>

# Enterprise 成员
gh api /enterprises/<ent-slug>/members --paginate --jq '.[].login'

# Audit log（GHES 3.x+）
gh api /orgs/google-cloud-project/audit-log --paginate
```

### 10.3 常见故障与根因

| 现象 | 根因 | 处理 |
|---|---|---|
| AD 组已加人，GitHub Team 没变 | 组同步没开 / 组名大小写或格式不一致 / 同步间隔 | 对照 §3.3 命名规范；看 IdP 同步日志 |
| Team 变 0 人 | AD 组被清空 / 同步失败 | 立刻补人 + 告警；查 §4.4 |
| PR 卡住不动，required review 疑似没生效 | Environment 引用的 Team 为空 | 查 Team 成员数 |
| 能 push 但不能合并 | 分支保护要求 review / required status check | 查 `branches/main/protection` |
| CR Check 没跑 | GitHub App 没装到该 repo / webhook 丢失 | 查 App installation 与 deliveries |
| 离职后仍能访问 | 未跑同步 / 该人不在任何同步组（手工加的） | 加"每仓个人授权 = 0"的 CI 检查 |
| SAML 报 group assertion 缺失 | IdP 未配置组声明 | IdP 侧补 group claim |

---

## 11. 反模式清单（8 条禁止）

| # | ❌ 反模式 | 后果 | ✅ 正确做法 |
|---|---|---|---|
| 1 | 直接给个人授予 repo admin | 离职即泄漏；无法审计 | 授予 **Team** |
| 2 | 把 AD 组名直接当 GitHub Team 名 | 同步静默失败 | 用 **slug 变换 + 映射表** |
| 3 | 手工把 AD 组成员逐个加进 Team | 离职不回收、无人对账 | **IdP 组同步** |
| 4 | 一个"万能组"管所有仓库 | 权限爆炸半径 = 全组织 | 按 **T1–T5 分层** |
| 5 | 用 PAT 给 CI / Argo CD | 权限过大 + 人离职失效 | **GitHub App installation** |
| 6 | 仓库设置 / ruleset 由个人维护 | "谁能改规则"不可控 | **org owner + Team**，改设置走 PR |
| 7 | break-glass 账号长期存在 | 永久后门 | **挂在 AD 组**，撤组即失效 |
| 8 | 生产审批人写个人或写空团队 | 无人审批即放行 | **required reviewer = Team，且非空** |

---

## 12. 待拍板清单

| # | 事项 | 建议 | 谁拍板 |
|---|---|---|---|
| Q1 | 你们是 **GHES 自建** 还是 **GHEC**？ | 自建 → 无 EMU，靠 SSO + 组同步 | 平台方 |
| Q2 | IdP 是 **AD FS** 还是 **Entra ID**？ | Entra 可直接 SCIM，回收更及时 | 安全团队 |
| Q3 | 能否开启 **IdP group → Team 同步**？ | 主力方案（A） | 平台方 + IdP 团队 |
| Q4 | 团队层级最终定几层？ | 建议 **T1–T5 五层** | 架构组 |
| Q5 | `infradevops` 是否要拆出独立的 **repo admin 组**？ | 建议拆，≤3 人 | 安全团队 |
| Q6 | org owner 定几个人？ | **3 人**，含 1 位非开发 | 管理层 |
| Q7 | 仓库是否全部收归 `google-cloud-project`？私仓是否清理？ | 是 + 归档 | 各 Project owner |
| Q8 | 离职回收 SLA？ | **≤ 4 小时**（自动同步）/ 人工兜底 24h | HR + 平台方 |
| Q9 | 是否把 **org-access-map.yaml** 作为 GitOps 资产纳入 Argo CD 纳管？ | 是（声明式、可 diff、可审计） | 平台方 |
| Q10 | 对账脚本由谁跑、多久跑、告警发给谁？ | 每日自动 + 每周人工复核 | 平台方 |

---

## 附：与本仓库既有文档的映射

| 本文档的哪一节 | 相关文档 |
|---|---|
| GitHub 作为唯一总线 / 五层模型 | `argocd-topics/gh-enterprise/18-framework-github-first-gitops.md` |
| 门禁：Ruleset / required check | `argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md` · `argocd-topics/git-apps/16-ruleset-install-runbook.md` |
| 机器身份（App 而非 PAT） | `argocd-topics/07-repository-githubapp.md` · `argocd-topics/git-apps/11-github-app-concepts.md` |
| 审批人 = Team / Environment 保护 | `argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection.md` |
| 无 Actions 时的检查替代 | `argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md` |
| IdP/LDAP/组 claim 的坑（若用于 Argo CD SSO） | `argocd-topics/03-dex-ldap-sso.md` |
| 映射表纳入 GitOps 纳管 | `argocd-topics/gh-enterprise/26-makefile-in-gitops.md` · `argocd-topics/gh-enterprise/27-cluster-onboarding-and-fleet-templates.md` |

---

## 标注约定（沿用本仓库）

| 标注 | 含义 |
|---|---|
| **官方保证** | 已核对 GitHub / Argo CD 官方文档或本仓库 `install.yaml` 实测 |
| **当前清单事实** | 从本仓库现有文档/清单中提取的事实 |
| **推荐实现** | 本文档给出的方案建议（需你们拍板） |
| **部署前验证项** | 因 GHES 版本 / IdP 配置差异需自行核对（附核对命令或界面路径） |

> ⚠️ **本文最大的部署前验证项**：
> ① 你们 GHES 的**版本号**（决定 IdP group sync / SCIM / SSH CA 等能力是否可用）；
> ② 你们 IdP 的**组声明方式**（SAML group attribute / SCIM group）；
> ③ `intra.github.clienta` 是 **GHES 自建** 还是反向代理到 GHEC。
> 这三点确认后，§2.3 的组合可以敲定。
