# GCP Secret Manager 密钥轮换与 GKE Pod 生效机制

> 核对时间：2026-12-15（§3.5 为本次新增，专门拆解「自动轮换默认间隔」）。本文结论逐条对照 Google Cloud 与 Kubernetes 官方文档验证，链接见文末「参考文档」。
> 适用范围：GKE（Standard / Autopilot）+ Secret Manager（全局级 / 区域级）。
> 本版重写了早期拼接的 ChatGPT / Claude 两份回答稿，修正了其中若干过时或错误的结论，见 §9「修订说明」。

---

## 0. 一句话结论

Secret Manager 里把密钥换成新版本后，GKE 的 Pod 要不要重启，**只取决于两件事**：

1. 密钥**怎么进到容器**（文件挂载 / 环境变量 / 应用自己拉）；
2. 应用**会不会重读**（读文件、监听变更，还是只在启动时读一次就缓存住）。

| 注入方式 | 是否需要重启 Pod | 前提 |
| --- | --- | --- |
| CSI / Secret Sync → 容器内**文件** | 否 | 应用必须能重读文件或支持热加载 |
| Kubernetes Secret → **环境变量** | **是** | env 在容器启动时注入，运行中不可变 |
| 应用运行时**自己调 Secret Manager API** | 取决于应用实现 | 每次按需拉取 = 否；启动读一次并缓存 = 是 |
| initContainer / 启动时一次性拉取 | 是 | 只在 Pod 启动时执行一次 |

> **先纠正一个命名误解**：「自动轮换默认间隔 120 秒」不是每 120 秒换一次密钥值，也不是 Pod 每 120 秒自动加载一次。它只是平台**每 120 秒检查一次 Secret Manager 有没有新版本，并把新值下发到挂载文件 / Kubernetes Secret**。文件变了之后应用用不用新值，仍取决于应用是否重读。负载、费用与间隔怎么选，见 §3.5。

```mermaid
graph TD
    A["Secret Manager 新增密钥版本"] --> B{"密钥怎么进容器？"}
    B -->|文件挂载| C["CSI 驱动 / Secret Sync 更新文件"]
    C --> D{"应用会重读吗？"}
    D -->|会| E["生效，无需重启"]
    D -->|不会| F["仍是旧值，需重启或 sidecar 通知热重载"]
    B -->|环境变量| G["env 不可变"]
    G --> H["必须重启 Pod"]
    B -->|应用自己拉| I{"应用按需拉取？"}
    I -->|是| E
    I -->|启动读一次| H
```

---

## 1. 结论速览（各方式对照）

| 集成方式 | 注入位置 / 机制 | 运行时是否自动生效 | 生效延迟 | 备注 |
| --- | --- | --- | --- | --- |
| GKE Secret Manager add-on（CSI 卷） | driver `secrets-store-gke.csi.k8s.io` | 通常**不需要**重启（应用需重读文件） | 默认 120s（可调至 60s） | 官方全托管，支持自动轮换 |
| Kubernetes Secret Sync（GKE 内置） | `SecretSync` → K8s Secret | 取决于后续注入方式：volume 不需要，env 需要 | 默认 120s | 官方文档明确：**应用需自行检测并重载** |
| 开源 Secrets Store CSI Driver（自建） | CSI 卷 + `secretObjects` 同步 | volume 不需要，env 需要 | 默认 2m（`--rotation-poll-interval`） | 轮换功能仍是 **alpha** |
| Kubernetes Secret → `envFrom` / `secretKeyRef` | 环境变量 | **需要**重启（重建容器环境变量） | — | K8s 不替换运行中容器的 env |
| 应用直接调 Secret Manager API | Workload Identity + `secretAccessor` | 由应用实现决定 | 取决于拉取频率 | 灵活性最高 |
| initContainer / 一次性拉取 | 启动时写文件 | **需要**重启 | — | 只在启动时运行一次 |

---

## 2. GKE Secret Manager add-on（官方托管，推荐）

Secret Manager add-on 派生自开源 Secrets Store CSI Driver + Google Secret Manager provider，由 Google 全托管运维，无需自建 DaemonSet。Standard 与 Autopilot 集群均支持。

### 2.1 版本与前提

| 项目 | 要求 |
| --- | --- |
| add-on 本身 | GKE **1.27.14-gke.1042001** 及以上（Linux 节点镜像：COS / Ubuntu） |
| **自动轮换**（auto-rotation） | GKE **1.32.2-gke.1059000** 及以上 |
| 自动轮换默认间隔 | **120 秒** |
| 自动轮换最小间隔 | **60 秒**（`--secret-manager-rotation-interval=60s`） |
| 身份认证 | Standard 需开启 Workload Identity Federation for GKE（Autopilot 默认开启） |
| 不支持 | Windows Server 节点 |

