# GKE Kubernetes Secret → Google Secret Manager 迁移方案

> 状态：方案草稿 v1.1（2026-12 增补速查文档与错误写法对照）
> 主题：将 GKE 集群中原生 `Kubernetes Secret` 迁移到 `Google Secret Manager (GSM)`，用于关闭"高安全性平台不允许使用 K8s Secret"的合规 violation。
> 范围：架构评估 + 实施计划 + 可执行 Runbook + 盘点脚本。

---

## 0. 这个目录解决什么问题

现状：GKE 集群里大量使用原生 Kubernetes Secret（env / volume 注入），在高性能计算/高安全平台上被判为 violation。
目标：把密钥的**存储、访问、审计、轮换**全部收敛到 Google Secret Manager，K8s 侧只保留"挂载点"，不再保存密钥物料。

一句话架构结论：

> **正式决策记录见 [adr/](adr/README.md)**：
> [ADR-001 存储后端与注入模式](adr/ADR-001-secret-backend-and-injection-pattern.md)、[ADR-002 运行时身份模型](adr/ADR-002-identity-model.md)、
> [ADR-003 密钥粒度与版本引用](adr/ADR-003-secret-granularity-and-versioning.md)、[ADR-004 Secret Sync 定位](adr/ADR-004-secret-sync-transitional-bridge.md)、
> [ADR-005 防回流准入控制](adr/ADR-005-admission-control-and-prevention.md)、[ADR-006 轮换与应用就绪度](adr/ADR-006-rotation-and-application-readiness.md)，
> 评审材料清单、议程与开放问题见 [adr/REVIEW-PACKAGE.md](adr/REVIEW-PACKAGE.md)。

> **优先用 GKE Secret Manager add-on（CSI，`secrets-store-gke.csi.k8s.io`）把密钥以文件形式挂进 Pod；
> 只有在应用无法读文件时，才用 `SecretSync` 作为过渡桥梁（注意：SecretSync 仍会生成 K8s Secret，不能单独用于关闭 violation）。**

---

## 1. 文档索引

