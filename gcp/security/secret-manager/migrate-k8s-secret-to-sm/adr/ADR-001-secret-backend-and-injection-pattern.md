# ADR-001 · 密钥存储后端与注入模式

| 项 | 内容 |
|----|------|
| **状态** | `Draft` |
| **日期** | 2026-06 |
| **决策人（Deciders）** | 平台架构负责人、安全负责人、目标应用团队负责人 |
| **必审人（Reviewers）** | 合规、SRE、IAM 管理员 |
| **关联** | [../01-context-and-scope.md](../01-context-and-scope.md)、[../02-architecture-options.md](../02-architecture-options.md)、[../06-security-compliance.md](../06-security-compliance.md) |
| **相关 ADR** | [ADR-002](ADR-002-identity-model.md)、[ADR-003](ADR-003-secret-granularity-and-versioning.md)、[ADR-004](ADR-004-secret-sync-transitional-bridge.md)、[ADR-005](ADR-005-admission-control-and-prevention.md)、[ADR-006](ADR-006-rotation-and-application-readiness.md) |

---

## 1. Context（背景）

### 1.1 问题陈述

GKE 集群中大量敏感配置以**原生 Kubernetes Secret** 存放并注入到 Pod（`env` / `envFrom` / `volumes.secret` / `projected`）。
在高安全性平台基线下被判定为 violation。

### 1.2 violation 的本质

问题不在"某个 YAML 写法"，而在**密钥物料与访问控制的管理面缺失**：

| 缺失的能力 | 原生 K8s Secret 的现状 | GSM 提供的对应能力 |
|-----------|---------------------|-------------------|
| 存储边界 | 落在 control plane 的 etcd | Google 托管的 KMS 信封加密，支持 CMEK |
| 访问粒度 | RBAC 到 namespace | IAM 到**单个 secret**，可再叠 IAM Conditions |
| 读取审计 | 只有 API server audit log，**看不到"谁读了密钥值"** | `AccessSecretVersion` = DATA_READ → Data Access 审计日志 |
| 生命周期 | 无版本、无轮换、无延迟销毁 | 版本化 + `disable` + 延迟 `destroy` + 轮换 |
| 区域化 | 无 | Regional secrets + 复制策略 |
| 防回流 | 无（谁都能建 Secret） | 准入策略 + 组织策略可拦截 |

### 1.3 官方最佳实践的取向

Secret Manager 官方 best practice 明确建议：

- **避免**通过文件系统或环境变量把密钥传给应用（目录遍历漏洞会放大为密钥泄露；env 易出现在 debug 端点、依赖日志、`/proc`）。
- 若确实要把密钥同步到**另一个数据存储**（例如 K8s Secret），必须先评估该存储的：访问控制是否被放大、访问是否可审计、静态加密与区域化是否达标。

> 推论：把"Secret Manager → K8s Secret"当作最终形态，**不满足**"用 GSM 提升密钥治理"的目的；只有把密钥直接以 CSI 卷挂载（或应用直读）才能真正闭环。

---

## 2. Decision Drivers（决策维度）

| # | 维度 | 判定问题 | 权重 |
|---|------|----------|------|
| D1 | 是否关闭 violation | 迁移后集群里是否还存在承载敏感值的 K8s Secret 对象？ | 致命（一票否决） |
| D2 | 密钥级可审计 | 能否定位"哪个身份、什么时候、读了哪个 secret 的哪个版本"？ | 致命 |
| D3 | 应用改造成本 | 能否不改业务代码完成迁移？ | 高 |
| D4 | 轮换能力 | 密钥更新后能否在约定 SLA 内生效，且不需全量重启？ | 高 |
| D5 | 密钥暴露面 | 密钥落地形态是"文件 / env / 仅内存"？ | 高 |
| D6 | 平台支持与运维成本 | 是否 Google 官方支持？谁负责升级与补丁？ | 中 |
| D7 | 兼容与增量迁移 | 能否与存量方案并存、逐个应用切换、零停机？ | 中 |
| D8 | 版本与配额约束 | 是否受 GKE 版本、payload 64KiB、access 配额限制？ | 中 |

---

## 3. Options Considered（候选方案）

### 3.1 方案总表

