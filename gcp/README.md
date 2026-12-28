# GCP (Google Cloud Platform) 知识库

本目录是个人沉淀的 **Google Cloud Platform** 工程笔记库，覆盖从计算、网络到平台工程、安全治理的日常实操经验。

目录按 **技术域** 而非产品清单分类，共有 10 个一级分类：**计算**（[compute/](compute/)）、**数据**（[data/](data/)）、**网络**（[network/](network/)）、**网格**（[mesh/](mesh/)）、**平台**（[platform/](platform/)）、**安全**（[security/](security/)）、**可观测**（[observability/](observability/)）、**运维**（[ops/](ops/)）、**迁移**（[migration/](migration/)）、**架构决策记录**（[adr/](adr/)）。每个分类下再按具体产品或主题细分子目录，笔记多为 Markdown，附带可直接使用的 shell 脚本与架构图（HTML/SVG）。

## 目录总览

| 分类 | 主题说明 | 主要子目录 | 大致文件数 |
|:---|:---|:---|:---|
| [compute/](compute/) | 计算资源：容器与实例的构建、部署与运维 | [artifact-registry/](compute/artifact-registry/) · [cloud-build/](compute/cloud-build/) · [cloud-run/](compute/cloud-run/) · [gce/](compute/gce/) · [gke/](compute/gke/) · [vertex-ai/](compute/vertex-ai/) | ~225（173 md） |
| [data/](data/) | 数据与存储：数据仓库、消息队列与持久化 | [bigquery/](data/bigquery/) · [firestore/](data/firestore/) · [gcs/](data/gcs/) · [pub-sub/](data/pub-sub/) · [sql/](data/sql/) · [storage/](data/storage/) | ~154（114 md） |
| [network/](network/) | 网络：VPC 连通性、负载均衡、入口与安全防护 | [cloud-armor/](network/cloud-armor/) · [cross-project/](network/cross-project/) · [glb/](network/glb/) · [ingress/](network/ingress/) · [lb/](network/lb/) · [psc/](network/psc/) · [vpc/](network/vpc/) | ~322（204 md） |
| [mesh/](mesh/) | 服务网格：Istio / ASM / Gloo 的架构与落地 | [asm/](mesh/asm/)（内含 [diagram/](mesh/asm/diagram/) · [gloo/](mesh/asm/gloo/) · [istio-egress/](mesh/asm/istio-egress/) · [k8s-gateway-ambient/](mesh/asm/k8s-gateway-ambient/) · [no-mtls/](mesh/asm/no-mtls/) · [no-mtls-sidecar-yamls/](mesh/asm/no-mtls-sidecar-yamls/) · [solo/](mesh/asm/solo/)） | ~236（116 md） |
| [platform/](platform/) | 平台工程：GitOps 交付、发布流水线与基础设施即代码 | [gitops/](platform/gitops/) · [release/](platform/release/) · [terraform/](platform/terraform/) | ~425（118 md） |
| [security/](security/) | 安全：身份权限、证书信任与密钥管理 | [iam/](security/iam/) · [mtls/](security/mtls/) · [recaptcha/](security/recaptcha/) · [secret-manager/](security/secret-manager/) · [service-account/](security/service-account/) | ~266（155 md） |
| [observability/](observability/) | 可观测性：日志检索、报表看板与成本分析 | [cost/](observability/cost/) · [dashboard/](observability/dashboard/) · [logs/](observability/logs/) | ~118（92 md） |
| [ops/](ops/) | 运维：日常巡检脚本、资源清理与通用工具 | [gcp-infor/](ops/gcp-infor/) · [housekeep/](ops/housekeep/) · [misc/](ops/misc/) · [tools/](ops/tools/) | ~32（21 md） |
| [migration/](migration/) | 迁移：跨项目、跨产品的搬迁与切换方案 | [migrate-dns/](migration/migrate-dns/) · [migrate-secret-manage/](migration/migrate-secret-manage/) · [migration-info/](migration/migration-info/) · [ns-stats/](migration/ns-stats/) · [pop-migrate/](migration/pop-migrate/) · [pop-plan/](migration/pop-plan/) · [redis-migration/](migration/redis-migration/) · [samples/](migration/samples/) | ~71（35 md） |
| [adr/](adr/) | 架构决策记录：记录已定方案、理由与后果 | [adr/README.md](adr/README.md)（模板与说明） | ~3（2 md） |

