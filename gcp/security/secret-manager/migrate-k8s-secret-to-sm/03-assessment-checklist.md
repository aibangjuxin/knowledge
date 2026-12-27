# 03 · 评估清单：迁移前必须盘清与决策的 14 类事项

> 目的：回答"对于这种场景我需要考虑和评估什么"。每一项都给出**要查什么、怎么查、判定标准**。
> 执行工具：[scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh)。

---

## 0. 评估总览

```mermaid
mindmap
  root((迁移评估))
    1 平台前提
      GKE版本
      WI Federation
      节点池metadata server
      Autopilot/Standard
      出网与VPC-SC
    2 密钥资产盘点
      Secret对象
      key拆分
      敏感度分级
      归属团队
    3 消费方式
      env/envFrom
      volume
      initContainer
      SDK直读
      Operator/CRD
    4 身份与授权
      KSA粒度
      principal URI
      最小权限
      跨项目
    5 生命周期
      轮换SLA
      版本固定策略
      延迟销毁
      过期策略
    6 可观测与审计
      Data Access日志
      Event Notification
      SHA/SCC
    7 合规
      CMEK
      区域化
      数据驻留
      证据包
    8 交付与运维
      GitOps
      准入策略
      回滚
      配额/惊群
```

---

## 1. 平台前提（集群能不能用）

| 检查项 | 怎么查 | 判定标准 |
|--------|--------|----------|
| GKE 版本 | `gcloud container clusters describe CLUSTER --location LOC --format="value(currentMasterVersion)"` | ≥ `1.32.2-gke.1059000`（要自动轮换）；≥ `1.27.14-gke.1042001`（仅挂载） |
| add-on 状态 | `gcloud container clusters describe ... | grep secretManagerConfig -A 4` | 期望看到 enabled: true 与 rotation 配置 |
| WI Federation | `gcloud container clusters describe ... --format="value(workloadIdentityConfig.workloadPool)"` | 非空；Standard 需 `--workload-pool=PROJECT_ID.svc.id.goog` |
| 节点池 metadata server | `kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.labels.iam\.gke\.io/gke-metadata-server-enabled}{"\n"}{end}'` | Standard 集群需要 true 的节点池承载 Pod |
| 集群类型 | Standard / Autopilot | 决定是否加 nodeSelector（Autopilot 加了会被拒） |
| 节点 OS | `kubectl get nodes -o wide` | Windows 节点不支持 add-on（约束 C5） |
| 出网可达性 | 节点上访问 `https://secretmanager.googleapis.com/` | 私有集群需 PSC/Cloud NAT/代理；GKE ≥1.35.5 支持 HTTP/HTTPS 代理 |
| VPC-SC perimeter | `gcloud access-context-manager policies list` | 集群与 GSM 需在同一 perimeter，否则 CSI 拉取触发 ingress/egress violation |

## 2. 密钥资产盘点（迁什么）

| 检查项 | 怎么查 | 判定标准 |
|--------|--------|----------|
| Secret 对象清单 | `kubectl get secrets -A` | 排除 SA token / docker-registry 等系统对象 |
| 每个 Secret 的 key 列表 | `kubectl get secret X -n NS -o jsonpath='{.data}' | jq keys` | **一个对象多 key 必须拆分**（ADR-5） |
| 消费方（谁在用） | [scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh)：扫 env / envFrom / volumes / projected / imagePullSecrets | 得到 `namespace/工作负载 → secret key` 矩阵 |
| 敏感度分级 | 人工标注：口令 / 证书私钥 / API Key / 签名密钥 / 仅配置 | 决定是否必须走方案 C（SDK 直读） |
| 归属团队与联系人 | 从 metadata label/annotation 找 owner | 无 owner 的 Secret 列入"待认领"，先补齐再迁 |
| 是否公共/共享 Secret | 多 namespace 引用同一个 Secret | 共享 Secret 是权限放大重灾区，需拆成 per-app |
| **Secret 类型分流** | 按类型分类：Opaque / kubernetes.io/tls / dockerconfigjson / SA token / helm release | 见 [10-discovery-and-triage.md](10-discovery-and-triage.md) §1 的处置矩阵（不同类型处置路径完全不同） |
| **敏感度分级** | L0~L3，决定轮换 SLA 与目标方案 | 见 [10-discovery-and-triage.md](10-discovery-and-triage.md) §2 |
| **Violation 命中定位** | 命中的规则 ID + 命中对象 + 判定口径 | 见 [10-discovery-and-triage.md](10-discovery-and-triage.md) §3（脚本 09 输出 violation-hits.csv） |
| ConfigMap 混淆排查 | ConfigMap 里的敏感值 / Secret 里的普通配置 | 双向扫；配置类应迁回 ConfigMap，它们不是密钥 |

