---
title: 04 · 面向新人的讲解材料
created: 2026-11-30
type: architecture
status: current
---

# 04 · 面向新人的讲解材料

> **这份文档的目标**
>
> 让一个**完全不懂 GitOps、不懂 Argo CD、可能也不太熟 GitHub API** 的人，
> 在 **30 分钟内**能理解这套系统在干什么、为什么这么设计、以及**为什么不能拆开**。

---

## 0. 先记住这五句话

如果时间只够讲五句话，讲这五句：

1. **GitHub 是唯一的账本。** 谁提了什么、合没合、部署成没成，全记在 GitHub 上。
2. **Argo CD 是干活的。** 它只做一件事：把 Git 里的 YAML 变成集群里真实运行的东西。
3. **我们的 GitHub App 是裁判。** 它回答"这次变更合不合规"，不合规就把合并按钮变灰。
4. **CI 校验在 Cloud Build 上跑**，不在 GitHub 上跑——因为企业不让源码跑到 GitHub 的机器上。
5. **CR（变更单）是企业特有的第三道关。** 生产变更必须有一张内部变更单，
   它得是"已批准"状态，而且合并得落在维护窗口里。

---

## 1. 三段式讲法（按这个顺序讲）

### 第一段：我们其实在造一个"公司内部的部署审批系统"

> "想象一下，公司规定：**任何上生产的改动，必须先有一张变更单**，
> 变更单得已经批准，而且必须在规定的维护窗口里动手。
> 这个规定是内部平台上写的，GitHub 并不知道。"
>
> "现在的问题是：**GitHub 不知道这件事**。
> 它只看得到'有没有人 approve 了 PR'，看不到'内部变更单批没批'。
> 所以有人就在 GitHub 上开了个后门——改代码、骗过检查、直接合并。
> 我们要做的，就是**把内部平台的结论接进 GitHub**，让 GitHub 自己就能拦住。"

**这一段建立的认知**：我们不是在"做个 CI"，我们是在**给 GitHub 装一个它原本没有的判断能力**。

---

### 第二段：所以我们需要在 GitHub 上"说话"

> "GitHub 有个机制叫 **check**：任何人都可以在某个 commit 上挂一条结论，
> 比如'这个检查通过了'或'这个检查失败了'。
> 而 GitHub 的分支保护规则可以要求：**指定名字的 check 必须是绿的，才准合并**。"
>
> "这就是我们要用的**唯一接口**。我们写一个服务，它：
> 1. 监听 GitHub 的 PR 事件；
> 2. 去查内部变更单平台；
> 3. 判断合不合规；
> 4. 在 PR 上写一条名叫 `cr/prod-validation` 的 check，绿色或红色。"
>
> "然后在 GitHub 的规则里，把 `cr/prod-validation` 设成**必须为绿**。
> **从此，不合规的 PR 合并按钮就是灰的。**"

**这一段建立的认知**：整个系统的核心是**一个名字**——check 的名字。
GitHub 只认这个名字，我们的规则、CR Check 的配置、CI 的配置全都要和它对齐。

---

### 第三段：GitHub 之外还有两个角色

> "GitHub 只是一个账本，真正把配置落到集群里的是 **Argo CD**。
> Argo CD 的工作很简单：不停地去看 Git 里的 YAML 有没有变，
> 变了就去集群里改。**它自己不做任何审批判断**。"
>
> "所以整体是三个人：
> - **Argo CD = 执行者**（动手）
> - **CR Check / CI Test = 裁判**（判定）
> - **GitHub = 账本 + 仲裁**（记账，并且强制执行裁判的结论）"
>
> "还有一件事：**它们不直接互相调用**。
> Argo CD 不问 CR Check '我能合了吗'，CR Check 也不问 Argo CD '部署成功了吗'。
> **它们只通过 GitHub 上的状态说话。**"

**这一段建立的认知**：**解耦**。这是为什么"GitHub 是唯一总线"这句话这么重要。

---

## 2. 一次完整流程（讲给新人听的版本）

```
①  开发者改 YAML，push，开 PR
       │
②  GitHub 同时通知两个服务：
       │
       ├──▶ CI Test     → 去 Cloud Build 跑 YAML/Helm 语法校验
       │                      └─▶ 结果写回一条 check："语法校验"
       │
       └──▶ CR Check    → 去内部平台查这张变更单
                              ├─ 存在吗？
                              ├─ 状态是"已批准/实施中"吗？
                              ├─ 审批够人数吗？有没有自己批自己？
                              ├─ 目标环境对得上吗？（这张单是给 prd 的，PR 却是要合 prod）
                              ├─ 还在有效期内吗？
                              └─ 现在在维护窗口里吗？
                             └─▶ 结果写回一条 check："变更单校验"
       │
③  GitHub 规则检查：这两条 check 都绿吗？评审够 2 个人吗？CODEOWNERS 批了吗？
       │                是不是只有 production 环境才需要这张变更单？
       │                → 全过才放行
       │
④  合并 → 触发 Argo CD → 部署到集群
       │
⑤  Argo CD 把结果写回 GitHub（"部署成功"）→ 闭环
```

