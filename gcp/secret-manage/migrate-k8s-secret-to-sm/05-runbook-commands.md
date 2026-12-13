# 05 · Runbook 命令手册（端到端）

> 全部命令已按 Google 官方文档核对。示例中的尖括号变量需替换。
> 敏感值一律**不打印明文**，用长度/哈希校验。
>
> 📌 只想要「能直接抄的命令 + 常见错误写法对照」，看 [12-quick-start-two-paths.md](12-quick-start-two-paths.md)。

---

## 0. 变量约定

```bash
export PROJECT_ID="my-project"
export PROJECT_NUMBER="$(gcloud projects describe $PROJECT_ID --format='value(projectNumber)')"
export CLUSTER="my-cluster"
export LOCATION="asia-east1"          # 集群区域
export NS="my-namespace"
export KSA="my-app-ksa"
export SECRET_NAME="my-project-asia-east1-myapp-password"
export SECRET_VERSION="1"
export GSM_PROJECT_ID="$PROJECT_ID"   # secret 所在项目（可与集群项目不同）
```

> `PROJECT_NUMBER` 与 `PROJECT_ID` 不同，principal URI 里必须用 **number**。

---

## 1. 集群侧：启用 add-on

```bash
# 1.1 前置检查（workloadIdentityConfig 是 v1 API 里的现行字段，workloadPoolConfig 已废弃）
gcloud container clusters describe $CLUSTER --location $LOCATION \
  --format="yaml(currentMasterVersion, workloadIdentityConfig, secretManagerConfig, secretSyncConfig)"

# 1.2 开启 Secret Manager add-on + 自动轮换（默认 120s，最小 60s）
gcloud container clusters update $CLUSTER --location $LOCATION \
  --enable-secret-manager \
  --enable-secret-manager-rotation \
  --secret-manager-rotation-interval=120s

# 1.3 验证
gcloud container clusters describe $CLUSTER --location $LOCATION | grep secretManagerConfig -A 4
```

> ⚠️ **CLI 版本自检**：`--enable-secret-manager-rotation` / `--secret-manager-rotation-interval` /
> `--enable-secret-sync*` 是较新 gcloud 才有的 flag。报 `unknown flag` 就先升级：
> Homebrew `brew upgrade google-cloud-sdk`；官方安装包 `gcloud components update`；
> Secret Sync 官方要求 gcloud ≥ `378.0.0`。
> 判定 WI Federation 是否启用：
> `gcloud container clusters describe $CLUSTER --location $LOCATION --format="value(workloadIdentityConfig.workloadPool)"`（非空即已启用）。

**Standard 集群**还需要承载业务 Pod 的节点池启用 metadata server：

```bash
gcloud container node-pools update NODE_POOL \
  --cluster $CLUSTER --location $LOCATION \
  --workload-metadata-config=GCE_METADATA
```

**Autopilot**：不需要 nodeSelector；且 **Autopilot 拒绝** `iam.gke.io/gke-metadata-server-enabled` 这个 nodeSelector。

### 1.4 可选：开启 Secret Sync（仅过渡期需要）

```bash
# 需要 GKE >= 1.33，gcloud >= 378.0.0
gcloud container clusters update $CLUSTER --location $LOCATION \
  --enable-secret-sync \
  --enable-secret-sync-rotation \
  --secret-sync-rotation-interval=60s
```

---

## 2. GSM 侧：创建 secret

### 2.1 全局 secret（默认）

```bash
gcloud secrets create $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --replication-policy=automatic \
  --labels=app=myapp,env=prod,owner=team-x

# 写入版本 1（从文件；不要把值写进 shell 历史）
printf '%s' "$SECRET_VALUE" | gcloud secrets versions add $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --data-file=-
```

### 2.2 区域 secret（有数据驻留要求时）

```bash
gcloud secrets create $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --location=$LOCATION \
  --replication-policy=automatic
```

> 区域 secret 的 `resourceName` 必须是 `projects/P/locations/LOC/secrets/S/versions/N`，
> 且 **LOC 必须与集群区域一致**，否则 CSI 拉取失败。

### 2.3 CMEK（客户自管加密密钥）

```bash
# 1) 创建 KMS key（已有可跳过）
gcloud kms keys create my-secret-key --location=$LOCATION --project=$GSM_PROJECT_ID

# 2) 创建带 CMEK 的 secret
gcloud secrets create $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --replication-policy=automatic \
  --kms-key=projects/$PROJECT_NUMBER/locations/$LOCATION/keyRings/my-ring/cryptoKeys/my-secret-key
```

### 2.4 给 KSA 授读权限（最小权限：只在这一个 secret 上）

```bash
gcloud secrets add-iam-policy-binding $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/$PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"
```

