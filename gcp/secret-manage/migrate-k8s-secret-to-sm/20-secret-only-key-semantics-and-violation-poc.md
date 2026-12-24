# 20 · "K8s Secret 只是一个 key" 吗？—— 副本语义澄清与 Violation POC 设计

> **文档性质**：一次**独立的探索 + POC 设计记录**，回答一个具体问题：*"迁移到 GSM 后，K8s Secret 里是不是只剩一个 key（引用），真正的 value 还在 GSM？这样是不是就不会触发 violation？"* 只回答这一个问题，并给出**可执行的验证方案**，不改动本目录其他既有方案文档。
> **核对时间**：2026-12-24
> **版本基准**：Istio `1.31+` · Gateway API `v1.5.0+`（ListenerSet Standard channel）· **GKE `1.33+`**（Secret Sync 最低版本）· GKE Secret Manager add-on（CSI）
> **与 [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) / [18 号](18-gateway-listenerset-cert-source-and-secret-manager.md) / [19 号](19-gateway-listenserset-gsm-switchover-guide.md) 的分工**：17/18 号回答"读端为什么只能认 K8s Secret"；19 号回答"Secret Sync 具体怎么切"；**本文回答"副本 vs 引用"这个语义问题，并把"会不会命中 violation"变成一个可实测的实验**。本文结论与 19 号 §0.1 一致（Secret Sync 必然落副本），但补上了 19 号没做的两件事：**① "key-only" 模型在其他机制下确实存在；② violation 命中与否取决于判定口径，必须实测而不是推断**。
> **证据分级**：`【官方】` 官方文档原文可查 · `【规范】` Gateway API / Kubernetes API 规范 · `【推断】` 依据工作原理推断、**未**找到官方出处 · `【待验证】` 必须在测试集群实测。

---

## 0. TL;DR

| # | 问题 | 结论 | 依据 |
|---|------|------|------|
| Q1 | 你的直觉"K8s Secret 只是 key、value 还在 GSM"对吗？ | **方向对，但在 Secret Sync 这条路上不成立** | Secret Sync 官方明文：控制器"creates a Kubernetes Secret ... This secret contains the data mapped from Secret Manager"（`【官方】`，§2.1） |
| Q2 | 那"集群里只存指针、value 只在 GSM"这个东西存在吗？ | **存在，而且有两个不同的东西** | ① `SecretProviderClass` 本身就只存指针（`resourceName` + `path`），不含 value；② CSI 挂文件形态下集群里**连 Secret 对象都没有**（`【官方】`，§1.2 / §3.1） |
| Q3 | Secret Sync 的产物里，哪个对象是"纯 key"？ | `SecretProviderClass` 是纯 key；`SecretSync` 额外造出来的 `Secret` 是**明文副本** | SPC 字段只有 `resourceName` / `path`；SecretSync 的 `sourcePath → targetKey` 把内容搬进 Secret（`【官方】`，§2.2） |
| Q4 | 字面意义的"引用式 Secret"（里面只写 GSM 路径）能给 Istio 用吗？ | **不能** | Gateway API `certificateRefs` / Istio `credentialName` 的消费契约要求 Secret 里就是 PEM 材料；没人会去解析"这是指针"（`【规范】`，§3.2） |
| Q5 | 那什么情况下 value 真的只在 GSM？ | ① CSI 挂文件（Pod 内文件 + GSM）；② 自建 agent 现场取（自研）；③ TLS 在集群外终止 | §1.3 / §3 |
| Q6 | 所以会不会引起 violation？ | **取决于你们的判定口径，不是取决于技术形态** | 五种常见口径 × 三种形态的命中矩阵见 §4.2；**POC 的第一件事是拿到书面口径** |
| Q7 | POC 要证明什么？ | 证明"**同一份配置，在你们口径下命中与否**"，而不是证明"技术上能不能" | §5；证据表模板 §5.7 可直接贴工单 |

**一句话**：

> **"Secret 只是 key"这个直觉，在 K8s 里确实有对应物——但它叫 `SecretProviderClass`，不叫 `Secret`。**
> `Secret Sync` 的动作恰恰是**在指针旁边又放了一份明文副本**，
> 所以：
> - 想让 value 只留在 GSM → 走 **CSI 挂文件**（代价：Istio 侧不能用 Gateway API / ListenerSet）；
> - 想保留 ListenerSet 又想不落副本 → **在 K8s 侧没有现成解**（要么自研 agent，要么改用 Istio API 文件路径）；
> - "到底违不违规"**不能靠推断**，按 §5 的 POC 实测。

