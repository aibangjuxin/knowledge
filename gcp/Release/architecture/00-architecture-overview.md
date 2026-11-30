---
title: 00 · 架构总纲：GitHub-first GitOps 控制面
created: 2026-11-30
type: architecture
status: current
---

# 00 · 架构总纲

> **一句话结论**
>
> ★ 我们要建的不是"CI 流水线 + 部署脚本"，而是**一个以 GitHub 为总线、
> 以 Argo CD 为执行器的企业控制面**。
> GitHub 负责**记账**（谁能改、合没合、部署成没成），
> Argo CD 负责**动手**（把 Git 里的期望变成集群里的现实），
> 自研 GitHub App 负责**裁判**（这个变更合不合规）。

---

## 1. 出发点：把诉求翻译成硬事实

原始诉求里有几句话是互相咬合的。把它们翻译成**必须同时成立的前提**，
后面所有设计都是从这几条推出来的。

| # | 诉求原话 | 翻译成硬事实 | 对应概念 |
|---|---|---|---|
| **C1** | 「GitHub 作为用户的唯一输入源」 | GitHub 上必须存在**机器可读的状态**（check / status / environment / deployment），否则下游无法被"触发" | Check Run、Deployment |
| **C2** | 「不想让 action 放在开放的 GitHub 上」 | 所有 CI 检查必须**下沉到 GitHub 原生规则**或**上浮到自研 App**；**没有 runner 就没有 workflow** | Ruleset + GitHub App |
| ★ | **已定（Q1）** | **Actions 完全禁用**——没有 workflow 引擎、没有托管 runner、没有 `GITHUB_TOKEN` 自动注入 | CI 运行时 = 自研 GitHub App + Cloud Build |
| **C3** | 「生产环境合并必须有一个 CR 确认：可执行 + 已批准 + 在维护窗口内」 | 判定必须产出 **GitHub 上可被 ruleset 引用的一等公民**（required status check 的 context 名） | Check Run + `required_status_checks` |
| **C4** | 「用 Argo CD 作为 control plane / 控制面板」 | 需要一个**能把期望状态渲染出来并 apply 到集群**的执行器，且状态要能回给人看 | Application / ApplicationSet / AppProject |
| **C5** | 「CR Check 可以暂时忽略，但必须知道有这回事」 | 企业特有的一层**外部系统判定**，必须与 GitHub 侧的门禁**接得上** | CR 平台客户端 |
| **C6** | 「以后可能做 CWE 自动修复」 | 校验层必须与**执行层解耦**，才能在中间插入"改代码 → 再提交"的环节 | 服务分层 |

> ⚠️ **C2 和 C3 咬在一起，这是整个架构最关键的一处咬合。**
>
> **required status check 必须由某个"能在 GitHub 上写 check"的实体产出。**
> 如果 Actions 被禁，这个实体就**只能是我们自己的 GitHub App**。
>
> 也就是说：**CR Check 不只是"判官"，它同时是整个无 Actions 体系的 CI 运行时。**

---

## 2. 五层模型：整条链路怎么切

```
┌──────────────────────────────────────────────────────────────┐
│ L1 变更产生层  GitHub PR / branch / tag                       │
│    人改 YAML → push → 开 PR                                  │
└───────────────┬──────────────────────────────────────────────┘
                │ (push / pull_request 事件)
                ▼
┌──────────────────────────────────────────────────────────────┐
│ L2 门禁判定层  "合不合规"                                    │
│    ① GitHub Ruleset 原生规则（服务端执行，无 runner）          │
│    ② CI Test（自研 App → Cloud Build → 回写 check）           │
│    ③ CR Check（自研 App → 查 CR 平台 → 回写 check）           │
│    ④ Argo CD 侧静态校验（渲染失败 = 同步失败）                │
└───────────────┬──────────────────────────────────────────────┘
                │ (check run / status / mergeable 状态)
                ▼
┌──────────────────────────────────────────────────────────────┐
│ L3 批准层  "批不批"                                           │
│    ① required reviews（人）                                   │
│    ② CR 平台状态（Approved / Implement + 在维护窗口内）        │
│    ③ GitHub Environment 部署保护（environment required reviewers）│
│    ④ merge queue（批量合并前再验一次）                        │
└───────────────┬──────────────────────────────────────────────┘
                │ (merge 事件 / deployment 事件 / 手动 approve)
                ▼
┌──────────────────────────────────────────────────────────────┐
│ L4 交付执行层  "谁来执行"                                      │
│    ① GitHub webhook → Argo CD /api/webhook（refresh，不执行）  │
│    ② CD Driver（自研）→ Argo CD API（执行同步）                │
│    ③ Argo CD 自动收敛（automated.enabled）                    │
│    ④ 同步窗口 / sync wave / hook 决定顺序与放行                │
└───────────────┬──────────────────────────────────────────────┘
                │ (apply 到集群)
                ▼
┌──────────────────────────────────────────────────────────────┐
│ L5 集群准入层  "集群允不允许"                                   │
│    Gatekeeper / GKE Policy Controller / OPA Admission          │
└──────────────────────────────────────────────────────────────┘
```

