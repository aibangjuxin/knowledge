# 05 · SLIM Chart 解剖（`helm/slim` 到底是什么）

> 事实来源（2026-02 拉取）：
> - Chart 源码：`https://github.com/agntcy/slim-staging`（`charts/` 目录）
> - OCI Chart：`oci://ghcr.io/agntcy/slim/helm/slim`（chart version `v2.9.2`，appVersion `3.4.6`）
> - 运行镜像：`ghcr.io/agntcy/slim:3.4.6`
> - 文档站：`https://slim.agntcy.org`

---

## 5.1 四个 Chart 的分工

| Chart | 作用 | 关键模板 |
|---|---|---|
| `charts/slim` | **数据面**（Data Plane）：应用接入的消息路由节点 | deployment / service / configmap / serviceaccount / rbac-peer-discovery / hpa / ingress |
| `charts/slim-control-plane` | **控制面**（Controller）：节点注册、域/链路/路由下发 | deployment / service / configmap / ingress-north / ingress-south / pvc / hpa |
| `charts/slim-channel-manager` | **频道管理**（group session / 邀请成员等） | deployment / service / ingress / pvc |
| `charts/slim-spire` | **SPIRE**（mTLS 身份）：给 SLIM 工作负载签发 SVID | 上游 spire-server / spire-agent / csi-driver |

> **sidecar 化只针对 `charts/slim`（数据面）**。
> Controller / Channel Manager / SPIRE 都是**全局单例语义**，必须独立部署。

---

## 5.2 `charts/slim` 渲染出的资源

```
ServiceAccount/slim
Role/slim-peer-discovery                 (list/watch endpointslices)
RoleBinding/slim-peer-discovery
ConfigMap/slim                           (内含 config.yaml)
Deployment/slim                          (容器: /slim --config /config.yaml)
Service/slim                             (ClusterIP, 46357 / 46358)
HorizontalPodAutoscaler/slim             (autoscaling.enabled=true 时)
Ingress/slim                             (slim.ingresses 非空时)
ClusterSPIFFEID/...                      (spire.enabled=true 时)
```

### 容器定义（渲染后的真实样子）

```yaml
containers:
  - name: slim
    image: ghcr.io/agntcy/slim:3.4.6
    command: ["/slim"]
    args: ["--config", "/config.yaml"]
    env:
      - name: SLIM_NODE_ID
        valueFrom: { fieldRef: { fieldPath: metadata.name } }   # 节点身份=Pod 名
      - name: MY_POD_IP
        valueFrom: { fieldRef: { fieldPath: status.podIP } }
    ports:
      - name: data-plane-0
        containerPort: 46357
      - name: controller-0
        containerPort: 46358
    readinessProbe:
      tcpSocket: { port: 46357 }
      initialDelaySeconds: 2
      periodSeconds: 5
    volumeMounts:
      - name: config-volume
        mountPath: /config.yaml
        subPath: config.yaml
```

### 默认 config.yaml（chart values 渲染结果，节选）

```yaml
tracing:
  log_level: debug
runtime:
  n_cores: 0
  thread_name: slim-data-plane
  drain_timeout: 10s
services:
  slim/0:
    node_id: ${env:SLIM_NODE_ID}
    peers:
      topology: full_mesh
      discovery:
        type: kubernetes
        namespace: '{{ .Release.Namespace }}'
        service_name: '{{ include "slim.fullname" . }}'
    dataplane:
      servers:
        - endpoint: '0.0.0.0:46357'
          tls: { insecure: true }
    controller:
      servers:
        - endpoint: '0.0.0.0:46358'
          tls: { insecure: true }
```

```yaml
# values 里的关键开关
slim:
  deploymentMode: "Deployment"     # 或 DaemonSet（每节点一个，hostPort 自动开）
  replicaCount: 1
  image: { repository: ghcr.io/agntcy/slim, tag: "" }   # 空 = 用 appVersion
  service:
    type: ClusterIP
    data:   [{ port: 46357, name: data-plane-0 }]
    control:[{ port: 46358 }]
  extraEnv: []
  extraVolumes: []
  extraVolumeMounts: []
spire:
  enabled: false
  useCSIDriver: true              # 推荐：CSI driver 注入 socket，避免 hostPath 竞态
autoscaling: { enabled: false }
serviceAccount: { create: true, automount: true, name: slim }
```

---

## 5.3 关键配置项（sidecar 化时会用到的）

