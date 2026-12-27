
---

# 08 · 参考文档（全部已核对可访问）

## 1. 核心：Secret Manager + GKE 集成

| 主题 | 链接 |
|------|------|
| **Secret Manager add-on 使用指南（主文档）** | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component> |
| ↳ GKE 侧集成发布说明（含逐版本安全补丁） | <https://docs.cloud.google.com/secret-manager/docs/gke-release-notes> |
| ↳ 启用 add-on | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#install-managed-CSI-component> |
| ↳ 配置 Workload Identity 认证 | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#configure-workload-identity> |
| ↳ 定义要挂载的 secret（SPC） | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#identify_secrets> |
| ↳ 挂载到 Pod（volume） | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#create-volume> |
| ↳ 从开源 Secrets Store CSI Driver 迁移 | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#migrate> |
| ↳ 关闭 add-on | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#disable-managed-CSI-component> |
| **Secret Sync（同步为 K8s Secret）** | <https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets> |
| GKE 集成 Release Notes | <https://docs.cloud.google.com/secret-manager/docs/gke-release-notes> |

## 2. Secret Manager 能力

| 主题 | 链接 |
|------|------|
| 概览 | <https://docs.cloud.google.com/secret-manager/docs/overview> |
| IAM 访问控制与角色 | <https://docs.cloud.google.com/secret-manager/docs/access-control> |
| 最佳实践（含"不要用 env / 文件传递密钥"） | <https://docs.cloud.google.com/secret-manager/docs/best-practices> |
| 审计日志（Data Access / Admin Activity 对照） | <https://docs.cloud.google.com/secret-manager/docs/audit-logging> |
| 密钥轮换 | <https://docs.cloud.google.com/secret-manager/docs/secret-rotation> |
| 轮换建议 | <https://docs.cloud.google.com/secret-manager/docs/rotation-recommendations> |
| 新增密钥版本 | <https://docs.cloud.google.com/secret-manager/docs/add-secret-version> |
| 创建与管理 secret | <https://docs.cloud.google.com/secret-manager/docs/creating-and-accessing-secrets> |
| CMEK | <https://docs.cloud.google.com/secret-manager/docs/cmek> |
| 区域化 secret（Regional secrets） | <https://docs.cloud.google.com/secret-manager/regional-secrets/overview-rs> |
| 事件通知（Event Notification） | <https://docs.cloud.google.com/secret-manager/docs/event-notifications> |
| 备份与恢复 | <https://docs.cloud.google.com/secret-manager/docs/secret-backup-and-restore-overview> |
| 配额与限制 | <https://docs.cloud.google.com/secret-manager/quotas> |
| GSM vs K8s Secret 对比 | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-secrets-comparison> |
| 自定义约束（Custom Constraints） | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-custom-constraints> |

## 3. GKE / Workload Identity / 准入

| 主题 | 链接 |
|------|------|
| Workload Identity Federation for GKE | <https://docs.cloud.google.com/kubernetes-engine/docs/concepts/workload-identity> |
| 使用 Secret Manager add-on（GKE 侧说明） | <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component> |
| GKE Policy Controller（准入控制） | <https://docs.cloud.google.com/kubernetes-engine/docs/concepts/policy-controller> |
| GKE REST API（集群字段：`workloadIdentityConfig` / `secretManagerConfig` / `secretSyncConfig`） | <https://cloud.google.com/kubernetes-engine/docs/reference/rest/v1/projects.locations.clusters> |
| GKE 安全最佳实践（加固集群） | <https://docs.cloud.google.com/kubernetes-engine/docs/how-to/hardening-your-cluster> |
| 私有集群出网 / 代理 | <https://docs.cloud.google.com/kubernetes-engine/docs/concepts/private-clusters> |
| VPC Service Controls | <https://docs.cloud.google.com/vpc-service-controls/docs/overview> |
| **GKE 应用层加密 Secret**（etcd 内第二层防护） | <https://docs.cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets> |

## 3.1 CVE 与安全公告（本方案技术路径上的）

| 主题 | 链接 |
|------|------|
| Google Cloud 安全公告总表 | <https://docs.cloud.google.com/support/bulletins> |
| GKE 安全公告 | <https://docs.cloud.google.com/kubernetes-engine/security-bulletins> |
| Kubernetes 官方 CVE feed | <https://kubernetes.io/docs/reference/issues-security/official-cve-feed/> |
| Secret Manager GKE integration release notes（含逐版本安全补丁） | <https://docs.cloud.google.com/secret-manager/docs/gke-release-notes> |

## 4. 本仓库内相关笔记