---

## 1. 先把语义钉死：证书在集群里只有三种形态

讨论"是不是只有 key"之前，必须先统一"value"指什么。这里把**私钥材料（PEM 文本）**称为 **value**，把"指向 value 的东西"称为 **key / 指针**。

### 1.1 形态一 · 副本（Copy）

```
[ GSM ] ──复制──> [ K8s Secret 对象：data 里是 PEM 明文(base64) ] ──> [ istiod ] ──> [ Envoy SDS ]
                    ▲
                    └── value 完整落在 etcd；谁有 get secret 权限谁就能拿到私钥
```

- **谁在做**：GKE Secret Sync（`SecretSync`）、开源 CSI driver 的 "Sync as Kubernetes Secret"、External Secrets Operator、cert-manager 写 Secret……
- **判定**：集群里**存在一个承载私钥明文的 Secret 对象**。
- **官方口径**：`Secret Manager` 文档明确把 Secret Sync 定位成 add-on 的**替代方案**且"add-on 更安全"，因为 add-on 是"mounts secrets as in-memory files directly into your Pods"（`【官方】`，§2.1 原文）。

### 1.2 形态二 · 引用（Reference / Pointer）

```
[ GSM ] ──读取──> [ Pod 内文件（内存卷 / tmpfs）：PEM 明文 ]
              ▲
              └── 集群里没有任何 Secret 对象承载 value
```

这里要分清两个东西，别混：

| 对象 | 里面是什么 | 是不是"key-only" | 集群里有 value 吗 |
|---|---|---|---|
| `SecretProviderClass`（SPC） | 只有 `resourceName`（`projects/<pid>/secrets/<name>/versions/<ver>`）+ `path` + `provider` | ✅ **是纯 key** | ❌ 没有 |
| CSI 挂载出来的文件 | PEM 明文 | ❌ 是 value 本身 | ✅ 有，但在 **Pod 内**（内存卷），**不落 etcd** |
| `SecretSync` 造出来的 `Secret` | PEM 明文（base64） | ❌ 是 value 本身 | ✅ 有，**落 etcd** |

> 📌 **这就是对你直觉最精确的翻译**：
> **"K8s 里那个只存 key 的东西"是 `SecretProviderClass`。**
> 你的直觉没错——只是它对应的资源类型不叫 `Secret`。
> 而 **Secret Sync 做的事情，是在纯 key 旁边又放了一份明文副本**。

### 1.3 形态三 · 外置（Terminate Outside the Mesh）

```
[ Certificate Manager / 外部 CA ] ──> [ GKE L7 LB 终止 TLS ] ──> [ 后端服务 ]
                                            ▲
                                            └── Istio 不参与 TLS 终止；集群内零凭据
```

- 代价最大（L7 路由能力与证书体系都要让步），但对 "集群内不得有私钥" 的口径是**唯一天然满足**的形态。
- 详见 17 号 §6.2（路径 C）。

### 1.4 三形态判定表

| 形态 | 集群里有承载私钥的 Secret 对象吗 | value 落在 etcd 吗 | value 只在 GSM 吗 | 谁能直接读到私钥 |
|---|---|---|---|---|
| 副本（Secret Sync） | **有** | **是** | 否 | 任何对该 Secret 有 `get` 权限的人 |
| 引用（CSI 挂文件） | **没有** | **否** | **是**（Pod 内还有一份内存副本） | 能进 Pod / 能读节点的人 |
| 引用（自研 agent 现场取） | 没有（可再自造一个纯指针 Secret） | 否 | 是 | 同上 + agent 的身份 |
| 外置（LB 终止） | 没有 | 否 | 是（且 GSM 也不是权威源，是 Certificate Manager） | Google 侧 |

---
## 2. Secret Sync 到底做了什么（官方原文逐条）

> 本节只引用官方文档原句，**不做修饰**。来源：Secret Manager → *Sync Kubernetes secrets*（docs.cloud.google.com/secret-manager/docs/sync-k8-secrets，`【官方】`）。

### 2.1 官方对 add-on 与 Secret Sync 的取舍原句

> "Recommendation: The secret synchronization feature is an **alternative** to the Secret Manager add-on, which **mounts secrets as in-memory files directly into your Pods**. Use the Secret Manager add-on whenever your application supports it, because it is a **more secure method** to access secrets from Secret Manager in GKE."

这段话是判断"你的直觉成立吗"的**决定性证据**：

