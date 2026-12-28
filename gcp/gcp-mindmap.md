# GCP 知识地图

本文档是 `gcp/` 目录的**全局导航**：告诉你每个分类放了什么、什么时候该去那里翻。

`gcp/` 现在按 **10 个技术域** 组织，共 **约 1850 个文件 / 1000+ 篇 Markdown**，
另附大量可直接使用的 shell 脚本与架构图（HTML / SVG / PNG）。
分类按"**这套东西解决什么问题**"划分，而不是按 GCP 产品清单罗列——
同一个问题（比如"服务怎么从公网安全进来"）的资料会被收在一个分类里，便于横向对照。

> **一句话结论**
> ★ 这套笔记的主线是：**怎么在 GCP 上把一个企业级 API 平台稳稳地暴露出去**——
> 公网入口用哪种 LB、跨项目怎么连、身份怎么验、流量怎么限、成本怎么控、交付怎么自动化。
> 十个分类是这条主线的十个切面。

分类总览与逐目录说明见同目录的 [README.md](README.md)；
跨领域（云原生之外）的总图见 [../knowledge-mindmap.md](../knowledge-mindmap.md)。

---

## 知识地图（MindMap）

```mermaid
mindmap
  root((GCP 知识体系))
    adr 架构决策记录
      ADR 模板与命名规范
      Static Pod 合规决策
    compute 计算
      artifact-registry 镜像仓库
      cloud-build 持续构建
      cloud-run 无服务器
      gce 虚拟机
      gke Kubernetes
      vertex-ai 机器学习平台
    data 数据
      bigquery 数据仓库
      firestore 文档数据库
      gcs 对象存储
      pub-sub 消息队列
      sql 关系数据库
      storage 存储方案
    mesh 服务网格
      asm 网格主体
        diagram 架构图
        gloo Gloo 对比
        istio-egress 出口网关
        k8s-gateway-ambient Ambient 模式
        no-mtls 无 mTLS
        no-mtls-sidecar-yamls 无 sidecar YAML
        solo Solo 模式
    migration 迁移
      migrate-dns DNS 迁移
      migrate-secret-manage 密钥迁移
      migration-info 迁移信息与统计
      ns-stats 命名空间统计
      pop-migrate POP 搬迁
      pop-plan 迁移计划
      redis-migration Redis 迁移
      samples 迁移样例
    network 网络
      cloud-armor WAF 与边缘防护
      cross-project 跨项目
      glb 全局负载均衡
      ingress 集群入口
      lb 负载均衡
      psc 私有服务连接
      vpc 虚拟私有云
    observability 可观测
      cost 成本分析
      dashboard 报表看板
      logs 日志检索
    ops 运维
      gcp-infor 巡检采集
      housekeep 资源清理
      misc 容量与高可用
      tools 通用小工具
    platform 平台工程
      gitops GitOps 交付
      release 发布流水线
      terraform 基础设施即代码
    security 安全
      iam 权限收敛
      mtls 双向认证
      recaptcha 人机校验
      secret-manager 密钥管理
      service-account 服务账号
```

---

## 领域详解

### 1. adr —— 架构决策记录（约 3 文件 / 2 md）

体量最小但信息密度最高的分类。采用 **Context / Decision / Consequences / Alternatives**
四段式模板（Michael Nygard 风格），文件名遵循 `NNN-<kebab-case-title>.md` 规范。
目前收录 K8s v1.37 起 Static Pod 禁止引用 Secret / ConfigMap 的合规决策及应对模式。
适合当作**架构决策写作模板**来抄。
→ [adr/README.md](adr/README.md) · [ADR-008 Static Pod 合规](adr/008-static-pod-no-secret-configmap-k8s-137.md)

### 2. compute —— 计算（约 225 文件 / 173 md）

覆盖"代码怎么变成跑着的进程"这条链路上的全部环节：容器构建（Cloud Build）、
镜像仓库治理（Artifact Registry）、运行形态（Cloud Run / GCE / GKE）以及 AI 平台（Vertex AI）。
典型场景是排查"服务跑不起来"——到底是构建、镜像、副本调度还是节点问题。
→ [Cloud Build 心智模型](compute/cloud-build/mindmap.md) · [GKE 心智模型](compute/gke/gke-mindmap.md) ·
[Cloud Run 部署](compute/cloud-run/cloud-run-deploy.md) · [实例组（MIG）](compute/gce/instance-groups.md)

### 3. data —— 数据（约 154 文件 / 114 md）