### 2.2 启用 / 调整 / 关闭

```bash
# 新建集群：启用 add-on + 自动轮换（默认 120s）
gcloud container clusters create CLUSTER_NAME \
    --location=LOCATION \
    --cluster-version=VERSION \
    --workload-pool=PROJECT_ID.svc.id.goog \
    --enable-secret-manager \
    --enable-secret-manager-rotation

# 已有集群：自定义轮换间隔（最小 60s）
gcloud container clusters update CLUSTER_NAME \
    --location=LOCATION \
    --enable-secret-manager \
    --enable-secret-manager-rotation \
    --secret-manager-rotation-interval=60s

# 关闭自动轮换（add-on 保留，仍可通过重启 Pod 取最新版本）
gcloud container clusters update CLUSTER_NAME \
    --location=LOCATION \
    --no-enable-secret-manager-rotation

# 关闭 add-on
gcloud container clusters update CLUSTER_NAME \
    --location=LOCATION \
    --no-enable-secret-manager
```

> 官方推荐开启 `--enable-secret-manager-rotation`：Secret Manager 中版本变化后自动下发到挂载点，**无需重启 Pod**。

### 2.3 SecretProviderClass + 工作负载清单

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: SECRET_PROVIDER_CLASS_NAME
  namespace: NAMESPACE
spec:
  provider: gke          # GKE 托管 add-on 用 gke；开源 driver 才用 gcp
  parameters:
    secrets: |
      - resourceName: "projects/PROJECT_ID/secrets/SECRET_NAME/versions/SECRET_VERSION"
        path: "FILENAME.txt"
```

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: APP_NAME
spec:
  template:
    spec:
      serviceAccountName: KSA_NAME
      containers:
        - name: APP_NAME
          image: IMAGE_NAME
          volumeMounts:
            - name: mysecret
              mountPath: "/var/secrets"
              readOnly: true
      volumes:
        - name: mysecret
          csi:
            driver: secrets-store-gke.csi.k8s.io
            readOnly: true
            volumeAttributes:
              secretProviderClass: SECRET_PROVIDER_CLASS_NAME
```

要点：

- **provider 名字**：GKE 托管 add-on 是 `provider: gke`，driver 是 `secrets-store-gke.csi.k8s.io`；只有自建开源方案才是 `provider: gcp` + `secrets-store.csi.k8s.io`。
- **区域级 secret**：resourceName 需带 location，形如 `projects/PROJECT_ID/locations/LOCATION/secrets/SECRET_NAME/versions/VERSION`。
- **版本与集群必须同 region**：官方文档明确要求 secret 版本与集群位于同一区域，否则取不到。
- 不要用 `subPath` 挂载单个文件（见 §6）。
- Standard 集群若走 Fleet Workload Identity，需按官方要求在 `template.spec` 上补充对应配置。

### 2.4 add-on 的限制（很关键）

- **不支持** "Sync as Kubernetes Secret"（这是开源 driver 的 alpha 特性）。需要把 Secret Manager 同步成 Kubernetes Secret，请改用 GKE 内置的 **Kubernetes Secret Sync**（§3）。
- 不支持 Windows Server 节点。

---

## 3. Kubernetes Secret Sync（GKE 内置，把 Secret Manager 同步成 K8s Secret）

这是 GKE 内置的同步控制器（SecretSync CRD），**替代**了开源 driver 的 syncSecret 与大部分 ESO 场景。

### 3.1 启用

```bash
# 启用同步 + 自动轮换（默认 120s）
gcloud container clusters update CLUSTER_NAME \
    --location=CONTROL_PLANE_LOCATION \
    --enable-secret-sync \
    --enable-secret-sync-rotation

# 自定义轮换间隔（最小 60s）
gcloud container clusters update CLUSTER_NAME \
    --location=CONTROL_PLANE_LOCATION \
    --enable-secret-sync-rotation \
    --secret-sync-rotation-interval=60s

# 关闭（不会删除已同步的 Kubernetes Secret，需自行清理）
gcloud container clusters update CLUSTER_NAME \
    --location=CONTROL_PLANE_LOCATION \
    --no-enable-secret-sync
```

要求：集群需开启 Workload Identity Federation for GKE；gcloud 需 378.0.0 或更高版本。

### 3.2 资源清单

