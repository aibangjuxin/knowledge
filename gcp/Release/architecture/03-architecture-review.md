---
title: 03 · 架构评审：还应该考虑哪些东西
created: 2026-11-30
type: architecture
status: current
---

# 03 · 架构评审

> **这份文档的定位**
>
> 前三份文档描述的是"**已经想清楚的部分**"。
> 这份文档回答另一个问题：
> ★ **从架构角度看，我们还欠哪些东西？哪些地方现在看着对、其实是坑？**
>
> 组织方式：
> - §1–§3 是**必须先拍板**的（不拍板后面全是白工）
> - §4–§8 是**必须补齐的能力**（分优先级）
> - §9 是**已知边界与风险**
> - §10 是**扩展位**（CWE 自动修复等）

---

## 1. 先拍板的 8 件事（不拍板后面全是白工）

| # | 问题 | 影响 | 建议 |
|---|---|---|---|
| ★ **Q1** | ✅ **已定（2026-11-30）**：**Actions 完全禁用**。CI 执行体自研，走 **GCP Cloud Build**（或等价逻辑） | 决定 merge queue / `required_workflows` 能否用 | ★ 详见 §1.1「Q1 已定后的连锁影响」。**本文档全部按"完全禁用"展开** |
| **Q2** | **CR 平台的 `targetEnv` 字面量是什么？**（`prd` / `PRD` / `pre-prod` / `staging` / `PRE`？） | ★ **R5 直接判它**——字面量对不上 = 所有生产 PR 都判不通过 | 向 CR 平台团队确认，写进 `policy.yaml` |
| **Q3** | **"可执行的 implement 状态"在平台里的准确枚举值？平台还有哪些状态？** | R3 的白名单 | 拿平台状态字典；**未同步的新状态 = 判不通过（fail-closed，安全）** |
| **Q4** | **维护窗口定义在哪：我们的配置（固定时段）还是平台侧（每张 CR 自带）？** | R6w 的判定位置 | 两边都要判（见 §2.1），但**唯一真相源要定** |
| **Q5** | **"Approve"的权威来源是 CR 平台还是 GitHub Environment？** | 决定 CR Check 与 GitHub 的耦合点 | ★ **CR 平台为准**（它是变更单系统）；GitHub Environment 只做**二次人工闸** |
| **Q6** | **维护窗口以谁的时间为准？时区？** | `syncWindows.timeZone` 与 CR 平台窗口必须一致 | 全公司统一 **UTC 存储**，展示层转本地；CR 平台与 Argo CD 必须同源 |
| **Q7** | **driver 挂了，prod 是停还是退回全自动？** | 降级策略：安全性 vs 可用性 | ★ **分级**：dev 退回全自动；**prod 停 + 告警**（生产宁停勿乱） |
| **Q8** | **GitHub 与 Argo CD 之间的延迟目标是多少？** | 决定是否必须上 driver | dev < 30s、prod < 5min。**达不到 prod 目标才需要 driver** |

> ★ **Q1–Q4 应该在写第一行代码之前问完**。
> 这四条决定 `policy.yaml` 的内容，而 `policy.yaml` 的 `checkName`
> 又和 ruleset 的 `context` **逐字符绑定**（C1 契约）→ 改一个字就是一次静默失效。

---

## 1.1 ★ Q1 已定后的连锁影响（Actions 完全禁用）

> **决策**：Actions 完全禁用。CI 校验由**自研逻辑**调用 **GCP Cloud Build** 执行。
> 下面是从这个决策直接推导出来的后果——**每一条都会改变工作内容**。

### 1.1.1 能力层面：哪些没了，哪些有了

