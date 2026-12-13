# 12 · 两条路径速查（Add-on 挂载 vs Secret Sync）

> 目的：**一页纸**给出"新建集群 / 改造存量应用"两条最常见路径的可复制命令与 YAML。
> 📌 本文件是**速查**；完整选型论证见 [02-architecture-options.md](02-architecture-options.md)，
> 端到端命令细节见 [05-runbook-commands.md](05-runbook-commands.md)，决策记录见 [adr/](adr/README.md)。
> 核对时间：2026-12-13 —— 用 [tools/fetch-doc.py](tools/fetch-doc.py) 逐条比对官方文档，
> 并用本机 `gcloud 526.0.1` 校验了 flag 与命令是否存在。

---

## 0. 先选路径（30 秒决策）

| 你的情况 | 走哪条 | 理由 |
|----------|--------|------|
| 应用能读文件（绝大多数） | **路径一：add-on（CSI 文件挂载）** | 集群里**不产生** K8s Secret 对象，能真正关闭 violation；支持免重启轮换 |
| 应用只能读 env / 必须用 K8s Secret API | **路径二：Secret Sync（过渡）** | 兼容老应用，但**集群里仍会有 Secret 对象** → 不能计入 violation 关闭证据，必须带退出计划 |
| 密钥需要程序动态使用（签名、加密主密钥） | **路径三：应用内 SDK 直读** | 密钥只留在进程内存，见 [02 方案 C](02-architecture-options.md) |

> ⚠️ 一句话：**能用 add-on 就用 add-on**。官方原话：Secret Sync 是 add-on 的替代方案，
> add-on 更安全（密钥以内存文件形式挂载，不落 etcd）。

---

## 1. 路径一：Secret Manager add-on（CSI 文件挂载）⭐ 主路径

### 1.0 变量约定

```bash
export PROJECT_ID="my-project"
export PROJECT_NUMBER="$(gcloud projects describe $PROJECT_ID --format='value(projectNumber)')"
export CLUSTER="my-cluster"
export LOCATION="asia-east1"          # 集群区域
export NS="my-namespace"
export KSA="my-app-ksa"
export SECRET_NAME="my-app-db-password"
```

> `PROJECT_NUMBER`（数字）与 `PROJECT_ID`（字符串）不同，**principal URI 里必须用 number**。

### 1.1 启用 API

```bash
gcloud services enable secretmanager.googleapis.com container.googleapis.com
```

> 需要 `serviceusage.services.enable` 权限（Owner 或 Service Usage Admin）。

### 1.2 创建 Secret Manager Secret

```bash
# 创建 secret（默认全局；--location 则为区域 secret）
gcloud secrets create $SECRET_NAME \
  --project=$PROJECT_ID \
  --replication-policy=automatic \
  --labels=app=myapp,env=prod,owner=team-x

# 写入版本 1（值从 stdin 进来，不要写进 shell 历史）
printf '%s' "$SECRET_VALUE" | gcloud secrets versions add $SECRET_NAME \
  --project=$PROJECT_ID \
  --data-file=-
```

> 命令是 `gcloud secrets versions add`（**不是** `gcloud secret versions create`）；`--data-file=-` 表示从标准输入读。

### 1.3 启用 add-on

**新建集群**：

```bash
gcloud container clusters create $CLUSTER \
  --enable-secret-manager \
  --enable-secret-manager-rotation \
  --secret-manager-rotation-interval=120s \
  --location=$LOCATION \
  --cluster-version=1.32.2-gke.1059000 \
  --workload-pool=$PROJECT_ID.svc.id.goog
```

**存量集群**：

```bash
gcloud container clusters update $CLUSTER \
  --location=$LOCATION \
  --enable-secret-manager \
  --enable-secret-manager-rotation \
  --secret-manager-rotation-interval=120s
```

**Standard 集群**还要保证承载业务 Pod 的节点池启用了 metadata server：

