# 02 · 目标架构选项与选型

> 目的：把"迁移到 GSM 后，密钥到底怎么进到应用里"这件事讲清楚，并给出可执行的选型结论。
>
> 📌 本文件是**技术论据**；对应的正式决策记录见 [ADR-001](adr/ADR-001-secret-backend-and-injection-pattern.md)（及 [adr/](adr/README.md) 下的其余 5 条）。

---

## 1. 四种目标架构

### 方案 A：GKE Secret Manager add-on（CSI 文件挂载）✅ 推荐主路径

**机制**：GKE 托管的 CSI Driver（`secrets-store-gke.csi.k8s.io`）在节点上用 Pod 的 WI 身份调用 GSM `AccessSecretVersion`，把密钥内容写进容器内的临时文件系统。

```mermaid
graph LR
  subgraph GKE["GKE Cluster"]
    P["Pod<br/>serviceAccountName: KSA"]
    D["CSI Driver DaemonSet<br/>secrets-store-gke.csi.k8s.io"]
    FS["容器内 /var/secrets/<file><br/>(tmpfs, readOnly)"]
    P -->|"volume mount"| FS
    P -.->|"volumeAttributes.secretProviderClass"| D
  end
  subgraph GCP["Google Cloud"]
    SPC["SecretProviderClass<br/>provider: gke"]
    GSM["Secret Manager<br/>projects/P/secrets/S/versions/N"]
    IAM["IAM: secretAccessor<br/>on principal://.../ns/NS/sa/KSA"]
    D --> SPC
    D -->|"WI token + AccessSecretVersion"| GSM
    IAM -.->|"授权"| GSM
  end
  D -->|"写入"| FS
```

**特点**

| 项 | 说明 |
|----|------|
| 是否产生 K8s Secret 对象 | **否**（add-on 不支持 "Sync as Kubernetes Secret"，官方明确说明） |
| 代码改造 | 无（只需改 Deployment 的 volumes/volumeMounts） |
| 密钥落地形态 | 容器内文件（readOnly） |
| 轮换 | 启用 `--enable-secret-manager-rotation` 后，CSI 定期检查并**原地更新文件**，Pod 不重启（前提：应用会重读文件） |
| 版本 | add-on ≥ `1.27.14-gke.1042001`；自动轮换 ≥ `1.32.2-gke.1059000` |
| 支持范围 | Standard + Autopilot；Linux 节点（不支持 Windows） |
| 责任边界 | Google 托管驱动，支持与补丁由 Google 负责 |

**关键 YAML 结构（`provider: gke`）**

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: my-app-secrets
  namespace: my-ns
spec:
  provider: gke                 # 注意：不是开源驱动的 gcp
  parameters:
    secrets: |
      - resourceName: "projects/PROJECT_ID/secrets/SECRET_NAME/versions/SECRET_VERSION"
        path: "password.txt"
```

```yaml
spec:
  serviceAccountName: my-app-ksa
  containers:
  - name: app
    volumeMounts:
    - name: secrets-volume
      mountPath: /var/secrets
      readOnly: true
  volumes:
  - name: secrets-volume
    csi:
      driver: secrets-store-gke.csi.k8s.io
      readOnly: true
      volumeAttributes:
        secretProviderClass: my-app-secrets
  # 仅 Standard 集群需要；Autopilot 加了会被拒绝
  nodeSelector:
    iam.gke.io/gke-metadata-server-enabled: "true"
```

> ⚠️ `resourceName` 里的 secret **版本必须在集群所在区域**：全局 secret 用 `projects/P/secrets/S/versions/N`；区域 secret 用 `projects/P/locations/LOC/secrets/S/versions/N`。

---

### 方案 B：Kubernetes Secret Sync（过渡桥梁）⚠️ 不能单独关闭 violation

**机制**：`SecretSync` CRD（`secret-sync.gke.io/v1`）由控制器把 GSM 内容同步成原生 `Secret` 对象，Pod 继续按老方式用 env / volume 消费。

```yaml
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: my-kube-secret
  namespace: my-ns
