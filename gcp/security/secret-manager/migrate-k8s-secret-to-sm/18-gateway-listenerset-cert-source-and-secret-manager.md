# 18 · Gateway API / ListenerSet 证书来源复核：Secret Manager 能不能直达 ListenerSet

> **文档性质**：对 [17-gateway-listenerset-cert-source-and-secret-manager.md](17-gateway-listenerset-cert-source-and-secret-manager.md) 的**在线复核记录**。17 号的核心结论成立，但有几处版本、YAML 和 CSM 口径需要修正——**这些修正已于 2026-12-23 全部并入 17 号 v2**（更正对照见 17 号 `0.1` 章节）。本文保留核对过程与依据，**引用口径以 17 号 v2 为准**。
> **核对时间**：2026-12-23
> **核对范围**：Gateway API 官方文档、Istio 官方 release / supported-releases、Google Cloud 官方文档（Secret Sync、Secret Manager add-on、Cloud Service Mesh supported features、GKE Gateway security）、cert-manager / External Secrets Operator 官方文档。
> **原始问题**：Istio / Cloud Service Mesh 是否支持在 Gateway API `ListenerSet` 上配置外部凭据，让它读证书时走 GCP Secret Manager，而不是传统 Kubernetes Secret？是不是需要 `SecretProviderClass` + `SecretSync` 来切换？

---

## 0. 结论先行

**17 号的核心判断是对的：`ListenerSet` 不能直接读 Google Secret Manager。**

原因不在 ListenerSet 本身，而在 Gateway API 的证书入口只有一条：

```yaml
spec:
  listeners:
  - tls:
      mode: Terminate
      certificateRefs:
      - kind: Secret
        name: example-tls
```

Gateway API 规范把“单个 `certificateRefs` 指向 `kubernetes.io/tls` 类型的 Kubernetes Secret”定义为 **Core support**；引用其他资源类型属于 **Implementation-specific**，规范允许实现方自己扩展，但 Istio 没有实现一个指向 GSM / SecretProviderClass / 自定义 CRD 的证书引用。Gateway API 也没有“证书文件路径”字段。

所以可替换的只有**证书产出端**，不能替换**证书读取端**：

```text
Google Secret Manager
  ├─ SecretSync / ESO / cert-manager ──> Kubernetes Secret ──> ListenerSet.certificateRefs ──> istiod ──> Envoy SDS
  └─ Secret Manager add-on (CSI) ─────> Pod 内文件 ─────────> Istio API Gateway.serverCertificate/privateKey
                                      （这条路不能配 Gateway API / ListenerSet）
```

对原始问题的直接回答：

| 问题 | 回答 |
|---|---|
| Istio / CSM 能否让 ListenerSet 直接读 GSM？ | **不能。** 没有这样的字段，也没有这样的实现。 |
| 是不是需要 `SecretProviderClass` + `SecretSync`？ | **如果坚持 Gateway API / ListenerSet，且证书源必须是 GSM，这是 GKE 原生的桥梁。** 但它不是“切换数据源”，而是把 GSM 的值同步成一个真实的 Kubernetes Secret。 |
| SecretSync 能否关闭“集群内不得有 K8s Secret”的 violation？ | **不能。** 它创建的正是 Kubernetes Secret 对象，只是来源变成了 GSM。 |
| CSI 挂文件能否配 ListenerSet？ | **不能。** Gateway API 没有文件路径字段；CSI 文件只能配 Istio API `Gateway` 的 `serverCertificate` / `privateKey`。 |
| 有没有第三条路？ | 有，但要换 TLS 终止位置：把 TLS 终止移到 GKE Gateway / Google Cloud Load Balancer + Certificate Manager，或用 TLS passthrough 让后端自己终止。见第 6 节。 |

一句话选型：

> **要 ListenerSet，就接受一个由 GSM 同步出来的 K8s Secret；要彻底不在集群里落私钥，就放弃 ListenerSet，改用 Istio API + CSI 文件，或把 TLS 终止移出 Istio。**

---

## 1. 对 17 号文档的复核修正

17 号方向正确，但以下细节不应再按原文引用。

### 1.1 ListenerSet 的版本线写错了起点

修正后的版本线：

