# 01 · 背景、范围与边界

> 目的：把"为什么要迁移"和"迁到什么程度为止"讲清楚，避免后续方案在错误的目标上做优化。

---

## 1. 现状

- GKE 集群中的敏感配置（数据库口令、第三方 API Key、JWT 签名密钥、证书私钥、License Key 等）目前以**原生 Kubernetes Secret** 形式存放。
- 注入方式以两类为主：
  - `env` / `envFrom`（启动时注入环境变量）
  - `volumes.secret` / `projected`（以文件挂载进容器）
- 部分应用通过 **initContainer** 或 **启动脚本** 读取 Secret 后写入自己的配置文件。

## 2. 为什么被判定为 violation

在"高安全性平台"基线下，原生 K8s Secret 的问题不是"存了密钥"，而是：

| 维度 | 问题 | 说明 |
|------|------|------|
| 存储位置 | 密钥落在 etcd（control plane） | 不在 Google 自己的 HSM 边界内，无 CMEK / 无区域化 / 无备份恢复语义 |
| 静态加密 | 依赖 etcd 静态加密与 KMS | 与 Secret Manager 的信封加密模型不一致 |
| 访问审计 | 只有 API server audit log | **没有"谁读取了哪个密钥的值"的 Data Access 日志**，无法满足密钥级审计 |
| 生命周期 | 无版本、无轮换、无延迟销毁 | 改一次密钥 = 重建 Secret + 重启所有消费者 |
| 权限粒度 | RBAC 粒度到 namespace | 拿到 namespace 编辑权 = 拿到全部密钥 |
| 消费端 | env 会出现在 `/proc`、崩溃 dump、debug 端点、依赖日志 | 泄露面大 |

> 结论：violation 的本质是 **"密钥物料与访问控制的管理面缺失"**，不是"某个 YAML 写法不合规"。
> 这决定了迁移必须落在 **Secret Manager（带 IAM / 审计 / 轮换 / CMEK）** 上，而不是"把 K8s Secret 换个名字"。

## 3. 目标（Exit Criteria）

迁移完成需同时满足：

1. **零 K8s Secret 物料**：目标集群中不再存在承载敏感值的原生 `Secret` 对象（构建期临时对象、`kubernetes.io/tls` 证书类需单独评估）。
2. **零明文传播**：敏感值不再经由 env / 命令行参数 / 仓库 / CI 明文变量传递。
3. **密钥级访问审计**：每次读取密钥值都能在 Cloud Audit Logs 中定位到"哪个 KSA / 哪个 Pod / 哪个 secret version"。
4. **可轮换**：密钥轮换后能在约定 SLA 内生效，且不需要全量重启业务 Pod。
5. **可防回流**：用准入策略（OPA Gatekeeper / GKE Policy Controller / 组织策略）阻断新增 K8s Secret。

## 4. 非目标（Out of Scope）

- 不改造应用业务逻辑（除非是"必须用 env"这一种硬约束）。
- 不替换现有的 Secret Manager 自助平台（SMS 2.0 onboarding 流程，见 [sa-secret-manage.md](../sa-secret-manage.md)）；本方案假设 GSM 已存在并按现有规范管理。
- 不做跨云 / 跨集群的密钥集中化（多集群统一见 [03-assessment-checklist.md](03-assessment-checklist.md) §8）。
- 不涉及非 GKE 工作负载（Cloud Run / GCE）——但 GSM 侧规范统一。

## 5. 硬性约束（Constraint）

| # | 约束 | 影响 |
|---|------|------|
| C1 | Secret Manager add-on 需要 GKE ≥ `1.27.14-gke.1042001`；自动轮换需要 ≥ `1.32.2-gke.1059000` | 老集群需先升级 |
| C2 | Secret Sync 需要 GKE ≥ `1.33` | 过渡方案受限于版本 |
| C3 | Workload Identity Federation for GKE 必须开启 | Standard 集群要确认 `workloadIdentityConfig.workloadPool` 非空 |
| C4 | CSI driver 名称是 `secrets-store-gke.csi.k8s.io`，provider 是 `gke`（**不是**开源的 `secrets-store.csi.k8s.io` / `gcp`） | 存量开源 CSI Driver 需改字段 |
| C5 | add-on **不支持** Windows 节点 | Windows 节点池上的应用走别的路 |
| C6 | Secret payload ≤ **64 KiB**；项目级 access 配额 **90,000 次/分钟** | 大文件、批量 Pod 拉取需评估 |
| C7 | Standard 集群 Pod 需 `nodeSelector: iam.gke.io/gke-metadata-server-enabled: "true"`；Autopilot **不能**加（会拒绝） | 模板需分集群类型 |
| C8 | 私有集群 / 严格出网管控下，节点需要能访问 `secretmanager.googleapis.com`（GKE 1.35.5+ 支持 HTTP/HTTPS 代理） | 网络改造 |

## 6. 术语

| 术语 | 含义 |
|------|------|
| GSM | Google Secret Manager |
| KSA | Kubernetes ServiceAccount（Pod 的身份） |
| GSA | Google Service Account（GCP 的身份） |
| WI Federation | Workload Identity Federation for GKE（KSA ↔ GCP 身份直连，不再需要 GSA key） |
| principal URI | `principal://iam.googleapis.com/projects/PN/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NS/sa/KSA` |
| SPC | `SecretProviderClass`（CSI 自定义资源，声明"拉哪些密钥、落成什么文件"） |
| CSI | Container Storage Interface；此处指 `secrets-store-gke.csi.k8s.io` |
| SecretSync | `secret-sync.gke.io/v1` CRD，把 GSM 同步成原生 K8s Secret |
| RT GSA | Runtime Google Service Account，仓库既有命名规范里的运行时身份 |

## 7. 需要在开工前回答的 5 个问题

1. violation 的**判定口径**是什么？是"存在 K8s Secret 对象"，还是"密钥值可被非授权身份读取"？→ 决定 SecretSync 能否作为最终解法。
2. 是否所有 GKE 集群都要迁移？多集群/多环境（dev/staging/prod）是否统一到同一 GSM 项目？
3. 存量应用里有多少比例是 **env 注入**？（这些是改造成本最高的一批）
4. 是否有密钥需要 **跨集群共享**、或需要 **跨项目**读取？
5. 是否已有统一的 GitOps（Argo CD / Helm）承载 K8s 清单？迁移改动走哪条流水线？