### 2.1 每层的职责边界

| 层 | 只负责 | **明确不负责** | 失败时的表现 |
|---|---|---|---|
| L1 变更产生 | 产生一个**可被追溯到人**的变更 | 不判断合规 | 没有 PR 就没东西可判 |
| L2 门禁判定 | 判定**规则**层面的合规 | 不批准、不部署 | check 失败 → merge 按钮变灰 |
| L3 批准 | 判定**授权**层面的放行 | 不执行 | 合并被阻止 / 部署被挂起 |
| L4 交付执行 | 把 Git 的**期望**变成集群的**现实** | 不判断合不合规 | Application 停在 OutOfSync / OperationFailed |
| L5 集群准入 | 判定**资源**能否写入集群 | 不管流程 | 同步报 403，Argo CD 显示 degraded |

### 2.2 为什么必须是"五层"而不是"两层"

"GitHub 门禁 + Argo CD 部署"这个两层直觉方案有 **3 个结构性缺陷**：

| 缺陷 | 说明 | 五层怎么解 |
|---|---|---|
| **门禁和批准混在一起** | "格式不对"和"没人批"是两种完全不同的拒绝 | L2 判规则、L3 判授权，失败信息可分别定位 |
| **没有"排队"** | 10 个人同时改同一个集群，Argo CD 会并发同步、互相打架 | L3 的 merge queue + L4 的 sync window |
| **执行结果回不去** | 部署失败了，GitHub 上看不到 → 只能人肉去 Argo CD UI 查 | L4 的 Notifications `service.github` 把结果写回 commit / check / deployment |

> ★ 第三条是**闭环的关键**：没有回写，GitHub 上永远看不到"这次到底部署成功没有"，
> "所有 trigger 都走 GitHub" 就只是一句口号。

---

## 3. 三个身份、三个 GitHub App：不要混用

这是整套方案里**最容易出事、也最容易被讲错**的一处。

| App | 权限 | 干什么 | **不干什么** |
|---|---|---|---|
| **CR Check** | `Checks: Write`、`Pull requests: Read`、`Statuses: Write` | ★ **判定合规**，写 check run | 不碰 deployment、不读集群、不写代码 |
| **CI Test**（触发 + 回写，判定在 Cloud Build） | `Checks: Write`、`Statuses: Write`、`Pull requests: Read`、`Contents: Read` | ★ **CI 运行时**：收 webhook → 触发 Cloud Build → 回写 check run | 不查 CR 平台、不改代码 |
| **CI Trigger**（薄层触发器） | 同上（**建议与 CI Test 合并为一个 App**） | 收事件 → 触发 build → 兜底补写失败 check | ★ **不做判定**（判定在 Cloud Build 里） |
| **Argo CD（读代码）** | `Contents: Read` | 拉 manifests | **不写 check** |
| **Argo CD Notifications** | `Commit statuses: Write`、`Deployments: Write`、`Checks: Write`、`Pull requests: Write` | ★ **回写执行结果** | **不判定合规** |

> ★ **一条铁律**：**写 check 的**和**执行部署的**必须不是同一个 App。
> 否则就是"自己给自己发合格证"。
> CR Check / CI Test 只判合规，Argo CD 只执行。

**为什么 Notifications 要单独一个 App？**
因为它需要 `Deployments: Write` 和 `Commit statuses: Write`，
而 CR Check 只需要 `Checks: Write`。
**权限越小，攻击面越小**；把"判定"和"播报"混在一个 App 里，
等于给裁判发了一张"发合格证"的权限。