| 事项 | 正确口径 |
|---|---|
| Gateway API `ListenerSet` | 自 **Gateway API v1.5.0** 起进入 Standard channel；官方文档称其为 GA / Extended Support feature。不是 v1.7 才出现。 |
| Istio 1.28 及以前 | 读的是实验版 `XListenerSet`（`gateway.networking.x-k8s.io/v1alpha1`），不是现在的 `ListenerSet`（`gateway.networking.k8s.io/v1`）。 |
| Istio 1.30 | 切换为读 `ListenerSet` v1；Gateway API 依赖升到 **v1.5.1**，集群 CRD 必须同步升到 v1.5.x，否则 `TLSRoute` / `ReferenceGrant` 等资源对 istiod 不可见。`XListenerSet` 对象不会自动迁移，需要重建为 `ListenerSet`。 |
| Istio 1.31 | 修复 manual deployment 模式下 ListenerSet 的 HTTPS listener 不下发 TLS 证书的问题（Issue #59535）。Gateway API 版本线为 v1.6.0。 |
| Istio 1.32 | 修复 ListenerSet hostname / protocol 冲突判定、Gateway 与 ListenerSet 同 namespace 同名误判等问题。官方 supported-releases 表中，Istio 1.32 对应的 Gateway API 版本是 **v1.6.1**；Istio 1.32.2 文档的安装命令使用 Gateway API **v1.7.0 experimental** CRD。不要写成“Istio 内置 vendor Gateway API v1.7.0”。 |

实用下限不变：**ListenerSet + TLS 至少 Istio 1.31，建议 1.32.x 最新补丁。** 但理由要写对：1.30 是“能读 v1 ListenerSet”的起点，1.31 是“manual deployment 下证书能可靠下发”的起点。

### 1.2 17 号引用的 Istio 源码报错原文未能复现

17 号写 Istio 源码中有：

```text
invalid certificate reference %v, only secret is allowed
```

本次在线复核中，未能在当前 Istio master 的 `pilot/pkg/config/kube/gateway/conversion.go` 检索到这句原文，也未能复现 17 号给出的行号。公开可查到的 Istio Gateway 状态报错形态更接近：

```text
invalid certificate reference /Secret/apps-hcpapps-tls. secret kuadrant-system/apps-hcpapps-tls not found
```

因此 18 号不再把那句英文当作源码引文。结论本身仍成立，依据改为三条可复核证据：

1. Gateway API 规范：`certificateRefs` 的 Core support 是单个指向 `kubernetes.io/tls` Secret 的引用；其他资源类型只是 Implementation-specific。
2. Istio / Gateway API 官方示例与 cert-manager 集成都把 listener 证书落在 Kubernetes Secret 上；cert-manager 甚至要求 `certificateRefs.kind` 若填写必须是 `Secret`。
3. 没有任何 Istio / CSM 官方文档给出 `certificateRefs` 指向 GSM、SecretProviderClass 或其他外部凭据源的写法。

### 1.3 CSM 不能笼统写成“Gateway API public preview”

Cloud Service Mesh 至少要分三种口径，混在一起会误判支持范围：

| CSM 形态 | Gateway API / ListenerSet 口径 |
|---|---|
| **In-cluster control plane**（自装 istiod；GKE on Google Cloud 已 deprecated） | 官方 supported-features 页面（当前查到 1.29.10）仍写：自 v1.20+ 起 Kubernetes Gateway API 为 **public preview**；表中只列 Ingress、`Gateway` with `class: istio`、`HttpRoute` using `parentRef`、mesh traffic、Istio CRD `targetRef`，**没有列 ListenerSet**。preview 要求使用 automated deployment，且不要在同一集群混用 Istio Gateway CR 与 Kubernetes Gateway API CR。 |
| **Managed control plane**（`TRAFFIC_DIRECTOR` 或旧 `ISTIOD` 实现） | 官方 supported-features 页面单列 “Kubernetes Gateway API” 一行，但**没有点名 ListenerSet**；页面同时说明未明确列出的功能只提供 best-effort support。新装默认是 `TRAFFIC_DIRECTOR` 实现，`ISTIOD` 只给存量用户。不能把开源 Istio 1.32 的 ListenerSet 能力直接等同于 CSM managed 的支持承诺。 |
| **Gateway API for Mesh / GAMMA** | 这是东西向 mesh 配置模型（Route 的 `parentRef` 指向 Service），不是南北向 ingress ListenerSet 的支持声明。不要拿它证明 ListenerSet 可用。 |