---

## 3. 六个最容易讲错 / 最容易被误解的点

> ★ 这一节是这份文档**最值钱的部分**。前面讲清楚了，
> 但听众真正会记住的往往是下面这六个误解。

### 误解 1：「Bot 就是一个机器人账号」

**错。** GitHub 上有**三种**不同的东西都叫 bot：

| 你看到的 | 它其实是 |
|---|---|
| 被加进 collaborator 的 `xxx-bot` | 一个**真实的人账号**，权限靠 role |
| `xxx[bot]`（在 Settings → Apps 里） | ★ **GitHub App**——一个**应用身份** |
| `github-actions[bot]` | Actions 的内置身份 |

**为什么要分清**：GitHub App 的权限是**几十项细粒度 permission**、token **1 小时过期**、
能被 webhook 推事件、审计上记在 **App 名下**（能看出是谁的锅）。
人账号做不到这些，而且离职/轮换就乱。

> **一句话区分法**：能在 Collaborators 里被邀请的 = 人账号；
> 带 `[bot]` 且在 Settings → Apps 里的 = App。

---

### 误解 2：「Webhook 就是"那个接收事件的东西"」

**要分清四样东西：**

| 名字 | 它做什么 |
|---|---|
| **仓库 Webhook** | "有事件了，我 POST 到这个 URL" —— **它没有权限，读写仓库都不行** |
| **GitHub App 的 Webhook** | 同上，但属于某个 App，能换 token |
| **Cloud Build webhook trigger** | "收到 POST，我起一次构建" —— ★ **它不认识 GitHub，不会回写 check** |
| **我们自己的中转服务** | 收事件 → 触发构建 → **回写 check**（名字完全自控） |

**最容易踩的坑**：以为"用了 Cloud Build 的 webhook trigger，build 结果会自动变成 GitHub 上的绿勾"。
**不会。** webhook trigger 只负责"起构建"，回写得自己写。

---

### 误解 3：「required check 会在合并的那一刻重新跑一遍」

**★ 这是整套架构里最隐蔽、也最贵的误解。**

> GitHub 的规则是：**"看这个 commit 上有没有一条名叫 X 的 check，且它是绿的"**。
> **它不会在合并时刻重新执行任何判定。**

所以：
```
10:00  校验通过 → check 变绿 ✅
10:05  维护窗口关闭
10:30  有人点合并 → GitHub 看到"绿的" → 放行 ❌
```

**解法**：必须有**第二个触发源**——定时重扫（每几分钟重新判一次）、
或者合并队列（GitHub 唯一会在合并时刻发事件的机制）、或者让变更单平台回调我们。

> **推论**：**纯事件驱动的门禁天生有漏洞**，因为"时间过去了"这件事不产生事件。

---

### 误解 4：「Webhook 挂了 GitHub 会重投，所以不用担心丢事件」

**★ 假。GitHub 官方明确：失败的 webhook 投递不会自动重投。**

后果：服务重启 5 分钟 → 那 5 分钟的事件**永久丢失** → PR 上永远没有 check →
**全员卡住**。

**解法**：**定时重扫是必做项，不是可选项**。
每几分钟把所有"受管分支上还开着的 PR"重新判一遍，把结论覆盖上去。
这**一举两得**——既补漏事件，也解决"窗口过期"。

---

### 误解 5：「check 挂了应该是'跳过'或者'中性'，这样不挡人」

**★ 危险。GitHub 把 `skipped` 和 `neutral` 当作"通过"。**

> 写 `skipped` = 开门。**只允许写三种**：
> `success` / `failure` / `action_required`。

而且"系统异常"（比如变更单平台挂了）**必须写 `failure` + 告警**，
**绝不能写 success**。这叫 **fail-closed**：**不确定的时候，判不通过**——
因为"安全方向"是拦住人，而不是放人。

---

### 误解 6：「merge queue 能顺便解决上面的问题」

**不能，而且第一期不要做。**

合并队列解决的是"**批量合并时的竞态**"（10 个人同时改一个集群）。
而我们的核心诉求是"**校验 + 批准 + 可控执行**"——
后者用 **Ruleset + CR Check** 就能满足 90%。

