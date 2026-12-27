# 10 · 现状盘点与 Violation 命中定位（Discovery 深化）

> 目的：把"迁什么"这个问题回答完整——**不仅要列出 Secret，还要说清类型、敏感度、命中了哪条规则、谁来认领**。
> 上游：[03-assessment-checklist.md](03-assessment-checklist.md)（评估清单）｜下游：[04-implementation-plan.md](04-implementation-plan.md) Wave 0。
> 工具：[scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh)、[scripts/09-violation-triage.sh](scripts/09-violation-triage.sh)。

---

## 0. Discovery 要回答的四个问题

| # | 问题 | 产出 | 缺失后果 |
|---|------|------|----------|
| Q1 | **有什么** | Secret 对象清单 × 类型 × key × 敏感度 | 迁完还有残留 → violation 关不掉 |
| Q2 | **谁在用** | `namespace/工作负载/容器 → secret.key` 矩阵 | 改了 Deployment 应用起不来 |
| Q3 | **命中了什么** | 命中的规则 ID + 命中对象 + 判定口径 | 不知道改哪条才叫"关闭 violation" |
| Q4 | **谁负责** | owner / 联系人 / 改造工作量 | 无人认领 → 永远迁不完 |

> ⚠️ 最容易被跳过的是 **Q3**。没有命中清单，就无法证明"迁移完成 = violation 关闭"。

---

## 1. Secret 类型分类与处置矩阵

盘点时**先按类型分流**，不同类型的处置路径完全不同，不要一把梭。

| 类型 | 典型 key | 纳入本次迁移？ | 处置路径 | 备注 |
|------|---------|---------------|---------|------|
| `Opaque`（口令 / API Key / JWT 签名密钥 / License） | `password` `api-key` `token` | ✅ 纳入 | 拆成"一语义一 GSM Secret" → CSI 挂载或 SDK 直读 | 主力场景 |
| `Opaque`（多 key 组合，如 `username`+`password`+`ca.crt`） | 多个 | ✅ 纳入 | **按用途拆分**；证书对（`tls.crt`+`tls.key`）例外保持一起 | 见 [adr/ADR-003](adr/ADR-003-secret-granularity-and-versioning.md) §4.1 |
| `kubernetes.io/tls` | `tls.crt` `tls.key` | ⚠️ 有条件 | 证书对作为**一个** GSM Secret；应用改为接受 PEM **文件路径**；被 Ingress / cert-manager 消费的走"Operator 例外"口径 | Ingress 注解只认 K8s Secret 类型时需单独评估 |
| `kubernetes.io/dockerconfigjson`（imagePullSecrets） | `.dockerconfigjson` | ❌ **默认不纳入** | 改用 Artifact Registry + 节点/Workload Identity 拉取；确实需要时单独定口径 | 不迁移 → 无法彻底禁止 `Secret` 类型；见 [adr/REVIEW-PACKAGE.md](adr/REVIEW-PACKAGE.md) Q3 |
| `kubernetes.io/service-account-token` | `token` `ca.crt` | ❌ 不纳入 | 系统自动生成，非人为密钥 | 计入残留统计时要单列 |
| `helm.sh/release.v1` | `release` | ❌ 不纳入 | Helm release 状态，不是密钥 | 同上 |
| `kubernetes.io/basic-auth` / `ssh-auth` | `username` `password` | ✅ 纳入 | 同 `Opaque` | 少见但存在 |
| **ConfigMap 混淆**（敏感值放在 ConfigMap / 非敏感配置放在 Secret） | 任意 | 🔍 **先判定** | 配置类 → 迁回 ConfigMap（这是治理问题，不是迁移问题）；真敏感值 → 按 `Opaque` 处理 | 参见 [adr/ADR-005](adr/ADR-005-admission-control-and-prevention.md) Revisit Triggers |
| 孤儿 Secret（无消费方） | 任意 | ❌ 不迁移 | 直接走下线/销毁流程 | 见 [adr/ADR-003](adr/ADR-003-secret-granularity-and-versioning.md) §4.1.4 |

### 1.1 ConfigMap 混淆的排查方法

Secret 与 ConfigMap 只是 API 层面的区别，**合规扫描器往往不区分**，所以要双向扫：

