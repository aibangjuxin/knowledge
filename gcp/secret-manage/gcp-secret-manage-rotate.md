# GCP Secret Manager 密钥轮换与 GKE Pod 生效机制

> 核对时间：2026-12-08。本文结论逐条对照 Google Cloud 与 Kubernetes 官方文档验证，链接见文末「参考文档」。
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

1. **短期（不能改应用）**：启用 GKE Secret Manager add-on 并开启自动轮换，密钥改为**文件挂载**注入；配 sidecar watcher（inotifywait + SIGHUP）触发主进程热重载。彻底避开 env 注入。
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