还有一个版本现实：CSM 的版本线明显落后于开源 Istio。本次查到的 in-cluster supported-features 是 **CSM 1.29.10**，managed supported-features 文档版本为 **v1.27**。所以在 CSM 集群上谈 ListenerSet，第一步不是看 Istio 1.32 release notes，而是先确认：

```bash
# 这是 managed 还是 in-cluster？control plane implementation 是什么？
gcloud container fleet mesh describe --project "$PROJECT_ID"

# 集群里实际装了哪套 Gateway API CRD、bundle 版本是多少？
kubectl get crd listenersets.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{"\n"}'
kubectl get gatewayclass
kubectl get listenersets.gateway.networking.k8s.io -A
```

**在拿到这组事实之前，不要承诺 CSM 上 ListenerSet 受支持。** 如果是开源 Istio 自管，1.31 / 1.32 的结论可以直接用；如果是 CSM，ListenerSet 应按“未被官方支持矩阵点名”处理，需要测试集群验证 + 升级 / 故障兜底预案。

### 1.4 17 号 SecretSync YAML 有两处会直接踩坑

第一，`SecretProviderClass.spec.parameters.secrets` 在 GKE 托管格式里是**字符串块**，不是 YAML list。17 号写成 list 形式，与官方文档和本目录 [12-quick-start-two-paths.md](12-quick-start-two-paths.md) 的写法不一致。正确形态是：

```yaml
spec:
  provider: gke
  parameters:
    secrets: |
      - resourceName: "projects/example-project/secrets/example-tls-cert/versions/latest"
        path: "tls.crt"
```

第二，17 号把**同一个 GSM secret** 同时映射为 `tls.crt` 和 `tls.key`。如果那个 GSM secret 里装的是 cert + key 合并的 PEM，那么同步出来的 `tls.crt` 和 `tls.key` 会是同一份完整 PEM：`tls.crt` 里会带私钥，`tls.key` 里会带证书。某些解析器可能“碰巧能用”，但这不是可交付的写法，审计上也很难看。

SecretSync 没有模板 / PEM 拆分能力，所以只有两种干净做法：

| GSM 里怎么存 | 同步层怎么选 | 说明 |
|---|---|---|
| **证书链、 私钥拆成两个 GSM secret**（推荐） | SecretSync | `tls.crt`、`tls.key` 各来自一个 GSM secret，字段一一对应。缺点是轮换时两个 secret 不是原子更新，见第 4.3 节。 |
| **一个 GSM secret 装合并 PEM / PKCS#12** | External Secrets Operator | ESO 模板有 `filterPEM` / `pkcs12cert` / `pkcs12key`，能把一份 PEM 拆成 `tls.crt` / `tls.key`，轮换是原子的。代价是引入非 GKE 原生组件，且产物仍是 K8s Secret。 |

另外两个命名 / 语义修正：

- `SecretSync.metadata.name` 就是**生成出来的 Kubernetes Secret 的名字**。17 号把 SecretSync 命名为 `ingress-tls-sync`，验证命令却去查另一个名字的 Secret，前后对不上。18 号示例统一命名。
- SecretSync 的自动轮换需要显式开启 `--enable-secret-sync-rotation`；开启后默认间隔 2 分钟、最小 1 分钟。不是“建了 SecretSync 就默认轮询”。
- 官方文档已回答 17 号的未决问题之一：**删除 `SecretSync` 会删除同步出来的 Secret**；而在集群层面 disable secret synchronization 只停 controller，**不删已生成的 Secret**，需要手动清理。

### 1.5 Path B 的 “mounted credentials” 要降一档表述

CSM 官方 TLS termination 文档确实把 “Deployment with mounted credentials” 写为 Preferred，但它示例里挂的是 **Kubernetes Secret volume**，不是 Secret Manager CSI volume。把 volume 来源换成 CSI（`secrets-store-gke.csi.k8s.io`）在机制上说得通，却不是 CSM 文档直接给出的组合；尤其 automated deployment 的 gateway 能否塞进自定义 CSI 卷，必须在目标 CSM 版本上实测。