---

## 4. 身份与鉴权：GitHub App 是怎么"说话"的

### 4.1 GitHub 上的三种"机器人"

| 你看到的名字 | 真实身份 | 权限授予方式 | 凭据 | 事件推送 |
|---|---|---|---|---|
| 被加进 collaborator 的 `pull-report-bot` | **bot user**（一个真实人账号） | 邀请 + 给 role | PAT / SSH Key | ❌ 只能轮询 |
| `my-app[bot]`（出现在 Settings → Apps） | ★ **GitHub App** | Install App + 勾 permission | **installation token** | ✅ webhook |
| `github-actions[bot]` | Actions 内置身份 | 平台自带，无需授权 | workflow 注入的 `GITHUB_TOKEN` | — |

> **一句话区分法**：名字**不带方括号**、能在 Collaborators 里被邀请 → bot user；
> 名字**带 `[bot]` 且在 Settings → Apps 里** → GitHub App。

### 4.2 GitHub App 的三块组成

```
┌─────────────────────────────────────────────────────────┐
│ ① GitHub 上的注册配置（App 的"身份档案"）                  │
│    App ID / Client ID / 权限声明 / 事件订阅 / Webhook URL   │
├─────────────────────────────────────────────────────────┤
│ ② Private Key（RSA 私钥，GitHub 生成给你）                │
│    → 用它签 JWT，向 GitHub 换 Installation Access Token    │
├─────────────────────────────────────────────────────────┤
│ ③ Installation（安装实例）★真正的"授权边界"★              │
│    装到哪个组织 / 哪些仓库 / 每个组织下独立的 installation_id │
└─────────────────────────────────────────────────────────┘
```

> **关键理解**：App 是**身份**，Installation 是**这个身份在哪个组织下能碰哪些仓库**。

### 4.3 三步握手（GitHub App 换 token）

```
① App 私钥(PEM) + App ID ──签 JWT(RS256, exp≤10min)──▶
② POST /app/installations/{installation_id}/access_tokens (带 JWT)
   ◀── installation_access_token (ghs_xxx, 1h 有效)
③ 用 ghs_xxx 调 API ──▶ 身份 = my-app[bot]
```

三个关键点：

1. **JWT 只证明"我是这个 App"，不携带仓库权限。**
2. installation token 的权限 = **安装时勾的 permission ∩ 仓库当前的分支/环境限制**。
   所以"App 申请 `contents: write`" ≠ "一定能 push"。
3. **token 1 小时过期** → 客户端要么缓存续期，要么每次现签
   （Go 侧用 `ghinstallation` 库自动续期）。

---

## 5. 整条链路的全景图

```mermaid
flowchart TD
    subgraph GH["GitHub Enterprise Server · 唯一总线"]
        PR["开发者提交 YAML 变更 · 开 PR"]
        RS["Ruleset · 服务端门禁<br/>required_status_checks"]
        CRK["CR Check · check run<br/>cr/prod-validation"]
        CIK["CI Test · check run<br/>yaml/script/manifest"]
        REV["人类 Review + Approve"]
        ENVD["Environment 部署保护"]
        DEP["Deployment / commit status<br/>部署结果回写"]
        ARGO["Argo CD /api/webhook"]
        MRG["合并后的 push"]
    end

    subgraph SVC["自研服务层"]
        APP["CR Check (Go)<br/>验签→去重→入队→判定"]
        CBP["Cloud Build<br/>跑 CI 校验"]
    end

    subgraph EXT["外部系统"]
        CRP["CR 变更单平台<br/>Approved/Implement + 有效期"]
    end

    subgraph CD["Argo CD · 执行器"]
        ASET["ApplicationSet"]
        APPD["Application"]
        POL["AppProject · syncWindows"]
        NOTIF["Notifications service.github"]
    end

    subgraph CLU["目标集群"]
        K8S["Kubernetes"]
        GATE["Gatekeeper 准入"]
    end

    PR --> CRK
    PR --> CIK
    PR --> RS
    CRK -.查状态.-> CRP
    CIK -.执行校验.-> CBP
    CRK --> APP
    CIK --> CBP
    CBP --> CIK
    CRK & CIK --> RS
    RS --> REV --> ENVD
    ENVD --> MRG
    MRG --> ARGO
    MRG --> APPD
    ARGO -.refresh.-> APPD
    ASET --> APPD
    POL -.窗口/权限.-> APPD
    APPD -->|apply| GATE --> K8S
    APPD -.结果.-> NOTIF
    NOTIF --> DEP
    DEP --> ENVD
```