```bash
# ① ConfigMap 里疑似敏感值（key 名命中敏感词）
kubectl get configmaps -A -o json | jq -r '
  .items[] | . as $cm
  | ($cm.data // {} | keys[] | select(test("pass|pwd|secret|token|key|cred|cert|private";"i"))) as $k
  | [$cm.metadata.namespace, $cm.metadata.name, $k] | @tsv'

# ② Secret 里其实是普通配置（key 名像配置）
kubectl get secrets -A -o json | jq -r '
  .items[] | select(.type=="Opaque") | . as $s
  | ($s.data // {} | keys[] | select(test("conf|config|feature|flag|setting|theme";"i"))) as $k
  | [$s.metadata.namespace, $s.metadata.name, $k] | @tsv'
```

> 判定原则：**只有"值本身敏感"的才是密钥**。把配置当密钥迁，会让 GSM 里堆满无意义的 secret，反而拉高成本与审计噪声。

---

## 2. 敏感度分级（决定轮换 SLA 与实现强度）

| 级别 | 判定标准 | 典型 | 轮换要求 | 目标方案 |
|------|---------|------|---------|---------|
| L3 最高 | 可直接提权 / 可签发凭证 | 签名私钥、加密主密钥、云账号 root key | ≤ 30 天，且必须留审计 | C（SDK 直读）优先 |
| L2 高 | 数据库 / 第三方服务凭证 | DB 口令、支付 API Key | ≤ 60 天 | A（CSI） |
| L1 中 | 内部服务调用凭证 | 内部 token、LDAP 口令 | ≤ 90 天 | A（CSI） |
| L0 低 | 公开 / 可随时轮换 | TLS 证书、公开配置 | 随证书生命周期 | A（CSI） |

> 分级结果写进迁移台账（`sensitive` 字段），并作为 GSM 上的 label（`sensitivity=L2`），便于后续治理与看板。

---

## 3. Violation 命中定位

### 3.1 谁能报、报什么、怎么查

| 机制 | 能否直接定位"哪个 K8s Secret 命中" | 查询方式 | 备注 |
|------|--------------------------------------|---------|------|
| **GKE Policy Controller**（含约束模板 / GKE TEP） | ✅ 能 | `kubectl get constraints` → `status.violations` | 最常见的命中来源；audit 模式会列出违规对象 |
| **OPA Gatekeeper**（自建） | ✅ 能 | `kubectl get constraints -o json` | 仓库已有 [../../../OPA-Gatekeeper/](../../../../OPA-Gatekeeper/) 积累 |
| GKE TEP（如 `k8snoenvvarsecrets` 禁 env 注入 Secret） | ✅ 能 | `kubectl get constraints -o json` | 命中对象是 **Pod/Container**，不是 Secret 本身 → 迁移后**必须连带清掉 env 注入**，否则仍会命中 |
| **Security Command Center / SHA** | ⚠️ 部分 | `gcloud scc findings list` | 主要报"暴露面"类问题（公开访问、弱口令、明文密钥泄露），一般不逐个列 K8s Secret 对象 |
| **Binary Authorization** | ❌ **不直接检测 Secret 对象** | — | BA 管的是**镜像准入**（attestation / attestor）；它与 K8s Secret 的唯一交集是 **imagePullSecrets 凭据**——凭据泄露可导致镜像冒用，但 BA 本身不会报"存在 K8s Secret" |
| 组织策略（`constraints/gcp.*`） | ⚠️ 部分 | `gcloud resource-manager org-policies list` | 约束 IAM / 资源位置，不针对 Secret 对象 |
| 内部合规扫描器 / Violations 平台 | ✅（主口径） | 平台导出 | **判定口径必须书面确认**（见 [01-context-and-scope.md](01-context-and-scope.md) §7 Q1） |

> 📌 **重要澄清**：如果 violation 描述里出现 "Binary Authorization"，多半不是 BA 直接报的，而是
> ①"集群内存在 `Secret` 对象"这条通用规则，或 ② imagePullSecrets 凭据相关规则。
> 这一点必须和出具 violation 的安全团队确认清楚，否则整改方向会跑偏。

### 3.2 命中定位流程

