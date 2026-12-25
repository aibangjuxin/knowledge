# 07 — 业务层面的灰度:流量切分、版本晋级与 API 迁移

> 上一篇 [06](06-decision-playbook.md) 是决策手册。
> 这一篇补上前面反复出现的一个问题:
> **"Argo CD 的 rollout 到底算不算业务层的?"**
> 以及 **"infra 资源(CRD / Operator)升级时,是不是就要做 API migration?"**
>
> 结论先说:
> 1. **Argo CD 自己没有"灰度"能力**,它只有"期望状态收敛";**晋级/切流语义来自 Argo Rollouts 或 Cloud Deploy**。
> 2. **k8s 原生滚动 ≠ 业务灰度**:原生 Deployment 滚动期间新旧 pod 同时在 Service 后面,流量其实是**按 pod 数均分**的,并没有"0% → 100%"的受控切流。
> 3. **CRD 版本升级确实要做 API migration**,而且它的灰度对象不是流量而是**客户端**:先让新旧 apiVersion 并存(served),把读旧版本的客户端迁完,再停旧版本——这套动作由 **conversion webhook** 兜底。

---

## 1. 两种 rolling,别混为一谈

| | 基础设施层 rolling | 业务层 rollout |
|---|---|---|
| 替换对象 | Pod / 副本 | **流量** |
| 粒度 | 副本逐个替换(maxSurge / maxUnavailable) | 按比例 / 按 header / 镜像流量 |
| 版本共存 | 短暂共存,旧副本逐个消失 | **长期共存,旧版本持续承接流量** |
| 回滚手段 | `kubectl rollout undo` | 流量切回旧版本 / 分析失败自动中止 |
| K8s 原生支持 | Deployment.rollingUpdate | **没有** |

Argo Rollouts 官方文档(Traffic Management)把这件事讲得很直白:

> "Core Kubernetes objects lack the fine-grained tools necessary for comprehensive traffic management.
> Kubernetes primarily offers native load balancing through the Service object, which provides an endpoint
> that routes traffic to pods based on the Service's selector. However, advanced features such as traffic
> mirroring or header-based routing are not possible with the default Service object.
> **The only way to control traffic distribution between different versions of an application is by adjusting their replica counts.**"

翻译成大白话:

- Service 是按 **selector 选 pod** 的,滚动期间新旧 pod 都被选中,负载均衡器**按 pod 数分流量**;
- 也就是说 **新版在滚动过程中其实已经在承接流量了**(副本比例 ≈ 流量比例),只是比例不可控、不可观测、不可按 header 区分;
- 想做到"只有 5% 的真实用户请求进新版本"这种**业务语义**的灰度,必须引入 Service Mesh / Ingress / L7 代理来切流。

> ✅ 结论:**Deployment 的 rollingUpdate 解决的是"实例替换不中断",不是"新版本小流量验证"。**
> 二者经常被混着叫 rollout,但风险模型完全不同。

---

## 2. 三种"晋级"分别管哪一段

| 机制 | 晋级对象 | 谁来放行 | 典型场景 |
|---|---|---|---|
| **Cloud Deploy promotion** | **环境 / 集群**(target) | 审批人 / 策略 | GKE 多环境晋级:dev → staging → prod(见 [03](03-gke-cloud-deploy.md)) |
| **Argo Rollouts** | **集群内流量比例** | 步骤 + 指标分析(可人工 promote) | 单个服务金丝雀、蓝绿、按 header 灰度(见 [04](04-own-services.md)) |
| **Argo CD sync** | **期望状态本身** | sync(wave / hook 编排) | 把 Git 里的期望状态落到集群 |

一个容易踩的认知:**Argo CD 里没有 "promote"**。

- Argo CD stable 文档的命令清单里只有 `argocd app sync / history / rollback / terminate / actions run / wait ...`,**没有 `argocd app promote`**;
- Argo CD 的世界观只有一个:"Git 里声明的样子 == 集群里的样子"。多版本并存时,它只是看到 Application 处于 Progressing / Suspended / Degraded;
- **"什么时候把流量从 20% 提到 40%"这个决定,属于 Rollouts(或 Cloud Deploy),不属于 Argo CD。**

