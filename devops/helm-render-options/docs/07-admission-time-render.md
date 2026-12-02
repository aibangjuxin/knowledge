# 07 —— 路径 E：准入期渲染（Admission Webhook）

> **定位**：在 Kubernetes 准入链路上**同步渲染** Helm 模板，把渲染结果注入到即将创建的对象里，
> 或用渲染结果做准入判定。
> **这是本组技术含量最高、爆炸半径最大的路径**，只适合很窄的场景。

---

## 1. 工作原理

```
kubectl apply -f deployment.yaml
        │
        ▼
  API Server → MutatingAdmissionWebhook（你的 webhook）
        │          1. 拿到 incoming object
        │          2. 用 Helm SDK 渲染 chart（values 从哪来？）
        │          3. 从渲染结果里抽取需要的片段
        │          4. 生成 JSON Patch 返回 → API Server 应用
        ▼
  API Server → ValidatingAdmissionWebhook（可选）
        │          用渲染结果做策略校验（如"必须包含某个 sidecar"）
        ▼
     持久化
```

---

## 2. 能做什么 / 不能做什么

| 能力 | 说明 |
|:---|:---|
| ✅ **注入容器定义** | 渲染 chart → 抽取 `Deployment` 的 container spec → 变成 JSON Patch 注入 |
| ✅ **注入 ConfigMap / 字段** | 渲染出的值作为 `spec.template.spec.volumes[].configMap` 等 |
| ✅ **策略校验** | 渲染结果不满足要求 → 拒绝创建（validating） |
| ❌ **创建额外对象** | webhook **不能**在准入阶段创建资源（那属于控制器的工作） |
| ❌ **替换整个对象** | 只能做 patch，不能"渲染出一份完整 Deployment 替换掉用户提交的那份"——虽然技术上可以 patch 整个 body，但语义上很脏 |
| ❌ **做 Helm release 语义** | 没有 release、没有 history、没有 rollback |

> **这正好是 sidecar 注入的另一种实现**：
> 之前在 [helm-sidecar/docs/03-sidecar-injection.md](../helm-sidecar/docs/03-sidecar-injection.md)
> 里讨论的"Kyverno mutate 策略注入"，本质上就是准入期渲染的一个特化版本——
> 只不过 Kyverno 不用 Helm，直接用 CEL/JSON 表达注入规则。

---

## 3. 用 Kyverno 实现（不需要写 Go）

Kyverno 的 mutate 策略可以直接表达"给匹配的 Deployment 注入一个容器"：

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: inject-slim-sidecar
spec:
  rules:
    - name: inject-slim-container
      match:
        any:
          - resources:
              kinds: [Deployment]
              namespaces: [appteam]
              name: api-server
      mutate:
        patchStrategicMerge:
          spec:
            template:
              spec:
                containers:
                  - name: slim
                    image: ghcr.io/agntcy/slim:3.4.6
                    ports:
                      - containerPort: 46357
                    volumeMounts:
                      - name: slim-config
                        mountPath: /config
                        readOnly: true
                volumes:
                  - name: slim-config
                    configMap:
                      name: slim-config