| 官方描述 | 对应形态（§1） | 集群里有承载 value 的 Secret 对象吗 |
|---|---|---|
| add-on："mounts secrets as in-memory files directly into your Pods" | 形态二 · 引用 | ❌ **没有** |
| Secret Sync："an **alternative** to the add-on" | 形态一 · 副本 | ✅ **有** |

**官方自己把 add-on 定位成"更安全的方法"**，而 Secret Sync 是它的替代品（不是升级版）。
所以：

> ✅ **"K8s 侧只有 key、value 在 GSM" = add-on（CSI 挂文件）**
> ❌ **Secret Sync = 副本形态，K8s 侧有完整 value**

### 2.2 Secret Sync 的动作原句

> "The synchronization controller **creates a Kubernetes Secret** in the specified namespace. This secret **contains the data mapped from Secret Manager**."

> "sourcePath: The SecretSync controller uses this sourcePath to **request the specific secret content** and **convert it into a new Kubernetes Secret**."

> "targetKey: ... defines how the secret content retrieved using the sourcePath is **named and stored in the final Kubernetes Secret object**."

**逐字段拆解**（`【官方】` + `【规范】`）：

| 字段 | 所在对象 | 语义 | 类比 |
|---|---|---|---|
| `spec.parameters.secrets[].resourceName` | SecretProviderClass | GSM 资源路径 projects/<pid>/secrets/<name>/versions/<ver> | **key（指针）** ✅ |
| `spec.parameters.secrets[].path` | SecretProviderClass | 文件名（tls.key / tls.crt） | key 的一部分 |
| `spec.secretObject.data[].sourcePath` | SecretSync | 指向 SPC 里的某个 path | 读哪个 key |
| `spec.secretObject.data[].targetKey` | SecretSync | 落到 K8s Secret 里的 key 名（如 tls.key） | 副本的 key 名 |
| `spec.secretObject.type` | SecretSync | Opaque / tls / docker-registry | 副本的类型 |
| `spec.serviceAccountName` | SecretSync | 用来访问 GSM 的 SA | 权限边界 |

> 📌 **结论：SecretProviderClass = 你的"key"；SecretSync 造出来的 Secret = 你的"key + value 副本"。**
> 你的直觉模型在 SPC 上是**字面成立**的，在 SecretSync 产物上**不成立**。

### 2.3 上游 CSI driver："同步成 Secret"是可选开关

开源 kubernetes-csi/secrets-store-csi-driver 的功能列表里明确有 "Supports sync with Kubernetes Secrets"（`【官方】`，README）；
而 GCP 官方 provider 的 README 写："The driver's rotation and secret syncing functionality is still in **Alpha**"（`【官方】`）。

含义：**"挂载成文件"和"同步成 Secret"是同一个 driver 的两种模式**，前者（挂载）是主路径，后者（同步）是可选开关。
GKE 托管的 add-on **不支持** "Sync as Kubernetes Secret"（见 12 号 §2.4）。

### 2.4 应用层加密能不能救"副本形态"

GKE 应用层 secrets encryption（`【官方】`，cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets）：

> "In GKE version 1.35 or later ... Spanner: application-layer secrets encryption **encrypts all Kubernetes API objects**. etcd: application-layer secrets encryption **primarily encrypts Secrets**."
> "The Kubernetes API server **returns the decrypted data to the client**."

推论（`【推断】`，但逻辑直接）：

| 问题 | 答案 |
|---|---|
| 加密后 etcd 里还有私钥吗？ | 密文（不是明文） |
| 有 get secret 权限的人还能拿到私钥吗？ | **能** —— apiserver 解密后返回 |
| 合规扫描器（走 apiserver / kubelet / CSI 读）能看到吗？ | **能** |
| 限制 | 单集群上限 30,000 个 Secret（`【官方】`） |

> **所以"etcd 加密"最多把"磁盘上可搜到私钥"这一类命中消掉，消不掉"存在 Secret 对象 + 有人能读出私钥"这一类命中。**
> 判定口径必须问清楚是哪一种（§4）。

---

## 3. "字面意义的引用式"怎么落地：三条路

### 3.1 路 A · CSI 挂文件（value 只在 GSM + Pod 内存卷）

**做法**：SecretProviderClass（纯 key）+ Pod `volumes[].csi` 挂载 → Pod 内得到 /var/secrets/.../tls.crt、tls.key 文件，**集群里没有任何 Secret 对象**。

**怎么让 Istio 用上它**：

