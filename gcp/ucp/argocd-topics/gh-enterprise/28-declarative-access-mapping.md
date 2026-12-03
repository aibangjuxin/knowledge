# 28 · 声明式权限映射：把「AD 组 → GitHub Team → 仓库权限」变成可评审的声明

> **直接回答**：
> 「我让一个人的 ID 加入一个对应的 AD 组，然后针对不同的组，对 org 下面的 repo 做授权。
> 能不能把这套映射做成**声明式**的？把映射放进一个**独立的、受保护的配置库**，
> 避免项目开发者通过修改本项目配置给自己提权。
> 这不是 GitHub 原生配置，需要**受管同步服务**或 **IaC 执行器**来实现。」

> **一句话结论**
> ★ 可以，而且**这正是"权限治理"从"人盯人"变成"机器守规矩"的关键一步**：
>
> **AD 组只管"谁在队里"（成员同步），声明文件只管"队能干什么"（权限结构），
> 二者必须是两个不同的写入者。**
>
> 落地 = **一份声明**（access-map.yaml）
> + **一个执行器**（改 GitHub 的那只手）
> + **一套护栏**（谁能改、谁批、怎么发现有人绕过声明手工改）。
>
> ★ 概念定义（受管同步服务 / IaC / 执行器）→ 见
> [29-concepts-managed-sync-iac-executor.md](./29-concepts-managed-sync-iac-executor.md)。

---

## 目录