同理，CSI 文件轮换后 Envoy 是否热加载、延迟多少，17 号要求实测是对的，18 号继续保留：**不要假设 symlink 原子替换就等于证书热更新。**

还有一个 Istio API 的 namespace 细节：`credentialName` 解析的是 **gateway workload 所在 namespace** 的 Secret，不一定是 Gateway 对象所在 namespace。Gateway API 的 `certificateRefs` 则按引用对象所在 namespace 解析，跨 namespace 需要 ReferenceGrant。两套 API 的 namespace 语义不同，迁移时容易错位。

---

## 2. 先分清三套 API 面

| 面 | 资源 | 证书入口 | 证书最终形态 |
|---|---|---|---|
| Gateway API | `gateway.networking.k8s.io/v1` 的 `Gateway` / `ListenerSet` | `listeners[].tls.certificateRefs[]` | Kubernetes Secret（Core support） |
| Istio API | `networking.istio.io/v1` 的 `Gateway` | `servers[].tls.credentialName`（SDS）或 `serverCertificate` / `privateKey`（文件路径） | K8s Secret，或 Pod 内文件 |
| GKE Gateway | `gatewayClassName: gke-l7-*` 的 `Gateway` | `certificateRefs`（K8s Secret）、`networking.gke.io/pre-shared-certs`、`networking.gke.io/certmap` 等注解 | K8s Secret，或 Google Cloud SSL certificate / Certificate Manager |

ListenerSet 本身只是“可挂到父 Gateway 上的一组 listener”，用于多租户自助配置、突破单 Gateway 64 个 listener 上限等场景。它不改变证书模型：`ListenerSet.spec.listeners[].tls.certificateRefs` 与 Gateway 的规则完全一致。

ListenerSet 的挂载规则也要记住：

- 父 Gateway 默认不允许 ListenerSet 挂载，必须显式配置 `spec.allowedListeners.namespaces.from`（`Same` / `All` / `Selector`）。
- ListenerSet 通过 `spec.parentRef` 指向父 Gateway；Route 再通过 `parentRefs` 指向 ListenerSet，可用 `sectionName` 选具体 listener。
- 跨 namespace 引用证书 Secret 需要 ReferenceGrant，且 **Gateway 上的 ReferenceGrant 不会被 ListenerSet 继承**；Grant 的 `from.kind` 必须写 `ListenerSet`，并放在 Secret 所在 namespace。
- Listener 冲突按 Gateway API 规则处理：父 Gateway 的 listener 优先，其次按 ListenerSet 创建时间、namespace/name 排序；冲突的 listener 会被拒绝并反映在 status 条件里。

---

## 3. 路径 A：ListenerSet + SecretSync（GSM 同步成 K8s Secret）

适用条件：必须用 Gateway API / ListenerSet，证书源头必须是 GSM，能接受集群内仍有一个承载私钥的 Kubernetes Secret，并把它登记为过渡态。

前提：

- GKE **1.33+**，且集群已启用 secret synchronization；自动轮换需另行开启。
- Workload Identity Federation for GKE 已启用（Autopilot 默认，Standard 需显式开启）。
- 一个专用 KSA，通过 Workload Identity principal 获得两个 GSM secret 上的 `roles/secretmanager.secretAccessor`（按 secret 粒度授权，不要给项目级宽权限）。
- `SecretProviderClass`、`SecretSync`、生成的 Secret 在同一 namespace；ListenerSet 若在其他 namespace，再补 ReferenceGrant。

### 3.1 启用 Secret Sync 与轮换

```bash
gcloud container clusters update "$CLUSTER" \
  --location="$LOCATION" \
  --enable-secret-sync \
  --enable-secret-sync-rotation \
  --secret-sync-rotation-interval=120s
```

### 3.2 SecretProviderClass + SecretSync（修正版 YAML）

GSM 侧先拆成两个 secret：`example-tls-cert` 只放证书链 PEM，`example-tls-key` 只放私钥 PEM。轮换时用 `versions/latest` 指向最新版；写死版本号就拿不到新版本。

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: example-tls-spc
  namespace: example-ns