所以正确的组合姿势是:

```
Git(期望状态:镜像 digest + Rollout 的 steps)
  │
  ├── Argo CD:把 Git 里的 Rollout 对象 apply 到集群  ── 期望状态层
  │
  └── Argo Rollouts controller:按 steps 切流 + 分析指标 + 失败自动中止  ── 放量层
        └── 暂停时,Argo CD 显示 Application = Suspended,人工/CI 用 resume action 继续
```

---

## 3. Argo Rollouts 的动作词汇表

### 3.1 Rollout 的 steps(灰度的剧本)

官方 Getting Started 的最小例子:

```yaml
spec:
  replicas: 5
  strategy:
    canary:
      steps:
      - setWeight: 20
      - pause: {}
      - setWeight: 40
      - pause: {duration: 10}
      - setWeight: 60
      - pause: {duration: 10}
      - setWeight: 80
      - pause: {duration: 10}
```

读法:

- `setWeight: 20` —— 把**流量权重**切给新版本 20%(不是切副本);
- `pause: {}` —— 无限期暂停,等人 promote;`pause: {duration: 10}` —— 暂停 10 秒自动继续;
- 没有 analysis 步骤时,脚本就是纯时间轴,**切多少全凭你写死**——所以生产上基本都要配分析。

配套的两个动作:

- `kubectl argo rollouts promote <rollout>` —— 放行到下一步(`--full` 可跳过所有剩余步骤与分析);
- `kubectl argo rollouts abort <rollout>` —— 中止,**集群回落到 stable 版本**(不是改 Git)。

一个容易忽略的行为:首次创建 Rollout 时**直接 100% 扩容,跳过所有 canary 步骤**——因为"没有发生升级"。官方原文:

> "Initial creations of any Rollout will immediately scale up the replicas to 100%
> (skipping any canary upgrade steps, analysis, etc...) since there was no upgrade that occurred."

### 3.2 流量切流的两种模式

| 模式 | 做法 | 结果 |
|---|---|---|
| **无 traffic manager**(纯 ReplicaSet 比例) | 不配 `trafficRouting` | 按 pod 数分流量;官方 FAQ:"the Argo Rollouts manages the replica counts of the canary/stable ReplicaSets ... Normal Kubernetes Service routing (via kube-proxy) is used" |
| **有 traffic manager**(配 stableService / canaryService) | 由 Mesh / Ingress / L7 代理切流 | **精确按权重切流**,还能做 header 路由、镜像流量 |

官方支持的 traffic provider(AWS ALB Ingress Controller、Ambassador Edge Stack、Apache APISIX、**Google Cloud**、Gateway API、Istio、Kong Ingress、Nginx Ingress Controller、SMI、Traefik Proxy)。

> ✅ 对我们(GCP)的含义:**Google Cloud** 在官方支持列表里,意味着接 GKE 时可以用 GCLB / Gateway API 做流量切分,不必硬上 Istio。

配合 traffic manager 时的一个关键行为:

> "the Stable ReplicaSet owned by the Rollout remains fully scaled up as the Rollout progresses through the Canary steps.
> The new ReplicaSet's replica count is equal to the latest SetWeight step percentage multiplied by the total replica count."

即:**旧版本保持满副本**(保证任何时刻都能扛 100%),**新版本副本数 = 最新权重 × 总副本**(保证它接得住分给它的流量)。

另外 `managedRoutes` 可以声明 header 路由等"托管路由"的优先级,但官方明确警告:

> "All routes listed in managed routes will be removed at the end of a rollout or on an abort. Do not put any manually created routes in the list."

### 3.3 分析(Analysis):让灰度有客观的放量依据

`AnalysisTemplate` / `AnalysisRun` 提供指标判据。官方文档列出的 provider 包括:
Prometheus、Datadog、New Relic、Wavefront、Job、Web、Kayenta、CloudWatch、Graphite、InfluxDB、Apache SkyWalking。

