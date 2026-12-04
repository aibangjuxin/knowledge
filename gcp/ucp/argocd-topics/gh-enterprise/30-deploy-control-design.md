# 30 · Deploy Control 设计：CD 阶段的 CR 门禁 × 维护窗口 × Argo CD × 状态回写

> **直接回答**：
> 「开发提交 YAML 变更，commit 里带 CR 号。系统校验 CR 审批与使用窗口；
> 合并后由我们自己的服务（**Deploy Control**）触发 Argo CD，并把部署结果与 CR 关联、留下审计。
> PR 阶段（CI）已有 CR Check；**CD 阶段必须对即将执行的实际版本和当时的 CR 再次校验**，
> 才能决定是否允许生产 sync。
> 另外：以前部署完 API 我们手动 curl 一下返回 200 就算 OK，
> 但 Argo CD 的"完成"动作要拆成很多状态和值 —— 这部分需要定义。
> CR 的窗口期如果只有 2 小时，必须在窗口内做完，没做完状态要返回失败并留记录。」

> **一句话结论**
> ★ **Deploy Control = CR Check 的 CD 阶段孪生体**：
> 同一个 CR 平台客户端、同一套窗口规则、同一套审计 sink，
> 换个位置（PR 阶段 → 部署阶段）和换套输出（check run → 部署状态回写）。
>
> 四条主链路，对应四个必须存在的构件：
>
> | # | 你的需求 | 对应构件 | 必须定义清楚的东西 |
> |---|---|---|---|
> | 1 | 校验 CR 是否在窗口内 | **闸门 Gate** | 两个时间条件（CR 有效期 × 固定维护窗口）+ 版本一致性 |
> | 2 | 只有窗口内才能执行 | **窗口与超时模型** | 4 个 deadline + 窗口到期的 3 种语义 |
> | 3 | 执行后触发 Argo CD | **触发器 + 状态机** | 10 个部署状态 + 单调转移 + 幂等键 |
> | 4 | 完成后更新状态 | **完成通知 + 回写 + 审计** | Argo CD → 我们的通知通道（Notifications webhook 主 + 轮询兜底）+ GitHub/账本出口 + 幂等/乱序/补偿 + 不可变证据链 |

> ★ **三个前提（来自你们的现状，已写进本文设计）**：
> ① **生产关闭 Argo CD 自动同步** —— Deploy Control 是唯一部署入口（否则 CR 门禁形同虚设）；
> ② **CR 平台只有「创建 CR + 审批人 + 窗口时间」，没有写接口** —— Deploy Control 对 CR **只读**，
>    "结果回写到 CR 平台"这条路不存在，出口改为 **GitHub + 自有账本**（§6.6）；
> ③ **CR 的窗口结束 = CR 在平台侧自动关闭** —— 窗口不可延期、不可写状态，
>    **我们唯一的责任是「窗口内把动作做完」**，否则作废（§4.3）。
>
> ★ **你提到的"curl 200 就 OK"，在 Argo CD 场景必须升级成三层验证**：
> **L1 资源已更新（Argo CD 说了算）→ L2 冒烟可用（Hook/Job 说了算）→ L3 业务断言（外部说了算）**，
> 而且**"资源已更新"与"验证已通过"必须是两个不同的信号**（否则失败会被误读成没部署上去）。

---

## 目录