| 能力 | Actions 有 | 我们（禁用后） | 说明 |
|---|---|---|---|
| **事件源** | `on: pull_request` | ★ **我们的 GitHub App 收 webhook** | 已实现（`internal/webhook/`） |
| **取代码** | `actions/checkout` | **Cloud Build 自动 clone** | 需 Developer Connect connection 打通 Google → GHES |
| **执行环境** | 托管 runner | ★ **Cloud Build（Google 托管）** | 有独立 VM，隔离性比托管 runner 好 |
| **回写 Check** | runner 自动调 | ★ **我们的 App 调 Checks API** | **这是我们要写的主要代码** |
| **触发编排 / 并发取消** | 平台提供 | ★ **我们自己实现**（队列 + 去重） | `X-GitHub-Delivery` 幂等键 |
| **矩阵 / 缓存** | 平台提供 | ❌ **没有** | 要么拆成多个 build config，要么自己造 |
| **`GITHUB_TOKEN` 自动注入** | 平台提供 | ❌ **没有** | ★ **必须自己用 installation token** |
| **日志 UI / 重跑按钮** | 平台提供 | ❌ **没有** | 重跑要自己提供入口（`gcloud builds triggers run`） |
| **Artifacts 留档** | 平台提供 | ⚠️ **要自己配** `artifacts` / `logsBucket` | 否则日志只进 Cloud Logging，会过期 |

### 1.1.2 ★ 三个"彻底消失"的能力（没有任何等价物）

| 消失的能力 | 为什么没了 | 替代方案 | 代价 |
|---|---|---|---|
| **`required_workflows`** | 它本质就是 Actions（"组织级强制跑某个仓库的 workflow"） | **组织级 Ruleset** + `required_status_checks`（context 指向我们的 check） | ★ **注意**：组织级 ruleset 配错 = **全组织一起卡**，只有 org owner 能改 → 必须先在仓库级验证 |
| **`merge_group` 事件触发的 CI** | merge queue 必须有 CI 报告 check | Q1 App 订阅 `merge_group` / Q2 外部 CI 监听 `gh-readonly-queue/*` / **Q3 不用 merge queue** | ★ **建议 Q3**：第一期不做，用 Argo CD 同步窗口兜底 |
| **"跑真实单测/集成测试"** | 这类能力只能由 runner 提供 | 只能上**外部 CI**（另一套 CI 平台） | ★ **这是禁用 Actions 的直接代价**，要向业务方说清楚：YAML/Helm/策略校验我们能自己做，**跑项目单测需要另找地方** |

### 1.1.3 ★ 三个必须自己补的"平台能力"

| # | 缺什么 | 自己怎么做 | 对应实现 |
|---|---|---|---|
| **1** | **重跑入口** | PR 页面的 "Re-run jobs" **只对 Actions 生效** → 提供 `POST /ci/retry` 或运维直接 `gcloud builds triggers run <TRIGGER> --branch=<PR分支>` | 新增端点或 Runbook 命令 |
| **2** | **日志与制品留档** | Cloud Build 默认只进 Cloud Logging（会过期）→ 配 `artifacts.objects`（GCS）+ `logsBucket` | build config 配置 |
| **3** | **Secrets 注入** | 没有 `secrets.*` → 用 **Secret Manager** + Cloud Build SA 的 IAM | `gcloud secrets add-iam-policy-binding` |

### 1.1.4 ★ 一个架构收益：check 名完全自控

> **这是"完全禁用"带来的最大正面收益，值得单独利用。**

| | 依赖 Cloud Build 官方 GitHub trigger | ★ 自研触发器 |
|---|---|---|
| check 名 | `gcb/<trigger>`（**平台生成**） | **完全自控**（如 `YAML 语法校验`） |
| 名字稳定性 | 改 trigger 名 = **门禁引用断裂** | 由**注册表**管理，改名有 CI 校验 |
| 一条 build 几条 check | **1 条** | 想写几条写几条 |
| 超时兜底 | ❌ 只能等 | ★ **主动写一条 failure check** |
| `merge_group` | 不可控 | 将来可自接 |

**★ 落地方式：check 名注册表**

```yaml
# check-names.yaml —— 全系统唯一的 check 名来源
checks:
  yaml-syntax:      { name: "YAML 语法校验",      context: "YAML 语法校验" }
  shell-syntax:     { name: "Shell 语法校验",     context: "Shell 语法校验" }
  manifest-struct:  { name: "清单结构自检",       context: "清单结构自检" }
  cr-validation:    { name: "cr/prod-validation", context: "cr/prod-validation" }
```
> ★ **R1（Ruleset）从注册表读 `context`，CI 侧从注册表读 `name`** →
> **C1 契约从"两处人工同步"变成"两处读同一份配置"**。
> 再配一个校验脚本断言 ruleset 里引用的 context **确实存在于注册表**，
> 就彻底消灭了 S1（check 名字不匹配 → 全员卡住）这种静默失效。

