# 安全（Security）

GCP 安全方向的工程笔记：**身份与权限（IAM / SA）**、**双向认证与证书信任（mTLS / Trust Config）**、**密钥管理（Secret Manager）**三条主线，外加人机验证与合规治理。

共 **288** 个文件（其中 **154** 个 Markdown），分布在 5 个子目录，含大量可直接执行的审计脚本与 Runbook。

## 子目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [secret-manager/](secret-manager/) | Secret Manager 全生命周期：Onboarding、版本与轮换、K8s Secret 迁移方案、审计脚本集合、Java 示例 | 174（73） |
| [mtls/](mtls/) | 客户端证书认证端到端手册：GLB mTLS、Certificate Manager Trust Config、Nginx 接入与验证、证书生成脚本 | 85（62） |
| [service-account/](service-account/) | Service Account 治理：KSA↔GSA 映射、Workload Identity 认证、SA Key 清理与跨项目授权核查 | 20（15） |
| [iam/](iam/) | Project 级 IAM 权限收敛（Tighten IAM Control）总体设计与只读盘点脚本 | 8（3） |
| [recaptcha/](recaptcha/) | reCAPTCHA 接入说明 | 1（1） |

### 值得注意的嵌套目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [secret-manager/ob/](secret-manager/ob/) | 配置文件驱动的 Secret Onboarding / Secret 创建流程（obflow 可插拔框架 + Docker 交付） | 55（4） |
| [secret-manager/migrate-k8s-secret-to-sm/](secret-manager/migrate-k8s-secret-to-sm/) | GKE K8s Secret → Google Secret Manager 迁移方案：架构选项、Runbook、6 篇 ADR 与脚本集 | 41（29） |
| [secret-manager/java-examples/](secret-manager/java-examples/) | Java 接入 Secret Manager 的完整示例（Spring Boot + K8s SecretProviderClass） | 30（4） |
| [secret-manager/list-secret/](secret-manager/list-secret/) | Secret 清单与权限审计的多版本脚本、性能对比与用法说明 | 24（13） |
| [mtls/trust-config/](mtls/trust-config/) | Certificate Manager Trust Config：创建、白名单、多 CA、证书更新与验证脚本 | 19（16） |
| [mtls/mtls-test/](mtls/mtls-test/) | 测试用 CA / 证书生成脚本与指纹获取工具 | 22（3） |
| [iam/scripts/](iam/scripts/) | 只读 IAM 盘点脚本：audit / bindings / identity-graph / keys-audit / who-can | 5（0） |

## 重点内容

| 文档 | 内容 |
|:---|:---|
| [iam/README.md](iam/README.md) | IAM 收敛目录总览：四象限报告、身份图、凭据面审计与典型用法 |
| [iam/project-iam-tighten-design.md](iam/project-iam-tighten-design.md) | Tighten IAM Control 总体设计：四个控制面、15 条收敛杠杆、Phase 0–3 路线图 |
| [mtls/mtls-mindmap.md](mtls/mtls-mindmap.md) | mtls/ 目录 61 篇文档的知识点总览与思维导图，**首选入口** |
| [mtls/trust-config/trust-config-flow.md](mtls/trust-config/trust-config-flow.md) | Trust Config 证书验证流程详解，含客户端证书更新时的调整方式 |
| [mtls/Onboard.md](mtls/Onboard.md) | mTLS 上线步骤清单：取指纹 → 导入 CA → 校验 |
| [mtls/mtls-cn.md](mtls/mtls-cn.md) | Nginx 侧客户端证书 Subject / CN 校验原理 |
| [secret-manager/migrate-k8s-secret-to-sm/README.md](secret-manager/migrate-k8s-secret-to-sm/README.md) | K8s Secret → Secret Manager 迁移方案入口：范围、架构选项、实施计划与 Runbook |
| [secret-manager/migrate-k8s-secret-to-sm/adr/README.md](secret-manager/migrate-k8s-secret-to-sm/adr/README.md) | 迁移方案的 6 篇 ADR：后端选型、身份模型、粒度与版本、同步桥接、准入控制、轮换 |
| [secret-manager/list-secret/README.md](secret-manager/list-secret/README.md) | Secret 清单与权限审计脚本集总览 |
| [secret-manager/ob/README.md](secret-manager/ob/README.md) | obflow Onboarding 框架：步骤即插件的 Secret 创建流程 |
| [service-account/SA-Control-and-Compliance.md](service-account/SA-Control-and-Compliance.md) | SA 权限继承与隔离的安全隐患评估、合规现状 |
| [service-account/gke-ksa-iam-authentication-flow.md](service-account/gke-ksa-iam-authentication-flow.md) | KSA ↔ GSA 映射与 Workload Identity 绑定、验证矩阵 |

## 相关

- 上级分类：[GCP 知识库](../README.md)
- 兄弟分类：[网络（Network）](../network/README.md) · [网格（Mesh）](../mesh/README.md) · [架构决策记录（ADR）](../adr/README.md)
- 关联主题：[network/cross-project/public-mtls-ingress/](../network/cross-project/public-mtls-ingress/)（公共 mTLS 入口架构）
