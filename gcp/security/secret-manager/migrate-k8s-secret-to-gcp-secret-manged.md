这次的内容确实是 Google Secret Manager 相关文档了。以下是完整提取的信息：

前提说明

For self-managed Cluster, please refer to the official google guide:
Use Secret Manager add-on with Google Kubernetes Engine | Google Cloud Documentation

（对于自管理集群，请参考 Google 官方指南：在 GKE 上使用 Secret Manager 附加组件）

配置步骤（a–d）
步骤 操作说明 文档链接
a) Enable GKE Secret Manager add-on（启用 GKE Secret Manager 附加组件） <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#install-managed-CSI-component>
b) Configure applications to authenticate to the Secret Manager（配置应用向 Secret Manager 进行身份认证） <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#configure-workload-identity>
c) Define which secrets to mount（定义要挂载哪些密钥） <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#identify_secrets>
d) Mount the secret to the pod（将密钥挂载到 Pod） <https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component#create-volume>

要点归纳

这四个步骤构成了 GKE 上通过 Secret Manager CSI 驱动挂载密钥的标准流程：

1. 安装组件 — 在集群上启用 Secret Manager 附加组件（CSI 驱动）
2. 配置认证 — 使用 Workload Identity 让 Pod 内的应用获得访问 Secret Manager 的权限
3. 声明密钥 — 通过 SecretProviderClass 之类的资源指定要拉取的具体密钥
4. 挂载使用 — 在 Pod 的 volume 配置中引用，把密钥以文件形式挂载进容器

---

## 后续文档（2026-12-13 补充）

上面这段是**需求背景 + 官方四步法**摘录。要动手落地，请看本目录下的正式方案：

| 文档 | 用途 |
|------|------|
| [migrate-k8s-secret-to-sm/README.md](migrate-k8s-secret-to-sm/README.md) | 方案总入口：索引、脚本、版本约束、三个大坑 |
| [migrate-k8s-secret-to-sm/12-quick-start-two-paths.md](migrate-k8s-secret-to-sm/12-quick-start-two-paths.md) | **两条路径速查**：add-on（CSI 挂载）vs Secret Sync 的可复制命令/YAML + 10 条高频错误写法对照 |
| [migrate-k8s-secret-to-sm/02-architecture-options.md](migrate-k8s-secret-to-sm/02-architecture-options.md) | 四种目标架构对比与选型结论 |
| [migrate-k8s-secret-to-sm/05-runbook-commands.md](migrate-k8s-secret-to-sm/05-runbook-commands.md) | 端到端命令手册（发现 → 建密 → 授权 → SPC → 改造 → 验证 → 清理） |

> ⚠️ 如果你手上还有一份"两方案对比"的速查稿，请先对照
> [12-quick-start-two-paths.md](migrate-k8s-secret-to-sm/12-quick-start-two-paths.md) 第 6 节的错误写法对照表：
> 常见的 `provider: cloud-secret-manager`、`driver: secretmanager.storage.gcp.io`、
> `kind: SecretSyncConfig`、`gcloud secret versions create` 都是**错的**，照抄会失败。
