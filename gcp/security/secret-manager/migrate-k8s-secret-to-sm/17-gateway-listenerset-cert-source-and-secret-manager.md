# 17 · Gateway API / ListenerSet 的证书来源：能否改走 Google Secret Manager

> **文档性质**：一次**可行性探索（fact-finding）**——只回答"能不能 / 怎么切换"，不修改本目录其他既有方案文档。
> **版本**：**v2（2026-12-23 修订）**——按 [18 号在线复核](18-gateway-listenerset-cert-source-and-secret-manager.md) 的更正重写，并逐条核对官方文档（Secret Sync 指南、Istio supported releases、Gateway API 文档、CSM supported features）。**与初版冲突之处以本版为准。**
> **核对时间**：2026-12-23
> **版本基准**：Istio `1.31+`（建议 `1.32.x`）· Gateway API `v1.5.0+`（ListenerSet 进入 Standard channel 的版本）· CSM（分三种形态，支持矩阵各不相同，不能一概而论）· Secret Manager add-on / Secret Sync
> **与本目录的关系**：本目录主线是"把 K8s Secret 迁到 GSM"（见 [README.md](README.md) / [02-architecture-options.md](02-architecture-options.md) / [adr/](adr/README.md)）。
> 本文补的是主线里**没覆盖到的一块**：**网关入口（Gateway / ListenerSet）这一层的证书**能不能也走 GSM。

---

## 0. TL;DR

| # | 问题 | 结论 | 一句话理由 |
|---|------|------|-----------|
| Q1 | Istio / CSM 支不支持在 Gateway API（含 ListenerSet）上配置"外部凭据源"（如 GCP Secret Manager）？ | ❌ **不支持，且不是配置问题，是实现问题** | Gateway API 规范里证书入口只有 `certificateRefs`，其 **Core support 定义就是"一个指向 `kubernetes.io/tls` Secret 的引用"**；Istio 只实现了这一条，没有任何指向 GSM / SecretProviderClass / 自定义 CRD 的证书引用 |
| Q2 | 是不是必须"SecretProviderClass + SecretSync"来实现切换？ | ⚠️ **半对**：它是**唯一 GKE 原生的桥梁**，但它是**同步层**（GSM → 生成一个真的 K8s Secret），不是"数据源切换开关" | SecretSync 会**创建真实的 Kubernetes Secret 对象**——这正是本目录 [ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) 把它定位为"过渡桥梁"的原因 |
| Q3 | 如果走 CSI add-on 挂文件（真正不落 Secret），还能配合 Gateway API / ListenerSet 吗？ | ❌ **不能**：Gateway API **没有"证书文件路径"字段**，只有 `certificateRefs` | `certificateRefs` 是唯一的证书入口，而它只指向 K8s Secret；文件路径（`serverCertificate`/`privateKey`）是 **Istio API** `networking.istio.io` 独有的字段 |
| Q4 | SecretSync 能关闭"集群内不得有 K8s Secret"的 violation 吗？ | ❌ **不能** | 它创建的正是 Kubernetes Secret 对象，只是来源变成 GSM；GSM 侧的 IAM / CMEK / 审计 / 版本化仍然成立，但"集群内无 Secret"这一条不成立 |
| Q5 | 除了 A / B 两条互斥路径，还有第三条路吗？ | ✅ **有，但要换 TLS 终止位置** | GKE Gateway + Certificate Manager（TLS 在 LB 上终止、私钥不进集群）或 TLS passthrough（后端自己终止）；见 `6` |

**一句话总结**：

> **"让 ListenerSet 直接读 GSM"这件事不存在。**
> 证书的**读取端**（istiod → Envoy SDS）只认 K8s Secret，这个改不了。
> 能改的只有**证书的产出端**：要么让 GSM 把值**同步成**一个 K8s Secret（SecretSync / ESO / cert-manager），
> 要么让 GSM 把值**挂成文件**再改用 Istio API 的文件路径模式（CSI add-on），
> 要么**把 TLS 终止移出 Istio**。
> 而 **Gateway API 路线（含 ListenerSet）只有第一种选择**——这是选型时必须先接受的硬约束。

### 0.1 相对初版的更正清单（初版这些说法不要再引用）