而且**没有 Actions 的时候**，合并队列需要额外投入（能不能订阅 `merge_group` 事件、
check 能不能报到合并组那个 ref 上，都需要实测）。

**兜底**：用 **Argo CD 的同步窗口**在集群侧做串行化。

---

## 4. 三个必须讲清的"为什么"

### 为什么不用 GitHub Actions？（这是企业合规问题，不是技术偏好）

> ★ **已定（2026-11-30）：Actions 完全禁用。**
> CI 校验由自研逻辑调用 **GCP Cloud Build** 执行。

> **Actions 的执行体是 GitHub 托管的 runner**——
> 也就是说：**你的源码被 checkout 到 GitHub 的机器上，
> 在 GitHub 的网络、磁盘、镜像、账号体系里执行。**

| 维度 | Actions（托管 runner） | 我们自己的方案 |
|---|---|---|
| 代码在哪跑 | **GitHub 的机器** | 我们的 Cloud Build / 集群 |
| 源码经过谁 | GitHub | 只有我们自己 |
| 依赖下载出口 | GitHub 的出口 IP | 我们的出口 IP（可白名单、可审计） |
| 执行环境 | GitHub 镜像（不可改） | 自己的镜像（可钉版本、可离线） |
| 日志与制品留存 | GitHub | 自己的存储（保留期自定、可脱敏） |
| 触达外网 | 受 GitHub 策略限制 | 我们说了算 |

> ★ **企业合规里最常见的红线正是这一条**：
> "源码与构建产物不得离开组织可控的环境"。
>
> **必须诚实的澄清**：自建执行体解决的是"**执行体归属**"，
> 它**不能**让源码不出 GitHub——除非代码压根不在 GitHub 上。
> 代码是从 GitHub 拉到你自己的机器上执行的（**拉取动作发生在你这边**）。

### 为什么不用 GitHub 原生的分支保护，要用 Ruleset？

分支保护（旧机制）也能做。但 Ruleset 有两个决定性优势：

1. **Ruleset 活在 GitHub 服务端，workflow 文件活在仓库里。**
   能改 workflow 文件的人，就能改掉检查规则。**Ruleset 改不了。**
2. **Ruleset 能限定"这条 check 必须来自某个 App"**（`integration_id`）。
   否则任何人造一个同名的绿 check 就能骗过门禁。

### ★ 禁用 Actions 之后，我们自己接手了什么、失去了什么？

**接手的（我们要写的代码）**
| Actions 原本提供 | 现在谁做 |
|---|---|
| 事件源（`on: pull_request`） | **我们的 GitHub App 收 webhook** |
| 回写 Check Run | **我们的 App 调 Checks API** |
| 触发编排 / 并发取消 | **我们自己做**（队列 + 幂等键） |
| 执行环境 | Cloud Build（Google 托管） |

**失去的（没有等价物的）**
| 失去的能力 | 后果 |
|---|---|
| **跑项目的真实单测 / 集成测试** | ★ 这类能力只能由 runner 提供 → **要另找外部 CI**。这是禁用 Actions 的直接代价，**必须向业务方说清楚** |
| **PR 页面的 "Re-run jobs" 按钮** | 要自己提供重跑入口（`POST /ci/retry` 或 `gcloud builds triggers run`） |
| **矩阵 / 缓存** | 要么拆多个 build config，要么自己造 |
| **`required_workflows`**（组织级强制跑某个 workflow） | 没有等价物 → 改用**组织级 Ruleset + required status check** |

> ★ **一句话总结这个取舍**：
> 我们用**多写几百行胶水代码**，换回**执行体归属权**（源码和构建产物不离开组织可控环境）。
> 这笔买卖对企业客户是划算的，但对**要跑真实单测**的团队是笔亏本买卖——
> 所以那个缺口要**单独规划**，不能假装它不存在。

### 为什么校验器不能直接改代码？

如果校验器发现 YAML 有错，**顺手就改了**，会出三个问题：

1. **审计说不清**——日志里分不清"系统判定它有问题"和"系统自己改了"。
2. **权限过大**——能改代码的 App，权限边界一下子模糊了。
3. **用户失去知情权**——用户提交的东西被改了，他不知道。

> ★ **纪律**：**校验器只判、不改。修复是一个独立的动作，由独立的身份执行。**
> （这是未来做 CWE 自动修复时的架构基础，见 `03-architecture-review.md` §10.1）

---

## 5. 一张"谁是谁"的速查卡