### 5.1 三条主干道 + 一条旁路

```
主干道 ①  变更 ──push──▶ Argo CD /api/webhook ──▶ refresh ──┐
主干道 ②  变更 ──PR───▶ CI/CR Check ──▶ check run ──▶ 批准 ──▶ merge
                                                              │
主干道 ③  merge ──push──▶ /api/webhook ──▶ refresh ──▶ 自动收敛 or Driver 同步
                                                              │
旁路     Argo CD 同步结果 ──Notifications service.github──▶ commit status / check / deployment
```

- **①②③ 必须同时存在**，缺一层就会出现"能合但没部署"或"能部署但没审计"。
- **旁路不是可选的**：它是闭环本身。

---

## 6. 关键决策与理由

### 6.1 决策表

| # | 决策 | 状态 | 理由 |
|---|---|---|---|
| **D1** | **不使用 Crossplane**，改用 K8s 原生 CRD + Operator | 已定 | 明确要求；Argo CD 只管 K8s API 能创建的资源 |
| **D2** | 环境差异用 **Helm values / Kustomize overlay** | 已定 | Argo CD 原生渲染，Argo CD 之外无额外运行时依赖 |
| **D3** | 逐资源鉴权用 **Workload Identity + GCP Service Account** | 已定 | 替代 Crossplane Provider 的云账号管理，K8s 原生支持 |
| **D4** | 权限边界分**三层**（Argo CD RBAC / AppProject / K8s RBAC） | 已定 | 三者互不替代，详见 `01-core-concepts.md` |
| **D5** | 用 **ApplicationSet 批量分发**，不为每个环境手建 Application | 已定 | 环境多时手建不可维护 |
| **D6** | 集群级治理靠 **Gatekeeper Admission Webhook** | 已定 | 兜底层，绕过 Argo CD 也绕不过 |
| **D7** | Repository / GitHub App 凭据**声明式管理** | 已定 | 进 Git、进 review、可轮换 |
| **D8** | ★ **完全禁用 GitHub Actions** | **已定（Q1）** | 合规红线："源码与构建产物不得离开组织可控的环境"。**没有 workflow 引擎 / 没有托管 runner / 没有 `GITHUB_TOKEN` 自动注入** |
| **D9** | ★ **门禁用 Ruleset + 自研 App 写 check**，不用 workflow | 已定 | required check 必须有产出者；Actions 禁了就只剩自研 App |
| **D10** | ★ **CI 校验跑在 Cloud Build**，触发器用自研薄层服务 | 已定 | 执行体自控 + 增量语义可控 + 兜底可补写失败 check |
| **D14** | ★ **CI 的唯一入口是自研触发器**（不再依赖 Cloud Build 官方 GitHub trigger） | 已定（承 D8） | 我们自己实现"call"：拿到 PR 号/SHA → 触发 build → 回写 check。**收益**：check 名完全自控、超时可主动补写失败 check、`merge_group` 将来可自接 |
| **D15** | ★ **check 名注册表作为唯一真相源**（`check-names.yaml`） | 已定（承 D14） | 我们拥有全部 check 名 → 不再用 `gcb/<trigger>` 这种平台生成的名字 → **C1 契约从"人工同步"变成"读同一份配置"** |
| **D11** | ★ **CR Check / CI Test 独立成 GitHub App**，与 Argo CD 权限分离 | 已定 | 判定者与执行者分离，防止"自己给自己发合格证" |
| **D12** | 同步策略采用**混合模式 F**（dev 全自动 / prod 由 driver 驱动） | 待拍板 | 见 `03-architecture-review.md` |
| **D13** | **merge queue 不进第一期** | 待拍板 | 无 Actions 时它需要额外投入；用 sync window 兜底 |

### 6.2 三个"正交开关"：把"默认 sync on，偶尔手动"说清楚

这句话里的"开关"**不是一个，是三个正交维度**：

