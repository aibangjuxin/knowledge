# 06 · 安全与合规控制设计

> 目的：把"迁移完怎么证明我们合规"和"长期怎么不腐化"讲清楚。

---

## 1. 控制目标 → Google 原生能力映射

| 控制目标 | GSM / GKE 原生能力 | 落地动作 |
|----------|--------------------|----------|
| 密钥不落在 etcd | Secret Manager 存储 + CSI 挂载 | 全量迁移 |
| 最小权限 | IAM on secret 资源 + WI Federation principal | per-app KSA + per-secret secretAccessor |
| 密钥级访问审计 | Cloud Audit Logs **Data Access**（`AccessSecretVersion` = DATA_READ） | folder/org 层开启 Data Access 日志 |
| 变更可追溯 | Admin Activity logs（AddSecretVersion / SetIamPolicy = ADMIN_WRITE） | 默认开启，纳入告警 |
| 静态加密可控 | CMEK（Cloud KMS） | 生产 secret 启用 CMEK |
| 数据驻留 | Regional secrets + `constraints/gcp.resourceLocations` | 按合规要求选区域 |
| 生命周期 | 版本化、`disable`、延迟 `destroy`、rotation | 建立轮换 SOP |
| 防回流 | GKE Policy Controller / OPA Gatekeeper | 禁止创建 `kind: Secret` |
| 密钥暴露发现 | Security Health Analytics / SCC | 纳入日常扫描 |
| 备份与灾备 | GSM backup / restore | 季度演练 |

---

## 2. IAM 模型（推荐）

```mermaid
graph TD
  subgraph Cluster["GKE 集群"]
    KSA1["KSA: app-a-ksa"]
    KSA2["KSA: app-b-ksa"]
  end
  subgraph GSMProject["Secret Manager 项目"]
    S1["secret: app-a-password<br/>secretAccessor → KSA1"]
    S2["secret: app-b-api-key<br/>secretAccessor → KSA2"]
    S3["secret: shared-db-password<br/>secretAccessor → KSA1, KSA2"]
  end
  GRP["IAM Group: team-x-sm-group<br/>roles/secretmanager.secretVersionAdder<br/>(只加版本，不读值)"]
  ADM["平台管理员<br/>roles/secretmanager.admin<br/>(仅 on secret 资源)"]
  KSA1 --> S1
  KSA2 --> S2
  KSA1 --> S3
  KSA2 --> S3
  GRP -.->|"可加版本"| S3
  ADM -.->|"受控管理"| S1
```

**角色选择矩阵**

| 角色 | 用途 | 授予对象 | 注意 |
|------|------|----------|------|
| `roles/secretmanager.secretAccessor` | 读密钥值 | 运行时 KSA principal | 必须在**单个 secret** 上授予 |
| `roles/secretmanager.secretVersionAdder` | 只加新版本 | 发布流水线 / 运维组 | 不含读值权限 |
| `roles/secretmanager.secretVersionManager` | 版本的增删启停 | 密钥 Owner 组 | 不含读值 |
| `roles/secretmanager.viewer` | 只看元数据 | 审计人员 | 不含值 |
| `roles/secretmanager.admin` | 全量管理 | 极少数平台管理员 | 尽量下沉到 secret 资源级；避免给运行时身份 |

> 核心原则：**"能改"与"能读"分离**。轮换流水线用 `secretVersionAdder`，运行时用 `secretAccessor`。

---

## 3. 审计与可观测

### 3.1 必开：Data Access 日志

- `AccessSecretVersion` 属 **DATA_READ** → 产生 Data Access 审计日志。
- ⚠️ **Data Access 日志默认不开启**，必须显式配置（建议在 folder / org 层统一开，避免漏配）。
- 关键字段：`protoPayload.methodName`、`protoPayload.authenticationInfo.principalEmail`、`protoPayload.resourceName`、`protoPayload.requestMetadata.callerIp`。

### 3.2 事件通知

Secret Manager 支持 Event Notification → Pub/Sub，建议订阅：

| 事件 | 用途 |
|------|------|
| `SECRET_VERSION_ADDED` | 轮换感知 / 自动校验 |
| `SECRET_VERSION_DESTROYED` | 误删告警 |
| `SECRET_VERSION_ENABLED` / `DISABLED` | 退役流程 |
| `SECRET_DELETED` | 最高级别告警 |

### 3.3 看板建议

