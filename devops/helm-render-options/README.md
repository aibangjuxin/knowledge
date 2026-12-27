# Helm 渲染的其他实现方式 —— 方案探索（GKE / API 形态）

> **一句话结论**：把「渲染 Helm 资源」从 pipeline 里搬到集群内或 API 侧，**有 6 条可行路径**，
> 它们不是互斥的替代关系，而是**在「谁触发 / 谁执行 / 产物去哪」三个轴上的不同取值**。
> 最稳的组合是：
> **声明式持续渲染用 GitOps 控制器（Flux / Argo CD / Config Sync）**，
> **按需即时渲染用常驻渲染服务 API（Helm SDK）**，
> **跨系统事件驱动用 Cloud Build Webhook 触发**。
> **sidecar 不适合做渲染载体**（见 [helm-sidecar 结论](../helm-sidecar/README.md)）。

---

## 背景重述（本组文档要解决的问题）

| 维度 | 已知事实 |
|:---|:---|
| 核心目的 | 不变——**用 Helm 渲染出目标组件（SLIM）的资源清单** |
| 旧做法 | 渲染发生在 **pipeline 流程内**（CI 跑 `helm template`） |
| 新约束 | **pipeline 内直接渲染不被允许**（合规 / 职责分离 / 工具链管控） |
| 目标形态 | 渲染能力落在 **GKE 集群内**，或以 **API 服务** 的形式对外提供 |
| 探索方向 | 是否可以走 **Git repo + CI 触发 Webhook → Cloud Build → 渲染** 这条路 |

> 换句话说：**渲染这个动作本身没变，变的只是"谁来执行它"。**
> 因此选型的真正问题不是"Helm 怎么渲染"，而是
> **「触发源 → 执行位置 → 产物投递 → 权限边界」这条链路的哪一段需要落在哪里」**。

---

## 六条路径速览

| # | 路径 | 触发源 | 渲染执行位置 | 产物去向 | 推荐度 |
|---|---|---|---|---|---|
| **A** | [GKE Job / CronJob 渲染器](docs/03-in-cluster-render-job.md) | Kubernetes API（手动 `kubectl create job`） | GKE 内一次性 Pod | GCS / ConfigMap / 日志 | ⭐⭐⭐⭐ |
| **B** | [常驻渲染服务 API（Helm SDK）](docs/04-render-service-api.md) | 任意 HTTP 客户端 | GKE 内常驻 Deployment **或** Cloud Run | HTTP 响应体 | ⭐⭐⭐⭐⭐ |
| **C** | [Cloud Build + Webhook 触发](docs/05-cloudbuild-webhook.md) | Git push / 任意系统 webhook | Cloud Build（受管构建服务） | GCS / Artifact Registry / 集群 | ⭐⭐⭐⭐ |
| **D** | [集群内 GitOps 持续渲染](docs/06-gitops-render-controllers.md) | Git repo 变更（控制器自己 watch） | Flux / Argo CD / Config Sync | **直接落到集群** | ⭐⭐⭐⭐⭐ |
| **E** | [准入期渲染（Admission Webhook）](docs/07-admission-time-render.md) | API Server 准入请求 | Kyverno / OPA / 自建 webhook | 注入或拒绝准入对象 | ⭐⭐ |
| **F** | [渲染产物回写 Git（渲染器做"提交者"）](docs/08-render-artifact-commit-back.md) | Git push | 任意（A/B/C 均可） | 渲染结果 commit 回 repo | ⭐⭐⭐ |

---

## 三轴决策图

```
                    谁执行渲染？
                          │
      ┌───────────────────┼───────────────────┐
      │                   │                   │
  集群内               受管云服务           客户端本地
 (A/B/D/E)              (C)                (旧做法，已被禁)
      │                   │
      │                   └──── 产物需要"被谁消费"？
      │                            │
      │              ┌─────────────┼─────────────┐
      │              │             │             │
      │        人/流水线读       控制器直接写    消费者按需拉
      │          (F/GCS)         (D)          (B)
```

**关键判据（按优先级问自己）**：

1. **渲染结果要不要直接变成集群里的对象？**
   要 → 优先 **D**（GitOps 控制器），它本身就是"渲染 + apply"的闭环。
2. **是不是要按需、即时、带参数渲染？**
   是 → 优先 **B**（渲染服务 API），这是"API 形态"的标准解。
3. **是不是由外部系统（Git、审批流、工单）驱动？**
   是 → **C**（Cloud Build Webhook）最省事，且渲染发生在 GCP 受管服务里，审计链路完整。