**核对授权**：

```bash
gcloud secrets get-iam-policy $SECRET_NAME --project=$GSM_PROJECT_ID
```

> 出现 `deleted:serviceAccount:...` 说明绑的是已删除的 GSA，需要清理。

### 2.5 跨项目场景

```bash
# secret 在另一个项目：在 secret 所在项目上绑 principal（principal 仍用"集群项目"的 pool）
gcloud secrets add-iam-policy-binding $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/$CLUSTER_PROJECT_NUMBER/locations/global/workloadIdentityPools/$CLUSTER_PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"
```

---

## 3. KSA 与 Workload Identity

### 3.1 创建独立 KSA（推荐 per-app）

```bash
kubectl create serviceaccount $KSA -n $NS

# 若集群使用 legacy Workload Identity（KSA→GSA），再补注解：
# kubectl annotate serviceaccount $KSA -n $NS \
#   iam.gke.io/gcp-service-account=rt-gsa@$PROJECT_ID.iam.gserviceaccount.com
```

> 推荐用 **WI Federation**（principal 直接绑 KSA），而不是 legacy 的 GSA 注解：
> 权限直接落在 KSA 上，一个应用一个身份，审计日志里也能直接看到 KSA。

### 3.2 确认 Pod 用的就是它

```bash
kubectl get deploy $APP -n $NS -o jsonpath='{.spec.template.spec.serviceAccountName}{"\n"}'
```

---

## 4. 生成 SecretProviderClass（SPC）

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
      - resourceName: "projects/my-project/secrets/my-secret/versions/1"
        path: "password.txt"
      - resourceName: "projects/my-project/secrets/my-cert/versions/latest"
        path: "tls.crt"
```

> `provider: gke` + driver `secrets-store-gke.csi.k8s.io` 是 GKE 托管 add-on 的固定组合。
> 从开源 CSI Driver 迁移时，这两个字段必须一起改。

生成与批量创建见 [scripts/02-gen-secretproviderclass.sh](scripts/02-gen-secretproviderclass.sh)。


---

## 5. 改造 Deployment

### 5.1 文件挂载（方案 A，主路径）

```yaml
spec:
  serviceAccountName: my-app-ksa
  template:
    spec:
      containers:
      - name: my-app
        env:
        - name: LOG_LEVEL              # 非敏感配置继续用 env
          value: "info"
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
      # 仅 Standard 集群需要
      nodeSelector:
        iam.gke.io/gke-metadata-server-enabled: "true"
```

### 5.2 应用侧从 env 改为读文件

| 运行时 | 做法 |
|--------|------|
| Spring Boot | `spring.config.import=optional:file:/var/secrets/`，或 `spring.config.additional-location`；密钥用 `${DB_PASSWORD:}` 占位从文件读 |
| Node.js | 启动时 `fs.readFileSync('/var/secrets/password.txt','utf8').trim()` |
| Python | `pathlib.Path('/var/secrets/password.txt').read_text().strip()` |
| Shell 启动脚本 | `export DB_PASSWORD="$(cat /var/secrets/password.txt)"`（注意仍会进进程环境，必要时改配置注入） |
| Go | 启动时读文件写入配置结构体，**不要** `os.Setenv` |

> 原则：**读进内存/配置结构，不要再塞回环境变量**，否则 env 泄露面依旧存在。

### 5.3 过渡方案 B：SecretSync（env 型应用临时用）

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
    - sourcePath: "password.txt"
      targetKey: "PASSWORD"
```

```bash
kubectl apply -f secretsync-myapp.yaml -n $NS
kubectl get secret myapp-kube-secret -n $NS -o yaml | head -20
kubectl describe secretsync myapp-kube-secret -n $NS
```

> ⚠️ 这条路径**仍然会在集群里生成 K8s Secret 对象**，只能作为过渡，且必须登记退出计划。

---

## 6. 验证

### 6.1 挂载成功

```bash
kubectl get pods -n $NS
kubectl describe pod <pod> -n $NS | grep -A5 'Events:'
# 挂载文件（不打印内容，只看元信息）
kubectl exec -n $NS <pod> -- ls -l /var/secrets
kubectl exec -n $NS <pod> -- wc -c /var/secrets/password.txt
kubectl exec -n $NS <pod> -- sha256sum /var/secrets/password.txt
```

> 期望：文件存在、权限 0444、属主 root、大小与 GSM 版本一致。

### 6.2 轮换生效（自动轮换）