## 3. 消费方式评估（能不能不改代码）

| 消费方式 | 迁移难度 | 处理路径 |
|----------|---------|----------|
| `volumes.secret` → 文件 | 低 | 直接换 CSI 卷，路径保持不变 → **首选** |
| `env.valueFrom.secretKeyRef` | 高 | 应用改成读文件，或走方案 C；改造前可用方案 B 过渡 |
| `envFrom.secretRef` | 高 | 同上；且一个 Secret 多 key 会全部进 env |
| initContainer 读取后写文件 | 中 | initContainer 也要挂 CSI 卷；它本身也要 WI 权限 |
| 应用已用 GSM SDK | 无 | 把 WI 主体从 GSA 换成 KSA principal，检查 IAM |
| Operator/CRD 引用 Secret（Cert-Manager/ESO 等） | 高 | 这些控制器**自己会创建 K8s Secret**，属"另一类违规"，需与安全团队单独对齐口径 |
| Helm chart 的 values.yaml 内嵌 secret | 中 | 改造 chart，改为 SPC 引用 |

> 判断题：**这个应用能在启动后重读文件吗？** 不能 → 轮换必须靠重启 Pod，SLA 要写清楚。

## 4. 身份与授权评估（谁能读）

| 检查项 | 要点 |
|--------|------|
| KSA 粒度 | 是否 per-app/namespace 独立 KSA？共用 KSA 会让所有 Pod 共享同一批 secret 权限 |
| principal URI 正确性 | `principal://iam.googleapis.com/projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/<PROJECT_ID>.svc.id.goog/subject/ns/<NS>/sa/<KSA>` —— **注意是 project number 不是 project id** |
| 授权粒度 | 在**单个 Secret** 上授予 `roles/secretmanager.secretAccessor`，不要在项目级授予 |
| 越权检查 | IAM Recommender / `gcloud asset` 找过宽绑定；检查残留 `deleted:serviceAccount:...` 条目 |
| 跨项目 | Secret 在 A 项目、集群在 B 项目 → 跨项目 principal + 目标项目 IAM；quota 按项目计 |
| GSA 遗留 | 迁移后是否还需要 GSA key？目标是"零 key 文件" |
| 角色选择 | 读值 = `secretmanager.secretAccessor`；加版本 = `secretmanager.secretVersionAdder`（最小）；**不要**给运行时 `admin`/`editor` |

## 5. 生命周期评估（轮换与退役）

| 检查项 | 要点 |
|--------|------|
| 轮换频率 | 每个 secret 的轮换周期（90 天？30 天？随发版？）→ 决定 CSI rotation interval |
| 版本引用策略 | 官方 best practice：**引用具体版本号**而不是 latest；SPC 写 `versions/1`，轮换时改 SPC 并滚动发布 |
| 自动轮换 vs 手动 | 自动轮换（`--enable-secret-manager-rotation`）周期性拉最新版本并更新挂载文件；需确认应用重读 |
| 延迟销毁 | 删除前先 `disable` 版本，观察一周再 `destroy`（官方建议） |
| 过期策略 | 生产 secret 不要设 expiration（误删即事故）；临时环境才用 |
| 版本治理 | 定期清理旧版本，控制成本与暴露面 |

## 6. 可观测与审计评估（能不能证明合规）

| 检查项 | 要点 |
|--------|------|
| Data Access 日志 | `AccessSecretVersion` 是 **DATA_READ** 权限 → 产生 Data Access 审计日志，但**必须显式开启**（默认关闭！） |
| 开启范围 | 在 **folder / org 层**开启，避免逐个项目遗漏 |
| 日志字段 | `protoPayload.authenticationInfo.principalEmail`、`resourceName`、`methodName` |
| Event Notification | Pub/Sub 订阅 secret 版本新增/销毁事件，接入 SOC 告警 |
| Security Health Analytics | Secret Manager 的 SHA / SCC 发现暴露的密钥 |
| 自建看板 | 按 namespace / 应用 / secret 维度统计"谁在读密钥"，用于轮换优先级排序 |