```yaml
# spc.yaml —— 与 add-on 共用同一份 SecretProviderClass
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: SECRET_PROVIDER_CLASS_NAME
  namespace: NAMESPACE
spec:
  provider: gke
  parameters:
    secrets: |
      - resourceName: "projects/SECRET_PROJECT_ID/secrets/SECRET_NAME_1/versions/SECRET_VERSION_1"
        path: "FILENAME.txt"
```

```yaml
# secret-sync.yaml
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: KUBERNETES_SECRET_NAME
  namespace: NAMESPACE
spec:
  serviceAccountName: KSA_NAME
  secretProviderClassName: SECRET_PROVIDER_CLASS_NAME
  secretObject:
    type: Opaque
    data:
      - sourcePath: "FILENAME.txt"
        targetKey: "TARGET_KEY1"
```

### 3.3 生效行为（务必理解）

- 控制器按 `--secret-sync-rotation-interval` 周期检查 Secret Manager，发现新版本后更新对应 Kubernetes Secret；**通过内容 hash 比对**，仅在内容变化时更新。
- 官方原文：*"Applications using these secrets must detect and reload the updated secret values from the Kubernetes Secret. The application's design determines how this is handled."*
  → **同步 ≠ 应用生效**。K8s Secret 更新后：
  - 以 **volume** 挂载：kubelet 会 eventual-consistent 地投影到 Pod，**无需重启**，但应用仍要重读文件；
  - 以 **env** 注入：**必须重启** Pod。
- 关闭同步时已创建的 Kubernetes Secret **不会**被删除，需要手动 `kubectl delete secretsync ...`。

### 3.4 IAM

```bash
gcloud secrets add-iam-policy-binding SECRET_NAME \
    --role=roles/secretmanager.secretAccessor \
    --member=principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NAMESPACE/sa/KSA_NAME
```

### 3.5 「自动轮换默认间隔」到底是什么：Pod 会自动加载吗？负载多大？间隔设多少？

这一节同时适用于 §2 的 Secret Manager add-on（CSI 文件挂载）和 §3 的 Kubernetes Secret Sync。两者的默认间隔都是 **120 秒**、最小 **60 秒**，但它们是**两个独立的集群级开关**，改一个不影响另一个。

#### 3.5.1 先把三个都叫「轮换」的东西分开

| 名字 | 实际动作 | 谁负责 |
| --- | --- | --- |
| Secret Manager 轮换时间表（§5.1） | 到点发一条 Pub/Sub `SECRET_ROTATE` 消息，提醒你去生成新凭据 | 你的轮换作业生成新值、写入新版本 |
| **GKE 自动轮换间隔（本节）** | **周期性检查 Secret Manager，把新版本下发到 Pod 挂载文件（CSI）或 Kubernetes Secret（Secret Sync）** | GKE add-on / 同步控制器 |
| 应用重读 / 热加载 | 进程发现文件变了，把内存里的旧凭据换成新凭据，必要时重建连接池 / 客户端 | 应用自己，或 sidecar 发 SIGHUP |

所以端到端生效需要三段都通：**新版本被写进 Secret Manager → 平台按间隔下发 → 应用重读并采用**。GKE 官方对 CSI 的说法是：开启自动轮换后，add-on 周期性检查新版本，发现后更新 Pod 卷里的挂载文件，无需重启 Pod；对 Secret Sync 则写得更直白：同步控制器只更新 Kubernetes Secret，**应用必须自己检测并重载新值**。官方从未承诺「进程会自动用上新值」。

#### 3.5.2 Pod 会自动加载吗？——文件会自动更新，进程不会自动采用

- **不会重启 Pod，也不会重启容器**，环境变量更不会变。变的只是 tmpfs 挂载文件的内容（CSI），或 Kubernetes Secret 对象、再由 kubelet 投影到 volume 文件（Secret Sync）。
- 应用如果**启动时读一次就缓存**（最常见），文件更新对它毫无作用，它会一直用旧值，直到 Pod 重启。这时把间隔从 120s 改成 60s 没有任何收益，只是让磁盘上的文件更新得更快。
- 应用如果**监听文件变更（inotify）、周期性重读、或每次使用时读文件**，新值才会在「平台下发 + 应用检测」之后生效。
- 以 **env 注入**的密钥与本节无关：间隔只决定 Kubernetes Secret 对象多久更新一次，运行中容器的 env 永远是启动时的旧值，必须滚动重启。
- 还有一个前提常被漏掉：`SecretProviderClass` 里写的是 `versions/latest`（或可移动的别名），轮询才可能拿到新版本；如果写死 `versions/7`，版本内容不可变，轮询多少次都是同一个值，新版本必须靠改 SPC + 发布来推进。`latest` 的代价见 §4.1：坏版本会按本节的间隔自动扩散到全部 Pod，没有灰度窗口。