| 子路径 | 做法 | 代价 |
|---|---|---|
| A1 | 改用 **Istio API**（Gateway 的 servers[].tls.certificateChain / privateKey 指向**文件路径**），把文件挂进 istiod Pod | **放弃 Gateway API / ListenerSet**；需改 istiod 部署（EmptyDir/CSI 卷注入）→ 走 17 号 §6 路径 B |
| A2 | 自建 SDS 适配器，把文件通过 SDS API 喂给 Envoy | 要写代码、istiod 不认第三方 SDS（`【推断】`） |

**A1 是唯一"不落副本 + 不自研"的组合**，代价就是放弃 ListenerSet。

### 3.2 路 B · 引用式 Secret（K8s Secret 里只写 GSM 路径）

````yaml
apiVersion: v1
kind: Secret
metadata:
  name: example-tls-pointer
  namespace: example-project
type: Opaque
stringData:
  gsmpath: projects/example-project/secrets/example-tls/versions/1
```

**这条路在 Istio 侧走不通**（`【规范】`）：

| 消费方 | 期望的 Secret 内容 | 会不会去解析"这是指针" |
|---|---|---|
| Gateway API certificateRefs → istiod | tls.crt / tls.key 是 **PEM 内容** | ❌ |
| Istio credentialName → SDS | 同上 | ❌ |
| Envoy SDS | PEM 内容 | ❌ |

**没有官方消费者会去解析"Secret 里写的是个 GSM 路径"**。
所以这条路要么**自研 agent**（起 sidecar/daemon 读 Secret → 调 GSM → 通过 SDS 或文件喂给 Envoy），要么就是"一个谁也不读的对象"（纯摆设）。

> 📌 **给 POC 的一句实话**：如果你要做"引用式 Secret"，请把它当成**自研工作量**评估，而不是"换个 YAML 字段"。

### 3.3 路 C · TLS 外置（Certificate Manager / 外部 LB 终止）

形态三（§1.3）。集群内零凭据，口径最干净，但 Istio 不参与 TLS 终止 → 详见 17 号 §6.2 路径 C。

### 3.4 三条路对照

| 维度 | 路 A1 · CSI 挂文件 + Istio API | 路 B · 引用式 Secret + 自研 agent | 路 C · 外置终止 |
|---|---|---|---|
| value 落 etcd 吗 | ❌ | ❌（可） | ❌ |
| 集群里有 Secret 对象吗 | ❌ | ✅（但只含指针） | ❌ |
| 能用 Gateway API / ListenerSet 吗 | ❌ | ❌（istiod 不认，需自行接管 SDS） | ❌ |
| 自研工作量 | 小（改部署 + 换 API） | **大**（SDS 适配器、轮换、故障域） | 中（路由与证书体系改造） |
| 合规口径友好度 | 高 | 高 | 最高 |

---

## 4. Violation 判定：先问口径，再做 POC

**这是整篇文档最重要的方法论**（承接 10 号 §3 的结论：**判定口径必须书面确认，不能推断**）。

### 4.1 常见的五种口径

| 口径 | 一句话 | 典型提问 | Secret Sync（副本） | CSI 挂载（引用） |
|---|---|---|---|---|
| 口径 1 · **对象存在性** | 集群里不允许存在承载凭据的 Secret 对象 | "有没有扫到非豁免清单里的 Secret？" | ❌ **命中** | ✅ 不命中 |
| 口径 2 · **内容形态** | Secret 里不允许出现私钥 PEM 特征 | "tls.key 里是不是 BEGIN PRIVATE KEY？" | ❌ **命中** | ✅ 不命中（无 Secret） |
| 口径 3 · **可达性 / RBAC** | 不允许有主体能 get/list 敏感 Secret | "谁对 secret 有 get 权限？" | ❌ **命中** | ✅ 不命中 |
| 口径 4 · **静态残留** | etcd 磁盘上不允许出现私钥明文 | "扫 etcd 数据目录有没有 PEM 特征？" | ⚠️ **开应用层加密后不命中**；不加密则命中 | ✅ 不命中 |
| 口径 5 · **审计可追溯** | 必须能证明凭据来自受管密钥源且有审计 | "有没有 Secret Manager 访问审计日志？" | ✅ 满足 | ✅ 满足（CSI 侧有节点级日志） |

> ⚠️ 口径 4 是唯一"Secret Sync + 应用层加密"能翻盘的；口径 1/2/3 一定命中。
> **所以 POC 的核心价值就是：确认你们到底用哪几条口径。**

### 4.2 命中矩阵（同一份配置 × 不同口径）

| 形态 | 口径1 对象存在 | 口径2 内容 | 口径3 RBAC | 口径4 静态残留 | 口径5 审计 |
|---|---|---|---|---|---|
| 副本（Secret Sync，无加密） | 命中 | 命中 | 命中 | 命中 | 满足 |
| 副本（Secret Sync + 应用层加密） | 命中 | 命中 | 命中 | 不命中 | 满足 |
| 引用（CSI 挂载） | 不命中 | 不命中 | 不命中 | 不命中 | 满足 |
| 引用（自研 agent） | 不命中 | 不命中 | 不命中 | 不命中 | 满足 |
| 外置（LB 终止） | 不命中 | 不命中 | 不命中 | 不命中 | 满足（Certificate Manager 侧） |

> **读法**：如果你们是口径 1/2/3 → **Secret Sync 这条路无论怎么加密都会命中**，只能改形态（路 A1/B/C）。
> 如果只有口径 4 → Secret Sync + 应用层加密即可过。

### 4.3 判定口径确认书（开工前必须拿到）

把下面这张表填出来、让合规方签字，再开始 POC。**否则 POC 做完还是可能被驳回。**

```
[ ] 口径清单（勾选实际生效的）
    [ ] 1 对象存在性   [ ] 2 内容形态   [ ] 3 RBAC 可达性
    [ ] 4 静态残留     [ ] 5 审计可追溯   [ ] 其他：__________