---

## 2. 三个"时间"必须分清，且必须都判

### 2.1 CR 有效期 vs 维护窗口

```
① CR 有效期：  "这张 CR 还能用吗"        → 来自 CR 平台（validFrom / validTo）
② 维护窗口：    "现在允许部署吗"          → 来自配置（policy.yaml）或 CR 平台
```

> ★ **两个都要判**：
> 只判① → 在 CR 有效期内但半夜 3 点也能合（违反维护窗口）；
> 只判② → 窗口内但 CR 已过期也能合。

### 2.2 还有一个坑：时区

> ⚠️ **时区必须用 IANA 名**（`Asia/Shanghai`），不能用 `time.FixedZone("CST", 8*3600)`。
> 后者会把 DST 规则写死——现在看不出问题，换个时区或改了夏令时规则就会算错。

### 2.3 ★ "窗口过期仍能合并"——这是**整个架构最隐蔽的漏洞**

```
10:00  CR 有效 → 判定 success ✅
10:05  Maintenance Window 关闭
10:30  有人点 Merge
       → GitHub 看到 head SHA 上有个绿 check → 放行 ❌❌❌
```

**根因**：required status check 是**按 head SHA 查已有结论**，不会在 merge 时刻重新执行规则。

**解法（按推荐度排序）**

| 解法 | 触发源 | 延迟 | 成本 | 备注 |
|---|---|---|---|---|
| ★ **定时重扫重评** | 内部 cron | ≤ 轮询间隔 | 低 | **必做项**；同时解决"事件丢失" |
| **CR 平台回调** | 平台侧推"窗口开/关、状态变更" | 实时 | 中 | 需平台支持；能消掉"时间流逝"类触发 |
| **Merge Queue** | GitHub 的 `merge_group` 事件 | 精确 | 高 | **第二期**；无 Actions 时需额外投入 |

> ★ **推论**：**事件驱动覆盖的是"有人做了某个动作"**。
> 时间过去了、CR 平台把状态改成 Rejected 了——**都没有事件**。
> 所以纯事件驱动的门禁**天生有漏洞**，必须有第二个触发源。

---

## 3. 三条必须查清的事实（别用"感觉通了"当依据）

| # | 事实 | 怎么验 | 不通过说明 |
|---|---|---|---|
| **F1** | connection / App 装好了 | `gcloud builds connections describe` → `installationState == COMPLETE` | App 没装完 / SAML 没授权 |
| **F2** | repository 绑到正确的 GHES 仓库 | `gcloud builds repositories describe` → `remoteUri` 是 `https://<ghe-host>/<ORG>/<REPO>.git` | 填成了 github.com 的地址 |
| **F3** | trigger 指向正确的 build config | `gcloud builds triggers describe` → `buildConfig.path` 指向仓库里的文件 | 路径写成了绝对路径（要的是**仓库相对路径**） |
| **F4** | PR 事件真的能触发 build | 提 PR → `gcloud builds list` 看有没有新 build | webhook 方向不通 / region 不一致 |
| **F5** | build 能拉到源码 | `gcloud builds log` 能看到 clone 成功 | Google → GHES 方向不通 / 自签 CA / 防火墙 |
| ★ **F6** | **结果能回写到 GHES** | `gh api .../commits/<SHA>/check-runs` 和 `.../statuses` **两个都查** | 整条链路最后一步断掉 |

**★ F6 的产出是整个项目的"事实源"**：这个字符串就是后面 required status checks 里要填的东西。
**把它写进一处配置**（如 `policy.yaml` 或 `check-names.yaml`），后面所有地方引用它。

> ★ **不要照抄文档里的名字**——名字由平台决定（形如 `gcb/<trigger>`），
> **以实测为准**。

---

## 4. 能力缺口清单（按优先级）

### P0 —— 不补就上线不了