#### 3.5.3 那「应用自动重读」的意义是什么？

文件只是**投递**，进程内存、连接池、SDK 客户端里缓存的凭据才是**实际在用的东西**。重读补的是最后一公里：

1. **不重启换凭据**：数据库密码、API key、TLS 证书轮换时不用滚动重启全部 Pod，避免重启带来的容量抖动和冷启动。
2. **缩短旧凭据暴露窗口**：密钥泄露后写入新版本，重读的应用在间隔内切到新值，旧值可以尽快禁用；不重读的应用则要等下一次发布才真正脱离旧值。
3. **让平台间隔有意义**：总生效延迟 ≈ 平台间隔 + 应用检测延迟。平台 120s、应用每 5 分钟才重读一次，最坏就是约 7 分钟，平台调得再短也被应用侧吃掉。两边要对齐：应用用 inotify 监听时检测延迟≈0，总延迟就由平台间隔决定。

合格的重读实现至少要做到：**内容 hash 变了才动作**（不要每次文件被重写、mtime 变了就重建连接池）、新值先校验再**原子替换**、校验失败保留旧值并告警、新连接用新凭据而旧连接自然排空。轮换期间外部系统必须让**新旧凭据同时有效**，重叠窗口至少覆盖「间隔 + 应用检测 + 回滚观察」——间隔设 15 分钟，重叠窗口就不要只留 15 分钟，建议至少 2 倍间隔起步。

#### 3.5.4 对系统负载的影响：本地可忽略，账单与审计日志按规模放大

本地负载基本不用担心：单个 secret 上限 64 KiB，通常只有几十到几百字节；检查动作是节点上 driver / 控制器的一次 API 调用加一次 tmpfs 文件重写，不重启 Pod、不拉镜像、不重新调度。真正随规模放大的是三件事：

1. **Secret Manager API 调用量与费用**。Access 操作按 $0.03 / 万次计费（每月前 1 万次免费，按账单账户计），配额为每项目 90,000 次/分钟。官方没有公开 GKE 托管实现每次检查是否都真正 access 载荷、是否按节点/SPC 去重，因此下面按**上界模型**估算：假设每个「消费单元」每间隔触发一次 access。CSI 的消费单元按 Pod × secret 数算（每个 Pod 的卷独立刷新）；Secret Sync 由控制器统一同步，消费单元按 SecretSync × secret 数算，**与 Pod 副本数无关**，这是两者负载模型最大的区别。

   每消费单元的调用量（30 天/月）：

   | 间隔 | 次/天 | 次/月 |
   | --- | --- | --- |
   | 60s | 1,440 | 43,200 |
   | **120s（默认）** | **720** | **21,600** |
   | 300s（5 分钟） | 288 | 8,640 |
   | 900s（15 分钟） | 96 | 2,880 |
   | 3600s（1 小时） | 24 | 720 |

   举例：100 个 Pod × 每 Pod 3 个 secret = 300 个消费单元走 CSI，120s 间隔上界约 **648 万次/月 ≈ $19.4/月**（扣免费额度后），平均 150 次/分钟，只占配额的约 0.17%——**配额不是瓶颈，费用也谈不上贵，但不是零**。同样的 300 个单元改 300s 约 $7.8/月，改 900s 约 $2.6/月。若走 Secret Sync 且只有 3 个 SecretSync，120s 也只是 3 个单元，费用可忽略。实际值请以账单和审计日志为准，上界模型只用于选间隔时量级判断。

2. **审计日志量**。若开启了 Secret Manager 的 Data Access 审计日志，每次 access 都可能产生一条日志；300 个单元 120s 就是每天约 21.6 万条，日志存储与检索成本可能比 API 费用本身更显眼。

3. **应用侧的伪负载**。如果 watcher 不做 hash 比对、文件每次被重写就触发热重载，连接池/客户端会每间隔重建一次，这才是能真正打到下游的负载。修法在应用侧（见 §3.5.3），不是调大间隔掩盖。

另外注意**同步对齐的突发**：集群刚开启轮换、节点批量重启后，大量 Pod 的检查可能挤在同一时间窗口。平均 QPS 很低不代表瞬时不尖，规模大时留意 Secret Manager 的 429 与 driver 日志；官方未承诺检查时刻带随机抖动。

#### 3.5.5 变更频率很低时，间隔设多少？

**不要按变更频率选，要按「能接受的最坏生效延迟」选。** 密钥一年只换两次，但泄露时你希望新值多久内全量生效、旧值多久能禁用，这个数才是间隔的上限。变更稀少只说明绝大多数检查是空转——空转的代价已在 §3.5.4 量化，通常小到不值得为它牺牲应急速度。