| 主题 | 路径 |
|------|------|
| 本次需求的原始背景 | [../migrate-k8s-secret-to-gcp-secret-manged.md](../migrate-k8s-secret-to-gcp-secret-manged.md) |
| 轮换与 Pod 生效机制 | [../gcp-secret-manage-rotate.md](../gcp-secret-manage-rotate.md) |
| KSA/GSA 规范 | [../sa-secret-manage.md](../sa-secret-manage.md) |
| SMS Onboarding 流程 | [../onboarding.md](../onboarding.md) |
| GKE SM 集成分析（历史） | [../../gke/gke-secret-manager.md](../../../compute/gke/gke-secret-manager.md) |
| KSA + WI 注解脚本 | [../../gke/workload-identify.md](../../../compute/gke/workload-identify.md) |
| Java 侧 GSM 调用 | [../flow-secret-java.md](../flow-secret-java.md)、[../Java-SMS.md](../Java-SMS.md) |
| 早期 GSM 迁移脚本 | [../../migrate-gcp/migrate-secret-manage/](../../../migration/migrate-secret-manage/) |

---

## 5. 文档核对记录

本目录所有涉及 Google 平台行为的结论，均通过 [tools/fetch-doc.py](tools/fetch-doc.py) 抓取官方文档正文逐条核对（2026-06）。核对要点：

- add-on 最低版本 `1.27.14-gke.1042001`；自动轮换最低 `1.32.2-gke.1059000`；轮换间隔默认 120s / 最小 60s。
- Secret Sync 最低 GKE `1.33`，gcloud `378.0.0`。
- add-on **不支持** "Sync as Kubernetes Secret"；同步请用 Secret Sync 功能。
- add-on 不支持 Windows 节点。
- driver 名 `secrets-store-gke.csi.k8s.io`，provider `gke`。
- `AccessSecretVersion` = DATA_READ → Data Access 审计日志（默认不开启）。
- Payload ≤ 64 KiB；Access 配额 90,000 次/分钟/项目；全局 secret 加版本 2 qps / 120 qpm。
- 最佳实践明确建议：避免用文件系统和环境变量传递密钥；同步到其他存储（如 K8s Secret）前需评估该存储的访问控制、审计与加密是否达标。

### 5.1 二次复核（2026-12-13）

针对网上/AI 生成内容里流传的错误写法，逐条核对：

- **SPC 格式**：GKE 托管 add-on 用 `apiVersion: secrets-store.csi.x-k8s.io/v1` + `provider: gke` + `spec.parameters.secrets[]`（`resourceName` / `path`）。
  `apiVersion: secretmanager.gcp.io/v1beta1` + `provider: cloud-secret-manager` + `secretObjects` 是**开源** Secrets Store CSI Driver 的 GCP provider 写法，**不适用于**托管 add-on。
- **CSI driver 名**：`secrets-store-gke.csi.k8s.io`（托管 add-on）；`secretmanager.storage.gcp.io` 不存在。
- **卷引用方式**：托管 add-on 用 `volumeAttributes.secretProviderClass`；`volumeHandle` 是开源 CSI 的写法。
- **`resourceName` 格式**：`projects/PROJECT_ID/secrets/NAME/versions/VERSION`；区域 secret 为 `projects/PROJECT_ID/locations/LOCATION/secrets/NAME/versions/VERSION`，且 location 必须与集群区域一致。
- **Secret Sync CRD**：只有 `kind: SecretSync`（`apiVersion: secret-sync.gke.io/v1`），**没有** `SecretSyncConfig`。
- **Secret Sync 轮换**：官方支持 `--enable-secret-sync-rotation` / `--secret-sync-rotation-interval`（默认 120s，最小 60s）——不是"不能轮换"。
- **add-on 与 Sync 的关系**：官方 Limitations 明确写明 add-on **不支持** "Sync as Kubernetes Secret"，要同步请用 Secret Sync 功能。
- **CLI 命令**：写版本是 `gcloud secrets versions add`（没有 `gcloud secret versions create`）。
- **集群字段名**（v1 API）：`workloadIdentityConfig.workloadPool`（`workloadPoolConfig` 已不存在）、
  `secretManagerConfig.{enabled,rotationConfig.{enabled,rotationInterval}}`、`secretSyncConfig.{enabled,rotationConfig.{enabled,rotationInterval}}`；
  **不存在** `workloadIdentityFederationStatus` 字段。
- **本机 gcloud 526.0.1 实测**：`clusters update --help` 只有 `--enable-secret-manager`，
  尚无 `--enable-secret-manager-rotation` / `--secret-manager-rotation-interval` / `--enable-secret-sync*`；报 unknown flag 时先升级 CLI。
  官方文档使用的 flag 名本身是正确的（见上方 add-on 与 Secret Sync 两篇文档）。