[ ] 扫描范围：控制面 / 节点 / 容器内 / 镜像 / CI 流水线
[ ] 豁免清单：哪些 Secret 名/标签/命名空间算豁免
[ ] 加密是否被认可为缓解手段（口径 4）？加密由谁管 KEK？
[ ] "value 只在 GSM" 的口径表述是否被接受？写进 POC 报告结论行
[ ] 判定人 / 复核人 / 报告提交渠道
```

---
## 5. POC 设计（本文的主要交付物）

### 5.1 POC 要证明什么 / 不证明什么

| | 内容 |
|---|---|
| **要证明** | 在**你们的判定口径**下，"GSM → K8s Secret" 这个形态**是否命中 violation**；以及"CSI 挂文件 / 引用式"形态**是否命中** |
| **要证明（次要）** | Istio（CSM）消费 **Secret Sync 产出的 Secret** 是否可用（功能可行性） |
| **不证明** | "Secret 只是 key"这个说法在 Secret Sync 下成立 —— 它**不成立**，POC 只是把结论落地成可复现证据 |
| **不证明** | 自研 SDS 适配器的可行性（那是路 B 的独立立项） |

> 📌 **POC 的成功标准不是"不命中"，而是"命中与否被解释清楚"。**
> 命中 → 说明 Secret Sync 这条路走不通，得换形态（§3）；
> 不命中 → 说明你们的口径只覆盖 etcd 静态残留，配合加密即可过。

### 5.2 实验环境

| 项 | 配置 | 说明 |
|---|---|---|
| 集群 | 临时 GKE 集群，**1.33+**（Secret Sync 最低版本），**建议 1.35+**（应用层加密范围更明确） | 生产集群**不要**做实验 |
| 命名空间 | `example-project` | 与本仓库其它文档统一 |
| Istio / CSM | 与生产同版本（Gateway API 通道 + ListenerSet） | 若生产未启用 ListenerSet，见 19 号 §7 的降级路径 |
| GSM | 两个 secret：`example-tls`（tls.crt + tls.key）、`example-app`（对照用普通 secret） | |
| SA | `example-secret-sync-sa`（WIF 身份，无额外角色也能读那一个 secret） | 最小权限验证点 |
| 加密 | 做两轮：**关**（默认）与**开**（GKE 应用层加密 + KMS） | 只对口径 4 有意义 |
| 扫描器 | 复用本仓库 `scripts/00-inventory-k8s-secrets.sh` 与 `scripts/09-violation-triage.sh` | 见 10 号 |

### 5.3 三个实验臂

```
                 ┌───────────────────────────────┐
                 │   臂 A：Secret Sync（副本）      │
GSM ──► SecretSync ──► K8s Secret(tls.crt/tls.key) ──► istiod ──► Envoy
                 │   ★ 集群里出现明文副本          │
                 └───────────────────────────────┘

                 ┌───────────────────────────────┐
                 │   臂 B：CSI 挂载（引用）        │
