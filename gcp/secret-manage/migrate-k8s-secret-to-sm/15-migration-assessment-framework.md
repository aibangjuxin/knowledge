# K8S Secret → GCP Secret Manager 迁移评估框架（需求侧）

> **编写日期**：2026-12-20
> **文档性质**：需求评估框架（迁移开工前的「思考点清单」），是本目录 [01-context-and-scope.md](01-context-and-scope.md) / [03-assessment-checklist.md](03-assessment-checklist.md) 的**上游输入**
> **来源**：GitHub Issue《K8S Secret 迁移至 GCP Secret Manager 评估框架》（含后续评论中的 Requirements 梳理），已合并整理入库
> **关联文档（本目录已有沉淀）**：
> - [README.md](./README.md) —— 方案总入口：索引、脚本、版本约束、三个大坑
> - [03-assessment-checklist.md](./03-assessment-checklist.md) —— 需要评估和盘点的 14 类事项 + 判定标准
> - [02-architecture-options.md](./02-architecture-options.md) —— 4 种目标架构对比与选型结论
> - [04-implementation-plan.md](./04-implementation-plan.md) —— Wave 0~5 分阶段实施计划与门禁
> - [13-cve-and-bulletin-mapping.md](./13-cve-and-bulletin-mapping.md) —— CVE 轴与 Violation 轴的双轴映射
> - [adr/](./adr/README.md) —— 正式 ADR（架构决策记录）

---

## 0. TL;DR

这份文档回答的是**「迁移前要评估什么」**，不是「怎么迁」。
真正的命令、脚本、门禁在同目录的 04/05 号文档与 `scripts/` 下；本篇只保留**评估维度的思考点清单**。

一句话结论：

> **迁移的难点不在 Secret Manager 本身，而在于「盘点 + 身份模型 + 应用改造」三件事的规模。**
> 密钥物料搬进 GSM 是十分钟的事；把上千个 workload 的注入方式、IAM 绑定、轮换语义全部对齐，才是工作量所在。

---

## 1. 核心需求

> 在 GCP/GKE 环境中，将当前以 K8S Secret 形式存储的所有敏感信息迁移至 GCP Secret Manager，消除安全隐患，并制定完整的迁移计划。

**背景**：当前 GKE 工作负载使用原生 K8S Secret 管理敏感信息，存在安全隐患和合规违规（Violation）。
**目标**：将所有 K8S Secret 迁移至 GCP Secret Manager，需制定迁移计划。
**核心诉求**：评估迁移工作范围，明确需要考虑的关键维度和决策点。

---

## 2. 评估维度与思考点

### 2.1 现状盘点（Discovery）

| 思考点 | 说明 |
|--------|------|
| 有多少个 Secret？ | 列出所有 K8S Secret 的名称、所在 namespace、关联的 workload |
| Secret 类型分类 | TLS 证书、DB 密码、API Key、连接字符串、镜像拉取凭证等 |
| 谁在使用？ | 哪些 Deployment/DaemonSet/CronJob/StatefulSet 引用了这些 Secret |
| 引用方式 | env、envFrom、volume mount、init container、sidecar |
| 是否有自动化注入？ | 是否使用了 External Secrets Operator、Vault、Sealed Secrets 等中间层 |
| 敏感程度分级 | 哪些是高敏感（如生产 DB 密码），哪些是低敏感 |

> 盘点动作可以直接用 [scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh) + [scripts/09-violation-triage.sh](scripts/09-violation-triage.sh) 跑出来；
> 落盘后的分类处置矩阵见 [10-discovery-and-triage.md](10-discovery-and-triage.md)。

### 2.2 目标架构设计

| 思考点 | 说明 |
|--------|------|
| Secret Manager 结构规划 | 命名规范、版本策略、标签管理 |
| 访问模式选择 | 直接 SDK 调用 vs. 通过 Workload Identity 注入 vs. External Secrets Operator 同步 |
| 同步策略 | 是否需要 External Secrets Operator 将 Secret Manager 同步回 K8S Secret（过渡期兼容） |
| 多环境隔离 | dev/staging/prod 的 Secret 如何隔离（项目级 vs. 命名空间级） |

> 对应本目录 [02-architecture-options.md](02-architecture-options.md) 的 4 种架构对比；
> **注意结论**：优先 GKE Secret Manager add-on（CSI 挂载），`SecretSync` 只作为过渡桥梁——它仍会生成 K8S Secret，不能单独用于关闭 violation。

### 2.3 访问控制与 IAM

