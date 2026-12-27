---
title: 02 · 端到端链路细节
created: 2026-11-30
type: architecture
status: current
---

# 02 · 端到端链路细节

> **怎么用这份文档**
>
> 按链路的**环节**展开。每一节给同样的结构：
> **输入 → 处理 → 输出 → 失败语义 → 幂等保证 → 超时预算 → 观测点**。
> 实现时照着这张表逐项落实即可。

---

## 环节总览

```
① 提交变更        人改 YAML → push → 开 PR
                          ↓
② 事件投递        GitHub → Webhook → 我们的服务（验签/去重/ACK）
                          ↓
③ 判定            ┌─ CI Test: 取代码 → 跑校验 → 结论
                   └─ CR Check: 查 CR 平台 → 跑规则 → 结论
                          ↓
④ 回写 Check      写 Check Run（同名覆盖）
                          ↓
⑤ 门禁生效        Ruleset 服务端判定 → 不绿合不了
                          ↓
⑥ 批准            Review + Environment 部署保护
                          ↓
⑦ 合并            merge → push 到目标分支
                          ↓
⑧ 交付执行        Argo CD refresh → sync → apply
                          ↓
⑨ 结果回写        Notifications → commit status / deployment
                          ↓
⑩ 集群准入        Gatekeeper 拦截违规资源
```

---

## ① 提交变更

**输入**：`feature/x` 分支上的 YAML 改动 + 一个 PR。

**关键约定**：改动的是 **GitOps 仓库**（被 Argo CD 纳管的那个），
不是应用源码仓库。这是"GitHub 作为唯一输入源"的物理形态。

**要约定的三件事**
| 事项 | 约定 | 理由 |
|---|---|---|
| CR 号写在哪 | 建议 **双写**：label `cr/<id>` + PR 正文 `Change-Request: <id>` | 单一载体易被误删；双写可以交叉校验（R1a） |
| 分支命名 | `feature/*` / `release/prd` / `release/prod` | 分支名直接映射到环境（R5 依赖这个映射） |
| 目标分支 | `release/prd` → `prd`；`release/prod` → `prod` | ★ 决定 CR Check 是否介入 |

> ★ **分支 → 环境映射表（`branchEnvMap`）是 CR Check 与 Argo CD 的隐式契约。**
> 改它要两边同步（或者让 Argo CD 侧读同一份）。

---

## ② 事件投递

**输入**：`POST /github/webhook`，body = 事件 JSON。

**处理顺序（不可颠倒）**
```
① 限流 + 读体大小限制（http.MaxBytesReader）
② 验签：X-Hub-Signature-256（hmac.Equal 常量时间比较）
   失败 → 401（GitHub 侧记为投递失败 —— 这是配置错误，应告警）
③ 幂等：X-GitHub-Delivery 去重
   重复 → 200 直接返回
④ 事件白名单：pull_request / pull_request_review / check_run /
             merge_group / installation
   其他 → 200 忽略
⑤ 分支过滤：base 分支不在 managedBranches → 200 忽略（不产生 check）
⑥ 入队 → 立刻 200（★ 绝不在这里同步调外部系统）
```

**输出**：`200 {status: "queued"}` 或 `503 {status: "queue_full"}`。

**失败语义**

| 情况 | 返回码 | GitHub 的解读 | 后果 |
|---|---|---|---|
| 验签失败 | `401` | 投递失败 | secret 不一致 → 告警 |
| 事件类型不关心 | `200` | 投递成功 | 无 |
| 幂等命中 | `200` | 投递成功 | 无（重复投递被挡住） |
| 入队成功 | `200` | 投递成功 | 无 |
| **入队失败** | `500` | 投递失败 | ★ **GitHub 不会自动重投 → 事件丢失 → 定时重扫是唯一兜底** |

> ★ **"入队失败返回 500 但没有自动重试"是个陷阱。**
> 所以队列和判定服务的可用性必须监控，且**队列不可用时应该告警**。

**幂等保证**
- 幂等键 = `X-GitHub-Delivery`（**重投时不变**）
- 存储：Redis（多副本共享）/ DB / 内存 TTL（★ **多副本下会失效**）
- TTL 建议 24h