## 7. 合规与数据保护评估

| 检查项 | 要点 |
|--------|------|
| CMEK | 生产级密钥建议用 CMEK，见 [06-security-compliance.md](06-security-compliance.md) |
| 区域化 | 有数据驻留要求时用 **regional secrets**（GKE 1.27+ 支持挂载区域 secret） |
| 复制策略 | 默认自动复制；跨区域访问需评估延迟与合规 |
| 备份恢复 | GSM 支持 backup/restore，用于灾备演练 |
| 组织策略 | `constraints/gcp.resourceLocations` 限制 secret 位置；`constraints/iam.allowedPolicyMemberDomains` 限制可被授权成员类型 |

## 8. 多集群 / 多环境评估

| 检查项 | 要点 |
|--------|------|
| 集群清单 | 哪些集群在范围内（dev/staging/prod/其他区域） |
| 每集群 GKE 版本 | Secret Sync 需要 ≥1.33，逐集群核对 |
| 跨集群共享密钥 | 同一 secret 被多集群消费 → 授权给多个 KSA principal，注意配额与审计归因 |
| Fleet 场景 | GKE fleet + Fleet Workload Identity 可简化多集群身份 |


## 9. 交付流水线评估

| 检查项 | 要点 |
|--------|------|
| K8s 清单归属 | Argo CD / Helm / Kustomize / 手工？迁移改动必须走同一条流水线，否则会被回滚覆盖 |
| SPC 存放位置 | 建议与 Deployment 同目录（或单独 secrets/ 目录），随 Git 管理 |
| 流水线权限 | CI 身份需能创建 SPC（不敏感），但**不应**有 GSM 写权限 |
| 环境差异 | dev/staging/prod 用不同 SPC（不同 secret 名/版本），不要共用 |
| 密钥写入流水线 | 谁在写 GSM 版本、用什么身份、值从哪来 | 见 [11-cicd-and-secret-sync-pipeline.md](11-cicd-and-secret-sync-pipeline.md)：写入方与读取方权限必须分离 |
| 命名与层级 | Secret ID 命名模板、项目级 vs 文件夹级 | 见 [adr/ADR-003](adr/ADR-003-secret-granularity-and-versioning.md) §4.5 |

## 10. 准入与防回流评估（如何防止又建 K8s Secret）

- GKE Policy Controller 或 OPA Gatekeeper：拒绝创建 `Secret` 类型资源（仓库已有 [../../../OPA-Gatekeeper/](../../../../OPA-Gatekeeper/) 积累）。
- 先 `audit` / `dryrun` 跑一段时间产出违规清单，再切 `enforce`。
- 豁免名单（exceptions）要登记 owner 与到期时间，避免变成永久漏洞。
- Git 侧 CI 检查：渲染结果里出现 `kind: Secret` 直接失败。

## 11. 性能与配额评估

| 指标 | 限制 | 评估要点 |
|------|------|----------|
| Payload 大小 | 64 KiB / 版本 | 大证书包、大 JSON 配置要拆或改走其他存储 |
| Access 配额 | 90,000 次/分钟 / 项目 | 全量滚动发布 = Pod 数 × 密钥数 的瞬时调用；大集群分批 + 提配额 |
| AddSecretVersion | 全局 secret：2 qps / 120 qpm（每 secret）；区域 secret：80 qps / 4800 qpm | 批量轮换要限速 |
| Read / Write 配额 | 600 次/分钟 / 项目 | 批量改 IAM 时注意 |

## 12. 应用改造评估（最难的一块）

| 能力 | 怎么确认 | 缺失时的影响 |
|------|----------|--------------|
| 支持读文件（Spring `spring.config.import`、.env 文件、`${FILE}` 模板） | 看配置代码/文档 | 只能走方案 C 或方案 B |
| 支持热加载（重读文件而不重启） | 框架是否支持 watch/reload | 轮换需重启 Pod，SLA 要写清楚 |
| env → 文件 改造量 | 数 `os.environ` / `process.env` 引用点 | 决定排期与风险 |
| 证书类（`tls.crt` / `tls.key`） | 是否要求 `kubernetes.io/tls` 类型 | CSI 挂载是普通文件，应用要能接受 PEM 路径 |

## 13. 测试与回滚评估