| # | 初版说法 | 修正后 | 依据 |
|---|---------|--------|------|
| 1 | ListenerSet 是 Gateway API `v1.7.0` 才有的 | ListenerSet 自 **Gateway API `v1.5.0`** 起进入 **Standard channel**（GA / Extended Support） | [Gateway API ListenerSet 类型文档](https://gateway-api.sigs.k8s.io/reference/api-types/listenerset/) |
| 2 | "Istio ≤1.29 完全不支持 ListenerSet" | ≤1.28 读的是**实验版 `XListenerSet`**（`gateway.networking.x-k8s.io/v1alpha1`）；**Istio 1.30** 才切到 `ListenerSet` v1（`gateway.networking.k8s.io/v1`），依赖升到 Gateway API **v1.5.1**，且 **`XListenerSet` 对象不会自动迁移**，需重建 | [Istio 1.30 upgrade notes](https://istio.io/latest/news/releases/1.30.x/announcing-1.30/upgrade-notes) |
| 3 | "Istio 内置 vendor Gateway API v1.7.0" | 官方 supported-releases 表：**Istio 1.32 ↔ Gateway API v1.6.1**；1.32.2 安装文档用的是 **v1.7.0 experimental** CRD（另一条线）。不要写成"Istio 内置 v1.7.0" | [Istio supported releases](https://istio.io/latest/docs/releases/supported-releases/) |
| 4 | 引 Istio 源码报错原文 `invalid certificate reference %v, only secret is allowed` 作为证据 | **该原文在当前 master 上未能复现，不再当作引文**。结论不变，但改用三条可复核证据支撑（见 `3`）；公开可见的报错形态更接近 `invalid certificate reference /Secret/ns/name. secret ns/name not found` | [Istio 仓库 conversion.go](https://github.com/istio/istio/blob/master/pilot/pkg/config/kube/gateway/conversion.go) |
| 5 | CSM 笼统写成"Gateway API public preview" | CSM 要分**三种形态**（in-cluster / managed / GAMMA），版本线也明显落后于开源 Istio → `2.4` | [CSM in-cluster supported features](https://docs.cloud.google.com/service-mesh/v1.29/docs/supported-features-in-cluster)、[CSM managed supported features](https://docs.cloud.google.com/service-mesh/v1.27/docs/supported-features-managed) |
| 6 | SecretProviderClass 写成 YAML list | `spec.parameters.secrets` 在 GKE 托管格式里是**字符串块**（`secrets: |`），不是 list | [Secret Sync 指南](https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets) |
| 7 | 同一个 GSM secret 同时映射 `tls.crt` + `tls.key` | **不可交付**：合并 PEM 会被原样写进两个 key，`tls.crt` 里带私钥。要么**拆成两个 GSM secret**，要么改用 ESO `filterPEM` | 同上 + [ESO 模板](https://external-secrets.io/main/guides/templating/) |
| 8 | SecretSync 叫 `ingress-tls-sync`，验证命令却查另一个 Secret 名 | **`SecretSync.metadata.name` 就是生成出来的 Kubernetes Secret 的名字** | 同上 |
| 9 | "SecretSync 建了默认会轮询" | 轮换需**显式开启** `--enable-secret-sync-rotation`（默认间隔 2 分钟、最小 1 分钟） | 同上 |
| 10 | 路径 B 说成"CSM 官方推荐的 mounted credentials 模式" | CSM 官方示例挂的是 **Kubernetes Secret volume**，不是 CSI volume；换成 CSI 属于**工程组合**，评审时要标注 | [CSM gateway TLS termination](https://docs.cloud.google.com/service-mesh/v1.27/docs/operate-and-maintain/gateway-tls-termination) |
| 11 | 未区分两套 API 的 namespace 语义 | Istio API `credentialName` 解析的是 **gateway workload 所在 namespace** 的 Secret；Gateway API `certificateRefs` 按**引用对象所在 namespace** 解析，跨 ns 需 ReferenceGrant | Istio 文档 / Gateway API 文档 |

---

## 1. 问题拆解

把原始问题拆成三个可验证的子问题，避免混谈：

| 子问题 | 性质 | 验证手段 |
|--------|------|----------|
| **Q1 Istio 支不支持"外部凭据源"作为证书引用？** | 能力边界 | Gateway API 规范的 support 声明 + Istio 实现 + 官方示例（见 `3`） |
| **Q2 "切换开关"具体是什么组件？** | 架构选型 | 对比 SecretProviderClass / SecretSync / CSI add-on / ESO / cert-manager 的产物形态（见 `4.2`） |
| **Q3 ListenerSet 这条新路有什么额外约束？** | 版本与坑 | Istio release notes / supported releases + Gateway API 文档 + CSM 支持矩阵（见 `2.3`、`2.4`、`7`） |

---

## 2. 先对齐词汇：三套"API 面"不是一回事

这是最容易出错的地方——**Gateway API、Istio API、GKE Gateway / CSM 托管能力**是三层东西，混用会得出错误结论。

| 面 | CRD / group | 证书入口字段 | 证书最终形态 |
|----|------------|--------------|--------|
| **Gateway API** | `gateway.networking.k8s.io/v1`：`Gateway` `GatewayClass` `HTTPRoute` `GRPCRoute` `**ListenerSet**` | `listeners[].tls.certificateRefs[]` → **K8s Secret** | Kubernetes Secret（Core support） |
| **Istio API** | `networking.istio.io/v1`：`Gateway` `ServiceEntry` … | `servers[].tls.credentialName`（SDS 拉 K8s Secret）**或** `serverCertificate` / `privateKey`（**文件路径**） | K8s Secret，或 Pod 内文件 |
| **GKE Gateway** | `gatewayClassName: gke-l7-*` 的 `Gateway` | `certificateRefs`（K8s Secret）、`networking.gke.io/pre-shared-certs`、`networking.gke.io/certmap` 等注解 | K8s Secret，或 Google Cloud SSL certificate / Certificate Manager |

### 2.1 ListenerSet 是什么（顺带纠正常见误解）

- **不是** Gateway API 里"给 Gateway 配证书"的东西，而是**一组可挂到父 Gateway 上的 listener**（用于多租户自助配置、突破单 Gateway 的 listener 数量上限等场景）。
- ListenerSet 自 **Gateway API v1.5.0** 起进入 **Standard channel**；CRD `listenersets.gateway.networking.k8s.io`，namespaced，printer column 含 Accepted / Programmed。
- `ListenerSet.spec.listeners[]` 是 `ListenerEntry`（含 `name`、`hostname`、`port`、`protocol`、`tls`），其中的 `tls.certificateRefs` 与 Gateway 的证书引用**是同一套规则**。
- `ListenerSet` **不改变证书模型**——它只是把同样的 listener 规则搬到了另一个可复用单元上。

### 2.2 ListenerSet 的挂载规则（跨租户场景必读）

- 父 Gateway **默认不允许** ListenerSet 挂载，必须显式配置 `Gateway.spec.allowedListeners.namespaces.from`（`Same` / `All` / `Selector`）。
- ListenerSet 通过 `spec.parentRef` 指向父 Gateway；Route 再通过 `parentRefs` 指向 ListenerSet，可用 `sectionName` 选具体 listener。
- 跨 namespace 引用证书 Secret 需要 **ReferenceGrant**，且 **Gateway 上的 ReferenceGrant 不会被 ListenerSet 继承**；Grant 的 `from.kind` 必须写 `ListenerSet`，且放在 **Secret 所在 namespace**。
- listener 冲突按 Gateway API 规则处理：父 Gateway 的 listener 优先，其次按 ListenerSet 创建时间、namespace/name 排序；冲突的 listener 会被拒绝并反映在 status 条件里。

### 2.3 版本事实（Istio 侧）

| Istio 版本 | 与本议题相关的事实 |
|-----------|-------------------|
| ≤ 1.28 | 读的是**实验版 `XListenerSet`**（`gateway.networking.x-k8s.io/v1alpha1`），不是现在的 `ListenerSet` |
| **1.30** | 切换为读 `ListenerSet` v1（`gateway.networking.k8s.io/v1`）；Gateway API 依赖升到 **v1.5.1**，集群 CRD 需同步升到 v1.5.x，否则 `TLSRoute` / `ReferenceGrant` 等资源对 istiod 不可见；**`XListenerSet` 对象不会自动迁移**，需重建为 `ListenerSet` |
| **1.31** | 修复 manual deployment 模式下 ListenerSet 的 HTTPS listener **不下发 TLS 证书**（Issue #59535）；Gateway API 版本线为 v1.6.0 |
| **1.32** | 修复 ListenerSet 的 hostname / protocol 冲突判定、Gateway 与 ListenerSet 同 namespace 同名被误判等问题；supported-releases 表中 **Istio 1.32 ↔ Gateway API v1.6.1**（1.32.2 安装文档用 v1.7.0 experimental CRD，属另一条线） |

> **结论：要用 ListenerSet + TLS，Istio 至少 1.31，建议 1.32.x 最新补丁。**
> 理由要写对：**1.30** 是"能读 v1 ListenerSet"的起点，**1.31** 是"manual deployment 下证书能可靠下发"的起点。

### 2.4 CSM 的三种形态（别再笼统说"CSM 支持 Gateway API preview"）

| CSM 形态 | Gateway API / ListenerSet 口径 |
|---|---|
| **In-cluster control plane**（自装 istiod；GKE on Google Cloud 已 deprecated） | 官方 supported-features 页面（本次查到 1.29.10）仍写：自 v1.20+ 起 Kubernetes Gateway API 为 **public preview**；表中只列 Ingress、`Gateway` with `class: istio`、`HttpRoute` using `parentRef`、mesh traffic、Istio CRD `targetRef`，**没有列 ListenerSet**。preview 要求使用 automated deployment，且不要在同一集群混用 Istio Gateway CR 与 Kubernetes Gateway API CR |
| **Managed control plane**（`TRAFFIC_DIRECTOR` 或旧 `ISTIOD` 实现） | 官方 supported-features 页面单列 "Kubernetes Gateway API" 一行，但**没有点名 ListenerSet**；页面同时说明未明确列出的功能只提供 best-effort support。新装默认是 `TRAFFIC_DIRECTOR`，`ISTIOD` 只给存量用户。**不能把开源 Istio 1.32 的 ListenerSet 能力等同于 CSM managed 的支持承诺** |
| **Gateway API for Mesh / GAMMA** | 东西向 mesh 配置模型（Route 的 `parentRef` 指向 Service），**不是**南北向 ingress ListenerSet 的支持声明，不要拿它证明 ListenerSet 可用 |

版本现实：CSM 的版本线明显落后于开源 Istio（本次查到 in-cluster supported-features 为 **CSM 1.29.10**，managed supported-features 文档版本为 **v1.27**）。**在拿到下面这组事实之前，不要承诺 CSM 上 ListenerSet 受支持：**

```bash
# 这是 managed 还是 in-cluster？control plane implementation 是什么？
gcloud container fleet mesh describe --project "example-project"

# 集群里实际装了哪套 Gateway API CRD、bundle 版本是多少？
kubectl get crd listenersets.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{"\n"}'
kubectl get gatewayclass
kubectl get listenersets.gateway.networking.k8s.io -A
```

- 开源 Istio 自管 → 1.31 / 1.32 的结论可直接用。
- CSM → ListenerSet 按"**未被官方支持矩阵点名**"处理：需要测试集群验证 + 升级 / 故障兜底预案。

---

## 3. 证书引用为什么只能指向 K8s Secret

### 3.1 证据 A：Gateway API 规范的 support 声明

Gateway API 对 listener 证书的措辞（`CertificateRefs`）：

- **Core support**：*"A single CertificateRef to a Kubernetes Secret has 'Core' support"* → 单个指向 `type: kubernetes.io/tls` 的 Secret。
- **Implementation-specific support**：*"more than one ref or other resource types"* → **规范允许**引用别的资源类型，但属于"实现自定义"，**规范不强制**。

`SecretObjectReference` 的 Group 默认 `""`、Kind 默认 `Secret`，并注明 *"The Group and Kind must be registered in the cluster for this reference to be valid."*——即引用别的 CRD 需要实现方自己落地解析逻辑。

### 3.2 证据 B：官方示例与生态集成都把证书落在 K8s Secret

- Istio / Gateway API 官方 ingress 示例：证书是 Kubernetes Secret。
- cert-manager 的 Gateway / ListenerSet 集成：即使它自己能签发证书，产物仍然是 K8s Secret；且要求 `certificateRefs.kind` 若填写必须是 `Secret`。

### 3.3 证据 C：istiod 的证书来源在类型上就是 `*corev1.Secret`

Istio 的网关转换实现（`pilot/pkg/config/kube/gateway/conversion.go`）读取的输入是 Secret 集合（`krt.Collection[*corev1.Secret]`），ListenerSet 的处理与 Gateway 走**同一套逻辑**。初版引用的英文报错原文本次**未能在 master 复现**，因此不再当作引文使用；公开可见的报错形态更接近：

```text
invalid certificate reference /Secret/example-ns/example-tls. secret example-ns/example-tls not found
```

### 3.4 结论

| 证书引用写法 | 规范允许 | Istio 实现 | 结果 |
|-------------|:-------:|:---------:|------|
| `certificateRefs → K8s Secret (kubernetes.io/tls)` | ✅ Core | ✅ | **可用（唯一可用路径）** |
| `certificateRefs → 自定义 CRD（如某个 GSM CRD）` | ✅ Implementation-specific | ❌ | istiod 拒绝，listener 不下发 |
| `certificateRefs → ConfigMap` | ❌ | ❌ | 不支持（CA 证书场景才允许 secret/configmap） |
| Gateway API 里指定证书**文件路径** | ❌ **字段不存在** | ❌ | 只能走 Istio API |
| `credentialName`（SDS） | ❌ Gateway API 无此字段 | 仅 Istio API | 只能走 Istio API |

---

## 4. "切换开关"到底该放在哪一层

把证书链路拆成两段，就能看清可替换点在哪：

```text
[ GSM ] ──(产出端·可替换)──> [ K8s Secret 对象 ] ──(读取端·不可替换)──> [ istiod ] ──> [ Envoy SDS ]
                                       ^^^^^^^^^^^^
                          SecretSync / ESO / cert-manager 都能替换这一段
                      CSI add-on 则是"绕过"这一段（直接给 Pod 挂文件）
```

- **读取端（istiod → Envoy）**：不可换。Envoy 通过 SDS 拿证书，istiod watch K8s Secret 后推送。**这里是 Gateway API 路线的天花板。**
- **产出端（谁生产这个 Secret）**：可换。这就是"切换"的真正位置。

所以你问的"是不是需要 SecretProviderClass + SecretSync"——**方向是对的，但它的定位是"产出端的一个实现"，不是"一个开关"**。

### 4.1 产出端实现对比

| 方案 | 产物 | 集群内是否留下承载私钥的 Secret | Gateway API / ListenerSet 可用 | 评价 |
|------|------|:---:|:---:|------|
| 手工 / CI 同步 K8s Secret | K8s Secret | ❌ 有 | ✅ | 无自动轮换，不推荐 |
| **SecretSync（GKE 原生）** | K8s Secret（`type` 可配） | ❌ 有 | ✅ | 官方、轮换自动；但**不关闭 violation** |
| **CSI add-on 挂文件** | Pod 内文件（只读） | ✅ **无** | ❌ **不兼容**（Gateway API 无路径字段） | 真正关闭 violation 的唯一 Istio 内方案，但**必须改用 Istio API Gateway** |
| ESO（External Secrets Operator） | K8s Secret | ❌ 有 | ✅ | 与 SecretSync 同性质；**唯一能拆合并 PEM** 的方案，非 GKE 原生 |
| cert-manager | K8s Secret | ❌ 有 | ✅ | 偏"签发"而非"搬运"，依赖 CA 链 |

---

## 5. 路径 A：ListenerSet + SecretSync（GSM 同步成 K8s Secret）

**适用条件**：必须用 Gateway API / ListenerSet，证书源头必须是 GSM，能接受集群内仍有一个承载私钥的 Kubernetes Secret，并把它登记为过渡态。

**前提**（据 [Secret Sync 指南](https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets)）：

- GKE **1.33+**，且集群已启用 secret synchronization。
- Workload Identity Federation for GKE 已启用（Autopilot 默认，Standard 需显式开启）。
- 一个专用 KSA，通过 Workload Identity principal 获得目标 GSM secret 上的 `roles/secretmanager.secretAccessor`（按 secret 粒度授权，不要给项目级宽权限）。
- `SecretProviderClass`、`SecretSync`、生成的 Secret 必须在**同一 namespace**；ListenerSet 若在其他 namespace，再补 ReferenceGrant。
- **GSM secret 的版本必须与集群在同一 region**（官方文档明确要求）。
- 自动轮换需**另外显式开启**。

### 5.1 启用 Secret Sync 与轮换

```bash
gcloud container clusters update "example-cluster" \
  --location="example-region" \
  --enable-secret-sync \
  --enable-secret-sync-rotation \
  --secret-sync-rotation-interval=120s
```

> 只写 `--enable-secret-sync` **不会自动轮换**；轮换由 `--enable-secret-sync-rotation` 开启，间隔由 `--secret-sync-rotation-interval` 控制（默认 2 分钟、最小 1 分钟）。

### 5.2 SecretProviderClass + SecretSync（修正版 YAML）

GSM 侧先拆成两个 secret：`example-tls-cert` 只放证书链 PEM，`example-tls-key` 只放私钥 PEM。轮换用 `versions/latest` 指向最新版；**写死版本号就拿不到新版本**（官方模板里写的是 `versions/VERSION_NUMBER`；`latest` 别名是否被该 provider 接受，先在测试集群验证一次，不接受就退回固定版本 + 手动发版）。**另注：secret 版本必须与集群位于同一 region**。

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: example-tls-spc
  namespace: example-ns
spec:
  provider: gke
  parameters:
    secrets: |                        # ← 字符串块，不是 YAML list
      - resourceName: "projects/example-project/secrets/example-tls-cert/versions/latest"
        path: "tls.crt"
      - resourceName: "projects/example-project/secrets/example-tls-key/versions/latest"
        path: "tls.key"
---
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: example-tls                  # ← 生成的 K8s Secret 就叫这个名字
  namespace: example-ns
spec:
  serviceAccountName: example-tls-sync-ksa
  secretProviderClassName: example-tls-spc
  secretObject:
    type: kubernetes.io/tls          # ← 官方模板写占位符 KUBERNETES_SECRET_TYPE（取值示例 Opaque / tls / docker-registry）；Gateway API 场景要用 kubernetes.io/tls
    data:
      - sourcePath: "tls.crt"
        targetKey: "tls.crt"
      - sourcePath: "tls.key"
        targetKey: "tls.key"
```

> ⚠️ 字段名对照（常见写错点，抄错必然失败）：
> `provider: gke` / `driver: secrets-store-gke.csi.k8s.io` / `kind: SecretSync` + `apiVersion: secret-sync.gke.io/v1` / `apiVersion: secrets-store.csi.x-k8s.io/v1`。
> `provider: cloud-secret-manager` + `driver: secretmanager.storage.gcp.io` 是**开源 ESO/CSI 格式**，GKE 托管 add-on 不认。
> 若控制器不认 `kubernetes.io/tls` 类型（或你需要 PEM 拆分 / 原子替换），改用 **External Secrets Operator**（`filterPEM` / `pkcs12cert` / `pkcs12key`），它对 Secret 类型和内容模板的控制更细。
> 详见本目录 [12-quick-start-two-paths.md](12-quick-start-two-paths.md) 第 6 节。

> ⚠️ **不要把同一个 GSM secret 同时映射成 `tls.crt` 和 `tls.key`**：若该 secret 存的是 cert + key 合并 PEM，两个 key 会是同一份完整 PEM（`tls.crt` 里带私钥）。SecretSync **没有模板 / PEM 拆分能力**——要么拆成两个 GSM secret，要么改用 ESO `filterPEM` / `pkcs12cert` / `pkcs12key`（`filterPEM "PRIVATE KEY"` 的头要写对，否则 `tls.key` 为空）。

### 5.3 Gateway 授权 + ListenerSet 引用

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: shared-gateway
  namespace: gateway-ns
spec:
  gatewayClassName: istio
  allowedListeners:
    namespaces:
      from: Selector
      selector:
        matchLabels:
          belongs-to: shared-gateway
  listeners:
  - name: http
    port: 80
    protocol: HTTP
    allowedRoutes:
      namespaces:
        from: All
---
apiVersion: gateway.networking.k8s.io/v1
kind: ListenerSet
metadata:
  name: example-listeners
  namespace: example-ns
  labels:
    belongs-to: shared-gateway
spec:
  parentRef:
    group: gateway.networking.k8s.io
    kind: Gateway
    name: shared-gateway
    namespace: gateway-ns
  listeners:
  - name: https
    hostname: example.example.com
    port: 443
    protocol: HTTPS
    tls:
      mode: Terminate
      certificateRefs:
      - kind: Secret
        name: example-tls            # ← 就是 SecretSync 的名字
    allowedRoutes:
      namespaces:
        from: Same
```

如果 ListenerSet 与 Secret 不同 namespace，在 **Secret 所在 namespace** 补 ReferenceGrant。注意 `from.kind` 是 `ListenerSet`，**Gateway 上的 Grant 不会被 ListenerSet 继承**：

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: ReferenceGrant
metadata:
  name: allow-example-listenerset-cert
  namespace: cert-ns                   # Secret 所在 namespace
spec:
  from:
  - group: gateway.networking.k8s.io
    kind: ListenerSet
    namespace: example-ns              # ListenerSet 所在 namespace
  to:
  - group: ""
    kind: Secret
    name: example-tls
```

### 5.4 这条路的代价（必须写进方案）

1. **violation 不关闭。** 集群里有真实的 `kubernetes.io/tls` Secret，私钥在 etcd 里。GSM 侧的 IAM、CMEK、审计、版本化都还在，但"集群内无 K8s Secret"这一条不成立。与 [ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) 口径一致：**过渡桥梁，带退出计划**。
2. **轮换延迟是三段叠加**：GSM 新版本发布 → SecretSync 轮询（开启 rotation 后默认 2 分钟）→ istiod watch 到 Secret 变更 → Envoy SDS 热加载。前两段决定 SLA。
3. **cert / key 非原子轮换。** 两个 GSM secret 分别更新时，中间窗口可能同步出"新证书 + 旧私钥"的不匹配组合。istiod / Envoy 对不匹配证书的处置（拒绝下发、保留旧证书、listener 报错）**必须在测试集群验证**。缓解：两 secret 在同一发布动作里快速连续更新、rotation interval 压到 60s、轮换后用 `9` 的指纹命令确认；或改用单 PEM + ESO `filterPEM` 换原子性。
4. **删除语义要当心。** 官方文档明确：**删 `SecretSync` 会连带删掉生成的 Secret**；而集群级 `--no-enable-secret-sync` **只停 controller，不删已生成的 Secret**（需手动清理）。若 ListenerSet 还在引用被删的 Secret，线上证书会直接消失 → GitOps 里必须写死删除顺序。

---

## 6. 路径 B / C：不落 K8s Secret 的两条路

### 6.1 路径 B · 注入层：GSM → CSI add-on 挂文件 → Istio API 的文件路径

**适用条件**：目标是彻底关闭"集群内不得有 K8s Secret" violation，能放弃 Gateway API / ListenerSet，入口改用 Istio API。

**做法**：

1. 启用 Secret Manager add-on（CSI driver `secrets-store-gke.csi.k8s.io`）；自动轮换需 GKE `1.32.2-gke.1059000+`，默认间隔 120s、最小 60s。add-on 本身**不支持** "Sync as Kubernetes Secret"——那是 Secret Sync 的事，两者不要混。
2. 建 `SecretProviderClass`（同 `5.2` 的 SPC，`provider: gke`），但**不建 SecretSync**。
3. gateway Pod 挂 CSI 卷，把 `tls.crt` / `tls.key` 挂到固定路径；gateway 的 KSA 需要 GSM `secretAccessor`。
4. Istio API Gateway 指向文件路径：

```yaml
apiVersion: networking.istio.io/v1
kind: Gateway
metadata:
  name: example-ingress
  namespace: example-ns
spec:
  selector:
    istio: ingressgateway
  servers:
  - port:
      number: 443
      name: https
      protocol: HTTPS
    hosts:
    - example.example.com
    tls:
      mode: SIMPLE
      serverCertificate: /etc/secrets/example-tls/tls.crt
      privateKey: /etc/secrets/example-tls/tls.key
```

**代价**：

1. **与 Gateway API / ListenerSet 互斥。** 要用 ListenerSet 就不能走这条；CSM in-cluster preview 还明确要求不要在同一集群混用 Istio Gateway CR 与 Gateway API CR。
2. **gateway Deployment 必须能改。** 自管 Deployment 直接加 CSI 卷；automated deployment / CSM 托管 gateway 能否注入 CSI 卷，**要按目标版本实测**，挂不上时 Pod 会卡在 `ContainerCreating`。
3. **轮换热加载要实测。** 这条路 istiod 不再经手证书，文件更新后 Envoy 是否自动换证书、延迟多久，**只能实测，不能推断**（不要假设"symlink 原子替换 = 证书热更新"）。
4. **"官方推荐"要降一档表述。** CSM 官方 TLS termination 文档确实把 *"Deployment with mounted credentials"* 列为 Preferred，但**示例挂的是 Kubernetes Secret volume**，不是 CSI volume；换成 CSI 属于**工程组合**，评审时要标注。
5. **namespace 语义不同。** Istio API `credentialName` 解析的是 **gateway workload 所在 namespace** 的 Secret，不一定是 Gateway 对象所在 namespace；Gateway API `certificateRefs` 则按引用对象所在 namespace 解析。迁移时容易错位。

### 6.2 路径 C · 换 TLS 终止位置（"两者都要"时的第三条路）

如果"要 ListenerSet"和"不在集群落私钥"都想要，唯一办法是**让 Istio 不做 TLS 终止**：

- **GKE Gateway + Certificate Manager**：用 `gke-l7-*` GatewayClass 时，TLS 在 Google Cloud Load Balancer 上终止，证书可来自 Certificate Manager（`networking.gke.io/certmap` 注解）或预共享 SSL certificate，私钥不进集群。代价：证书体系从 GSM 换成 Certificate Manager，且这是 **GKE Gateway controller** 的能力面，不是 Istio / CSM 的；**ListenerSet 在该 controller 上的支持情况需另行核对，不要默认可用**。
- **TLS passthrough**：Gateway / ListenerSet 用 `TLSRoute` 做 SNI 透传，证书由后端自己终止，后端可用 CSI 文件读 GSM 证书。代价：网关层失去 L7 路由与可观测性，后端要自己扛 TLS。

这两条适合作为"如果 violation 是硬红线"的评审备选，而不是默认推荐。

### 6.3 决策表

| 你的硬约束 | 选哪条 | 接受什么代价 |
|---|-------|------------|
| 必须 Gateway API / ListenerSet，证书源头是 GSM | **路径 A**：SPC + SecretSync（cert / key 拆两个 GSM secret） | 集群内留一个 K8s Secret，violation 不关闭，登记过渡态 + 退出计划 |
| 必须关闭 K8s Secret violation | **路径 B**：CSI 文件 + Istio API Gateway | 放弃 ListenerSet；gateway Deployment 要能改；轮换热加载实测 |
| 两者都要 | **路径 C**：GKE Gateway + Certificate Manager，或 TLS passthrough | 架构边界变化；证书体系或 L7 能力要让步 |
| 证书可由 CA 自动签发 | cert-manager 直接写 Secret | 产物仍是 K8s Secret；ListenerSet 注解式签发需 cert-manager **v1.20.0-beta.0+** 且开对应 feature、Gateway API v1.5+ |
| GSM 里只有合并 PEM 且不能拆 | ESO `filterPEM` | 引入 ESO；产物仍是 K8s Secret |

---

## 7. 如果最终要走 Gateway API / ListenerSet：这些坑必须提前处理

1. **父 Gateway 必须授权**：`Gateway.spec.allowedListeners`（默认不允许 ListenerSet 挂载）。
2. **跨 namespace 需要 ReferenceGrant，且 `from.kind` 必须是 `ListenerSet`**；**Gateway 上的 ReferenceGrant 不会被 ListenerSet 继承**，Grant 要放在 **Secret 所在 namespace**。
3. **冲突检测**：ListenerSet 与 Gateway 之间、ListenerSet 与 ListenerSet 之间的 **hostname / protocol 冲突**会导致 listener 被拒（Istio 1.32 才修复相关判定）。证书域名和 listener 规划要一起排。
4. **不要与 Istio API Gateway 混用**：CSM 的 preview 明确要求"不要在同一集群混用 Istio Gateway CR 与 Kubernetes Gateway API CR"。
5. **版本下限**：ListenerSet + TLS 建议 **Istio ≥ 1.31**（1.31 修了 manual deployment 下 HTTPS 不发证书的问题），**1.32.x** 更稳。
6. **CRD 要跟着升**：Istio 1.30 起依赖 Gateway API **v1.5.x**；不升 CRD，`TLSRoute` / `ReferenceGrant` 对 istiod 不可见。`XListenerSet` 不会自动迁移到 `ListenerSet`，需重建。
7. **CSM 支持矩阵没有 ListenerSet**：CSM 的 supported-features 页面（in-cluster / managed）都**未列 ListenerSet** → 在 CSM 托管集群里使用 ListenerSet 属于**超出官方支持范围**，需自行承担风险（升级窗口、故障兜底）。
8. **RBAC**：istiod 需要读目标 namespace 的 Secret 的权限；SecretSync 的 KSA 需要 GSM `secretAccessor`（走 WI，见 [adr/ADR-002](adr/ADR-002-identity-model.md)）。
9. **证书源地域**：GSM secret 的版本必须与集群在同一 region，否则同步会失败。

---

## 8. 版本与前置条件矩阵

| 能力 | 最低版本 | 备注 |
|------|---------|------|
| Gateway API `ListenerSet`（Standard channel） | Gateway API **v1.5.0** | 不是 v1.7；官方称 GA / Extended Support |
| Istio 读 `XListenerSet`（实验版） | ≤ 1.28 | `gateway.networking.x-k8s.io/v1alpha1` |
| Istio 读 `ListenerSet` v1 | **1.30** | 需 Gateway API CRD ≥ v1.5.x；XListenerSet 需重建 |
| ListenerSet + TLS 证书可靠下发 | **1.31** | 1.31 修复 manual deployment 的 HTTPS 证书问题（#59535） |
| ListenerSet 冲突判定正确 | **1.32** | hostname / protocol / 同名冲突 |
| Istio 1.32 对应的 Gateway API 版本 | **v1.6.1** | supported-releases 表；1.32.2 安装文档用 v1.7.0 experimental CRD |
| Secret Manager add-on（CSI 挂文件） | GKE `1.27.14-gke.1042001` | 路径 B 前提 |
| add-on 自动轮换 | GKE `1.32.2-gke.1059000` | 路径 B 前提 |
| SecretSync CRD | GKE **1.33+** | 路径 A 前提 |
| SecretSync 自动轮换 | 需 `--enable-secret-sync-rotation` | 默认间隔 2 分钟（最小 1 分钟） |
| WI for GKE | Standard 需显式开启 / Autopilot 默认 | 路径 A、B 共同前提 |
| GSM secret 地域 | 与集群同 region | Secret Sync 文档明确要求 |
| CSM Gateway API | v1.20+，**public preview**（in-cluster） | supported-features 未列 ListenerSet |
| cert-manager 注解式签发 | **v1.20.0-beta.0+** | 需 Gateway API v1.5+ 且开 feature |

---

## 9. 结论（直接回答原始问题）

**Q：Istio / CSM 的版本是否支持从 Gateway API ListenerSet 配置外部凭据（走 GSM）？**

> **不支持。** 不是版本问题，也不是"还没到某个版本"的问题——**Istio 的证书读取端在实现上就只接受 Kubernetes Secret**，Gateway API 与 ListenerSet 共用这套逻辑。
> 即使 Gateway API 规范留了 "Implementation-specific" 的口子，Istio 没有实现，CSM 也没有额外实现。

**Q：是不是需要 SecretProviderClass + SecretSync 来实现切换？**

> **作为"让 Istio 能读到 GSM 里的证书"的 GKE 原生桥梁，是的，目前只有这条路**（同类替代：ESO / cert-manager）。
> 但要清醒地标注它的性质：**它不是"切换数据源"，而是"GSM → K8s Secret 的同步"**；集群里仍会存在承载私钥的 Secret 对象，
> 因此 **SecretSync 单独使用无法关闭"集群内禁止 K8s Secret"的 violation**——这与本目录既有结论一致（[ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md)、[README.md](README.md) 第 4 节第 1 条）。

**推荐做法（按目标倒推）**：

| 你的目标 | 推荐路径 |
|---------|---------|
| 必须用 Gateway API / ListenerSet | **路径 A**：SecretProviderClass + SecretSync（`secretObject.type: kubernetes.io/tls`）+ `certificateRefs`；并把它登记为"过渡态"，附退出计划 |
| 目标是彻底关闭 K8s Secret violation | **路径 B**：CSI add-on 挂文件 + **改用 Istio API Gateway**（放弃 Gateway API / ListenerSet） |
| 两者都要 | **路径 C**：GKE Gateway + Certificate Manager，或 TLS passthrough（把 TLS 终止移出 Istio） |
| 证书本来就该由 CA 签发续期 | **cert-manager 直接写 Secret**——GSM 适合存"已存在的秘密"，cert-manager 适合管"证书生命周期"，两者不要叠床架屋 |

**一句话建议**：**先把"入口 TLS 证书"这条链路单独拎出来评估**——它是本目录迁移方案里唯一"要么留一个 K8s Secret，要么放弃 Gateway API，要么换 TLS 终止位置"的例外点，容易在评审时被漏掉。

---

## 10. 上线前验证清单（可直接执行）

```bash
# ① 能力盘点：先分清开源 Istio 还是 CSM、哪个版本、CRD bundle 是多少
istioctl version
kubectl get crd listenersets.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{"\n"}'
kubectl get gatewayclass
gcloud container fleet mesh describe --project "example-project"   # CSM 时确认 control plane 形态

# ② 路径 A：同步链路
kubectl get secretproviderclass,secretsync -n example-ns
kubectl describe secretsync example-tls -n example-ns
kubectl get secret example-tls -n example-ns \
  -o jsonpath='{.type}{" "}{.metadata.resourceVersion}{"\n"}'   # 期望 type=kubernetes.io/tls

# ③ ListenerSet / Gateway 状态：Accepted、Programmed、ResolvedRefs 都要看
kubectl get listenerset example-listeners -n example-ns -o yaml
kubectl get gateway shared-gateway -n gateway-ns -o yaml

# ④ 端到端：客户端实际拿到的证书
openssl s_client -connect example.example.com:443 -servername example.example.com </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates -fingerprint
istioctl proxy-config secret <gateway-pod> -n gateway-ns

# ⑤ 轮换实测（路径 A）：GSM 发新版本后，观察 Secret RV 与线上指纹先后变化
gcloud secrets versions add example-tls-cert --project example-project --data-file=/path/to/new-chain.pem
gcloud secrets versions add example-tls-key  --project example-project --data-file=/path/to/new-key.pem
# 等一个 rotation interval 后重复 ②④；只看 RV 变了不算数，指纹 / 到期日变了才算数

# ⑥ 轮换实测（路径 B）：观察 CSI 文件变化与线上指纹变化是否跟随
kubectl exec -n example-ns <gateway-pod> -- ls -l /etc/secrets/example-tls/
# 重复 ④；若指纹不跟随，说明文件热加载不成立，需要重启策略或改回 SDS 路径
```

> ⚠️ 第 ④⑤ 步是**唯一能证明"轮换真的生效"**的验证方式。只看 Secret 的 resourceVersion 变化不足以证明 Envoy 已经换了证书。
> 建议在测试集群演练一次删除语义：删 `SecretSync` 后 Secret 是否随之消失、ListenerSet status 如何变化、恢复需要多久——这决定 GitOps 里这两个资源的删除顺序。

---

## 11. 待确认 / 未决问题

| # | 问题 | 影响 | 怎么确认 |
|---|------|------|---------|
| 1 | 目标集群是开源 Istio 还是 CSM？CSM 是 managed（TD / ISTIOD）还是 in-cluster？版本多少？ | **比证书来源更靠前** | `10` ① 的三条命令 |
| 2 | 集群里 Gateway API CRD 的 bundle 版本是多少？ | 决定 `TLSRoute` / `ReferenceGrant` 是否对 istiod 可见 | `10` ① 的 bundle-version |
| 3 | CSM automated deployment 的 gateway 能否注入 CSI 卷（路径 B 可行性）？ | 决定路径 B 能否落地 | 目标 CSM 版本文档 + 测试集群实改一次 |
| 4 | 路径 A 非原子轮换窗口内，istiod / Envoy 对不匹配 cert+key 的处置是什么？ | 决定轮换是否会造成证书不可用 | 测试集群故意错序更新两个 GSM secret，观察 listener status 与线上指纹 |
| 5 | 路径 B 文件轮换后 Envoy 是否热加载、延迟多少？ | 决定轮换 SLA | `10` ⑥ 实测 |
| 6 | `SecretSync` 生成 Secret 的 `type` 在目标 GKE 版本上是否为 `kubernetes.io/tls`？ | 不符则 `certificateRefs` 可能不被接受 | `10` ② 核对；若不是，调整 `secretObject.type` 写法 |
| 7 | GKE Gateway controller 对 ListenerSet 的支持情况（路径 C 的前提）？ | 决定第三条路是否可行 | 查 GKE GatewayClass capabilities 与 Gateway API conformance 报告 |

---

## 12. 参考

**Gateway API**

- ListenerSet API 类型（Standard channel since v1.5.0）：<https://gateway-api.sigs.k8s.io/reference/api-types/listenerset/>
- ListenerSet 使用指南（allowedListeners、parentRef、冲突规则）：<https://gateway-api.sigs.k8s.io/guides/user-guides/listener-set/>

**Istio**

- Supported releases（Istio 1.30 / 1.31 / 1.32 对应的 Gateway API 版本）：<https://istio.io/latest/docs/releases/supported-releases/>
- Istio 1.30 upgrade notes（Gateway API CRD 必须升到 v1.5.x）：<https://istio.io/latest/news/releases/1.30.x/announcing-1.30/upgrade-notes>
- Gateway API 转换实现：<https://github.com/istio/istio/blob/master/pilot/pkg/config/kube/gateway/conversion.go>
- Gateway API 使用指南（需自行安装对应版本 CRD）：<https://istio.io/latest/docs/tasks/traffic-management/ingress/gateway-api/>

**Google Cloud / GKE / CSM**

- Secret Sync（同步为 Kubernetes Secret）：<https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets>
- Secret Manager add-on（CSI 挂载）：<https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component>
- CSM in-cluster supported features（Gateway API preview、未列 ListenerSet）：<https://docs.cloud.google.com/service-mesh/v1.29/docs/supported-features-in-cluster>
- CSM managed supported features：<https://docs.cloud.google.com/service-mesh/v1.27/docs/supported-features-managed>
- CSM gateway TLS termination（mounted credentials 示例）：<https://docs.cloud.google.com/service-mesh/v1.27/docs/operate-and-maintain/gateway-tls-termination>
- GKE Gateway security（Certificate Manager / pre-shared certs）：<https://docs.cloud.google.com/kubernetes-engine/docs/concepts/gateway-security>

**其他产出端**

- cert-manager Gateway / ListenerSet 支持：<https://cert-manager.io/docs/usage/gateway/>
- External Secrets Operator 模板（filterPEM）：<https://external-secrets.io/main/guides/templating/>

**本目录相关**

- [18-gateway-listenerset-cert-source-and-secret-manager.md](18-gateway-listenerset-cert-source-and-secret-manager.md) — 本文的在线复核记录（更正清单见本文 `0.1`）
- [README.md](README.md) — 本目录总览与关键版本约束
- [12-quick-start-two-paths.md](12-quick-start-two-paths.md) — add-on vs Secret Sync 的可复制 YAML + 错误写法对照
- [02-architecture-options.md](02-architecture-options.md) — 4 种目标架构对比
- [adr/ADR-004-secret-sync-transitional-bridge.md](adr/ADR-004-secret-sync-transitional-bridge.md) — SecretSync 定位为"过渡桥梁"的决策记录
- [adr/ADR-006-rotation-and-application-readiness.md](adr/ADR-006-rotation-and-application-readiness.md) — 轮换与应用就绪度