**超时预算**
| 环节 | 预算 |
|---|---|
| webhook handler 总耗时 | **< 2 秒**（只做验签 + 去重 + 入队） |
| GitHub 的硬限制 | **10 秒**（超了 GitHub 断连判失败） |

**观测点**
| 指标 | 含义 | 告警阈值 |
|---|---|---|
| `cr_check_webhook_received_total{event,action}` | 收到的 webhook 事件数 | 掉零 → 告警 |
| `cr_check_webhook_rejected_total{reason}` | 被拒绝的请求数 | `bad_signature` > 0 → 告警 |
| `cr_check_queue_depth` | 队列积压深度 | 持续上涨 → 告警 |

---

## ③ 判定

### ③-A CI Test（校验内容是否合法）

**★ 架构已定：架构 B（自研薄层触发器 + 回写器）**

> **决策背景**：Actions 完全禁用（Q1），CI 执行体自研 → 走 Cloud Build。
> 既然触发和回写都要自己做，就**一次做到位**，直接上架构 B。

| | **架构 A · 官方 trigger 直接跑** | ★ **架构 B · 薄层触发器 + 回写器（已选）** |
|---|---|---|
| 组成 | GHE webhook → Cloud Build trigger → build（Cloud Build 自己回写） | GHE webhook → **自研薄层服务** → Cloud Build（只跑）→ **薄层服务回写** |
| 写多少代码 | **0 行** | ★ **~200 行**（只做"触发 + 回写"，判定逻辑仍在 Cloud Build） |
| PR 上几条 check | **1 条** | ★ **想写几条写几条**（自己写） |
| check 名可控 | ❌ 由 trigger 名决定（`gcb/<trigger>`） | ✅ **完全可控**（读 check 名注册表） |
| 增量语义 | ⚠️ build 检出的是**合并结果**，要自己算 | ✅ 触发器手里就有 PR 号 + changed files |
| **没跑起来时** | ❌ PR 永远 "Waiting for status" | ✅ **触发器主动补写失败 check** |
| 门禁配置改动 | ⚠️ 要改成 Cloud Build 的 context 名 | ✅ **零改动**（注册表驱动） |
| `merge_group` | 不可控 | 将来可自接 |

> ★ **但第一步仍然建议先跑架构 A 一次**（半天），只为验证两件事：
> **① 结果到底能不能回写到 GHES**（整条链路最后一步，也是最不确定的一步）；
> **② Cloud Build 写出来的 check 到底叫什么名字**。
> 这两个产出直接决定架构 B 的接口设计。
> **验证完就切架构 B**，不要停在 A。

**★ 薄层触发器的职责边界（严格）**

| 它做 | 它**不做** |
|---|---|
| 收 webhook → 验签 → 去重 → 入队 | ★ **不判定合规**（判定逻辑在 Cloud Build 的 step 里） |
| 决定要不要触发这次 CI | ★ **不改代码**（未来 CWE 修复是独立动作 + 独立身份） |
| 触发 Cloud Build 并传参（SHA / base / changed files） | ★ **不查 CR 平台**（那是 CR Check 的事） |
| 回写 build 结果为 check run | ★ **不部署**（部署是 Argo CD 的事） |
| 超时兜底：主动写一条 failure check | ★ **不做审批**（审批是人的动作） |

**★ 禁用 Actions 后要自己补的三个平台能力**

| # | 缺什么 | 自己怎么做 | 落在哪 |
|---|---|---|---|
| **1** | **重跑入口** | PR 页面的 "Re-run jobs" **只对 Actions 生效** → 提供 `POST /ci/retry`（用 `checkName` + `head_sha` 定位），或运维跑 `gcloud builds triggers run <TRIGGER> --region=<R> --branch=<PR分支>` | 触发器新增端点 / Runbook |
| **2** | **日志与制品留档** | Cloud Build 默认只进 Cloud Logging（会过期）→ 配 `artifacts.objects`（GCS）+ `logsBucket` | build config |
| **3** | **Secrets 注入** | 没有 `secrets.*` → **Secret Manager** + Cloud Build SA 的 `roles/secretmanager.secretAccessor` | `gcloud secrets add-iam-policy-binding` |

**Cloud Build 侧的三个关键点**