| 维度 | **A. GKE 托管 add-on（CSI 文件挂载）** | **B. Secret Sync** | **C. 应用内 SDK 直读** | **D. 自建开源 CSI / ESO** |
|------|-----------------------------------|--------------------|------------------|------------------------|
| D1 关闭 violation | ✅ 不产生任何 K8s Secret 对象 | ❌ **会产生**原生 Secret 对象 | ✅ | ✅ |
| D2 密钥级可审计 | ✅ CSI 用 Pod 的 WI 身份调 `AccessSecretVersion` | ⚠️ 读的是 K8s Secret，审计点在 K8s 侧 | ✅ 直接调 GSM API | ✅ |
| D3 应用改造 | ✅ 零代码改造（只改 Deployment） | ✅ 零代码改造 | ❌ 需改代码 | ✅ |
| D4 轮换 | ✅ 自动轮换原地更新文件（≥1.32.2-gke.1059000），应用重读即生效 | ⚠️ K8s Secret 会被更新，但 env 型应用仍需重启 | ⚠️ 取决于实现 | ✅ |
| D5 暴露面 | ⚠️ 落文件（容器内只读） | ❌ 仍是 env | ✅ 仅内存 | ⚠️ 落文件 |
| D6 支持 | ✅ Google 托管，Standard/Autopilot 均支持 | ✅ Google 托管（GKE ≥1.33） | ✅ 官方客户端库 | ❌ 自维护 DaemonSet + provider |
| D7 并存/增量 | ✅ 与存量开源 CSI 可并存，逐个应用切换 | ✅ | ✅ | ✅ |
| D8 约束 | 需 GKE ≥1.27.14-gke.1042001；不支持 Windows 节点 | 需 GKE ≥1.33、gcloud ≥378 | 无集群版本要求 | 无 |

### 3.2 方案 A：GKE Secret Manager add-on —— 采用

**机制**：GKE 托管的 CSI Driver（`secrets-store-gke.csi.k8s.io`，provider `gke`）在节点上以 Pod 的 Workload Identity 身份调用 GSM `AccessSecretVersion`，把密钥写入容器内只读文件。

**为什么选它**

1. **唯一同时满足 D1~D7 的方案**：不产生 K8s Secret 对象 + 零代码改造 + 可自动轮换 + Google 托管。
2. **官方定位**：Google 明确说明"能用 add-on 就用 add-on，因为它比同步到 K8s Secret 更安全"。
3. **可增量迁移**：托管 add-on 与存量开源 CSI Driver 可在同一集群并存，按应用/命名空间逐个切换，无需停机。
4. **迁移成本低**：不触碰应用代码，只改 `volumes`/`volumeMounts` 与新增一个 `SecretProviderClass`。

**已知代价**

- 密钥以文件形式落在容器文件系统 → 与官方 best practice "不要用文件传递密钥"存在张力。
  - 缓解：容器内 `readOnly: true` + 独立只读挂载路径 + 不打印内容 + 应用读入内存后不写回 env。
  - 对极高敏感度密钥（签名主密钥、加密主密钥）改用方案 C。
- 需 GKE ≥ `1.27.14-gke.1042001`；自动轮换需 ≥ `1.32.2-gke.1059000`。
- 不支持 Windows 节点 → Windows 节点池上的应用单独评估（通常这类应用本身就不在迁移范围内，需登记豁免）。

### 3.3 方案 B：Secret Sync —— 降级为过渡桥梁（详见 [ADR-004](ADR-004-secret-sync-transitional-bridge.md)）

`SecretSync`（`secret-sync.gke.io/v1`）由控制器把 GSM 内容同步成**原生 K8s Secret 对象**，Pod 继续按老方式用 env 消费。

- **致命问题**：集群里依然存在 K8s Secret 对象 → **不满足 D1**，不能作为最终形态。
- **正确用法**：仅用于①短期内无法改造的 env 型应用；②必须通过 K8s Secret API 读取的 Operator 场景。
- **强制约束**：必须登记退出计划与截止日期，且在证据包中**单列**，不计入 violation 关闭范围。

### 3.4 方案 C：应用内 SDK 直读 —— 保留用于强合规场景

应用用官方客户端库在运行时调 GSM API，凭据来自 GKE metadata server（WI Federation）。