spec:
  provider: gke
  parameters:
    secrets: |
      - resourceName: "projects/example-project/secrets/example-tls-cert/versions/latest"
        path: "tls.crt"
      - resourceName: "projects/example-project/secrets/example-tls-key/versions/latest"
        path: "tls.key"
---
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: example-tls            # 生成的 K8s Secret 就叫这个名字
  namespace: example-ns
spec:
  serviceAccountName: example-tls-sync-ksa
  secretProviderClassName: example-tls-spc
  secretObject:
    type: tls                  # 官方示例的 tls 类型；落地后核对生成 Secret 的 type
    data:
      - sourcePath: "tls.crt"
        targetKey: "tls.crt"
      - sourcePath: "tls.key"
        targetKey: "tls.key"
```

### 3.3 Gateway 授权 + ListenerSet 引用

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
        name: example-tls
    allowedRoutes:
      namespaces:
        from: Same
```

如果 ListenerSet 与 Secret 不同 namespace，在 Secret 所在 namespace 补 ReferenceGrant。注意 `from.kind` 是 `ListenerSet`，不是 `Gateway`：

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: ReferenceGrant
metadata:
  name: allow-example-listenerset-cert
  namespace: cert-ns           # Secret 所在 namespace
spec:
  from:
  - group: gateway.networking.k8s.io
    kind: ListenerSet
    namespace: example-ns      # ListenerSet 所在 namespace
  to:
  - group: ""
    kind: Secret
    name: example-tls