| # | 缺口 | 为什么是 P0 | 怎么做 |
|---|---|---|---|
| **P0-1** | **静态契约校验**（C1/C2/C3） | 三个契约错了都是**静默**失效——不报错、不告警，只有联调时才发现 | 写一个校验脚本，**在 CI 里跑**，断言 `policy.yaml` 的 `checkName` == ruleset 的 `context`、`integration_id` == App ID、`managedBranches` ⊆ `ref_name.include`。★ 还要断言 **CR Check App 不在任何 `bypass_actors` 里** |
| **P0-2** | **定时重扫（recheck）** | 事件丢失 + 窗口过期两个漏洞的**唯一共同解** | 每 N 分钟列出受管分支上 open 的 PR，重跑判定并覆盖 check。**必须先做这一项再上线** |
| **P0-3** | **兜底收场机制** | CI 没跑起来时 PR 永远 "Waiting for status" → 全员卡死且看不出原因 | 三选一：巡检脚本告警 / 薄层服务超时后补写失败 check / 定期重跑 |
| **P0-4** | **熔断开关** | 没有它，第一次 CI 故障就意味着"全员卡死 + 慌乱改配置" | 提前约定：谁有权、用什么方式、在多久内降级。★ **人工、有时限、有审计**——绝不做成自动放行 |
| **P0-5** | **"读到了但没写出去"的独立告警** | 这是最常见的翻车点，且只能靠间接现象发现 | `checks_written` vs `evaluations` 差值持续增大 → 告警 |
| **P0-6** | **公有网入口的加固** | 我们从"轮询"变成了"公网服务" | 只暴露一个路径、HMAC 验签（常量时间）、限流、`MaxBytesReader`、可信 TLS 链、凭据不落盘、运维端点（`/metrics` `/readyz`）不上公网 |
| **P0-7** | ★ **check 名注册表 + 契约校验脚本** | 我们自己拥有全部 check 名 → 做成唯一真相源，C1 契约从"人工同步"变成"读同一份配置" | `check-names.yaml` + 校验脚本断言 ruleset 引用的 context 存在于注册表 |
| **P0-8** | ★ **触发器的重跑入口** | 禁用 Actions 后 PR 页面没有 "Re-run jobs" | `POST /ci/retry` 或 Runbook 里的 `gcloud builds triggers run` |

### P1 —— 不补会痛，但能上线

| # | 缺口 | 影响 | 优先级理由 |
|---|---|---|---|
| **P1-1** | ✅ **已由架构 B 解决** | 自研触发器可以想写几条 check 写几条，名字也完全自控 | ★ 随架构 B 一并落地 |
| **P1-2** | **增量语义**（只看本次改动） | 全量扫描 → 历史遗留错误让 CI 永远红 → ★ **大家学会无视它 = CI 最常见的死法** | 不做的话 CI 三个月内必然被无视 |
| **P1-3** | **本地与 CI 同一条命令**（Makefile） | 开发者本地无法复现 CI 结论 → 排查成本高、支持成本高 | 直接影响团队效率 |
| **P1-4** | **结果回写（Notifications `service.github`）** | 没有它 = 闭环断裂，"所有 trigger 都走 GitHub" 只是口号 | 与"控制面板"的核心诉求直接相关 |
| **P1-7** | ★ **Cloud Build 日志与制品留档** | 默认只进 Cloud Logging（会过期）→ 事后无法追溯某次 CI 为什么红 | 配 `artifacts` + `logsBucket` |
| **P1-8** | ★ **矩阵 / 缓存能力缺失的替代** | Actions 的 matrix / cache 没有等价物 | 要么拆多个 build config（每条 check 一个），要么在 build 里自己实现 |
| **P1-5** | **巡检脚本**（每天核对 required context vs 实际产出者） | 删掉一个 trigger 但 ruleset 还要求它 → **所有 PR 永久卡住**（静默灾难） | 清账类问题会随时间积累 |
| **P1-6** | **分支治理**（`feature/*` → `release/prd` → `release/prod`） | 分支拓扑不定 → 规则集分层无从谈起 | 影响 ruleset 设计 |

### P2 —— 规模化后才痛