1. **step 之间只有 `/workspace` 共享** → 工具装进 `.tools`，每个 step 显式改 `PATH`。
2. **校验失败不中断构建** → 每个校验 step 用统一包装器，**永远 exit 0**，
   把真实退出码翻译成结构化结果（`0 → passed` / `77 → skipped` / 其它 → `failed`）。
   真正决定红绿的是**最后一个 report step** → ★ **先出报告，再判红绿**。
3. **增量语义** → 只检查本次改动的文件，否则历史遗留错误让 CI 永远红。

**要跑哪些校验**

| 校验 | 实现 | 注意 |
|---|---|---|
| YAML 语法 | `ruby:3.3`（标准库自带 YAML，零安装）或 python yaml | Helm 模板（`{{ .Values.x }}`）不是合法 YAML → 排除 `*/templates/*` |
| Shell / Python 语法 | `python:3.11`（full，自带 bash + python3 + git） | — |
| Kustomize build | `kustomize build` | 需要渲染依赖 |
| Helm lint / template | `helm` | 需要装 helm（幂等安装脚本） |
| 清单结构自检 | 校验必填字段、标签、命名 | 属于**内容门禁**，最有价值 |

**失败语义**
- 校验失败 → check `failure` + **逐条说明**（哪个文件、哪一行、什么错）
- 校验跳过 → check `skipped`（★ 但**门禁 check 本身不能 skipped**，否则被当作通过）

**幂等保证**
- **同名 check 覆盖**：每次都写同一个 `name` 的 check run，最新结论就是唯一有效结论
- ★ 同一 PR 连续 push 两次会有两个 build 并行跑，**老的可能后完成 → 覆盖新结果**
  → 回填前**比对 PR 当前 head SHA**，不一致就丢弃

**超时预算**：单个校验 step 5 分钟；整个 build 15 分钟；
超时的兜底 = 薄层服务**主动写一条失败 check**。

**观测点**
| 指标 | 含义 |
|---|---|
| build 失败率 | Cloud Monitoring / Pub/Sub 告警 |
| check 写入数 vs 判定数 | 差值持续增大 → **写回失败**（独立告警） |
| "没跑" vs "跑了红" | 两种 API 都查（`check-runs` + `statuses`） |

---

### ③-B CR Check（变更是否合规）

**输入**：`pull_request` 事件 + CR 平台的查询结果。

**处理流程**
```
① 提取 CR 号（label / body marker / 标题前缀 三载体）
② 查 CR 平台：存在？状态？审批人？目标环境？有效期？
③ 跑规则 R1~R7（collect-all，不是 fail-fast）
④ 渲染 Markdown 输出（逐条列出通过/失败 + 说明）
⑤ 写 check run
```

**★ 判定引擎的两个设计原则**

| 原则 | 内容 | 为什么 |
|---|---|---|
| **collect-all** | 跑完**所有**规则，收集全部结果，**不是**遇到第一个失败就停 | 用户要看到"**哪条**规则不通过、缺什么"。快速失败只能告诉第一个问题 → 改完再提交又撞上第二个 → 体验极差 |
| **基于当前快照** | 每次都读**当前 PR 快照**再判定，**不信任事件 payload** | 事件会乱序、会重复；用旧 payload 判定会出错 |

**★ 写 check 的两阶段**
```
① 先置 in_progress（评估期间合并被正确阻断）
② 判定完成后写终态
```

**失败语义**

| 情况 | 结论 | 说明 |
|---|---|---|
| 规则不通过 | `failure` | 输出逐条说明 |
| **CR 平台调用失败** | ★ `failure` + **告警** | **系统异常不得写 success**（R13） |
| CR 号解析不到 | `failure` | R1 |
| CR 平台返回未知状态 | `failure` | fail-closed |
| 非受管分支 | **不产生 check** | 否则污染 PR 列表、消耗配额 |

**幂等保证**
- 同名 check 覆盖
- `X-GitHub-Delivery` 幂等键
- **R7 占用表**：一张 CR 不能被两个 PR 同时占用

**超时预算**

| 环节 | 预算 |
|---|---|
| CR 平台调用 | 5 秒 |
| GitHub API 单次调用 | 10 秒 |
| 判定任务总耗时 | 60 秒（可调） |

**观测点**