| 思考点 | 说明 |
|--------|------|
| **Workload Identity 绑定** | 每个 GKE 工作负载是否需要独立的 Service Account？是否按最小权限原则绑定？ |
| **Secret Manager IAM 角色** | `roles/secretmanager.secretAccessor` 只授予需要的 workload，避免全局 `secretManager.viewer` |
| **GKE 节点级权限** | 节点 Service Account 是否有权限访问 Secret Manager？是否可以通过 Workload Identity Federation 避免节点级暴露 |
| **人类访问 vs. 工作负载访问** | 开发/运维人员通过 `gcloud secrets access` 读取 vs. Pod 运行时自动获取，两者权限是否分离 |
| **审计日志** | 是否开启 Cloud Audit Logging 对 Secret Manager 的 `access` 事件追踪 |
| **VPC Service Controls** | 是否需要将 Secret Manager 加入 Perimeter，防止从 GKE 外部泄露 |

### 2.4 应用层改造

| 思考点 | 说明 |
|--------|------|
| **应用是否支持直接读取 Secret Manager？** | 是否有 SDK（Python/Java/Go/Node）集成，还是只读环境变量 |
| **改造成本评估** | 如果应用只从 env 读取，是否需要引入 sidecar/init container 做注入 |
| **配置与 Secret 分离** | 非敏感配置（ConfigMap）与敏感信息（Secret）是否已经清晰分离 |
| **代码中的硬编码** | 是否存在代码里硬编码的密码/token 需要一并清理 |
| **本地开发体验** | 开发者本地如何安全获取 Secret（本地 mock / 本地 |

> ⚠️ **原始 issue 在此处截断**（贴入 issue 时正文未写完），后续的「本地开发体验」展开、Secret 生命周期、
> 迁移期双写与回滚等内容未包含在源文档里——那部分已由 [04-implementation-plan.md](04-implementation-plan.md)
> 与 [09-smooth-migration-playbook.md](09-smooth-migration-playbook.md) 补齐，本文不再重复。

---

## 3. Requirements 梳理（issue 评论版）

> 以下为同一 issue 下评论中给出的「需求侧」版本，条目更紧凑，可直接当验收清单用。

### 3.1 现状盘点（Discovery）

- 识别所有 GKE 集群中使用的 K8S Secret（名称、命名空间、用途、关联工作负载）
- 梳理 Secret 类型：TLS 证书、数据库凭证、API Key、镜像拉取凭证、ConfigMap 混淆等
- 确认哪些 Secret 存在 Violation 策略命中（如 Binary Authorization、Policy Controller 规则）

### 3.2 目标架构设计

- Secret Manager 的 Secret ID 命名规范与层级结构（项目级 vs 文件夹级）
- Secret 版本策略（是否需要 rotation、最大版本数）
- IAM 权限模型：Workload Identity / SA 绑定，最小权限原则（`roles/secretmanager.secretAccessor`）

### 3.3 集成方式选型

- **注入方式：** 原生 `secretVolume` + CSI Driver（GCP Secretstore CSI） vs Sidecar vs 应用层 SDK 拉取
- **运行时获取：** 启动时一次性注入 vs 运行时动态刷新
- **CI/CD 集成：** Pipeline 中如何同步 Secret 到 Secret Manager

### 3.4 迁移执行计划

- 分批迁移策略（按命名空间 / 按业务线 / 按风险等级）
- 回滚方案（保留 K8S Secret 作为 fallback 的过渡期）
- 迁移顺序：先非生产 → 生产

> ⚠️ **原始 issue 评论在此处截断**，剩余条目未写入。

---

## 4. 与本目录其他文档的对应关系

| 评估维度（本篇） | 落地文档 | 落地形式 |
|------------------|----------|----------|
| 现状盘点（Discovery） | [10-discovery-and-triage.md](10-discovery-and-triage.md) | Secret 分类处置矩阵 + 敏感度分级 + Violation 命中定位 |
| 目标架构设计 | [02-architecture-options.md](02-architecture-options.md)、[adr/](adr/README.md) | 决策矩阵 + 6 条 ADR |
| 访问控制与 IAM | [06-security-compliance.md](06-security-compliance.md) | IAM 模型、审计、CMEK、VPC-SC、证据材料 |
| 应用层改造 / 集成选型 | [12-quick-start-two-paths.md](12-quick-start-two-paths.md) | 两条路径可复制命令 + 10 条错误写法对照 |
| 迁移执行计划 | [04-implementation-plan.md](04-implementation-plan.md)、[09-smooth-migration-playbook.md](09-smooth-migration-playbook.md) | Wave 0~5 + 影子迁移四阶段 |
| CVE / Violation 双轴 | [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) | 哪些能关闭、哪些必须靠升级 |

---

## 5. 引用规范提醒

- 本仓库为 **public** 仓库：迁移动作涉及真实 Secret 名、namespace、SA、Project 号时，
  示例一律用占位符（如 `example-project` / `example-appname`），不要把真实标识符写进清单与文档。
- 盘点产物（含真实 Secret 名）属于敏感中间件，**不要提交到本仓库**，只在受控环境里流转。