GSM ──► SPC ──► Pod 内存卷文件（tls.crt/tls.key）   │
                 │   ★ 集群里没有任何 Secret 对象  │
                 │   ★ Istio 侧需换 API/自研      │
                 └───────────────────────────────┘

                 ┌───────────────────────────────┐
                 │   臂 C：字面引用式 Secret       │
GSM ──► K8s Secret{gsmpath: ...} ──✗──► istiod    │
                 │   ★ 消费失败（预期失败）        │
                 └───────────────────────────────┘
```

### 5.4 臂 A · Secret Sync（副本形态）

**A-0 前置检查**

```bash
# 集群是否开了 secret sync
gcloud container clusters describe example-cluster \
  --region REGION --format='value(addonsConfig.secretManagerConfig)'

# 是否开了轮换（关闭轮换 → 轮换类 violation/过期证书问题）
gcloud container clusters describe example-cluster \
  --region REGION --format='value(addonsConfig.secretManagerConfig.rotationConfig)'
```

**A-1 部署对象**

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: example-secret-sync-sa
  namespace: example-project
---
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: example-tls-spc
  namespace: example-project
spec:
  provider: gke
  parameters:
    secrets:
      - resourceName: projects/example-project/secrets/example-tls/versions/1
        path: tls.crt
      - resourceName: projects/example-project/secrets/example-tls/versions/1
        path: tls.key
---
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: example-tls-sync
  namespace: example-project
spec:
  serviceAccountName: example-secret-sync-sa
  secretProviderClassName: example-tls-spc
  secretObject:
    type: tls
    data:
      - sourcePath: tls.crt
        targetKey: tls.crt
      - sourcePath: tls.key
        targetKey: tls.key
```

**A-2 关键验证命令**

```bash
# ① 副本确实被造出来了（对象存在性 → 口径 1）
kubectl -n example-project get secret example-tls -o name

# ② 副本里确实是私钥明文（内容形态 → 口径 2）
kubectl -n example-project get secret example-tls \
  -o jsonpath='{.data.tls\.key}' | base64 -d | head -1
# 期望输出：-----BEGIN PRIVATE KEY-----

# ③ SPC 里只有指针，没有 value（证明"纯 key"对象存在）
kubectl -n example-project get secretproviderclass example-tls-spc -o yaml

# ④ 谁有读权限（口径 3）
kubectl auth can-i get secret/example-tls -n example-project --as=system:serviceaccount:example-project:example-secret-sync-sa
kubectl auth can-i list secrets -n example-project

# ⑤ 轮换是否生效（默认 2 分钟）
kubectl -n example-project get secret example-tls -o jsonpath='{.metadata.resourceVersion}{"\n"}'
# 等待 2~3 分钟后再看：GSM 轮换一版 → resourceVersion 应变化

# ⑥ 仓库脚本取证
bash scripts/00-inventory-k8s-secrets.sh
bash scripts/09-violation-triage.sh   # 产出 violation-hits.csv
```

**A-3 臂 A 的预期结论**

- ①②③ 全部成立 → **"Secret 只是 key" 在臂 A 不成立**：同一个材料同时以 **纯指针**（SPC）和 **明文副本**（Secret）两种形态存在。
- ④ 若返回 yes → 口径 3 命中，且这条 SA 的权限范围就是审计边界。
- ⑥ 的 `violation-hits.csv` 就是**可提交证据**（或反证）。

### 5.5 臂 B · CSI 挂载（引用形态）

**B-1 部署 SPC + 一个测试 Pod**

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: example-csi-probe
  namespace: example-project
spec:
  serviceAccountName: example-secret-sync-sa
  containers:
    - name: probe
      image: gcr.io/distroless/static
      command: ["/busybox/sh", "-c", "sleep 3600"]
      volumeMounts:
        - name: gsm-mount
          mountPath: /var/secrets/gsm
          readOnly: true
  volumes:
    - name: gsm-mount
      csi:
        driver: secrets-store-gke.csi.k8s.io
        readOnly: true
        volumeAttributes:
          secretProviderClass: example-tls-spc
```

**B-2 关键验证命令**

```bash
# ① Pod 内确实拿到文件
kubectl -n example-project exec example-csi-probe -- ls -l /var/secrets/gsm

# ② 集群里没有任何承载该材料的 Secret
kubectl -n example-project get secret -o name | grep -i example-tls || echo "NO-SECRET-OBJECT"

# ③ CSI 挂载源信息（能看到指向 GSM 的引用）
kubectl -n example-project get pod example-csi-probe -o jsonpath='{.spec.volumes[?(@.name=="gsm-mount")].csi.volumeAttributes}'