| 指标 | 含义 | 用途 |
|---|---|---|
| `cr_check_evaluations_total{result}` | 判定任务数 | 总量趋势 |
| `cr_check_rule_failed_total{rule_id}` | **各条规则失败次数** | ★ **哪个规则最常拦人** → 优化交互 |
| `cr_check_evaluation_duration_seconds` | 判定耗时直方图 | 性能 |
| `cr_check_crplatform_requests_total{result}` | CR 平台调用 | 外部依赖健康度 |
| `cr_check_github_api_errors_total{code}` | GitHub API 错误 | 出站健康度 |
| `cr_check_checks_written_total` | 写入 check run 次数 | 与 evaluations 对比 |
| `cr_check_recheck_scanned_total` | 重扫检查的 PR 数 | 兜底覆盖量 |
| ★ `cr_check_recheck_flipped_total` | **重扫时结论翻转次数** | ★ **= 事件丢失的量度** |

---

## ④ 回写 Check

**输入**：判定结论。

**API**
```
POST   /repos/{o}/{r}/check-runs       { name, head_sha, status: queued }
PATCH  /repos/{o}/{r}/check-runs/{id}  { status: completed, conclusion, output }
```

**★ 契约**
| # | 契约 | 错了的后果 |
|---|---|---|
| **C1** | `name` 逐字符等于 ruleset 的 `context`（含斜杠） | ★ **静默**：永远等一个不存在的 check → 全员卡住 |
| **C2** | `app.id` 等于 ruleset 的 `integration_id` | ★ **静默 + 危险**：任何同名 check 都能骗过门禁 |
| **C3** | `head_sha` = PR 当前 head SHA | 老结论冒充新结论 |

**★ 结论值铁律**
> 只能写 `success` / `failure` / `action_required`。
> `neutral` / `skipped` **被 GitHub 当作通过** → 写了等于开门。

**失败语义**
- 写 check 失败 → 记录指标 + 日志；**GitHub 侧会一直等 → 全员卡住** → 必须告警
- ★ **"读到了但没写出去"必须是一个独立告警**，不能靠"PR 上没 check"这种间接现象发现

---

## ⑤ 门禁生效

**在哪执行**：**GitHub 服务端**。不需要 runner，不受仓库里文件被篡改影响。

**判定依据**
```
① required_status_checks 的 context 匹配
② integration_id 匹配（来源必须是指定 App）
③ conclusion ∈ {success}（skipped/neutral 视为通过）
```

**★ 门禁的三态**
- `active` — 强制
- `evaluate` — 只记录不拦（★ **上线灰度用这个**）
- `disabled` — 关闭

**★ 上线顺序（不可颠倒）**
```
1. 在测试仓库上"只报不拦"（evaluate）
2. 合一个故意不合规的 PR → ★ 验证 S1/S2/S3 三种静默失效全部暴露
3. 确认无误 → 改 active
4. 再考虑升到组织级 ruleset
```

> ⚠️ **组织级 ruleset 配错 = 全组织一起卡，只有 org owner 能改。**
> 所以先在仓库级验证，再上组织级。

---

## ⑥ 批准

**两个独立的授权来源**

| 来源 | 判定什么 | 权威在 |
|---|---|---|
| **required reviews** | 代码是否被人看过、够不够人 | GitHub（人） |
| **CR 平台状态** | 变更单是否 Approved/Implement、审批是否充分、是否在维护窗口 | CR 平台 |
| **Environment 部署保护** | 部署前是否有人放行 | GitHub（人） |

> ★ **注意**：合并门（CR Check）与部署门（Environment）**是两回事**。
> CR Check 答的是"这次变更**合不合规**"；
> Environment 答的是"**允许部署到生产吗**"。

---

## ⑦ 合并

**合并方式影响门禁语义**

| 方式 | 影响 |
|---|---|
| **squash** | ★ commit message 规则校验的是**合并后的 message**——单个 commit 合规但合并后不合规 |
| merge commit | 保留多个 commit，每个都要合规 |
| rebase | 逐个 commit rebase |

**★ 强制只允许一种**（ruleset 的 `allowed_merge_methods: ["squash"]`），
否则 commit message 前缀这类规则会出现歧义。

---

## ⑧ 交付执行

**Argo CD 的 webhook 只做 refresh**
```
webhook   = "Git 变了，你不用再等了，现在就重新看一眼"
auto-sync = "看完发现不一样，自动改"
driver    = "看完发现不一样，我替你按按钮"
```