一个典型的 Prometheus 判据:

```yaml
metrics:
- name: success-rate
  interval: 5m
  successCondition: result[0] >= 0.95
  failureLimit: 3
  provider:
    prometheus:
      address: http://prometheus.example.com:9090
      query: |
        sum(rate(http_requests_total{code=~"5.."}[5m]))
```

关键字段:

| 字段 | 作用 |
|---|---|
| `successCondition` | 判定"这次测量算不算成功"的表达式(如 `result[0] >= 0.95`) |
| `failureLimit` | 连续失败多少次就中止并回滚 |
| `interval` / `count` | 采样间隔 / 采样次数 |
| `startingStep: N` | **到第 N 步才开始跑分析**(例如等权重到 40% 再验) |

失败即中止、流量自动回旧版本——这才是"业务层回滚"。

---

## 4. Argo CD 与 Rollouts 的官方分工(FAQ 原文)

Argo Rollouts FAQ 明确:

> "Argo CD understands the health of Argo Rollouts resources via Argo CD's Lua health check.
> These Health checks understand when the Argo Rollout objects are Progressing, Suspended, Degraded, or Healthy.
> Additionally, Argo CD has Lua based Resource Actions that can mutate an Argo Rollouts resource (i.e. unpause a Rollout)."

以及完整的协作链路:

> "if a Rollout created by Argo CD is paused, Argo CD detects that and marks the Application as suspended.
> Once the new version is verified to be good, the operator can use Argo CD's resume resource action
> to unpause the Rollout so it can continue to make progress."

手动触发也可以:

```bash
argocd app actions run <APP_NAME> resume
```

Rollout 在 Argo CD 里现成的两个 action:**resume**(解除 pause)、**restart**(设置 RestartAt 重启全部 Pod)。

### 4.1 回滚时谁写 Git?——两边都不写

FAQ 里对"Argo CD + Rollouts 会不会死循环"的回答值得抄下来:

1. 版本 N 在集群上跑着(Git 里是 N);
2. Git 里更新成 N+1;
3. Argo CD 看到 Git 变化,把新的 Rollout 对象 apply 到集群;
4. Argo Rollouts 接管,按策略应用 N+1;
5. N+1 部署失败;
6. **Argo Rollouts 把集群回滚到版本 N** —— "**No change in Git takes place from Argo Rollouts**";
7. 集群跑 N,健康;Rollout 在 Argo CD 与 Rollouts 两侧都标记为 **Degraded**;
8. "Argo CD syncs take no further action as the Rollout object in Git is exactly the same as in the cluster."

**要点**:

- **Rollouts 的回滚 ≠ Argo CD 的回滚**。前者是把**集群**切回旧版本(流量 / 副本),后者是把 **Git hash** 切回旧提交;
- 用了 Rollouts 之后,通常**不需要** `argocd app rollback`;
- 失败后正确动作是**向前修**(roll-forward),而不是让两个系统互相回写。

---

## 5. 业务层多版本共存,对应用本身提的要求

老版本和新版本会**同时在线**一段时间,下面这些必须成立,否则灰度一定出事:

| 维度 | 要求 |
|---|---|
| **API 兼容** | 新版服务端必须能处理旧版客户端的请求;旧版服务端也要能容忍新版新增字段(ignore unknown fields) |
| **数据兼容** | 数据库 schema 的新旧兼容:新版不能假设老数据不存在;老代码不能因为新字段崩溃 |
| **消息 / 事件兼容** | event consumer 要能处理新版新增字段;producer 加字段要选可演进的方式 |
| **跨服务兼容** | 上下游**必须同时兼容两个版本**,否则灰度等于全量切换 |
| **可观测** | 按**版本**而不是按 Pod 看指标(否则分析步骤拿到的还是混合值) |

### 5.1 数据库迁移用 expand / contract,不要和切流混在一起