数据仓库（BigQuery）、消息队列（Pub/Sub）、文档数据库（Firestore）、关系库（Cloud SQL）
以及两类存储（GCS 对象存储 / NAS·NFS·PV 等块存储）。
这一类笔记的重点是**数据模型与生命周期**：分区怎么设计、版本与生命周期策略怎么定、
消息为什么没被 ack、跨项目怎么授权读取。
→ [BigQuery 基础实践](data/bigquery/bigquery-base-practice.md) ·
[流式拉取调优](data/pub-sub/open_streaming_pulls.md) · [DLQ 机制](data/pub-sub/dlq.md) ·
[GCS 版本与生命周期](data/gcs/buckets-version-lifecycle.md) ·
[GKE 多租户 PV 设计](data/storage/gke-pv-multi-tenant-design.md) ·
[Cloud SQL PostgreSQL](data/sql/gcp-postgresql.md)

### 4. mesh —— 服务网格（约 236 文件 / 116 md）

资料集中在 `asm/` 一个子目录里，是全库唯一"以某个产品为主线"的分类：
托管 ASM 与自管 Istio 的取舍、Ambient 与 Sidecar 两种拓扑的差异、
AuthorizationPolicy / PeerAuthentication 授权模型、跨项目网格与出口网关。
内层再按主题分 `diagram/`（架构图）、`gloo/`（Gloo 对比）、`istio-egress/`（出口网关 YAML 链路）、
`k8s-gateway-ambient/`（Ambient 模式 20 篇系列）、`no-mtls/` 与 `no-mtls-sidecar-yamls/`（无 mTLS / 无 sidecar 形态）、`solo/`（Solo 模式）。
→ [ASM 心智模型](mesh/asm/asm-mindmap.md) · [Ambient vs Sidecar](mesh/asm/k8s-gateway-ambient/01-ambient-vs-sidecar.md) ·
[跨项目网格](mesh/asm/cross-project-mesh.md)

### 5. migration —— 迁移（约 71 文件 / 35 md）

讲"怎么把东西搬到 GCP 上"以及"怎么在多套 GCP 之间搬迁"：DNS 分阶段切换、
Secret Manager 批量迁移、POP 到联邦化 GCP 的工程化流程（带脚本、配置、备份），
外加迁移过程中的信息统计记录（`ns-stats/`）、迁移计划与方案评估（`pop-plan/`）、
Redis 迁移（`redis-migration/`）与可复用样例（`samples/`）。
→ [迁移总览](migration/README.md) · [DNS 切换步骤](migration/migrate-dns/How-to-switch-dns.md) ·
[Secret Manager 迁移](migration/migrate-secret-manage/migrate-gcp-secret-manager.md) ·
[POP 迁移说明](migration/pop-migrate/README.md) · [迁移计划](migration/pop-plan/README.md)

### 6. network —— 网络（约 322 文件 / 204 md）

**体量最大的分类**，也是这套知识库的重心。围绕三个问题展开：
*流量怎么进来*（glb / lb / ingress）、*私有网络怎么连*（vpc / psc）、
*怎么防护和隔离*（cloud-armor / cross-project）。
跨项目部分有成体系的架构图与判据清单（PSC NEG 的接入条件、域名与 SNI 语义等）。
→ [PSC 心智模型](network/psc/psc-concept.md) · [PSA 与 PSC 对比](network/psc/psc-psa-compare.md) ·
[GLB 全局流量分配](network/glb/glb-gtm.md) · [LB 三种模式](network/lb/lb.md) ·
[Ingress 控制面](network/ingress/ingress-control-mindmap.md) ·
[Cloud Armor 心智模型](network/cloud-armor/cloud-armor-mindmap.md) ·
[跨项目架构](network/cross-project/cross-project-mindmap.md) ·
[NCC 网络连接中心](network/vpc/ncc.md)

### 7. observability —— 可观测（约 118 文件 / 92 md）

三块：**成本分析**（日志与 GKE 资源是成本大头，含跨项目计费归属拆解）、
**报表看板**（成品 HTML 报表与脚本）、**日志检索**（跨项目日志共享、过滤、配额限制、Splunk 对接）。
→ [成本分析](observability/cost/README.md) · [跨项目日志共享](observability/logs/cross-project-sharing-logs.md) ·
[日志配额限制](observability/logs/log-limit.md)

### 8. ops —— 运维（约 32 文件 / 21 md）

日常动手的部分：环境信息采集与预检脚本（`gcp-infor/`）、资源清理规范（`housekeep/`）、
容量规划（`misc/capacity/`）、高可用与弹性设计（`misc/resilience/`）、
gcloud 巡检样例（`misc/cli-samples/`）、jq / git 等通用小工具（`tools/`）。
体量小但使用频率最高。
→ [巡检采集](ops/gcp-infor/README.md) · [资源清理](ops/housekeep/instance-delete.md) ·
[杂项总览](ops/misc/README.md) · [高可用设计](ops/misc/resilience/high-availability.md) ·
[容量规划](ops/misc/capacity/capacity-planning-and-backup.md) · [git 技巧](ops/tools/git.md)

