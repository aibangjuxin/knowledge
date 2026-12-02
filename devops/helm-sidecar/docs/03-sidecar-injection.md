# 03 · Sidecar 注入的 5 种方式

> 目标：给一个**已经存在的** GKE Deployment 追加一个容器（SLIM 数据面）。

---

## 3.0 先分清两个概念

| 概念 | 含义 | 影响 |
|---|---|---|
| **普通 sidecar** | 和 main 容器并列的 `containers[]` 成员 | 退出时 kubelet 按容器索引逆序 SIGTERM，顺序不保证 |
| **Native sidecar（K8s 1.28+）** | 写在 `initContainers[]` 里并加 `restartPolicy: Always` | **按声明顺序启动、按逆序关闭**，生命周期可控 |

> Native sidecar 特性：1.28 alpha（需开 feature gate）→ **1.29 beta（默认开启）** → **1.33 GA**。
> GKE 上建议集群 ≥ 1.29；使用前用 `kubectl version` 确认，并做一次 `kubectl delete pod` 的退出顺序验证。

---

## 3.1 方式一：kubectl patch（最快验证用）

> ⚠️ **关键陷阱**：`containers` 是**列表类型**，strategic merge patch 对 list 默认是**整体替换**，
> 所以只写 `{"containers":[...]}` 会把原有容器**全部删掉**。要么写全量，要么用 JSON Patch 的 `add`。

### 1a. JSON Patch（推荐，追加语义明确）

```bash
kubectl -n appteam patch deployment api-server --type=json \
  -p='[
    {"op":"add","path":"/spec/template/spec/containers/-","value":{
      "name":"slim",
      "image":"ghcr.io/agntcy/slim:3.4.6",
      "command":["/slim"],
      "args":["--config","/etc/slim/config.yaml"],
      "ports":[{"name":"data-plane-0","containerPort":46357}],
      "volumeMounts":[{"name":"slim-config","mountPath":"/etc/slim/config.yaml","subPath":"config.yaml","readOnly":true}],
      "env":[
        {"name":"SLIM_NODE_ID","valueFrom":{"fieldRef":{"fieldPath":"metadata.name"}}},
        {"name":"MY_POD_IP","valueFrom":{"fieldRef":{"fieldPath":"status.podIP"}}}
      ],
      "resources":{"requests":{"cpu":"50m","memory":"96Mi"},"limits":{"memory":"256Mi"}}
    }}
  ]'
```

### 1b. Strategic Merge Patch（要写全量 containers）

```bash
kubectl -n appteam patch deployment api-server --type=strategic --patch-file=sidecar-patch.yaml
```

```yaml
# sidecar-patch.yaml
spec:
  template:
    spec:
      containers:
        - name: api          # ← 必须把原有容器完整列出
          image: example-project/api:1.4.2
          ports:
            - containerPort: 8080
        - name: slim
          image: ghcr.io/agntcy/slim:3.4.6
          command: ["/slim"]
          args: ["--config", "/etc/slim/config.yaml"]
```

> **经验**：临时验证用 1a；进 GitOps 仓库用 Kustomize patch（见 3.3），不要用 kubectl patch 改线上。

---

## 3.2 方式二：在业务 Helm Chart 里加 `sidecars:` values（最"正规"）

改业务 chart 的 Deployment 模板，让它支持可选 sidecar 列表：

```yaml
# charts/api/templates/deployment.yaml（片段）
      containers:
        {{- range .Values.containers }}
        - name: {{ .name }}
          image: "{{ .image | default .Chart.AppVersion }}"
          {{- toYaml . | nindent 10 }}
        {{- end }}
        {{- range .Values.sidecars }}
        # sidecar 只做渲染期注入，运行期无 helm
        - name: {{ .name }}
          image: "{{ .image }}"
          {{- toYaml . | nindent 10 }}
        {{- end }}
```

```yaml
# values-api.yaml
sidecars:
  - name: slim
    image: ghcr.io/agntcy/slim:3.4.6
    command: ["/slim"]
    args: ["--config", "/etc/slim/config.yaml"]
    env:
      - name: SLIM_NODE_ID
        valueFrom:
          fieldRef:
            fieldPath: metadata.name
    ports:
      - name: data-plane-0
        containerPort: 46357
    volumeMounts:
      - name: slim-config
        mountPath: /etc/slim/config.yaml
        subPath: config.yaml
        readOnly: true
    resources:
      requests: { cpu: 50m, memory: 96Mi }
      limits: { memory: 256Mi }
```

**优点**：完全声明式、可 diff、可回滚；chart 模板支持 `if` 条件，可按环境开关。
**缺点**：要改业务 chart（业务团队的所有权问题）。

---

## 3.3 方式三：Kustomize patch（跨 chart 的通用解法）

Kustomize 的 strategic merge 对 `containers` 是**按 name 合并**的，比 kubectl 的 strategic patch 更安全：