| # | 缺口 | 什么时候痛 | 备注 |
|---|---|---|---|
| **P2-1** | **Merge Queue** | 批量合并出现竞态时 | 无 Actions 时需 Q1/Q2 额外投入；**第一期不做** |
| **P2-2** | **多集群 / 多 project 纳管** | 集群数超过个位数时 | `ApplicationSet` 的 `cluster` generator + 声明式 cluster secret |
| **P2-3** | **CD Driver（外部驱动）** | prod 需要"三条件同时满足才同步"时 | 若 prod 用"自动 + 窗口护栏"（组合 B）也能先上 |
| **P2-4** | **多语言 / 多区域的 check 名治理** | 团队变多时 | check 名的命名规范与唯一性 |

---

## 5. 架构上的"隐性假设"——上线前逐条确认

| # | 假设 | 如果不成立会怎样 | 怎么验 |
|---|---|---|---|
| **A1** | 「GitHub 是唯一输入源」= 用户不会绕过 GitHub 直接 kubectl | 门禁被绕过 | ★ **这条永远不成立**——所以必须有 Gatekeeper 准入门兜底 |
| **A2** | 「CR 平台是审批的唯一真相源」 | 两边审批状态不一致 | 确认 CR 平台的状态字典与回调能力 |
| **A3** | 「GitHub 的 required check 会在 merge 时刻重新判定」 | ★ **假**——它只查已有结论 | 已在 §2.3 处理 |
| **A4** | 「webhook 投递失败会自动重试」 | ★ **假**——不会重试 | 已在 P0-2 处理 |
| **A5** | 「CR 平台不可用时可以让判定通过」 | ★ **假**——必须 fail-closed | 已在代码里处理 |
| **A6** | 「所有 PR 都会触发 CI」 | fork PR / paths 过滤 → **PR 永久 BLOCKED** | ★ 实测 fork PR 行为；**不要给 CI 加 `paths` 过滤** |
| **A7** | 「cloudbuild trigger 会回写 GitHub check」 | ★ **不一定**——webhook trigger 类型**不会** | 实测 F6；需要就上薄层触发器 |
| **A8** | 「一个 App 可以有多个 Webhook URL」 | ★ **假**——官方保证**只有一个** | 需要多端点就选一个 + 另一条链路兜底 |
| **A9** | 「Ruleset 的规则是"或"关系」 | ★ **假**——所有适用 ruleset 的规则是**"与"** | 官方保证；设计规则分层时按"与"想 |
| **A10** | 「`automated.enabled` 不写 = 关闭」 | ★ **假**——null 等同于 enabled | ★ **必须显式写 `enabled: false`** |

---

## 6. 身份与权限：容易被忽略的三条

| # | 纪律 | 为什么 |
|---|---|---|
| **P1** | ★ **写 check 的**和**执行部署的**必须不是同一个 App | 否则"自己给自己发合格证" |
| **P2** | **CR Check App 绝不能进任何 `bypass_actors`** | 等于让裁判给自己发通行证 |
| **P3** | **bypass 只能是 `pull_request` 模式**，只给应急组（Team） | 保住"有人能救火" + "每次救火都有审计痕迹" |

**为什么 Notifications 要单独一个 App**
它需要 `Deployments: Write` 和 `Commit statuses: Write`，而 CR Check 只需要 `Checks: Write`。
**权限越小，攻击面越小**；把"判定"和"播报"混在一个 App 里，
等于给裁判发了一张"发合格证"的权限。

---

## 7. 安全：PR 是攻击面

| 事项 | 做法 |
|---|---|
| **PR 上来的代码不可信** | PR build **不要挂生产 secrets** |
| **build config 的来源** | PR trigger 用**仓库里 PR 分支的 build config**（可被 PR 篡改）→ **里面不能有特权逻辑**；特权操作只允许在 main 触发 |
| **build 用的 SA** | PR build 用**专用 SA**，只给读权限；**部署权限的 SA 只给 main 分支的 build** |
| **fork PR** | ⚠️ 实测行为。**若 fork PR 不触发 CI → required check 永不上报 → PR 永久卡住**（→ P0-3 兜底必做） |
| **网络出口** | PR build 不需要出网到生产 |
| **webhook 验签** | HMAC-SHA256 + **常量时间比较**；**先验签再看事件** |
| **PR 标题 / 正文里的输入** | 当**不可信输入**处理——不要拼进 shell 命令、不要拼进 SQL |
| **check 名 / context 名** | 作为**契约**管理，不是随便取的字符串——它会出现在 GitHub 服务端的配置里 |

