# 01 —— 需求拆解与硬约束

## 1. 把需求拆成 4 个可独立回答的问题

"用 Helm 渲染资源"在原始场景里是一个打包了多重语义的动作。把它拆开，才能判断哪些部分必须搬到哪：

| # | 问题 | 回答它的是什么 | 本方案的答案 |
|---|---|---|:---|
| **Q1** | **谁触发**渲染？ | 触发源（人 / Git 事件 / 准入请求 / 定时） | 见 §2 的 4 类触发源 |
| **Q2** | **在哪里执行**渲染？ | 执行位置（集群内 / 受管云服务 / 客户端） | 见 §3 的 3 个执行域 |
| **Q3** | **渲染结果给谁、怎么给？** | 产物投递（HTTP 响应 / 对象存储 / 集群 / 版本库） | 见 §4 的 4 种投递方式 |
| **Q4** | **渲染需要什么权限？** | 权限边界（chart 读 / 集群读 / 集群写） | 见 §5 |

**关键判断**：只有 **Q2** 变了。原 pipeline 方案里 Q2 = "客户端本地 / 构建机"，
新约束把它挪到"集群内"或"GCP 受管服务"。Q1、Q3、Q4 都可以保持原样——
这正是"只有实现方式需要重新设计"的原因。

---

## 2. 四类触发源

| 触发源 | 语义 | 天然匹配的路径 |
|:---|:---|:---|
| **Git 事件** | 仓库 push / PR / tag 变化 | C（Cloud Build Webhook）、D（GitOps 控制器） |
| **HTTP 调用** | 外部系统（审批流、发布平台、配置中心）按需索取一份渲染结果 | B（渲染服务 API） |
| **定时** | 周期性重算（配合集群状态漂移校正、周期性全量产物） | A（CronJob）、C（Cloud Scheduler → Pub/Sub → Cloud Build） |
| **准入** | Kubernetes 对象被创建/更新时，由 API Server 回调触发 | E（Admission Webhook） |

> **注意 Q1 与 Q3 的耦合**：Git 事件驱动 ⇒ 结果多半要落到集群或版本库（D / F）；
> HTTP 调用驱动 ⇒ 结果多半直接回给调用方（B）。
> "Git 触发"和"HTTP 回传"很少同时成立，除非是"事件触发 + 异步拉取"（F 的变体）。

---

## 3. 三个执行域

| 执行域 | 代表路径 | 特征 | 主要风险 |
|:---|:---|:---|---|
| **集群内**（GKE） | A、B(in-cluster)、D、E | 低延迟、可读集群状态（`lookup`）、内网可达；受集群权限与 Autopilot 策略约束 | 渲染器自身成为需要运维的工作负载 |
| **受管云服务**（Cloud Build / Cloud Run / GCS） | C、B(Cloud Run) | 免运维、审计链路完整、企业合规常认可；出网成本 + 集群可达性需解决 | 与集群状态脱节（`lookup` 拿不到真实值） |
| **客户端本地** | （旧做法，已被禁） | 无集群读权限 | 不满足新约束 |

**关于"集群内执行"的可行性确认**：GKE 上跑一次性渲染任务（Job）或常驻服务（Deployment）
都是标准工作负载，不涉及特权容器；**Autopilot 允许 Job / CronJob / Deployment**，
只是禁止特权容器、`hostNetwork` / `hostPath` 等宿主级能力（需要走 WorkloadAllowlist）。
因此本组所有"集群内"路径在 Autopilot 上都成立，前提是**渲染器不申请特权**。

---

## 4. 四种产物投递方式

| 投递方式 | 消费者 | 典型路径 | 备注 |
|:---|:---|:---|:---|
| **HTTP 响应体** | 发起调用的系统 | B | 最灵活；但大 manifest 需考虑响应体上限与分页 |
| **对象存储**（GCS / Artifact Registry） | 人 / 后续步骤 / 审计 | A、C、F | Cloud Build 天然产出 GCS 制品；可设生命周期策略 |
| **直接落到集群**（控制器 apply） | 集群本身 | D | 唯一的"渲染即收敛"闭环；GitOps 的定义 |
| **版本库**（commit 回 Git） | 人 / 后续评审 | F | 审计友好；需要处理并发提交与冲突 |

---

## 5. 权限边界（最容易被忽略的一环）

渲染动作的权限需求按"读/写"分层：

| 能力 | 是否必需 | 说明 |
|---|:---|:---|
| 读 chart 仓库（OCI / HTTP） | 必需 | 私有仓库需 registry 凭据（Artifact Registry 用 SA token 即可） |
| 读集群（`lookup`、`--dry-run=server`、capabilities） | 可选 | **不需要时不要给**——给了就等于给了集群信息泄露面 |
| 写集群（apply / install） | **应避免出现在渲染器里** | 写权限应归 GitOps 控制器或单独的发布动作 |
| 写 Git 仓库（回写产物） | 仅路径 F | 用 deploy key / GitHub App 最小权限，且限定分支 |

> **设计原则**：渲染器只读。渲染 ≠ 部署。把 apply 放进渲染器，等于把"谁能改集群"
> 这条审计线又模糊掉了——而这恰恰是新约束想解决的问题。

---

## 6. 各路径必须满足的硬约束清单

无论选哪条，下面这些是**不可省略**的：

- [ ] **chart 版本可固定**：OCI 用 tag + digest，HTTP 仓库用版本号；不允许 `latest`。
- [ ] **渲染可复现**：同样的 (chart 版本, values, values 结构) 必须产出字节级相同的 YAML
      （Helm 4 支持 `SOURCE_DATE_EPOCH`，见 [10-references](10-references.md)）。
- [ ] **渲染器版本可追溯**：产物元数据里记录渲染器镜像 tag / Helm 版本 / Git commit。
- [ ] **失败可观测**：渲染失败要有结构化错误（哪张 chart、哪个 values 键），不能只有一行 stderr。
- [ ] **凭据不入产物**：values 中的密钥用引用占位，不落到 YAML / GCS / Git。
- [ ] **产物有生命周期**：GCS 对象设 TTL；ConfigMap 有 owner 与清理策略。

---

## 7. 明确不在本组文档范围内

| 项 | 原因 |
|:---|:---|
| SLIM chart 本身的资源解剖 | 已在 [helm-sidecar/docs/05-slim-chart-anatomy.md](../helm-sidecar/docs/05-slim-chart-anatomy.md) |
| sidecar 注入的具体做法 | 已在 [helm-sidecar/docs/03-sidecar-injection.md](../helm-sidecar/docs/03-sidecar-injection.md) |
| 部署 SLIM 资源的 values 选型 | 属于业务决策，随环境变化，本组只讨论"怎么渲染" |
| 具体企业合规条款的判定 | 需以贵司安全基线为准；本组给出的是技术侧常见可行域 |