| 配置 | 含义 | sidecar 场景下的取值建议 |
|---|---|---|
| `node_id` | 节点全局身份 | `${env:SLIM_NODE_ID}`（= Pod 名），天然唯一 |
| `domain_name` | 路由域（跨集群互联时用） | 同集群统一，如 `cluster-a.example` |
| `dataplane.servers` | 数据面监听地址 | `0.0.0.0:46357`（容器内监听，Pod 内可达） |
| `controller.clients` | 向 Controller 注册 | 指向 `slim-control-plane.<ns>.svc:46358` |
| `controller.servers` | 接收 Controller 下发 | `0.0.0.0:46358` |
| `peers.discovery.type` | peer 发现方式 | `kubernetes`（依赖 EndpointSlice + RBAC）/ `static`（显式列表） |
| `auth` | 注册鉴权 | `shared_secret` 或 `spire` |
| `default_gateway` | 无匹配路由时的兜底 | `auto`（默认）；多 Edge 连接时需显式配置 |
| `runtime.drain_timeout` | 优雅退出等待 | 默认 10s，与业务 `terminationGracePeriodSeconds` 对齐 |
| `enforce_pqc` | 后量子密码策略 | 默认 false；开启要求 `tls_version: tls1.3` |

---

## 5.4 ⚠️ Service selector 陷阱（sidecar 化必读）

Chart 的 Service selector：

```yaml
selector:
  app.kubernetes.io/name: slim
  app.kubernetes.io/instance: {{ .Release.Name }}
```

**把 slim 塞进 API Pod 后**：

| 事实 | 后果 |
|---|---|
| API Pod 的标签是业务自己的（如 `app=api`） | Service **选不中**这个 Pod |
| 即使给 API Pod 加上 `app.kubernetes.io/name=slim` | 该 Service 会把 **所有** API Pod 都变成 endpoint；没有 sidecar 的副本 → 连接被拒 |
| `SLIM_NODE_ID=metadata.name` | 每个副本都是独立 SLIM 节点，天然适合"每 Pod 一份" |

**三种正确做法**：

1. **（推荐）sidecar 形态不用 Service**：API 直连 `localhost:46357`。
   Chart 里的 Service 只在"独立 Deployment"形态才需要。
2. **要用 Service**，就单独建一个**只选 sidecar Pod** 的 Service：
   给业务 Pod 打一个专属标签（如 `slim.dataplane/enabled: "true"`），
   Service selector 用这个标签，避免误伤其他副本。
3. **混合形态**（既独立部署 SLIM，又在部分 Pod 里放 sidecar）：两个 Service 用不同 selector，别混。

> 另外注意：SLIM 的 peer 发现用 `endpointslices`（`Role/slim-peer-discovery` 只授 list/watch），
> **sidecar 形态下通常不需要 peer 发现**（每个节点独立，跨节点通信走 Controller），
> 可以把 `peers.discovery` 换成 `static` 或留空，从而**完全不需要 K8s API 权限**。

---

## 5.5 SPIRE / mTLS（生产建议）

- `spire.enabled=false`（默认）时，SLIM 走 `tls.insecure: true` → **仅适合内网/开发**。
- 生产建议用 `slim-spire` chart 提供 SPIRE，再开 `spire.enabled=true` + `useCSIDriver=true`，
  SLIM 通过 SPIFFE Workload API socket 拿 SVID，与 Controller 建立 mTLS。
- sidecar 形态下 SPIFFE ID 的分配要注意：**SPIRE agent 按 SA+namespace 注册工作负载**，
  同一 Pod 内的两个容器共享同一个 Pod 身份（SPIRE 的 k8s 注册是 Pod 级的），
  即 API 与 slim 共用同一个 SVID —— 这通常是可接受的，但要在威胁模型里写清楚。

---

## 5.6 版本与获取

```bash
# 拉 chart
helm pull oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 --untar

# 拉镜像
docker pull ghcr.io/agntcy/slim:3.4.6

# 本地直接跑（最小配置）
docker run --rm -v ./config.yaml:/config.yaml ghcr.io/agntcy/slim:3.4.6 /slim --config /config.yaml
```

| 组件 | 地址 |
|---|---|
| 主仓库 | `https://github.com/agntcy/slim` |
| Chart 仓库 | `https://github.com/agntcy/slim-staging` |
| 文档 | `https://slim.agntcy.org` |
| OCI | `oci://ghcr.io/agntcy/slim/helm/{slim,slim-control-plane,slim-channel-manager,slim-spire}` |
| SDK | `agntcy/slim-bindings` / `agntcy/slim-bindings-go` / `agntcy/slim-a2a-*` |

