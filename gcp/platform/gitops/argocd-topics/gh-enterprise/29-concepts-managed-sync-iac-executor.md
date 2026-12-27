# 29 · 三个概念澄清：受管同步服务 / IaC / 执行器

> **直接回答**：
> 「是不是有一个办法叫**声明式的权限映射**？把映射放进一个**独立的受保护的配置库**，
> 避免项目开发者通过修改本项目配置给自己提权。
> 这不是 GitHub 原生配置，需要**受管同步服务**或者 **IaC 执行器**来实现。
> 这三个词到底是什么？」

> **一句话结论**
> ★ 三个词分属**三个不同层次**，混着说必然绕圈：
>
> | 词 | 它是什么层次 | 一句话 |
> |---|---|---|
> | **IaC** | **语言层** | 用代码描述"应该是什么样"，并提供 plan/apply 的收敛语义 |
> | **执行器（Executor）** | **动作层** | 真正去改 GitHub 的那个"手"（进程/服务/人） |
> | **受管同步服务** | **制度层** | 一整套"谁声明、谁批准、谁执行、谁监督"的安排 |
>
> ★ 关系是：**受管同步服务 ⊃ 执行器**，**执行器读的是 IaC 声明**。
> 「用 IaC 声明 + 一个执行器 + 一套受管流程」= 声明式权限映射。

---

## 目录