```

### 3.4 这条路的代价（必须写进方案）

1. **violation 不关闭。** 集群里有真实的 `kubernetes.io/tls` Secret，私钥在 etcd 里。GSM 侧的 IAM、CMEK、审计、版本化都还在，但“集群内无 K8s Secret”这一条不成立。与 [ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) 口径一致：过渡桥梁，带退出计划。
2. **轮换延迟是三段叠加**：GSM 新版本发布 → SecretSync 轮询（开启 rotation 后默认 2 分钟）→ istiod watch 到 Secret 变更 → Envoy SDS 热加载。最后一段通常很快，前两段决定 SLA。
3. **cert / key 非原子轮换。** 两个 GSM secret 分别更新时，中间窗口可能同步出“新证书 + 旧私钥”的不匹配组合。Envoy / istiod 对不匹配证书的处置（拒绝下发、保留旧证书、listener 报错）必须在测试集群验证。缓解办法：两个 secret 在同一发布动作里快速连续更新、把 rotation interval 压到 60s、轮换后用第 7 节的端到端命令确认指纹变化；或改用单 PEM + ESO `filterPEM` 换原子性。
4. **删除语义要当心。** 删 `SecretSync` 会连带删掉生成的 Secret；如果 ListenerSet 还在引用它，线上证书会直接消失。GitOps 里要把 SecretSync 与 ListenerSet 的删除顺序写进 runbook。反过来，集群级 disable secret sync 不删已生成的 Secret，清理时别以为关掉开关就干净了。

---

## 4. 路径 B：CSI 挂文件 + Istio API Gateway（不落 K8s Secret）

适用条件：目标是彻底关闭“集群内不得有 K8s Secret” violation，能放弃 Gateway API / ListenerSet，入口改用 Istio API。

做法：

1. 启用 Secret Manager add-on（CSI driver `secrets-store-gke.csi.k8s.io`）；自动轮换需 GKE `1.32.2-gke.1059000`+，默认间隔 120s、最小 60s。add-on 本身不支持 “Sync as Kubernetes Secret”，那是 Secret Sync 的事，两者不要混。
2. 建 `SecretProviderClass`（同路径 A 的 SPC，`provider: gke`），但**不建 SecretSync**。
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

代价：

1. **与 Gateway API / ListenerSet 互斥。** 要用 ListenerSet 就不能走这条；CSM in-cluster preview 还明确要求不要在同一集群混用 Istio Gateway CR 与 Gateway API CR。
2. **gateway Deployment 必须能改。** 自管 Deployment 直接加 CSI 卷；automated deployment / CSM 托管 gateway 能否注入 CSI 卷，要按目标版本实测，挂不上时 Pod 会卡在 `ContainerCreating`。
3. **轮换热加载要实测。** 这条路 istiod 不再经手证书，文件更新后 Envoy 是否自动换证书、延迟多久，只能用第 7 节方法在目标集群验证，不能靠推断。
4. CSM 官方 “mounted credentials” 示例挂的是 K8s Secret volume；换成 CSI volume 属于工程组合，不是官方现成配方，评审时要标注。

---

## 5. 其他产出端：ESO 与 cert-manager

它们和 SecretSync 是同一性质——**产物都是 Kubernetes Secret**——区别只在证书从哪来、怎么拆：

| 方案 | 适合场景 | 注意 |
|---|---|---|
| ESO（External Secrets Operator） | GSM 里是单份合并 PEM / PKCS#12，需要模板拆分；或已有 ESO 体系 | `filterPEM "CERTIFICATE"` / `filterPEM "PRIVATE KEY"` 拆分；key 的 PEM 头若是 `RSA PRIVATE KEY` / `EC PRIVATE KEY`，模板参数要写对，否则 `tls.key` 为空。产物仍是 K8s Secret。 |
| cert-manager | 证书由 CA 签发而不是“搬运”：Let's Encrypt、CA Service issuer 等 | cert-manager 把证书写成 K8s Secret 并自动续期，istiod 经 SDS 热加载。ListenerSet 注解式签发自 cert-manager **v1.20.0-beta.0+** 起可用，需要 Gateway API v1.5+ 并开启对应 feature；且只能在 ListenerSet 同 namespace 建 Secret。 |

如果证书本来就该由 CA 自动签发续期，cert-manager 往往比“把证书塞进 GSM 再同步出来”更顺：GSM 适合存“已经存在的秘密”，cert-manager 适合管“证书生命周期”。两者不要叠床架屋。

---

## 6. 第三条路：换 TLS 终止位置

17 号只给了 A / B 两条互斥路径。如果“ListenerSet”和“不在集群落私钥”都想要，还有一个换位思路：**让 Istio 不做 TLS 终止。**

- **GKE Gateway + Certificate Manager**：用 `gke-l7-*` GatewayClass 时，TLS 在 Google Cloud Load Balancer 上终止，证书可以来自 Certificate Manager（`networking.gke.io/certmap` 注解）或预共享 SSL certificate，私钥不进集群。代价是证书体系从 GSM 换成 Certificate Manager，且这是 GKE Gateway controller 的能力面，不是 Istio / CSM 的；ListenerSet 在该 controller 上的支持情况需另行核对，不要默认可用。
- **TLS passthrough**：Gateway / ListenerSet 用 `TLSRoute` 做 SNI 透传，证书由后端自己终止，后端可用 CSI 文件读 GSM 证书。代价是网关层失去 L7 路由与可观测性，后端要自己扛 TLS。

这两条都改变了架构边界，适合在评审时作为“如果 violation 是硬红线”的备选，而不是默认推荐。

---

## 7. 验证清单（证明证书真的换了，而不是看起来换了）

```bash
# ① 能力盘点：先分清开源 Istio 还是 CSM、哪个版本、CRD bundle 是多少
istioctl version
kubectl get crd listenersets.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{"\n"}'
kubectl get gatewayclass
gcloud container fleet mesh describe --project "$PROJECT_ID"   # CSM 时确认 control plane 形态

# ② 路径 A：同步链路
kubectl get secretproviderclass,secretsync -n example-ns
kubectl describe secretsync example-tls -n example-ns
kubectl get secret example-tls -n example-ns \
  -o jsonpath='{.type}{" "}{.metadata.resourceVersion}{"\n"}'   # 期望 type=kubernetes.io/tls

# ③ ListenerSet / Gateway 状态：Accepted、Programmed、ResolvedRefs 都要看
kubectl get listenerset example-listeners -n example-ns -o yaml
kubectl get gateway shared-gateway -n gateway-ns -o yaml

# ④ 端到端：客户端实际拿到的证书
openssl s_client -connect example.example.com:443 \
  -servername example.example.com </dev/null 2>/dev/null \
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

删除语义也建议在测试集群演练一次：删 `SecretSync` 后 Secret 是否随之消失、ListenerSet status 如何变化、恢复需要多久。这决定了 GitOps 里这两个资源的删除顺序。

---

## 8. 决策表与建议