```

**这不是 Helm 渲染**，但它达到了"让 SLIM 以 sidecar 形式出现在 API Pod 里"的**同样目的**，
且没有 Helm 依赖、没有版本漂移问题。**如果你的真实目标只是"注入 sidecar"，
那么走 Helm 渲染来注入是绕远路——直接用 Kyverno 更合适。**

---

## 4. 自建 webhook（真的用 Helm 渲染）

如果确实需要在准入期用 Helm 渲染（例如：把 chart 渲染出的完整字段作为注入源）：

```go
// 核心逻辑（骨架）
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	var req AdmissionReview
	json.NewDecoder(r.Body).Decode(&req)

	// 1. 取出待准入对象
	obj := req.Request.Object.Raw   // []byte, JSON
	name := req.Request.Name
	namespace := req.Request.Namespace

	// 2. Helm SDK 渲染（用 chart + values）
	//    values 从哪来？——这是本路径最难的部分，见 §5
	rel, err := h.render(obj, name, namespace)
	if err != nil {
		// 3. 渲染失败：拒绝还是放行？——爆炸半径决策点
		writeResponse(w, allowed(false, "render failed: "+err.Error()))
		return
	}

	// 4. 从渲染结果抽取要注入的片段，生成 JSON Patch
	patch := extractPatch(rel.Manifest, obj)
	writeResponse(w, allowed(true, "", patch))
}
```

**Kyverno / OPA Gatekeeper 与自建 webhook 的取舍**：

| | Kyverno / Gatekeeper | 自建 webhook（Helm SDK） |
|:---|:---|:---|
| 开发量 | 低（YAML 策略） | 高（Go 服务 + 证书管理 + HA 部署） |
| 表达力 | 够用（JSON patch / CEL） | 任意（可用完整 Helm 模板） |
| 稳定性责任 | 组件方负责 | 你负责（挂了会阻塞整个集群的对象创建！） |
| 证书轮转 | 自动 | 自己处理（cert-manager 或 vendored cert） |
| 失败模式 | 策略写错 → 误拒 | 渲染超时/异常 → 阻塞所有创建 |

> **Gatekeeper 只能做校验（validate），不能做注入（mutate）**——
> 这一点在 [helm-sidecar/README.md](../helm-sidecar/README.md) 里已记过，准入期渲染选型时同样适用。

---

## 5. 三个真正的难题

| 难题 | 说明 | 现实答案 |
|:---|:---|:---|
| **values 从哪来？** | 准入时只有 incoming object，没有"环境级 values" | 从 ConfigMap 读（webhook 读 `configmaps` 需要 RBAC）；或写死在策略里；或从对象 label 指向一个 values 名 |
| **渲染失败怎么办？** | 失败 → 拒绝创建 → 用户体验极差；放行 → 失去意义 | **fail-open 还是 fail-closed 必须显式决策**：fail-open = 渲染失败就放行（安全但静默失效）；fail-close = 拒绝（可靠但影响面大）。**默认应 fail-open + 告警**，除非该注入是安全强制项 |
| **性能** | 渲染是 CPU 密集（模板 + 可能的 lookup），在准入关键路径上同步执行 | 必须缓存：同一 (chart版本, values, 对象类型) 的渲染结果缓存起来；或预渲染成 ConfigMap，准入时只做拼装 |

**性能量级参考**：一次 `helm template` 大约 **50~300ms**（取决于 chart 复杂度）。
API Server 的准入 webhook 默认超时是 **10s / 30s**（受 `--admission-control-config` 影响）。
所以"每次准入都跑一次 Helm"在技术上跑得通，但**会把渲染延迟叠加到每一次 API 调用上**——
对一个有几十个 Deployment、频繁滚动更新的集群，这是能感知的。

---

## 6. 优缺点

| 优点 | 缺点 |
|:---|:---|
| 不需要 CI、不需要 GitOps 控制器，**零外部依赖** | 渲染在 API Server 关键路径上，延迟与稳定性风险高 |
| 对象一创建就是"配好的"状态，无中间态 | values 的来源问题很难优雅解决 |
| 可以基于渲染结果做强制策略 | 失败模式需要精细设计（fail-open/close） |
| 适合"注入"这种声明式增强 | **不能创建额外对象**——而 SLIM 需要的 Service / ConfigMap / SA 仍需别的组件创建 |
| —— | 自建 webhook 的运维负担（证书、HA、升级）实际很重 |

---

## 7. 什么情况下选它

- ✅ **只需要给已有 Deployment 注入 sidecar**，且不想引入 CI / GitOps。
  → 但更推荐直接用 **Kyverno**（§3），不必上 Helm。
- ✅ 需要"渲染结果作为准入强制的依据"（例如：chart 里声明了必须存在的 securityContext）。
- ❌ 需要创建多个资源（Deployment + Service + ConfigMap + RBAC）→ 准入 webhook 做不到，用 [D](06-gitops-render-controllers.md)。
- ❌ 高频对象创建的核心链路（怕 webhook 抖动影响全集群）→ 别用。

---

## 8. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| 所有 apply 都卡住 | webhook 挂了 / 超时 | `failurePolicy: Ignore` 先止血；检查 webhook 服务健康 |
| 注入的字段被覆盖 | 与其他 mutate webhook 顺序冲突 | 调整 webhook 顺序；或只在字段不存在时注入 |
| `lookup` 在准入期拿不到值 | 目标资源尚未创建（自引用依赖） | 准入期渲染**不适合**依赖尚未存在对象的 lookup；改为读 ConfigMap |
| 证书过期后全集群拒绝写入 | cert 到期 | cert-manager 自动轮转；配 `clientConfig.caBundle` 更新机制 |
| 渲染结果每次不一样 | 渲染里带了时间戳/随机值 | 渲染前做归一化；或改用预渲染 + 缓存 |
