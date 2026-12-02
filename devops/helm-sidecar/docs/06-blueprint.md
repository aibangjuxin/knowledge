# 06 · 推荐实现蓝图（方案 A + B）

> 目标产出：
> 1. SLIM Controller 独立部署（方案 B）
> 2. SLIM 数据面以 sidecar 形式注入 API Deployment（方案 A）
> 3. 业务侧通过 `localhost:46357` 接入，**Pod 内无 helm、无 K8s 写权限**

---

## 6.0 总体流水线

```
┌────────────────── CI / GitOps ──────────────────┐        ┌──────── GKE ────────┐
│                                                 │        │                     │
│ 1. helm template slim-control-plane ────────────┼───────►│ Deployment/Service  │
│                                                 │  apply │ (Controller)        │
│                                                 │        │                     │
│ 2. helm template slim --show-only deployment     │        │                     │
│      + configmap  ──► 抽取 container/config     │        │                     │
│                                                 │        │                     │
│ 3. kustomize patch / post-renderer ─────────────┼───────►│ Deployment/api      │
│      (注入 slim sidecar + ConfigMap)            │  apply │  ├ api (main)       │
│                                                 │        │  └ slim (sidecar)   │
└─────────────────────────────────────────────────┘        └─────────────────────┘
```

---

## 6.1 Step 1：部署 SLIM Controller（独立）

```bash
helm upgrade --install slim-control-plane \
  oci://ghcr.io/agntcy/slim/helm/slim-control-plane \
  --version v2.9.2 \
  --namespace appteam \
  --create-namespace \
  --set slim.image.repository=ghcr.io/agntcy/slim
```

落地检查：

```bash
kubectl -n appteam get deploy,svc | grep slim
kubectl -n appteam logs deploy/slim-control-plane --tail=50
```

> Controller 的 **southbound API 端口**（chart 默认 `46358`）是数据面注册地址。
> 生产环境建议开 mTLS（SPIRE），见 [05](05-slim-chart-anatomy.md) §5.5。

---

## 6.2 Step 2：渲染并抽取 sidecar 定义

```bash
#!/usr/bin/env bash
# scripts/render-slim-sidecar.sh
set -euo pipefail

CHART_VERSION="v2.9.2"
NAMESPACE="appteam"
OUT_DIR="${1:-manifests/slim}"

mkdir -p "$OUT_DIR"

# 2.1 渲染 Deployment 模板 → 抽 container
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version "$CHART_VERSION" -n "$NAMESPACE" \
  --show-only templates/deployment.yaml \
  | yq '.spec.template.spec.containers[0]' > "$OUT_DIR/slim-container.yaml"

# 2.2 渲染 ConfigMap 模板 → 抽 config.yaml
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version "$CHART_VERSION" -n "$NAMESPACE" \
  --show-only templates/configmap.yaml \
  | yq '.data."config.yaml"' > "$OUT_DIR/slim-config.yaml"

# 2.3 自检：必须包含关键字段
grep -q 'ghcr.io/agntcy/slim' "$OUT_DIR/slim-container.yaml"
grep -q '46357'                 "$OUT_DIR/slim-config.yaml"

echo "OK: $OUT_DIR"
```

> **注意**：抽出来的 container 里带着 chart 原始的 `volumeMounts`（`config-volume`）与
> `readinessProbe`（tcpSocket 46357）。要么保留并同步注入对应 volume，要么在注入时改写
> （推荐改写：挂载路径统一成 `/etc/slim/config.yaml`，探针保留）。


---

## 6.3 Step 3：生成 sidecar 的 ConfigMap

```yaml
# manifests/slim/slim-configmap.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: slim-config
  namespace: appteam
  labels:
    app.kubernetes.io/name: slim
data:
  config.yaml: |
    tracing:
      log_level: info
      display_thread_names: true
    runtime:
      n_cores: 0
      thread_name: slim-data-plane
      drain_timeout: 10s
    services:
      slim/0:
        node_id: ${env:SLIM_NODE_ID}
        domain_name: "cluster-a.example"
        # 生产建议开启鉴权（shared_secret 与 Controller 的 topology.registration_auth 一致）
        # auth:
        #   type: shared_secret
        #   secret: "example-shared-secret"
        dataplane:
          servers:
            - endpoint: "0.0.0.0:46357"
              tls:
                insecure: true
          clients: []
        controller:
          servers:
            - endpoint: "0.0.0.0:46358"
              tls:
                insecure: true
          clients:
            - endpoint: "slim-control-plane.appteam.svc.cluster.local:46358"
              tls:
                insecure: true
```

要点：

- `node_id: ${env:SLIM_NODE_ID}` —— SLIM 配置支持环境变量插值，容器 env 注入 Pod 名即可。
- **sidecar 不需要 peer 发现**（没有 `peers.discovery`）→ **完全不需要 K8s API 权限**，
  也就**不需要挂 ServiceAccount token**。