spec:
  serviceAccountName: my-app-ksa
  secretProviderClassName: my-app-secrets
  secretObject:
    type: Opaque
    data:
    - sourcePath: "password.txt"
      targetKey: "PASSWORD"
```

- 开启：`gcloud container clusters update CLUSTER --enable-secret-sync [--enable-secret-sync-rotation --secret-sync-rotation-interval=60s]`
- 要求：GKE ≥ `1.33`；gcloud ≥ `378.0.0`
- **本质**：集群里仍然存在 `Secret` 对象 → 违反"集群内不得有 K8s Secret"的规则；只是把密文来源换了。Google 官方也说明："Secret Sync 是 add-on 的替代方案；能用 add-on 就用 add-on，因为它更安全。"

**正确用法**：仅用于①短期无法改造的 env 型应用；②Operator/控制器必须通过 K8s Secret API 读取的场景（这类通常由 controller 自己创建 Secret，属于另一类问题）。**必须设定退出计划（exit plan）与截止日期。**

---

### 方案 C：应用内 SDK 直读（拉模式）✅ 最高安全性，用于核心/强合规应用

**机制**：应用用官方客户端库（Java / Python / Go…）在运行时调用 GSM API，凭据来自 WI Federation 的 metadata server。

```mermaid
sequenceDiagram
  participant App as 应用进程
  participant Meta as GKE Metadata Server
  participant SM as Secret Manager
  App->>Meta: 取 STS/WI token
  Meta-->>App: 短期 access token
  App->>SM: AccessSecretVersion(secret, version)
  SM-->>App: 密钥值（仅在内存）
```

| 项 | 说明 |
|----|------|
| 是否产生 K8s Secret 对象 | 否 |
| 密钥落地形态 | **只在进程内存**（最强） |
| 代码改造 | 需要（但仓库已有 SMS 平台 / Java / Python 经验积累，见 [flow-secret-java.md](../flow-secret-java.md)、[secert-manage-python-debug.md](../secert-manage-python-debug.md)） |
| 轮换 | 取决于实现：每次读 = 免重启；缓存 = 需重启 |
| 风险 | 密钥可能进堆 dump / 日志；需代码侧自律 |

**适用**：核心交易链路、强审计要求、密钥本身需要被程序动态使用（如签发 token、加密数据）的场景。

---

### 方案 D：自建开源 CSI Driver / External Secrets Operator

- **不推荐新引入**：与 GKE 托管 add-on 功能重叠，且要自己承担 DaemonSet 升级、provider 插件维护、审计等运维成本；GKE 官方 add-on 正是为替代它而提供。
- **存量兼容**：如果集群里已经装了开源 `secrets-store.csi.k8s.io` + `gcp` provider，可以**原地迁移**到托管 add-on，两者在同一集群可并存，按应用/namespace 逐个切换，无需停机。

---

## 2. 选型决策矩阵

评分：✅ 适合 / ⚠️ 有条件 / ❌ 不适合

| 维度 | A. CSI 挂载 | B. Secret Sync | C. SDK 直读 | D. 自建 CSI/ESO |
|------|-------------|--------------|--------------|----------------|
| 关闭"集群无 K8s Secret" violation | ✅ | ❌ | ✅ | ✅ |
| 应用代码改造 | ✅ 无 | ✅ 无 | ⚠️ 需改 | ✅ 无 |
| 密钥不在 env 中 | ✅ | ❌ 仍是 env | ✅ | ✅ |
| 免重启轮换 | ✅（文件原地更新） | ⚠️（应用需重读） | ⚠️（看实现） | ✅ |
| 密钥只在内存 | ❌（落文件） | ❌ | ✅ | ❌ |
| Google 官方支持 | ✅ | ✅ | ✅ | ❌ |
| 运维成本 | 低（托管） | 低（托管） | 中（应用侧） | 高 |
| 适合"必须用 env"的老应用 | ❌ | ⚠️ 过渡 | ❌ | ❌ |

## 3. 推荐目标架构

```mermaid
graph TB
  subgraph CI["CI/CD (GitOps)"]
    AR["Argo CD / Helm<br/>Deployment + SecretProviderClass"]
  end
  subgraph GKE["GKE 集群"]
    POL["准入策略<br/>Policy Controller / Gatekeeper<br/>禁止新建 Secret 对象"]
    P1["应用 Pod (文件型)"]
    P2["应用 Pod (强合规, SDK)"]
    P3["遗留 Pod (env 型, 临时)"]
    SPC["SecretProviderClass"]
    KSA["KSA per app"]
  end
  subgraph SM["Secret Manager"]
    S1["secret: db-password"]
    S2["secret: api-key"]
    S3["secret: signing-key"]
  end
  IAM["IAM<br/>secretAccessor on principal://.../sa/KSA<br/>仅在需要的 secret 上授予"]
  AUD["Cloud Audit Logs<br/>AccessSecretVersion = DATA_READ"]
  KMS["Cloud KMS (CMEK) + 区域化"]

  AR --> P1
  AR --> P2
  AR --> P3
  P1 --> SPC
  SPC -.->|"CSI 挂载"| S1
  P2 -->|"SDK 调用"| S2
  P3 -.->|"临时"| S3
  KSA --> P1
  KSA --> P2
  IAM --> S1
  IAM --> S2
  AUD -.->|"每次读值留痕"| S1
  KMS --> S1
  POL -.->|"拦截新 Secret"| P3