| 你的硬约束 | 选哪条 | 接受什么代价 |
|---|---|---|
| 必须 Gateway API / ListenerSet，证书源头是 GSM | **路径 A**：SPC + SecretSync（cert / key 拆两个 GSM secret） | 集群内留一个 K8s Secret，violation 不关闭，登记过渡态 + 退出计划 |
| 必须关闭 K8s Secret violation | **路径 B**：CSI 文件 + Istio API Gateway | 放弃 ListenerSet；gateway Deployment 要能改；轮换热加载实测 |
| 两者都要 | **换 TLS 终止位置**：GKE Gateway + Certificate Manager，或 TLS passthrough | 架构边界变化；证书体系或 L7 能力要让步 |
| 证书可由 CA 自动签发 | cert-manager 直接写 Secret | 产物仍是 K8s Secret；ListenerSet 注解签发需 cert-manager 1.20+ 并开 feature |
| GSM 里只有合并 PEM 且不能拆 | ESO `filterPEM` | 引入 ESO；产物仍是 K8s Secret |

给本目录主线的建议：

1. 把“入口 TLS 证书”单独登记为例外项。它是整个迁移方案里唯一“要么留一个 K8s Secret，要么放弃 Gateway API”的点，最容易在评审时被漏掉。
2. 在选型前先确认集群到底是开源 Istio 还是 CSM、CSM 是哪种 control plane、版本多少。CSM 上 ListenerSet 未被支持矩阵点名，这一条比证书来源更靠前。
3. 若走路径 A，把 cert / key 拆分、非原子轮换窗口、SecretSync 删除语义写进 runbook，并用指纹变化作为轮换验收标准。

---

## 9. 待确认问题

| # | 问题 | 怎么确认 |
|---|---|---|
| 1 | 目标集群是开源 Istio 还是 CSM？CSM 是 managed（TD / ISTIOD）还是 in-cluster？版本多少？ | `gcloud container fleet mesh describe` + `kubectl get gatewayclass` + CRD bundle-version |
| 2 | CSM automated deployment 的 gateway 能否注入 CSI 卷（路径 B 可行性）？ | 目标 CSM 版本文档 + 测试集群实改一次 |
| 3 | 路径 A 非原子轮换窗口内，istiod / Envoy 对不匹配 cert+key 的处置是什么？ | 测试集群故意错序更新两个 GSM secret，观察 listener status 与线上指纹 |
| 4 | 路径 B 文件轮换后 Envoy 是否热加载、延迟多少？ | 第 7 节 ⑥ 实测 |
| 5 | SecretSync 生成 Secret 的 `type` 在目标 GKE 版本上是否为 `kubernetes.io/tls`？ | 第 7 节 ② 核对；若不是，调整 `secretObject.type` 写法并回填本文 |
| 6 | GKE Gateway controller 对 ListenerSet 的支持情况（第三条路的前提）？ | 查 GKE GatewayClass capabilities 与 Gateway API conformance 报告 |

---

## 10. 参考

**Gateway API**

- ListenerSet API 类型（Standard channel since v1.5.0）：<https://gateway-API.sigs.k8s.io/reference/api-types/listenerset/>
- ListenerSet 使用指南（allowedListeners、parentRef、冲突规则）：<https://gateway-API.sigs.k8s.io/guides/user-guides/listener-set/>

**Istio**

- Supported releases（Istio 1.30 / 1.31 / 1.32 对应的 Gateway API 版本）：<https://istio.io/latest/docs/releases/supported-releases/>
- Istio 1.30 upgrade notes（Gateway API CRD 必须升到 v1.5.x）：<https://istio.io/latest/news/releases/1.30.x/announcing-1.30/upgrade-notes>
- Gateway API 转换实现：<https://github.com/istio/istio/blob/master/pilot/pkg/config/kube/gateway/conversion.go>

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

- [17-gateway-listenerset-cert-source-and-secret-manager.md](17-gateway-listenerset-cert-source-and-secret-manager.md) — 本文复核的原文
- [README.md](README.md) — 本目录总览与关键版本约束
- [12-quick-start-two-paths.md](12-quick-start-two-paths.md) — add-on vs Secret Sync 的可复制 YAML + 错误写法对照
- [adr/ADR-004-secret-sync-transitional-bridge.md](adr/ADR-004-secret-sync-transitional-bridge.md) — SecretSync 定位为“过渡桥梁”的决策记录