# ④ 再跑一次扫描器，与基线对比
bash scripts/00-inventory-k8s-secrets.sh
bash scripts/09-violation-triage.sh
```

**B-3 臂 B 的 Istio 侧验证（关键）**

臂 B 的材料**不能**直接给 Gateway API 的 `certificateRefs` 用。必须验证"换 API 后能不能work"：

```bash
# 用 Istio API 的文件路径方式（需把 CSI 卷挂进 istiod）
istioctl manifest generate --set values.global.proxy.privileged=false > /dev/null
kubectl -n istio-system get deploy istiod -o yaml | grep -A5 'secrets-store-gke' || echo "NEED-MANUAL-VOLUME-INJECT"
```

> ⚠️ **臂 B 的 Istio 侧是最大的工作量**：要么改 istiod 部署注入 CSI 卷（放弃 Gateway API / ListenerSet），
> 要么自研 SDS 适配器。**POC 阶段建议只做到"材料不落副本"这一层，把 Istio 侧可行性单独立项。**
> 判定口径 1/2/3/4 只看"集群里有没有副本"，**不要求 Istio 已经用上**。

### 5.6 臂 C · 字面引用式 Secret（预期失败，用于证伪）

**C-1 部署**

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: example-tls-pointer
  namespace: example-project
type: Opaque
stringData:
  gsmpath: projects/example-project/secrets/example-tls/versions/1
```

**C-2 关键验证命令**

```bash
# ① 内容确认：它是纯指针
kubectl -n example-project get secret example-tls-pointer -o jsonpath='{.data.gsmpath}' | base64 -d

# ② 让 Gateway 引用它，观察 istiod 行为（预期：解析失败 / TLS 不握手）
kubectl -n example-project get gateway example-gw -o yaml | grep -A5 certificateRefs

# ③ istiod 日志里的报错（这就是"此路不通"的证据）
kubectl -n istio-system logs deploy/istiod --tail=200 | grep -i -E 'certificate|secret|pem|parse'

# ④ 数据面症状
kubectl -n example-project logs deploy/example-gw --tail=50
```

**C-3 臂 C 的预期结论**

- ②③ 出现"无法把 Secret 内容当 PEM 解析"类错误 → **证实 Istio 侧不认指针**，路 B 必须自研。
- ④ 数据面 TLS 握手失败。
- **这条臂的价值**：把"引用式 Secret"从"看起来可行"变成"已被证伪"，避免有人再提这条方案。

### 5.7 判定与证据表（POC 报告模板，可直接贴工单）

```markdown
## POC 结论：GSM 凭据形态与 violation 判定

- POC 日期：____
- 集群版本：GKE ____ ；Istio/CSM ____ ；Gateway API ____
- 判定口径（依据文档 §4.3 确认书）：勾选的口径 = ____
- 扫描范围：____ ；豁免清单：____

| 臂 | 形态 | 集群内 Secret 对象 | 明文私钥所在 | 口径1 | 口径2 | 口径3 | 口径4 | 口径5 | 扫描器命中项 |
|---|---|---|---|---|---|---|---|---|---|
| A | Secret Sync（无加密） | 有 | etcd 明文 | | | | | | |
| A' | Secret Sync（开应用层加密） | 有 | etcd 密文，apiserver 返回明文 | | | | | | |
| B | CSI 挂载 | 无 | Pod 内存卷 | | | | | | |
| C | 引用式 Secret | 有（仅指针） | 无 | | | | | | |

结论（勾选一项）：
[ ] Secret Sync 形态在现有口径下**不命中** → 可按 19 号执行，仅需补 §4.3 口径确认
[ ] Secret Sync 形态**命中**口径 X → 必须改形态，优先评估 路 A1（CSI 挂载 + Istio API）
[ ] 仅口径 4（静态残留）命中 → 开启 GKE 应用层加密 + KMS 即可通过

证据附件：
- violation-hits.csv（臂 A / 臂 B 各一份）
- kubectl get secret -o yaml 截图（证明副本存在，敏感字段打码）
- SPC yaml（证明是纯指针）
- istiod 日志（臂 C 证伪）
- 审计日志导出（GSM access log）
```

### 5.8 POC 的时间与成本估计