| 场景 | 建议间隔 | 理由 |
| --- | --- | --- |
| 规模小（消费单元 ≲100）、应用会重读 | **保持默认 120s** | 上界费用约 $6.5/月以内，负载可忽略；换来的是泄露/误配时 2 分钟级收敛，没必要动 |
| 一般生产、变更低频、希望省一点调用与日志 | **300s（5 分钟）** | 调用量降为默认的 40%，最坏生效延迟仍在 5 分钟量级，多数应急流程可接受。这是本文的推荐值 |
| Pod 很多（上千消费单元）、变更以计划内轮换为主、新旧凭据重叠窗口 ≥1 小时 | **900s（15 分钟）** | 调用量降为默认的 1/7.5；代价是计划外轮换最坏 15 分钟才全量生效，runbook 里要写明 |
| 3600s（1 小时） | 仅当轮换全是计划内、重叠窗口数小时、且应急手段是滚动重启而非等下发 | 官方示例里出现过 3600s，说明可设；但它把「自动」基本退化成「每小时对一次账」，应急时不能指望它 |
| 60s（最小值） | 一般不建议 | 调用量是默认的 2 倍，收益只是最坏延迟从 2 分钟压到 1 分钟；且 kubelet/driver 的实际调度粒度可能让有效延迟大于设定值，间隔是目标值不是硬 SLA。只有短命证书/令牌且有明确 <2 分钟收敛要求时才考虑 |

两个结构性约束，选间隔前先确认：

- **间隔是集群级的，不是按 secret 的。** 同一集群所有走 CSI 的 secret 共用一个间隔（Secret Sync 同理，另一个开关）。所以要按集群里**最紧急的那个 secret** 定间隔；如果只有一个 secret 需要快、其余都慢，优先考虑把快的那个改走应用直调 API（§4）或单独集群，而不是把全集群压到 60s。
- **应用不重读 / env 注入时，间隔设多少都一样。** 先修重读或改文件挂载，再谈间隔；否则短间隔只会给人「已经自动轮换了」的错觉。

#### 3.5.6 改间隔的命令（示例 300s，二选一，只改你实际用的那条链路）

```bash
# 先看当前配置（只读）
gcloud container clusters describe CLUSTER_NAME --location=LOCATION \
  | grep -i -A 4 'secret.*config'

# CSI add-on：改轮换间隔
gcloud container clusters update CLUSTER_NAME \
    --location=LOCATION \
    --enable-secret-manager \
    --enable-secret-manager-rotation \
    --secret-manager-rotation-interval=300s

# Kubernetes Secret Sync：改轮换间隔（与上面相互独立）
gcloud container clusters update CLUSTER_NAME \
    --location=LOCATION \
    --enable-secret-sync-rotation \
    --secret-sync-rotation-interval=300s
```

改完后验证不要只看配置，要做一次端到端演练：给测试 secret 加一个新版本，计时观察挂载文件内容变化、应用日志确认已采用新值、旧值禁用后无报错。三段时间分别对应 §3.5.1 的三段，哪段慢就修哪段。应急轮换也不要干等间隔：写入新版本后可直接滚动重启关键工作负载或按文件 hash 确认下发完成，再禁用旧版本。

---

## 4. 应用运行时直接调用 Secret Manager API

```python
import time
from google.cloud import secretmanager


class SecretCache:
    """带 TTL 缓存 + 版本检测的取密实现"""

    def __init__(self, ttl: int = 300):
        self.client = secretmanager.SecretManagerServiceClient()
        self.cache = {}
        self.ttl = ttl

    def get_secret(self, secret_name: str, version: str = "latest") -> str:
        now = time.time()
        hit = self.cache.get(secret_name)
        if hit and now - hit[1] < self.ttl:
            return hit[0]

        name = f"projects/PROJECT_ID/secrets/{secret_name}/versions/{version}"
        resp = self.client.access_secret_version(request={"name": name})
        value = resp.payload.data.decode("UTF-8")
        self.cache[secret_name] = (value, now)
        return value
```

要点：

- 认证走 **Workload Identity**（Kubernetes Pod 用 GKE Workload Identity Federation），不要在 Pod 里放服务账号密钥。
- 权限最小化：只需 `roles/secretmanager.secretAccessor`（读单个 secret 时可绑到 secret 级别而非项目级别）。
- 缓存 TTL 与调用频率要平衡 Secret Manager 配额；不建议每次业务请求都调一次 API。
- 应用侧要保证：拿到新值后**原子替换**内存中的凭据，并重建/轮换数据库连接池（连接池不会因为密码变了自动重连）。