**★ 路径勘误**：`/api/webhook`（v3.x），不是 `/api/webhook/github`（v2.x 旧路径）。

**同步决策**

| 模式 | 谁按按钮 | 幂等责任 | driver 挂掉 |
|---|---|---|---|
| **纯自动** | Argo CD 内部 controller | Argo CD（按 SHA 去重） | **无影响** |
| **外部驱动** | CD Driver → Argo CD API | ★ **Driver（必须自己设计幂等键）** | **全部停止**（除非有降级） |
| **混合 F** | 按环境分 | 两者都要 | prod 停、dev 继续 |

**★ 三个正交开关**（时间 / 自动 / 驱动）见 `00-architecture-overview.md` §6.2。

**门禁 B（同步门）的落点**：**PreSync Hook**
—— 只有部署侧知道"实际发布的版本"，所以"发布的实际版本必须合规"这条规则
**只能**写在 PreSync Hook，不能写在 Ruleset。

**失败语义**
| 失败 | 表现 | 兜底 |
|---|---|---|
| Argo CD 渲染失败 | Application `ComparisonError` / `Unknown` | 同步根本不会发生（天然的最后防线） |
| 同步失败 | `OperationFailed` | `retry` 指数退避；或人工介入 |
| 同步窗口外 | 被窗口拒绝 | UI 显示 red/orange/green |
| 集群准入拒绝 | 同步报 403，Argo CD 显示 degraded | Gatekeeper 策略修订 |

**幂等保证**
- Argo CD：**同一 SHA + 同样参数只同步一次**（官方保证）
- 失败的 SHA **不会自动重试** → 需要配 `retry`
- ★ **开了自动同步就不能回滚**（官方明确）

**★ CD Driver 调 API 的三个核心调用**
```
GET  /api/v1/applications/{project}/{app}          查状态（决策前必须查）
POST /api/v1/applications/{project}/{app}/sync?revision=<SHA>&prune=false
                                                     ★ 必须显式传 revision
GET  ... （轮询 status.operationState.phase）        查同步结果
```

> ⚠️ **不传 `revision` 会同步到"当前 revision"** —— 这是最危险的写法：
> 同步的可能不是审批过的那个 SHA。

**driver 的最小权限**（`argocd-rbac-cm` 的 `policy.csv`）：
```
p, role:cd-driver, applications, sync, proj:platform-prod/*, allow
```
★ **不给 `applications, update`** —— 否则能改 Application spec，
绕过"Git 是唯一真相"。

**★ 权威口径 API**（想确认某分支上实际生效的规则）：
```
GET /repos/{owner}/{repo}/rules/branches/{branch}
```

**超时预算**
- 默认轮询：`timeout.reconciliation` = **120s + 60s jitter**
- 配了 webhook 后：push → **<10s** 内 Application 变 OutOfSync

---

## ⑨ 结果回写（★ 闭环的关键）

**没有这一步，GitHub 上永远看不到"这次到底部署成功没有"。**

**通道**
```
Argo CD operationState
    ↓  Notifications service.github
commit status  +  check run  +  deployment  +  PR comment
    ↓
GitHub 上看得见 → 可被 required_deployments 规则引用 → 闭环
```

**★ deployment 对象的关键字段**
| 字段 | 要求 |
|---|---|
| `sha` | ★ **必须等于 CR 审批的那个 SHA** |
| `environment` | ★ 必须与 ruleset 的 `required_deployments.environment_name` **完全一致**（大小写敏感） |
| `reference` | Argo CD 的 `status.operationState.syncResult.revision` |

**★ 三个名字必须对齐**（写成同一个常量）：
```
ruleset.environment_name  ==  deployment.environment  ==  Notifications template 的 environment
```
任何一个不一致 → **所有 PR 卡死**。

**`required_deployments` 的规则形态**
```json
{ "type": "required_deployments",
  "parameters": { "required_deployment_environments": ["production"] } }
```

> ⚠️ **Notifications 的 `github.deployment` 字段里 `autoMerge` 官方默认是 `true`**。
> 部署历史版本时**必须显式写 `autoMerge: false`**，
> 否则 GitHub 会把分支指针推到部署的那个 SHA。
>
> ⚠️ **失败也要写**（准备一个 `template.app-sync-failed`），
> 否则 GitHub 上还显示着上一次的 success。