```mermaid
flowchart TD
  A["拿到 violation 描述"] --> B["确认判定口径<br/>对象存在? 还是可被未授权读取?"]
  B -->|"对象存在"| C["列出集群全部 Secret<br/>脚本 00 / 09"]
  B -->|"可被未授权读取"| D["RBAC 审查 + SCC/SHA findings"]
  C --> E["按类型分流<br/>排除系统类型"]
  E --> F["跑准入 audit<br/>kubectl get constraints"]
  F --> G["叠加命中规则 ID<br/>得到命中清单"]
  D --> G
  G --> H["与安全团队对齐<br/>哪些豁免 / 哪些必改"]
  H --> I["生成迁移台账 + 批次"]
```

### 3.3 命令速查

```bash
# ① Policy Controller / Gatekeeper 的约束实例与命中对象
kubectl get constraints -o json | jq -r '
  .items[] | select((.status.violations // []) | length > 0) | . as $c
  | $c.status.violations[]
  | [$c.kind, ($c.metadata.name // "-"), (.kind // "-"),
     (.metadata.namespace // "-"), (.metadata.name // "-"), (.message // "")] | @tsv'

# ② 集群里已安装的约束模板（看有哪些规则可能命中）
kubectl get constrainttemplates -o name

# ③ 准入策略实例（哪些集群在 enforce，哪些在 audit）
kubectl get policies.gatekeeper.sh -o json 2>/dev/null \
| jq -r '.items[] | [.metadata.name, (.spec.enforcementAction // "unset")] | @tsv'

# ④ API Server 侧的拒绝记录（曾经被拦下的创建请求）
kubectl get events -A --field-selector reason=FailedCreate -o json 2>/dev/null \
| jq -r '.items[] | select(.message | test("secret";"i")) | [.metadata.namespace, .message] | @tsv'
```

### 3.4 命中清单字段（CSV 台账）

| 字段 | 说明 |
|------|------|
| `cluster` / `namespace` / `secret` | 命中对象位置 |
| `type` / `keys` | 类型与 key（不取值） |
| `rule_id` | 命中的规则 ID（如 `K8sDenySecret`、TEP 名、内部扫描器规则号） |
| `rule_source` | Policy Controller / Gatekeeper / 内部扫描器 / … |
| `severity` | 阻断 / 告警 / 观察 |
| `scope` | 对象存在性 / 内容敏感 / 访问权限 / 注入方式 |
| `must_fix` | 是（必改） / 否（豁免） |
| `owner` / `plan_wave` / `exit_date` | 责任人与批次 |
| `evidence` | 截图 / 报告编号（进证据包 E6/E8） |

---

## 4. 盘点交付物与 DoD（Wave 0 出口）

| 交付物 | 来源 | DoD |
|--------|------|-----|
| `secret-inventory.csv` | 脚本 00 | 每个 Secret 有 type / keys / owner / 消费方 |
| `secret-summary.csv` | 脚本 00 | 每个 Secret 有迁移建议（A/B/C/下线） |
| `secret-owners.csv` | 脚本 00 | **为空或每项都有认领人** |
| `violation-hits.csv` | 脚本 09 | 每条命中都有 rule_id + must_fix + 批次 |
| `type-triage.csv` | 人工 | 每个 Secret 归入 §1 的某一类 |
| `sensitivity.csv` | 人工 | 每个 Secret 有 L0~L3 分级 |

> **Wave 0 的 Gate 判据**：命中清单覆盖率 = 100%（每个命中对象都有处置结论），否则不进入 Wave 1。

---

## 5. 盘点阶段最常见的 5 个坑

1. **只看 Secret 对象，没看消费方** → 改了 Deployment 但漏了 `envFrom` / `projected` / initContainer。
2. **把系统类型算进残留** → SA token / helm release / dockerconfigjson 要单列，否则证据包数字对不上。
3. **只扫 Secret，不扫 ConfigMap** → 合规扫描器照样命中，migration 白做。
4. **把"内容敏感"当成"对象敏感"** → 部分规则只关心对象是否存在；有的只关心内容是否被未授权读取。口径不同，整改方式完全不同（见 §3.1）。
5. **盘点时打印了明文** → 所有脚本只输出长度/哈希（对应 [07-risk-register.md](07-risk-register.md) R13）。