| 检查项 | 要点 |
|--------|------|
| 影子验证 | 先建 SPC + 挂载（不动业务），用临时 Pod 验证文件内容与热更新 |
| 回滚路径 | 保留原 K8s Secret 一段时间；Deployment 改回 `secret` 卷即可回退（**前提：Secret 未删**） |
| 回滚演练 | 试点必须演练一次"改 CSI 卷失败 → 立即回退" |
| 数据校验 | 迁移前后对同一密钥做**哈希比对**（不要打印明文！） |

## 14. 组织与流程评估

| 检查项 | 要点 |
|--------|------|
| 准入流程 | 新建 secret 必须走现有 SMS onboarding（见 [onboarding.md](../onboarding.md)、[sa-secret-manage.md](../sa-secret-manage.md)） |
| 责任人 | 每个 secret 一个 owner；无主 secret 冻结并清理 |
| 值班 | CSI 挂载失败 / 密钥不可读 的应急 Runbook |
| 成本 | GSM 按版本数计费，版本治理纳入常规运维 |
| 培训 | 应用团队需知道"为什么不能再用 env"以及新的申请路径 |

## 14.1 CVE 轴评估（**与 §1~§13 并行，不可省略**）

> 完整映射见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md)。
> 原则：**Violation 轴与 CVE 轴并行推进、各自独立举证**。迁移关闭前者，CVE 靠升级关闭。

| 检查项 | 怎么查 | 判定标准 |
|--------|--------|---------|
| **GCP-2025-006**（CSI Provider SA token 泄露） | `scripts/10-cve-exposure-check.sh`；节点池版本 `gcloud container node-pools list` | 节点池 ≥ 各分支修复版（1.27.16 / 1.28.15 / 1.29.11 / 1.30.6 / 1.31.1 及以后）；无 SPC 使用 `nodePublishSecretRef` |
| **CVE-2023-2878**（CSI driver 日志泄露 token） | `kubectl get csidriver secrets-store.csi.k8s.io -o jsonpath='{.spec.tokenRequests}'` + 驱动日志级别 | 自建驱动 ≥ 1.3.3 **且** 日志级别 ≤ 1；用托管 add-on 则由 Google 负责 |
| **CVE-2025-7445**（sync-controller 日志泄露 token） | `kubectl get deploy -A \| grep secrets-store-sync-controller` | 无自建 sync-controller；若有则 ≥ v0.0.2 |
| **CVE-2024-3177**（绕过 mountable secrets 策略） | 查 `enforce-mountable-secrets` 注解 + env/envFrom 残留 | 迁移后 env 残留为 0（**消除利用前提**）；正式修复仍需升级 kube-apiserver |
| **CVE-2020-856x 类**（密钥泄漏到组件日志） | 组件日志级别 + 日志关键字扫描 | 组件版本已修复；CSI 驱动日志中无 token 关键字 |
| **ingress-nginx 系列**（Secret 跨 ns 读取） | `kubectl get deploy -A \| grep ingress-nginx` | 组件已升级；TLS 类 Secret 残留登记进 E8 |
| **GKE 版本 → 安全补丁水位** | 对照 [Secret Manager GKE integration release notes](https://docs.cloud.google.com/secret-manager/docs/gke-release-notes) 的 Security patches | 集群版本 ≥ 最近一个含安全补丁的版本；并纳入季度升级 SLA |
| 整改要求里的 CVE 原文 | 向安全团队索取 CVE ID 与判定口径 | **书面确认**是"对象存在"还是"可被未授权读取"，还是具体 CVE（见 [13 号文档](13-cve-and-bulletin-mapping.md) §0） |

> ⚠️ **不要把"迁移完成"写成"已修复 CVE"**。正确表述见 [13 号文档](13-cve-and-bulletin-mapping.md) §5 的话术模板。


---

## 15. 评估结论模板（每个应用一行）

| 字段 | 取值 |
|------|------|
| 应用 / 命名空间 | |
| 消费方式 | env / envFrom / volume / initContainer / SDK |
| Secret 数（拆分后） | |
| 敏感度 | 高 / 中 / 低 |
| 目标方案 | A(CSI) / B(Sync 过渡) / C(SDK) |
| 应用是否支持重读文件 | 是 / 否 |
| 改造工作量 | 人日 |
| KSA 是否独立 | 是 / 否（需整改） |
| 是否跨项目 | 是 / 否 |
| 轮换 SLA | |
| 迁移批次 | Wave 1 / 2 / 3 |
| 风险等级 | 高 / 中 / 低 |
| Owner | |