- **优势**：密钥只在内存（D5 最优），审计最直接。
- **代价**：需改代码（D3 最差），密钥可能进堆 dump / 日志，需代码侧自律。
- **定位**：核心交易链路、强审计要求、密钥需被程序动态使用（签发 token、加密数据）的场景。

### 3.5 方案 D：自建开源 CSI / External Secrets Operator —— 不采用

- 与 GKE 托管 add-on 功能重叠，却要自行承担 DaemonSet 升级、provider 插件维护、审计等运维成本。
- Google 提供托管 add-on 正是为了替代它。
- **存量兼容**：若集群已部署开源 `secrets-store.csi.k8s.io` + `gcp` provider，按官方"从开源 CSI 迁移"指引**原地迁移**到托管 add-on（改 `provider: gcp` → `provider: gke`，改 driver 名），两者可并存。

---

## 4. Decision（决定）

### 4.1 正式决策

1. **唯一密钥存储后端 = Google Secret Manager**。禁止在 GKE 集群内新建承载敏感值的原生 Kubernetes Secret。
2. **默认注入模式 = 方案 A（GKE 托管 Secret Manager add-on，CSI 文件挂载）**，driver `secrets-store-gke.csi.k8s.io`，provider `gke`。
3. **强合规/动态使用场景 = 方案 C（应用内 SDK 直读）**。
4. **方案 B（Secret Sync）仅作过渡桥梁**，需登记退出计划，不计入 violation 关闭证据（见 [ADR-004](ADR-004-secret-sync-transitional-bridge.md)）。
5. **不新引入方案 D**；存量 D 原地迁移到 A。

### 4.2 决策分层

```mermaid
graph TB
  START["应用需要密钥"] --> Q1{"应用能读文件吗？"}
  Q1 -->|"是"| Q2{"密钥需要程序动态使用吗？"}
  Q2 -->|"否"| A["方案 A: CSI 文件挂载<br/>主路径"]
  Q2 -->|"是 (签名/加密主密钥)"| C["方案 C: SDK 直读<br/>仅在内存"]
  Q1 -->|"否 (必须 env)"| B["方案 B: Secret Sync<br/>过渡 + 退出计划"]
  B -.->|"改造完成后"| A
```

### 4.3 强制技术约定

| # | 约定 | 理由 |
|---|------|------|
| C-1 | SPC 必须 `provider: gke`；Pod 卷必须 `driver: secrets-store-gke.csi.k8s.io` | 从开源 CSI 迁移时这两个字段必须同时改 |
| C-2 | Standard 集群 Pod 必须带 `nodeSelector: iam.gke.io/gke-metadata-server-enabled: "true"`；**Autopilot 禁止加**（API server 会拒绝） | 保证节点能取到 WI token |
| C-3 | SPC 中 `resourceName` 指向的 secret 版本必须与集群**同区域** | 跨区域拉取失败 |
| C-4 | 挂载一律 `readOnly: true`，独立路径（如 `/var/secrets`），不与业务目录混用 | 降低泄露面 |
| C-5 | 应用读入内存/配置结构后**不得再写回 env**；CI 日志、启动脚本不得打印密钥 | 避免把 env 泄露面重新引入 |
| C-6 | 校验一律用长度/哈希，**禁止在脚本或日志中回显明文** | 防止迁移过程本身泄露 |
| C-7 | 存量 K8s Secret 在推广期内保留 ≥ 4 周不删，作为回滚路径 | 回滚可用性 |
| C-8 | 全部通过 GitOps（Argo CD / Helm / Kustomize）承载，手工 `kubectl apply` 仅限验证 | 防止被下次同步覆盖 |

---

## 5. Compliance Impact（对 violation 的影响）

| Exit Criteria | 本决策如何满足 | 证据 |
|---------------|---------------|------|
| 1. 零 K8s Secret 物料 | 方案 A/C 不产生 K8s Secret 对象；准入策略禁止新建 | E1（残留清单）、E6（准入策略） |
| 2. 零明文传播 | C-5 + C-6 + 不再用 env 注入 | E1（env 残留项为 0） |
| 3. 密钥级访问审计 | CSI 用 Pod 的 WI 身份调用 `AccessSecretVersion`（DATA_READ），可在 Cloud Audit Logs 定位 | E5（审计日志样本） |
| 4. 可轮换 | 自动轮换 + 应用重读文件（见 [ADR-006](ADR-006-rotation-and-application-readiness.md)） | E7（轮换演练记录） |
| 5. 可防回流 | 准入策略 enforce + CI 拦截（见 [ADR-005](ADR-005-admission-control-and-prevention.md)） | E6 |