```bash
gcloud container node-pools update NODE_POOL \
  --cluster $CLUSTER --location $LOCATION \
  --workload-metadata-config=GCE_METADATA
```

### 1.4 让 Pod 有权读 Secret（Workload Identity）

```bash
# 1) 建 KSA（一个应用一个）
kubectl create serviceaccount $KSA -n $NS

# 2) 给 KSA 授 secretAccessor（只在这一个 secret 上授，最小权限）
gcloud secrets add-iam-policy-binding $SECRET_NAME \
  --project=$PROJECT_ID \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/$PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"

# 3) 核对
gcloud secrets get-iam-policy $SECRET_NAME --project=$PROJECT_ID
```

### 1.5 SecretProviderClass（SPC）

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: myapp-secrets
  namespace: my-namespace
spec:
  provider: gke                 # 必须是 gke
  parameters:
    secrets: |
      - resourceName: "projects/my-project/secrets/my-app-db-password/versions/1"
        path: "password.txt"
      - resourceName: "projects/my-project/secrets/my-app-tls-cert/versions/latest"
        path: "tls.crt"
```

**`resourceName` 三种形态**：

| Secret 类型 | resourceName 格式 | 约束 |
|-------------|-------------------|------|
| 全局 | `projects/PROJECT_ID/secrets/NAME/versions/VERSION` | 无区域限制 |
| 区域 | `projects/PROJECT_ID/locations/LOCATION/secrets/NAME/versions/VERSION` | `LOCATION` **必须与集群区域一致** |

> 官方示例里也有 `versions/latest` 的写法（自动取最新版本）。

### 1.6 挂载到 Pod

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
  namespace: my-namespace
spec:
  template:
    spec:
      serviceAccountName: my-app-ksa
      containers:
      - name: app
        image: nginx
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
            secretProviderClass: myapp-secrets
      # 仅 Standard 集群需要；Autopilot 加了会被 API server 拒绝
      nodeSelector:
        iam.gke.io/gke-metadata-server-enabled: "true"
```

### 1.7 验证

```bash
kubectl get pods -n $NS
kubectl exec -n $NS <pod> -- ls -l /var/secrets          # 看文件，不看内容
kubectl exec -n $NS <pod> -- sha256sum /var/secrets/password.txt
```

轮换验证（自动轮换开启后）：加版本 → 等一个 rotation interval（默认 120s）→ 文件哈希变化、`restartCount` 不变。

---

## 2. 路径二：Secret Sync（同步为 K8s Secret）⚠️ 过渡桥梁

> 官方文档：*Synchronize secrets to Kubernetes Secrets*。
> **它会在集群里真的创建 K8s Secret 对象** —— 用它不能关闭"集群内不得有 K8s Secret"的 violation。

### 2.1 开启同步

```bash
# 需要 GKE >= 1.33，gcloud >= 378.0.0
gcloud container clusters update $CLUSTER --location=$LOCATION \
  --enable-secret-sync

# 附带自动轮换（默认 2 分钟，最小 1 分钟）
gcloud container clusters update $CLUSTER --location=$LOCATION \
  --enable-secret-sync-rotation \
  --secret-sync-rotation-interval=60s
```

### 2.2 KSA + 授权 + SPC

与路径一的 1.4 / 1.5 **完全一致**（SPC 同样是 `provider: gke`、`parameters.secrets`）。
差异只在第 3 步：不用挂 CSI 卷，而是声明一个 `SecretSync` 资源。

### 2.3 SecretSync 资源

```yaml
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: myapp-kube-secret
  namespace: my-namespace
spec:
  serviceAccountName: my-app-ksa
  secretProviderClassName: myapp-secrets
  secretObject:
    type: Opaque
    data:
    - sourcePath: "password.txt"     # 对应 SPC 里的 path
      targetKey: "PASSWORD"          # 生成的 K8s Secret 的 key
```