| 章节 | 内容 |
|---|---|
| [0](#0-为什么这三个词特别容易混) | 为什么容易混：一个词在三个语境里的三种意思 |
| [1](#1-概念一受管同步服务-managed-sync-service) | 概念一：受管同步服务 |
| [2](#2-概念二iac-infrastructure-as-code) | 概念二：IaC |
| [3](#3-概念三执行器-executor) | 概念三：执行器 |
| [4](#4-三者的关系) | 三者的关系 + 统一心智模型 |
| [5](#5-术语速查表) | 术语速查表 |
| [6](#6-常见误解-qa) | 常见误解（Q&A 8 条） |
| [7](#7-相关文档) | 相关文档 |

---

## 0. 为什么这三个词特别容易混

同一个词，在三个不同语境里指三样东西，是这类讨论最大的成本来源：

| 词 | 在 IaC 圈 | 在 K8s/Argo 圈 | 在"权限治理"圈 |
|---|---|---|---|
| **同步 / Sync** | 收敛（reconcile） | Argo CD 把 Git 同步到集群 | IdP 组 → GitHub Team 的成员同步 |
| **执行 / Apply** | plan → apply | 一次同步操作 | 一次权限授予 |
| **声明 / Manifest** | 期望状态 | Application / ApplicationSet CRD | 权限映射表（access-map.yaml） |

★ **本文的规矩**：讲权限治理时，
「**同步**」= 让 GitHub 上的权限状态**收敛**到声明；
「**成员同步**」特指 IdP → Team 的成员名单同步；
「**执行**」= 一次具体的写操作。

---

## 1. 概念一：受管同步服务（Managed Sync Service）

### 1.1 定义

> **受管同步服务** = 把"组织的权限状态"当成**受管的期望状态**来运营的**一整套安排**（安排 > 进程）。

它不是一个 GitHub 官方功能名，也不是某个必须常驻的进程。
它由 5 个部件组成，缺一个这套体系就会漏：

| # | 部件 | 是什么 | 缺了会怎样 |
|---|---|---|---|
| 1 | **声明源**（declaration source） | 受保护的独立配置仓，存权限映射声明 | 没有唯一真相 → 又回到手工点鼠标 |
| 2 | **执行器**（executor） | 把声明写进 GitHub 的那个"手"（见 §3） | 声明只是文档，不会生效 |
| 3 | **身份**（identity） | 执行器用的凭据（GitHub App / 机器账号） | 用人的 PAT → 人离职即失效、权限过大 |
| 4 | **治理**（governance） | 谁能改声明、怎么审批、例外流程 | 开发者能改自己的权限 → 白干 |
| 5 | **证据**（evidence） | plan 存档、audit log、漂移报告 | 出事查不到 → 合规不过 |

★ **受管 vs 非管**的区别就一句话：

| | 非受管 | 受管 |
|---|---|---|
| 权限在哪 | 在 200 个管理员的手里 | 在**一份声明**里 |
| 谁改 | 谁有 admin 谁能改 | **只有声明仓的写者**能改，且要审批 |
| 怎么知道现状 | 没人知道 | **plan + drift 报告**随时可算 |
| 离职 | 手工清理，常漏 | 撤 AD 组 → 自动回收 |
| 事故复盘 | 靠回忆 | 靠 audit log + plan 存档 |

### 1.2 它**不是**什么（四个常见误解）

| 误解 | 为什么不对 |
|---|---|
| ❌ "受管同步服务 = GitHub 的某个功能" | GitHub **没有**这个功能。GitHub 只有成员同步（IdP → Team）和 REST API。**声明式映射要自己建** |
| ❌ "受管同步服务 = 一个常驻的同步服务" | 它可以是**一次性任务**（每次 PR 合并后跑一次 apply），也可以是常驻控制器。**"受管"说的是制度，不是进程形态** |
| ❌ "受管同步服务 = IdP 组同步" | IdP 组同步只管**成员名单**；受管同步服务管的是**权限结构**（哪些 Team、什么角色、哪些规则、哪些环境、哪些机器身份）。两者是**互补**，不是替代 |
| ❌ "受管同步服务 = 权限越大越安全" | 恰恰相反：它把权限**收敛到一个可审计的文件**里，减少"谁能改"的自由度 |

### 1.3 ★ 三个"同步"必须分清

| 谁 → 谁 | 同步什么 | 谁是权威 | 出问题时的现象 |
|---|---|---|---|
| **AD 组 → GitHub Team（成员）** | 谁在这个 Team 里 | AD | 加了组但团队里没人 / 人还在但组撤了 |
| **声明 → GitHub（权限结构）** | Team 存在吗、在哪些仓库上是什么角色、ruleset/environment 怎么配 | **声明文件** | 有人手工加了权限（drift = EXTRA） |
| **Git → 集群（Argo CD）** | K8s 资源 | Git 仓库 | Application OutOfSync |

> ★ **第 1 行和第 2 行必须是两个不同的写入者**。
> 同一个对象（Team 的成员列表）被两个东西写，就会互相覆盖 —— 这是 §2.2 里
> "两个写入者抢同一个对象"问题的根源，也是本方案里
> **"Terraform 不碰 team members"** 这条边界的由来。

### 1.4 受管同步服务和"官方能力"的分工

| 能力 | 谁能做 | 管什么 | 我们要不要自建 |
|---|---|---|---|
| IdP → Team 成员同步 | GitHub/IdP 原生 | 成员名单 | ❌ 用现成的（别自建） |
| Team → 仓库角色 | **要自建**（声明 + 执行器） | 权限结构 | ✅ 本方案 |
| Ruleset 下发 | **要自建**（或用现成脚本） | 合并门禁 | ✅ 已有 [examples/rulesets/](../examples/rulesets/) |
| Environment 保护 | **要自建** | 部署审批 | ✅ 本方案 |
| 审计与漂移 | **要自建** | 证据 | ✅ 本方案 |

---

## 2. 概念二：IaC（Infrastructure as Code）

### 2.1 定义与三个关键性质

> **IaC = 用代码描述"应该是什么样"，并用工具把现实收敛到描述的状态。**

| 性质 | 含义 | 在权限场景里的体现 |
|---|---|---|
| **声明式** | 你写"要什么"，不写"怎么做" | 写"team X 在 repo Y 上是 write"，不写"调用 API 给 team X 加权限" |
| **收敛 / 调谐**（reconcile） | 反复比较"实际"与"期望"，消除差异 | 跑一次就把现实拉回声明；现实被人改了，下次又被拉回 |
| **幂等** | 重复执行结果一致 | apply 两次 == apply 一次（副作用为 0） |

★ **声明式 vs 命令式**（这是 IaC 的全部意义）：

~~~bash
# ❌ 命令式：只管"加"，不管"删"。人手加过一次的权限，永远删不掉
gh api -X PUT repos/O/R/collaborators/zhangsan -f permission=push

# ✅ 声明式：写"期望"，没写到的 = 不该有
# teams:
#   - slug: gcp-projectid-dev
#     repos: [gcp-projectid-apps]
#     role: write
# → 声明里没有的人/权限，执行器会**移掉**
~~~

> ★ **一句话**：命令式记录"我做了什么"，声明式记录"世界应该是什么样"。
> 治理要的是后者 —— 因为"世界应该是什么样"可以被**评审**，"我做了什么"只能被**解释**。

### 2.2 state（状态）是 IaC 的软肋

Terraform 类工具有一个专门的 state 文件，记录"我上次把什么改成了什么"。

| 问题 | 说明 | 权限场景里的表现 |
|---|---|---|
| **状态漂移** | state 说 A，现实是 B | 执行器以为 A 是"我设的"，实际是别人改的 |
| **状态丢失** | state 没了 | 下次 apply 会"重建"，可能覆盖别人的手工改动 |
| **状态含敏感信息** | state 里可能有凭据 | state 放错地方 = 凭据泄漏 |
| **并发冲突** | 两个 apply 同时跑 | 后者覆盖前者 |

> ★ **权限场景的一个好特性**：GitHub 的 Team / repo 权限**可以直接从 API 读出当前状态**，
> 所以**不需要依赖 state** —— 用"每次从 API 读现状 + 和声明比对"的方式，
> 天然免疫 state 漂移。
> 这也是 [examples/access-mapping/render-access-map.py](../examples/access-mapping/render-access-map.py)
> 的 plan 命令做的事。

### 2.3 plan / apply 是 IaC 的 UX 灵魂

| 步骤 | 干什么 | 治理价值 |
|---|---|---|
| **plan** | 算出"实际 → 期望"的差异，**但不执行** | ★ **审批人看的就是这份 diff**。没有 plan，就没有"先看后批" |
| **apply** | 执行差异 | 用 plan 的产物 apply，保证"批的和执行的是同一份" |

> ★ **这是 IaC 唯一不可替代的地方**。
> 一个只会写不会 plan 的脚本（"把 team X 加到 repo Y"）**无法被安全评审** ——
> 评审者看不到"它还会做什么"。
> 所以做声明式权限映射时，**plan 能力是硬要求**，不是加分项。

### 2.4 IaC 家族谱系（按"状态存哪"分）

| 家族 | 例子 | 状态存哪 | 怎么收敛 | 适合什么 |
|---|---|---|---|---|
| **Terraform 类** | Terraform / OpenTofu / Pulumi | **state 文件** | plan → apply（一次性） | 静态资源：云资源、**GitHub org 设置** |
| **控制器类** | Crossplane / Argo CD / K8s Operator | **目标系统自身就是状态**（API server） | reconcile 循环（持续） | 持续收敛：K8s 资源、任意"外部资源 CRD 化"的场景 |
| **推送类** | Ansible / Puppet / Chef | 无（或很弱） | push（一次性） | 配置分发 |
| **GitOps 类** | Argo CD / Flux | **Git 就是状态** | 控制器读 Git → 收敛 | K8s；也包括"Git 是唯一真相"的通用模式 |

★ **本仓库的现状**：
- Crossplane **已停用**（见 [00-architecture-no-crossplane.md](../00-architecture-no-crossplane.md)）；
- Argo CD = **控制器类**（持续收敛，状态在 K8s API）；
- Ruleset 下发 = **Terraform 类思路的一次性执行**（[examples/rulesets/apply-rulesets.sh](../examples/rulesets/apply-rulesets.sh)）；
- **权限映射 = 介于两者之间**：资源是静态的（Team/角色/规则），但需要**持续对账**（人会在 UI 上乱改）。
  → 结论：**"一次性 apply + 定期 plan 对账"** 比"常驻控制器" 更划算（见 28 文档 §6）。

### 2.5 "GitOps 算不算 IaC？"

**算，但形态不同**：

| | Terraform | GitOps |
|---|---|---|
| 声明放哪 | .tf 文件（本地/私有仓） | **Git 仓库**（有 PR、有 CODEOWNERS、有 review） |
| 变更怎么审 | plan 输出 + 人看 | **PR diff + reviewer + 分支保护** |
| 谁执行 | 人 / CI | **控制器**（Argo CD / Flux / 你的执行器） |
| 状态 | state 文件 | Git 仓库（声明）+ 目标系统（实际） |

> ★ **GitOps 把 IaC 的"审批"这一环做得比 Terraform 更完整**（因为 PR 天然带 review 与审计）。
> 所以"声明式权限映射"最省事的形态往往是：
> **access-map.yaml（Git）+ PR 审批 + CI 里跑 plan/apply**。

---

## 3. 概念三：执行器（Executor）

### 3.1 定义

> **执行器 = 把"声明"变成"现实"的那个动作载体**（一个进程、一个服务，或者一个人）。

它只做一件事：**拿着声明，用某个身份，去改目标系统**。

★ 它**不**做三件事（这三条是安全性的全部来源）：

| 不做 | 为什么不做 |
|---|---|
| **不判断声明该不该被接受** | 那是策略/审批层的职责。执行器一旦有权否决，它就有了"沉默地拒绝提权"的能力 |
| **不决定谁是权威** | 权威是声明文件，不是执行器的配置 |
| **不扩大自己的权限** | 执行器不能修改自己的授权边界（否则它就是个后门） |

### 3.2 五种形态

| 形态 | 触发方式 | 幂等靠什么 | 典型例子 | 适合权限场景吗 |
|---|---|---|---|---|
| **一次性执行器**（one-shot） | 人/CI 触发，跑完退出 | 目标 API 幂等 | terraform apply、apply-rulesets.sh | ✅ **推荐**：成本低、行为可预测、plan/apply 好做 |
| **调谐器**（reconciler / controller） | 事件 + 周期循环 | 天然（每次都往期望态推） | Argo CD、K8s Operator | ⚠️ 可行但重：权限对象不是 CRD，没有天然的 watch 语义 |
| **事件驱动执行器** | webhook | 自己要去重/幂等 | GitHub App（CR Check） | ⚠️ 适合"通知"，不适合"改权限"（事件会丢、会重） |
| **门禁执行器** | PR | —— | Atlantis、GHES 自身的合并门禁 | ✅ **推荐**：把 apply 绑在 PR 上 |
| **人工执行器** | 人 | —— | break-glass 现场操作 | ✅ **只用于应急**，且必须留审计 |

### 3.3 ★ 执行器的四条铁律

| # | 铁律 | 违反的后果 |
|---|---|---|
| **E1 唯一身份** | 执行器只用一个身份，不借用任何人的 token | 责任无法归因；离职即失效 |
| **E2 幂等** | 重复执行不产生额外副作用 | 网络抖动 → 半成品状态；重试 → 权限叠加 |
| **E3 最小权限** | 只能改声明里会出现的东西；**不能**改 org owner / 自己的权限 / 声明仓 | 执行器 = 提权后门 |
| **E4 可观测 + 可回滚** | 每次执行留下 plan、结果、审计记录；失败能退回 | 事故无法复盘；无法回滚 |

> ★ **E3 展开说**（这是最容易被忽略的一条）：
> 一个"什么都能改"的执行器（org admin token）意味着：
> **只要有人能改声明文件 + 拿到执行器的一次调用，就能直接给自己 org owner。**
> 所以执行器身份应该：
> - 能改 Team、能改 team↔repo 关系、能改 ruleset/environment；
> - **不能**改 org owner、**不能**改自己的 installation 权限、**不能**写声明仓。

### 3.4 执行器 ≠ 决策者（最容易混的一对）

| | 决策者 | 执行器 |
|---|---|---|
| 回答的问题 | "这件事**该不该**做？" | "这件事**怎么做**？" |
| 谁是 | 审批人 / 策略引擎 / 校验器 | 脚本 / 控制器 / CI |
| 输入 | 声明 + 上下文 | **已批准的**声明 |
| 输出 | 批准 / 拒绝 / 打回 | 一次或多次写操作 |
| 错了会怎样 | 拒绝了不该拒的（效率问题） | 批错了也照样执行（**安全问题**） |

> ★ 所以一个安全的权限流水线**必须**把两者拆成**不同身份**：
> 审批人 ≠ 执行器 ≠ 申请人。
> 本方案里：validate-access-map.py（策略）+ PR review（审批）+ 执行器（动作）三者分离。

### 3.5 与本仓库既有角色对照

| 本仓库里的东西 | 它是执行器吗 | 是哪种 | 备注 |
|---|---|---|---|
| **Argo CD** | ✅ | 调谐器 | 从 Git 收敛到 K8s |
| **CD Driver** | ✅ | 一次性/触发器 | 只"按下同步按钮"，不判断该不该同步（见 [23-cd-driver-and-argocd-api-sync.md](./23-cd-driver-and-argocd-api-sync.md)） |
| **CR Check** | ❌ | 裁判 | 写 check run，但不写权限 |
| **apply-rulesets.sh** | ✅ | 一次性 | 下发 ruleset JSON（已有 plan/dry-run 语义） |
| **AD 组 → Team 同步** | ✅ | 官方内置（事件+周期） | 只管成员，不管权限结构 |

---

## 4. 三者的关系

### 4.1 关系图

~~~
┌────────────────────────────────────────────────────────────────────┐
│  受管同步服务（制度层）                                             │
│   声明源 · 治理 · 证据 · 例外流程 · 责任人                          │
│   ┌──────────────────────────────────────────────────────────┐     │
│   │  声明（IaC 语言层）                                       │     │
│   │  access-map.yaml  —— "世界应该是什么样"                   │     │
│   │      │                                                  │     │
│   │      ├─▶ 策略校验（V1–V13）  ← 决策者的一部分              │     │
│   │      │        ↓ 批准                                      │     │
│   │      └─▶ 执行器（动作层）  ← 用唯一身份写 GitHub           │     │
│   │               ↓                                            │     │
│   │           实际状态（GitHub）                                │     │
│   │               ↑                                            │     │
│   │           漂移对账（plan/drift）← 证据                     │     │
│   └──────────────────────────────────────────────────────────┘     │
└────────────────────────────────────────────────────────────────────┘
~~~

### 4.2 ★ 统一心智模型（所有"声明式"系统都是这 6 步）

~~~
声明 ──▶ 计划 ──▶ 审批 ──▶ 执行 ──▶ 观测 ──▶ 漂移
(data)   (diff)   (人/人+机器) (apply) (报告)   (回环到声明)
~~~

| 步 | 权限场景的具体形态 | 缺了会怎样 |
|---|---|---|
| **声明** | access-map.yaml | 没有唯一真相 |
| **计划** | plan / matrix / drift 输出 | 批了也看不懂它要干什么 |
| **审批** | PR + CODEOWNERS + 双人 + 禁自审 | 开发者自己给自己批 |
| **执行** | Terraform apply / controller | 声明不生效 |
| **观测** | audit log + 同步结果回写 | 不知道成功没成功 |
| **漂移** | 定期 plan 对账 | 有人手工改了没人知道 |

### 4.3 一个例子走一遍（把 gcp-projectid-dev 加到 gcp-projectid-apps）

~~~
① 声明   dev/platform 提 PR，access-map.yaml 里加一行：
           repos: [gcp-projectid-apps, gcp-projectid-infra]

② 计划   CI 跑 validate-access-map.py（策略）+ render-access-map.py matrix（差异）
           → 产出"dev team 将获得 apps 仓 write 权"的 diff

③ 审批   PR 需要 CODEOWNERS 指定的 platform 团队 2 人批准；
           ★ 申请人不能是 approver 之一（防自批）

④ 执行   CI 或流水线跑执行器（terraform apply / 自研 controller），
         用 org-level GitHub App 的 installation token，
         ★ 该 App 没有 administration:write、不能改 owner

⑤ 观测   执行结果回写 PR（comment / check），
         audit log 留下"谁在什么时候把哪个 team 加到了哪个仓库"

⑥ 漂移   每天/每周跑 render-access-map.py plan：
         若有人手工把 dev team 加到了别的仓库 → 报 ★ EXTRA → 告警
~~~

---

## 5. 术语速查表

| 词 | 英文 | 一句话 |
|---|---|---|
| 声明 | declaration / desired state | "应该是什么样" |
| 收敛 | reconcile / converge | 把实际拉向期望，反复执行 |
| 调谐器 | reconciler / controller | 持续做收敛的程序 |
| 执行器 | executor | 动手改目标系统的那只手 |
| 计划 | plan / diff | 执行前的差异预览 |
| 应用 | apply | 执行差异 |
| 状态 | state | 上次改成了什么（Terraform 的账本） |
| 幂等 | idempotent | 重复执行结果一致 |
| 漂移 | drift | 实际与期望不一致 |
| 对账 | reconciliation check | 定期比对实际与期望 |
| 声明源 | source of truth | 唯一真相所在的文件/仓 |
| 受管 | managed | 有制度护栏：谁能改、怎么批、谁监督 |
| 策略检查 | policy validation | 判断"这份声明允不允许" |
| 审批 | approval / review | 人对变更的放行 |
| 门禁 | gate | 不满足条件就不许继续 |
| 双人原则 | two-person rule | 关键操作需要两个不同的人 |
| 自审禁止 | no self-approval | 申请人不能审自己的变更 |
| 最小权限 | least privilege | 权限刚好够用，不多给 |
| 提权 | privilege escalation | 拿到本不该有的更高权限 |
| 后门 | backdoor | 绕过正常流程的隐藏通道 |
| 例外 | exception / break-glass | 有时限、有审批的临时放行 |
| 证据 | evidence / audit trail | 能证明"谁在何时做了什么" |
| 机器身份 | machine identity | 不属于任何人的自动化身份（App/机器账号） |
| 写入者 | writer | 对某个对象有写权限的主体 |
| 单一写入者 | single writer | 一个对象只能有一个写入者 |
| 授权边界 | authorization boundary | 执行器能碰的范围 |
| 撤销 | revoke | 收回权限（离职/撤组） |

---

## 6. 常见误解（Q&A）

**Q1：有了 Terraform，还需要"受管同步服务"吗？**
需要。Terraform 只解决"怎么改"；"谁能改声明、谁批、怎么防自审、怎么发现有人绕过声明手工改"，
是受管同步服务的事。**只有 Terraform 没有护栏 = 有个能提权的脚本。**

**Q2：IdP 组同步是不是就是受管同步服务？**
不是。IdP 组同步管**成员**（谁在队里），而且它是 GitHub 内置的；
受管同步服务管**结构**（队与仓库的关系、ruleset、环境、机器身份）并提供护栏。
两者应该**并存**：成员归 IdP，结构归声明。

**Q3：能不能让 Terraform 也管成员（github_team_members）？**
**不能**（除非你放弃 IdP 组同步）。两个写入者管同一份成员名单 → 互相覆盖。
二选一，并写进文档。

**Q4：执行器可以是常驻服务吗？**
可以，但先问"为什么要常驻"。
权限对象是**静态**的（Team/角色/规则），用"PR 合并后跑一次 + 每天对账一次"就够；
常驻控制器会带来：多一个要运维的进程、多一份高权限凭据、多一类故障模式。

**Q5：terraform apply 不就够了吗，为什么要 plan？**
apply 也能输出差异，但它**执行与评审不是同一份东西**：
评审通过后世界可能已经变了。正确姿势是 plan -out=tfplan → 审批 → apply tfplan。

**Q6：谁来写 access-map.yaml？**
只有**平台/安全团队**（对应 org owner 或一个专职 Team）。项目开发者**只读**。
这正是"独立受保护的配置库"的意义。

**Q7：Argo CD 能不能直接管 GitHub 权限？**
不能直接。Argo CD 管的是 **K8s CRD**；GitHub 的 Team 不是 CRD。
要用 Argo CD 管，需要一个"GitHub 权限 CRD + controller"（类似 Crossplane，但本仓库已停用 Crossplane 路线）——
成本远高于"Terraform apply + 定期对账"。

**Q8：这套东西是不是过度设计？小团队用不上。**
如果只有 2–3 个人、1 个仓库，**不需要**：直接用 Team + CODEOWNERS + 保护分支就够了。
声明式映射的价值在**规模**（团队多、仓库多、变更频繁）和**合规**（要证明"谁在何时被授了什么权"）。

---

## 7. 相关文档

| 主题 | 文档 |
|---|---|
| ★ **声明式权限映射的完整方案**（威胁模型、数据模型、落地顺序） | [28-declarative-access-mapping.md](./28-declarative-access-mapping.md) |
| ★ **可落地工件**（access-map.yaml + 校验 + 对账 + Terraform） | [../examples/access-mapping/](../examples/access-mapping/) |
| Org 层权限治理（组分层、四层访问模型、18 条基线） | [../../org-best-practices.md](../../org-best-practices.md) |
| CD Driver（另一种执行器：触发型） | [23-cd-driver-and-argocd-api-sync.md](./23-cd-driver-and-argocd-api-sync.md) |
| Argo CD 的调谐模型（五层框架） | [18-framework-github-first-gitops.md](./18-framework-github-first-gitops.md) |
| Ruleset 下发（已有 plan/dry-run 的执行器实例） | [../examples/rulesets/apply-rulesets.sh](../examples/rulesets/apply-rulesets.sh) · [../git-apps/16-ruleset-install-runbook.md](../git-apps/16-ruleset-install-runbook.md) |
| 跨云控制器为什么被停用（Crossplane 教训） | [../00-architecture-no-crossplane.md](../00-architecture-no-crossplane.md) |
