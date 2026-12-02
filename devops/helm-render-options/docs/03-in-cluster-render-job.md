# 03 —— 路径 A：GKE Job / CronJob 渲染器

> **定位**：最省事的"集群内渲染"。没有常驻组件，跑一次退一次。
> 适合 **PoC 验证**、**定时全量产物**、**人工按需出 YAML**。

---

## 1. 架构

```
  kubectl create job / CronJob 定时
                │
                ▼
   Pod: helm-renderer (alpine/helm:4.3.1)
     1. helm pull   oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2
     2. helm template slim ./slim --values values.yaml --namespace appteam
     3. 输出 YAML → stdout / GCS / ConfigMap
     4. 退出码 0 = 成功
```

**注意**：Job 方式下 Pod **没有** API Server 的写权限（不需要），
但如果用了 `--dry-run=server`，就**需要**集群读权限（ServiceAccount + RBAC）。

---

## 2. 可直接使用的清单

### 2.1 Job（手动触发，跑一次出一份）

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: helm-render-slim
  namespace: appteam
  annotations:
    # 记录这次渲染的输入，便于事后复现
    helm.sh/chart-version: "v2.9.2"
    helm.sh/chart-digest: "sha256:REPLACE_WITH_DIGEST"
spec:
  backoffLimit: 2
  ttlSecondsAfterFinished: 3600        # 跑完 1 小时自动清理
  template:
    spec:
      restartPolicy: Never
      serviceAccountName: helm-renderer
      containers:
        - name: renderer
          image: alpine/helm:4.3.1
          command: ["/bin/sh", "-c"]
          args:
            - |
              set -euo pipefail
              helm pull oci://ghcr.io/agntcy/slim/helm/slim \
                --version v2.9.2 --destination /tmp/chart
              helm template slim /tmp/chart/slim-v2.9.2.tgz \
                --namespace appteam \
                --values /values/values.yaml \
                --output-dir /out
              # 产物①：写到 stdout（kubectl logs 可见）
              find /out -name '*.yaml' -exec cat {} +
              # 产物②：写到 ConfigMap（≤1MiB，超过会被 API 拒绝）
              # kubectl create configmap slim-rendered --from-file=/out --dry-run=client -o yaml | kubectl apply -f -
              # 产物③：写 GCS（需要 SA 带 roles/storage.objectCreator）
              # gsutil -m cp -r /out gs://example-bucket/renders/$(date +%s)/
          volumeMounts:
            - name: values
              mountPath: /values
              readOnly: true
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits:   { cpu: 500m, memory: 256Mi }
      volumes:
        - name: values
          configMap:
            name: slim-values
```

### 2.2 CronJob（定时全量渲染）

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: helm-render-slim-cron
  namespace: appteam
spec:
  schedule: "17 3 * * *"        # 避开整点错峰
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 2
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: Never
          serviceAccountName: helm-renderer
          containers:
            - name: renderer
              image: alpine/helm:4.3.1
              args: ["/bin/sh", "-c", "helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 -n appteam | gzip > /dev/stdout"]
```

### 2.3 ServiceAccount + RBAC（只读，最小权限）

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: helm-renderer
  namespace: appteam
---
# 只有在需要 --dry-run=server / lookup 时才需要这个 Role；
# 纯离线渲染（helm template 无 --dry-run=server）可以完全不给集群权限。
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: helm-renderer-read
  namespace: appteam
rules:
  - apiGroups: [""]
    resources: ["configmaps", "secrets", "services"]
    verbs: ["get", "list"]
  - apiGroups: ["apps"]
    resources: ["deployments", "statefulsets"]
    verbs: ["get", "list"]
```

> **Autopilot 兼容性**：Job / CronJob / Deployment 都是 Autopilot 允许的标准工作负载，
> 渲染器不需要特权容器、不需要 `hostPath`、不需要 `hostNetwork`，因此无需 WorkloadAllowlist。
> 但 Autopilot 对 `resources.requests` 有下限要求（CPU ≥ 10m，内存 ≥ 10Mi，示例值满足）。

---

## 3. 触发方式

```bash
# 手动跑一次
kubectl -n appteam create job --from=cronjob/helm-render-slim-cron helm-render-$(date +%s)

# 看产物（两种：stdout 日志 / 落盘后 kubectl cp）
kubectl -n appteam logs job/helm-render-$(date +%s)

# 结果直接管道到本地
kubectl -n appteam create job --from=cronjob/helm-render-slim-cron render-now \
  -- kubectl apply -f -
kubectl -n appteam wait --for=condition=complete job/render-now --timeout=120s
kubectl -n appteam logs job/render-now | grep -v '^#'
```

---

## 4. 优缺点

| 优点 | 缺点 |
|:---|:---|
| 实现成本最低，无常驻组件 | 每次有 Pod 冷启动延迟（数秒~数十秒） |
| 完全在集群内，能读真实集群状态（`lookup`） | 参数化差：改 values 要改 ConfigMap 再重跑 |
| 产物可直接落 GCS / ConfigMap / 日志 | 不适合高频调用（Pod 启动开销无法摊薄） |
| RBAC 可控到"只读" | Job 名与产物目录会随时间堆积（需 TTL/清理） |
| 与 Autopilot 兼容 | 每次渲染都产生一次容器启动成本，规模化后不划算 |

---

## 5. 什么情况下选它

- ✅ **PoC**：先证明"集群内确实能渲染出想要的东西"，成本最低。
- ✅ **定时全量产物**：每天/每小时出一份完整 YAML 用于审计或 diff。
- ✅ **人工排查**：现场 `create job` 跑一次看渲染结果，比调试常驻服务快。
- ❌ 高频参数化调用 → 换 [B 渲染服务 API](04-render-service-api.md)。
- ❌ 需要持续收敛 → 换 [D GitOps 控制器](06-gitops-render-controllers.md)。

---

## 6. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| `helm template` 报 `lookup` 返回空 | 离线渲染不连集群 | 加 `--dry-run=server`，并给 SA 集群读权限 |
| ConfigMap 写入失败 | ConfigMap 硬上限 1MiB | 产物写 GCS，ConfigMap 只存摘要/哈希 |
| Job 反复重试 | chart 拉不到（OCI 私有仓库未登录） | 改用公开 chart，或把凭据挂 Secret 后 `helm registry login` |
| `helm pull` 的 chart 版本与预期不符 | 用了浮动 tag | 固定 version + 记录 digest 到注解 |
| Autopilot 上 Pod 被拒 | `resources.requests` 低于下限 / 使用了特权字段 | 补足 requests；去掉特权字段 |
| CronJob 积压 | 上一轮没跑完 | `concurrencyPolicy: Forbid` + 拉长 schedule 间隔 |