## 各分类要点

### [compute/](compute/)

- [artifact-registry/](compute/artifact-registry/)：镜像仓库清理策略的评估与设计文档，以及只读盘点脚本。
- [cloud-build/](compute/cloud-build/)：Cloud Build 基础概念与流水线示例（Docker 到 Cloud Run、PR 检查、CVE 自动修复等）。
- [cloud-run/](compute/cloud-run/)：Cloud Run 服务与 Job 的部署、调试、自动化与合规校验，含 [cloud-run-debug/](compute/cloud-run/cloud-run-debug/)、[cloud-run-automation/](compute/cloud-run/cloud-run-automation/)、[container-validation/](compute/cloud-run/container-validation/) 等子目录。
- [gce/](compute/gce/)：GCE 实例排障、滚动更新（[rolling/](compute/gce/rolling/)）、防火墙命中与流量日志分析。
- [gke/](compute/gke/)：GKE 集群接入、节点池与自动伸缩、版本升级，配套 [docs/](compute/gke/docs/) 与 [script/](compute/gke/script/)。
- [vertex-ai/](compute/vertex-ai/)：Vertex AI 的 BYOC 训练、预测与 CI/CD 接入。

### [data/](data/)

- [bigquery/](data/bigquery/)：BigQuery 基础实践、表结构创建、插入更新与 CMEK。
- [firestore/](data/firestore/)：Firestore 使用文档与脚本（[docs/](data/firestore/docs/)、[scripts/](data/firestore/scripts/)）。
- [gcs/](data/gcs/)：GCS 存储桶的创建、权限绑定、版本生命周期与迁移脚本。
- [pub-sub/](data/pub-sub/)：Pub/Sub 消息模型、ack/dlq、流式拉取、跨项目排查与 CMEK。
- [sql/](data/sql/)：Cloud SQL PostgreSQL 与数据同步脚本。
- [storage/](data/storage/)：存储方案对比（GCS / NAS / NFS）与 GKE PV/PVC、StorageClass、备份迁移设计。

### [network/](network/)

- [cloud-armor/](network/cloud-armor/)：Cloud Armor 规则与优先级设计、地址组、IP 过滤、CEL 表达式研究，含 [armor-python/](network/cloud-armor/armor-python/) 与 [dedicated-armor/](network/cloud-armor/dedicated-armor/)。
- [cross-project/](network/cross-project/)：跨项目网络与安全架构：租户/主项目隔离、PSC 与 Istio mTLS 跨项目链路、BigQuery 与 Cloud Armor 跨项目方案，含 [cross-project-gateway/](network/cross-project/cross-project-gateway/) 等子目录与大量架构图。
- [glb/](network/glb/)：Global Load Balancing 配置、GTM、目标 HTTPS 代理与紧急切断脚本。
- [ingress/](network/ingress/)：GKE Ingress / Gateway API 控制器、NetworkPolicy、400 错误排查与性能调优。
- [lb/](network/lb/)：负载均衡后端服务、超时、转发规则监控与 SSL 证书信息获取。
- [psc/](network/psc/)：Private Service Connect 与 PSA，含 [psc-sql/](network/psc/psc-sql/)、[psc-dr/](network/psc/psc-dr/)、[psc-sql-flow-demo/](network/psc/psc-sql-flow-demo/)。
- [vpc/](network/vpc/)：VPC 基础、NAT 出口白名单与超时、NCC、NEG、防火墙与跨项目连通性。

### [mesh/](mesh/)

服务网格资料集中在 [asm/](mesh/asm/)，覆盖 Istio 安装与调试、跨项目网格、授权策略（AuthorizationPolicy / PeerAuthentication）、ServiceEntry 能力与多租户设计。