---

## 8. 可观测性：这套系统"坏了"的四种方式

| 坏法 | 现象 | 靠什么发现 |
|---|---|---|
| **门禁太松**（静默放行） | 不合规的 PR 合进去了 | ★ 定期"合一个故意不合规的 PR"做**负向验证**；巡检核对规则覆盖 |
| **门禁太紧**（全员卡住） | 所有人都合不了，但没人知道为什么 | `recheck_flipped` 指标；巡检"open 且 required check 缺失"的 PR |
| **门禁不存在**（配置被删） | ruleset 还在要求一个没人产出的 check | 巡检：required context 列表 vs 实际产出者列表 |
| **结果看不见**（部署了但 GitHub 上没记录） | 部署失败了但没人知道 | `checks_written` vs `evaluations` 差值；commit status / deployment 巡检 |

> ★ **每一种都不能靠"用户投诉"发现**。
> 这四条巡检必须做成定时任务 + 告警，而不是"有空就查一下"。

---

## 9. 已知边界（明确不做 / 做不了）

| # | 边界 | 说明 |
|---|---|---|
| **B1** | **Argo CD 只管 Kubernetes API 能创建的资源** | VPC、Subnet、Cloud SQL 实例、GCS Bucket 这类"集群里不存在的资源"，Argo CD 无法 apply → 必须走 IaC（Terraform Cloud / Atlantis / Config Connector），**不要硬塞给 Argo CD** |
| **B2** | **真正的"跑真实测试"的能力没有 Actions 就没有** | Ruleset 表达不了"跑单测/集成测试"。要么接外部 CI，要么接受这个能力缺失 |
| **B3** | **`required_workflows` 没有等价物** | 它本质就是 Actions。替代："组织级强制" → 组织级 Ruleset + `required_status_checks` |
| **B4** | **merge queue 的 `merge_group` 事件** | App 能否订阅、check 能否报到该 ref **需实测** |
| **B5** | **一个 GitHub App 只有一个 Webhook URL** | 官方保证。需要多端点 → 选一个 + 另一条链路兜底 |
| **B6** | **commit status API 对同一 SHA + context 最多 1000 次尝试** | 超过返回 422，通知引擎会忽略。→ **不要把 context 设成随时间变化的值** |
| **B7** | **webhook payload 上限 25 MB** | 超过**直接不投递**（不是截断） |
| **B8** | **`sender` 可能是 `ghost` 用户** | `check_run` / `check_suite` 这类事件没有 API actor。**不要假设 sender 一定是人** |
| **B9** | **开了 Argo CD 自动同步就不能回滚** | 官方明确。要回滚能力 → 关自动同步（走组合 B/E/F） |
| **B10** | **非受管分支不产生 check** | 这是有意的（避免污染 PR 列表 + 消耗配额），但意味着**分支拓扑必须和 ruleset 对齐**（C3 契约） |
| **B11** | **★ Ruleset 需要 GHES 3.13+** | 更早的 GHES 版本没有 ruleset API → 整个门禁方案要退回 classic branch protection |
| **B12** | **★ Cloud Build 是浅克隆** | 只 checkout 触发构建的那个 commit → `git diff origin/main...HEAD` 必须能退化成全量，否则"静默跳过所有检查" |
| **B13** | **`[skip ci]` 的 PR 不会有 report** | 构建根本没起 → 那次 PR 永远等不到 check → **必须配兜底**（同 P0-3） |
| **B14** | **GitHub 上"跑真实测试"的能力确实没了** | 除非另建 runner 或外部 CI 平台；这是禁用 Actions 的**直接代价**，要向业务方说清楚 |
| **B15** | **`autoMerge` 官方默认 `true`** | Notifications 部署历史版本时会把分支指针推走 → 必须显式 `autoMerge: false` |
| **B16** | **commit status 同一 SHA+context 上限 1000 次** | 超限返回 422 且被静默忽略 → context 必须是稳定值，不能带时间戳 |

---

## 10. 扩展位：现在不做，但架构要留口子

### 10.1 ★ CWE 自动修复（用户明确提到的扩展）

**架构上已经留好的三个位置**

