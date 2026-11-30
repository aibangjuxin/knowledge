---
title: 01 · 核心概念词典
created: 2026-11-30
type: architecture
status: current
---

# 01 · 核心概念词典

> **怎么用这份文档**
>
> 每条概念给三样东西：**它是什么** / **它在链路哪一环** / **和谁容易混**。
> 如果你是要给别人讲这套东西，从头顺序读一遍即可；
> 如果你是在实现，按"链路环节"索引跳读。

---

## 目录

- [A. GitHub 身份与鉴权](#a-github-身份与鉴权)
- [B. GitHub 事件与 Webhook](#b-github-事件与-webhook)
- [C. GitHub 检查与门禁](#c-github-检查与门禁)
- [D. GitHub 部署与环境](#d-github-部署与环境)
- [E. Argo CD 控制面](#e-argo-cd-控制面)
- [F. CI 执行环境](#f-ci-执行环境)
- [G. 企业特有概念](#g-企业特有概念)

---

## A. GitHub 身份与鉴权

### A1. GitHub App

**是什么**
GitHub 上的**一等身份**，介于「个人 PAT」和「服务账号」之间。

```
个人 PAT ──────► 代表"某个人"，人离职/轮换/泄露 = 全乱
GitHub App ────► 代表"某个机器人"，有独立的权限集、密钥、独立审计
```

由三块组成：**注册配置**（App ID、权限声明、事件订阅、Webhook URL）
+ **Private Key**（RSA 私钥）+ **Installation**（安装实例）。

**在哪一环**
L2 门禁判定层（CR Check / CI Test 用它写 check run）；
L4 交付执行层（Argo CD 用它读仓库、Notifications 用它回写结果）。

**和谁容易混**
- 和 **bot user** 混 → 见 A2。
- 和 **OAuth App** 混 → OAuth App 用于**代表用户**做操作（用户点授权后拿到用户 token）；
  GitHub App 用于**代表应用**做操作，权限由安装时勾选，**不能被邀请为 collaborator**。
- 和 **Actions App** 混 → 后者是 GitHub 为 Actions 预置的内部 App，
  权限固定且随 workflow 自动注入 `GITHUB_TOKEN`。

---

### A2. Bot User（机器账号）

**是什么**
一个**真实的 GitHub 用户账号**，只是命名上像机器人。
在 `Settings → Collaborators and teams` 里被邀请进仓库，给它 role（Read→Admin）。

**在哪一环**
一般不用于本方案的核心链路；历史遗留的 report bot 属于这一类。

**和谁容易混**
| 维度 | bot user + collaborator role | GitHub App |
|---|---|---|
| 本质 | 一个**人账号**，权限来自 role | 一个**应用身份**，权限来自 permission |
| 加入方式 | 邀请（需接受） | Install App（一次性授权） |
| 权限粒度 | 5 档粗角色 | 几十项细 permission |
| 多仓库 | 一个一个邀请 | 装到 org，可批量改 |
| 凭据 | PAT（长期） | **installation token（1h 有效）** |
| 事件推送 | ❌ 只能轮询 | ✅ webhook |
| 审计归属 | 那个 user 名下（**看起来像个人干的**） | App 名下，能区分是谁的锅 |
| 能否被当人 review | ✅ 可以（还占 approve 配额） | ❌ App 自动 approve 会被 branch protection 拒 |

> **一句话区分法**：名字**不带方括号**、能在 Collaborators 里被邀请 → bot user；
> 名字**带 `[bot]` 且在 Settings → Apps 里** → GitHub App。

---

### A3. Installation（安装实例）

**是什么**
★ **GitHub App 的真正授权边界**：装到哪个组织 / 哪些仓库，
每个组织下有**独立的 `installation_id`**。

**在哪一环**
贯穿全链路。CR Check 从 webhook payload 的 `installation.id` 拿到它，
用它换 installation token 去写 check。

**关键理解**
> **App 是"身份"，Installation 是"这个身份在哪个组织下能碰哪些仓库"。**
> Argo CD 侧要同时填 `githubAppID` + `githubAppInstallationID`，就是这个道理。

---

### A4. Installation Token（三步握手）

**是什么**
GitHub App 访问 API 的凭证，**有效期 1 小时**。

```
① App 私钥(PEM) + App ID ──签 JWT(RS256, exp≤10min)──▶
② POST /app/installations/{installation_id}/access_tokens (带 JWT)
   ◀── installation_access_token (ghs_xxx, 1h 有效)
③ 用 ghs_xxx 调 API ──▶ 身份 = my-app[bot]
```

**三个关键点**
1. **JWT 只证明"我是这个 App"，不携带仓库权限。**
2. token 权限 = **安装时勾的 permission ∩ 仓库当前的分支/环境限制**
   → "申请了 `contents: write`" ≠ "一定能 push"。
3. **1 小时过期** → 客户端要么缓存续期（Go 用 `ghinstallation`），要么每次现签。

---

### A5. PAT（Personal Access Token）

**是什么**
代表**某个人**的长期令牌。CI / 报告类机器人用 PAT 是**应该被禁止**的做法。

**为什么不用**
人离职/轮换/泄露 = 全乱；审计上记在个人名下；无法按仓库细粒度授权；
长期有效 = 泄漏窗口长。

---

### A6. Probot

**是什么**
写 GitHub App 的 **Node.js 脚手架**（官方维护）。核心概念（App / Installation / webhook / Octokit）与 Go 版一致。

**在哪一环**
技术选型层面。本方案用 **Go** 自己写，因为：需要常驻服务 + 复杂规则引擎 + 与现有 Argo CD 侧运维栈一致。

**取舍**

| | Probot（Node.js） | 自研 Go 版 |
|---|---|---|
| 上手速度 | 快 | 中 |
| 生态现成应用 | 多 | 无 |
| 常驻服务 + 自有规则引擎 | 可以但要跨语言 | ★ 原生 |
| 与现有运维栈一致 | 否 | ★ 是 |

---

## B. GitHub 事件与 Webhook

### B1. 四种容易混的"Webhook"

| 名字 | 在哪 | 是什么 | 有权限吗 |
|---|---|---|---|
| **仓库 Webhook** | 仓库 Settings → Webhooks | "事件 → POST 到某个 URL" 的配置 | ❌ 只送事件，不能读/写仓库 |
| **GitHub App 的 Webhook** | App 设置 → Webhooks | 同上，但属于某个 App 的安装 | ✅ 可换 installation token |
| **Cloud Build webhook trigger** | GCP Triggers | "收到 POST → 起一次构建" 的接收器 | ✅ 用 GCP SA 身份跑构建 |
| **中转服务（我们的薄层触发器）** | 我们的代码 | 收事件 → 触发构建 → 回写 check | ✅ 自己拿 token 写 GitHub |

> ★ **关键差异**：**Cloud Build 的 webhook trigger 不认识 GitHub**，
> 所以**不会自动把 build 状态回写成 GitHub 的 check**；
> 而 repository trigger（GitHub App 型）会。
> → 这正是"我们必须自己写回写层"的原因。

---

### B2. 一次投递的完整生命周期

```
① 事件发生（有人 push / 提 PR）
② GitHub 组装投递
   · body   = 事件 JSON
   · headers:
       X-GitHub-Event: pull_request       ← 事件类型
       X-GitHub-Delivery: 72d3162e-...    ← 本次投递的唯一 GUID（幂等键）
       X-GitHub-Hook-ID: 292430182
       X-Hub-Signature-256: sha256=<hmac>  ← ★ 用这个
③ HTTP POST → Payload URL
④ 你的服务
   · 先算 HMAC-SHA256(原始 body, secret)，和头比对 → 不一致就丢弃
   · 再看 X-GitHub-Event 是不是你关心的
   · 干活（起构建 / 写队列）
   · ★ 必须在 10 秒内返回 2xx
⑤ GitHub 记录投递结果（Recent Deliveries）
```

**验签的三个易错点**
1. 算的是**原始 body 字节**，不是"解析成 JSON 再重新序列化"。
2. 比较的是**整个头**（含 `sha256=` 前缀），且用**常量时间比较**（防时序攻击）。
3. **先验签，再看 event，再干活**——顺序反了就成了"未经验证的攻击者能触发你的构建"。

---

### B3. Push 模型下的六个契约（★ 必读）

从"轮询 GitHub"（pull）转向"GitHub 推给我"（push）后，**六个新契约**必须自己扛：

| # | 契约 | 后果 | 应对 |
|---|---|---|---|
| **1** | **至少一次投递** | 同一事件可能被处理多次 | 用 `X-GitHub-Delivery` 做**幂等键**（重投时它**不变**） |
| **2** | **10 秒超时预算** | 同步处理极易超时 → GitHub 断连 → 判失败 | **先 ACK，再异步**：验签 → 去重 → 入队 → 立刻 200 |
| **3** | **事件可能乱序、可能缺失** | 用旧 payload 判定会出错 | ★ 每次都读**当前 PR 快照**再判定，不信任事件内容 |
| **4** | **投递失败不会自动重试** | 服务重启 = 那段时间的事件永久丢失 | ★ **定时重扫**（必做）+ CR 平台回调 + 手动 Redeliver |
| **5** | **我们变成了一个公网服务** | 入站 443 暴露给互联网 | 只暴露一个路径、必须验签、限流、限制 body 大小、可信 TLS |
| **6** | **出站配额与并发限制** | installation token REST 配额 5000 次/小时/installation | 算清重扫的配额预算、限速退避 |

> ★ **契约 1 + 契约 4 共同推出一个必做项**：
> **定时重扫（recheck）是必做项，不是可选项。**

---

### B4. "窗口过期仍能合并"这个经典漏洞

```
10:00  CR 有效 → 判定 success ✅
10:05  Maintenance Window 关闭
10:30  有人点 Merge
       → GitHub 看到 head SHA 上有个绿 check → 放行 ❌❌❌
```

**根因**：required status check 是**按 head SHA 查已有结论**，不会在 merge 时刻重新执行规则。

**Push 模型下唯一的解法是"自己造一个触发源"**：

| 解法 | 触发源 | 延迟 |
|---|---|---|
| **定时重扫重评** | 内部 cron | ≤ 轮询间隔 |
| **Merge Queue** | GitHub 的 `merge_group` 事件（**唯一一个在合并时刻发的事件**） | 精确 |
| **CR 平台回调** | 平台侧推"窗口开/关、状态变更" | 实时（需平台支持） |

> ★ 推论：**事件驱动覆盖的是"有人做了某个动作"**。
> 时间过去了、CR 平台把状态改成 Rejected 了——**都没有事件**。

---

## C. GitHub 检查与门禁

### C1. Check Run（check）

**是什么**
GitHub 上挂在某个 **commit / SHA** 上的一条"检查结论"。
PR 页面 **Checks** 标签里看到的那一条。

API 两阶段：
```
POST /repos/{o}/{r}/check-runs      { name, head_sha, status: queued }
PATCH /repos/{o}/{r}/check-runs/{id} { status: completed, conclusion: success|failure, output }
```

**★ 铁律**：**只能写 `success` / `failure` / `action_required`**。
GitHub 把 `skipped` / `neutral` **当作通过** → 写了等于开门。

**在哪一环**
L2 门禁判定层。CR Check 和 CI Test 各写自己的 check run。

**和谁容易混**
- 和 **Commit Status** 混 → 见 C2。
- 和 **Check Suite** 混 → Suite 是一批 check 的容器，API 上是 check run 的父级。

---

### C2. Commit Status

**是什么**
比 Check Run 更老的一套机制：一条 `(context, state, target_url)` 三元组。

```
POST /repos/{o}/{r}/statuses/{sha}   { context: "yaml-syntax", state: "success" }
```

**和谁容易混**
| | Commit Status API | Check Runs API |
|---|---|---|
| 调用 | 一次 POST | 先 POST 创建（queued）→ 再 PATCH 写结论 |
| 多项检查 | 多个 `context` | 多个 `name` |
| PR 上显示 | Checks 标签里能看到多条 status | 原生 Check，带 annotations / 输出 / 外部链接 |
| 代码量 | ~20 行 | ~60 行 |
| 门禁 | Branch protection 里勾 **context 名** | 勾 **check name**（★ 逐字符一致） |

> **实际工程经验**：`service.github`（Argo CD 回写）同时支持两种；
> 但**门禁判定服务用 Check Run**，因为能带详细输出（失败原因逐条列出）。

---

### C3. Ruleset

**是什么**
GitHub 服务端的**强制力配置**。五要素：**target**（作用对象）、
**enforcement**（三态：`active` / `evaluate` / `disabled`）、
**conditions**（哪些 ref 适用）、**rules**（规则列表）、
**bypass_actors**（谁可以绕过）。

**★ 为什么优先用它而不是 App 里的逻辑**
> **Ruleset 活在 GitHub 服务端，workflow 文件活在仓库里。**
> 能改 workflow 文件的人，就能改掉检查规则。
> Ruleset **无法被绕过**（不受仓库里文件被篡改影响）。

**两种 target**
- `branch` / `tag` ruleset：管分支 / 标签的 PR 与推送
- `push` ruleset：管直接推送（禁密钥、禁大文件、禁强推）

**规则叠加**：官方保证——**所有适用的 ruleset 的规则是"与"关系，全部满足才放行**。

**和谁容易混**
- 和 **classic branch protection** 混 → 后者是旧机制，可读性差、无法表达"规则分层"、
  无法限定"这条 check 必须来自某个 App"。**新做的东西一律用 ruleset。**

---

### C4. `required_status_checks` —— 唯一的耦合点

**是什么**
Ruleset 里的一条规则，声明"哪些 check 必须通过才能合并"。

```json
{ "type": "required_status_checks", "parameters": {
    "required_status_checks": [
      { "context": "cr/prod-validation", "integration_id": 123456 }
    ],
    "strict_required_status_checks_policy": true,
    "do_not_enforce_on_create": true } }
```

**★ 三条必须逐字符 / 逐 ID 对齐的契约**

| # | 契约 | 左边 | 右边 | 错了的后果 |
|---|---|---|---|---|
| **C1** | check 名字 | `policy.yaml` → `checkName: cr/prod-validation` | ruleset → `context` | ★ **静默**：永远等一个不存在的 check → 全员卡住 |
| **C2** | App 来源 | GitHub App 的 **App ID** | ruleset → `integration_id` | ★ **静默 + 危险**：任何同名 check 都能骗过门禁 |
| **C3** | 分支范围 | `policy.yaml` → `managedBranches` | ruleset → `conditions.ref_name.include` | ★ **静默**：App 不判的分支 vs Ruleset 保护的分支不一致 |

> ★ **C3 的方向性**：`managedBranches` ⊆ `ruleset.include`。
> 反过来（App 管了但 Ruleset 没保护）＝ **门禁缺口**，静默放行 → **更危险**。

**为什么 App 还要加 `Statuses: Write` 权限**
官方原文要求：App 装在仓库上 **且有 `statuses:write`**、**最近提交过一个 check run**、
**且该 check 是 ruleset 里已存在的 required status check**。
→ 所以 **CR Check App 的权限清单要加 `Statuses: Write`**，
否则没法在 ruleset 里把它指定为 expected source → C2 契约无法成立。

---

### C5. ★ 四种静默失效形态

**这是整条链路上最需要警惕的一节。**

| # | 失效形态 | 现象 | 根因 | 检测手段 |
|---|---|---|---|---|
| **S1** | **check 名字不匹配** | PR 上永远等 "Waiting for status to be reported" | `context` ≠ App 写的 `name` | 静态校验脚本 |
| **S2** | **来源没限定** | 门禁形同虚设：随便造个同名绿 check 就过 | 缺 `integration_id` | 静态校验脚本 |
| **S3** | **分支范围不一致** | 往 main 合永远等 check（卡死），或 App 判了但 Ruleset 没保护（放行） | `managedBranches` ⊄ `ref_name.include` | 静态校验 + 联调 |
| **S4** | **App 事件丢失 / 出站不通** | PR 上**没有** check（不是红，是**没有**） | webhook 没到 / 写不回 | `recheck_flipped` 指标 + 巡检 |

> ★ **S1/S2/S3 都可以在"合一个故意不合规的测试 PR"时一次性暴露**。
> → 所以**上线路线图第一步永远是"在测试仓库上合一个故意不合规的 PR"**。

---

### C6. `bypass_actors`（门禁的钥匙孔）

**是什么**
规定"谁可以绕过这个 ruleset"。三种 mode：`always`（无条件）、
`pull_request`（仍走 PR，但合并时跳过规则）、`exempt`（推送也豁免）。

**★ 使用纪律**
| 规则 | 为什么 |
|---|---|
| 只给**应急组**（Team）+ `pull_request` mode | 既保住"有人能救火"，又保住"每次救火都有 PR 记录和审计痕迹" |
| **绝不**给任何人 `always` | 无痕绕过 = 审计黑洞 |
| **绝不**给 CR Check App 任何 bypass | 等于让裁判给自己发通行证 |
| 机器人 PR 用 `Integration` type + `pull_request` | 别给 `always` |

---

### C7. CODEOWNERS

**是什么**
仓库里的 `.github/CODEOWNERS` 文件，声明"哪些路径必须由谁 review"。

**在哪一环**
L3 批准层。配合 ruleset 的 `require_code_owner_review: true` 生效。

**★ 关键用途：递归防护**
CR Check 服务本身也是"被 Argo CD 部署的应用"，也就是"一个可以被 PR 改的东西"。
如果有人提 PR 把 `policy.yaml` 的 `checkName` 改了 → C1 立刻断裂 → 门禁失效。

**四道防线**：

```
防线 1（Ruleset）      CR Check 所在仓库的 main 分支本身受一条 ruleset 保护
防线 2（Ruleset）      规则集里对 CR Check 仓库不开 bypass_actors
防线 3（CODEOWNERS）   cr-check/config/** 的 owner = 平台组
防线 4（配置自洽）     静态校验脚本在 CI 里断言 C1/C2/C3 → 改坏了 CI 就红
```

---

### C8. Merge Queue / `merge_group`

**是什么**
批量合并的机制：PR 进队列后，GitHub 建临时分支
（`gh-readonly-queue/{base_branch}`），包含**目标分支最新内容 + 队列中前面所有 PR 的改动**，
然后发 `merge_group` 事件，等 CI 报告 check。

**★ 没有 Actions 时的三种可能**

| 方案 | 做法 | 可行性 |
|---|---|---|
| **Q1** App 订阅 `merge_group` | 在**合并组那个 SHA** 上跑校验并写 check | ⚠️ 需实测（App 能否订阅、check 能否报到该 ref） |
| **Q2** 外部 CI 监听临时分支 | watch `gh-readonly-queue/*` | ✅ 可行（官方文档明确说明第三方 CI 就这么做） |
| **Q3** 不用 merge queue | 放弃队列，用 **sync window + Argo CD 串行化**兜底 | ✅ 一定能做 |

> ★ **强烈建议：第一期不做 merge queue。**
> 它解决的是"批量合并时的竞态"，而核心诉求是"校验 + 批准 + 可控执行"——
> 后者用 Ruleset + CR Check 就能满足 90%。

---

## D. GitHub 部署与环境

### D1. Environment（部署保护）

**是什么**
GitHub 上的一个"**部署目标**的名字"，附带保护规则和 deployment 记录。

**四种保护**

| 保护 | 作用 | 适合 |
|---|---|---|
| **Required reviewers** | 部署前必须有人批准（可按分支/标签区分） | ★ **生产环境的人工闸** |
| **Wait timer** | 批准后等待 N 分钟才允许部署 | 留出"发现问题还能取消"的窗口 |
| **Branch policy** | 只允许特定分支/标签部署到该环境 | "只有 main 能上 production" |
| **Custom deployment protection rules** | ★ 自定义审批逻辑（Enterprise） | 接入外部系统（如 CR 平台）做判定 |

> ★ **重要判断**：如果审批权威在 **CR 平台**，
> 那"自定义部署保护规则"的价值是**让 GitHub 也知道同一个结论**，
> 而不是把审批逻辑复制一份到 GitHub。
> → **规则单一来源**：CR 平台判定，GitHub 只是"引用"。

---

### D2. Deployment / Deployment Status

**是什么**
GitHub 上的部署记录对象。字段：

| 字段 | 含义 | 在我们方案里的来源 |
|---|---|---|
| `sha` | 部署的是哪个 commit | ★ **必须等于 CR 审批的那个 SHA** |
| `ref` | 部署的 ref | 同上 |
| `environment` | 部署到哪个环境名 | ★ 必须与 ruleset 的 `required_deployments.environment_name` **完全一致** |
| `task` | 任务名（deploy） | 固定 `deploy` |

`deployment_status` 是单独对象：`state`（`pending`/`in_progress`/`success`/`failure`/`error`）、
`environment_url`、`log_url`、`description`。

**谁创建 deployment？**
★ **Argo CD Notifications `service.github`**（推荐）——
因为它拿到的是 Argo CD 的**真实 operation 结果**
（`status.operationState.phase` + `syncResult.revision`）。

---

### D3. 三个"environment"必须分清

| 概念 | 属于谁 | 作用 | 配错了会怎样 |
|---|---|---|---|
| **GitHub Environment** | GitHub | 部署目标名 + 保护规则 + deployment 记录 | ruleset 的 `required_deployments` 引用不到 |
| **K8s Namespace** | 集群 | 资源隔离 | Argo CD 目标搞错 → 部署到错环境 |
| **Argo CD AppProject** | Argo CD | 权限边界 + 同步窗口 + 资源白名单 | 权限越界 / 同步被窗口拦住 |

> ★ **三者名字常常一样（都叫 `production`）→ 极易混淆。**
> 建议命名上区分：`gh-env:production` / `ns:prod` / `proj:platform-prod`。

---

## E. Argo CD 控制面

### E1. Application

**是什么**
Argo CD 的基本单元：**一个 Application = 一个 Git 源 + 一个目标集群/namespace + 一套同步策略**。

**关键字段归属**

| 字段 | 归属 |
|---|---|
| 仓库 URL / 访问凭据 / 归属 AppProject | **Repository Secret** |
| **目标分支 / tag / commit** | **Application** → `spec.source.targetRevision` |
| 目标 namespace / 集群 | Application → `spec.destination` |
| 自动同步策略 | Application → `spec.syncPolicy` |

> ★ **为什么 UI 里"没有 Branch 字段"**：
> 因为**分支从来就不在 Repository 的表单里**——Repository 对象没有任何"目标分支"字段。
> 这是从上游源码确认的事实，不是 UI 的缺失。改分支要改 Application。

---

### E2. ApplicationSet

**是什么**
**用生成器批量产出 Application** 的 CRD。常见 generator：
`git`（一个目录一个 Application）、`list`（手写清单）、
`matrix`（多维度笛卡尔积）、`cluster`（按已注册集群展开）。

**为什么必须用**
环境 × 集群 × 应用 三个维度一乘就是几十上百个 Application。
手建不维护，且容易漏（漏一个 = 那个环境漂移）。

**和谁容易混**
和 **App of Apps** 混 → App of Apps 是"用一个 Application 去管其他 Application 的 Git 仓库"，
属于 **GitOps 管理 GitOps** 的模式；ApplicationSet 是**在 Argo CD 内部**批量生成。

---

### E3. AppProject 与三层权限边界

```
┌─────────────────────────────────────────────────────────────┐
│ 第 1 层：Argo CD RBAC（Casbin，`argocd-rbac-cm`）            │
│ 管：谁（用户/组）能对哪个 Application / Project 做哪个动作      │
│ 不管：集群里实际资源长什么样                                  │
├─────────────────────────────────────────────────────────────┤
│ 第 2 层：AppProject（`sourceRepos` / `destinations` /         │
│         `clusterResourceWhitelist` / `namespaceResource*List`）│
│ 管：这个项目里的 Application 允许从哪同步到哪、能创建什么资源     │
│ 不管：谁能操作这个项目里的 Application ← 这是第 1 层的职责     │
├─────────────────────────────────────────────────────────────┤
│ 第 3 层：Kubernetes RBAC（Argo CD 使用的 ServiceAccount）     │
│ 管：Argo CD 实际调用 K8s API 时能创建/修改/删除什么            │
│ 不管：Git 里写的是什么、AppProject 允许什么                    │
└─────────────────────────────────────────────────────────────┘
```

> ★ **三者互不替代。** 典型错误：
> "我建了 AppProject 限定了 namespace，所以只有这个项目能部署到那里" ❌
> —— 谁都能创建指向该 namespace 的 Application（只要第 1 层允许）。

**AppProject 上的 syncWindows** 是**项目级**的 →
需要不同时间窗的应用**必须拆成不同 AppProject**。

---

### E4. Sync Policy 与自动同步的五个子开关

```yaml
spec:
  syncPolicy:
    automated:
      enabled: true      # ★ 显式开关；null 等同于 true
      prune: true        # 自动删除"Git 里已不存在"的资源（默认 false）
      selfHeal: true     # 集群被改了自动改回去（默认 false）
      allowEmpty: true   # 允许"零资源"（与 prune 搭配的安全阀）
    retry:
      limit: 5
      backoff: { duration: 5s, factor: 2, maxDuration: 3m }
      refresh: true
    syncOptions: []      # CreateBeforeDelete / ServerSideApply / PruneLast ...
```

> ★ **官方原文的重要一句**：
> "Setting `spec.syncPolicy.automated.enabled` to **null** will be treated as if automated sync is enabled."
> → **不写 `automated` ≠ 关闭自动同步**；**必须显式写 `enabled: false`**。
> 这就是"想关自动同步却没关掉"的最常见原因。

**幂等语义（官方保证）**——这几条直接决定 CD Driver 要不要自己写幂等：

| 官方语义 | 对我们的影响 |
|---|---|
| 自动同步只在 **OutOfSync** 时发生 | 同步失败后**不会自动重试**（除非配 `retry`） |
| 同一个 **SHA + 参数** 组合**只同步一次** | ★ **Argo CD 自带幂等**——driver 不用重复判断 |
| 开 `selfHeal` 后会再同步一次（默认 5 秒一次） | 高频自愈会持续写集群 |
| **失败的 SHA 不会自动重试** | → 这是要配 `retry` 的理由 |
| ★ **开了自动同步就不能回滚** | 生产上要么关自动同步，要么放弃"一键回滚" |
| 轮询间隔由 `timeout.reconciliation` 决定，**默认 120s + 60s jitter** | 这是"减少 GKE 压力"可以下手的地方 |

---

### E5. Sync Window（同步窗口）

**是什么**
AppProject 上的时间窗：允许 / 禁止同步的时段。完整字段：

| 字段 | 含义 | 关键点 |
|---|---|---|
| `kind` | `allow` / `deny` | ★ **`deny` 覆盖 `allow`** |
| `schedule` | cron 表达式 | 段数以你们版本实测为准 |
| `duration` | 窗口时长 | |
| `timeZone` | IANA 时区名 | ★ **必须与 CR 平台窗口时区一致** |
| `applications` / `namespaces` / `clusters` | 适用范围（支持通配符） | 分别匹配 Application 名 / 目标 namespace / `destination.server` |
| `andOperator` | 多窗口之间的关系 | ★ **默认 OR**——要 AND 必须显式开 |
| `manualSync` | 窗口禁止时人工点同步是否放行 | ★ 生产必开（保住"救火"通道） |
| `syncOverrun` | 已在跑的同步可否越窗完成 | ★ **必须全开或全关**，不能部分配置 |
| `description` | 自由文本 | ★ **写 CR 号**——便于事后追溯是哪张单放行的 |

**UI 颜色语义**：`Red` = sync denied · `Orange` = manual allowed · `Green` = sync allowed。

> ★ **窗口必须写在 AppProject YAML 里**（进 Git、进 review）。
> CLI 改的（`argocd proj windows add ...`）**不进 Git**，下次同步会被覆盖。

**和谁容易混**
和 **CR Check 的维护窗口** 混 →
★ **"能不能合"由 CR Check 判；"什么时候允许同步"由 Argo CD 判。**
两者可以叠，但**不要在两个地方各写一份时间表**（会漂移）。

---

### E6. Resource Hook 与 Sync Phases

**是什么**
Argo CD 在同步的**不同阶段**执行自定义动作：

| 阶段 | 时机 | 典型用途 |
|---|---|---|
| `PreSync` | apply **之前** | ★ **同步门**：校验"这次发布的版本"合规 |
| `Sync` | 资源创建中 | 顺序控制 |
| `PostSync` | apply **之后** | 冒烟测试、通知 |
| `SyncFail` | 失败后 | 告警、回滚 |

**在哪一环**
L4 交付执行层 → **门禁 B（同步门）**。这是"实际发布的版本 ≠ PR head SHA"这类校验的唯一落点。

**★ 三个注解**

| 注解 | 作用 | 关键点 |
|---|---|---|
| `argocd.argoproj.io/hook` | 标记这是 hook 资源 | `PreSync` / `Sync` / `PostSync` / `SyncFail` |
| `argocd.argoproj.io/hook-delete-policy` | hook 资源何时被删 | `BeforeHookCreation` / `HookSucceeded` / `HookFailed`；★ **不写 = 永久留在集群**，下次同步会被当成"已存在" |
| `argocd.argoproj.io/sync-wave` | 同阶段内的顺序 | **门禁 wave = `-1`，业务资源 wave = `0`** |

**执行顺序**：phase 顺序 → phase 内 wave 升序 → 同 wave 并发。

> ★ **PreSync 失败 ⇒ Sync 阶段根本不执行 ⇒ 集群里的业务资源一个都不变**。
> 这就是"集群内门禁"的原理——不是"改回来"，是"根本没改"。

> ★ **PostSync 失败 ≠ 部署失败。** PostSync 失败**会让整个 operation 变成 failed**，
> 但资源其实已经更新了。所以必须区分两个信号：
> **"资源已更新"** 与 **"验证已通过"**。
> 不区分的话，GitHub 上会出现"资源是新的，但显示红色 failure"——误导排查。

**门禁 Job 能做什么**（读 `{{.app.status.sync.revision}}` 拿实际发布的 SHA）：
拉仓库渲染跑 OPA/Conftest · 只读 SA 连集群查配额/PDB/副本 ·
调 CR 平台 API 验证变更单仍有效 · 冒烟检查 · 变更前备份。

> ⚠️ `{{.app...}}` 是 **Argo CD 的 Go template**（repo-server 渲染），
> 与 Helm 的 `{{ }}` 是**两套引擎**——Helm chart 里必须转义。

---

### E7. Webhook（Argo CD 的）与 Notifications

**★ 勘误**：Argo CD v3.5.6 的 webhook 路径是 **`/api/webhook`**。
`/api/webhook/github` 是 v2.x 时代的路径，**已不存在**（静默不生效，表现为"延迟没降下来"）。

**webhook 到底做了什么**

| 问题 | 答案 |
|---|---|
| 会**执行同步**吗？ | ❌ **不会**。动作是 **refresh**（重拉 manifests + 重算 diff） |
| 那什么时候 apply？ | 由 `syncPolicy.automated` 决定，或由外部 driver 调 API 触发 |
| 能处理 PR 事件吗？ | ❌ 不支持 |
| 能区分分支和同名 tag 吗？ | ❌ 官方明确**不区分** |

> ★ **正确的心智模型**：
> ```
> webhook   = "Git 变了，你不用再等了，现在就重新看一眼"
> auto-sync = "看完发现不一样，自动改"
> driver    = "看完发现不一样，我替你按按钮"
> ```
> 三者**串联**，不是替代关系。

**Notifications `service.github` 的四种回写通道**

| 通道 | 落到 GitHub 的什么 | 用途 |
|---|---|---|
| `github.status` | commit status | 在 commit 页面显示"部署成功/失败" |
| `github.checkRun` | check run | ★ **可以作为 required status check** |
| `github.deployment` | deployment + status | ★ **配合 `required_deployments` 规则** |
| `github.pullRequestComment` | PR 评论（带 `commentTag`，**upsert** 不刷屏） | 在 PR 上留部署结论 |

**GHES 注意**：`enterpriseBaseURL` **必须带 `/api/v3` 后缀**。

**Notifications 的四件套**
```
argocd-notifications-cm:
  trigger.<name>     何时发
  template.<name>    发什么
  service.<name>     怎么发
Application/AppProject 上的 annotation:
  notifications.argoproj.io/subscribe.<trigger>.<service>   谁订阅
```

**内置 trigger catalog**：`on-created` · `on-deleted` · `on-deployed`（同步成功**且 Healthy**，
`oncePer: app.status.sync.revision`）· `on-health-degraded` · `on-sync-failed` ·
`on-sync-running` · `on-sync-status-unknown` · `on-sync-succeeded`。

> ⚠️ **一个容易翻车的配置**：`argocd-cm` 的
> `resource.customizations.ignoreResourceUpdates.argoproj.io_Application`
> 用来显式忽略 `notified.notifications.argoproj.io` 注解。
> ★ **改掉它会导致 Application 永远 OutOfSync**。

---

### E8. CD Driver（自研外部驱动者）

**是什么**
一个**跑在 Argo CD 之外**的服务，订阅 GitHub 事件，
判断"该不该同步"，然后调 Argo CD API 按下同步按钮。

```
POST /api/v1/applications/{name}/sync    ← ★ revision 一定要指定，否则会同步到"最新"
```

**为什么要它**
Argo CD 自带自动收敛，但：
- prod 需要"**校验通过 + 批准完成 + 窗口内**"三个条件同时满足才同步
- 需要**减少 GKE 压力**（事件驱动，空闲时零轮询）
- 需要把"合并"和"部署"解耦

**★ 幂等责任**：Argo CD 自带"同 SHA 只同步一次"，但 driver 重复调 API 会让
Argo CD 返回 "another operation is already in progress" → **driver 仍需自己的去重**。

**★ 幂等键的四个组成部分**
```
(app name, app namespace, target revision SHA, prune flag)
```
- **带 revision**：不同版本是不同的意图
- **带 prune**：★ "删"和"不删"是**两种**操作
- **不带时间戳**：带了就没法去重

**★ 状态机**（决定什么时候记幂等键）

```
PENDING ──→ SKIPPED    （★ 不记幂等键 —— 条件变了还要能再触发）
        ──→ SYNCING    （记键）
        ──→ SUCCEEDED  （记键）
        ──→ FAILED     （记键；★ FAILED 也是终态 —— 否则会无限重试同一个坏版本）
```

**降级三策略**
| | 做法 | 适用 |
|---|---|---|
| **D1 fail-stop** | 停 | ★ **prod 默认**（宁停勿乱） |
| **D2 退回自动** | 恢复 `automated.enabled` | dev 默认（但失去"批准后才部署"的保证） |
| **D3 分级混合** | 按环境分别处理 | ★ **推荐终态** |

> ★ **降级必须可观测** —— **driver 必须有"心跳"**（定期自检并写 commit status / check run），
> 否则就是"静默不部署"。这与 CR Check 的 `recheck` 是同一个道理。

---

### E9. Gatekeeper / OPA 准入

**是什么**
K8s 的 Admission Webhook，在 API Server **接纳阶段**拦截违规资源。
它管的是"**集群里最终跑的东西**"，不是"提交的内容"。

**在哪一环**
L5 集群准入层 → **门禁 C（准入门）**。绕过 Argo CD 也绕不过它。

> ★ **因此**：镜像 tag 必须有值、不能 `latest` 这类规则，
> **放在 GitHub 侧是错的**——有人直推或外部系统改集群时就失效了。
> 必须放在准入层。

---

## F. CI 执行环境

### F1. Cloud Build Trigger（三种类型）

| 类型 | 触发源 | 特点 |
|---|---|---|
| **repository trigger**（GitHub App 型） | 仓库事件 | ★ **会**自动把 build 状态回写成 GitHub check |
| **webhook trigger** | 任何 POST 到它的 URL | ★ **不会**回写 GitHub（它不认识 GitHub） |
| **manual / 2nd gen** | 手动 / API | — |

**触发形态的两条路**

| | repository trigger（github，App 型） | webhook trigger |
|---|---|---|
| GitHub 侧怎么装 | 装 Cloud Build 的 **GitHub App** | 仓库 Settings → **Webhooks** 填 URL |
| **build 状态自动回写 GitHub check** | ✅ 会 | ❌ **不会**（Cloud Build 根本不知道 GitHub） |
| 日志链接回传 GitHub | ✅ `includeBuildLogs` | ❌ |
| 拿得到 PR 号等事件字段 | ✅ 直接作为 substitution | ⚠️ 不理解 GitHub 事件 |

> ★ **推论**：走 webhook trigger 这条路，**没人替你回写 check** → 必须由 build 内部
> 或中转服务调 GitHub API 自己写。

**★ PR 专属的内置 substitution**（决定增量语义能不能做）
`$_PR_NUMBER` · `$_HEAD_BRANCH` · `$_BASE_BRANCH` · `$_HEAD_REPO_URL`
→ 架构 B 的触发器可以直接把它们当 substitutions 传进 build。

**建 trigger 的坑**
1. `--comment-control` **默认 `COMMENTS_ENABLED`**——不显式写 `COMMENTS_DISABLED`，
   PR 开了也不会跑，必须有人敲 `/gcbrun`。
2. `--build-config` 的路径**相对仓库根目录**。
3. trigger 建好之后，**已经开着的 PR 不会自动补跑**——要再 push 一个 commit。
4. ★ **只有 trigger 上指定的 service account 会被用于构建**；
   build config 里写的 `serviceAccount` 在 trigger 场景下**会被忽略**。
5. ★ **构建是浅克隆（shallow clone）**——只 checkout 触发构建的那个 commit，
   **不检出其他分支和历史**。→ 用 `git diff origin/main...HEAD` 做增量检查的
   **必须能退化**（拿不到 base 就退化成全量），否则会"静默跳过所有检查"。
6. commit message 带 `[skip ci]` / `[ci skip]` → **不触发构建** →
   那次 PR **不会有 report**（构建根本没起）。
7. **PR 关掉会自动取消构建**；但**合并 PR 不会取消**还在排队的构建。
8. 仓库改名后**必须手动更新 trigger 里的仓库名**（Cloud Build 不重定向）。

---

### F2. ★ "一条 build = 一条 check"

> **Cloud Build 一次 build = PR 上的一条 check。**
> 你的 build config 里 4 个 step → PR 上**不是** 4 条 check，而是 **1 条**。

| 方案 | 门禁里要填的名字 | 工作量 | 评价 |
|---|---|---|---|
| **A · 3 个 trigger + 3 份 config** | Cloud Build 生成的 context 名（形如 `gcb/pr-ci-yaml`） | 小 | ✅ 零代码；但**门禁配置要改** |
| **B · 1 个 trigger + 自研回写器写三条 check** | 自己定的名字（`YAML 语法校验`…） | 中（~200 行） | ✅ **门禁零改动**、名字可控、可带详细日志 |
| **C · 1 个 trigger + 1 条聚合 check** | 1 个名字 | 小 | ⚠️ 失败原因挤在一条里 |

---

### F3. 薄层触发器（架构 B）★ **本方案已选定**

**是什么**
自研的**小服务**：收 GitHub webhook → 决定要不要触发 → 触发 Cloud Build →
等结果 → **回写 GitHub check**（名字完全自控）。

**为什么是它（Q1 已定：Actions 完全禁用）**
既然触发和回写都必须自己做，就**一次做到位**——不做"依赖 Cloud Build 官方 trigger"
的架构 A。

**它带来的三件事**
1. **check 名字完全可控**（不依赖 Cloud Build 生成的 `gcb/<trigger>`）→ 由注册表管理。
2. **增量语义可控**——触发器手里就有 PR 号和 changed files，直接当 substitutions 传进去。
3. **兜底能力强**——超时（>15 分钟）没等到 build 结果 → **主动写一条失败 check**，
   避免 PR 永远停在 "Expected — Waiting for status"。

**它的职责边界（严格）**

| 它做 | 它**不做** |
|---|---|
| 收 webhook → 验签 → 去重 → 入队 | ★ **不判定合规**（判定在 Cloud Build 的 step 里） |
| 决定要不要触发这次 CI | ★ **不改代码** |
| 触发 Cloud Build 并传参（SHA / base / changed files） | ★ **不查 CR 平台** |
| 回写 build 结果为 check run | ★ **不部署**（部署是 Argo CD 的事） |
| 超时兜底：主动写一条 failure check | ★ **不做审批** |

---

### F4. Cloud Build 的容器模型（★ 四个实测坑）

| # | 坑 | 现象 | 解法 |
|---|---|---|---|
| 1 | **step 之间只有 `/workspace` 共享** | step1 装的 `make`，step2 里 `command not found` | 工具装进 `.tools`，每个 step 显式把 `.tools/bin` 放进 `PATH` |
| 2 | **builder 镜像太干净** | `ubuntu:22.04` 里 make / curl / python3 一个都没有 | 改用 `python:3.11`（full），自带 make/curl/python3/git/tar |
| 3 | **curl 只在下载时需要** | 后续 step 因"没有 curl"直接失败 | 安装脚本只在真要下载时才检查 curl |
| 4 | **本地与 CI 抢同一个工具目录** | 本地 mac 的 helm 被当 linux 版执行 → exec format error | 工具目录按平台分：`.tools/<os>-<arch>/bin` |

---

### F5. 增量语义（只看本次改动）

**为什么必须做**
> 全仓库扫描会让历史遗留错误**永远红**，久而久之大家就学会无视它 ——
> **这是 CI 最常见的死法**。

**实现方式**
| 办法 | 怎么做 | 评价 |
|---|---|---|
| ① GitHub API 取改动清单 | build 里调 `GET /repos/{o}/{r}/pulls/{n}/files` → 写进 `changed.txt` | ✅ 与 Actions 版语义一致；需要 token |
| ② git diff | `git diff --name-only <base>...HEAD` | ✅ 无需 API；**但要先确认 PR trigger 下能拿到 base SHA** |
| ③ 干脆全量检查 | 扫全仓库 | ⚠️ **不推荐** |

---

### F6. "本地和 CI 跑同一条命令"

**是什么**
用 **Makefile** 作为解耦层：本地 `make test-yaml` 和 CI build config 跑的是同一条命令。

**为什么值钱**
- 开发者本地能复现 CI 的每一个结论
- CI 挂了不用猜"是不是环境问题"
- 唯一真相源是那个命令，而不是"本地脚本"和"CI 脚本"两份

**★ 一个根本差异**
> Make 的世界模型是"**文件 + 时间戳**"，Argo CD 是"**内容 + 实际状态**"。
> 新 clone 后所有文件时间戳相同 → Make 认为"都是最新的"，什么也不做。
>
> → **"新版本"的唯一权威是 commit SHA**。
> 用 make 做生成时，**幂等键必须是内容哈希或 SHA，不是时间戳**。

**⚠️ Make 不是门禁**
Makefile 在仓库里 → **能改 Makefile 的人就能改掉检查规则**。
所以它只能是"**人的入口**"和"**仓库的可执行文档**"，
真正的强制力必须在 **Ruleset（GitHub 服务端）**。

> ★ 分工一句话：
> **Make 管「怎么做事」，GitHub 管「准不准做」，Argo CD 管「做完没有」。**

---

## G. 企业特有概念

### G1. CR（Change Request / 变更单）

**是什么**
企业内部变更管理系统里的**单据**：谁提的、什么内容、状态、审批人、有效期、目标环境。

> ★ **本文档里的 CR 一律指 Change Request（变更单）**，
> 不是 Certificate Authority，也不是 Code Review。

**在这条链路上的位置**
CR 平台是**审批的真相源**，CR Check 是它的**只读客户端**。

**★ 核心规则（R1~R7）**

| 规则 | 检查什么 | 关键结论 |
|---|---|---|
| **R1** | 从 PR 里解析出 CR 号 | 三个载体：label `cr/<id>`、正文 `Change-Request:` 标记、标题前缀 |
| **R1a** | CR 号唯一 | 多个来源解析出不同号 → 判不通过 |
| **R2** | CR 在平台存在 | 不存在 → 不通过 |
| **R3** | CR 状态可执行 | 白名单 `allowedExecutableStatuses: [approved, implement]`；**其余一律不通过** |
| **R4** | 审批充分 | `minApprovals` + `forbidSelfApproval` + 审批人白名单 |
| **R5** | 目标环境匹配 | CR 的 `targetEnv` 必须与分支映射出的环境一致 |
| **R6** | CR 有效期覆盖当前时刻 | `now ∈ [validFrom, validTo]` |
| **R6w** | 维护窗口 | 按 **IANA 时区名** 判断，支持跨零点 |
| **R7** | CR 未被其他 PR 占用 | 防"一张 CR 被两个 PR 重复上线" |

---

### G2. ★ fail-closed

**是什么**
**不确定时判不通过**（安全方向），而不是判通过（开门方向）。

**为什么这是默认值**
CR 平台新增一个状态但没同步 `statusAliases` → 结果是"判为 unknown = 不通过"——
**这是安全的失败方向**。反过来（unknown = 通过）就是一个静默的门禁缺口。

**在代码里的体现**
- 平台调用失败 → 写 `failure` + 告警，**绝不写 success**
- check conclusion 只允许 `success` / `failure` / `action_required`
- `neutral` / `skipped` 被 GitHub 当作通过 → 禁止使用

---

### G3. 策略与逻辑分层

**是什么**
| 东西 | 放哪 | 改动的代价 |
|---|---|---|
| 阈值 / 名单 / 映射表 / 窗口 | ★ **YAML（`policy.yaml`）** | 走 PR + Argo CD sync，**分钟级生效** |
| 判定逻辑本身（怎么算"审批充分"） | **Go 代码** | 要 CI + 发版 |

> ★ 把逻辑写死在 YAML 里 → 复杂规则没法表达；
> 把阈值写死在代码里 → 改一个数要发版。**分开。**

---

### G4. 熔断开关

**是什么**
提前约定"**谁有权、用什么方式、在多久内**"临时降级门禁
（把 check 从 required 移除 / 临时 `disabled` ruleset）。

**★ 纪律**
> **不要把"App 挂了"做成"自动放行"。**
> 那等于门禁有个后门，攻击者只要让 App 挂掉就能绕过。
> 熔断必须是**人工、有时限、有审计**的动作。

---

## 附：一眼分辨表

| 你听到的 | 它其实是 | 关键差异 |
|---|---|---|
| "bot" | 三种之一：bot user / GitHub App / Actions 内置身份 | 看名字有没有 `[bot]` + 在不在 Settings → Apps |
| "webhook" | 四种之一：仓库 webhook / App webhook / Cloud Build trigger / 中转服务 | 看 Payload URL 的域名 |
| "check" | Check Run 或 Commit Status | 看 API 是 `check-runs` 还是 `statuses` |
| "environment" | GitHub Environment / K8s Namespace / AppProject | 看谁的所有者 |
| "窗口" | 维护窗口（CR Check）/ CR 有效期（CR 平台）/ 同步窗口（Argo CD） | 看判定发生在哪一层 |
| "PR" | GitHub PR / 内部 CR 单 | ★ CR ≠ PR，PR 在 GitHub 上，CR 在内部平台上 |

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/02-flow-detail]] · [[Release/architecture/03-architecture-review]] ·
  [[Release/architecture/04-explaining-to-novices]] · [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/argocd-topics/git-apps/11-github-app-concepts]] ·
  [[ucp/argocd-topics/git-apps/12-webhook-push-vs-pull]] ·
  [[ucp/argocd-topics/git-apps/13-cr-check-go-design]] ·
  [[ucp/argocd-topics/git-apps/14-rulesets-and-gitapp-gate]] ·
  [[ucp/argocd-topics/04-appproject-rbac]] ·
  [[ucp/argocd-topics/05-appset]] ·
  [[ucp/argocd-topics/07-repository-githubapp]] ·
  [[ucp/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications]] ·
  [[ucp/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync]] ·
  [[ucp/argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection]]
- 仓库导航：[[ucp/ucp-mindmap]] · [[ucp/argocd-mindmap]]