- [diagram/](mesh/asm/diagram/)：网格架构图（入口、出口、sidecar 注入、CRD 链路等）。
- [gloo/](mesh/asm/gloo/)：Gloo Enterprise 与 Istio 对比架构图及 YAML。
- [istio-egress/](mesh/asm/istio-egress/)：出口网关完整 YAML 链路（ServiceEntry、路由、mTLS DR、授权策略与 NetworkPolicy）。
- [k8s-gateway-ambient/](mesh/asm/k8s-gateway-ambient/)：Ambient 模式与 Gateway API 落地，含 solo/agentgateway 安装、ztunnel mTLS 与证书轮换。
- [no-mtls/](mesh/asm/no-mtls/)：无 sidecar / 无 mTLS 的网关部署方式。
- [no-mtls-sidecar-yamls/](mesh/asm/no-mtls-sidecar-yamls/)：对应的命名空间、网关、路由与 NetworkPolicy YAML。
- [solo/](mesh/asm/solo/)：Solo 模式的背景、架构、安装与升级。

### [platform/](platform/)

- [gitops/](platform/gitops/)：Argo CD 全套指南（API、Application、ApplicationSet、CLI、管理员手册）、Flux 与 Kustomize 概念、示例与脚本。
- [release/](platform/release/)：发布流水线架构，含 [architecture/](platform/release/architecture/) 与 [example-infra-gcp-release/](platform/release/example-infra-gcp-release/)。
- [terraform/](platform/terraform/)：Terraform 示例、参考资料、ResourceSet、模板与脚本。

### [security/](security/)

- [iam/](security/iam/)：Project 级 IAM 权限收敛设计与只读盘点脚本（[scripts/](security/iam/scripts/)）。
- [mtls/](security/mtls/)：mTLS 证书与信任链：CA、Certificate Manager、GLB 客户端认证与测试，含 [mtls-test/](security/mtls/mtls-test/)、[trust-config/](security/mtls/trust-config/)。
- [recaptcha/](security/recaptcha/)：reCAPTCHA 接入说明。
- [secret-manager/](security/secret-manager/)：Secret Manager 密钥绑定、版本与轮换、清理，含 [migrate-k8s-secret-to-sm/](security/secret-manager/migrate-k8s-secret-to-sm/)、[java-examples/](security/secret-manager/java-examples/)。
- [service-account/](security/service-account/)：服务账号治理：跨项目验证脚本、KSA 与 IAM 认证链路、Service Agent 与合规检查。

### [observability/](observability/)

- [cost/](observability/cost/)：成本采集与分析，含 [gcp-cost/](observability/cost/gcp-cost/)、GKE 资源消耗与成本分摊。
- [dashboard/](observability/dashboard/)：报表看板，含 [report/](observability/dashboard/report/) 下的文档、HTML 与脚本。
- [logs/](observability/logs/)：日志查看、过滤与配额限制，含 [docs/](observability/logs/docs/)、[scripts/](observability/logs/scripts/)、[splunk/](observability/logs/splunk/)。

### [ops/](ops/)

- [gcp-infor/](ops/gcp-infor/)：信息收集与巡检脚本（[gcpfetch/](ops/gcp-infor/gcpfetch/)、[assistant/](ops/gcp-infor/assistant/)、[linux-scripts/](ops/gcp-infor/linux-scripts/)）。
- [housekeep/](ops/housekeep/)：实例等资源清理规范。
- [misc/](ops/misc/)：杂项笔记，含 [capacity/](ops/misc/capacity/)（容量规划与节点资源分析）、[resilience/](ops/misc/resilience/)（高可用与弹性设计）、[cli-samples/](ops/misc/cli-samples/)（gcloud 查询样例）；总览见 [ops/misc/README.md](ops/misc/README.md)。
- [tools/](ops/tools/)：jq 过滤与 git 等通用小工具。

### [migration/](migration/)