### 4.1 官方推荐的「版本绑定」三选一 —— 直接对应「要不要重启」

| 官方方法 | 做法 | 对应 Pod 行为 | 风险 |
| --- | --- | --- | --- |
| 方法 1：在发布流程中解析 | 轮换时把 `latest` 解析成具体版本号（如 `versions/7`）并随应用一起发布 | 天然需要一次发布/滚动更新 | 可复用现有发布与回滚流程，影响面可控 |
| 方法 2：应用启动时解析 | 启动时取 `latest`，之后一直用 | 坏版本会导致 Pod 起不来，可能级联扩缩容故障 | 不用改 CI/CD，但故障放大 |
| 方法 3：持续解析 | 应用持续轮询，新版本立即生效 | 不用重启 | 无灰度，坏版本立刻全量生效，风险最高 |

> 生产环境首选方法 1：`latest` 别名方便开发，但坏值会立刻扩散导致全站故障。

---

## 5. Secret Manager 侧的轮换编排

### 5.1 轮换时间表（rotation schedule）

Secret Manager 本身**不会自动改写密钥值**，它只负责在 `next_rotation_time` 向 secret 上配置的 Pub/Sub 主题发一条 `SECRET_ROTATE` 消息，由你的订阅者执行真正的轮换。

```bash
# 全局级 secret
gcloud secrets create SECRET_ID \
    --next-rotation-time="2026-12-01T09:00:00Z" \
    --rotation-period="2592000s"

# 区域级 secret
gcloud secrets create SECRET_ID --location=LOCATION \
    --next-rotation-time="2026-12-01T09:00:00Z" \
    --rotation-period="2592000s"
```

约束（官方）：

- 指定 `rotation_period` 时必须同时设置 `next_rotation_time`；
- `next_rotation_time` 不能设在未来 5 分钟以内；
- `rotation_period` 不得短于 **1 小时**；
- Pub/Sub 主题必须先配置在 secret 上；
- 消息投递失败会自动重试，**最多 7 天**，之后取消该次轮换；
- **进行中的轮换必须先结束**才会开始下一次，进行中的轮换期间到达的定时轮换会被跳过；
- 配错了主题 / 权限 / 配额，Secret Manager 无法保证投递成功。

### 5.2 轮换作业（Cloud Run + Pub/Sub）

推荐流程：Pub/Sub `SECRET_ROTATE` → Cloud Run 轮换服务 → 在外部系统（如数据库）生成新凭据 → 写入 Secret Manager 新版本 → 下发到工作负载 → 清理旧版本。

工程要求：

- **可重入（reentrant）**：轮换进程随时可能被中断，重跑要能从断点继续；
- **防并发**：设置 Cloud Run 的 max concurrency / max instances；
- **状态记录**：用 secret 的 label 记录进度（如 `ROTATING_TO_NEW_VERSION_NUMBER=3`），轮换完成后移除；
- **乐观并发**：用 ETag 防止其他流程同时改 secret（注意 secret 与 secret version 的 ETag 互相独立，加新版本不会改变父 secret 的 ETag）；
- **IAM**：轮换服务用独立服务账号，按需授予 `roles/secretmanager.secretVersionAdder` / `secretVersionManager` / `secretAdmin` / `secretAccessor`。默认 Cloud Run 服务账号带 Editor，能加版本但**不能读**版本，不符合最小权限。

### 5.3 自动轮换（Cloud SQL DB credentials，区域级 secret）

Secret Manager 现在能直接管理 Cloud SQL 的数据库凭据轮换：

- 仅**区域级 secret** 支持，全局级 secret 不支持；
- 创建时必须选 secret type `Cloud SQL DB credentials`（**只能在创建时选**，事后不能改）；
- 该类型 secret **不能手工添加版本**，由 Secret Manager 管理；
- 区域级 secret 必须与 Cloud SQL 实例同区域；
- 轮换生命周期：Initiate → Generate（生成合规密码）→ Synchronize（同步到 Cloud SQL 实例）→ Update alias（`latest` 指向新版本）→ Send notification；
- `POST .../secrets/SECRET_ID:rotateSecret` 可手动触发一次轮换；
- **rotation status**：`Enabled`（上次轮换成功）/ `Disabled`（已暂停，或轮换失败会自动置为 Disabled，需修好问题再重新启用）；
- 需要给 secret 的**内置身份**授予 Cloud SQL 的 `cloudsql.users.list` / `cloudsql.users.update` 权限。