| 位置 | 怎么接 | 备注 |
|---|---|---|
| **① 校验层加"可修复"判定** | CI Test 在 check run 的 output 里标记"哪条失败 + 建议怎么改" | ★ **不要让校验器直接改代码**——它只出结论 |
| **② 薄层触发器加"修复 PR"动作** | 拿到可修复结论 → 用 App token 开一个修复 PR → 关联原 PR | ★ **开 PR 用的是 bot 身份**，需要有 `contents: write` + `pull_requests: write`，**要单独一个 App**（或严格最小权限） |
| **③ 门禁层区分"原 PR"和"修复 PR"** | 修复 PR 走快速通道（只跑被修复的那条校验） | 避免"修复 → 全量重跑 → 还是红"的死循环 |

> ★ **最重要的一条设计纪律**：
> **校验器只判、不改。修复是一个独立的动作，由独立的身份执行。**
> 把"判定"和"改代码"混在一起，会让审计日志没法区分
> "系统判定它有问题"和"系统自己改了"。

### 10.2 其他扩展位

| 方向 | 位置 | 说明 |
|---|---|---|
| **多集群 / 多云** | ApplicationSet `cluster` generator + 声明式 cluster secret | 新增集群只改 Git |
| **GCP Project 纳管** | ★ **Config Connector（CGP）** | 详见下方 §10.3 |
| **Argo Events** | 事件驱动的通用编排 | 需要"GitHub 事件 → 任意动作"时，比 Workflows 更轻 |
| **Argo Workflows** | 复杂多步编排 | ★ **本场景不需要**——规则是代码，不是 DAG。评估结论见 `ucp/argocd-topics/10-argo-workflows-evaluation.md` |
| **Workflow as Code（企业侧）** | 内网 CI 平台 | 如果最终连 GitHub 都自建（GHES + Prow 路线），执行体可换，但**门禁抽象不变**（还是"写 check + 被 required"） |

### 10.3 GCP Project 纳管：Config Connector（CGP）

**治理边界（铁律）**：**Argo CD 管"配置"，人管"边界"**——
越靠近"资源的存在/消失"，越不要交给自动化。

| 纳管 | 不纳管 |
|---|---|
| Project 标签 / 预算 / API 启用 | ★ Project 创建/删除（删 project 连带删其下所有资源） |
| IAM 绑定 / SA / Workload Identity | Folder 结构、Org Policy |
| 集群注册（★ **只加不删**） | GKE 集群创建/删除 |
| 集群里的应用与配置（★ 主战场） | — |

**身份**：GSA ──Workload Identity──▶ KSA（config-connector）→ 调 GCP API。
★ **GSA 只给要纳管的那几个 Project 的权限，不要给 org 级角色**。

**五条护栏**
| # | 护栏 |
|---|---|
| G1 | 不在 Argo CD 里声明 Project / Folder 删除 |
| G2 | Gatekeeper 准入拦截（match `apiGroups: ["resourcemanager.cnrm.cloud.google.com"]` + `kinds: ["Project","Folder"]`，`denied.conditions` 判 `request.operation != DELETE`） |
| G3 | 环境隔离（平台 Dev 的 Argo CD 只管非生产 Project） |
| G4 | 两段式删除（先打 `deletion-intent: true`，人工审批后才真删） |
| G5 | 全部变更走 PR → CR Check → 批准 |

> ★ **另一个减压开关**：`argocd.argoproj.io/skip-reconcile=true` 注解
> = 让 Argo CD **停止对该集群所有应用做同步**（集群仍可见）。
> 集群下线 / 维护 / 网络割接时**先掐流量**。

---

## 11. 落地顺序（不可颠倒）

| 里程碑 | 目标 | 完成判据 |
|---|---|---|
| **M0 能力实测** | 知道环境到底支持什么 | F1–F6 全绿；一张"可用/不可用"表贴进 PR |
| **M1 门禁闭环** | PR 合不合规，机器说了算 | ★ **不合规 PR 合不了**（联调验证，含负向用例） |
| **M2 状态回写** | 部署结果看得见 | commit 上能看到 success/failure |
| **M3 开关落地** | 默认自动 + 受控手动 | 窗口外同步被拒 |
| **M4 驱动落地** | prod 由 driver 驱动 | driver 停掉不影响 dev；prod 停止且不误同步 |
| **M5 纳管扩展** | 集群 / project 统一管 | 新增集群只改 Git |
| **M6 收口** | 可运维 | 一次完整演练（回滚 + 恢复） |