```

**分层落地策略**

1. **默认路径 = A（CSI 挂载）**：覆盖绝大多数"配置类"密钥（口令、Token、证书）。
2. **核心/强合规路径 = C（SDK 直读）**：涉及签名密钥、加密主密钥、需要程序动态使用的密钥。
3. **临时路径 = B（Secret Sync）**：仅 env 型遗留应用，必须带 exit plan 与截止日期，且**不能计入 violation 关闭证据**。
4. **禁止新引入 D**；存量 D 原地迁移到 A。

## 4. 关键架构决策（ADR 摘要）

| # | 决策 | 理由 |
|---|------|------|
| ADR-1 | 采用 GSM 作为唯一密钥存储后端 | 满足 IAM/审计/轮换/CMEK/区域化的合规要求 |
| ADR-2 | 主路径用 GKE 托管 add-on 而非自建 CSI | 免运维、官方支持、可与存量并存逐个迁移 |
| ADR-3 | 用 **WI Federation 的 principal** 做 IAM 主体，而非 GSA | 密钥权限直接绑到 KSA，可精确到单个应用 + 单个 secret；避免共享 GSA 造成的权限放大 |
| ADR-4 | SecretSync 仅作为过渡，且单独统计 | 它不消除 K8s Secret 对象，不能作为 violation 关闭证据 |
| ADR-5 | 一个语义一个 GSM Secret | 支持最小权限、单点轮换、审计可归因 |
| ADR-6 | 默认轮换策略：CSI 自动轮换（≥120s 间隔）+ 应用支持重读文件 | 免重启；无此能力的应用需显式登记为待改造 |

## 5. 落地时最容易被忽略的 5 个技术点

1. **`provider: gke` + driver `secrets-store-gke.csi.k8s.io`** —— 从开源 CSI 迁移时这两个字段必须同时改，漏一个就挂载失败。
2. **Standard vs Autopilot 的 nodeSelector 差异** —— Standard 必须加 `iam.gke.io/gke-metadata-server-enabled: "true"`，Autopilot 加了会被 API server 拒绝。
3. **区域一致性** —— SPC 里的 `resourceName` 指向的 secret 版本必须与集群同区域；跨区域需用 regional secret 或做复制。
4. **应用必须能重读文件** —— 文件挂载只解决"值进来了"，不解决"值更新了应用知道"。不支持热加载的应用要单独排期。
5. **配额与惊群** —— CSI 每次 Pod 启动都会调一次 `AccessSecretVersion`；一次全量滚动发布可能瞬间打满 `90,000 次/分钟`（项目级）。大规模滚动要分批。