```
release N   : expand  —— 加新列 / 加新表(旧代码完全不受影响)
release N+1 : 双写 + 回填 —— 写新结构,同时写旧结构(读还是旧的)
release N+2 : 切读写 —— 读新写新,旧结构继续保留
release N+3 : contract —— 确认无旧版本流量后删除旧结构
```

**关键**:删列 / 删表必须**滞后**于"旧版本流量归零"这个事实,而且要有确认机制。
这跟 [06](06-decision-playbook.md) 里的"同一个阶段只做一件事"是同一条原则。

---

## 6. 基础设施的版本升级:CRD 的 API 版本与转换

前面的 rollout 讨论的是**业务应用**。但自建服务的"基础设施"——**CRD(自定义资源)**——自己也有版本,
而 **Argo CD 升级、controller 版本升级、CRD schema 演进**,都会撞上同一类问题。

### 6.1 一个 CRD 版本的三个开关

```yaml
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: examples.example.com
spec:
  group: example.com
  versions:
    - name: v1alpha1
      served: true      # ← 这个版本还对外提供吗
      storage: true     # ← 集群里存的是这个版本吗(只能有一个 true)
      schema: ...
    - name: v1beta1
      served: true
      storage: false
      schema: ...
  conversion:
    strategy: Webhook
    webhook:
      conversionReviewVersions: ["v1"]
      clientConfig:
        service:
          namespace: example-system
          name: example-webhook
          path: /convert
```

| 字段 | 含义 | 踩坑点 |
|---|---|---|
| `served` | 该版本是否被 API server 接受 | 置 false 后,所有还在用旧版本的 client 会立刻报错 |
| `storage` | **写入 etcd 的版本**,全局只能有一个 true | 改这个值 = 触发一次数据迁移 |
| `status.storedVersions` | 实际**还存着**哪些版本的数据 | **它可能比 spec 里多**——旧数据没迁走时它就还在列表里 |

> ✅ 这就是 `status.storedVersions` 存在的理由:它是集群自己记的账,
> 告诉你"磁盘上还有哪些版本的数据",**光看 spec 是不够的**。

### 6.2 conversion:None 还是 Webhook

- **`strategy: None`** —— 官方定义:"assumes the same schema for all versions and only sets the apiVersion field"。
  即**只改 apiVersion 字段,不做任何字段转换**。适用于各版本 schema 真的没差别的情况。
- **`strategy: Webhook`** —— API server 把对象交给你的 webhook 转换。

**Webhook 转换的请求 / 响应**:

请求(`ConversionReview`,`v1` 或 `v1beta1`):

```json
{
  "apiVersion": "apiextensions.k8s.io/v1",
  "kind": "ConversionReview",
  "request": {
    "uid": "…",
    "desiredAPIVersion": "example.com/v1beta1",
    "objects": [ { "apiVersion": "example.com/v1alpha1", "kind": "Widget", "metadata": {...}, "spec": {...} } ]
  }
}
```

响应:

```json
{
  "apiVersion": "apiextensions.k8s.io/v1",
  "kind": "ConversionReview",
  "response": {
    "uid": "…",
    "convertedObjects": [ { "apiVersion": "example.com/v1beta1", "kind": "Widget", ... } ],
    "result": { "status": "Success" }
  }
}
```

要点:

- `uid` 必须**原样回传**,否则 API server 认为响应无效;
- `conversionReviewVersions` 在 `apiextensions.k8s.io/v1` 里是**必填**的;
- webhook 的 TLS 证书由 API server 直接信任(`caBundle` 或 `clientConfig.caBundle`);
- 官方明确警告:如果 webhook **不可用 / 版本不兼容**,对 CR 的读写会**直接失败**——
  "attempts to call to the webhook will fail"。也就是说**转换 webhook 是 CRD 可用性的单点依赖**。

> ⚠️ 设计提醒:转换 webhook 挂了 = 该 CR 类型的 API 全挂。
> 至少做到:HA 多副本、极短超时、watch 自身所在 namespace、失败时明确返回 `Failed` 而不是超时。