```bash
kubectl apply -f secret-sync.yaml
kubectl get secret myapp-kube-secret -n $NS -o yaml
kubectl describe secretSync myapp-kube-secret -n $NS     # 排障
```

> `SecretSync` 与 `SecretProviderClass` **必须在同一 namespace**；
> `sourcePath` 指的是 SPC 里 `parameters.secrets[].path`，不是 GSM 上的 secret 名。

---

## 3. 关键能力对比（已按官方文档校正）

| 能力 | 路径一 add-on（CSI） | 路径二 Secret Sync |
|------|----------------------|-------------------|
| 密钥落到 Pod 文件系统 | ✅ 是（内存文件系统，readOnly） | ❌ 否 |
| 通过 K8s Secret 对象访问 | ❌ 否（**这正是优点**） | ✅ 是 |
| 集群内是否产生 Secret 对象 | **否** | **是** → 不能关闭 violation |
| 免重启轮换 | ✅ 默认 120s / 最小 60s | ✅ `--enable-secret-sync-rotation`（默认 120s / 最小 60s） |
| 应用侧改造 | 改为读文件 | 不用改（继续读 env / Secret） |
| CMEK 加密 | ✅ GSM 能力，两条路径都支持 | ✅ 同左 |
| 细粒度访问控制 | ✅ secretAccessor 绑到 KSA principal | ✅ 同左 |
| 审计日志 | ✅ `AccessSecretVersion`（DATA_READ，需开启 Data Access 日志） | ✅ 同左 |
| 最低 GKE 版本 | `1.27.14-gke.1042001`（轮换 `1.32.2-gke.1059000`） | `1.33`（gcloud `378.0.0`） |
| 支持 Standard / Autopilot | ✅ / ✅ | ✅ / ✅ |
| Windows 节点 | ❌ 不支持 | ❌ 不支持 |
| 适用定位 | **主路径** | **过渡**（必须带退出计划） |

---

## 4. 迁移检查清单

```
□ 1. 确认 GKE 版本 >= 1.27.14-gke.1042001（自动轮换需 >= 1.32.2-gke.1059000；Secret Sync 需 >= 1.33）
□ 2. 确认节点是 Linux（Container-Optimized OS 或 Ubuntu），Windows 节点不支持
□ 3. 启用 API：secretmanager.googleapis.com / container.googleapis.com
□ 4. 确认 gcloud 版本足够新（rotation / secret-sync 相关 flag 需要较新的 gcloud）
□ 5. 启用 Workload Identity Federation for GKE
      - Standard：显式开启；Autopilot：默认已开启
      - Standard 承载业务 Pod 的节点池需 --workload-metadata-config=GCE_METADATA
□ 6. 启用 add-on（--enable-secret-manager [--enable-secret-manager-rotation]）
□ 7. 在 GSM 建 secret + 写版本（gcloud secrets create / gcloud secrets versions add）
□ 8. 给 KSA principal 授 roles/secretmanager.secretAccessor（按 secret 粒度）
□ 9. 建 SPC（provider: gke；resourceName 区域要与集群一致）
□ 10. 改造 Deployment：CSI 卷（driver secrets-store-gke.csi.k8s.io）
□ 11. 应用侧从 env 改为读文件
□ 12. 验证挂载 / 轮换生效 / 审计日志可查
□ 13. （仅过渡）建 SecretSync，并登记退出计划与截止日期
□ 14. 观察期后删除旧 K8s Secret（先 label 标记，观察 >= 4 周再删）
```

---

## 5. 前置条件与限制

1. **Workload Identity**：Standard 集群必须启用 WI Federation for GKE；Autopilot 默认启用。
2. **Standard vs Autopilot 的 nodeSelector**：Standard 加 `iam.gke.io/gke-metadata-server-enabled: "true"`；
   Autopilot **加了会被 API server 拒绝**。