```yaml
# kustomization.yaml
resources:
  - api-deployment.yaml          # 或 helmCharts 拉起来的渲染结果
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
                ports:
                  - name: data-plane-0
                    containerPort: 46357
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

Kustomize 还能直接**把 Helm chart 变成资源源**（`helmCharts`），从而"渲染 helm"和"注入 sidecar"在同一条流水线里：

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - api-deployment.yaml

helmCharts:
  - repo: ghcr.io/agntcy/slim/helm
    chart: slim
    releaseName: slim
    version: 2.9.2
    namespace: appteam
    valuesFile: slim-values.yaml

helmGlobals:
  chartHome: charts          # 缓存目录

patches:
  - target:
      kind: Deployment
      name: api-server
    patch: |-
      # ... 同上
```

> 注意：这样 `charts/slim` 的 **Deployment 也会被渲染出来**（即多了一套独立 SLIM）。
> 如果你要的是"纯 sidecar"，用 `--show-only` 精确取用，或渲染后用 `$patch delete` 去掉它。

---

## 3.4 方式四：Kyverno mutate 策略（集群级批量注入）

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: inject-slim-sidecar
spec:
  rules:
    - name: add-slim-sidecar
      match:
        any:
          - resources:
              kinds:
                - Deployment
              namespaces:
                - appteam
              selector:
                matchLabels:
                  slim-sidecar: "true"
      mutate:
        patchStrategicMerge:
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
                    ports:
                      - name: data-plane-0
                        containerPort: 46357
                    volumeMounts:
                      - name: slim-config
                        mountPath: /etc/slim/config.yaml
                        subPath: config.yaml
                        readOnly: true
                    resources:
                      requests: { cpu: 50m, memory: 96Mi }
                      limits: { memory: 256Mi }
                volumes:
                  - name: slim-config
                    configMap:
                      name: slim-config
```

要点：

- 策略是**静态 YAML**——Kyverno 不会在准入时执行 helm（这点和"helm 做 sidecar"的设想正好相反）。
- 配合 `mutate existing resources: true` 可以给**已存在**的 Deployment 补注入（会触发一次滚动更新）。
- **注意准入顺序**：若集群里同时有 Gatekeeper/Policy Controller 的校验策略，"必须带 sidecar"这类规则要在注入**之后**校验，否则会自锁。
- 校验型准入（OPA Gatekeeper）**不能做注入**，见 [../../../OPA-Gatekeeper/README.md](../../../OPA-Gatekeeper/README.md)。

---

## 3.5 方式五：通用 sidecar 注入器（Istio 那种）

Istio 的 `istio-proxy` 是通过 MutatingAdmissionWebhook 注入的，原理同样适用于自定义注入器：

```
Deployment ──► API Server (CREATE)
                 │
                 ├─► MutatingAdmissionWebhook (istio-injector / kyverno / 自研)
                 │      └─► 在 Pod spec 里插入 istio-proxy 容器 + 注解 + volume
                 ▼
               Pod (含 sidecar)
```

**自研注入器的最小骨架**（如果你确实要写）：

1. Webhook 只处理 `CREATE` 事件，匹配 `Deployment`（或 Pod）。
2. 从 Deployment 的 Pod template 生成"注入后的 Pod spec"（JSON Patch）。
3. 用 `admissionregistration.k8s.io/v1` 注册 `MutatingWebhookConfiguration`，
   `failurePolicy: Fail`，`sideEffects: None`，`namespaceSelector` 限定作用域。
4. **必须有 HA 副本 + PDB**，否则 webhook 挂了 = 集群无法创建 Pod。

> 自研注入器的成本远高于"Kyverno 一条策略"。除非有特殊需求（比如注入物依赖运行时状态），否则不划算。

---

## 3.6 方式对比

| 方式 | 改动范围 | 是否需集群组件 | 是否需改业务 chart | 适合场景 |
|---|---|---|---|---|
| kubectl patch | 一次性 | 否 | 否 | PoC 验证 |
| 业务 chart `sidecars` values | 业务仓库 | 否 | **是** | 你拥有业务 chart |
| Kustomize patch | 部署仓库 | 否 | 否 | 多 chart 统一注入、GitOps |
| Kyverno mutate | 集群 | **是** | 否 | 批量注入、平台治理 |
| 自研 webhook | 集群 | **是** | 否 | 特殊需求 |

---

## 3.7 注入之后必须检查的 5 件事

1. **Service selector 是否还匹配**：SLIM chart 的 Service 选的是 `app.kubernetes.io/name=slim`，
   API Pod 没有这些标签 → Service 无 endpoint。解决见 [05](05-slim-chart-anatomy.md) §5.4。
2. **探针语义**：sidecar 有 `readinessProbe` 不会让 Pod 变 Ready（就绪由所有容器共同决定，但**main 容器的 readiness 才是关键**）；
   不要指望 sidecar 的探针来 gate 业务流量。
3. **启动顺序**：业务进程启动时 SLIM 可能还没监听 → 业务侧要**重试连接**（SLIM SDK 一般支持）。
   或用 init container 等待。
4. **优雅退出**：`preStop` hook + native sidecar 顺序；SLIM 的 `drain_timeout` 默认 10s。
5. **资源与配额**：sidecar 的 requests 会抬高 Pod 的 effective request，注意 node 装箱与 namespace quota。