| 章节 | 内容 | 一句话 |
|---|---|---|
| [0](#0-八条结论) | 八条结论 | 先看结论 |
| [1](#1-从现状到目标态) | 现状 → 目标态 | 手工点鼠标 vs 写文件 |
| [2](#2-威胁模型八条提权路径) | ★ 威胁模型 | 开发者怎么给自己提权，怎么堵 |
| [3](#3-声明模型access-mapyaml) | 声明模型 | access-map.yaml 的字段与不变量 |
| [4](#4-架构三平面与一次变更的时序) | 架构与时序 | 声明平面 / 控制平面 / 执行平面 |
| [5](#5-受管同步服务的五个部件怎么落) | 部件落地 | 声明源·执行器·身份·治理·证据 |
| [6](#6-执行器选型) | 执行器选型 | 5 个选项对比与推荐 |
| [7](#7-护栏清单) | 护栏清单 | 四侧共 20 条，可勾选 |
| [8](#8-证据与漂移) | 证据与漂移 | 事后能查、平时能发现 |
| [9](#9-与本仓库既有方案的接缝) | 接缝 | 和 Argo CD 五层模型、Ruleset 的关系 |
| [10](#10-落地顺序（m0m6，防锁死）) | 落地顺序 | 防锁死的 7 步 |
| [11](#11-反模式清单) | 反模式 | 8 个禁止 |
| [12](#12-待拍板清单) | 待拍板 | 需要签字的 10 件事 |

---

## 0. 八条结论

| # | 结论 |
|---|---|
| 1 | **AD 组 ↔ Team 是"谁在队里"；声明 ↔ 仓库角色是"队能干什么"。** 两件事、两个写入者，绝不能混成一个对象 |
| 2 | **声明源必须独立于业务项目仓。** 放在项目仓 = 开发者能改自己的权限 = 白做 |
| 3 | **声明里不许出现个人。** 只能出现 Team（和它们的 AD 组绑定） |
| 4 | **执行器不能改自己的授权边界。** 它不能改 org owner、不能改自己的权限、不能写声明仓 |
| 5 | **申请人 ≠ 审批人 ≠ 执行器。** 三者必须是不同身份，且必须写进声明与 CI 断言 |
| 6 | **plan（差异预览）是硬要求**，不是加分项 —— 没有 diff 的变更没法评审 |
| 7 | **必须定期对账（drift）。** 声明外的权限（EXTRA）= 有人绕过流程手工加了权 = **最高优先级告警** |
| 8 | **不需要常驻控制器。** "PR 合并后 apply 一次 + 每天对账一次" 就够，别为权限治理引入新的常驻高权限进程 |

---

## 1. 从现状到目标态

### 1.1 现状（你们现在的样子）

~~~
AD 组（权威）  ──手工/半自动──▶  GitHub Team ──手工点──▶  仓库权限
   ▲                              ▲                          ▲
   │                              │                          │
 加了组才能进 org            成员名单                  谁改 main 要 review
（你们已经这样了）        （可能手工维护）          （可能靠个人账号）
~~~

痛点：

| 痛点 | 具体表现 |
|---|---|
| **权限知识在人脑里** | 没人能回答"谁能 push 到 prod" |
| **改权限没有评审** | 加 admin 就是点两下，没有 diff、没有审批、没有记录 |
| **离职回收靠人记** | 人走了，Team 里还留着 |
| **临时授权会变永久** | "先加一下，后面删" → 后面忘了 |
| **无法自证合规** | 审计要"某人在某时拿到了什么权限" → 查不出来 |

### 1.2 目标态

~~~
        ┌──────────────── 受保护的声明仓（独立仓 / 平台团队维护）────────────────┐
        │  access-map.yaml   ← 唯一真相：组 ⇄ Team ⇄ 仓库 ⇄ 环境 ⇄ 机器身份     │
        └───────────────────────────────┬────────────────────────────────────────┘
                                        │  PR + CODEOWNERS + 双人审批 + 禁自审
                                        ▼
        ┌────────────┐   plan    ┌──────────────┐   apply    ┌──────────────────┐
        │ CI 校验器  │ ────────▶ │ 审批人（人） │ ─────────▶ │ 执行器（App 身份）│
        │ V1–V13     │  差异     │ 2 人         │            │ 最小权限          │
        └────────────┘          └──────────────┘            └────────┬─────────┘
                                                                        ▼
                                                          GitHub 实际状态
                                                                        │
                                       每日 plan 对账 ◀─────────────┘
                                                │
                                          漂移报告 / 告警
~~~

### 1.3 ★ 为什么声明源要"独立仓"

这是整套方案的地基，值得单独论证：

| 如果声明放在项目仓 | 后果 |
|---|---|
| 项目开发者有 write 权限 | 他可以直接把 dev 组的 role 改成 admin |
| 开发者能改 CODEOWNERS | 他能把审批人改成自己 |
| 开发者能改 CI 配置 | 他能关掉校验器 |
| PR 保护形同虚设 | 规则都在他手里 |

> ★ **结论**：**声明源必须是"权限边界的一部分"，而不是"某个项目的配置"。**
> 它的 write 权限应该只给 **org owner / 平台安全团队**，
> 它的分支保护、CODEOWNERS、required reviewers **不能由它自己定义**（否则自证清白）。
> → **声明仓的保护规则由 org 层面配置**（org ruleset / repo ruleset 由 admin 设一次，改动走另一个仓）。

---

## 2. ★ 威胁模型：八条提权路径

> 本节是本文最有价值的部分。
> **设计声明式权限映射时，必须假设"有权写声明的人也想给自己提权"。**

| # | 攻击路径 | 对策 | 谁兜底 | 怎么发现 |
|---|---|---|---|---|
| **H1** | 在**项目仓**的配置里给自己加权限 | 声明不放项目仓；项目仓**只读**引用声明 | 声明仓的写权限 | audit log：谁改了声明 |
| **H2** | 改 **CODEOWNERS** 把审批人换成自己 | CODEOWNERS 由 org 规则保护，**不由被审批方维护** | org ruleset | ruleset 变更事件 |
| **H3** | 把自己**手工加进**高权 Team（admin Team） | 声明**不含成员**；成员只由 AD 组同步；CI 断言"每仓个人授权 = 0" | IdP 组同步 + 对账 | drift=**EXTRA**（个人不在声明里） |
| **H4** | 给自己 **ruleset bypass** | 声明里 bypass 只能挂 Team；V8 禁止审批团队同时持 bypass | CI 校验 V8 | ruleset 对账 |
| **H5** | **篡改声明文件**本身（给自己 admin） | 声明仓写权限收归平台；CI 校验 V4/V5/V7；双人审批 | CI + 审批 | PR 记录 + audit log |
| **H6** | **盗用执行器身份**（拿到 App private key） | 密钥放 KMS/Secret；执行器身份**没有** administration:write、不能改自己的权限 | 密钥系统 + 权限最小化 | audit log 里的 App 事件 |
| **H7** | 在 **AD 侧**把自己加进 admin 组 | AD 组变更走 IT 流程；break-glass 组 ≤2 人且需审批 | AD / 审批 | AD 组变更审计 + 人数上限断言 |
| **H8** | **空团队**让审批形同虚设 / 离职残留 | 对账脚本把"审批团队 0 人"列为高危；撤 AD 组即回收 | 定期对账 | drift=**EMPTY** |

### 2.1 逐条展开（最容易被漏掉的四条）

**H3（手工加人）—— 声明式体系最大的"后门"**

> 声明只说"哪个 Team 在哪个仓是什么角色"，**它管不了谁在这个 Team 里**。
> 如果有人直接用 admin 账号把人塞进 admin Team，声明依然是"正确的"。
> → **必须**额外有：
> ① **成员只由 IdP 同步**（声明里不出现 members 字段 —— V7 强制）；
> ② **"每仓个人授权 = 0"的 CI 检查**（防止有人绕过 Team 直接给个人权限）；
> ③ **对账时统计个人授权**（个人不在任何声明 Team 里，却有 repo 权限 = 高危）。

**H5（篡改声明）—— 用"规则"限制"规则"**

> 声明文件本身是被审批的对象，但审批规则又写在哪里？
> → **写在声明之外**：org ruleset + CODEOWNERS + required reviewers（由 admin 在 org 层配置）。
> 声明文件里**只能有数据，不能有"谁审我"**（否则自我授权）。

**H6（盗用执行器身份）—— 执行器的权限上限就是攻击面**

> 执行器只需要：改 Team、改 team↔repo 关系、改 ruleset / environment。
> **不需要也不允许**：改 org owner、改成员、改自己的 installation、写声明仓。
> → 换句话说：**执行器不是 org admin**，它只是"权限结构管理员"。

**H8（空团队 / 离职残留）—— 最常见、最不容易被发现**

> 审批团队变 0 人 → **没有任何人需要批准 → 直接放行**。
> 这在 GitHub 上**不报错、不告警**。
> → 对账脚本必须把 members_count = 0 单独列为高危信号（不是 warning，是 alert）。

---

## 3. 声明模型：access-map.yaml

### 3.1 字段语义

| 段 | 字段 | 含义 | 谁改 |
|---|---|---|---|
| **顶层** | version / org / enterprise / domain | schema 版本与目标组织 | 平台 |
| **policy** | allow_personal_grants | **必须 false**：不允许把权限授给个人 | 平台 |
| | require_two_person_approval | 权限变更需双人审批 | 平台 |
| | forbid_self_approval | 申请人不能审自己的变更 | 平台 |
| | max_exception_days | 例外最长有效期（天） | 平台 |
| **teams[]** | slug / name | GitHub Team 标识 | 平台 |
| | ad_group | **成员来源**（由 IdP 同步，不是执行器写的） | 平台 |
| | level | T1–T5 分层（与 role 强绑定，V4） | 平台 |
| | role | read / triage / write / maintain / admin（对仓库的角色） | 平台 |
| | repos | 该 Team 能碰哪些仓库（"*" = 全部） | 平台 |
| | privacy | closed / secret（成员名单是否可见） | 平台 |
| | max_members | 人数上限（V5/V6 断言） | 平台 |
| | secret_access | 是否可见 org secrets | 平台 |
| | approve_only | 是否只作为审批人（不参与日常写） | 平台 |
| **approvals** | requester_team / approver_team | 权限变更的申请方与审批方（必须不同） | 平台 |
| **environments[]** | name / approver_team / wait_timer_minutes | 部署审批人（必须是 Team，且 ≠ 申请方） | 平台 |
| **apps[]** | name / permissions / repos | 机器身份（GitHub App）装在哪、什么权限 | 平台 |
| **exceptions[]** | name / team / expires / reason / approver_team | 有时限的例外 | 平台 |

> ★ 完整样例见
> [examples/access-mapping/access-map.yaml](../examples/access-mapping/access-map.yaml)。

### 3.2 不变量（invariants）—— 声明必须永远成立的性质

| # | 不变量 | 由谁断言 |
|---|---|---|
| I1 | 声明里**没有个人**（只有 Team） | V7（CI） |
| I2 | level 与 role 严格对应 | V4（CI） |
| I3 | 只有 T5 能 admin，且 T5 ≤ 2 人 | V5（CI） |
| I4 | 审批方 ≠ 申请方 | V11/V12（CI） |
| I5 | 例外必有到期日且 ≤ max_exception_days | V9（CI） |
| I6 | 每个仓库至少被一个 Team 覆盖 | V10（CI） |
| I7 | **Team 成员 ≠ 声明的内容**（成员归 IdP） | 架构约定 + 不写 members 字段 |
| I8 | 执行器不能改 org owner / 自己 / 声明仓 | 身份配置（GitHub App 权限集） |

### 3.3 声明源仓的结构与保护

~~~
platform-access/                      ← 独立仓（平台团队所有）
├── access-map.yaml                  ← 声明（唯一真相）
├── schema/access-map.schema.json    ← schema（校验用）
├── policy/
│   ├── guardrails.yaml               ← 护栏参数（V1–V13 的阈值）
│   └── team-glossary.md              ← 组分层说明（T1–T5 语义）
├── runbooks/
│   ├── onboarding.md                 ← 新人如何拿到权限
│   ├── offboarding.md                ← 离职如何回收
│   └── break-glass.md                ← 应急流程
└── .github/
    ├── CODEOWNERS                    ← ★ 由 org 层规则保护，不由本仓自证
    └── workflows/                    ← PR 校验（validate + plan + apply）
~~~

**保护要求**：

| 要求 | 值 | 为什么 |
|---|---|---|
| 分支保护 | main 禁直推、需 PR、需 ≥2 review | 防单点提权 |
| required reviewers | CODEOWNERS 指定的 platform 团队，**≥2 人** | 双人原则 |
| **禁止自审** | GitHub 原生支持（PR 作者不能批准自己的 PR） | 防自批 |
| 成员 | 只有 platform/security 团队 | 项目开发者**只读** |
| 声明外的写入 | 一律走 break-glass 流程并留审计 | 无后门 |
| CI 必过 | validate + plan 都要绿 | 改坏当场红 |

---

## 4. 架构：三平面与一次变更的时序

### 4.1 三平面

~~~
┌──────────────────── 声明平面（Declarative Plane）────────────────────┐
│  access-map.yaml + policy + CODEOWNERS + workflows                   │
│  ★ 唯一真相；只读给项目开发者；变更必须走 PR                          │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ PR（双人审批 + CI 绿）
                               ▼
┌──────────────────── 控制平面（Control Plane）─────────────────────────┐
│  ① 策略校验（validate-access-map.py：V1–V13）                        │
│  ② 计划生成（plan / matrix / drift 预览）                            │
│  ③ 审批（人：CODEOWNERS 指定的 ≥2 人，不可自审）                      │
│  ④ 门禁（ruleset：谁能合、谁能写声明仓）                              │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ 已批准的 plan
                               ▼
┌──────────────────── 执行平面（Execution Plane）──────────────────────┐
│  执行器（terraform apply / 自研 controller / gh api 脚本）            │
│  ★ 唯一身份（GitHub App installation token），最小权限，幂等          │
└──────────────────────────────┬───────────────────────────────────────┘
                               ▼
                     GitHub 实际状态
                               ▲
                     漂移对账（plan 比对）→ 告警 / 回到声明
~~~

### 4.2 一次权限变更的 12 步

| # | 步 | 谁做 | 产出证据 |
|---|---|---|---|
| 1 | 提出需求（要哪个组、哪个仓、什么角色） | 业务方 | 工单 |
| 2 | 改声明（PR） | platform 团队 | PR diff |
| 3 | CI：跑 validate（V1–V13） | CI | check run |
| 4 | CI：跑 plan，产出差异 | CI | PR comment（差异表） |
| 5 | 人工评审 ≥2 人，禁自审 | CODEOWNERS 团队 | PR approval |
| 6 | 分支保护校验（required checks/reviews） | GitHub | merge 记录 |
| 7 | 合并声明 | GitHub | commit + audit log |
| 8 | 执行器读取**已合并的声明** | 执行器 | — |
| 9 | 执行器幂等写入 GitHub | 执行器 | API 调用记录 |
| 10 | 结果回写（PR comment / commit status） | 执行器 | check run |
| 11 | audit log 记录"谁在何时把哪个 team 授予哪个仓" | GitHub | audit log |
| 12 | 定期对账（drift）确认无手工绕过 | 定时任务 | 漂移报告 |

> ★ **第 8 步的细节**：执行器必须只读**已合并的 main**（或带 commit SHA 的声明），
> 不能读 PR 分支 —— 否则"未审批的声明"被 apply 出去。

### 4.3 三个身份的能力矩阵（★ 安全性的核心表）

| 能力 | 申请人（业务方） | 审批人（platform） | 执行器（App） |
|---|---|---|---|
| 读声明 | ✅ | ✅ | ✅ |
| 写声明 | ❌ | ✅（走 PR） | ❌ |
| 合并声明 PR | ❌ | ✅（且需另一人） | ❌ |
| 改 Team / team↔repo 角色 | ❌ | ❌（由执行器代劳） | ✅ |
| 改 Team 成员 | ❌ | ❌ | ❌（**归 IdP**） |
| 改 ruleset / environment | ❌ | ❌ | ✅（受限集） |
| 改 org owner | ❌ | ❌（仅 owner 本人） | ❌ |
| 改自己的 installation 权限 | ❌ | ❌ | ❌ |
| 写声明仓 | ❌ | ✅ | ❌ |

> ★ **三列都要"能改的只有一列"** —— 权限分散，而不是集中在执行器或审批人身上。

---

## 5. 受管同步服务的五个部件怎么落

| 部件 | 本方案的具体形态 | 落地要点 |
|---|---|---|
| **声明源** | 独立仓 platform-access + access-map.yaml | 写权限只给 platform 团队；保护规则由 org 层配置 |
| **执行器** | Terraform apply（推荐起步）/ 自研 controller（规模化后） | 幂等 + 最小权限 + 不碰成员 |
| **身份** | org 级 GitHub App（installation token） | 权限集最小化；密钥在 KMS；不借人 token |
| **治理** | PR + CODEOWNERS + 双人 + 禁自审 + 例外流程 | 见 §7 护栏清单 |
| **证据** | PR diff / plan 存档 / audit log / 漂移报告 | 见 §8 |

> ★ 概念定义与边界 → [29 文档 §1](./29-concepts-managed-sync-iac-executor.md)。

---

## 6. 执行器选型

| 方案 | 优点 | 缺点 | 起步成本 | 结论 |
|---|---|---|---|---|
| **A. Terraform + github provider** | plan/apply 现成、不依赖 state（可读 API 现况）、社区成熟 | 成员不能管（本来也不该）；对 ruleset 支持有限 | 低 | ✅ **推荐起步** |
| **B. 自研 controller（Go + Octokit）** | 可做持续调谐、可回写结果、贴合 CR Check 技术栈 | 要自己写幂等/重试/限流/审计；多一个常驻高权限进程 | 高 | ⚠️ 规模上来后再上 |
| **C. Atlantis / Terraform Cloud** | PR 里直接看 plan + 审批按钮现成 | 要引入外部服务与账号体系 | 中 | ⚠️ 已有 PR 审批流时**重复** |
| **D. 纯脚本（gh api + jq）** | 零依赖、立刻能跑 | 没有 plan 语义 → 评审看不懂；易手滑 | 极低 | ❌ 只做一次性迁移，**不做长期执行器** |
| **E. Argo CD 直接管 GitHub 权限** | 复用现有控制面 | GitHub Team 不是 CRD；需自研 CRD+controller；等于重造 Crossplane（**已停用**） | 极高 | ❌ 不建议 |

### 6.1 推荐组合（分阶段）

~~~
阶段 1（0–2 周）   声明文件 + validate 脚本 + 手工 apply（人工执行器，带 plan 预览）
阶段 2（2–6 周）   Terraform 化：声明 → .tf → plan -out → 审批 → apply（PR 门禁执行器）
阶段 3（6 周+）    加定期 drift 对账 + 告警（观测）
阶段 4（规模化后）  视需要把执行器换成自研 controller（持续调谐）
~~~

> ★ **不要一上来就自研 controller**。权限对象是静态的、变更频率低（每周几次），
> "PR 触发的一次性执行器 + 每日对账"完全够用，而且**少一个常驻高权限进程 = 少一类事故**。

### 6.2 ★ 执行器绝不碰的三样东西

| 不碰 | 原因 |
|---|---|
| **Team 成员** | 归 IdP 组同步。两个写入者会互相删人（见 [29 文档 §2.2](./29-concepts-managed-sync-iac-executor.md)） |
| **org owner / 成员角色** | 执行器不能改自己的授权边界（E3） |
| **声明仓** | 执行器写声明 = 自己给自己提权 |

---

## 7. 护栏清单

### 7.1 声明源侧

- [ ] 1. 声明仓独立于所有业务项目仓
- [ ] 2. 写权限只给 platform/security 团队，项目开发者只读
- [ ] 3. main 分支禁直推、必须 PR、≥2 review
- [ ] 4. CODEOWNERS 指定审批团队，且**禁止自审**
- [ ] 5. CI 必过：validate（V1–V13）+ plan 差异可读
- [ ] 6. 声明里禁止个人（V7）
- [ ] 7. 声明里禁止出现"谁审我"这类自授权元数据

### 7.2 审批侧

- [ ] 8. 申请人 ≠ 审批人（GitHub 原生禁自审 + 团队规则）
- [ ] 9. 高危变更（admin / break-glass / 执行器权限）需 **≥2 个不同团队**批准
- [ ] 10. 审批人必须能看到 **plan 差异**，不能只看 YAML diff
- [ ] 11. 例外必须走 break-glass 流程，带工单号与到期日

### 7.3 执行器侧

- [ ] 12. 唯一身份（App installation token），不借人 token
- [ ] 13. 权限集最小化：**无** administration:write、**不能**改 owner、**不能**写声明仓
- [ ] 14. 幂等：重复执行无副作用
- [ ] 15. 只读**已合并**的声明（固定 commit SHA 或 main）
- [ ] 16. 失败可回滚（保留上一版 plan 产物）

### 7.4 观测侧

- [ ] 17. 每日 drift 对账：**EXTRA**（声明外权限）→ 高优先级告警
- [ ] 18. 审批团队 **0 人** → 高优先级告警（等于无人审批）
- [ ] 19. 个人直接持有仓库权限（绕过 Team）→ 高优先级告警
- [ ] 20. 每次执行留档：plan 产物、结果、audit log 关联

---

## 8. 证据与漂移

### 8.1 证据链

| 证据 | 回答什么问题 | 存哪 |
|---|---|---|
| **PR diff** | 这次权限改了什么 | Git（声明仓） |
| **plan 产物** | 实际会改什么（与 diff 不同：diff 是意图，plan 是效果） | CI artifacts（保留 ≥1 年） |
| **audit log** | 谁在何时把什么授给了谁 | GitHub audit log → SIEM |
| **执行结果** | apply 成功了吗 | PR comment / commit status |
| **漂移报告** | 现在和声明一致吗 | 定时任务产物 + 告警 |
| **例外台账** | 有哪些临时授权、什么时候到期 | 声明的 exceptions 段 |

### 8.2 漂移信号分级

| 信号 | 级别 | 含义 | 处置 |
|---|---|---|---|
| ★ **EXTRA**（声明外多出的权限） | **P1** | 有人绕过流程手工加了权 | 立即查 audit log，30 分钟内确认 |
| ★ **个人持有仓库权限** | **P1** | 绕过 Team 直接授权 | 同上 |
| ★ **EMPTY**（审批团队 0 人） | **P1** | 审批形同虚设 | 立刻补人 |
| **MISMATCH**（角色不符） | P2 | 权限被放大/缩小 | 当天核对 |
| **OVERSIZE**（超人数上限） | P2 | 范围失控 | 当天核对 |
| **MISSING**（声明有现实无） | P3 | 有人该有的权限没有 | 排查同步链路 |

> ★ **P1 三条都必须能自动告警到人**（不是只写在报告里）。
> 手工改权限这件事本身，就是这套体系要对抗的核心行为。

---

## 9. 与本仓库既有方案的接缝

### 9.1 把"权限平面"加到五层模型里

[18 文档](./18-framework-github-first-gitops.md) 的五层模型是 L1 变更 → L2 门禁 → L3 批准 → L4 交付 → L5 准入。
**声明式权限映射补的是 L0（权限平面）**：

~~~
L0 权限平面   谁能改 / 谁能审 / 谁能批 / 谁能执行   ← 本文（声明 + 护栏 + 证据）
   ↓
L1 变更产生层  PR / branch
L2 门禁判定层  Ruleset + CR Check
L3 批准层      Environment required reviewers（Team）
L4 交付执行层  Argo CD + CD Driver
L5 集群准入层  Gatekeeper / OPA
~~~

> ★ L0 的意义：**L3 的"批准"能不能算数，取决于 L0 定义的审批团队是不是真的存在、是不是真的由人组成。**
> 审批团队 0 人 → L3 直接失效。这就是"空团队陷阱"的层级解释。

### 9.2 其它接缝

| 本方案 | 既有资产 | 关系 |
|---|---|---|
| 权限映射声明 | [org-best-practices.md](../../org-best-practices.md) 的 T1–T5 分层 | **声明源就是那张分层表的可机器化版本** |
| Team → 仓库角色 | [examples/rulesets/](../examples/rulesets/) | ruleset 里的 bypass actor 也应写进声明 |
| Environment 审批人 | [25 文档](./25-github-environments-and-deployment-protection.md) | 审批人必须是 Team，且由声明统一管理 |
| 机器身份 | [07 文档](../07-repository-githubapp.md) | App 的权限集也应进声明（apps[] 段） |
| 对账/漂移 | [gitops-layout/fleet.py](../examples/gitops-layout/fleet.py) | 同一套思路：Git 声明 vs 实际注册（fleet 对账） |
| 执行结果回写 | [20 文档](./20-argocd-webhook-and-notifications.md) | 同款回写通道（commit status / check run） |

---

## 10. 落地顺序（M0–M6，防锁死）

| 阶段 | 目标 | 动作 | 验收标准 |
|---|---|---|---|
| **M0 盘点** | 知道现状 | 导出全部 Team / 成员 / 仓库角色 / 个人授权；对照 AD 组清单 | 有一张"现状表"，并标出所有**个人直接授权** |
| **M1 建声明** | 有唯一真相 | 建独立仓 + access-map.yaml + schema；**先只读** | 声明能完整表达现状（plan 应为"无差异"或差异可解释） |
| **M2 上校验** | 改坏当场红 | 接入 validate（V1–V13）+ plan 差异 comment | 故意写一条非法声明（如 T1 给 admin）→ CI 红 |
| **M3 收口写权限** | 开发者不能改 | 声明仓保护规则收紧；CODEOWNERS + 双人 + 禁自审；项目仓只读 | 非 platform 成员对声明仓无写权限 |
| **M4 接执行器** | 声明能生效 | Terraform 化 / 脚本化 apply；PR 合并后自动执行 | 改一行声明 → 合并 → GitHub 自动生效 |
| **M5 上对账** | 发现绕过 | 每日 drift + 告警（P1 三条） | 手工在 UI 加一个权限 → 24h 内收到 P1 告警 |
| **M6 固化制度** | 变成流程 | 写进 onboarding/offboarding；季度演练 break-glass；纳入审计 | 新人 1 小时内拿到正确权限；离职 4h 内回收 |

> ⚠️ **顺序原则**：**先"能表达现状"（M1），再"能拦住提权"（M3）**。
> 反过来做（先加一堆护栏，声明还没写全）→ 护栏会把正常流程也卡死。

---

## 11. 反模式清单

| # | ❌ 反模式 | 后果 | ✅ 正确做法 |
|---|---|---|---|
| 1 | 声明放在**业务项目仓** | 开发者能改自己的权限 | 独立声明仓，项目只读 |
| 2 | 声明里写**个人** | 绕过 Team 体系，无法审计 | 只写 Team |
| 3 | Terraform 同时管 **Team 成员** | 与 IdP 同步互相删人 | 成员归 IdP，结构归声明 |
| 4 | 用 **org admin token** 当执行器 | 执行器 = 后门 | 专用 App，最小权限 |
| 5 | 没有 plan，**直接 apply** | 评审看不到效果 | plan → 审批 → apply 同一份产物 |
| 6 | 执行器读 **PR 分支**的声明 | 未审批的变更被生效 | 只读已合并的 main |
| 7 | **不巡检**漂移 | 手工提权长期存在 | 每日对账 + P1 告警 |
| 8 | 例外**没有到期日** | 临时授权变永久 | exceptions 段强制 expires（V9） |

---

## 12. 待拍板清单

| # | 事项 | 建议 | 谁拍板 |
|---|---|---|---|
| Q1 | 声明仓放哪（独立 org / 同 org 独立仓 / 私有仓） | **独立 org 或独立仓**，与业务仓物理隔离 | 平台方 |
| Q2 | 声明仓的写权限给谁 | platform 团队 ≤ 5 人，含 1 名安全 | 管理层 |
| Q3 | 执行器用 Terraform 还是自研 controller | **先 Terraform**，规模上来再换 | 架构组 |
| Q4 | 执行器用 App 还是机器账号 | **App**（安装即授权、可回收） | 平台方 |
| Q5 | 是否把 **ruleset / Environment / App 权限**全部纳入声明 | 纳入（单一真相） | 架构组 |
| Q6 | P1 告警接什么（群 / 邮件 / SIEM） | 群 + SIEM 双通道 | SRE |
| Q7 | drift 对账频率 | 每日自动 + 每周人工复核 | 平台方 |
| Q8 | 例外最长有效期 | **≤ 7 天** | 安全团队 |
| Q9 | 谁是"申请人 / 审批人 / 执行器"三个角色的默认归属 | 见 §4.3 矩阵 | 管理层 |
| Q10 | 这套声明是否纳入 Argo CD / GitOps 体系统一管理 | 建议纳入（Git 是唯一真相） | 平台方 |

---

## 相关文档

| 主题 | 文档 |
|---|---|
| ★ **三个概念澄清（受管同步服务 / IaC / 执行器）** | [29-concepts-managed-sync-iac-executor.md](./29-concepts-managed-sync-iac-executor.md) |
| ★ **可落地工件**（声明 + 校验 + 对账 + Terraform） | [../examples/access-mapping/](../examples/access-mapping/) |
| ★ **Org 层权限治理**（组分层、四层访问模型、18 条基线） | [../../org-best-practices.md](../../org-best-practices.md) |
| 五层框架（本文补的是 L0 权限平面） | [18-framework-github-first-gitops.md](./18-framework-github-first-gitops.md) |
| Environment 审批（Team 审批人） | [25-github-environments-and-deployment-protection.md](./25-github-environments-and-deployment-protection.md) |
| Ruleset 下发实例 | [../examples/rulesets/](../examples/rulesets/) |
| fleet 对账（同样的"声明 vs 现实"思路） | [../examples/gitops-layout/fleet.py](../examples/gitops-layout/fleet.py) |
