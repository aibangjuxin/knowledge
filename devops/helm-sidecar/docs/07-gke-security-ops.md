# 07 · GKE 专项：安全与运维

## 7.1 身份：Workload Identity

sidecar 形态下 SLIM **不需要访问 GCP API**（纯消息路由），
所以**不需要**给业务 Pod 挂 Workload Identity。

但如果业务 API 自己要用 GCP（BigQuery / Pub-Sub / GCS），那它用的是**同一个 Pod SA**，
Workload Identity 是**Pod 级**的（绑定在 KSA ↔ GSA 上），与容器无关：

```bash
# KSA 与 GSA 绑定（GKE Workload Identity）
kubectl annotate serviceaccount example-ksa \
  iam.gke.io/gcp-service-account=example-gsa@example-project.iam.gserviceaccount.com \
  --namespace appteam

# Pod 侧用 KSA
spec:
  template:
    spec:
      serviceAccountName: example-ksa
```

> 注意：**sidecar 容器共享 Pod 的 SA token**。如果 sidecar 需要"零权限"，
> 唯一可靠的做法是**不要在 Pod 里放需要 K8s API 的东西**（本方案正是如此：
> SLIM sidecar 不用 peer discovery ⇒ 不需要 API 权限）。
> 需要进一步收紧时可用 `automountServiceAccountToken: false`（但会影响同 Pod 的其他容器）。

参考：[GKE Workload Identity](https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity)

---

## 7.2 GKE Autopilot 的限制

| 项 | Standard | Autopilot |
|---|---|---|
| sidecar 容器 | ✅ | ✅ |
| `hostPath` 挂载 | ✅ | ❌（受限） |
| 节点调优/特权容器 | ✅ | 受限 |
| `DaemonSet + hostPort` | ✅ | 受限（部分 hostPort 需申请） |

对 SLIM 的影响：

- `spire.useCSIDriver=true`（CSI 注入 socket）→ **Autopilot 友好**；
  `useCSIDriver=false`（hostPath 挂 `/run/spire/agent-sockets`）→ **Autopilot 不可用**。
- `slim.deploymentMode=DaemonSet`（每节点一个 SLIM + hostPort）在 Autopilot 上要单独评估。

---

## 7.3 Pod Security Standards（PSS）

如果命名空间打了 `pod-security.kubernetes.io/enforce=baseline`（或 restricted）：

| 要求 | sidecar 需要注意 |
|---|---|
| `runAsNonRoot: true` | SLIM 镜像以非 root 运行；`securityContext.runAsUser` 不要乱设 |
| `allowPrivilegeEscalation: false` | 加 `capabilities.drop: [ALL]` |
| `readOnlyRootFilesystem: true` | SLIM 是否需要写盘（临时文件、日志）要实测；若需要，加 `emptyDir` 挂载 |
| `seccompProfile: RuntimeDefault` | 加上即可 |
| `automountServiceAccountToken` | 本方案建议 `false` |

```yaml
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
        seccompProfile:
          type: RuntimeDefault
```

> `readOnlyRootFilesystem: true` 是否可行，取决于 SLIM 是否写临时文件——先在预发集群验证。

---

## 7.4 NetworkPolicy

sidecar 形态下，SLIM 只需要**出站**到 Controller：

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: slim-egress-to-controller
  namespace: appteam
spec:
  podSelector:
    matchLabels:
      app: api-server
  policyTypes:
    - Egress
  egress:
    - to:
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: slim-control-plane
      ports:
        - protocol: TCP
          port: 46358
    # DNS
    - to:
        - namespaceSelector: {}
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

> 本 Pod 内部 `localhost` 通信不受 NetworkPolicy 约束（NetworkPolicy 只管 Pod 间 / 出口）。

---

## 7.5 启动顺序与就绪

| 问题 | 现象 | 处理 |
|---|---|---|
| SLIM 比业务进程慢 | 业务首次连接失败 | 业务 SDK 重试；或 native sidecar（先启动 slim） |
| slim 崩了 | 业务消息发送失败 | 普通 sidecar：整个 Pod 重启；native sidecar：仅 slim 重启，业务存活 |
| slim 启动慢导致 Pod NotReady | Pod 一直 NotReady | readinessProbe `initialDelaySeconds` 调大；或用 startupProbe |

**强烈建议**：给 sidecar 配 `startupProbe`（给足启动窗口）+ `readinessProbe`（快速探测），
避免"慢启动被反复重启"。

---

## 7.6 优雅退出

```yaml
      terminationGracePeriodSeconds: 45
      containers:
        - name: slim
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 5"]
```

- `preStop sleep 5`：让 Controller 先感知到节点下线（SLIM 的 `drain_timeout` 默认 10s）。
- `terminationGracePeriodSeconds` 要 > `drain_timeout` + 业务退出时间。
- **普通 sidecar 的退出顺序不保证**（kubelet 按容器索引逆序 SIGTERM）；
  要严格顺序就用 **native sidecar**（`initContainers` + `restartPolicy: Always`）。

---

## 7.7 资源与配额

| 项 | 建议 |
|---|---|
| sidecar requests | `cpu: 50m, memory: 96Mi` 起步，压测后调整 |
| sidecar limits | **只设 memory limit**，不设 CPU limit（避免被 throttle） |
| Pod 级 request 抬升 | sidecar 的 request 会叠加到 Pod 总量，注意 node 装箱与 namespace ResourceQuota |
| HPA | 基于业务容器的 CPU 指标更合理；sidecar 的 CPU 也会计入 Pod 总量 |

```bash
# 看看 Pod 实际的 request
kubectl -n appteam describe deployment api-server | grep -A5 "Requests"
kubectl get nodes -o json | jq '.items[].status.allocatable'
```

---

## 7.8 可观测性

| 维度 | 做法 |
|---|---|
| 日志 | sidecar 独立容器日志：`kubectl logs -c slim`；采集器要按容器维度抓 |
| 指标 | SLIM 支持 OpenTelemetry（`tracing.opentelemetry.enabled`），导出到 Cloud Trace / OTel Collector |
| SLIM 自身状态 | `slimctl controller node list` / `route list` / `link list` |
| 业务侧 | 记录 publish/subscribe 成功率与延迟，sidecar 抖动时能第一时间发现 |

> GKE 上建议开 Cloud Monitoring  dashboards + 告警：
> "sidecar 容器重启次数"、"`slimctl controller node list` 中节点数与 Pod 副本数不一致"。

---

## 7.9 GKE 相关命令速查

```bash
# 集群版本（确认 ≥ 1.29 以使用 native sidecar）
gcloud container clusters describe example-cluster --region asia-east1 --format='value(currentMasterVersion)'

# 命名空间里的所有 sidecar 情况
kubectl -n appteam get deploy -o json | \
  jq '.items[] | {name:.metadata.name, containers:[.spec.template.spec.containers[].name],
     initContainers:[.spec.template.spec.initContainers[]?.name]}'

# 查某个 Pod 的 sidecar 状态
kubectl -n appteam get pod <pod> -o json | jq '.status.containerStatuses'
```