**残余风险与处置**：方案 B 过渡项、Operator 自建 Secret、Windows 节点应用、无 owner 的孤儿 Secret —— 全部登记在证据包 E8（残留/豁免清单），带 owner 与到期日。

---

## 6. Consequences（后果）

### 6.1 Positive

- violation 的根因（缺管理面）被真正解决，而不是把违规换个写法。
- 密钥读取可逐条审计到 KSA 主体，满足密钥级审计要求。
- 轮换不再需要"重建 Secret + 重启所有消费者"。
- 引入 CMEK、区域化、版本化、延迟销毁、备份恢复等 GSM 能力。
- 存量应用可零改造迁移（文件型），试点成本低。

### 6.2 Negative（必须承担）

- 应用侧仍需改造：从 `env` 改为读文件（这是**关键路径**，不是平台建设）。
- 密钥以文件形式存在于容器内，弱于"仅内存"。
- 需要一次集群版本核查/升级（≥1.32.2-gke.1059000 才自动轮换）。
- 需要开启 Data Access 日志，会带来日志量与成本上升。

### 6.3 Neutral

- K8s 侧仍需要 `SecretProviderClass` 这样的声明式对象 —— 但它**不含任何密钥值**，与 `Secret` 有本质区别。
- Secret Sync 功能仍会保留在集群上（过渡期需要），但需治理台账。

### 6.4 Risks（对应 [../07-risk-register.md](../07-risk-register.md)）

| 风险 | 缓解 |
|------|------|
| R2 应用不支持读文件 | Wave 0 量化 env 占比；env 型走过渡方案并登记退出计划 |
| R3 应用只启动读一次 | 试点即验证热更新；不达标者写进"轮换需重启"SLA |
| R4 挂载失败导致发布事故 | `maxUnavailable: 0` + 灰度 + 旧 Secret 保留 + `rollout undo` |
| R8/R9 出网与 VPC-SC | Wave 1 验证节点出网、核对 perimeter |
| R11 回流 | 准入策略 enforce + CI 拦截 |
| R19 审计未开启 | Gate 1 强制检查可查到一条 `AccessSecretVersion` |

---

## 7. Validation Plan（如何验证这个决策成立）

| 验证项 | 方法 | 通过标准 |
|--------|------|----------|
| V1 无 K8s Secret 物料 | `scripts/03-verify-migration.sh` | 残留数 = 0（豁免项单列） |
| V2 CSI 挂载可用 | probe Pod 检查文件存在/权限/大小 | 与 GSM 版本一致（哈希比对） |
| V3 轮换免重启 | GSM 加版本 → 等 rotation interval → 查容器内文件与 restartCount | 文件已更新且 `restartCount` 不变 |
| V4 可审计 | `gcloud logging read '...AccessSecretVersion'` | 能查到含 KSA 主体与 secret 版本的记录 |
| V5 回滚可用 | 故意破坏 SPC → 观察失败 → `rollout undo` | 业务在约定 RTO 内恢复 |
| V6 防回流生效 | 准入策略 enforce 后尝试创建 Secret | 被拒绝 |

---

## 8. Revisit Triggers（重新评审的触发条件）

出现以下任一情况，必须重新评审本 ADR：

1. Google 改变 add-on 的 driver/provider 命名、版本要求或 CSI 契约。
2. 出现官方推荐的新注入模式（例如内存态密钥分发）。
3. 集群版本策略调整导致无法满足最低版本要求。
4. 业务提出"密钥必须不出现在文件系统中"的硬性要求（→ 扩大方案 C 的适用范围）。
5. 违规口径变化（例如允许 SecretSync 计入关闭范围）。
6. 日志成本或配额成为瓶颈（→ 引入缓存/分级采样策略）。

---

## 9. 评审记录

| 角色 | 姓名 | 意见 | 日期 |
|------|------|------|------|
| 平台架构负责人 | | | |
| 安全负责人 | | | |
| 合规 | | | |
| SRE | | | |
| IAM 管理员 | | | |
| 应用团队代表 | | | |