```bash
# 1) 加新版本
printf '%s' "$NEW_VALUE" | gcloud secrets versions add $SECRET_NAME --data-file=-

# 2) 等 rotation interval（默认 120s）
sleep 130

# 3) 确认容器内文件已更新，且 Pod 没有重启
kubectl exec -n $NS <pod> -- sha256sum /var/secrets/password.txt
kubectl get pod <pod> -n $NS -o jsonpath='{.status.containerStatuses[0].restartCount}{"\n"}'
kubectl exec -n $NS <pod> -- stat -c '%Y' /var/secrets/password.txt
```

### 6.3 审计日志（证明"谁读了密钥"）

```bash
gcloud logging read \
  'protoPayload.methodName="google.cloud.secretmanager.v1.SecretManagerService.AccessSecretVersion"' \
  --project=$PROJECT_ID \
  --limit=20 \
  --format="table(timestamp, protoPayload.authenticationInfo.principalEmail, protoPayload.resourceName)"
```

> 若查不到记录，先确认 **Data Access 日志已开启**（默认关闭）。

### 6.4 批量校验

见 [scripts/03-verify-migration.sh](scripts/03-verify-migration.sh)。

---

## 7. 轮换操作 Runbook（生产）

```mermaid
sequenceDiagram
  participant OP as 操作人
  participant GSM as Secret Manager
  participant CSI as CSI Driver
  participant APP as 应用
  OP->>GSM: 1) 添加新版本 (versions/2)
  GSM-->>OP: version 2
  Note over CSI,APP: 自动轮换：CSI 周期检查并原地更新文件
  OP->>APP: 2) 确认应用已生效（业务指标/日志）
  OP->>GSM: 3) 确认稳定后 disable versions/1
  Note over GSM: 观察 ≥ 1 周
  OP->>GSM: 4) destroy versions/1
```

**要点**

1. **先加新版本，不改 SPC**（自动轮换模式下 CSI 会拉最新版本）。
2. 若 SPC 里写死了 `versions/1`，则需要改 SPC + 滚动发布 —— 这是"固定版本"策略的代价（换来可回滚性）。
3. 应用若不支持热加载 → 轮换后必须滚动重启，需在变更窗口执行。
4. 生产 secret **不要设 expiration**；退役用 `disable` → 观察 → `destroy`。
5. 轮换后应能从审计日志看到新的 `AccessSecretVersion` 记录（含新版本号）。

---

## 8. 退役与清理

```bash
# 1) 确认没有 Pod 再引用旧 K8s Secret
kubectl get secret $OLD_SECRET -n $NS -o json | jq '.metadata'

# 2) 标记废弃（先不删）
kubectl label secret $OLD_SECRET -n $NS migration=gsm-done --overwrite

# 3) 观察 ≥ 4 周后删除
kubectl delete secret $OLD_SECRET -n $NS
```

GSM 侧销毁版本：

```bash
gcloud secrets versions disable $SECRET_NAME $OLD_VERSION --project=$GSM_PROJECT_ID
gcloud secrets versions destroy $SECRET_NAME $OLD_VERSION --project=$GSM_PROJECT_ID
```

---

## 9. 故障排查速查表

| 现象 | 常见原因 | 处理 |
|------|----------|------|
| Pod 卡在 `ContainerCreating`，事件 `FailedMount` | SPC 不存在 / 名字写错 / namespace 不一致 | `kubectl describe pod` 看事件；确认 SPC 在同一 ns |
| 事件含 `permission denied` / `403` | KSA 没绑 secretAccessor，或 principal URI 用了 project id 而非 number | 用 `get-iam-policy` 核对；重新绑定 |
| 事件 `secret not found` | `resourceName` 拼错 / 版本不存在 / 区域不匹配 | 检查 `gcloud secrets versions list` |
| 区域不匹配报错 | 区域 secret 与集群不同区域 | secret 建在集群区域，或改用全局 secret |
| Standard 集群 Pod 无 token | 节点池未开 metadata server | `--workload-metadata-config=GCE_METADATA` |
| Autopilot 拒绝创建 Pod | 加了 `nodeSelector: iam.gke.io/gke-metadata-server-enabled` | Autopilot 去掉该 nodeSelector |
| 文件是旧值 | 应用启动时读一次并缓存 / 轮换未启用 | 开 `--enable-secret-manager-rotation`；应用改热加载 |
| `429 RESOURCE_EXHAUSTED` | Access 配额打满 | 降低滚动并发；申请提升配额 |
| 私有集群拉不到密钥 | 节点无出网 / VPC-SC perimeter 不含 GSM | 配 PSC/Cloud NAT/代理；核对 perimeter |
| SecretSync 报 conflict | 其他控制器也在改同一 K8s Secret | 停用冲突方；SecretSync 需独占该 Secret |
| CSI 驱动不更新 | 集群版本过低 | ≥ 1.32.2-gke.1059000 才有自动轮换 |