3. **区域一致性**：区域 secret 的 location 必须与集群区域一致，否则拉取失败；全局 secret 无此限制。
4. **节点镜像**：支持 Container-Optimized OS / Ubuntu；**不支持 Windows Server 节点**。
5. **轮换语义**：CSI 轮换只更新文件，**应用必须自己重读文件**；env 注入永远拿不到新值。
6. **配额**：每次 Pod 启动都会调一次 `AccessSecretVersion`；全量滚动可能打满项目级 90,000 次/分钟。
7. **add-on 不支持 "Sync as Kubernetes Secret"**：官方明确说明，要同步请用 Secret Sync 功能。

---

## 6. ⚠️ 高频错误写法对照表（照着抄不会错）

> 这一节是本文档最有价值的部分：下面左列都是**网上 / AI 生成内容里常见的错误写法**，直接照抄会失败。

| # | ❌ 常见错误写法 | ✅ 正确写法 | 直接照抄的后果 |
|---|----------------|-------------|----------------|
| 1 | `gcloud secret versions create NAME --data=...` | `gcloud secrets versions add NAME --data-file=-`（先用 `gcloud secrets create` 建 secret） | 没有 `gcloud secret` 这个命令组，报 unknown command |
| 2 | SPC 写成 `apiVersion: secretmanager.gcp.io/v1beta1` + `provider: cloud-secret-manager` + `secretObjects:` | `apiVersion: secrets-store.csi.x-k8s.io/v1` + `provider: gke` + `spec.parameters.secrets:` | 这是**开源** CSI Driver 的 GCP provider 格式；GKE 托管 add-on 不认，Pod 挂载失败 |
| 3 | `secretName: PROJECT:region/secret-name` | `resourceName: projects/PROJECT_ID/secrets/NAME/versions/N` | 字段名与格式都错，CSI 解析失败 |
| 4 | `driver: secretmanager.storage.gcp.io` + `volumeHandle: CLUSTER/NS/SPC` | `driver: secrets-store-gke.csi.k8s.io` + `volumeAttributes.secretProviderClass: SPC_NAME` | driver 不存在 / 卷找不到 provider，Pod 卡 `ContainerCreating` |
| 5 | `kind: SecretSyncConfig` | `kind: SecretSync`（`apiVersion: secret-sync.gke.io/v1`） | 没有这个 CRD，apply 直接报错 |
| 6 | 认为 add-on 能"同步成 K8s Secret" | 官方明确 **add-on 不支持** 该特性，同步请用 Secret Sync | 方案选错，白干 |
| 7 | `gcloud container clusters describe --format="value(workloadIdentityFederationStatus)"` | `--format="value(workloadIdentityConfig.workloadPool)"`（非空即已启用） | 取不到值，误判"WI 未启用" |
| 8 | 认为 Secret Sync 不能自动轮换 | `--enable-secret-sync-rotation --secret-sync-rotation-interval=60s` | 误判轮换能力，做出错误排期 |
| 9 | 把 `workloadPoolConfig` 当作 WI 字段 | v1 API 里是 `workloadIdentityConfig`（`workloadPoolConfig` 已不存在） | 查不到字段 |
| 10 | 以为 Secret Sync 能关闭"集群内无 K8s Secret" violation | 它**会**创建 Secret 对象，只能算过渡 | 合规证据不成立 |

---

## 7. gcloud 版本提醒（本机实测）

本机 `gcloud 526.0.1` 的 `gcloud container clusters update --help` **只有** `--enable-secret-manager`，
**没有** `--enable-secret-manager-rotation` / `--secret-manager-rotation-interval` /
`--enable-secret-sync` / `--enable-secret-sync-rotation` / `--secret-sync-rotation-interval`。

执行前先自检：

```bash
gcloud version
gcloud container clusters update --help | grep -i secret
```

报 `unknown flag` 就升级 CLI（Homebrew 安装：`brew upgrade google-cloud-sdk`；
官方安装：`gcloud components update`），再重试。Secret Sync 官方要求 gcloud ≥ `378.0.0`。