### 6.3 CRD 版本升级的官方七步

Kubernetes 官方给的标准流程(新版本 v2、旧版本 v1):

1. **引入 v2** —— 在 CRD 里加上 v2,`served: true`、`storage: false`。
   此时 v1 和 v2 都可用,转换交给 conversion 机制。
2. **确认转换可用** —— 通过 API 读写,确认 v1 → v2 的转换正确。
3. **迁移存储版本** —— 把 `storage: true` 从 v1 移到 v2。
   **这一步会触发把 etcd 里所有对象重写成 v2**(存储版本迁移)。
4. **确认没有对象还以 v1 存储** —— 查 `status.storedVersions`,确认只剩 v2。
5. **更新使用 CR 的 client** —— 让 controller / operator 支持 v2。
6. **切换 CRD 中的版本** —— 把 `served` 改成只保留 v2(或保留 v1 但 `served: false`)。
7. **删除旧版本** —— 从 CRD 清单里删掉 v1。

官方对第 4 步的说明:迁移完成后 `status.storedVersions` 应当只剩新版本;
如果它还留着旧版本,说明有对象没能转换。

### 6.4 删除旧版本的硬前提(官方原文)

> "An older API version cannot be dropped from a CustomResourceDefinition manifest
> until existing stored data has been migrated to the newer API version for all clusters
> that served the older version of the custom resource,
> and the old version is removed from the status.storedVersions."

翻译成可执行的一句话:

> **只要 `status.storedVersions` 里还有旧版本,就不能从 CRD 清单里删掉旧版本。**

多集群场景再加一条:**"for all clusters that served the older version"** —— 
如果这个 CRD 被多个集群共用(比如我们多个 GKE 集群),
**必须所有集群都迁完**,才能删。

### 6.5 升级失败怎么退回来

官方给的回退方式是**改回 `served` 开关**,而不是回滚整个 CRD:

> "switch back to using served:true on the old version"

也就是说:一旦发现新版本有问题,把旧版本的 `served` 改回 true(同时 `storage` 指向旧版本),
**立刻恢复旧 client 的可用性**,而不用先修完新版本。

> ✅ 落到实践上:**旧版本永远保留 `served: true` 一段"回退窗口"**,
> 等确认没有旧 client 之后再关掉、最后才删掉。

### 6.6 把 CRD 升级也当成一次灰度

| 阶段 | 动作 | 风险 |
|---|---|---|
| 1 | CRD 加新版本(`served: true` / `storage: false`) | 几乎无风险,旧 client 不受影响 |
| 2 | 上线 conversion webhook(`strategy: Webhook`) | **webhook 挂 = CR 读写全挂**——最危险的一步 |
| 3 | 切 `storage` 到新版本,触发数据重写 | 大对象量时耗时长,期间 API 延迟上升 |
| 4 | 更新 controller / operator 到新版本 | 新旧 controller 都要能处理存量对象 |
| 5 | 旧版本 `served: false` | 仍在用旧版本的 client 立刻报错 |
| 6 | 从清单里删掉旧版本 | 不可逆(除非重新加回) |

**Argo CD 场景的额外注意**:

- CRD 必须**先于**依赖它的 CR 被 apply,否则 CR apply 失败"no matches for kind"。
  用 **sync wave** 排序:CRD 放 wave 0,CR 放 wave 1。
- **prune(删除)时波次是逆序的**——高波次先删,低波次后删。
  所以 CRD 和 CR 的删除顺序也要想清楚。
- **`prune propagation` 决定删除时的级联行为**(foreground / background / orphan),
  删 CRD 时它会连带删掉所有该类型的 CR——这是最容易出事的一步。
- Argo CD **dry-run 遇到"不认识的 CR 类型"会失败**;
  但如果 CRD **就在同一次 sync 里**,Argo CD 会跳过这次 dry-run。
  所以 CRD 与 CR 放同一次 sync 是安全的,放两次反而更麻烦。

### 6.7 CRD 版本升级检查清单

升级前:

- [ ] 列出所有还在用旧 API 版本的 client(controller、operator、CI 脚本、用户的 kubectl)
- [ ] 确认 `status.storedVersions` 当前包含哪些版本
- [ ] 确认 conversion webhook 转换逻辑的**双向**测试(v1→v2、v2→v1)
- [ ] 确认 webhook 的 HA、超时、证书轮换方案
- [ ] 确认所有集群的升级顺序(多集群不能并行乱升)

升级中:

- [ ] 先加新版本(`served: true` / `storage: false`),**不改任何东西的行为**
- [ ] 装好 conversion webhook,再切 `strategy`
- [ ] 切 `storage` 后观察 etcd 写入量、API 延迟
- [ ] 确认 `status.storedVersions` 收敛到只剩新版本

升级后:

- [ ] 旧版本保留 `served: true` 一个回退窗口
- [ ] 确认没有旧 client 后再 `served: false`
- [ ] **最后**才从清单里删旧版本
- [ ] 删 CRD 时确认 prune propagation 不误伤数据

---

## 7. 什么时候不需要这些东西

| 场景 | 需要什么 |
|---|---|
| 单个 Deployment 换镜像 | 原生 rolling update 就够,不需要 Argo Rollouts |
| 内部服务、无流量切分需求 | Argo CD 的 sync + health 就够 |
| 需要"新旧版本按比例接流量" | Argo Rollouts(或 Flagger) |
| 需要"根据指标自动决定放不放量" | Argo Rollouts analysis / Flagger |
| CRD 只有一个版本,短期不会变 | 不需要 conversion webhook,`strategy: None` 即可 |
| CRD 多版本且 schema 真的不同 | 需要 conversion webhook |
| 状态型应用(数据库、队列) | **不要**用 rolling update,需要额外的一致性方案 |

> ⚠️ 一个常见的错误认知:"有了 GitOps / OLM 就自动有灰度"。
> 实际上 GitOps 解决的是**声明式同步**,灰度解决的是**流量分配与判据**,
> 两者是不同的问题,需要不同的组件。

---

## 8. 一句话总结

- **OLM** 管的是"**Operator 及其 CR 的生命周期**":装 Operator、管它的版本与依赖、升级它自己;
- **Argo CD** 管的是"**把 Git 里的期望状态同步到集群**",它是 GitOps 的实现;
- **Argo Rollouts** 管的是"**两个版本并存时,流量怎么切、什么时候切**",它是业务级灰度;
- **CRD 的版本与 conversion webhook** 管的是"**同一份资源用不同 API 版本读写时,数据怎么翻译**",
  它是 infra 灰度里最容易被忽略、也最容易出事的一环。

**我们的组合**:Argo CD(同步) + Argo Rollouts(业务灰度) + CRD 版本治理(infra 灰度),
三者用 sync wave 排出先后顺序,配合"一个阶段只做一件事"的纪律(见 [06](06-decision-playbook.md))。

---

## 9. 参考

- Kubernetes —— CRD 版本管理:<https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/>
- Kubernetes —— CRD 概念:<https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/>
- Argo CD —— Sync Phases / Sync Waves:<https://argo-cd.readthedocs.io/en/stable/user-guide/sync-waves/>
- Argo CD —— Diffing Custom Resources:<https://argo-cd.readthedocs.io/en/stable/user-guide/diffing/>
- Argo CD —— Sync Options:<https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/>
- Argo Rollouts —— Traffic Management:<https://argo-rollouts.readthedocs.io/en/stable/features/traffic-management/>
- Argo Rollouts —— Analysis:<https://argo-rollouts.readthedocs.io/en/stable/features/analysis/>
- Argo Rollouts —— Specification:<https://argo-rollouts.readthedocs.io/en/stable/features/specification/>
- Argo Rollouts —— FAQ:<https://argo-rollouts.readthedocs.io/en/stable/faq/>

---

← [上一篇:06 · 决策手册](06-decision-playbook.md) · [← 回到目录](../README.md)