| 项 | 估计 |
|---|---|
| 口径确认书（找合规方要书面口径） | **0.5–2 人日，且是最大不确定性**（可能卡住整个 POC） |
| 臂 A 部署 + 验证 | 0.5 人日 |
| 臂 B 部署 + 验证（不含 Istio 侧） | 0.5 人日 |
| 臂 C 证伪 | 0.25 人日 |
| 臂 B 的 Istio 侧打通（**独立立项**） | 2–5 人日（改 istiod 部署或自研 SDS） |
| 报告与评审 | 0.5 人日 |

> 结论：**POC 本体 2–3 人日可完成**；真正的成本在"口径确认"和"臂 B 的 Istio 侧打通"。

---

## 6. 待验证清单（本文明确没有证据的部分）

| # | 待验证项 | 为什么重要 | 怎么验 |
|---|---|---|---|
| 1 | 你们实际生效的 violation 口径（§4.3 清单） | 决定整个方案走向 | 找合规方书面确认 |
| 2 | GKE 应用层加密在你们版本上覆盖哪些对象（Spanner / etcd） | 决定口径 4 能否翻盘 | 集群上实测 + 官方版本说明 |
| 3 | Secret Sync 的实际轮换间隔与"副本刷新延迟"对可用性的影响 | 证书轮换期间是否会握手失败 | 臂 A-2 ⑤ 反复观察 |
| 4 | Secret Sync 是否支持只同步部分 key（少同步一个少一份暴露面） | 能缩小副本面 | 查 SecretSync spec（只允许列 sourcePath）→ 逐个验证 |
| 5 | GKE add-on 在你们版本上是否支持"既挂载又不同步" | 决定臂 B 能不能纯挂载 | 集群上加 add-on 后查 CSI driver 参数 |
| 6 | 扫描器（09-violation-triage.sh）判定口径 3 的实现方式 | 决定 RBAC 命中怎么算 | 读脚本 + 实跑 |
| 7 | Certificate Manager + GKE Gateway（External HTTPS LB）能否与 CSM 并存 | 形态三的可行性 | 官方 GKE Gateway 文档 + 实测（本文档未取到该页全文） |

---

## 7. 参考

**官方文档**

- Secret Sync for GKE：<https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets>
- Secret Manager add-on（GKE）：<https://cloud.google.com/kubernetes-engine/docs/how-to/secrets-managers>
- GKE 应用层加密：<https://cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets>
- GKE Gateway 概念：<https://cloud.google.com/kubernetes-engine/docs/concepts/gateway-api>
- 上游 CSI driver（secrets-store-csi-driver）README：<https://github.com/kubernetes-csi/secrets-store-csi-driver>
- GCP Secret Manager CSI provider README：<https://github.com/GoogleCloudPlatform/secrets-store-csi-driver-provider-gcp>

**本仓库相关文档**

| 文档 | 关系 |
|---|---|
| [10 号](10-discovery-and-triage.md) | violation 命中定位与口径方法论（§4 承接它） |
| [12 号](12-quick-start-two-paths.md) | add-on vs Secret Sync 参数速查 |
| [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) | 读端为什么只能认 K8s Secret（三条路径） |
| [18 号](18-gateway-listenerset-cert-source-and-secret-manager.md) | 17 号的在线复核记录 |
| [19 号](19-gateway-listenserset-gsm-switchover-guide.md) | Secret Sync 落地手册（本文 §5 臂 A 的完整操作） |

---

## 8. 一页速记

```
Q: "K8s Secret 只是一个 key，value 还在 GSM" —— 成立吗？
A: 成立的那个东西叫 SecretProviderClass（只存 resourceName + path）。
   Secret Sync 造出来的 Secret 是**明文副本**，官方原句 "creates a Kubernetes Secret ...
   contains the data mapped from Secret Manager"。
   官方还把"直接挂载内存卷文件"的 add-on 称为 "a more secure method"。

Q: 那我要怎么让 value 只留在 GSM？
A: 路 A1：CSI 挂文件 + 改用 Istio API 文件路径（放弃 Gateway API / ListenerSet）
   路 B ：引用式 Secret + 自研 SDS agent（Istio 侧不认指针，臂 C 已证伪）
   路 C ：TLS 外置到 Certificate Manager（Istio 不参与）

Q: 会不会引起 violation？
A: 取决于口径：
   口径1 对象存在 / 口径2 内容形态 / 口径3 RBAC → Secret Sync 必命中，加密无用
   口径4 etcd 静态残留                  → 开 GKE 应用层加密即可不命中
   口径5 审计可追溯                    → 两种形态都满足
   ⇒ 先拿到书面口径（§4.3），再按 §5 做三臂 POC，用 violation-hits.csv 当证据。
```