### 5.4 区域级 secret 的过期时间（TTL）

```bash
gcloud secrets create SECRET_ID --location=LOCATION --ttl="30d"
```

- 过期时间可设范围：**不早于 60 秒、不晚于 100 年**；
- **secret 过期会被不可逆删除**；
- 推荐配合 **IAM Conditions** 提前撤销消费方权限（如权限比 secret 晚 15 天到期），以便发现仍在使用即将过期 secret 的流程；
- 注意：项目级权限的账号可以访问项目下所有 secret，IAM Condition 无法约束它 —— 要精确控制过期行为，必须把权限授到 **secret 级别**。

### 5.5 版本与别名

- 每次 `gcloud secrets versions add` 产生一个不可变版本，并把 `latest` 别名指向它；
- 版本状态：`ENABLED` → `DISABLED` → `DESTROYED`；
- 清理旧版本的顺序：新版本全量下发 → 禁用旧版本（观察一段时间）→ 从外部系统注销旧值 → 销毁旧版本。

---

## 6. Kubernetes 侧的语义（官方文档）

| 机制 | 官方语义 | 对轮换的影响 |
| --- | --- | --- |
| 环境变量（`secretKeyRef` / `envFrom`） | 容器启动时注入一次，运行中的容器环境变量不会被替换 | **必须**重启 Pod 或触发滚动更新 |
| Volume 挂载 | Secret 更新会被 kubelet 自动投影，eventually-consistent；总延迟 = kubelet sync period + cache 传播延迟（watch 传播延迟 / cache TTL / 直接轮询） | **不需**重启，但应用要重读文件 |
| `subPath` 挂载 | **不会**收到自动更新 | 必须避免；或改挂整个目录 |
| CSI 卷 | CSI 通过 `RequiresRepublish` 机制让 kubelet 周期性重新调用 `NodePublishVolume` | 驱动在 republish 时重新拉取密钥 |

```bash
# env 注入场景：触发滚动重启
kubectl rollout restart deployment/APP_NAME -n NAMESPACE

# 或通过改 pod template 触发
kubectl patch deployment APP_NAME -n NAMESPACE -p \
  '{"spec":{"template":{"metadata":{"annotations":{"restartedAt":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'"}}}}}'
```

---

## 7. 自建开源 Secrets Store CSI Driver（注意 alpha）

如果你没启用 GKE 托管 add-on，而是自建开源 driver：

```bash
# driver 容器上开启轮换（默认关闭，且功能仍是 alpha）
--enable-secret-rotation=true
# 轮询间隔，默认 2m；表示两次轮换之间的最小缓存时长
--rotation-poll-interval=2m
```

Helm 安装时对应 `enableSecretRotation: true` 与 `rotationPollInterval`。

> ⚠️ **常见写错**：轮询间隔**不是**写在 `SecretProviderClass` 的 `parameters.rotation-poll-interval` 里 —— 那是 driver 的启动参数（Helm value），写进 SPC 会被当作 provider 参数忽略。
>
> 另外：开源 driver 的 **secret syncing（syncSecret）功能同样是 alpha**；GKE 托管 add-on 明确不支持该特性，GKE 上应该用内置的 Kubernetes Secret Sync（§3）。

**迁移到 GKE add-on**：把 SecretProviderClass 的 `provider` 从 `gcp` 改成 `gke`，工作负载里的 driver 从 `secrets-store.csi.k8s.io` 改成 `secrets-store-gke.csi.k8s.io`，并删除旧的 DaemonSet / Helm release。

---

## 8. 排障速查

| 现象 | 常见原因 | 排查命令 |
| --- | --- | --- |
| 挂载文件不更新 | 未开自动轮换；应用没重读；用了 `subPath` | `kubectl get secretproviderclasspodstatus -n NAMESPACE` |
| 挂载文件不更新（取值报错） | secret 版本与集群**不在同一 region**；`resourceName` 少写 `locations/` | `kubectl describe secretproviderclass -n NAMESPACE` |
| 同步的 K8s Secret 不更新 | 未开 `--enable-secret-sync-rotation`；SA 缺 `secretAccessor`；冲突被其他 controller 改写 | `kubectl describe secretsync -n NAMESPACE` |
| Pod 还是旧值 | 密钥以 env 注入 | `kubectl rollout restart deployment/APP_NAME` |
| 拿到的是错误/空值 | 用 `latest` 而轮换刚写入坏版本 | 回滚到上一个版本号（见 §4.1 方法 1） |
| 401 / 403 | Workload Identity 未启用或 IAM 未绑到 KSA | `gcloud secrets get-iam-policy SECRET_NAME` |