**参考量级**（源文档的 S0–S7 拆解，仅供排期参考）：
> **最小可用 ≈ S0 + S1 + S2 + S4 ≈ 2.5 人日**（**不含**兜底 S5）。
> 架构 B（薄层触发器）= 2–3 人日，**不建议一上来就做**。
>
> ★ 这只是 **CI 侧**的量级；CR Check 侧的完整实现另见
> `git-apps/13-cr-check-go-design.md` §14（M0–M5 ≈ 17–25 人日）。

> ⚠️ **顺序不能颠倒**：
> M2 依赖 M1（否则窗口拦住了但没人知道为什么），
> M3 依赖 M2，M4 依赖 M3（driver 必须知道窗口规则），M5 可与 M4 并行。

---

## 12. 灰度与熔断纪律

### 12.1 灰度五步

```
1. 单仓库 + 单 trigger + 不设 required（只报不拦）
2. 三条 check 都出现 → 名字确认并固化到配置文件
3. 写进 required（先仓库级 classic protection，strict=true）
4. 观察 1–2 周（拦了多少 PR、误报率）
5. 再考虑升到组织级 ruleset
```

> ⚠️ **组织级 ruleset 配错 = 全组织一起卡，只有 org owner 能改。**

### 12.2 熔断纪律

| 项 | 规则 |
|---|---|
| 谁能熔断 | 指定角色（不是"谁先发现谁改"） |
| 怎么熔断 | 从 required 移除 / ruleset 改 `disabled` |
| 熔断多久 | 有时限，到期自动失效（防止"临时降级"变成永久） |
| 谁知道 | 熔断必须告警到团队频道 + 记录 |
| ★ 绝不做 | **自动放行**（App 挂了自动 pass = 门禁有后门） |

---

## 13. 最后一张检查表（上线前逐条打勾）

**配置一致性**
- [ ] `policy.yaml` 的 `checkName` == ruleset 的 `context`（逐字符，含斜杠）
- [ ] ruleset 的 `integration_id` == CR Check App ID
- [ ] `managedBranches` ⊆ `ruleset.conditions.ref_name.include`
- [ ] CR Check App **不在**任何 `bypass_actors` 里
- [ ] 静态校验脚本已接入 CI 并通过

**可靠性**
- [ ] 定时重扫已启用，间隔 ≤ 5 分钟
- [ ] "没跑起来"的兜底已生效（巡检 or 补写失败 check）
- [ ] `checks_written` vs `evaluations` 差值告警已配
- [ ] 熔断开关已写进 Runbook，并演练过一次
- [ ] 巡检脚本覆盖 §02 附录 C 的全部 7 项

**安全**
- [ ] webhook 只暴露一个路径，验签用常量时间比较
- [ ] PR build 不挂生产 secrets；部署 SA 只给 main
- [ ] PR build config 里没有特权逻辑
- [ ] 凭据走 Secret Manager / External Secrets，不落 Git
- [ ] `/metrics` `/readyz` 不在公网 host 上

**端到端验证**
- [ ] 正向：合规 PR 能合
- [ ] ★ 负向：不合规 PR **合不了**（且失败原因可读）
- [ ] ★ 负向：check 名字故意写错 → 确认能发现
- [ ] ★ 负向：CI 停掉 → 确认 N 分钟内告警或补写失败 check
- [ ] fork PR 行为已实测
- [ ] 部署结果能在 GitHub 上看到（commit status / deployment）

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/01-core-concepts]] · [[Release/architecture/02-flow-detail]] ·
  [[Release/architecture/04-explaining-to-novices]] · [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/argocd-topics/gh-enterprise/18-framework-github-first-gitops]] ·
  [[ucp/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix]] ·
  [[ucp/argocd-topics/git-apps/Develop-git-apps]] ·
  [[ucp/argocd-topics/git-apps/16-ruleset-install-runbook]] ·
  [[ucp/argocd-topics/10-argo-workflows-evaluation]]
- 仓库导航：[[ucp/ucp-mindmap]] · [[gcp-mindmap]]