| # | 文件 | 内容 | 读者 |
|---|------|------|------|
| 01 | [01-context-and-scope.md](01-context-and-scope.md) | 背景、violation 定性、目标、边界条件、术语表 | 全员（先读这个） |
| 02 | [02-architecture-options.md](02-architecture-options.md) | 4 种目标架构对比、决策矩阵、推荐架构与图 | 架构师 / SRE |
| 03 | [03-assessment-checklist.md](03-assessment-checklist.md) | 需要评估和盘点的 14 类事项 + 判定标准 | 实施前必做 |
| 04 | [04-implementation-plan.md](04-implementation-plan.md) | Wave 0~5 分阶段实施计划、门禁（Gate）、回滚策略、里程碑 | 项目经理 / SRE |
| 05 | [05-runbook-commands.md](05-runbook-commands.md) | 端到端命令手册：发现 → 建密 → 授权 → SPC → 改造 → 验证 → 清理 | 执行者 |
| 06 | [06-security-compliance.md](06-security-compliance.md) | 合规闭环、IAM 模型、审计、CMEK、VPC-SC、证据材料 | 安全 / 合规 |
| 07 | [07-risk-register.md](07-risk-register.md) | 风险登记册（含缓解措施与责任人占位） | 全员 |
| 08 | [08-references.md](08-references.md) | 全部官方文档链接（已核对可访问） | 查资料时 |
| 09 | [09-smooth-migration-playbook.md](09-smooth-migration-playbook.md) | **平滑迁移手册**（上百条 API 场景）：5 条路径、工作量模型、影子迁移四阶段 | 全员（重点） |
| 10 | [10-discovery-and-triage.md](10-discovery-and-triage.md) | **盘点深化**：Secret 类型分类处置矩阵、敏感度分级、Violation 命中定位（哪些规则命中了谁） | 盘点人 / 安全 |
| 11 | [11-cicd-and-secret-sync-pipeline.md](11-cicd-and-secret-sync-pipeline.md) | **CI/CD 集成**：三种"同步"的分工、密钥写入流水线、GitOps 清单流水线、身份与权限 | 平台 / CI owner |
| 12 | [12-quick-start-two-paths.md](12-quick-start-two-paths.md) | **两条路径速查**：add-on（CSI 挂载）vs Secret Sync 的可复制命令/YAML + **10 条高频错误写法对照表** | 动手前先看这个 |
| 13 | [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) | **CVE 轴与 Violation 轴的双轴映射**：哪些 CVE 被迁移关闭、哪些必须靠升级关闭（GCP-2025-006 等）+ 双轴证据对照表 | 安全 / 合规（提交前必读） |
| 14 | [adr/](adr/README.md) | **正式 ADR（架构决策记录）**：6 条决策 + 评审包，提交安全/合规评审用 | 评审人 |
| 15 | [15-migration-assessment-framework.md](15-migration-assessment-framework.md) | **需求侧评估框架**（源issue）：盘点/架构/IAM/应用改造四类思考点 + Requirements 清单 | 立项与评审 |
| 16 | [16-two-proposal-review-and-merged-plan.md](16-two-proposal-review-and-merged-plan.md) | **两份方案评审（A vs B）与合并方案**：取舍判断 + 勘误 + 合并后的执行方案 | 架构师 / 项目经理 |
| 17 | [17-gateway-listenerset-cert-source-and-secret-manager.md](17-gateway-listenerset-cert-source-and-secret-manager.md) | **入口证书来源探索（v2 修订版）**：Istio / CSM 的 Gateway API 与 ListenerSet 能否改走 GSM（结论：读端只认 K8s Secret；SecretSync 是同步层桥梁，CSI 挂文件只能配 Istio API）。含 0.1 更正清单、修正版 SecretSync YAML、三条路径（A 同步 / B 注入层 / C 换 TLS 终止位置）与版本矩阵 | 架构师 / 安全 |
| 19 | [19-gateway-listenserset-gsm-switchover-guide.md](19-gateway-listenserset-gsm-switchover-guide.md) | **入口证书切换到 GSM 的落地手册**（对应 issue #3，独立探索）：能不能 → 能但只能间接；接法 → GKE Secret Sync（SPC + SecretSync）；Gateway/ListenerSet 的 YAML 基本不改。含三条独立版本线（Istio 1.31+ / Gateway API v1.5.0+ / **GKE 1.33+**）、Step 0–5 可执行命令与 YAML、官方 Secret Sync 行为细节（默认轮换 2 分钟、消费方须自行 reload）、风险表、5 项待验证；**含硬约束判定：若禁止私钥落 K8s Secret，本文路径直接出局（§0.1）** | 架构师 / 安全 |
| 18 | [18-gateway-listenerset-cert-source-and-secret-manager.md](18-gateway-listenerset-cert-source-and-secret-manager.md) | **17 号在线复核记录**：核心结论不变，修正 ListenerSet 版本线（Gateway API v1.5 / Istio 1.30 起）、CSM 三种形态口径、SecretSync YAML（secrets 字符串块、cert/key 拆两个 GSM secret）；补第三条路（换 TLS 终止位置）与指纹级验证清单。**修正已全部并入 17 号 v2，引用以 17 号为准** | 架构师 / 安全 |
| 20 | [20-secret-only-key-semantics-and-violation-poc.md](20-secret-only-key-semantics-and-violation-poc.md) | **"K8s Secret 只是一个 key" 吗？—— 副本语义澄清与 Violation POC 设计**（独立探索）：你的直觉在 **SecretProviderClass** 上字面成立（SPC 只存 resourceName + path），但 **Secret Sync 会额外造一份明文副本**（官方原句 "creates a Kubernetes Secret ... contains the data mapped from Secret Manager"，且官方称直接挂载内存卷的 add-on 是 "a more secure method"）。含三种形态判定表、三条"value 只留 GSM"的路线（CSI 挂载 / 自研 SDS / TLS 外置）、**五种 violation 判定口径 × 形态命中矩阵**、§4.3 口径确认书模板、**三臂 POC 设计**（臂 A 副本 / 臂 B 引用 / 臂 C 引用式 Secret 证伪）+ 可贴工单的证据表模板、成本估计、7 项待验证 | 架构师 / 安全 / 合规 |

## 2. 脚本