| 开关 | 维度 | 载体 | 粒度 | 语义 |
|---|---|---|---|---|
| **S1 时间开关** | 什么时候 | `AppProject.spec.syncWindows` | **项目级** | 允许/禁止同步的时间窗 |
| **S2 自动开关** | 要不要自动 | `Application.spec.syncPolicy.automated.enabled` | **应用级** | Git 与集群不一致时是否自动收敛 |
| **S3 驱动开关** | 谁来按按钮 | CD Driver 的运行模式 / 策略 | 全局或按应用 | 外部系统是否代替 Argo CD 触发同步 |

**组合表**（这张表就是"默认 sync on，偶尔手动"的完整答案）：

| 组合 | S1 时间窗 | S2 自动 | S3 驱动 | 实际行为 | 适用 |
|---|---|---|---|---|---|
| **A 全自动** | 无窗口 | enabled: true | 关 | Git 一变立刻收敛 | dev / 低风险 |
| **B 自动 + 窗口护栏** | allow 窗口 + manualSync | enabled: true | 关 | 平时自动；窗口外禁止；窗口内可人工兜底 | **生产推荐** |
| **C 自动 + 禁止窗** | deny 窗口 | enabled: true | 关 | 窗口内连人工也默认禁止 | 变更冻结期 |
| **D 全手动** | 无窗口 | enabled: false | 关 | 只报 diff，人点 Sync | 首次试点 / 高危 |
| **E 外部驱动** | 无窗口或 allow | enabled: false | 开 | Driver 调 API 触发 | "减少 GKE 压力"的落点 |
| **F 混合** ★ | allow 窗口 + manualSync | dev true / prod false | 开（仅 prod） | dev 全自动；prod 由 driver 按策略驱动 | **长期目标形态** |

> ⚠️ **S2 是 per-Application，S1 是 per-AppProject**（Argo CD v3.5.6 没有 Application 级 syncWindows）。
> 同一个项目里的应用**共享时间窗** → 如果既有"必须随时可同步"又有"只能窗口内同步"的应用，
> **必须拆成两个 AppProject**。

---

## 7. 状态怎么流动：唯一真相源原则

每一个状态，**只在一个地方权威存在**，其他地方只引用。

| 状态 | 权威来源 | 谁写 | 谁读 |
|---|---|---|---|
| 期望的部署内容 | **Git 仓库**（YAML） | 人 | Argo CD |
| 变更是否合规 | **CR Check 写下的 check run** | CR Check | Ruleset（作为 required check） |
| 校验是否通过 | **CI Test 写下的 check run** | CI Test | Ruleset |
| 变更单状态 / 审批 | **CR 平台** | CR 平台（人操作） | CR Check **只读** |
| 是否获授权部署 | **GitHub Environment**（reviewers / wait timer / branch policy） | 人 | Ruleset |
| 部署是否成功 | **Argo CD operationState** → 回写为 GitHub commit status / deployment | Argo CD Notifications | 人、Ruleset |
| 集群实际状态 | **Kubernetes API** | Argo CD apply | Argo CD diff |

> ★ **两条不可违反的原则**：
>
> 1. **不要在两个地方各写一份规则。** 合并门的规则只写 Ruleset；
>    CR 相关的规则只写 CR Check；同步门的规则只写 Argo CD。
>    写两遍 = 两个真相源 = 迟早不一致。
> 2. **审批的权威在 CR 平台。** GitHub Environment 只是**二次人工闸**，
>    不要把审批逻辑复制一份到 GitHub。

---

## 8. 门禁的三个层次：合并门 / 同步门 / 准入门

```
┌────────────────────────────────────────────────────────────────────────┐
│ 门禁 A · 合并门        GitHub Ruleset + CR Check / CI Test              │
│   位置: merge 之前       拦谁: 走 PR 的人                                 │
│   拦不住: 直接 kubectl / 直接改集群 / 绕过 PR 拿 admin 权限               │
├────────────────────────────────────────────────────────────────────────┤
│ 门禁 B · 同步门        Argo CD PreSync Hook / Extension                  │
│   位置: apply 之前      拦谁: Argo CD 自己（校验"这次发布的版本"合规）      │
│   拦不住: 绕过 Argo CD 的 kubectl                                          │
├────────────────────────────────────────────────────────────────────────┤
│ 门禁 C · 准入门        Gatekeeper / ValidatingAdmissionPolicy           │
│   位置: K8s API 写入时  拦谁: 所有人（含 Argo CD）                         │
│   拦不住: 绕过集群入口（基本不可能）                                        │
└────────────────────────────────────────────────────────────────────────┘
```