- 按 `principalEmail`（KSA）统计读取量 → 识别"谁在读密钥"。
- 按 secret 统计读取量 → 决定轮换优先级。
- 异常检测：同一 principal 在短时间内大量读取不同 secret → 疑似泄露。

---

## 4. 加密与数据保护

| 主题 | 建议 |
|------|------|
| CMEK | 生产环境启用；KMS key 与 secret 同项目；key rotation 周期 ≤ 90 天 |
| 区域化 | 有驻留要求 → regional secret + `constraints/gcp.resourceLocations` |
| 复制 | 默认 automatic；跨区域访问需评估 |
| 版本留存 | 保留最近 N 个版本；生产不设 expiration |
| 备份 | 关键 secret 开启 backup，季度 restore 演练 |

---

## 5. 防回流（准入控制）

### 5.1 准入策略（示例：OPA Gatekeeper）

```yaml
apiVersion: constraints.gatekeeper.sh/v1beta1
kind: K8sDenySecret
metadata:
  name: deny-kubernetes-secret
spec:
  enforcementAction: deny        # 先用 dryrun 观察，再切 deny
  match:
    kinds:
    - apiGroups: [""]
      kinds: ["Secret"]
  excludedNamespaces:
  - kube-system
  - kube-public
  - kube-node-lease
  parameters:
    allowedTypes: []             # 如需放行特定类型，在此列出
```

### 5.2 CI 侧拦截

- 在渲染/校验流水线里 grep `kind: Secret`，命中即失败。
- 对 chart 仓库做同样检查（`helm template` 输出扫描）。

### 5.3 豁免管理

任何豁免必须有：owner、理由、到期日、复核人。每月复核一次。

---

## 6. 证据包（提交给安全/合规）

> 目的：让 reviewer 在不接触明文的前提下判断"是否真的迁移完成"。

| # | 证据 | 生成方式 |
|---|------|----------|
| E1 | 集群内 K8s Secret 清单（剩余项 + 每项的处置说明） | `scripts/03-verify-migration.sh` |
| E2 | 迁移前后数量对比 | Wave 0 基线 vs Wave 4 结果 |
| E3 | GSM secret 清单（含 label：app / env / owner / 敏感度） | `gcloud secrets list --format=json` |
| E4 | IAM 绑定审计（谁被授予了什么） | `gcloud secrets get-iam-policy` 逐个 |
| E5 | 审计日志样本（证明密钥级读取可追溯） | `gcloud logging read '...AccessSecretVersion'` |
| E6 | 准入策略 enforce 配置与 dryrun 报告 | Gatekeeper audit report |
| E7 | 轮换演练记录（含时间戳与生效证据） | 演练报告 + 审计日志 |
| E8 | 残留/豁免清单（SecretSync 过渡项 + 退出计划 + 责任人） | 迁移台账 |
| E9 | 架构与 ADR 评审记录 | 本目录 02 号文档 |
| E10 | 应急与回滚 Runbook（含演练 RTO） | 本目录 05 号文档 + 演练记录 |

**提交话术模板**

> 截至 `<日期>`，集群 `<cluster>` 中承载敏感值的 Kubernetes Secret 已从 `N1` 个降至 `N2` 个（剩余 `M` 个为 `<类型：SA token / SecretSync 过渡 / 豁免>`）。
> 全部敏感密钥已迁移至 Google Secret Manager，采用 GKE Secret Manager add-on（`secrets-store-gke.csi.k8s.io`）以只读文件挂载，
> 权限按 KSA principal 在单个 secret 粒度授予 `roles/secretmanager.secretAccessor`，
> 密钥读取行为可通过 Cloud Audit Logs（Data Access / `AccessSecretVersion`）追溯。
> 准入策略已 enforce，从源头阻断新增 Kubernetes Secret。剩余项的退出计划见附件 E8。

---

## 7. 长期机制（迁移之后）

| 机制 | 频率 | Owner |
|------|------|-------|
| 密钥轮换（按敏感度分级） | 30/60/90 天 | 密钥 Owner |
| 版本治理（清理旧版本） | 季度 | 平台团队 |
| IAM 过宽复查（IAM Recommender） | 月度 | 安全团队 |
| Data Access 日志可用性检查 | 月度 | 平台团队 |
| 准入策略豁免复核 | 月度 | 平台团队 |
| 灾备 restore 演练 | 季度 | 平台团队 |
| 新应用接入检查（CI 拦截新 `kind: Secret`） | 持续 | CI owner |