| 脚本 | 用途 |
|------|------|
| [scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh) | 盘点集群里所有 K8s Secret 及其消费方（env / volume / envFrom / imagePullSecrets），输出迁移分级建议 |
| [scripts/01-create-sm-secrets.sh](scripts/01-create-sm-secrets.sh) | 幂等批量创建 GSM Secret（global / regional）、写入版本、绑 KSA principal 的 secretAccessor |
| [scripts/02-gen-secretproviderclass.sh](scripts/02-gen-secretproviderclass.sh) | 依据清单生成 `SecretProviderClass`（provider: gke）清单 |
| [scripts/03-verify-migration.sh](scripts/03-verify-migration.sh) | 迁移后校验：CSI 卷是否就绪、文件是否可读、轮换是否生效、是否还有残留 K8s Secret |
| [scripts/04-batch-inject-csi.sh](scripts/04-batch-inject-csi.sh) | **批量为清单注入 CSI 卷**（幂等、保留注释、默认 diff 预览；shadow/switch/exclusive 三种模式） |
| [scripts/05-gen-namespace-spc.py](scripts/05-gen-namespace-spc.py) | 依据盘点结果生成 SecretProviderClass（命名空间级 / 应用级） |
| [scripts/06-preflight-check.sh](scripts/06-preflight-check.sh) | 迁移前置检查：版本/add-on/WI/节点/SPC/IAM/审计/残留 |
| [scripts/07-shadow-verify.sh](scripts/07-shadow-verify.sh) | 影子验证：旧 Secret 值 vs 新 CSI 文件值（只比哈希） |
| [scripts/08-safe-rollout.sh](scripts/08-safe-rollout.sh) | 批量灰度滚动 + 失败自动回滚 + 观察窗口健康检查 |
| [scripts/09-violation-triage.sh](scripts/09-violation-triage.sh) | **盘点深化**：按类型分流 Secret + 拉取准入策略命中对象 + 标出仍在用 env 注入的工作负载 |
| [scripts/10-cve-exposure-check.sh](scripts/10-cve-exposure-check.sh) | **CVE 暴露面自查**：GCP-2025-006 / CVE-2023-2878 / CVE-2025-7445 / CVE-2024-3177 逐项判定，输出 findings + 汇总（FAIL 必须清零） |
| [tools/fetch-doc.py](tools/fetch-doc.py) | 抓取 Google Cloud 文档正文（本次所有结论均用该工具逐条核对过） |

示例清单（CSV 模板 + Deployment/SecretSync YAML 片段）见 [assets/sample-manifests.md](assets/sample-manifests.md)。

> 脚本已用构造的 mock 集群数据做过端到端验证（盘点 → SPC 生成 → 批量改写 → 迁移校验），可直接使用。
> 批量改写脚本 04 基于 `yq`(mikefarah v4) + `-c`，**保留注释且 diff 最小**；重复执行幂等。

## 3. 关键版本约束（已核对官方文档）

| 能力 | 最低 GKE 版本 |
|------|--------------|
| Secret Manager add-on（CSI 挂载） | `1.27.14-gke.1042001` |
| add-on 自动轮换（无需重启 Pod） | `1.32.2-gke.1059000` |
| Kubernetes Secret Sync（`SecretSync` CRD） | `1.33+` |
| 前提条件 | Workload Identity Federation for GKE 已启用（Standard 需显式开启，Autopilot 默认开启） |

## 4. 三条最容易踩的坑（先记住这三条）

1. **SecretSync ≠ 关闭 violation。** `SecretSync` 会真的在集群里创建原生 `Secret` 对象。如果审计规则是"集群中不允许存在 K8s Secret 对象"，用 SecretSync 只是把违规换了个写法。
2. **env 变量注入无法自动轮换。** env 在容器启动时固化，Secret Manager 换了版本也不会更新。CSI 文件挂载 + 应用支持重读文件，才是免重启轮换的唯一路径。
3. **Secret 名字不是 Secret 值。** K8s Secret 里一个对象可能含多个 key（`username`/`password`/`ca.crt`），迁移到 GSM 时要决定：拆成多个 GSM Secret，还是一个 Secret 多版本 + 一个文件多行。**推荐前者**（一个语义一个 Secret，便于最小权限与轮换）。