- `controller.clients` 指向 Controller 的 ClusterIP，这是 sidecar 唯一需要的网络出口。

---

## 6.4 Step 4：注入 sidecar

### 4a. Kustomize patch（推荐）

```yaml
# manifests/slim/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - slim-configmap.yaml

patches:
  - target:
      kind: Deployment
      name: api-server
    patch: |-
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: api-server
      spec:
        template:
          spec:
            containers:
              - name: slim
                image: ghcr.io/agntcy/slim:3.4.6
                command: ["/slim"]
                args: ["--config", "/etc/slim/config.yaml"]
                env:
                  - name: SLIM_NODE_ID
                    valueFrom:
                      fieldRef:
                        fieldPath: metadata.name
                  - name: MY_POD_IP
                    valueFrom:
                      fieldRef:
                        fieldPath: status.podIP
                ports:
                  - name: data-plane-0
                    containerPort: 46357
                  - name: controller-0
                    containerPort: 46358
                readinessProbe:
                  tcpSocket:
                    port: 46357
                  initialDelaySeconds: 2
                  periodSeconds: 5
                resources:
                  requests:
                    cpu: 50m
                    memory: 96Mi
                  limits:
                    memory: 256Mi
                volumeMounts:
                  - name: slim-config
                    mountPath: /etc/slim/config.yaml
                    subPath: config.yaml
                    readOnly: true
            volumes:
              - name: slim-config
                configMap:
                  name: slim-config
```

### 4b. Native sidecar 变体（生命周期可控）

如果集群 ≥ 1.29，可把 slim 放到 `initContainers` 并加 `restartPolicy: Always`，
这样 **slim 一定先于 api 启动、且在 api 之前退出**：

```yaml
      initContainers:
        - name: slim
          image: ghcr.io/agntcy/slim:3.4.6
          restartPolicy: Always
          command: ["/slim"]
          args: ["--config", "/etc/slim/config.yaml"]
          # ... 其余字段同上
```

> 代价：init container 里的 sidecar **不计入 Pod 的 restart 行为**（由 kubelet 管理），
> 且 `kubectl logs` 需要带 `-c slim`；部分监控/日志采集对 init container 的支持要单独确认。

---

## 6.5 Step 5：验证清单

```bash
# 1) 渲染结果是否合法
kustomize build manifests/slim | kubectl apply --dry-run=server -f -

# 2) 与线上对比
kubectl -n appteam diff deployment api-server -f <(kustomize build manifests/slim)

# 3) 应用后检查
kubectl -n appteam get pod -l app=api-server -o wide
kubectl -n appteam logs -l app=api-server -c slim --tail=100

# 4) 端口连通性（进 Pod 测）
kubectl -n appteam exec deploy/api-server -c api -- \
  sh -c 'nc -vz 127.0.0.1 46357 || true'

# 5) Controller 是否看到节点
slimctl controller node list
```

| 检查点 | 期望 |
|---|---|
| Pod Ready | true（slim 的 readinessProbe 通过） |
| slim 日志 | 无 panic；能看到 data plane 监听 46357 |
| Controller `node list` | 出现 `<pod-name>` 节点 |
| 业务日志 | SDK 连接 `localhost:46357` 成功，publish/subscribe 正常 |
| 权限 | `kubectl auth can-i --list` 在 slim 容器里为空（无 token） |


---

## 6.6 Step 6：业务侧接入

```go
// 业务侧连本机 sidecar（而不是 Service）
slim, err := slim.NewSlim(ctx, "127.0.0.1:46357")
if err != nil { return err }
defer slim.Close()

pub, err := slim.NewPublisher("appteam/api")
if err != nil { return err }
if err := pub.Publish(ctx, []byte("hello")); err != nil { return err }
```

要点：

1. **必须做重试**：sidecar 可能比业务进程晚几秒就绪 → SDK 连接要带退避重试。
2. **不要在业务进程里假设 SLIM 一定在**：降级策略（消息丢弃 / 本地队列 / 快速失败）要显式设计。
3. **健康检查**：把 `localhost:46357` 的连通性纳入业务健康检查（但别把它算进 readiness，
   否则 SLIM 抖动会把业务 Pod 摘掉）。

---

## 6.7 备选路径

### 备选 1：完全不做 sidecar（SLIM 独立 Deployment）

```bash
helm upgrade --install slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version v2.9.2 -n appteam \
  --set slim.replicaCount=2 \
  --set autoscaling.enabled=true
```

业务连 `slim.appteam.svc.cluster.local:46357`。
**运维成本最低**，没有 selector 陷阱、没有版本耦合。

### 备选 2：Kyverno 全集群注入

见 [03](03-sidecar-injection.md) §3.4。适合"平台团队统一治理"，不适合"一个服务单独试"。

### 备选 3：进程内嵌入（不跑 sidecar 进程）

Go/Rust 直接链接 `slim-bindings`，SLIM 跑在业务进程内。
延迟最低，但业务镜像变大、升级耦合更强。