- [migrate-dns/](migration/migrate-dns/)：DNS 迁移的分阶段脚本（发现 → 预置目标 → 执行 → 回滚 → 清理）。
- [migrate-secret-manage/](migration/migrate-secret-manage/)：Secret Manager 迁移脚本（准备 → 发现 → 导出 → 导入 → 校验 → 应用更新）。
- [migration-info/](migration/migration-info/)：迁移过程中的信息与统计记录。
- [ns-stats/](migration/ns-stats/)：命名空间用量统计与信息采集，含优化版脚本。
- [pop-migrate/](migration/pop-migrate/)：POP 迁移工程化流程，含 [migrate.sh](migration/pop-migrate/migrate.sh)、配置、模板、备份与导出目录。
- [pop-plan/](migration/pop-plan/)：迁移计划与方案评估（Kiro / Gemini 生成的迁移计划稿）。
- [redis-migration/](migration/redis-migration/)：Redis 迁移方案与执行步骤。
- [samples/](migration/samples/)：迁移相关的可复用配置样例。
- 分类总览见 [migration/README.md](migration/README.md)。

### [adr/](adr/)

采用 Michael Nygard 的 ADR 模板（Context / Decision / Consequences / Alternatives），记录已决定的架构方案，避免重复讨论。命名规范为 `NNN-<kebab-case-title>.md`，详见 [adr/README.md](adr/README.md)。

## 按场景快速导航

| 我想了解… | 去这里 |
|:---|:---|
| VPC 连通性、NAT、防火墙 | [network/vpc/](network/vpc/) |
| Private Service Connect 与 PSA | [network/psc/](network/psc/) |
| 负载均衡与全局入口 | [network/lb/](network/lb/)、[network/glb/](network/glb/)、[network/ingress/](network/ingress/) |
| WAF 防护与 API 安全 | [network/cloud-armor/](network/cloud-armor/) |
| 跨项目网络与租户隔离 | [network/cross-project/](network/cross-project/) |
| 服务网格（Istio / ASM / Gloo） | [mesh/asm/](mesh/asm/) |
| Ambient 模式与 Gateway API | [mesh/asm/k8s-gateway-ambient/](mesh/asm/k8s-gateway-ambient/) |
| 网格出口网关 | [mesh/asm/istio-egress/](mesh/asm/istio-egress/) |
| GitOps / Argo CD 持续交付 | [platform/gitops/](platform/gitops/) |
| 发布流水线架构 | [platform/release/](platform/release/) |
| 基础设施即代码 | [platform/terraform/](platform/terraform/) |
| 容器构建与 CI | [compute/cloud-build/](compute/cloud-build/) |
| Serverless 部署与调试 | [compute/cloud-run/](compute/cloud-run/) |
| Kubernetes 集群运维 | [compute/gke/](compute/gke/) |
| 虚拟机排障 | [compute/gce/](compute/gce/) |
| 数据仓库与 SQL | [data/bigquery/](data/bigquery/)、[data/sql/](data/sql/) |
| 消息队列 | [data/pub-sub/](data/pub-sub/) |
| 对象存储与块存储 | [data/gcs/](data/gcs/)、[data/storage/](data/storage/) |
| 密钥与证书 | [security/secret-manager/](security/secret-manager/)、[security/mtls/](security/mtls/) |
| 权限与服务账号 | [security/iam/](security/iam/)、[security/service-account/](security/service-account/) |
| 日志分析与排障 | [observability/logs/](observability/logs/) |
| 成本优化 | [observability/cost/](observability/cost/) |
| 巡检脚本与资源清理 | [ops/gcp-infor/](ops/gcp-infor/)、[ops/housekeep/](ops/housekeep/) |
| DNS / 密钥 / POP 搬迁 | [migration/](migration/) |
| 架构决策记录 | [adr/](adr/) |

## 知识地图

- [gcp-mindmap.md](gcp-mindmap.md)：GCP 目录的全局知识地图，梳理各主题之间的关联。
- [../knowledge-mindmap.md](../knowledge-mindmap.md)：整个知识库的总地图，覆盖 GCP 之外的其他领域。