> 还有一类坑是**字段名/命令名写错**（`provider: cloud-secret-manager`、`driver: secretmanager.storage.gcp.io`、`kind: SecretSyncConfig`、`gcloud secret versions create` ……）。
> 这类错误网上和 AI 生成内容里很常见，照抄必失败 —— 完整对照表见 [12-quick-start-two-paths.md](12-quick-start-two-paths.md) 第 6 节。

## 4.1 关于 CVE 的那一条（别漏）

如果整改要求里除了 violation 还提到 **CVE**，务必先读 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md)：

- **迁移能关闭的是"Violation 轴"**（集群内不再有承载敏感值的 K8s Secret、密钥级可审计、可轮换、防回流）。
- **CVE 轴要单独立项**：例如 **GCP-2025-006**（CSI Provider 的 SA token 泄露）**同时影响托管 add-on 与自建 Provider**，修复方式是**升级节点池版本**，不因迁移而关闭。
- 迁移**消除**了 CVE-2024-3177 所需的 `envFrom` 注入前提，但该 CVE 仍需升级 kube-apiserver 正式修复 —— **不要写成"已修复"**。
- 自查脚本：[scripts/10-cve-exposure-check.sh](scripts/10-cve-exposure-check.sh)（FAIL 项必须清零）。
- ⚠️ 用了托管 add-on = 密钥安全水位**绑定 GKE 版本** → "GKE 版本升级"从此是安全合规动作，必须进例行流程。

## 5. 相关既有笔记（仓库内）

- [migrate-k8s-secret-to-gcp-secret-manged.md](../migrate-k8s-secret-to-gcp-secret-manged.md) — 本次需求的原始背景（官方 CSI 四步法）
- [17-gateway-listenerset-cert-source-and-secret-manager.md](17-gateway-listenerset-cert-source-and-secret-manager.md) — **入口（Gateway / ListenerSet）证书来源**能否走 GSM 的专项结论（v2，含更正清单）
- [18-gateway-listenerset-cert-source-and-secret-manager.md](18-gateway-listenerset-cert-source-and-secret-manager.md) — 17 号的**在线复核记录**（更正依据与原始核对口径；结论已并入 17 号 v2）
- [19-gateway-listenserset-gsm-switchover-guide.md](19-gateway-listenserset-gsm-switchover-guide.md) — **17 号路径 A 的可执行落地版**（issue #3）：怎么切、切完怎么验、有哪些坑；以及**硬约束下的判定**（K8s 不许落 Secret 材料 → 路径 A 出局与三条出路）
- [20-secret-only-key-semantics-and-violation-poc.md](20-secret-only-key-semantics-and-violation-poc.md) — **"K8s Secret 只是一个 key" 的语义澄清 + Violation POC 设计**（独立探索）：SPC 是纯指针、Secret Sync 造的是明文副本；五种判定口径 × 形态命中矩阵；**三臂 POC（副本 / 引用 / 引用式证伪）+ 可贴工单的证据表**
- [15-migration-assessment-framework.md](15-migration-assessment-framework.md) — **需求侧评估框架**（源 issue 原文合并）：迁移前要评估的思考点与 Requirements 清单
- [12-quick-start-two-paths.md](12-quick-start-two-paths.md) — **动手前速查**：两条路径的可复制命令 + 错误写法对照
- [gcp-secret-manage-rotate.md](../gcp-secret-manage-rotate.md) — 密钥轮换与 GKE Pod 生效机制
- [sa-secret-manage.md](../sa-secret-manage.md) — RT GSA / KSA 绑定与角色分配的既有规范
- [gke/gke-secret-manager.md](../../../compute/gke/gke-secret-manager.md) — GKE Secret Manager 集成深度分析（历史版本，字段名以本目录 05 号文档为准）
- [gke/workload-identify.md](../../../compute/gke/workload-identify.md) — KSA + Workload Identity annotation 脚本
- [migrate-gcp/migrate-secret-manage/](../../../migration/migrate-secret-manage/) — 早期"外部系统 → GSM"的迁移脚本（可复用 04-import 思路）