### 9. platform —— 平台工程（约 425 文件 / 118 md）

文件数第二多的分类，但 Markdown 占比最低——大量内容是 YAML、脚本与 HTML 架构图。
包含 Argo CD / Flux 的完整交付体系（`gitops/`）、发布流水线的架构图（`release/`）、
以及 Terraform 实践（`terraform/`）。
→ [Argo CD 心智模型](platform/gitops/argocd-mindmap.md) · [UCP 心智模型](platform/gitops/ucp-mindmap.md) ·
[发布流水线架构](platform/release/release-workflow-architecture.html) ·
[Terraform 参考](platform/terraform/README.md)

### 10. security —— 安全（约 266 文件 / 155 md）

覆盖身份与凭据两条主线：**权限**（IAM 收敛设计、服务账号治理、KSA/GSA 链路）、
**凭据**（Secret Manager 版本化与轮换、mTLS 证书信任链、reCAPTCHA 接入）。
其中 `mtls/`（43 篇）是全库最系统的单主题目录之一，含 Trust Config、CA Onboarding 与客户端认证全链路。
→ [mTLS 心智模型](security/mtls/mtls-mindmap.md) · [IAM 收敛设计](security/iam/README.md) ·
[密钥版本管理](security/secret-manager/gcp-secret-manage-version.md) ·
[KSA 与 IAM 认证链路](security/service-account/gke-ksa-iam-authentication-flow.md) ·
[reCAPTCHA](security/recaptcha/recaptcha.md)

---

## 按场景的阅读路线

```
路线 A · 公网入口怎么选（2 小时）
  network/lb/lb.md（三种模式与后端模型）
  → network/glb/glb-gtm.md（Global 的四层流量分配）
  → network/glb/glb-retry-timeout.md（逐层超时）
  → network/ingress/ingress-control-mindmap.md（集群内入口分层）

路线 B · 私有网络与跨项目怎么连（半天）
  network/psc/psc-concept.md（PSC 是什么）
  → network/psc/psc-psa-compare.md（PSA 与 PSC 的分工）
  → network/vpc/ncc.md（多 VPC 互联）
  → network/cross-project/cross-project-mindmap.md（跨项目落地判据）

路线 C · 身份与安全怎么叠（半天）
  security/mtls/CA.md → security/mtls/trust-config/（信任链）
  → network/cloud-armor/cloud-armor-mindmap.md（边缘策略）
  → security/service-account/gke-ksa-iam-authentication-flow.md（集群内身份）

路线 D · 服务网格选型与落地（半天）
  mesh/asm/asm-mindmap.md（ASM 与自管 Istio）
  → mesh/asm/k8s-gateway-ambient/01-ambient-vs-sidecar.md（拓扑级差异）
  → mesh/asm/istio-egress/（出口网关完整链路）
  → mesh/asm/no-mtls/（无 mTLS 形态的取舍）

路线 E · 服务上线与持续交付（半天）
  compute/cloud-build/mindmap.md（构建）
  → compute/cloud-run/cloud-run-deploy.md 或 compute/gke/gke-mindmap.md（运行时）
  → platform/gitops/argocd-mindmap.md（GitOps 交付）
  → platform/release/release-workflow-architecture.html（发布流水线）

路线 F · 成本与合规体检（1 小时）
  observability/cost/README.md → observability/logs/log-limit.md
  → ops/gcp-infor/README.md（环境预检）
  → security/iam/README.md（权限收敛）
  → adr/008-static-pod-no-secret-configmap-k8s-137.md（合规硬约束）
```

---

## 关联文档

- 本目录说明：[README.md](README.md)（分类总览与逐目录要点）
- 上级地图：[../knowledge-mindmap.md](../knowledge-mindmap.md)
- 子域心智模型：
  [compute/cloud-build/mindmap.md](compute/cloud-build/mindmap.md) ·
  [compute/gke/gke-mindmap.md](compute/gke/gke-mindmap.md) ·
  [mesh/asm/asm-mindmap.md](mesh/asm/asm-mindmap.md) ·
  [network/ingress/ingress-control-mindmap.md](network/ingress/ingress-control-mindmap.md) ·
  [network/cloud-armor/cloud-armor-mindmap.md](network/cloud-armor/cloud-armor-mindmap.md) ·
  [network/cross-project/cross-project-mindmap.md](network/cross-project/cross-project-mindmap.md) ·
  [platform/gitops/argocd-mindmap.md](platform/gitops/argocd-mindmap.md) ·
  [platform/gitops/ucp-mindmap.md](platform/gitops/ucp-mindmap.md) ·
  [security/mtls/mtls-mindmap.md](security/mtls/mtls-mindmap.md)
