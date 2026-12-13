# 示例清单（可直接复制修改后使用）

## 1. GSM 建密 + 授权清单（给 01-create-sm-secrets.sh）

```csv
project,secret_name,location,namespace,ksa,value_file,labels
my-project,my-project-asia-east1-myapp-password,global,my-namespace,my-app-ksa,./values/myapp-password.txt,app=myapp,env=prod,owner=team-x
my-project,my-project-asia-east1-myapp-api-key,global,my-namespace,my-app-ksa,./values/myapp-api-key.txt,app=myapp,env=prod,owner=team-x
my-project,my-project-asia-east1-myapp-tls,asia-east1,my-namespace,my-app-ksa,./values/myapp-tls.crt,app=myapp,env=prod,owner=team-x
```

> - `value_file` 是**明文值文件路径**，请放在受控目录（如 `/tmp` + `chmod 600`），用完即删。
> - `location` 为 `global` 或区域名；区域 secret 必须与集群同区域。
> - 同一个 secret 可以由多个 KSA 读取 → 写多行（每行一个 KSA）。

## 2. SPC 生成清单（给 02-gen-secretproviderclass.sh）

```csv
namespace,spc_name,secret_project,secret_name,location,version,path
my-namespace,myapp-secrets,my-project,my-project-asia-east1-myapp-password,global,1,password.txt
my-namespace,myapp-secrets,my-project,my-project-asia-east1-myapp-api-key,global,1,api-key.txt
my-namespace,myapp-secrets,my-project,my-project-asia-east1-myapp-tls,asia-east1,1,tls.crt
```

> 同一个 `spc_name` 的多行会合并进同一个 SecretProviderClass 的 `secrets` 列表。

## 3. Deployment 改造片段（标准模板）

```yaml
spec:
  serviceAccountName: my-app-ksa
  template:
    spec:
      containers:
      - name: my-app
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
      # 仅 Standard 集群；Autopilot 删除本段
      nodeSelector:
        iam.gke.io/gke-metadata-server-enabled: "true"
```


## 4. 批量迁移流水线用到的 CSV 模板

### 4.1 密钥映射表（给 05-gen-namespace-spc.py）

```csv
k8s_secret,gsm_project,gsm_secret,location,version,path
db-cred,my-project,my-project-asia-east1-myapp-db-password,global,1,DB_PASSWORD
db-cred,my-project,my-project-asia-east1-myapp-db-username,global,1,DB_USERNAME
tls-cert,my-project,my-project-asia-east1-myapp-tls,asia-east1,1,tls.crt
```

> - 一个 K8s Secret 拆成多个 GSM Secret 时写多行（`path` 各自不同）。
> - `path` 建议 = 原 key 名 → 应用侧改动最小（见 [../09-smooth-migration-playbook.md](../09-smooth-migration-playbook.md) §4）。
> - `version` 写具体版本号，不写 `latest`。

### 4.2 CSI 注入映射表（给 04-batch-inject-csi.sh）

```csv
namespace,kind,name,spc,ksa,mount_path,volume_name
my-namespace,Deployment,my-app,my-namespace-secrets,my-app-ksa,/var/secrets,secrets-volume
my-namespace,Deployment,my-worker,my-namespace-secrets,my-worker-ksa,/var/secrets,secrets-volume
my-namespace,CronJob,my-job,my-namespace-secrets,,/var/secrets,secrets-volume
my-namespace,StatefulSet,my-sts,my-namespace-secrets,my-sts-ksa,/var/secrets,secrets-volume
```

### 4.3 灰度批次表（给 08-safe-rollout.sh）

```csv
namespace,kind,name
my-namespace,deployment,my-app
my-namespace,deployment,my-worker
my-namespace,statefulset,my-sts
```

### 4.4 完整流水线命令（一条命令序列）

```bash
# ① 盘点 (输出 secret-inventory.csv / secret-summary.csv)
./scripts/00-inventory-k8s-secrets.sh -o ./inventory

# ② 人工补齐 gsm-mapping.csv (见 5.1), 然后生成 SPC
./scripts/05-gen-namespace-spc.py \
  --inventory ./inventory/secret-inventory.csv \
  --mapping ./gsm-mapping.csv \
  --out ./spc --scope namespace

# ③ 批量改写清单 (默认只输出 diff; 确认后加 --apply)
./scripts/04-batch-inject-csi.sh \
  --dir ../myapp-manifests \
  --mapping ./csi-injection-map.csv \
  --mode shadow                       # Phase 0 影子挂载

# ④ 前置检查
./scripts/06-preflight-check.sh -n my-namespace -c my-cluster -l asia-east1 \
  -p my-project -k my-app-ksa -s my-project-asia-east1-myapp-db-password

# ⑤ 影子验证 (旧 Secret 值 vs 新 CSI 文件值)
./scripts/07-shadow-verify.sh -n my-namespace -d my-app \
  -s db-cred -k password -m /var/secrets/DB_PASSWORD

# ⑥ 灰度滚动 (失败自动回滚)
./scripts/08-safe-rollout.sh -f ./rollout-batch.csv --observe 300

# ⑦ 迁移后验收
./scripts/03-verify-migration.sh -n my-namespace -p my-project
```

> 阶段推进：`--mode shadow` → 验证通过后 `--mode switch` → 应用改造完成 → `--mode exclusive` → 观察 4 周后删除旧 K8s Secret。

---

## 5. 过渡方案：SecretSync（仅 env 型应用临时使用）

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
      targetKey: "DB_PASSWORD"
```