```
GitHub Enterprise Server
├── 仓库 / PR / 分支        ← 用户唯一的输入界面
├── Ruleset                 ← 强制力（服务端执行，不需要 runner）
│     └── required_status_checks
│           ├── context: "cr/prod-validation"      ← ★ 名字契约
│           └── integration_id: <CR Check App ID>   ← ★ 来源契约
├── Environment             ← 部署保护（谁能批、批完等多久）
└── Deployment              ← 部署记录（部署成没成）

GitHub App（我们的）              权限                干什么
├── CR Check                    Checks: Write       判定变更单合规性
├── CI Test                     Checks: Write       跑内容校验
├── Argo CD（读代码）            Contents: Read      拉 manifests
└── Notifications（回写）        Deployments/Statuses/Checks: Write   播报部署结果

外部
├── CR 变更单平台               ← 审批的真相源（我们只读）
├── Cloud Build                 ← CI 校验的执行环境
└── Argo CD                     ← 执行者：把 Git 变成集群现实
     ├── Application / ApplicationSet   ← 管什么
     ├── AppProject                      ← 权限边界 + 同步窗口
     └── Gatekeeper (集群内)             ← 准入门（最后一道）
```

---

## 6. 三个不同听众的三种讲法

| 听众 | 关心什么 | 从哪开始讲 | 强调什么 |
|---|---|---|---|
| **业务方 / 审批人** | "我批的东西会不会被绕过？" | 第一段 + §2 流程 | 门禁不可绕过；出问题找谁 |
| **应用开发者** | "为什么我的 PR 合不了？" | §2 流程 + 误解 1/2/5 | check 名字要对齐；失败原因在哪看 |
| **平台 / SRE** | "这套东西怎么运维？" | `02-flow-detail.md` + `03-architecture-review.md` | 兜底、巡检、熔断、灰度 |

---

## 7. 讲完之后，对方最可能问的 5 个问题

| 问题 | 一句话回答 |
|---|---|
| 「那能不能绕过 GitHub 直接改集群？」 | **能**。所以最后还有一道 Gatekeeper 准入门，绕过 Argo CD 也绕不过它。三层门禁各管一段 |
| 「Argo CD 出问题整个平台就瘫了？」 | 不会。控制面宕机**不影响已创建的资源**，只影响"变更和漂移修复"。但要监控并演练恢复 |
| 「GitHub 挂了怎么办？」 | Argo CD 靠定时轮询（默认 2–3 分钟）仍能收敛；门禁这边则是 fail-closed（挡住合并），这是安全方向 |
| 「这套东西的审计记录在哪？」 | 三处：Git 历史（谁改了什么）、check run（谁被判合不合法）、CR 平台（变更单本身）；部署结果回写到 GitHub 的 commit status / deployment |
| 「以后要加别的校验怎么办？」 | 校验器是**可扩展**的：内容校验（YAML/Helm/Kustomize）跑在 Cloud Build 里，变更单校验在 CR Check 里；两者都产出同一种东西——**GitHub 上的一条 check**。门禁那边完全不用改 |

---

## 8. 一页纸总结（可以直接贴）

```markdown
# 这套系统在干什么

**GitHub 是唯一的账本，Argo CD 是执行者，我们的 GitHub App 是裁判。**

用户只跟 GitHub 打交道：改 YAML → 开 PR → 评审 → 合并。
合并之前，GitHub 自己会拦住不合规的 PR；合并之后，Argo CD 把结果落到集群，
再把部署结果写回 GitHub。

## 三个角色

| 角色 | 是谁 | 干什么 |
|---|---|---|
| 账本 + 仲裁 | GitHub (GHES) | 记状态、强制执行门禁 |
| 裁判 | CR Check（GitHub App） | 查内部变更单，判合不合规，写 check |
| 执行者 | Argo CD | 把 Git 变成集群现实 |

## 为什么门禁能生效

GitHub 的规则要求"名叫 `cr/prod-validation` 的 check 必须是绿的"。
这条 check 由我们的 App 写。**名字对齐 = 门禁生效；对不上 = 全员卡住（静默）。**

## 三条最重要的纪律

1. **写 check 的和执行部署的必须不是同一个 App**（不能自己给自己发合格证）
2. **不确定 = 判不通过**（fail-closed）；check 结论只能写 success/failure/action_required
3. **定时重扫是必做项**（GitHub 不会重投失败的 webhook；required check 也不会在合并时重判）
```

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/01-core-concepts]] · [[Release/architecture/02-flow-detail]] ·
  [[Release/architecture/03-architecture-review]] · [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/argocd-topics/git-apps/11-github-app-concepts]] ·
  [[ucp/argocd-topics/git-apps/12-webhook-push-vs-pull]] ·
  [[ucp/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix]]
- 仓库导航：[[ucp/ucp-mindmap]] · [[ucp/argocd-mindmap]]