> ★ **Ruleset 只在门禁 A 里**。
> Ruleset 的世界里只有"分支"和"PR"——
> **不要试图在 Ruleset 里表达"部署侧的事"**。

### 8.1 时间概念的归属

| 时间概念 | 归属 | 机制 |
|---|---|---|
| **维护窗口**（"只有周二 02:00–04:00 允许上生产"） | ★ **CR Check** | `policy.yaml` 的 `windows` |
| **CR 有效期**（"这张变更单 03-01 到 03-05 有效"） | ★ **CR Check** | CR 平台的 `validFrom` / `validTo` |
| **同步窗口**（Argo CD 什么时候允许同步） | Argo CD | `AppProject.spec.syncWindows` |
| **发布分支的生命周期** | Ruleset `deletion` + 人工 | — |

> ★ **"能不能合"由 CR Check 判（时间维度）；"什么时候允许同步"由 Argo CD 判。**
> 两者可以叠，但**不要在两个地方各写一份时间表**（会漂移）。

---

## 9. 端到端时序

### 9.1 PR 阶段（合并前）

```
开发者        GitHub         CR Check         CI Test          CR 平台
   │            │               │                │                │
   ├─改 YAML───┤               │                │                │
   ├─push─────▶│               │                │                │
   ├─开 PR────▶│               │                │                │
   │            ├─pull_request─▶│                │                │
   │            ├─pull_request───────────────▶│                │
   │            │               ├─查 CR 状态───▶│                │
   │            │               │◀─approved─────┤                │
   │            │◀─check ✔──────┤ (含窗口判定)  │                │
   │            │◀─check ✔──────────────────────┤                │
   │            ├─Ruleset 判定（服务端，无 runner）                  │
   ├─review───▶│ (2 个 reviewer + CODEOWNERS)   │                │
   ├─merge────▶│ (Environment 部署保护放行)      │                │
```

### 9.2 合并后（交付执行）

```
GitHub        Argo CD          CD Driver        Notifications      集群
   │             │                 │                 │               │
   ├─push──────▶│                 │                 │               │
   ├─/api/webhook▶│               │                 │               │
   │             ├─refresh（拉 manifests + diff）    │               │
   │             │                 │                 │               │
   │             │◀──查状态: 已批准? 窗口内? revision 未同步?          │
   │             │◀──幂等键命中? → 跳过                              │
   │             │◀──POST /api/v1/applications/{name}/sync             │
   │             ├─apply─────────────────────────────────────────────▶│
   │             │                 │◀──operationState 同步结果         │
   │             │                 │                 │               │
   │◀── commit status: success / deployment: success ────────────────┤
```

---

## 10. 下一站

- 想知道每个概念的准确定义 → [`01-core-concepts.md`](./01-core-concepts.md)
- 想知道每一步的失败语义与幂等保证 → [`02-flow-detail.md`](./02-flow-detail.md)
- 想知道**还欠哪些架构工作** → [`03-architecture-review.md`](./03-architecture-review.md)
- 想知道**怎么给别人讲** → [`04-explaining-to-novices.md`](./04-explaining-to-novices.md)
- 想知道**已有资料在哪** → [`05-source-index.md`](./05-source-index.md)

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/01-core-concepts]] ·
  [[Release/architecture/02-flow-detail]] · [[Release/architecture/03-architecture-review]] ·
  [[Release/architecture/04-explaining-to-novices]] · [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/argocd-topics/00-architecture-no-crossplane]] ·
  [[ucp/argocd-topics/gh-enterprise/18-framework-github-first-gitops]] ·
  [[ucp/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix]] ·
  [[ucp/argocd-topics/git-apps/14-rulesets-and-gitapp-gate]] ·
  [[ucp/argocd-topics/git-apps/13-cr-check-go-design]]
- 仓库导航：[[ucp/ucp-mindmap]] · [[ucp/argocd-mindmap]] · [[gcp-mindmap]]
