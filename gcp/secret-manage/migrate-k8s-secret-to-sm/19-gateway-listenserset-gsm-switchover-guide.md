# 19 · Gateway / ListenerSet 的 TLS 证书切换到 GSM：Secret Sync 落地手册

> **文档性质**：一次**独立的落地探索记录**，对应 [GitHub issue #3](https://github.com/aibangjuxin/knowledge/issues/3)（issue 内两轮独立作答的合并与复核）。只回答"能不能"与"如何切换"，**不改动**本目录其他既有方案文档。
> **核对时间**：2026-12-23
> **版本基准**：Istio `1.31+` · Gateway API `v1.5.0+`（ListenerSet 进入 Standard channel）· **GKE `1.33+`（Secret Sync 最低版本）** · Secret Manager add-on / Secret Sync
> **与 [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) 的分工**：17 号回答"**为什么只能这样**"（Gateway API 规范 + Istio 实现层的论证）；本文回答"**具体怎么切**"（GKE 侧版本门槛、`SecretSync` CRD 字段、切换步骤、验证与风险）。两者结论一致，本文是 17 号"路径 A"的**可执行落地版**。[18 号](18-gateway-listenerset-cert-source-and-secret-manager.md) 是 17 号的在线复核记录。
> **证据分级**：`【官方】` 官方文档原文可查 · `【规范】` Gateway API 官方文档 · `【推断】` 依据工作原理推断、**未**找到官方出处 · `【待验证】` 必须在测试集群实测。

---

## 0. TL;DR

| # | 问题 | 结论 | 依据 |
|---|------|------|------|
| Q1 | Gateway / ListenerSet 的 TLS 证书能不能改由 GSM 提供？ | **能，但只能间接** | 证书的**权威存储位置**可以换成 GSM；**消费方式**不变——Gateway API 的 `certificateRefs` 仍只认 Kubernetes Secret（`【规范】`，论证见 17 号 §3） |
| Q2 | 用哪种接入方式？ | **GKE Secret Sync**（`SecretProviderClass` + `SecretSync`） | 唯一 GKE 原生、产物就是 K8s Secret 的方式；CSI add-on 只挂文件，Gateway 的证书引用不读卷（`【官方】`） |
| Q3 | Gateway / ListenerSet 的 YAML 要改吗？ | **基本不用改** | 只需保证被引用的那个 K8s Secret 是同步出来的；`mode: Terminate` + `certificateRefs` 写法不变 |
| Q4 | 版本门槛有几条线？ | **三条互相独立** | Istio `1.31+` ／ Gateway API `v1.5.0+`（Standard channel） ／ **GKE `1.33+`**（Secret Sync 最低版本）——别把 GKE 版本记成 Istio 版本（`【官方】`） |
| Q5 | 最容易踩的坑？ | ① `secretObject.type` 取值 ② 轮换 ≠ 自动生效 | 官方原话：消费方"必须自行检测并重新加载"更新后的 Secret（`【官方】`） |
| Q6 | 如果硬性要求“K8s 里不许有 Secret 材料”，这条路还行吗？ | **不行** | Secret Sync 必然在集群里留下真实 K8s Secret（私钥进 etcd）；这是 API 契约层限制而非实现缺口 → 完整判定与出路见 **§0.1** |

**一句话**：

> 把 GSM 变成证书的**权威存储**，把 GKE Secret Sync 当**同步层桥梁**，
> Gateway / ListenerSet 的引用模型一行不动——这就是全部。
>
> **前提（务必先看）**：这条路径**必然在集群里留下一份真实的 Kubernetes Secret**（私钥进 etcd）。
> 若约束是“私钥不得落 K8s Secret”，本文方案**不适用** → 判定与出路见 **§0.1**。

---

## 0.1 硬约束判定：如果“K8s 里不允许存在 Secret 材料”，本文方案直接出局

> **一句话结论**：你的判断是对的。Secret Sync 只是把 GSM 变成**权威存储**，它**必然**在集群里留下一份真实的 Kubernetes Secret。只要硬性约束是“私钥不得进 etcd”，本文（路径 A）**在语义上就不满足**，本目录现成方案中**没有**一条能同时满足，必须换架构或走合规豁免。

### 0.1.1 为什么副本是必然的（三层证据）

| 层 | 事实 | 出处 |
|---|---|---|
| ① 同步产物 | `SecretSync` 控制器“creates a Kubernetes Secret”；同步出来的是**真实 Secret 对象**，内容即 GSM 里的私钥明文（base64 编码，不是加密） | GKE Secret Sync 官方文档（`【官方】`） |
| ② 存储位置 | 官方 Security considerations 原文：*“Storage: Kubernetes secrets are stored in etcd, which is GKE’s primary datastore. By default, GKE encrypts data at rest. For enhanced security, encrypt Kubernetes secrets at the application layer by using a key that you manage in Cloud KMS.”* | 同上（`【官方】`） |
| ③ 消费契约 | Gateway API 的 `certificateRefs` 语义是“引用集群内的 Secret 对象”；Istio 官方 Secure Ingress 文档的 “Key formats” 小节只列了 Kubernetes Secret 形态（TLS Secret 的 `tls.key` / `tls.crt`，或 generic Secret 的 `key` / `cert`），**没有任何“从文件或外部密钥系统直接读取”的形式** | Gateway API 规范 + Istio 官方文档（`【规范】`+`【官方】`） |

**推论**：这不是“某个版本没实现”的功能缺口，而是**API 契约层面的限制**——证书由 Istio 网关终止、且用 `certificateRefs` / `credentialName` 引用时，集群内**必然**要有一个承载私钥的 Secret 对象。**不存在“打开某个开关就零 K8s Secret”的解法。**

### 0.1.2 各方案“私钥是否落 etcd”判定表

| 方案 | 集群里有私钥副本吗 | 满足“K8s 不落 Secret 材料” | 备注 |
|---|---|---|---|
| **GKE Secret Sync**（本文主体方案） | **有**（真实 K8s Secret） | ❌ **不满足** | 只换权威存储位置，消费形态不变 |
| GSM add-on / CSI driver 挂载文件 | **无**（只在 Pod 的 in-memory 卷 / 文件系统） | ✅ 满足 | 但 `certificateRefs` 读不到文件，Gateway 用不了 |
| 开源 CSI driver 的 `syncSecret` | **有**（会生成 K8s Secret） | ❌ 不满足 | 且需 Pod 挂载，Gateway 没有 Pod |
| 自建 Controller / External Secrets Operator | **有** | ❌ 不满足 | 与路径 A 同性质 |
| etcd 应用层加密（Cloud KMS 托管密钥） | 有，但是密文 | ⚠️ 部分满足：满足“加密存储”，**不**满足“不落对象” | 官方推荐的加固做法 |
| 换 TLS 终止位置（集群外终止：GFE / 外部 LB / Cloud Run + Certificate Manager） | **无** | ✅ 满足 | 架构改动最大（17 号路径 C） |

### 0.1.3 三条现实出路

1. **合规豁免 + 加固**（成本最低，最常见）：承认副本存在，但把它压到可接受范围
   - GSM 是唯一权威源；K8s Secret 只是**受控副本**，轮换与审计以 GSM 为准
   - 开启 etcd **应用层加密**（Cloud KMS 托管密钥），让副本在 etcd 里不可读
   - 收紧 RBAC：仅 istiod / 网关 SA 可读该 Secret，禁止泛读
   - 必须同时开 `--enable-secret-sync-rotation`，否则副本会变成“过期私钥”，比不迁移更危险
   - 结论走安全 / 合规评审，形成书面豁免（与本目录 `adr/` 的流程一致）
2. **把 TLS 终止移出集群**（唯一能同时满足“零 K8s Secret”与“证书集中管理”的架构）：集群外用 GFE / 外部负载均衡 / Cloud Run 终止 TLS，证书放 Certificate Manager / GSM；集群内只跑明文 mTLS，用 SPIFFE 身份代替静态证书。代价：失去 Istio 网关的 TLS 终止与 SNI 路由能力，需重新评估多集群与灰度。
3. **注入层**（17 号路径 B）：CSI 挂载文件 + 自建 agent 把文件内容喂给 Envoy（SDS over 文件），全程不落 etcd；但 Istio 不支持这种凭据源，需自研 / 改造，属高成本路径。

### 0.1.4 对本目录既有结论的影响

- 本文主体（路径 A）的**适用条件**应表述为：**“允许集群内存在受控（可加密、可审计、权限收敛）的 Secret 副本”**。若约束是绝对的，本文不适用。
- [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) §2 的三条路径 A / B / C 同理：A 留副本，C 不留副本但要换架构，B 不留副本但要自研。
- 后续若真要做“零 Secret 副本”，应单独立项评估路径 C + Certificate Manager 方案，而不是在 Secret Sync 上继续调参。

---

## 1. 问题边界

### 1.1 issue #3 的原始问题

> 在 Istio 1.31+、Gateway API v1.5.0+（ListenerSet 进入 Standard channel）及 CSM 相关组件环境下，Gateway/ListenerSet 的 TLS 证书能否改由 Google Secret Manager 提供？如果可以，应采用哪种接入方式（Secret Sync、GSM add-on 或其他机制），需要满足哪些版本与配置前提，又有哪些限制和风险？

### 1.2 本文探索的是哪个"独立问题"

issue #3 探索的是一个**具体落地问题**，与 17 号的"能力边界"问题分工如下：

| | [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) | 本文（19 号） |
|---|---|---|
| 回答的问题 | Istio / CSM **支不支持**在 Gateway API / ListenerSet 上配置外部凭据源？为什么只能这样？ | **已经决定要切**，那么 GKE 侧**怎么配**、版本门槛是什么、切换后有哪些坑？ |
| 结论形态 | 论证 + 三条路径（A 同步 / B 注入层 / C 换 TLS 终止位置） | 路径 A 的**可执行手册**：命令、YAML、验证、风险 |
| 证据重心 | Gateway API 规范 / Istio release notes / CSM 支持矩阵 | Google Secret Sync 官方文档 + Gateway API ListenerSet 文档 + issue #3 两轮作答 |

### 1.3 术语先对齐（issue 里最容易混的两组）

| 容易混 | 区别 |
|---|---|
| **Secret Manager add-on** vs **Secret Sync** | add-on：把 GSM secret **挂成 Pod 内的文件**（in-memory volume）；Secret Sync：把 GSM secret **转换成 Kubernetes Secret 对象**。官方明确说这两者是 **alternative**，需要"K8s Secret 形态"就必须用 Sync（`【官方】`） |
| **GKE Secret Sync** vs **开源 Secrets Store CSI Driver 的 `syncSecret`** | 后者是 CSI driver 的可选能力，**需要 Pod 挂载**才会生成 Secret；Gateway 没有 Pod，因此不适用（`【推断】`——依据其工作原理，未找到针对 Gateway 场景的官方说明） |

---

## 2. 结论

### 2.1 能不能

**能，但只能通过 Kubernetes Secret 桥接。** 必须把两件事分开看：

- **证书存储位置** → 可以换成 Google Secret Manager（这是"迁移"的部分，成立）
- **证书消费方式** → 不变，Istio 的 Gateway API 实现仍然通过 Kubernetes Secret 取证书

Gateway API 的 `certificateRefs` 标准只支持 Kubernetes TLS Secret，**没有**定义 GSM 作为原生证书引用类型（`【规范】`）。

> **补充（重要）**：这条“能，但只能间接”的前提是**允许集群内存在受控的 Secret 副本**。若硬性约束是“私钥不得落 etcd”，路径 A 直接出局，判定与出路见 **§0.1**。

### 2.2 三种接入方式对比

| 接入方式 | 产物 | 能否喂给 Gateway / ListenerSet | 建议 | 依据 |
|---|---|---|---|---|
| GSM Secret Manager add-on（CSI 挂载） | Pod 内文件 | ❌ 不能——`certificateRefs` 不读卷 | 不推荐单独使用 | `【官方】` |
| **GKE Secret Sync**（SPC + SecretSync） | 真实 Kubernetes Secret | ✅ 能，直接被引用 | **推荐** | `【官方】` |
| 自建 Controller / External Secrets Operator | 真实 Kubernetes Secret | ✅ 能 | 可作替代（非 GKE 时的选择） | `【推断】` |
| 开源 Secrets Store CSI Driver `syncSecret` | 真实 Kubernetes Secret，但需 Pod 挂载触发 | ❌ Gateway 场景无 Pod | 不适用 | `【推断】` |

### 2.3 Gateway / ListenerSet 的 YAML 不需要改

这是本次 issue 里最值得抄进方案的一条：**引用机制一行不动**，只需要保证"被引用的那个 K8s Secret 的内容来源变成了 GSM"。

```yaml
tls:
  mode: Terminate
  certificateRefs:
    - kind: Secret
      group: ""
      name: gateway-tls
```

---

## 3. 版本与前置条件矩阵

| 组件 | 要求 | 依据 |
|---|---|---|
| Istio | `1.31+`（建议 `1.32.x` 补丁），并确认具体发行版**实现了 ListenerSet** | Istio supported releases；细节见 17 号 §2.3 |
| Gateway API | `v1.5.0+` **Standard channel**（ListenerSet 进入 Standard 的版本） | `【规范】` |
| 平台 Gateway API < 1.5 的替代 | **Solo 发行版**提供 `EnterpriseListenerSet`；**仅适用 Solo，上游 Istio 不适用** | Solo 文档（`【官方】`） |
| **GKE（Secret Sync）** | **`1.33+`** | `【官方】` Secret Sync 文档 |
| Workload Identity Federation for GKE | 必须启用（Autopilot 默认开启） | `【官方】` |
| gcloud CLI | `>= 378.0.0` | `【官方】` |
| GSM IAM | KSA 绑定 `roles/secretmanager.secretAccessor` | `【官方】` |
| GSM secret 版本 | **必须与集群在同一 region** | `【官方】` |
| 集群类型 | Standard 与 Autopilot 都支持 | `【官方】` |

> ⚠️ **最容易记混的一条**：GKE Secret Sync 的最低版本是 **GKE 1.33**，跟 Istio 1.31+ 是**两条独立的版本线**，不要互相换算。

---

## 4. 切换步骤（可执行）

### Step 0 · 前置检查

```bash
gcloud container clusters describe "CLUSTER_NAME" \
  --location="CLUSTER_LOCATION" \
  --format="value(secretSyncConfig,workloadPoolConfig.workloadPoolId)"
```

期望：`secretSyncConfig` 非空，且 workload pool 已存在（没有就先补 `--workload-pool=PROJECT_ID.svc.id.goog`）。

### Step 1 · 在 GSM 存放证书与私钥

```bash
gcloud secrets create "gateway-tls-cert" --replication-policy=automatic --location="CLUSTER_REGION"
gcloud secrets create "gateway-tls-key"  --replication-policy=automatic --location="CLUSTER_REGION"

gcloud secrets versions add "gateway-tls-cert" --data-file="fullchain.pem"
gcloud secrets versions add "gateway-tls-key"  --data-file="tls.key"
```

注意：

- 证书用**完整链**（leaf + intermediate），否则客户端报链不完整。
- 私钥单独放一个 secret —— Secret Sync 的 `secretObject.data` 支持多组 `sourcePath → targetKey`，天然适合"证书/私钥分两个 GSM secret"的形态。
- **region 必须与集群一致**（官方硬要求）。

### Step 2 · 启用 Secret Sync（含轮换）

```bash
gcloud container clusters update "CLUSTER_NAME" \
  --location="CLUSTER_LOCATION" \
  --workload-pool="PROJECT_ID.svc.id.goog" \
  --enable-secret-sync \
  --enable-secret-sync-rotation \
  --secret-sync-rotation-interval=120s
```

- `--enable-secret-sync`：**只**开启同步，**不做**轮换。
- `--enable-secret-sync-rotation`：**另外显式**开启轮换（默认间隔 **2 分钟**）。
- `--secret-sync-rotation-interval`：自定义间隔，**最小 1 分钟**。
- 关闭同步：`--no-enable-secret-sync`（关闭轮换用 `--no-enable-secret-sync-rotation`）。

（以上均为官方文档原文口径。）

### Step 3 · KSA 与 IAM 绑定

```bash
kubectl create serviceaccount "gsm-sync" -n "gateway-system"

gcloud iam service-accounts add-iam-policy-binding \
  "gsm-sync@PROJECT_ID.iam.gserviceaccount.com" \
  --role="roles/secretmanager.secretAccessor" \
  --member="serviceAccount:PROJECT_ID.svc.id.goog[gateway-system/gsm-sync]"
```

### Step 4 · 建 SecretProviderClass 与 SecretSync

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: gateway-tls
  namespace: gateway-system
spec:
  provider: gke
  parameters:
    secrets: |
      - resourceName: "projects/PROJECT_ID/secrets/gateway-tls-cert/versions/latest"
        path: "tls.crt"
      - resourceName: "projects/PROJECT_ID/secrets/gateway-tls-key/versions/latest"
        path: "tls.key"
```

```yaml
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: gateway-tls
  namespace: gateway-system
spec:
  serviceAccountName: gsm-sync
  secretProviderClassName: gateway-tls
  secretObject:
    type: kubernetes.io/tls
    data:
      - sourcePath: "tls.crt"
        targetKey: "tls.crt"
      - sourcePath: "tls.key"
        targetKey: "tls.key"
```

字段语义（官方原文口径）：

- `SecretProviderClass.spec.parameters.secrets` 是**字符串块**（`|`），里面是 `{resourceName, path}` 列表；`path` 是**本地别名**，Secret Sync 用它来定位。
- `SecretSync.spec.secretObject.data[]` 是 `sourcePath`（对应 SPC 里的 `path`）→ `targetKey`（写进 K8s Secret 的 key）。
- `secretObject.type`：官方举例 `Opaque` / `tls` / `docker-registry`；**这里写 `kubernetes.io/tls` 是因为 Gateway API 要求该类型**——若控制器不认，见 §7.2 待验证项 ①。
- `resourceName` 里用 `versions/latest` 还是固定版本号，见 §7.2 待验证项 ②。
- `SecretSync` 与 `SecretProviderClass` **必须在同一 namespace**，生成的 K8s Secret 也在该 namespace。

```bash
kubectl apply -f "spc.yaml"
kubectl apply -f "secret-sync.yaml"
```

### Step 5 · Gateway / ListenerSet 指向同步出来的 Secret

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: external-gw
  namespace: gateway-system
spec:
  gatewayClassName: istio
  allowedListeners:
    - namespace: gateway-system
      name: "shared-listener-set"
  listeners:
    - name: https
      port: 443
      protocol: HTTPS
      tls:
        mode: Terminate
        certificateRefs:
          - kind: Secret
            group: ""
            name: gateway-tls
```

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: ListenerSet
metadata:
  name: shared-listener-set
  namespace: gateway-system
spec:
  parentRef:
    name: external-gw
    namespace: gateway-system
  listeners:
    - name: https
      port: 8443
      protocol: HTTPS
      hostname: "shop.example.com"
      tls:
        mode: Terminate
        certificateRefs:
          - kind: Secret
            group: ""
            name: gateway-tls
```

跨 namespace 引用时（Secret 在 `cert-ns`，ListenerSet 在别处），在 **Secret 所在 namespace** 放 ReferenceGrant，且 `from.kind` 必须写 `ListenerSet`（**Gateway 上的 Grant 不会被 ListenerSet 继承**）：

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: ReferenceGrant
metadata:
  name: allow-listenerset-cert
  namespace: cert-ns
spec:
  from:
    - group: gateway.networking.k8s.io
      kind: ListenerSet
      namespace: gateway-system
  to:
    - group: ""
      kind: Secret
      name: gateway-tls
```

---

## 5. 官方 Secret Sync 的行为细节（读文档得到的确定事实）

| # | 事实 | 原文口径 | 对本方案的意义 |
|---|---|---|---|
| 1 | 同步是**轮询**的，不是事件驱动的 | `--secret-sync-rotation-interval` 决定控制器**多久检查一次** | 证书生效存在**最长一个间隔**的延迟 |
| 2 | 默认轮换间隔 **2 分钟**，最小 **1 分钟** | 官方 create / update 示例 | issue #3 里写的 `120s` = 官方默认 |
| 3 | 内容**哈希比较**，无变化不更新 Secret | 官方原文："compares hashes of the secret content to update secrets only when changes occur" | 避免无谓写 etcd |
| 4 | **消费方必须自行 reload** | 官方原文："Applications using these secrets must detect and reload the updated secret values from the Kubernetes Secret. The application's design determines how this is handled." | **Secret 更新 ≠ Envoy 换证书**；istiod / Envoy 的 SDS 重载行为必须实测（§7.2 ③） |
| 5 | GSM secret 版本必须与集群**同 region** | 官方原文 | 跨区不可用 |
| 6 | 自动轮换需**另外显式开启** | `--enable-secret-sync` 不含轮换 | 漏开是最常见疏漏 |

---

## 6. 验证清单

```bash
# 1) 同步控制器状态
kubectl describe secretsync "gateway-tls" -n "gateway-system"

# 2) 目标 K8s Secret 是否被创建、类型与键是否正确
kubectl get secret "gateway-tls" -n "gateway-system" \
  -o jsonpath='{.type}{" "}{.metadata.resourceVersion}{"\n"}'

# 3) 证书内容与指纹（应与 GSM 中的证书一致）
kubectl get secret "gateway-tls" -n "gateway-system" \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -issuer -dates -fingerprint

# 4) Gateway / ListenerSet 是否就绪
kubectl get gateway -A
kubectl get listenerset -A

# 5) 数据面实际握手的证书
openssl s_client -connect "shop.example.com:443" -servername "shop.example.com" </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates -fingerprint
```

> 第 3 步与第 5 步的指纹**必须一致**——这是唯一能证明"Envoy 真的换上了新证书"的检查方式（第 2 步的 Secret 更新证明不了）。

---

## 7. 限制、风险与待验证

### 7.1 风险清单

| # | 风险 | 说明 | 缓解 |
|---|---|---|---|
| 1 | **私钥仍落 etcd** | GSM 同步后私钥进入 Kubernetes Secret 对象 | 启用 etcd 加密 + 收紧 RBAC + 限制 Secret 读权限（见 17 号 §5.4）；**若该约束是绝对的，本文方案直接出局** → 见 §0.1 |
| 2 | **轮换 ≠ 自动生效** | 控制器按间隔更新 Secret；消费方需自行 reload | 实测 istiod / Envoy 的 SDS 重载；必要时叠加主动 reload 手段 |
| 3 | **namespace 约束** | SPC / SecretSync / Secret 同 ns；跨 ns 需 ReferenceGrant，且 `from.kind` 必须是 `ListenerSet` | 证书放在与 ListenerSet 同 ns，或提前布好 Grant |
| 4 | **Secret 缺失 / 格式错 → Listener 不就绪** | 证书或私钥缺失时 listener 进入非就绪 | 上线前跑 §6 全量验证；准备回滚到自管 Secret 的开关 |
| 5 | **控制器 / WIF 故障影响更新** | 权限或控制器异常会卡住轮换 | 监控 Secret 的 `resourceVersion` 是否随轮换前进；KSA 的 IAM 变更纳入变更流程 |
| 6 | **同 region 限制** | GSM secret 必须与集群同 region | 建 GSM secret 时就选对 region（`--location`） |
| 7 | **非 GKE 环境不适用** | 本方案是 GKE 专有 | 其他环境用 ESO / cert-manager 走同样的"产出端"思路 |
| 8 | **版本三条线** | Istio / Gateway API / GKE 各自有最低版本 | 上线前用 §3 矩阵逐条核对 |

### 7.2 待验证清单（必须在测试集群实测）

| # | 待验证 | 为什么重要 | 怎么验 |
|---|---|---|---|
| ① | `secretObject.type` 到底接受 `kubernetes.io/tls` 还是只接受官方举例的 `tls` | Gateway API 要求 Secret type 为 `kubernetes.io/tls`；若控制器只透传 `tls`，K8s 会因未知类型拒绝创建，**整条路直接不通** | 建一个测试 SecretSync，看 `kubectl get secret -o jsonpath='{.type}'` |
| ② | `resourceName` 能否用 `versions/latest` | 官方文档只给了固定版本号格式；固定版本号**不会自动轮换** | 用 `latest` 建一个 SPC，观察轮换是否生效 |
| ③ | istiod / Envoy 是否会自动重载新证书 | 官方只说"消费方自行 reload"；istiod 的 SDS 推送行为未在官方文档中说明 | 轮换一次证书，比对 §6 第 3 / 5 步的指纹 |
| ④ | 集群里 SecretSync CRD 的实际版本与字段 | 官方文档字段与集群内 CRD schema 可能不一致 | `kubectl explain secretsync.spec --api-version=secret-sync.gke.io/v1` |
| ⑤ | CSI driver `syncSecret` 是否真的必须有 Pod | 目前只有【推断】 | 查集群内 CSI driver 版本与其 `syncSecret` 实现 |

---

## 8. issue #3 两份作答的差异与取舍

issue #3 的 body 里包含两轮独立作答，结论一致，差异如下（本文已按官方文档裁决）：

| 差异点 | 作答 A | 作答 B | 本文采用 |
|---|---|---|---|
| 结论表述 | "能，但只能间接实现" | "可以，但需要通过 Kubernetes Secret 进行桥接" | 两者等价，本文统一表述为"**能，但只能间接**" |
| `SecretSync` 字段 | 未给完整 schema | 给了 `secretObject.data[].sourcePath/targetKey` | **B 的写法与官方文档一致**（本文 Step 4 据此展开） |
| GSM add-on | 不适合 | 不推荐单独使用 | 一致（官方口径：add-on 与 sync 是 alternative） |
| CSI driver `syncSecret` | 推断"需 Pod 挂载" | 未提 | 保留为【推断】，列入 §7.2 ⑤ |
| 版本 | 提到 Istio 1.31+ / Gateway API 1.5+ | 补 **GKE 1.33+**、WIF、`secretmanager.secretAccessor` | **采用 B 的更完整矩阵**（GKE 1.33 已由官方文档核实） |
| 轮换间隔 | 未给具体值 | `120s` | 官方默认确为 **2 分钟**；最小 1 分钟 |
| 私钥风险 | 提到 | 提到 | 一致（见 §7.1 第 1 条） |

> ⚠️ 两份作答都**没有**给出 `SecretProviderClass` 与 `SecretSync` 的完整 YAML。本文 §4 Step 4 已按官方文档补齐，并把两处存疑（type 取值、`versions/latest`）显式列为待验证。

---

## 9. 最终建议

1. **保留 Gateway / ListenerSet 的 Kubernetes Secret 引用模型**，只把证书的**权威存储位置**切换到 Google Secret Manager。
2. 实施顺序：**GSM 存证书 → 启用 Secret Sync → SPC + SecretSync → 引用改指向 → 指纹级验证**。
3. **不建议**为了接入 GSM 而给 Istio Gateway 增加一套自定义证书读取机制（成本高、脱离生态、升级易碎）。
4. **不要**把"CSM 支持 Gateway API"等同于"CSM 支持 GSM 原生证书引用"——真正承担同步的是 **GKE Secret Sync**。
5. 上线前先在测试集群把 §7.2 的 ① ③ 两项跑通（它们决定这条路通不通、以及轮换是否真能生效）。
6. **先确认约束边界再动手**：如果合规要求“私钥不得进 etcd”，不要按本文实施——先看 §0.1 的三条出路，并同步启动豁免评审或路径 C 的立项。

推荐路径：

```
Google Secret Manager
        |
        v
GKE Secret Sync  (SecretProviderClass + SecretSync)
        |
        v
Kubernetes TLS Secret  (type: kubernetes.io/tls, tls.crt + tls.key)
        |
        v
Gateway / ListenerSet  (certificateRefs)
        |
        v
Istio Envoy  (TLS Termination)
```

---

## 10. 参考

- Google Cloud · 同步 Secret Manager secret 到 Kubernetes Secret（Secret Sync）：<https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets>
- Google Cloud · Secret Manager add-on（CSI 组件）：<https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component>
- Gateway API · ListenerSet 用户指南：<https://gateway-api.sigs.k8s.io/guides/user-guides/listener-set/>
- Gateway API · ListenerSet API 类型参考：<https://gateway-api.sigs.k8s.io/reference/api-types/listenerset/>
- Solo · Enterprise Listener Set（仅 Solo 发行版）：<https://docs.solo.io/istio/1.33.x/traffic-management/ingress/enterprise-listener-set/>
- 本目录相关：[17 号](17-gateway-listenerset-cert-source-and-secret-manager.md)（能力边界与三条路径）· [18 号](18-gateway-listenerset-cert-source-and-secret-manager.md)（17 号在线复核记录）· [README.md](README.md)
- 原始 issue：<https://github.com/aibangjuxin/knowledge/issues/3>
- Istio · 安全入口与 Key formats（凭据源只有 Kubernetes Secret）：<https://istio.io/latest/docs/tasks/traffic-management/ingress/secure-ingress/>