**失败语义**
- 写回失败 → 通知引擎会忽略并标记完成 → **GitHub 上看不到部署失败**
  → 必须靠巡检核对（而不是靠通知成功）

**观测点**
- 巡检：commit 上有 check 结论的 PR 是否都已合并/关闭
- 巡检：**required context 列表 vs 实际能产出这些 context 的组件列表** → 不一致就告警

---

## ⑩ 集群准入

**在哪**：K8s API Server 的 Admission 阶段。

**管什么**：**集群里最终跑的东西**——
镜像 tag 必须有值、不能 `latest`、必须有归属标签、资源配额、命名规范。

> ★ **所以镜像 tag 这类规则必须放在这一层**，
> 放在 GitHub 侧会被人直推或外部系统改集群时绕过。

**失败语义**
- Gatekeeper Webhook 故障 → 若 `failurePolicy: Fail` 则集群写入全挂
  → 缓解：配 PDB + 多副本；先 `Ignore` 观察期再收紧

---

## 附录 A：全链路可靠性汇总

| 环节 | 至少一次 | 可能乱序 | 可能丢失 | 失败表现 | 兜底 |
|---|---|---|---|---|---|
| ② 事件投递 | ✔ | ✔ | ✔ | PR 上**没有** check | ★ 定时重扫 |
| ③ 判定 | ✔ | ✔ | ✔ | 同上 | 同上 |
| ④ 回写 | ✔ | — | ✔ | 同上 | 同上 + 独立告警 |
| ⑤ 门禁 | — | — | — | 全员卡住 | 熔断开关（人工/有时限/有审计） |
| ⑧ 交付执行 | ✔ | — | — | Application 卡 OutOfSync | `retry` + 人工 |
| ⑨ 回写 | ✔ | — | ✔ | GitHub 上看不到部署失败 | 巡检 |

---

## 附录 B：★ 六个 Gate（判断"做完了没有"）

| Gate | 阶段 | 通过标准（可验证） |
|---|---|---|
| **G0** | 连接层 | App / connection / trigger 配置齐全且状态正确 |
| **G1** | 触发层 | PR 一开，构建列表里有新 build |
| **G2** | 执行层 | build 里跑的是**你要的检查**，且**故意搞坏能红** |
| **G3** | 回写层 | PR 页面出现 check；**名字已确认并固化** |
| **G4** | 门禁层 | required check 配好；**PR 变红真的合不进去** |
| **G5** | 兜底层 | 停掉执行路径时，PR **不会无限等待**（要么明确失败，要么明确放行） |

> ★ **硬规则**：
> **不要在 G4 没通过之前宣布"CI 配好了"**；
> **也不要在 G5 没通过之前把它设成 required**（否则一旦 CI 挂了，全员 PR 卡死）。

---

## 附录 C：巡检清单（每天/每周）

| 项 | 频率 | 检查方式 | 异常含义 |
|---|---|---|---|
| 受管分支上 open 且 required check 缺失的 PR | 10 分钟 | GitHub API | ★ **CI 没跑起来**（最常见翻车点） |
| `recheck_flipped` 指标 | 每天 | Prometheus | **事件丢失的量度** |
| `checks_written` vs `evaluations` 差值 | 实时 | Prometheus | **写回失败**（独立告警） |
| required context 列表 vs 实际产出者列表 | 每天 | 脚本 | 有 context **永远不会被产出** → 全员卡死 |
| 队列深度 | 实时 | Prometheus | 积压 |
| CR 平台可用性 | 实时 | 探测 | fail-closed 触发 → 全员合不了 |
| check 名 / integration_id / 分支范围一致性 | 每次改配置 | 静态校验脚本 | C1/C2/C3 断裂 |

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/01-core-concepts]] · [[Release/architecture/03-architecture-review]] ·
  [[Release/architecture/04-explaining-to-novices]] · [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/argocd-topics/git-apps/13-cr-check-go-design]] ·
  [[ucp/argocd-topics/git-apps/14-rulesets-and-gitapp-gate]] ·
  [[ucp/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications]] ·
  [[ucp/argocd-topics/gh-enterprise/23-cd-driver-and-argocd-api-sync]] ·
  [[ucp/argocd-topics/06-opa-gatekeeper-impact]]
- 仓库导航：[[ucp/ucp-mindmap]]