| 章节 | 内容 | 一句话 |
|---|---|---|
| [0](#0-定位：它是什么，不是什么) | 定位与边界 | Deploy Control 与 CR Check / CD Driver 的三角分工 |
| [1](#1-核心概念表) | 核心概念表 | 12 个术语的定义与归属 |
| [2](#2-端到端流程) | 端到端流程 | PR 阶段 → CD 阶段的完整链路与时序 |
| [3](#3-★-部署状态机：部署完成不是一个布尔) | ★ 部署状态机 | "部署完成"不是一个布尔：10 状态 + 转移 + 单调性 |
| [4](#4-★-窗口与超时的统一模型) | ★ 窗口与超时 | 两个时间条件、4 个 deadline、窗口到期 3 语义 |
| [5](#5-★-验证层：同步成功-≠-业务可用) | ★ 验证层 | curl 200 的 Argo CD 等价物：三层验证 + 双信号 |
| [6](#6-★-完成通知与状态回写（本题核心）) | ★ 完成通知与回写 | **Argo CD 完成后怎么通知 Deploy Control**：Notifications webhook（主）+ 轮询（兜底）+ GitHub 旁路 |
| [7](#7-审计与证据链) | 审计与证据链 | 每条状态转移一条不可变记录 + 能回答的问题清单 |
| [8](#8-★-评估点清单) | ★ 评估点清单 | 9 类评估点（G/W/I/A/V/**N**/R/C/O），逐条标 P0/P1/P2 |
| [9](#9-架构与组件) | 架构与组件 | 复用 cr-check 的哪些包 + 新增什么 + 部署形态 |
| [10](#10-幂等、并发、限流、重试) | 幂等/并发/限流 | 幂等键、互斥、队列、退避 |
| [11](#11-降级与-fail-closed) | 降级与 fail-closed | 每个依赖挂了怎么办 |
| [12](#12-与既有方案的接缝) | 接缝 | CR Check / CD Driver / Notifications / Ruleset |
| [13](#13-落地顺序（m0m6，防锁死）) | 落地顺序 | 防锁死的 7 步 |
| [14](#14-反模式清单) | 反模式 | 10 个禁止 |
| [15](#15-待拍板清单) | 待拍板 | 需要签字的 12 件事 |

---

## 0. 定位：它是什么，不是什么

### 0.1 三兄弟的分工（别搞混）

| 角色 | 阶段 | 回答的问题 | 谁批准它做事 | 现状 |
|---|---|---|---|---|
| **CR Check** | **CI / PR 阶段** | 「这份变更**能不能合并**？」 | GitHub required status check | ✅ 已实现（[git-apps/cr-check/](../git-apps/cr-check/)） |
| **Deploy Control** | **CD / 部署阶段** | 「**能不能现在**把这一版**部署上去**？」 | CR 平台 + 窗口 + 部署记录 | 🔨 本文设计 |
| **CD Driver** | **CD / 部署阶段** | 「怎么把 Argo CD 的 sync 按下去？」 | 策略配置 | 📄 设计稿（[23](./23-cd-driver-and-argocd-api-sync.md)） |

> ★ **关键区分**：
> **CD Driver 是"手"（怎么调 API），Deploy Control 是"脑 + 手"（能不能调、调完怎么记账）。**
> → **建议：Deploy Control 内部直接复用 Driver 的 Argo CD 调用层**，不要两个服务各写一套 sync 逻辑。
> 或者更省事：**Deploy Control 就是 CD Driver 的 CR-aware 超集**（见 §12.1 两种合并方式）。

### 0.2 Deploy Control 是什么

| 是 | 不是 |
|---|---|
| 一个**部署编排器 + 裁判 + 记账员** | ❌ 不是 Argo CD 的替代品（它不 apply 资源） |
| 一个**状态的权威持有者**（对"这次部署"而言） | ❌ 不是 CR 平台的替代品（CR 平台仍是 CR 状态的权威） |
| 一个**证据链的产出者**（每次部署可追溯） | ❌ 不是 CI（YAML 语法校验、渲染校验已在 PR 阶段做完） |
| 一个**幂等、可重放、可审计**的流水线 | ❌ 不是"一个 curl 脚本 + 一个 while 循环" |

### 0.3 ★ 一条最重要的边界：Deploy Control 不碰业务判定

> **CI 阶段已经做完的事，CD 阶段不要重做**：
> YAML 语法、schema、Kustomize 渲染、依赖完整性、镜像存在性 —— 这些在 PR 阶段就 fail 掉了，
> **CD 阶段只重做"会随时间变化"的那部分判定**：
>
> | 判定项 | 何时会变 | 阶段 | 谁做 |
> |---|---|---|---|
> | YAML 语法 / schema | 不会（内容不变就不变） | CI | CR Check / CI |
> | 渲染结果 | 不会 | CI | CI（render-check） |
> | **CR 审批状态** | ✅ 会变（可能被撤销/驳回） | **CD 必重判** | **Deploy Control** |
> | **CR 有效期 / 维护窗口** | ✅ 会变（时间在走） | **CD 必重判** | **Deploy Control** |
> | **目标 revision 是否仍是 CR 关联的那一版** | ✅ 会变（可能又推了新提交） | **CD 必重判** | **Deploy Control** |
> | 集群侧健康 | ✅ 会变 | CD | Argo CD / 验证层 |
>
> ★ **一句话**：**CI 判"内容对不对"，CD 判"现在能不能、这一版是不是、做完算不算成功"。**
> 这条边界如果搞混，Deploy Control 会长成一个什么都做的巨型服务，最后既慢又不可靠。

---

## 1. 核心概念表

| # | 概念 | 定义 | 权威方 | 在哪里 |
|---|---|---|---|---|
| C1 | **CR（Change Request）** | 一张变更单：申请 + 审批 + 有效期 + 目标环境 | **CR 平台（对 Deploy Control 只读）** | [crplatform.ChangeRequest](../git-apps/cr-check/internal/crplatform/crplatform.go) |
| C2 | **CR 状态** | draft / reviewing / approved / implement / rejected / cancelled / expired | CR 平台（**白名单之外 = unknown = 不通过**） | 同上 |
| C3 | **固定维护窗口** | 按周重复的固定发布时段（如周一至周五 02:00–04:00），TZ 感知，左闭右开 | Deploy Control 策略（**但要与 CR 平台一致**） | [rules.Window](../git-apps/cr-check/internal/rules/window.go) |
| C4 | **CR 有效期** | 这张 CR 自己的 validFrom / validTo（你说的"2 小时窗口"多半是这个） | CR 平台 | crplatform |
| C5 | **部署记录（Deploy Record）** | 一次部署尝试的持久化实体：唯一键、状态、证据、幂等键 | **Deploy Control**（唯一权威） | 新增 |
| C6 | **部署状态机** | 一次部署从"排队"到"终态"的 10 个状态与合法转移 | Deploy Control | 新增（本文 §3） |
| C7 | **闸门（Gate）** | 部署前的一次性判定：CR 可执行 ∧ 版本一致 ∧ 窗口内 | Deploy Control | 新增（本文 §3.2） |
| C8 | **验证（Verification）** | 部署后证明"业务真的可用"的检查（L1/L2/L3） | 验证器 / Argo CD | 本文 §5 |
| C9 | **回写（Write-back）** | 把部署结论写回 CR 平台 / GitHub | Deploy Control | 本文 §6 |
| C10 | **审计（Audit）** | 每次状态转移一条不可变记录 | Deploy Control（+ 集中日志） | [audit.Sink](../git-apps/cr-check/internal/audit/sink.go) 可直接复用 |
| C11 | **幂等键** | 同一"逻辑部署"的唯一标识 | Deploy Control | 本文 §10.1 |
| C12 | **证据链** | 能回答"生产上这一版是谁批的、什么时候上的、验证过什么" | 全部构件 | 本文 §7 |
| C13 | **完成通知** | Argo CD 把"这次同步结束了"告诉我们的事件 | **Argo CD**（Notifications） | 本文 §6.1–§6.3 |
| C14 | **关联键** | 把 Argo CD 的事件对到我们的部署记录的键：**(app, revision)** | Deploy Control | 本文 §6.3 |

> ★ **C3 与 C4 是两个独立的时间条件，必须都判** —— 这是 CR Check 里已经写明的设计
> （policy.yaml 注释原文："与 CR 平台返回的 validFrom/validTo 是两个独立的时间条件，两者都要判"）。
> Deploy Control **直接复用同一套判定**，不要自己另发明一套。

---

## 2. 端到端流程

### 2.1 全景（PR 阶段 → CD 阶段）

~~~
┌──────────────────── PR 阶段（CI，已有 CR Check）────────────────────┐
│  提交 YAML + commit 带 CR 号                                        │
│      ↓                                                                │
│  CR Check（pull_request 事件）                                        │
│    · YAML/schema/渲染（CI 已有）                                     │
│    · CR 存在？状态可执行？审批≥N？禁自审？                          │
│    · ★ 两个时间条件：固定维护窗口 ∧ CR 有效期                        │
│      ↓ 绿 check → 允许合并                                          │
└──────────────────────────────────────────────────────────────────────┘
                                ↓ 合并到 release/prod
┌──────────────────── CD 阶段（Deploy Control，本文）────────────────────┐
│  ① 触发：push / deployment 事件 / 定时巡检（三选一 + 兜底巡检）       │
│      ↓                                                                │
│  ② 闸门 Gate（★ 重新判定，不信任 PR 阶段的旧结论）                   │
│      · CR 现在还是可执行状态吗？（可能刚被撤销）                     │
│      · CR 有效期还在吗？固定维护窗口开着吗？                          │
│      · 目标 revision == CR 关联的那一版吗？（TOCTOU）                  │
│      · 目标 Application / namespace 在允许清单里吗？                    │
│      ↓ 通过 → ③ 创建部署记录（幂等键）                              │
│      ↓ 不通过 → 记录终态（Blocked/Expired）+ 回写 + 审计              │
│  ④ 触发 Argo CD：POST /applications/{name}/sync（★ 显式 revision）   │
│      ↓                                                                │
│  ⑤ 完成通知：Argo CD → Notifications(service.webhook) → 我们          │
│     ★ 兜底：我们轮询 Argo CD operationState（通知可能丢）              │
│      ↓                                                                │
│  ⑥ 验证层：L1 资源健康 → L2 冒烟 → L3 业务断言（可裁剪）             │
│      ↓                                                                │
│  ⑦ 回写：GitHub（deployment/check run/PR 评论） + 自有账本            │
│     ★ CR 平台无写接口 → 只读，不回写                                │
│      ↓                                                                │
│  ⑧ 审计：每次状态转移一条记录（append-only）                        │
└──────────────────────────────────────────────────────────────────────┘
~~~

### 2.2 八步详表

| # | 步 | 输入 | 输出 | 失败处理 |
|---|---|---|---|---|
| 1 | **触发** | push / deployment / 巡检 | 候选部署（app + revision + CR 号） | 事件丢失 → 巡检兜底（必须） |
| 2 | **识别 CR** | commit message 前缀 / PR 标签 / 分支名 | CR 号 | 识别不到 → 直接失败（不允许"无 CR 部署"） |
| 3 | **闸门** | CR 平台 + 窗口 + revision 比对 | 通过 / 阻断 + 原因 | fail-closed（见 §11） |
| 4 | **建记录** | 幂等键 | Deploy Record（状态 = Gated） | 重复 → 复用已有记录（不重复触发） |
| 5 | **触发同步** | App + 显式 revision | Argo CD operation | 幂等键已存在 → 跳过； Argo CD 忙 → 排队重试 |
| 6 | **完成通知** | Argo CD 通知（主）/ 轮询（兜底） | 状态机推进 | 通知丢失 → 轮询补；都拿不到 → 巡检兜底（§6.5） |
| 7 | **验证** | 集群/外部探针 | 验证结论 | 失败 → 终态失败（但**资源已更新**要单独记录） |
| 8 | **回写 + 审计** | 终态 | GitHub deployment/check + 账本 + 审计记录 | 回写失败 → 重试 + 死信 + 对账（见 §6.7） |

### 2.3 ★ 为什么 CD 阶段必须"再判一次"（TOCTOU）

> 这是整个设计的地基，值得单独论证。
>
> CR Check 的判定是 **PR 阶段的一次性快照**，它写在 GitHub 的 check run 上，
> 按 head SHA 查已存在的结论。CR Check 自己的代码注释已经写明了这个陷阱：
>
> ~~~
> 10:00  变更单有效 → 判定 success ✅
> 10:05  维护窗口关闭
> 10:30  有人点 Merge
>       GitHub 看到 head SHA 上有个绿 check → 放行 ❌❌❌
> ~~~
>
> **结论（CR Check 自己的教训）**：**GitHub 的 required status check 不会在 merge 时刻重新执行你的规则。**
> 所以：
> - CR Check 用 **recheck（定时重扫重评）** 缓解 PR 阶段的问题（[internal/recheck](../git-apps/cr-check/internal/recheck/recheck.go)）；
> - **但 merge 之后到实际部署之间，还有一段时间**（排队、审批人工操作、夜间发布）——
>   **这段时间里 CR 可能被撤销、窗口可能关闭、目标分支可能又推了新提交。**
> - → **Deploy Control 的闸门不是"重复劳动"，而是唯一有效的最后一道判定。**
>
> ★ 换句话说：**PR 阶段的 CR Check 是"申请受理"，CD 阶段的 Gate 是"放行执行"。**
> 前者可以放宽（快速反馈），后者必须收紧（fail-closed）。


---

## 3. ★ 部署状态机："部署完成"不是一个布尔

### 3.1 为什么必须拆

> 你说的"以前 curl 一下 200 就 OK"，在 Argo CD 场景会丢掉三类信息：
>
> | 丢失的信息 | 后果 |
> |---|---|
> | **同步成功 ≠ 业务可用** | 资源更新了但服务起不来 → 报"成功"是假阳性 |
> | **失败发生在哪一步** | 只知道"失败" → 不知道是 CR 过期、窗口关了、准入被拒、还是应用起不来 |
> | **卡在哪、卡多久** | 窗口 2 小时，第 10 分钟卡住 vs 第 110 分钟卡住，处理方式完全不同 |
>
> → **必须有一个显式的状态机**，而不是一个 success/false 布尔。

### 3.2 状态定义（13 个，四段）

| 段 | 状态 | 含义 | 是否终态 | CR 平台回写 |
|---|---|---|---|---|
| **待决** | Pending | 已识别候选部署，尚未判定 | ❌ | 不写 |
| | Gated | 闸门判定中（正在查 CR / 算窗口） | ❌ | 不写 |
| | Blocked | 闸门拒绝（CR 不可执行 / 版本不一致 / 目标越权） | ✅ | 写"部署被拒" + 原因 |
| | Waiting | 判定通过但**窗口未开 / CR 未生效**，等待中（可逆） | ❌ | 写"等待中" |
| **已放行** | Dispatched | 已向 Argo CD 发起 sync（拿到 operation） | ❌ | 写"部署中" |
| **执行中** | Syncing | Argo CD operation 运行中 | ❌ | 写"部署中"（+ 进度） |
| | Verifying | 同步完成，正在做验证（L1/L2/L3） | ❌ | 写"验证中" |
| **终态** | Succeeded | 同步成功 **且** 验证通过 | ✅ | 写"部署成功" |
| | Failed | 同步失败 **或** 验证失败 | ✅ | 写"部署失败" + 失败阶段 |
| | TimedOut | 超过 deadline（窗口到期 / 执行超时） | ✅ | 写"超时失败" + 已用时长 |
| | Expired | 一直没能进窗口 / CR 过期，从未执行 | ✅ | 写"已过期" |
| | Aborted | 人工中止 | ✅ | 写"已中止" |
| | Superseded | 目标 revision 已被更新提交取代 | ✅ | 写"已被取代" |

> ★ **Failed 必须带一个"失败阶段"字段**（gate / dispatch / sync / verify），
> 否则 CR 平台上只能看到一个"失败"，没有可操作性。

### 3.3 转移表

| 从 | 到 | 触发 | 守卫条件 |
|---|---|---|---|
| — | Pending | 收到触发（push / deployment / 巡检） | 能识别出 CR 号 |
| Pending | Gated | 闸门开始 | 目标在允许清单内 |
| Gated | Dispatched | 闸门通过 | CR 可执行 ∧ 有效期未过 ∧ 固定窗口开着 ∧ revision 一致 |
| Gated | Blocked | 闸门拒绝 | — |
| Gated | Waiting | 现在不在窗口内 | CR 仍有效（否则直接 Expired） |
| Gated | Expired | CR 有效期已过 | — |
| Waiting | Gated | 定时重试（默认 60s） | 未超过等待上限 D2 |
| Waiting | Expired | CR 有效期已过 / 超过 D2 | — |
| Dispatched | Syncing | 观测到 operation Running | — |
| Dispatched | Failed | Argo CD 立即报错 | 失败阶段 = dispatch |
| Syncing | Verifying | operation phase = Succeeded | — |
| Syncing | Failed | operation phase = Failed / Error | 失败阶段 = sync |
| Syncing | TimedOut | 超过 effective_deadline | 按 §4.3 的窗口语义处理 |
| Verifying | Succeeded | 全部必需验证通过 | — |
| Verifying | Failed | 任一必需验证失败 | 失败阶段 = verify |
| Verifying | TimedOut | 超过验证上限 D4 | — |
| 任意非终态 | Aborted | 人工 abort | 需记录操作人与理由 |
| Pending / Gated / Waiting | Superseded | 发现目标分支已有更新的 revision | — |
| 任意非终态 | TimedOut | 超过 effective_deadline | §4.3 |

### 3.4 ★ Argo CD 原始状态 → Deploy Control 状态的映射

> 判定口径必须写死，否则每次实现都会飘。
> 依据字段见 [argocd-api.md](../../argocd-api.md)（Application 状态 API）。

| Argo CD 侧 | 字段 | Deploy Control 判定 |
|---|---|---|
| operation 运行中 | status.operationState.phase = Running | Syncing |
| operation 成功 | phase = Succeeded **且** operationState.operation.syncResult.revision == 目标 revision | 进入 Verifying |
| operation 失败 | phase = Failed / Error | Failed（阶段 = sync） |
| 应用整体健康 | status.health.status（Healthy / Degraded / Progressing / Missing / Unknown） | **L1 验证输入** |
| 同步状态 | status.sync.status（Synced / OutOfSync） | OutOfSync → 视为 L1 未通过 |
| 资源明细 | syncResult.resources[].status / health / message | 定位失败资源，写进失败详情 |
| 被同步的版本 | syncResult.revision | **必须等于**我们请求的 revision，否则视为失败（防止同步到别的版本） |

> ★ **两个硬口径**：
> ① **phase = Succeeded 不等于成功** —— 还要 syncResult.revision == 请求的 revision；
> ② **Succeeded 也不等于业务可用** —— 还要过验证层（§5）。
>
> ★ **部署期间不要改 Argo CD 的 syncPolicy**（比如中途把 automated 打开/关掉），
> 因为 operation 语义会变。Deploy Control 只做"发起一次带显式 revision 的 sync"。

### 3.5 ★ 单调性与乱序防护

> 回写是异步的（GitHub / CR 平台都可能慢），**迟到的旧状态不能覆盖新状态**。

| 机制 | 做法 |
|---|---|
| **状态只前进不后退** | 状态机是单向的；不允许从 Succeeded 回到 Syncing（除非显式 reopen，新版本号） |
| **序号（sequence）** | 每条状态带单调递增的 seq；回写时携带 seq，接收方忽略 seq 更小的更新 |
| **版本号（version）** | 部署记录带 version（乐观锁）；并发更新只有一个成功 |
| **终态冻结** | 进入终态后，只允许追加"备注/证据"，不允许改状态（除非人工 reopen 并生成新版本） |
| **幂等回写** | 相同 (deploy_id, seq) 重复回写不产生新副作用 |

> ★ 这不是理论问题：**轮询 + 多写入者（Deploy Control、Argo CD Notifications、巡检任务）**
> 天然会乱序。CR Check 已经有类似问题（recheck 与 webhook 并发），它的做法是
> "LastConclusion + Flipped 计数" —— Deploy Control 需要更强的序号语义。

### 3.6 终态语义与"要不要回滚"

| 终态 | 资源是否已更新 | 系统动作 |
|---|---|---|
| Succeeded | 是 | 无 |
| Failed（阶段 = sync） | **可能部分更新** | 评估是否 rollback（回滚本身也是一次部署 → 也要 CR） |
| Failed（阶段 = verify） | 是 | **资源已更新但验证没过** → 人工决策：回滚 or 接受 |
| TimedOut | 视终止时机 | 若已终止 operation → 资源状态未知 → 人工确认 |
| Expired / Blocked / Superseded / Aborted | 否（未执行） | 无（仅记录） |

> ★ **"部署失败要不要自动回滚"必须单独拍板**（见 §15 Q8）。
> 自动回滚 = 一次没有 CR 授权的生产变更 —— **默认不做**。

---

## 4. ★ 窗口与超时的统一模型

### 4.1 两个时间条件（必须同时成立）

| 条件 | 来源 | 判定 | 违反的后果 |
|---|---|---|---|
| **T1 CR 有效期（= CR 的维护窗口）** | CR 平台 validFrom / validTo（**只读**） | now ∈ [validFrom, validTo) | Expired（**CR 在平台侧已自动关闭**，无法再操作） |
| **T2 固定维护窗口** | Deploy Control 策略（周重复，TZ） | now ∈ 窗口（左闭右开） | Waiting（还没到点） |

> ★ **CR 的窗口是「读」来的，也是「关」在平台侧的**：窗口一过，CR 在 CR 平台上就关闭了，
> **我们既不能延期它，也不能给它写状态** → 我们唯一的责任是「**窗口内把动作做完**」。
>
> ★ **这两个条件来自两个系统** → 天然存在"不一致"的风险：
> CR 平台认为在窗口内，本地策略认为不在（或反过来）。
> → **必须做对账**（§4.5），否则会出现"人以为在窗口内，系统不让发"的事故。

### 4.2 ★ 四个 deadline（预算表）

~~~
effective_deadline = min( T1.validTo ,          ← CR 自己过期
                         T2.windowEnd ,         ← 固定窗口关闭
                         D3 ,                   ← 部署执行上限（策略）
                         D4 )                   ← 验证上限（策略）

D1  闸门判定上限        （秒）  —— 查 CR 平台慢时的兜底
D2  等待窗口上限        （秒）  —— Waiting 状态最多等多久（等不到就 Expired）
D3  部署执行上限        （秒）  —— 从 Dispatched 到 Syncing 结束
D4  验证上限            （秒）  —— 从 Verifying 开始到出结论
~~~

| 场景 | 典型取值 | 说明 |
|---|---|---|
| D1 | 10s | CR 平台查询超时（API 自己的 timeout 也应一致） |
| D2 | 4h / 到 CR 过期为止 | 夜间发布可能等几小时；**不要**默认 30 分钟 |
| D3 | 30min | 大型集群首次同步可能很久；要按最慢应用估 |
| D4 | 10min | 冒烟测试通常秒级；给足重试但别无限等 |

> ★ **D3/D4 的取值必须是"从历史数据统计出来的"**，不是拍脑袋。
> 第一版可以给宽值（如 60min），但**必须记录每次实际耗时**，第二版再收紧。
> → 这正是"审计与证据链"（§7）的一个额外用途：**它是调预算的唯一依据**。

### 4.3 ★ 窗口到期的三种语义（必须选一种，写进策略）

| 语义 | 行为 | 适用 | 风险 |
|---|---|---|---|
| **S1 硬截止**（推荐默认） | 到 effective_deadline → **终止进行中的 operation** → 状态 TimedOut | 生产变更（你的需求："没做完就失败"） | 终止可能留下半更新状态 |
| **S2 宽限** | 到点后**允许继续完成**，但结果标记 window_overrun = true | 已知很慢的大应用 | 窗口形同虚设 |
| **S3 只管开始** | 只在开始时判窗口，完成时间不限 | 兼容性系统 | 窗口失去约束力 |

> ★ **你的需求明确选了 S1**（"如果没有做完，状态都要返回失败"）。本文按 **S1** 设计：
>
> **S1 的执行方式**（依据 [argocd-api.md](../../argocd-api.md) 的端点清单）：
> `DELETE /api/v1/applications/{name}/operation` —— **终止正在执行的 sync / rollback 操作**。
> → 终止后：状态 = TimedOut；**资源可能处于部分更新状态** → 必须人工确认（§3.6）。
>
> ★ **可以分环境配不同语义**：生产 S1，预发 S2；但**同一环境内不要混用**。
>
> ⚠️ 【部署前验证项】该端点需要 Argo CD 的 **applications, sync** 之外可能还需要更高权限
> （终止他人发起的 operation）。**必须核对你们 Argo CD 账号的 RBAC 能否终止 operation**，
> 否则 S1 退化为"只能标记超时、不能真正终止"。

### 4.4 时区、边界与时钟

| 项 | 规定 |
|---|---|
| 时区 | **IANA 名**（如 Asia/Shanghai），**不要**用 UTC 偏移硬编码（会把 DST 规则写死） |
| 区间语义 | **左闭右开** [start, end)（与 rules.Window 现有实现一致） |
| 跨天窗口 | 显式建模（end < start 视为跨天），不要隐式 |
| 时钟 | Deploy Control 与 Argo CD、CR 平台要做 **NTP 同步**；偏差 > 30s 告警 |
| 边界那一秒 | 统一取 now 的**同一时刻快照**用于整轮判定，不要在一次判定里多次取 now |

### 4.5 窗口一致性对账（防"人以为在窗口内，系统不让发"）

| 频率 | 检查 | 异常处理 |
|---|---|---|
| 每日 | 本地策略窗口 vs CR 平台公布的窗口（若平台有公布接口） | 不一致 → 告警 + 以**更严格者**为准 |
| 每次 Gate | 记录"本地判定"与"CR 平台返回的 validFrom/validTo" | 偏差 > 5min → 告警（可能是时钟问题） |
| 每次 Gate | 记录生效时区、窗口定义版本 | 证据链需要 |

> ★ **原则：两侧不一致时，取更严格的一方（fail-closed）。**
> 并且**必须把这个决策写进审计记录**，否则事后无法解释"为什么它没在窗口内"。


---

## 5. ★ 验证层：同步成功 ≠ 业务可用

### 5.1 为什么"curl 一下"必须升级

> 你原来的做法：**部署完 → curl 一下 → 200 → OK**。
> 这套在 Argo CD 里失效的原因：
>
> | curl 模型的假设 | Argo CD 场景的 reality |
> |---|---|
> | 部署 = 一次命令的返回 | 部署 = **长时异步流程**（operation + wave + hook + 健康收敛） |
> | 成功 = HTTP 200 | 成功 = **多个维度**（同步完成 / 健康 / 冒烟 / 业务断言） |
> | 一个人盯着 | **多个自动化组件**（Deploy Control、Argo CD、Notifications、巡检） |
> | 失败 = 没部署上 | 失败 = **可能部署上了但业务不可用**（这比"没部署上"更危险） |
>
> → **必须把"验证"从"人的一个动作"变成"系统的一个阶段"。**

### 5.2 三层验证

| 层 | 问什么 | 谁执行 | 典型实现 | 失败含义 | 必需性 |
|---|---|---|---|---|---|
| **L1 资源层** | 「资源真的按这一版更新了吗？健康吗？」 | **Argo CD** | status.health.status / status.sync.status / syncResult.revision | 没更新上 | **必需** |
| **L2 冒烟层** | 「服务起来了吗？关键路径通吗？」 | **PostSync Hook（集群内 Job）** 或独立 verifier | curl /healthz、探活、依赖连通性 | 起来了但不健康 | **强烈建议**（生产必需） |
| **L3 业务层** | 「业务上真的对吗？」 | **外部 verifier**（合成监控 / 业务探针） | 关键 API 断言、数据校验 | 业务不可用 | 可选（高价值应用） |

> ★ **L1 是"部署"的定义，L2/L3 是"可用"的定义。**
> Deploy Control 的 **Succeeded = L1 ∧ L2（必需层全过）**；L3 可作为"告警但不阻断"或"阻断"两种模式。

### 5.3 把"人工 curl"变成声明

> curl 的核心价值不是"curl 这个命令"，而是**"我知道这个服务该返回 200"**。
> 这个知识应该被写进策略，而不是留在某个人的脑子里。

| 人工做法 | 声明式做法 |
|---|---|
| 部署完手动 curl https://api/healthz | 策略里声明：app = api-prod，探针 = GET /healthz，期望 = 200，超时 = 30s，重试 = 3 |
| 凭记忆判断"这次可以了" | L2 由 PostSync hook 自动执行，结论进部署记录 |
| 失败了没人知道 | 失败 → 部署记录 Failed(阶段=verify) → 回写 CR 平台 → 告警 |

> ★ **建议 L2 用 Argo CD 的 PostSync Hook 实现**（集群内 Job）：
> - 好处：**天然随这次同步执行**，不需要 Deploy Control 额外调度；失败会体现在 operation 里；
> - 代价：**PostSync 失败会让 operation 判为 failed** —— 这正是 [22 文档](./22-resource-hooks-and-sync-phases.md)
>   强调的坑：**"资源已更新"与"验证已通过"必须用两个信号区分**（见 §5.4）。
>
> → **折中方案（推荐）**：L2 放在 **PostSync Hook**，但 Deploy Control **不**直接用 operation 的 phase
> 判失败，而是等 phase=Succeeded 后**独立再查一次健康与探针结果** → 分别产出两个信号。

### 5.4 ★ 双信号原则

| 信号 | 来源 | 写到哪里 |
|---|---|---|
| **资源已更新（deployed）** | Argo CD operation phase = Succeeded ∧ syncResult.revision == 目标 revision | 部署记录字段 deployed=true；CR 平台"已部署" |
| **验证已通过（verified）** | L2/L3 探针结论 | 部署记录字段 verified=true/false；CR 平台"验证通过/未通过" |

> ★ **绝不能只发一个布尔**。失败时人需要立刻知道：
> "是没部署上（要回滚）" 还是 "部署上了但验证没过（可能接受、可能回滚）"。
> 这两种处置完全不同。
>
> → **GitHub 侧也要分开**：commit status / deployment status 表达 deployed；
> check run 表达 verified。**这也是 Argo CD Notifications 天然能提供的两个通道**
> （service.github 的 deployment 与 check run），见 [20 文档](./20-argocd-webhook-and-notifications.md)。

### 5.5 验证失败的处理

| 失败类型 | 例子 | 处理 |
|---|---|---|
| **配置错误** | 探针路径写错、期望值写错 | ❌ 不重试；改配置（新的 revision） |
| **应用层错误** | 应用起不来、依赖缺失 | ❌ 不重试；等新提交（新的 revision = 新的幂等键） |
| **瞬时错误** | 网络抖动、依赖刚重启 | ✅ 可重试；指数退避 + 上限（≤ D4） |

> ★ 与既有 [23 文档](./23-cd-driver-and-argocd-api-sync.md) §4.2 的结论一致：
> **失败不自动重试（靠巡检 + 新提交），只有瞬时失败才重试。**
> 理由：**重试一个失败的部署 = 一次没有新授权的生产变更**。

### 5.6 验证与窗口的关系

| 情况 | 处理 |
|---|---|
| 验证在窗口内完成 | 正常 → Succeeded |
| 同步在窗口内完成、验证超窗 | 按 S1：验证超时 → TimedOut（**但 deployed=true 仍要记录**） |
| 验证开始时已超窗 | 不再启动验证 → 直接 TimedOut（避免"窗口外还在做生产验证"） |

---

## 6. ★ 完成通知与状态回写（本题核心）

> **你的问题**：「真正的 CD 完成之后（Argo CD 已经做完同步），我怎么把这个状态返回给 Deploy Control，
> 让 Deploy Control 知道这个东西已经完成了？」
>
> **一句话答案**
> ★ **两条通道，主备互补**：
> ① **主通道（push）**：**Argo CD Notifications → `service.webhook` → Deploy Control 的接收端点**（秒级，官方能力，不用自己轮询）；
> ② **兜底通道（pull）**：**Deploy Control 轮询 Argo CD API**（`GET /api/v1/applications/{name}` 读 `status.operationState`）
> —— 因为 **Argo CD 的通知不保证送达**，必须有 pull 兜底。
> ③ **旁路（证据）**：**Argo CD Notifications → `service.github` → GitHub deployment / check run**
> —— 这条**不经过 Deploy Control**，是"Deploy Control 挂了也仍然有证据"的保险。
>
> ★ **最容易踩的坑**：**通知 payload 里没有我们的 deploy_id**（Argo CD 不认识我们的概念）
> → **必须用 `(app, revision)` 做关联键**，收到通知后反查账本。

---

### 6.1 三条通道对比

| 通道 | 方向 | 时延 | 可靠性 | 谁实现 | Deploy Control 的依赖 |
|---|---|---|---|---|---|
| **A. Notifications `service.webhook`** | Argo CD → Deploy Control | 秒级 | at-least-once，**可能丢** | Argo CD（官方） | Argo CD 能访问我们的内网端点 |
| **B. 轮询 Argo CD API** | Deploy Control → Argo CD | 5~30s（可退避） | 可靠但有延迟 | 我们 | 只要 Argo CD **读**权限 |
| **C. Notifications `service.github`** | Argo CD → GitHub | 秒级 | 官方旁路 | Argo CD | **无**（与 Deploy Control 无关） |

> ★ **A + B 必配，C 强烈建议**：
> - 只有 A → 通知丢了就永远停在 `Syncing`（**最危险的静默失败**）；
> - 只有 B → 延迟高、白烧 API、还容易把 Argo CD API Server 打爆；
> - 有 C → Deploy Control 整体挂掉时，GitHub 上仍然能看到"这次同步成功/失败"。

### 6.2 通道 A：Notifications 配置（可直接 apply）

> 依据：Argo CD Notifications 的**四件套** = trigger（什么时候发）+ template（发什么）+
> subscription（谁订阅）+ service（怎么发）；官方 catalog 提供 **8 个 trigger**。

~~~yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: argocd-notifications-cm
  namespace: argocd
data:
  # ── ① service：怎么发（指向 Deploy Control 的接收端点）─────────────────
  # ★ 下面只是**示例**：host 与 token 按环境注入，绝不写死在 Git 里
  #   · 正式环境请用占位符 + 渲染（或由部署流程注入）
  #   · token 放 argocd-notifications-secret，不进 ConfigMap
  service.webhook.deploy-control: |
    url: <DEPLOY_CONTROL_ENDPOINT>/internal/argocd/events
    headers:
      - name: X-Deploy-Control-Token
        value: <shared-secret>

  # ── ② template：发什么（★ payload 里必须带关联键 app + revision）──────
  template.deploy-control-event: |
    message: |
      app={{.app.metadata.name}}
      revision={{.app.status.operationState.operation.syncResult.revision}}
      phase={{.app.status.operationState.phase}}
      sync={{.app.status.sync.status}}
      health={{.app.status.health.status}}
      startedAt={{.app.status.operationState.startedAt}}
      finishedAt={{.app.status.operationState.finishedAt}}
      argoUrl={{.context.argocdUrl}}/applications/{{.app.metadata.name}}?operation=true

  # ── ③ trigger：什么时候发（用官方 trigger + 自定义表达式）────────────
  trigger.on-sync-succeeded: |
    - when: app.status.operationState.phase == 'Succeeded'
      send: [deploy-control-event]
  trigger.on-sync-failed: |
    - when: app.status.operationState.phase in ('Failed', 'Error')
      send: [deploy-control-event]
  trigger.on-sync-running: |
    - when: app.status.operationState.phase == 'Running'
      send: [deploy-control-event]

  # ── ④ subscription：谁订阅（★ 推荐写在 AppProject 上 = 生产统一订阅）──
  subscriptions: |
    - recipients:
        - webhook:deploy-control
      triggers:
        - on-sync-succeeded
        - on-sync-failed
        - on-sync-running
~~~

> ★ **三种订阅粒度**，按你们的需要选：

| 粒度 | 写法 | 适用 | 注意 |
|---|---|---|---|
| **AppProject 级（推荐）** | `subscriptions` 里统一列 recipients + triggers | 生产 app 多，不想逐个配 | ★ **AppProject 级订阅对项目内所有 Application 生效** |
| **Application 级** | annotation：`notifications.argoproj.io/subscribe.on-sync-succeeded.webhook:deploy-control` | 单个 app 特例 | App 由 AppSet 生成时要用 **AppSet 的 template 注解**或 `argocd-notifications-cm` 的默认订阅 |
| **AppSet 级** | 在 `spec.template.metadata.annotations` 里写 | 批量 | 生成的每个 Application 都带订阅 |

> ★ **两个 trigger 的语义差别很重要**（官方定义）：
> - `on-sync-succeeded` = **同步操作成功**（不管健康）；
> - `on-deployed` = **同步成功 且 健康 == Healthy**（带 `oncePer: app.status.sync.revision`）。
>
> → **对应我们的状态机**：`on-sync-succeeded` → 进入 **Verifying**（还要过 L2/L3）；
> `on-deployed` → **L1 已通过**。两个都订阅，才能既快又准。

### 6.3 ★ Deploy Control 接收端点契约

| 项 | 规定 |
|---|---|
| **端点** | `POST /internal/argocd/events` |
| **暴露方式** | 内网 + 共享密钥 header（或 mTLS）；**只允许 Argo CD 的出口 IP / 集群网段** |
| **响应** | **202 Accepted** 立即 ACK，**所有处理异步化**（回调里做重活 = 通知超时 = 丢事件） |
| **幂等键** | `(app, revision, phase)` —— 同一事件重复到达不产生新转移 |
| **关联键** | `(app, revision)` → 反查账本里活跃的部署记录 → 得到 `deploy_id` |
| **找不到记录** | 记为**孤儿事件**（见 §6.4） |
| **鉴权失败** | 401 + 审计记录（可能是探测） |

**事件 → 状态机转移映射**：

| 通知 / 轮询结果 | 判定 | 状态转移 |
|---|---|---|
| `phase = Running` | 同步开始 | `Dispatched`/`Syncing` → `Syncing` |
| `phase = Succeeded` ∧ `syncResult.revision == 目标 revision` | 同步成功且版本正确 | `Syncing` → `Verifying` |
| `phase = Succeeded` ∧ `syncResult.revision != 目标 revision` | **同步到了别的版本** | `Syncing` → `Failed`（阶段 = sync，★ 高危） |
| `phase = Failed` / `Error` | 同步失败 | `Syncing` → `Failed`（阶段 = sync） |
| `phase = Succeeded` ∧ `health.status = Healthy` | L1 通过 | 记录 `deployed=true` |
| `health.status = Degraded` | L1 不通过 | `Verifying` → `Failed`（阶段 = verify，`deployed=true` 仍要记） |
| `operationState.finishedAt` 晚于 deadline | 超时 | `TimedOut`（并按 §4.3 终止 operation） |

### 6.4 ★★ 孤儿事件：本次设计最有价值的副产品

> **场景**：收到 Argo CD 的完成通知，但账本里找不到对应的部署记录。
>
> **只有两种可能**：
> ① **有人绕过 Deploy Control 手动部署了**（UI 点 sync / kubectl apply / 其他工具）；
> ② **Deploy Control 自己重启丢状态**（状态没持久化）。
>
> → **两种都必须告警**，但处置不同：① 是**治理事故**（有人绕过门禁），② 是**可靠性事故**。
>
> | 判定 | 处置 |
> |---|---|
> | 账本里有历史记录但非活跃 | 说明是重复部署 → 记 `duplicate`，告警 |
> | 账本里完全没有 | **人工确认**是不是手动部署；是 → 记 `bypass_attempt` + 审计 + 通知安全 |
>
> ★ **这一条让 Deploy Control 顺带成为"绕过检测器"** —— 比单纯的部署记录更有价值。

### 6.5 通道 B：轮询兜底（必须实现）

| 项 | 规定 |
|---|---|
| **何时开始** | 发起 sync 成功拿到 operation 后**立刻**开始 |
| **退避** | 前 30s 每 1~2s；之后 5s → 10s → 30s 封顶（见 §10.3） |
| **查什么** | `GET /api/v1/applications/{name}` → `status.operationState.phase` / `.operation.syncResult.revision` / `.finishedAt` |
| **何时兜底** | ① 通知一直没来（超过 N 秒还没终态）；② 收到通知但状态对不上；③ 巡检发现非终态记录 |
| **合并规则** | 轮询结果与通知结果**取更新的那个**（比较 `finishedAt` / `seq`），不覆盖更新的状态 |

> ★ **轮询不是"降级方案"，而是"必需的第二条腿"**：
> Argo CD 的通知**没有送达保证**（官方未承诺重试），GitHub 的 webhook 也**不重投失败投递**
> —— 这两条教训在 CR Check 的代码注释里都记着（见 [internal/recheck](../git-apps/cr-check/internal/recheck/recheck.go)）。
> → **推论：任何"等对方通知"的系统，都必须有一条自己去看的事实源。**

### 6.6 ★ 结果回写出口（CR 平台没有写接口 → 出口重新设计）

> **前提澄清**：CR 平台**只有创建 CR、审批人、窗口时间**，**没有写部署记录的接口**
> → **"把结果回写到 CR 平台"这条路不存在**，必须换出口。

| 出口 | 写什么 | 定位 | 必需性 |
|---|---|---|---|
| **GitHub `deployment` 对象** | environment=prod、ref=revision、state=success/failure、description 带 CR 号、logURL 指向 Deploy Control 详情页 | ★ **外部 append-only 证据**；可被 ruleset `required_deployments` 引用；★ **唯一创建者 = Deploy Control**（Notifications 侧只写 commit status） | **必需** |
| **GitHub `check run`** | verified 信号（验证结论） | 人看 + 可作为门禁 | 建议 |
| **GitHub PR comment** | 人读摘要（状态、耗时、失败阶段、证据链接） | 交接与复盘 | 建议 |
| **Deploy Control 账本** | 部署记录 + 审计事件 | 幂等与对账依据（**唯一权威**） | **必需** |
| **CR 平台** | ✗ 无写接口 | —— | **不做** |

> ★ **"结果与 CR 关联"怎么保住？**
> 既然写不回 CR 平台，就靠 **CR 号这个字符串** + **反向查询**：
> ① 部署记录里带 `cr_number`；
> ② GitHub deployment 的 description / PR comment 里带 `CR123456`；
> ③ Deploy Control 提供查询：`GET /api/deployments?cr=CR123456` → 返回该 CR 的全部部署记录 + GitHub 链接。
>
> → **人从 CR 号出发 → 打开 Deploy Control 的部署详情 → 看到 GitHub 上的 deployment 证据**，闭环成立。
> （若将来 CR 平台愿意加一个"追加备注"接口，可再补一条通道，但那不是现在的依赖。）

### 6.7 幂等、乱序与丢失

| 风险 | 场景 | 对策 |
|---|---|---|
| **重复通知** | 通知重投 / 轮询与通知都到 | 幂等键 `(app, revision, phase)` + 状态机只前进 |
| **乱序** | `Failed` 通知先到、`Succeeded` 后到（或反之） | 状态机单向 + `seq` 单调 + 终态冻结；`Failed` 与 `Succeeded` 冲突时**以 Argo CD 的 `finishedAt` 较新者为准**，并记冲突事件 |
| **丢失** | 通知没送达 | **轮询兜底（§6.5）** + 巡检扫描非终态记录 |
| **孤儿** | 通知对应的部署记录不存在 | §6.4：告警 + 人工确认 |
| **回写丢失** | 写 GitHub 失败 | 重试 + 死信 + **对账任务**（账本 vs GitHub deployment） |

> ★ **"Failed 与 Succeeded 冲突"要特别处理**：
> Argo CD 的失败通知与成功通知可能来自**不同的 operation**（例如第一次失败、第二次重试成功）。
> → **必须比对 `syncResult.revision` 与 `operationState.finishedAt`**，不能只看 phase。
> 处置：以**我们请求的 revision 达成**的那次为准；两次 revision 不同 → 后一次取代前一次（`Superseded` → 新的部署记录）。

### 6.8 仲裁（三个来源不一致时谁说了算）

| 来源 | 定位 |
|---|---|
| **Argo CD 实际状态** | **执行事实**（到底同步没同步、什么版本、健康如何） |
| **Deploy Control 账本** | **流程事实**（我们认为这次部署处于什么状态、经过了哪些判定） |
| **GitHub deployment / check run** | **对外投影**（给人看；可与前两者不一致，但只是显示问题） |

> ★ **冲突时的裁决顺序**：Argo CD 实际状态 > 账本 > GitHub 投影。
> GitHub 与账本不一致 → 以账本为准，补写 GitHub（GitHub 的历史状态是追加式的，不改历史）；
> Argo CD 与账本不一致 → **以 Argo CD 为准**并修正账本（说明我们漏了事件，靠轮询兜底修回来）。

### 6.9 【部署前验证项】三个必须核对的点

| # | 待验证 | 怎么验 | 影响 |
|---|---|---|---|
| V1 | Notifications 的 `service.webhook` **是否重试**、重试几次 | 造一个失败的目标地址，看 Argo CD 日志是否重投 | 决定"丢失兜底"要做多强 |
| V2 | 我们的接收端点能否被 Argo CD 访问（网络/证书/鉴权） | 从 Argo CD 集群内 curl 一次 | ✅ **已确认可达**（通道 A 成立；轮询仍作为兜底保留） |
| V3 | `trigger.on-sync-succeeded` 的表达式在你们的 Argo CD 版本里字段名是否一致 | 用 `argocd app get --core` 对照 payload | 表达式写错 = 永远收不到事件 |

> ★ **V3 特别提醒**：`{{.app.status.operationState.operation.syncResult.revision}}` 这类路径
> 在不同版本/不同形态下可能为空（多源应用、单源应用差异）。
> → **建议模板里同时输出 `{{.app.status.revision}}`（应用当前 revision）作为兜底字段**，
> 接收端点按"两个字段都取，取非空者"处理。

### 6.10 ★ 反向查询接口：CR ↔ 部署（Q14 已定：提供）

> CR 平台写不了我们的部署状态 → **"这个 CR 部署了什么"必须由我们提供查询入口**。
> 人拿到一个 CR 号就该能一句话问出：上线了没、上的是哪一版、验证过没、证据在哪。

**接口契约**

| 项 | 规定 |
|---|---|
| 路径 | GET /api/deployments |
| 查询参数 | cr（CR 号）、app（Application）、state（部署状态）、since/until（时间范围）、limit |
| 鉴权 | 只读；内部系统用服务账号，人走 SSO |
| 返回 | 部署记录摘要数组（deploy_id、cr_number、app、revision、state、deployed、verified、started_at、finished_at、GitHub 链接） |
| 排序 | 按 started_at 倒序（最近的在最前） |
| 分页 | limit + cursor |
| 数据源 | 读**账本**（Firestore）；要 Argo CD 最新状态另走轮询（§6.5） |

**示例**

~~~bash
GET /api/deployments?cr=CR123456
~~~

~~~json
[
  {
    "deploy_id": "sha256:cr123456|gcp-projectid-apps|9f2a1c4|0",
    "cr_number": "CR123456",
    "app": "gcp-projectid-apps",
    "revision": "9f2a1c4e5b6d7f8a9b0c1d2e3f4a5b6c7d8e9f0a",
    "state": "Succeeded",
    "deployed": true,
    "verified": true,
    "started_at": "2026-03-01T02:13:07+08:00",
    "finished_at": "2026-03-01T02:17:46+08:00",
    "elapsed_seconds": 279,
    "github": {
      "deployment_url": "https://github.com/orgs/google-cloud-project/deployments/123",
      "check_run_url": "https://github.com/orgs/google-cloud-project/runs/456",
      "pr_comment_url": "https://github.com/orgs/google-cloud-project/pull/7#issuecomment-1"
    }
  }
]
~~~

**谁用**

| 使用者 | 用法 |
|---|---|
| 人 | 拿到 CR 号 → 打开部署详情页；GitHub deployment 的 logURL 直接指向这个页面 |
| 审计 | 导出某个 CR 的完整部署链（谁批、哪一版、验证记录） |
| 值班 | GET /api/deployments?state=Failed&since=... 查最近的失败部署 |
| CR 平台（若将来支持拉取） | 拉我们的结果做展示（**不需要我们写它**） |

> ★ **这个接口是"CR 只读"这个约束的补丁**：
> 既然我们不能往 CR 平台写，就必须让别人能**从我们这里读** ——
> 否则"结果与 CR 关联"这条线就是断的。

---
## 7. 审计与证据链

### 7.1 审计事件模型

> 复用 CR Check 的 [audit.Sink](../git-apps/cr-check/internal/audit/sink.go)，**扩展字段**即可
> （不要另写一套日志体系）：

| 字段 | 说明 | 复用/新增 |
|---|---|---|
| ts / kind / source | 时间、事件类型、来源（webhook / poll / manual / reconcile） | 复用 |
| repo / pr / head_sha / base_ref | 定位变更 | 复用 |
| cr_number | CR 号 | 复用 |
| conclusion / system_error / failed_rules | 结论、是否系统错误、失败的判定项 | 复用（failed_rules 复用为"失败的 gate 条件"） |
| **deploy_id** | 部署记录 ID（幂等键的一部分） | 新增 |
| **seq** | 状态序号（单调） | 新增 |
| **from_state / to_state** | 状态转移 | 新增 |
| **reason** | 人可读的判定理由（写进 CR 平台的同一句话） | 新增 |
| **revision** | 目标 revision | 新增 |
| **app / destination** | 目标 Application 与集群/namespace | 新增 |
| **policy_version** | 判定时用的策略版本（配置 hash） | 新增（★ 合规必备） |
| **window_snapshot** | 判定时的窗口快照（now、窗口区间、时区） | 新增 |
| **elapsed_ms** | 本阶段耗时 | 新增（★ 用来调 §4.2 的预算） |

> ★ **reason 必须"人可读"**：它既进 CR 平台，也进 PR 评论，也进审计。
> 一句话模板：「CR123456 在 2026-03-01 02:13 (Asia/Shanghai) 不在维护窗口 02:00-04:00 内」。

### 7.2 ★ 证据链必须能回答的问题

| # | 问题 | 靠什么回答 |
|---|---|---|
| 1 | 生产上跑的到底是哪一版？ | 部署记录 revision + Argo CD syncResult.revision |
| 2 | 这一版是谁批的？ | CR 平台的审批记录（引用 CR 号 + 快照） |
| 3 | 这次部署在哪个窗口内做的？ | window_snapshot + policy_version |
| 4 | 什么时候触发的、为什么触发？ | 触发源（push/deployment/巡检）+ 触发人 |
| 5 | 失败了，失败在哪一步？ | failed_phase + reason + Argo CD operation 快照 |
| 6 | 资源到底更新了没有？ | deployed 标志 + syncResult 资源明细 |
| 7 | 验证做了什么、结论是什么？ | 验证记录（探针、期望、实际、耗时） |
| 8 | 有没有人在窗口外手动部署过？ | 巡检对账 + Argo CD audit/操作记录 |
| 9 | 同一 CR 部署过几次？ | 部署记录列表（deploy_id 列表） |
| 10 | 有没有重复部署 / 幂等生效了吗？ | 幂等键 + 重复触发记录 |
| 11 | 回写有没有丢？ | 账本 vs CR 平台对账报告 + 死信队列 |
| 12 | 半夜那次超时的部署后来怎么样了？ | TimedOut 记录 + 终止请求 + 人工处置记录 |

> ★ 这 12 个问题就是**这套系统的验收标准**。
> 建议把它们写成"季度抽查清单"—— 每季度随机抽 3 次生产部署，逐条回答。

### 7.3 存储与保留

| 数据 | 存储 | 保留 |
|---|---|---|
| 部署记录（当前状态） | Firestore / Cloud SQL（结构化，可查可索引） | ≥ 1 年（生产建议 3 年） |
| 审计事件 | append-only 文件 + 集中日志（SIEM） | ≥ 3 年（合规要求） |
| Argo CD operation 快照 | 部署记录内嵌（关键字段）+ 对象存储（全量 JSON） | 关键字段 ≥ 1 年 |
| 回写死信 | 持久化队列表 | 处理完保留 30 天 |

### 7.4 审计 ≠ 日志 ≠ 状态

| | 状态 | 日志 | 审计 |
|---|---|---|---|
| 回答 | "现在是什么状态" | "发生过什么" | "谁/何时/依据什么做了什么" |
| 可变性 | **可变**（有版本号） | 可变 | **只追加** |
| 结构化程度 | 强（字段固定） | 弱（自由文本） | 强（固定字段 + reason） |
| 用途 | 驱动流程 | 排障 | **合规与追责** |

> ★ **合规问的是审计，不是日志**：
> "生产上这版是谁批的" 只能从 **CR 审批快照 + 部署记录 + 审计事件** 的组合回答，
> 从日志里挖是做不到的。

---

## 8. ★ 评估点清单

> 这一节是你要的"**应该评什么、什么必须做**"。
> P0 = 不做就不能上线；P1 = 上线前必须定；P2 = 成熟度提升项。
> ★ **按你们的澄清（CR 只读 + 生产关闭自动同步）新增了 N 类「完成通知」** —— 这是本方案最容易翻车的一环。

### 8.1 门禁正确性（G 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| G1 | CR 不存在 / 查不到时怎么办？ | **P0** | fail-closed（CR Check 已有同语义：nil,nil = 不通过） |
| G2 | CR 状态不在白名单怎么办？ | **P0** | unknown = 不通过（复用 NormalizeStatus 的 fail-closed） |
| G3 | **CD 阶段是否重新判定**（不信任 PR 阶段的绿 check）？ | **P0** | 必须重判（§2.3） |
| G4 | 目标 revision 与 CR 关联的那一版是否一致？ | **P0** | 不一致 → Blocked / Superseded |
| G5 | 审批人是否满足数量、禁自审？ | **P0** | 复用 CR Check 的规则（minApprovals / forbidSelfApproval） |
| G6 | 目标 Application / namespace / 集群是否在白名单？ | **P0** | 不在 → Blocked（防越权部署） |
| G7 | CR 平台不可用时的行为？ | **P0** | fail-closed（不允许"查不到就放行"） |
| G8 | 是否允许"无 CR 部署"？ | **P0** | 默认不允许（例外需显式白名单 + 审计） |

### 8.2 窗口与时间（W 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| W1 | CR 有效期与固定维护窗口**两个条件**是否都判？ | **P0** | 都判（§4.1） |
| W2 | 窗口的区间语义（闭/开）与时区？ | **P0** | 左闭右开 + IANA 时区 |
| W3 | **窗口到期语义**（硬截止/宽限/不管开始）？ | **P0** | 选 S1（§4.3）并写进策略 |
| W4 | 四个 deadline 的取值？ | **P1** | 先宽后紧，用实测数据收敛 |
| W5 | 窗口两侧（CR 平台 vs 本地策略）不一致怎么办？ | **P1** | 取更严格者 + 对账告警 |
| W6 | 时钟漂移 / NTP 不同步？ | **P1** | 偏差 > 30s 告警 |
| W7 | 跨天窗口、节假日例外如何表达？ | **P2** | 显式建模，不隐式 |

### 8.3 状态与幂等（I 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| I1 | 幂等键怎么定义？ | **P0** | deploy_id = hash(cr, app, revision)（§10.1） |
| I2 | 重复触发（事件重投）会不会重复部署？ | **P0** | 幂等键去重 + Argo CD 同 SHA 幂等 |
| I3 | 状态是否单调（不会被旧状态覆盖）？ | **P0** | seq + 终态冻结（§3.5） |
| I4 | 失败要不要重试？ | **P1** | 应用层失败不重试；瞬时失败退避重试 |
| I5 | 同一 app 并发部署怎么办？ | **P0** | per-app 互斥（后到者排队或 Blocked） |
| I6 | 进程重启后如何恢复？ | **P1** | 状态持久化 + 巡检重建（不能只在内存） |

### 8.4 Argo CD 集成（A 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| A1 | sync 时是否**显式指定 revision**？ | **P0** | 必须（不指定 = 同步到"当前版本"，可能不是审批的那版） |
| A2 | 如何判定"这次同步成功"？ | **P0** | phase=Succeeded ∧ syncResult.revision == 目标 revision |
| A3 | Argo CD 账号的最小权限？ | **P0** | applications,sync + 读；**不要** applications,update |
| A4 | 超时能否真正终止 operation？ | **P1** | 核对 RBAC 能否 DELETE operation（§4.3） |
| A5 | Argo CD 不可达时怎么办？ | **P0** | fail-closed（不部署） |
| A6 | 是否关闭自动同步（避免与 Deploy Control 抢）？ | **P1** | 生产关闭 automated，或限定为"仅 Deploy Control 触发" |
| A7 | syncWindows 与 CR 窗口的关系？ | **P1** | 两层窗口都要配（AppProject 级是项目共享的，见 21 文档） |

### 8.5 验证（V 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| V1 | 什么算"部署成功"？ | **P0** | L1（资源已更新）与 verified（验证通过）**两个信号** |
| V2 | L2 冒烟放哪执行？ | **P1** | PostSync Hook（集群内） |
| V3 | 验证失败算不算部署失败？ | **P0** | 分开记（deployed=true + verified=false） |
| V4 | 人工 curl 的知识如何沉淀？ | **P1** | 写进策略（探针声明），不留在人脑 |
| V5 | 验证要不要在窗口内？ | **P1** | 是（超窗不启动新验证） |
| V6 | L3 业务断言是否阻断？ | **P2** | 高价值应用可阻断；否则告警 |

### 8.6 完成通知（N 类）★ 本次新增的核心

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| N1 | **Argo CD 怎么告诉我们"完成了"？** | **P0** | Notifications `service.webhook` → 我们的接收端点（§6.2 / §6.3） |
| N2 | 通知会不会丢？ | **P0** | 会（官方未承诺重试）→ **必须实现轮询兜底**（§6.5） |
| N3 | 通知里没有 deploy_id 怎么办？ | **P0** | 用 **(app, revision)** 做关联键反查账本（§6.3） |
| N4 | 通知重复 / 乱序怎么办？ | **P0** | 幂等键 `(app, revision, phase)` + 状态机单向 + seq（§6.7） |
| N5 | 收到通知但账本里没有对应记录？ | **P1** | **孤儿事件** → 告警 + 人工确认是否有人绕过门禁手动部署（§6.4） |
| N6 | 我们的端点能被 Argo CD 访问吗？ | **P1** | 网络 / 证书 / 鉴权；不通就只剩轮询（§6.9 V2） |
| N7 | Argo CD 通知的重试与限流行为？ | **P2** | 查官方行为（§6.9 V1），决定兜底强度 |

### 8.7 回写与一致性（R 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| R1 | **CR 平台没有写接口 → 结果写去哪？** | **P0** | GitHub deployment（外部证据）+ 自有账本（权威）+ 审计（§6.6） |
| R2 | "结果与 CR 关联"怎么保住？ | **P0** | ✅ 已定：记录带 cr_number + **反向查询接口** `GET /api/deployments?cr=`（§6.6 / §6.10） |
| R3 | 回写幂等怎么做？ | **P0** | (deploy_id, seq) + 全量快照 |
| R4 | 乱序怎么防？ | **P0** | seq 单调 + 接收方取大 |
| R5 | 回写失败怎么办？ | **P0** | 4xx 不重试人工 / 5xx 退避重试 + 死信 + 告警 |
| R6 | 会不会漏写？ | **P0** | **对账任务**（账本 vs GitHub deployment） |
| R7 | 三个来源不一致谁说了算？ | **P0** | Argo CD 实际 > 账本 > GitHub 投影（§6.8） |

### 8.8 审计与合规（C 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| C1 | 每次状态转移是否都有审计记录？ | **P0** | 必须（append-only） |
| C2 | 审计里有没有"依据"（策略版本 + 窗口快照）？ | **P1** | 必须（否则无法解释判定） |
| C3 | 能不能回答 §7.2 的 12 个问题？ | **P1** | 季度抽查验证 |
| C4 | 记录能不能被改？ | **P2** | 只追加 + 可选 hash 链 / WORM 存储 |

### 8.9 可用性与运维（O 类）

| # | 评估点 | 级别 | 结论/做法 |
|---|---|---|---|
| O1 | 事件丢失怎么办？ | **P0** | **定时巡检兜底**（GitHub 不重投失败的投递） |
| O2 | API 限流怎么办？ | **P1** | 退避 + 限速；识别 secondary rate limit |
| O3 | 部署并发上限？ | **P1** | 队列 + worker 数上限（按 Argo CD 承载力定） |
| O4 | 怎么知道系统在正常工作？ | **P1** | 指标（闸门通过率 / 平均耗时 / 超时率 / 回写失败率） |
| O5 | 人工介入怎么做？ | **P1** | 提供 abort / retry / 查看详情的入口（CLI + 只读 UI） |
| O6 | 成本（Cloud Run 实例数、DB、Redis）？ | **P2** | 起步用 Cloud Run + Firestore |

---

## 9. 架构与组件

### 9.1 ★ 复用 CR Check 的包（不要从零写）

> Deploy Control 与 CR Check **共享同一套"判定内核"**，只是触发时机与输出不同。
> 最省事、最不易漂移的做法：**把 cr-check 抽成共享库，两个服务各自组装。**

| 现有包 | 复用方式 | 说明 |
|---|---|---|
| [internal/crplatform](../git-apps/cr-check/internal/crplatform/crplatform.go) | **直接复用** | CR 客户端 + 规范化模型 + 状态别名 + fail-closed |
| [internal/rules/window.go](../git-apps/cr-check/internal/rules/window.go) | **直接复用** | 固定维护窗口（周重复、TZ、左闭右开） |
| [internal/audit](../git-apps/cr-check/internal/audit/sink.go) | **复用 + 扩展字段** | 审计 sink |
| [internal/queue](../git-apps/cr-check/internal/queue/queue.go) | **复用 Store（Seen/Remember + TTL）** | 幂等去重 |
| [internal/config](../git-apps/cr-check/internal/config/config.go) | **复用 + 新增段** | 策略配置（窗口/超时/白名单/回写） |
| [internal/gh](../git-apps/cr-check/internal/gh/client.go) | **复用** | GitHub App installation token 工厂 |
| [internal/check/writer.go](../git-apps/cr-check/internal/check/writer.go) | 借鉴 | check run 回写的写法 |

**新增包**：

| 新包 | 职责 |
|---|---|
| internal/deploy | 部署记录、状态机（13 状态 + 合法转移）、序号与版本 |
| internal/argocd | Argo CD 客户端：sync（显式 revision）、查 operation、终止 operation、健康查询 |
| internal/writer | 回写：CR 平台客户端 + GitHub 通道（commit status / check run / deployment / comment）+ 队列与死信 |
| internal/verify | L2/L3 验证执行器（探针） |
| internal/reconcile | 巡检：发现漏掉的部署、补写、超时处置、账本对账 |
| **internal/notify** | **Argo CD 通知接收端点**：解析 payload、(app,revision) → deploy_id 关联、幂等去重、**孤儿事件检测** |
| internal/poll（可并入 internal/argocd） | operationState 轮询器：退避、与通知结果合并、超时兜底 |

### 9.2 组件与数据流

~~~
┌────────────┐   webhook / 巡检   ┌──────────────────────┐
│ GitHub     │ ─────────────────▶ │ Deploy Control        │
│ (push /    │                    │  ┌────────────────┐  │
│  deploy)   │                    │  │ Gate（闸门）    │  │
└────────────┘                    │  │ · CR 校验      │  │
                                  │  │ · 窗口判定     │  │
┌────────────┐                    │  │ · 版本一致性   │  │
│ CR 平台     │ ◀──── 回写 ─────── │  └───────┬────────┘  │
│ (权威)      │                    │          │ 放行       │
└────────────┘                    │  ┌───────▼────────┐  │
                                  │  │ Deploy Store   │  │  部署记录 + 状态机
┌────────────┐   sync / 轮询       │  │ （Firestore）   │  │
│ Argo CD    │ ◀───────────────── │  └───────┬────────┘  │
│            │ ── operation ──▶   │          │           │
└────────────┘                    │  ┌───────▼────────┐  │
                                  │  │ Verify（L2/L3） │  │
┌────────────┐   comment/status   │  └───────┬────────┘  │
│ GitHub     │ ◀───────────────── │          │ 终态       │
└────────────┘                    │  ┌───────▼────────┐  │
                                  │  │ Writer（回写）  │  │
                                  │  │ + 队列 + 死信   │  │
                                  │  └────────────────┘  │
                                  └──────────────────────┘
~~~

### 9.3 部署形态与存储

| 组件 | 建议 | 理由 |
|---|---|---|
| 运行时 | **Cloud Run**（与 [23 文档](./23-cd-driver-and-argocd-api-sync.md) 的建议一致） | 无状态、按需扩缩；Deploy Control 天然是"事件驱动 + 定时巡检" |
| 部署记录 | **Firestore** | 文档模型、按 deploy_id 读写方便、支持乐观锁（version 字段） |
| 幂等 / 队列 | **Redis**（Seen/Remember + Stream） | 复用 queue.Store 抽象 |
| 审计 | 本地 append-only 文件 + 集中日志 | 复用 audit.Sink |
| 巡检 | Cloud Scheduler → 同一个 Cloud Run 服务（走 task 分支） | 不额外引入组件 |

> ⚠️ **状态必须持久化**（不能只在内存/Redis TTL 里）：
> 部署状态是"我到底部署了没有"的唯一凭据，进程重启后必须能恢复（I6）。

### 9.4 身份与最小权限

| 身份 | 权限 | 禁止 |
|---|---|---|
| **Argo CD 账号** | applications: get/list + applications: sync（+ 必要时 terminate operation） | ❌ applications,update（会绕过"Git 是唯一真相"） |
| **CR 平台 token** | **只读** CR（状态 / 审批人 / 窗口） | ❌ 改 CR 状态；❌ 写部署记录（**平台没有这个接口**） |
| **GitHub App** | Checks: Write（写 check run）、Commit Statuses: Write、Deployments: Write、Pull requests: Read | ❌ Contents: Write、Administration |
| **巡检/对账** | 只读 GitHub + 只读 CR + 读账本 | ❌ 任何写权限（对账不该能改状态） |

> ★ **GitHub App 是 GitHub 侧唯一身份**（不要用人的 PAT）—— 理由见
> [28 文档 §6](./28-declarative-access-mapping.md)。


---

## 10. 幂等、并发、限流、重试

### 10.1 ★ 幂等键

~~~
deploy_id = sha256( cr_number | app_name | revision | attempt )
                        └── 业务键 ──┘   └── 实例 ──┘

★ attempt 默认为 0（第一次尝试）。
  人工重试时 attempt +1 —— 否则新一次重试会被幂等挡掉，永远执行不了。
~~~

| 场景 | 键 | 结果 |
|---|---|---|
| 同一个 push 事件重投 | 同一个 deploy_id | 复用已有记录，不重复部署 |
| 同一 CR 同一版部署到两个 app | 不同 app → 不同 deploy_id | 各部署一次（正确） |
| 同一 app 同一版换了个 CR 号 | 不同 CR → 不同 deploy_id | 视为新部署（★ 但要防"同版本多个 CR"，见下） |
| 人工重试 | attempt +1 | 允许重新执行 |

> ⚠️ **"同一 revision 多个 CR"要额外注意**：如果 CI 允许同一份代码用两个 CR 号合两次，
> 幂等键会认为是两次部署 → 可能重复同步（Argo CD 同 SHA 幂等会挡一次，但记录会变成两条）。
> → **策略层加一条：同一 (app, revision) 只允许一个活跃部署记录**，重复的第二个标记为 Blocked。

### 10.2 并发与互斥

| 粒度 | 规则 | 理由 |
|---|---|---|
| **同一 app** | 同时只允许一个非终态部署 | Argo CD 本身也会拒绝并发 operation（返回"another operation is already in progress"） |
| **同一集群** | 可配置并发上限（如 2~4） | 同步会打 API Server 与 etcd，太多会互相拖慢 |
| **全局** | worker 数上限（按 Argo CD 承载力定） | 背压 |

> ★ 后到的同 app 部署：**排队**（默认）而不是直接失败 —— 但排队也受 D2/窗口约束，
> 等不到窗口就 Expired。

### 10.3 限流

| 对象 | 风险 | 做法 |
|---|---|---|
| Argo CD API | 高频轮询会打爆 API Server | 轮询带**指数退避 + 抖动**（1s → 2s → 4s → 8s，上限 30s） |
| GitHub API | secondary rate limit | 识别 403 + Retry-After；退避重试；批量写回合并 |
| CR 平台 API | 未知 | 与 CR Check 一致：短超时 + 有限重试 |

> ★ **轮询退避很重要**：一次部署平均 2~5 分钟，如果固定 1s 轮询，
> 100 个并发部署就是 100 QPS 打 Argo CD API Server。
> → 建议：**前 30s 快速轮询（1~2s），之后退避到 5~10s**。

### 10.4 重试分类（统一口径）

| 失败类型 | 判定方式 | 重试 |
|---|---|---|
| 应用/配置错 | Argo CD operation failed + 资源错误信息 | ❌ 不重试（新 revision = 新键） |
| 准入被拒 | OperationError / 资源 status 含 Policy | ❌ 不重试（人改配置） |
| 瞬时（网络/限流/集群不可达） | 5xx、timeout、429 | ✅ 退避重试，上限 N 次 |
| 验证瞬时失败 | 探针 5xx / 超时 | ✅ 退避重试，上限 ≤ D4 |
| 门禁失败 | CR 不可执行 / 窗口外 | ❌ 不重试（Waiting 由定时器驱动重评） |

---

## 11. 降级与 fail-closed

| 依赖挂了 | 行为 | 理由 |
|---|---|---|
| **CR 平台** | **fail-closed**：不部署 | "查不到就放行" = 无 CR 也能上线 |
| **GitHub API** | **可降级**：先记在账本，恢复后补写 | GitHub 只是投影；CR 平台才是权威 |
| **Argo CD API** | **fail-closed**：不部署 | 无法确认执行结果 |
| **Argo CD 已同步但回写失败** | **继续**：状态先落账本，进回写队列 | 部署已经发生，阻断没有意义 |
| **Argo CD 通知丢失** | **继续**：轮询兜底补状态；两条路都拿不到 → 巡检按超时处置 | 通知不是事实源 |
| **Deploy Control 整体挂了** | Argo CD **不自动同步**（生产关闭 automated） | 否则控制面失效 = 无人管生产 |
| **Deploy Control 重启** | 巡检重建：从 Argo CD operation + 账本恢复 | 状态必须持久化 |

> ★ **"Argo CD 自动同步"要不要关**是本方案最关键的一个开关：
> - **开着**（automated.enabled=true）：Deploy Control 挂了也会自动同步 → **CR 门禁形同虚设**；
> - **关掉**：Deploy Control 是唯一部署入口 → 门禁有效，但 Deploy Control 成为单点。
> → **推荐关掉**，并用**两层兜底**：① 巡检/告警保证 Deploy Control 存活；
> ② 极端情况用 break-glass 手动放行（带审计）。

---

## 12. 与既有方案的接缝

### 12.1 与 CD Driver 的关系（两种合并方式）

| 方式 | 做法 | 适用 |
|---|---|---|
| **M1 合并（推荐）** | Deploy Control **内含** Driver 能力（一个服务两套策略：普通同步 + CR 受控同步） | 团队小，不想运维两个服务 |
| **M2 分开** | Deploy Control 判完 → 调 Driver 的接口 → Driver 调 Argo CD | 已有 Driver 团队/服务；职责清晰 |

> ★ **无论哪种，** 都要保证：**只有 Deploy Control 能对生产 Application 发起 sync**，
> 而 Driver 只提供"按策略执行一次 sync"的能力（不含 CR 判定）。

### 12.2 与 Argo CD Notifications 的关系（★ 现在它是主通道，不只是旁路）

| 组件 | 角色 | 写什么 |
|---|---|---|
| **Notifications `service.webhook`** | ★ **完成通知的主通道** | 把 operation 结果推给 Deploy Control（§6.2） |
| **Notifications `service.github`** | 旁路证据 | commit status / check run / deployment（**不经过我们**） |
| **Deploy Control** | 流程权威 | 部署级结论（状态机 + 验证 + CR 号），写自己的账本与 GitHub context |

> ⚠️ **重复回写要防打架**：Notifications 也会写 commit status / deployment。
> → **约定**：生产链路上 **Notifications 只写 argo-cd/sync 这一个 context**，
> Deploy Control 写自己的 context（如 deploy-control/result），**各写各的 context，不要覆盖**。
> （commit status 按 context 区分，互不干扰。）
>
> → ★ **GitHub deployment 对象：只由 Deploy Control 创建**（已定）。
> 它带 CR 号、失败阶段、耗时、证据链接；Notifications 侧**只写 commit status**。
> ⚠️ 两边都写 deployment 的后果：同一 revision 出现两个 deployment 对象 →
> 状态可能一个 success 一个 failure → **人看到互相矛盾的证据**。
> → 校验器 D9 会断言这个归属（writeback.github.deploymentOwner 必须是 deploy-control）。

### 12.3 与 GitHub Ruleset / Environment 的关系

| 环节 | 谁把关 |
|---|---|
| 能不能合并 | Ruleset（required review + CR Check 的 check） |
| 能不能进生产分支 | Ruleset（分支保护 + required checks） |
| 能不能部署 | **Deploy Control 的 Gate**（CR + 窗口 + 版本） |
| 部署后要不要人确认 | Environment required reviewers（[25 文档](./25-github-environments-and-deployment-protection.md)） |

> ★ **不要把"CR 窗口"塞进 GitHub Environment**：Environment 的等待计时器是 GitHub 侧的时间，
> 与 CR 平台的有效期是两套时钟、两套权威 → 只能在 Deploy Control 里统一判。

### 12.4 其他

| 主题 | 文档 |
|---|---|
| CR Check 的实现（可复用的包） | [git-apps/cr-check/](../git-apps/cr-check/) |
| CR Check 的规则设计与 CR 平台语义 | [git-apps/13-cr-check-go-design.md](../git-apps/13-cr-check-go-design.md) |
| CR 号在 commit 里的写法 | [git-apps/15-commit-message-cr-prefix.md](../git-apps/15-commit-message-cr-prefix.md) |
| 五层框架（Deploy Control 属于 L3/L4 的交界） | [18-framework-github-first-gitops.md](./18-framework-github-first-gitops.md) |
| 同步窗口（AppProject 级 syncWindows） | [21-sync-windows-and-auto-sync.md](./21-sync-windows-and-auto-sync.md) |
| Hook 与同步阶段（L2 验证的落点） | [22-resource-hooks-and-sync-phases.md](./22-resource-hooks-and-sync-phases.md) |
| CD Driver（怎么按同步按钮） | [23-cd-driver-and-argocd-api-sync.md](./23-cd-driver-and-argocd-api-sync.md) |
| GitHub 回写通道 | [20-argocd-webhook-and-notifications.md](./20-argocd-webhook-and-notifications.md) |
| ★ **Notifications 四件套 / service.webhook（完成通知的官方机制）** | [20-argocd-webhook-and-notifications.md](./20-argocd-webhook-and-notifications.md) §4–§5 |
| Environment 与部署保护 | [25-github-environments-and-deployment-protection.md](./25-github-environments-and-deployment-protection.md) |
| 幂等三层键 | [how-to-atomic-idempotency.md](../how-to-atomic-idempotency.md) |

---

## 13. 落地顺序（M0–M6，防锁死）

| 阶段 | 目标 | 动作 | 验收标准 |
|---|---|---|---|
| **M0 盘点** | 认清现状 | 列出：所有生产 Application、谁在部署、窗口怎么定、CR 平台接口能力（能否写部署记录）、现在的"部署成功"怎么判 | 有一张现状表 + 一份"成功判定口径"共识 |
| **M1 只读影子模式** | 不影响线上 | Deploy Control 只**观测**现有部署（不触发），产出"这次部署花了多久 / 多久算异常" | 拿到真实耗时分布 → 用来定 D3/D4 |
| **M2 建状态机与账本** | 有账本 | 实现 13 状态 + 存储 + 幂等键 + 审计（**先不触发**）；同时把 Argo CD Notifications 指向接收端点 | 状态机单测覆盖全部转移；重复触发不产生第二条记录；**手动触发一次 Argo CD 同步，接收端点能收到事件并正确关联到 deploy_id** |
| **M3 接 Gate（dry-run）** | 只判不动 | 实现 CR 校验 + 窗口判定 + 版本一致性，**只输出结论不执行** | 对历史事件回放，判定与人工结论一致率 ≥ 99% |
| **M4 接执行（单一应用）** | 打通一条链路 | 只对 1 个非关键 Application 开启"Deploy Control 触发 sync" | 该应用的所有部署都留下完整证据链 |
| **M5 接回写** | 结果可见 | 回写 CR 平台（+ PR 评论）；建回写队列/死信/对账 | 人人能在 CR 平台看到部署结果；对账任务每日跑且差异=0 |
| **M6 扩面与收口** | 全量 + 堵住后门 | 扩到全部生产应用；关闭 Argo CD 自动同步；接入告警与 break-glass | 生产 100% 走 Deploy Control；窗口外的手动同步能被巡检发现 |

> ⚠️ **顺序原则**：**先"影子观测"（M1），再"影子判定"（M3），最后"真执行"（M4）。**
> 直接上 M4 的典型结局：状态机漏了一个转移 → 部署卡在中间态 → 没人知道成功没成功。

---

## 14. 反模式清单

| # | ❌ 反模式 | 后果 | ✅ 正确做法 |
|---|---|---|---|
| 1 | 只回写一个布尔 success/false | 不知道失败在哪、不知道资源更新没 | 13 状态 + 失败阶段 + 双信号 |
| 2 | 不指定 revision 就 sync | 同步到"当前版本"，可能不是审批的那版 | **显式 revision** |
| 3 | 部署期间信任 PR 阶段的绿 check | CR 撤销/窗口关闭照样上线 | CD 阶段重新判定 |
| 4 | 窗口外也能部署（没有硬截止） | 窗口形同虚设 | S1 语义 + 终止 operation |
| 5 | 回写用增量 PATCH 且无 seq | 乱序 → 状态半新半旧 | 全量快照 + seq |
| 6 | 回写失败不重试也不对账 | 部署了但 CR 平台没记录 | 重试 + 死信 + **对账任务** |
| 7 | 用人的 PAT 调 GitHub / Argo CD | 离职失效、权限过大、无法归因 | 机器身份 + 最小权限 |
| 8 | 状态只在内存里 | 重启后不知道部署过没有 | 持久化 + 巡检重建 |
| 9 | Argo CD 自动同步开着 | 控制面挂了 = 无人管生产 | 生产关闭 automated |
| 10 | 验证失败 = 部署失败（单信号） | "没部署上"与"部署上但不健康"混为一谈 | deployed / verified 分开 |
| 11 | 失败自动重试 | 无新授权的生产变更 | 不重试，等新 revision |
| 12 | 在 GitHub 上做完窗口判定 | 两套时钟两套权威 | 只在 Deploy Control 判 |

---

## 15. 待拍板清单

| # | 事项 | 建议 | 谁拍板 |
|---|---|---|---|
| Q1 | Deploy Control 与 CD Driver 合并还是分开？ | **先合并**（一个服务两套策略） | 架构组 |
| Q2 | 生产是否关闭 Argo CD 自动同步？ | **关闭**（否则门禁形同虚设） | 平台方 + 业务 |
| Q3 | 窗口到期语义选 S1/S2/S3？ | **S1 硬截止**（你的需求） | 变更管理委员会 |
| Q4 | D1/D2/D3/D4 的初始取值？ | 10s / 4h / 30min / 10min，用 M1 实测收敛 | SRE |
| Q5 | L2 冒烟放 PostSync Hook 还是独立 verifier？ | **PostSync Hook**（生产） | 平台方 |
| Q6 | L3 业务断言是否阻断？ | 高价值应用阻断，其余告警 | 业务 owner |
| Q7 | CR 平台**无写接口**（已确认）→ 结果出口定在哪？ | ✅ **已定：GitHub deployment + 自有账本**；★ **deployment 对象只由 Deploy Control 创建**（Notifications 侧只写 commit status，避免重复创建）；不做定时导入 | 架构组 |
| Q13 | 是否给 Argo CD 配 `service.webhook` 指向 Deploy Control？ | ✅ **已定：配**（主通道），并同时实现轮询兜底 | 平台方 |
| Q14 | 要不要提供 `GET /api/deployments?cr=CRxxx` 反向查询？ | ✅ **已定：要**（§6.10 已给契约）—— 没有它，CR 与部署的关联就断了 | 平台方 |
| Q15 | 通知订阅放 AppProject 级还是 Application 级？ | ✅ **已定：AppProject 级**（生产统一订阅） | 平台方 |
| Q8 | 部署失败是否自动回滚？ | **不自动**（回滚也是一次需要 CR 的变更） | 变更管理委员会 |
| Q9 | GitHub 侧先开哪几个回写通道？ | PR 评论 + CR 平台；deployment/check run 后置 | 平台方 |
| Q10 | 审计保留期？ | ≥ 3 年（生产） | 合规 |
| Q11 | 是否允许"无 CR 部署"（如紧急修复）？ | 默认不允许；显式白名单 + 审计 + 事后补 CR | 变更管理委员会 |
| Q12 | 部署记录存 Firestore 还是 Cloud SQL？ | **Firestore**（文档模型 + 乐观锁够用） | 平台方 |

---

## 相关文档

| 主题 | 文档 |
|---|---|
| ★ **CR Check（CI 阶段孪生体）的实现** | [git-apps/cr-check/](../git-apps/cr-check/) |
| ★ **可落地工件**（策略样例 + 部署记录样例 + 静态校验） | [../examples/deploy-control/](../examples/deploy-control/) |
| CR Check 设计（规则引擎 / CR 平台客户端 / 重扫） | [git-apps/13-cr-check-go-design.md](../git-apps/13-cr-check-go-design.md) |
| CR 号在 commit 里的写法 | [git-apps/15-commit-message-cr-prefix.md](../git-apps/15-commit-message-cr-prefix.md) |
| 五层框架 | [18-framework-github-first-gitops.md](./18-framework-github-first-gitops.md) |
| 同步窗口（AppProject 级） | [21-sync-windows-and-auto-sync.md](./21-sync-windows-and-auto-sync.md) |
| Hook 与同步阶段 | [22-resource-hooks-and-sync-phases.md](./22-resource-hooks-and-sync-phases.md) |
| CD Driver | [23-cd-driver-and-argocd-api-sync.md](./23-cd-driver-and-argocd-api-sync.md) |
| GitHub 回写通道 | [20-argocd-webhook-and-notifications.md](./20-argocd-webhook-and-notifications.md) |
| Environment 与部署保护 | [25-github-environments-and-deployment-protection.md](./25-github-environments-and-deployment-protection.md) |
| Org 层权限治理（执行器身份与最小权限） | [28-declarative-access-mapping.md](./28-declarative-access-mapping.md) |