4. **是不是只想要一份 YAML 供人查看/归档？**
   → **A**（GKE Job）或 **F**（回写 Git）即可，别上常驻服务。

---

## 推荐组合（按落地顺序）

```
阶段 1  ──►  D：装 Flux / Argo CD（或 Config Sync），
              让 SLIM chart 的渲染变成"声明式持续渲染"。
              这一步就解决了"pipeline 不再渲染"的合规问题。

阶段 2  ──►  B：起一个常驻渲染服务（Helm SDK），
              对外提供 POST /render。
              用于"参数化渲染"（不同环境不同 values、不落库只出 YAML）。

阶段 3  ──►  C：接 Cloud Build Webhook 触发，
              把"仓库变更 → 渲染 → 产物归档 → 通知"这条链路收进 GCP 受管服务。

阶段 4  ──►  A / F：按需的补充手段。
              A 适合"临时跑一次看看渲染结果"；F 适合"渲染结果需要进版本库审计"。
```

---

## 全局注意事项（所有路径共通）

| 事项 | 结论 |
|:---|:---|
| **Helm 版本** | 当前主线 **Helm 4.3.1**；**Helm 3 已于 2026-09-09 停止 bug 修复，安全补丁只到 2027-02-10**。新链路直接用 Helm 4。 |
| **Go SDK 模块路径** | Helm 4 走 `helm.sh/helm/v4/...`（v3 是 `helm.sh/helm/v3/...`），写渲染服务时不要照抄旧代码的 import。 |
| **渲染 ≠ 部署** | 所有方案默认只做**渲染**（`helm template` 语义）。要 apply 必须是另一个显式动作，否则就回到了"谁在改集群"的老问题。 |
| **只读权限边界** | 渲染服务原则上只需要 chart 仓库的**读**权限 + 集群的**读**权限（`lookup` / `--dry-run=server` 需要）。写权限应当交给 GitOps 控制器。 |
| **可复现性** | 渲染结果必须能复现：固定 chart 版本（OCI tag/digest）、固定 values 摘要、记录渲染器版本，产物里带上这三者。 |
| **幂等与并发** | 渲染是纯函数，天然幂等；但"渲染 + 回写/apply"不是，回写要带 commit 冲突检测，apply 要有 owner 校验。 |
| **Secret 处理** | values 里的凭据**不要**进 Git、不要进渲染产物。用 Secret Manager / KSA 引用，渲染时以占位符或引用形式注入。 |

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [01-requirements-and-constraints.md](docs/01-requirements-and-constraints.md) | 把需求拆成 4 个可独立回答的问题；每条路径的硬约束 | 先对齐需求 |
| [02-option-matrix.md](docs/02-option-matrix.md) | 6 条路径 × 14 个维度的完整对比矩阵 + 打分表 | 做技术选型 |
| [03-in-cluster-render-job.md](docs/03-in-cluster-render-job.md) | 路径 A：GKE Job/CronJob 渲染器（YAML、权限、产物回收） | 要"最简单能跑" |
| [04-render-service-api.md](docs/04-render-service-api.md) | 路径 B：Helm SDK 常驻渲染服务（Go 骨架、HTTP 契约、两种部署形态） | 要"API 形态" |
| [05-cloudbuild-webhook.md](docs/05-cloudbuild-webhook.md) | 路径 C：Git push → Webhook → Cloud Build → 渲染（完整命令与配置） | 你提的方案，本组重点 |
| [06-gitops-render-controllers.md](docs/06-gitops-render-controllers.md) | 路径 D：Flux / Argo CD / Config Sync 的渲染语义与差异 | 要"持续收敛" |
| [07-admission-time-render.md](docs/07-admission-time-render.md) | 路径 E：准入期渲染（Helm SDK 做 webhook） | 高级玩法 |
| [08-render-artifact-commit-back.md](docs/08-render-artifact-commit-back.md) | 路径 F：渲染产物回写 Git 的"提交者模式" | 要审计链路 |
| [09-rollout-and-acceptance.md](docs/09-rollout-and-acceptance.md) | 分阶段落地顺序、每阶段的验收清单与回滚 | 排期落地 |
| [10-references.md](docs/10-references.md) | 官方文档与源码链接 | 查原文 |

---

## 关联笔记

- [devops/helm-sidecar](../helm-sidecar/README.md) —— 前置探索：为什么 sidecar 形态适合做**运行时数据面**，不适合做**渲染器**
- [devops/kubeops](../kubeops/README.md) —— Operator 驱动 vs GitOps 驱动的交付范式对比
- [gcp/compute/gke/docs](../../gcp/compute/gke/docs/) —— GKE 侧具体操作（Workload Identity、命名空间排查）