排查 CSI 是否真的把新版本加载进 Pod：查看 `SecretProviderClassPodStatus`（状态里含当前加载的 secret 与版本），命名规则为 `<pod-name>-<namespace>-<secretproviderclass-name>`。

---

## 9. 修订说明（相对旧版拼接稿的修正）

| 旧版说法 | 实际情况（截至 2026-12-08） |
| --- | --- |
| GKE add-on 的 SecretProviderClass 写 `provider: gcp` | GKE 托管 add-on 是 `provider: gke`，driver 是 `secrets-store-gke.csi.k8s.io` |
| 轮换间隔直接写 `60s` 即可、无版本前提 | 自动轮换要求 **GKE ≥ 1.32.2-gke.1059000**；默认 120s，最小 60s |
| add-on 支持 `syncSecret` 同步成 K8s Secret | **不支持**；改用 GKE 内置 **Kubernetes Secret Sync**（`SecretSync` CRD） |
| 在 SPC 里配 `rotation-poll-interval` | 那是**开源 driver** 的启动参数（`--rotation-poll-interval` / Helm `rotationPollInterval`），且轮换功能仍是 alpha |
| CSI 挂载是 tmpfs、subPath 不更新等结论混杂在两稿里 | 已按 Kubernetes 官方文档核对：subPath 确实不更新；volume 延迟 = kubelet sync period + cache 传播延迟 |
| 只讲「轮换后要不要重启」 | 补齐 Secret Manager 侧：轮换时间表、Pub/Sub `SECRET_ROTATE`、Cloud Run 轮换作业、Cloud SQL 凭据自动轮换、区域级 secret TTL |

---

## 10. 落地路线

1. **短期（不能改应用）**：启用 GKE Secret Manager add-on 并开启自动轮换，密钥改为**文件挂载**注入；配 sidecar watcher（inotifywait + SIGHUP）触发主进程热重载。彻底避开 env 注入。轮换间隔规模小保持默认 120s，一般生产可设 300s，选型依据见 §3.5.5，不要按变更频率选、要按可接受的最坏生效延迟选。
2. **中期（可改应用）**：应用改为按需调用 Secret Manager API（Workload Identity + 版本检测 + 原子替换 + 连接池重建），密钥版本绑定采用官方「方法 1：发布流程中解析」，轮换可随发布灰度、可回滚。
3. **长期**：建立轮换演练与 playbook —— Secret Manager 轮换时间表 + Pub/Sub + Cloud Run 轮换作业标准化，配套监控（Secret Manager 审计日志、CSI 拉取失败率、SecretSync 状态）与告警。

---

## 参考文档

- [Use Secret Manager add-on with Google Kubernetes Engine](https://cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component)（启用、轮换、限制、清单示例）
- [Secret Manager GKE integration release notes](https://cloud.google.com/secret-manager/docs/gke-release-notes)（截至 2026-06-25，GKE 1.36.0-gke.4447000+）
- [Synchronize secrets to Kubernetes Secrets](https://cloud.google.com/secret-manager/docs/sync-k8-secrets)（SecretSync CRD、轮换间隔、关闭与清理）
- [Create rotation schedules in Secret Manager](https://cloud.google.com/secret-manager/docs/secret-rotation)（时间表约束、Pub/Sub 通知）
- [Rotation recommendations](https://cloud.google.com/secret-manager/docs/rotation-recommendations)（版本绑定三方法、轮换作业、IAM、清理旧版本）
- [Automatic rotation of Cloud SQL secrets](https://cloud.google.com/secret-manager/regional-secrets/autorotation-of-cloudsql-secrets-rs)（区域级 secret 专用）
- [Set expiration date for a regional secret](https://cloud.google.com/secret-manager/regional-secrets/set-expiration-regional-secrets)（TTL、IAM Conditions）
- [Kubernetes Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)（env 注入、volume 更新、subPath 行为）
- [Secrets Store CSI Driver — Auto rotation of mounted contents and synced Kubernetes Secrets](https://github.com/kubernetes-sigs/secrets-store-csi-driver/blob/main/docs/book/src/topics/secret-auto-rotation.md)（alpha 特性、RequiresRepublish、SecretProviderClassPodStatus）
- [Secret Manager pricing](https://cloud.google.com/secret-manager/pricing)（access 操作 $0.03/万次、每月前 1 万次免费，§3.5.4 费用估算依据）
- [Secret Manager quotas and limits](https://cloud.google.com/secret-manager/quotas)（access 配额 90,000 次/分钟/项目、单版本上限 64 KiB，§3.5.4 依据）
