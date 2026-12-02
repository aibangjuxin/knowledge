# HPA 多指标（CPU + 内存）配置探索：语义澄清与 Java 应用选型

> 关联文档：`cpu-and-memory.md`（单指标阈值推导）、`memory-hpa.md`（内存指标细节）、
> `hpa-core.md`（公式与 tolerance）、`min-max-replicas.md`（副本数边界）。
>
> 本文回答三个具体问题：
> 1. CPU 和内存两个指标同时配置，HPA 到底是「任一满足就扩」还是「两个都要看」？
> 2. 这种双指标配置对 Java 应用是否合理？
> 3. 扩容与缩容阈值天然不对称，且内存扩出去就缩不回来——有没有可调的旋钮？

---

## 0. 结论速览

| 问题 | 结论 |
|:---|:---|
| 多指标语义 | **不是**「任一条件满足 → 扩容」。每个指标**各自独立**算出一个 desiredReplicas，最终**取最大值**。最紧张的指标说了算。 |
| 双指标是否合理 | 语义上完全合法（`autoscaling/v2` 自 1.23 起 GA），但**内存指标会让缩容几乎永久失效**——因为取最大值语义下，内存的「粘性高水位」会一票否决 CPU 的缩容建议。 |
| Java 应用建议 | **HPA 只用 CPU 做扩缩容信号**，内存改用「告警 + JVM 参数 + VPA(Off 模式)」兜底；不要把 resource memory 直接放进 HPA 的多指标里。 |
| 扩容/缩容阈值不对称 | 不是「两套算法」，是**同一套公式 + ±tolerance 的滞回带**导致的。扩容阈值恒为 `target × (1 + tol_up)`，与副本数无关；缩容阈值为 `target × min((N-1)/N, 1 - tol_down)`，随 N 增大收敛到 `target × (1 - tol_down)`。 |
| 能不能给 CPU 和内存分别设不同阈值 | **不能。** `MetricSpec` 里没有 `behavior` 字段（见 `k8s.io/api/autoscaling/v2`），`tolerance` / `policies` / `stabilizationWindowSeconds` 都是 **HPA 级、按扩/缩方向**配置，对所有指标一视同仁。per-metric tolerance 仍是 KEP-4951 的未来工作。 |
| 唯一能调「缩容手感」的旋钮 | `spec.behavior.scaleDown.tolerance`（K8s 1.33 alpha / 1.35 beta / **1.37 GA**）+ `spec.behavior.scaleDown.stabilizationWindowSeconds`（默认 300s）+ `scaleDown.selectPolicy: Disabled`（彻底禁缩容）。 |

---

## 1. 语义澄清：多指标 HPA 到底怎么决策

### 1.1 官方原文

Kubernetes 官方文档（Horizontal Pod Autoscaling → *Scaling on multiple metrics*）：

> Provided that you use the `autoscaling/v2` API version, you can specify multiple metrics
> for a HorizontalPodAutoscaler to scale on. Then, the HorizontalPodAutoscaler controller
> evaluates each metric, and proposes a new scale based on that metric. The HorizontalPodAutoscaler
> takes the **maximum scale recommended for each metric** and sets the workload to that size
> (provided that this isn't larger than the overall maximum that you configured).

`k8s.io/api/autoscaling/v2` 的 `HorizontalPodAutoscalerSpec.Metrics` 字段注释同样写明：

> metrics contains the specifications for which to use to calculate the desired replica count
> (**the maximum replica count across all metrics will be used**).

### 1.2 翻译成实际行为

```
                    ┌─ CPU 指标 ──► ratio_cpu  ──► desired_cpu   ──┐
currentReplicas ────┤                                             ├──► MAX ──► desiredReplicas
                    └─ 内存指标 ──► ratio_mem ──► desired_mem   ──┘
```

**不是**「CPU 超了扩 1 个，内存也超了再扩 1 个」，也**不是**「两个条件都满足才扩」，
而是「**每个指标各自投一票算副本数，取票数最大的那张**」。

### 1.3 一个具体对照

设 `minReplicas=2, maxReplicas=8`，CPU target 750%（即每 Pod 目标 750m，request 100m），内存 target 85%：

| 场景 | CPU 利用率 | 内存利用率 | desired_cpu | desired_mem | 实际结果 |
|:---|:---|:---|:---|:---|:---|
| 空闲 | 100%（100m） | 59%（≈600Mi/1Gi） | ceil(2×100/750)=1 | ceil(2×59/85)=2 | **2**（minReplicas 兜底） |
| CPU 打满 | 800% | 60% | ceil(2×800/750)=3 | ceil(2×60/85)=2 | **3** ← CPU 主导 |
| 内存吃紧 | 200% | 92% | ceil(2×200/750)=1 | ceil(2×92/85)=3 | **3** ← 内存主导 |
| 双高 | 800% | 92% | 3 | 3 | **3**（不是 3+3=6） |
| 流量回落 | 150% | 92%（JVM 不还内存） | 1 | 3 | **3** ← 内存一票否决，**缩不回去** |

第 5 行就是核心问题：**内存的「高水位粘性」通过 MAX 语义直接冻结了 CPU 给出的缩容建议**。
这正是你观察到的「一旦扩出去就缩不回来」的机制层面解释。

### 1.4 缩容方向同样取 MAX

MAX 语义对扩、缩两个方向**同时生效**。官方文档还补了一条降级保护：

> If any of these metrics cannot be converted into a desired replica count (e.g. due to an error
> fetching the metrics from the metrics APIs) and a scale down is suggested by the metrics which
> can be fetched, **scaling is skipped**. This means that the HPA is still capable of scaling up
> if one or more metrics give a `desiredReplicas` greater than the current value.

即：**任一指标取不到（metrics-server 抖动、Pod 刚起未 Ready），缩容动作会被整体跳过**，但扩容仍然放行。
双指标让「取不到指标」的概率翻倍，缩容更迟钝。

### 1.5 缩容还有第二道闸：stabilization window

即使指标算出来要缩，HPA 还要过 `behavior.scaleDown.stabilizationWindowSeconds`（**默认 300s**）：

> When the metrics indicate that the target should be scaled down the algorithm looks into previously
> computed desired states, and uses the **highest value** from the specified interval.

注意是**取窗口内历史推荐值的最高者**（近似 rolling max），不是最低者——这是很多人误解的地方，
也是「缩容感觉特别慢」的第二层原因。第一层是 MAX 语义，第三层才是指标本身的粘性。

---

## 2. 你的 CPU「7.5 倍」表述核对

### 2.1 机制上你是对的，但换算方式很重要

HPA 的 resource 指标利用率，**分母永远是 request**：

```
utilization% = 实际用量 / request × 100
```

所以「每 Pod 目标 750m」在 request=100m 时，必须写成：

```yaml
- type: Resource
  resource:
    name: cpu
    target:
      type: Utilization
      averageUtilization: 750   # 750% × 100m = 750m
```

`kubectl describe hpa` 会显示成 `resource cpu on pods (as a percentage of request) 15%(15m)/750%`，
仓库里 `cpu-and-memory.md` 的 825% / 500% 那几组数正是这个口径（详见该文档）。

> ⚠️ 这套写法**数值上是对的，但工程上很别扭**：request=100m / limit=1G 意味着
> ① QoS 是 Burstable，② 节点上调度密度极高，③ `describe` 里全是三位数百分比。
> **更推荐等价的写法**：`requests.cpu == limits.cpu == 1G`，`averageUtilization: 73`
> （0.73 × 1024m ≈ 750m）。同一个绝对目标，数字干净、Guaranteed QoS、无 CPU throttling 风险。

### 2.2 扩容阈值与副本数无关，缩容阈值与副本数有关

推导（`N` = 当前副本数，`T` = target 利用率百分比，`tol` = tolerance）：

**扩容 N → N+1**：需要 `ceil(N × ratio) ≥ N+1`，即 `ratio > 1`；再叠加 tolerance 带
`|1 - ratio| > tol`，最终条件是 **`ratio > 1 + tol`**。

$$
\text{扩容阈值} = T \times (1 + tol_{up}) \quad (\text{与 } N \text{ 无关})
$$

**缩容 N → N-1**：需要 `ceil(N × ratio) ≤ N-1`，即 `ratio ≤ \frac{N-1}{N}`；再叠加 tolerance
`|1 - ratio| > tol_down`，最终条件是：

$$
\text{缩容阈值} = T \times \min\!\left(\frac{N-1}{N},\ 1 - tol_{down}\right)
$$

以 `T = 750%`（每 Pod 750m）、默认 `tol = 0.1` 为例：

| 当前副本数 N | 扩容触发（m） | 缩容触发（m） | 缩容阈值来源 |
|:---|:---|:---|:---|
| 2 | 825 | 375 | ceil 限制 (N-1)/N |
| 3 | 825 | 500 | ceil 限制 |
| 4 | 825 | 562 | ceil 限制 |
| 5 | 825 | 600 | ceil 限制 |
| 6 | 825 | 625 | ceil 限制 |
| 8 | 825 | 656 | ceil 限制 |
| ≥ 10 | 825 | **675** | **tolerance 限制（收敛点）** |

这解释了你说的「扩容和缩容的值差值很大」：

- **扩容永远是 825m**（= 750 × 1.1），不随副本数变化；
- **缩容门槛随副本数升高而升高**，从 375m 一路爬到 675m 才封顶。

于是出现一个典型的「**扩容易、缩容难**」的阶梯：**扩上去容易（825m 就触发），
缩回来很难（要跌到 675m 以下，还外加 300s 稳定窗口）**。副本数越多，这段死区越大。
你的直觉（「2→3、3→4…要缩的时候差值很大」）是对的，只是原因不是「两套算法」，
而是 **ceil 取整 + ±10% 滞回带**这两件事叠在同一个公式上。

### 2.3 「7.5 倍」还有个隐含前提

`request = 100m` 意味着 Pod 稳态只要 100m 就会「占满 request」，任何抖动都会让
`utilization` 飙到几百个百分点。**request 设得过小会让 HPA 的算术进入一个很怪的数值域**，
一旦有人误把 `averageUtilization` 写成 `75`（想表达 75%），行为会与预期天差地别。
建议：**request 直接设成你希望单 Pod 稳态承载的绝对量**，让 target 保持在一个正常的百分比区间。

---

## 3. 为什么 Java 应用的内存一旦扩出去就缩不回来

这是**四个因素叠加**的结果，缺一不可：

### 3.1 JVM 堆不会及时归还给容器

- G1/ZGC 的堆在 Full GC 后**保留 committed size**，RSS 不回落；
- metaspace、thread stack、direct buffer、GC 自身开销都是**常驻**的；
- metrics-server 上报的内存是 **working set**（RSS − inactive_file），仍然包含上述全部。

结果：流量回落后，内存曲线是一条**缓慢下降的平台期**，而不是回到原点。
你的环境「一般好像运行在 59%」——这 59% 里有多少是**基线常驻**、多少是**负载增量**，
决定了内存指标还剩多少可用信号空间。

### 3.2 MAX 语义把它变成一票否决

CPU 说「缩到 2」，内存说「留在 5」→ MAX = 5。**内存指标从「辅助信号」升级为「缩容否决权」**。
这不是 bug，是 `max` 语义的必然结果。

### 3.3 缩容侧还有 300s 稳定窗口 + 取窗口内最高推荐值

即便内存也降下来了，还要等窗口内所有推荐值都同意才缩。

### 3.4 未 Ready / 指标缺失的 Pod 会拖慢缩容

- 缩容时正在终止的 Pod、刚扩容进来的还在启动的 Pod，指标行为特殊；
- 官方算法对「指标缺失的 Pod」在缩容方向**假设它占用了 100% target**（保守），
  在扩容方向**假设 0%**——这会让缩容变得更保守。

### 3.5 结论

> 对 Java 应用而言，把 `resource memory` 放进 HPA 的 `metrics[]`，
> 等价于给这个 HPA 装了一个**只进不出的棘轮**：扩容由它兜底（好事），
> 缩容由它一票否决（坏事）。**净效果通常是「只扩不缩」。**

---

## 4. 能不能给 CPU 和内存分别设阈值？——不能（当前 API 不支持）

`k8s.io/api/autoscaling/v2` 的 `MetricSpec` 结构（master 分支，v1.38-dev）字段只有：

```go
type MetricSpec struct {
    Type              MetricSourceType      // Resource / ContainerResource / Pods / Object / External
    Object            *ObjectMetricSource
    Pods              *PodsMetricSource
    Resource          *ResourceMetricSource
    ContainerResource *ContainerResourceMetricSource
    External          *ExternalMetricSource
    // ← 没有 Behavior 字段
}
```

而 `behavior`（含 `tolerance` / `policies` / `stabilizationWindowSeconds`）挂在
**`HorizontalPodAutoscalerSpec`** 层级，是 **HPA 级、按扩/缩方向** 的，对所有指标统一生效。

**所以：**

- ❌ 不能「CPU 扩到 825% 触发，内存扩到 99% 触发」——这个能力本可以用两个不同的 target
  实现（每个 metric 有自己的 `averageUtilization`），但**响应策略**无法分指标设置；
- ❌ 不能「只对内存禁用缩容」——`scaleDown.selectPolicy: Disabled` 是**整个 HPA 方向级**的；
- ✅ 能做的是：**给每个指标设置不同的 target**（target 是分指标的），
  再用**方向级**的 tolerance / policy / 窗口统一调节手感。

> per-metric behavior / per-metric tolerance 仍是 **KEP-4951 的未来里程碑**，尚未进入 API。
> 需要留意：一旦 GA，「给内存单独设一套 behavior」会成为可能，届时本节结论需要更新。

### 4.1 真正能拧的旋钮：`behavior.scaleUp.tolerance` / `scaleDown.tolerance`

| 版本 | 状态 |
|:---|:---|
| K8s 1.33 | alpha，feature gate `HPAConfigurableTolerance`（默认关闭） |
| K8s 1.35 / 1.36 | beta（默认仍关闭） |
| K8s **1.37** | **GA，默认可用**，且 feature gate 已移除 |

字段位于 `spec.behavior.scaleUp.tolerance` / `spec.behavior.scaleDown.tolerance`，
是 0–1 的比例值，表示「当前值与目标值的偏差在多少以内不动作」。
不设置则回落到集群级默认 10%（`--horizontal-pod-autoscaler-tolerance`，GKE 上通常改不了）。

**它的杠杆效果**（对 `T` 为 target）：

| 方向 | 阈值公式 | 调大 tolerance 的效果 | 调小 tolerance 的效果 |
|:---|:---|:---|:---|
| 扩容 | `T × (1 + tol_up)` | 更晚扩容 | **更快扩容** |
| 缩容 | `T × (1 - tol_down)`（与 ceil 限制取小） | **更早缩容**（门槛更低） | 更晚缩容 |

于是你想要的「扩得快、也能缩回来」可以直接表达为：

```yaml
behavior:
  scaleUp:
    tolerance: 0.02    # 2% 就扩，比默认 10% 灵敏得多
  scaleDown:
    tolerance: 0.30    # 要跌到目标值的 70% 以下才缩，避免抖动
```

对 `T = 750%` 的 CPU：扩容触发点从 825m 降到 **765m**，缩容触发点从 675m 降到 **525m**（封顶值）。

> ⚠️ **GKE 侧必须实测**：tolerance 字段在 1.33/1.34/1.35/1.36 上受 feature gate 控制，
> GKE 不保证默认打开。落地前先用
> `kubectl apply --dry-run=server -f hpa.yaml` 看服务端是否接受 `tolerance` 字段，
> 再 `kubectl get hpa -o yaml` 回读确认字段没有被静默丢弃。
> 建议目标集群版本 ≥ 1.37（GKE 1.37 已在 2026-10 进入可用版本列表）。

---

## 5. Java 应用的具体建议

### 5.1 首选方案（推荐）：HPA 只看 CPU，内存走「告警 + 参数 + VPA」

| 维度 | 做法 |
|:---|:---|
| HPA 指标 | **仅 CPU**（`Resource` 或 `ContainerResource`）。若 Pod 里有 sidecar（如 istio-proxy、日志采集），改用 `ContainerResource` 只盯业务容器，避免 sidecar 噪声淹没信号。 |
| requests/limits | `cpu: requests == limits`，`memory: requests == limits`（Guaranteed QoS）。 |
| CPU target | 稳态每 Pod CPU 的 **60%–75%**；留出「扩容决策 + Pod 启动（拉镜像 + JVM 预热 + Spring 初始化）」的时间余量。 |
| 内存 | **不放进 HPA**。改用：① `-XX:MaxRAMPercentage` 约束堆；② 内存使用率/OOMKilled 告警；③ VPA 以 `Off`（只给建议，不自动改）或 `Auto`（仅调整 memory，且 HPA 不用 memory 指标）模式做规格校准。 |
| 真正需要内存参与扩缩时 | 用 **JVM 专用自定义指标**（Micrometer `jvm_memory_used_after_gc` / `jvm_buffer_memory_used`）经 Prometheus Adapter 接入，而不是 resource memory。堆用量在 Full GC 后会回落，缩容信号比 RSS 干净得多。 |
| 优雅缩容 | `preStop: sleep 15` + `terminationGracePeriodSeconds: 60` + `readinessProbe` 先摘流量；否则每次缩容都会产生一波 502。 |
| 启动预热 | `startupProbe` 覆盖 JVM 预热；HPA 侧 `--horizontal-pod-autoscaler-cpu-initialization-period`（默认 5 分钟）会忽略未 Ready Pod 的 CPU，两者叠加可避免「预热期 CPU 尖峰把副本数打飞」。 |

### 5.2 备选方案：确实要双指标时的安全做法

如果业务上确实需要内存参与（比如内存泄漏会导致 OOM，需要靠扩容稀释）：

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: app-hpa
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: app
  minReplicas: 2
  maxReplicas: 8
  metrics:
    # CPU：主信号
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
    # 内存：护栏（只在真的快 OOM 时才接手扩容）
    - type: Resource
      resource:
        name: memory
        target:
          type: Utilization
          averageUtilization: 90      # ← 故意设高，让它平时不主导
  behavior:
    scaleUp:
      tolerance: 0.02
      policies:
        - type: Percent
          value: 100
          periodSeconds: 30
        - type: Pods
          value: 4
          periodSeconds: 30
      selectPolicy: Max
    scaleDown:
      tolerance: 0.30
      stabilizationWindowSeconds: 300
      policies:
        - type: Percent
          value: 25
          periodSeconds: 60
        - type: Pods
          value: 1
          periodSeconds: 60
      selectPolicy: Min
```

必须同时接受的三条心理预期：

1. **内存 target 设到 85%–90%**，让它平时「不掺和」，只在真危险时才一票主导扩容——
   这样它起的是**护栏**作用，而不是**主信号**作用；
2. **缩容大概率仍然不灵**（JVM 内存不回落 + MAX 语义），
   实际表现是「扩容很积极、缩容靠人工或靠周期性重置」；
   若接受这一点，甚至可以直接 `scaleDown.selectPolicy: Disabled` 明示「只扩不缩」，
   比让它半吊子地卡在某个副本数更可控；
3. **`tolerance` 字段要现场验证**（见 4.1），GKE 1.33–1.36 可能被拒。

### 5.3 什么情况下**必须**用内存做 HPA 指标

- 应用是**无状态短生命周期**（每请求处理完即释放，RSS 随负载线性升降且能回落）；
- 或者监控显示内存使用与并发**强相关且可逆**（如每请求缓存随请求数增长、请求结束即回收）；
- 或者用 **自定义指标**替代（堆用量、GC 后用量），而不是 `resource memory`。

### 5.4 什么情况下 HPA 本身就不该是主力

- 流量信号在集群之外（MQ 深度、LB QPS）→ 用 **KEDA / external metric**；
- 瓶颈在下游（数据库、第三方 API）→ 加副本只会把压力推给更脆弱的地方；
- 流量尖峰快于 Pod 启动速度 → 固定容量 + 定时预扩容比 HPA 更可靠。

---

## 6. 观测与验证

```bash
# 1) 看每个指标各自的当前值 / 目标值 / 推荐副本数
kubectl describe hpa app-hpa -n <ns>

# 输出解读：
#   Metrics:  ( current / target )
#     resource cpu on pods (as a percentage of request) 15%(15m)/750%
#     resource memory on pods (as a percentage of request) 58%(367126528)/80%
#   → 两行独立算出 desired，取 max

# 2) 看 HPA 的决策事件（扩容/缩容原因、是否被 ScalingLimited 截断）
kubectl get events -n <ns> --field-selector involvedObject.kind=HorizontalPodAutoscaler

# 3) 确认服务端是否接受 tolerance 字段（不改动集群）
kubectl apply --dry-run=server -f hpa.yaml

# 4) 落地后回读，确认字段没被静默丢弃
kubectl get hpa app-hpa -n <ns> -o yaml | sed -n '/behavior:/,$p'
```

排查缩容不灵时的判读顺序：

| `describe` 里的现象 | 含义 | 对策 |
|:---|:---|:---|
| `ScalingLimited True` + `TooFewReplicas` | 已到 `minReplicas` 下限 | 检查 `minReplicas` 是否被设成实际需要的下限 |
| `ScalingLimited True` + `ScaleDownLimit` | 被 policy 速率限制挡住 | 放宽 `scaleDown.policies` |
| 内存那行数值一直不降 | JVM 内存不回落 | 换自定义指标，或接受只扩不缩 |
| `ScalingActive False` | 指标取不到 | 查 metrics-server；未 Ready Pod 也会导致指标缺失 |

---

## 7. 决策清单

- [ ] 确认 `autoscaling/v2`（v1 只支持单 CPU 指标，无法多指标）
- [ ] 确认 Deployment 的 `spec.replicas` 已移除（否则每次 apply 会把副本数打回去，与 HPA 打架）
- [ ] 确认所有容器都设了 `resources.requests`（否则该指标无法计算 utilization）
- [ ] 确认 `requests.cpu == limits.cpu`（否则 utilization 数值进入三位数百分比区间，易误配）
- [ ] 确认 `behavior.tolerance` 在目标 GKE 版本上被服务端接受（`--dry-run=server`）
- [ ] 确认缩容链路：readinessProbe → preStop sleep → terminationGracePeriodSeconds
- [ ] 确认 JVM 参数与容器 limit 匹配（`-XX:MaxRAMPercentage`）
- [ ] 压测时用 `kubectl get hpa -w` 观察扩缩容轨迹，而不是只看最终副本数

---

## 8. 参考

- Kubernetes 官方文档 — Horizontal Pod Autoscaling
  <https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/>
- Kubernetes 官方文档 — HPA v2 API 参考（含 `HPAScalingRules.tolerance`）
  <https://kubernetes.io/docs/reference/kubernetes-api/workload-resources/horizontal-pod-autoscaler-v2/>
- Kubernetes 官方博客 — v1.33 HPA Configurable Tolerance（alpha 起点）
  <https://kubernetes.io/blog/2025/04/28/kubernetes-v1.33-hpa-configurable-tolerance>
- Kubernetes API 源码 — `k8s.io/api/autoscaling/v2`（`MetricSpec` 无 `behavior` 字段的证据）
  <https://github.com/kubernetes/api/blob/master/autoscaling/v2/types.go>
- KEP-4951 — HPA Configurable Tolerance（per-metric tolerance 属未来工作）
- GKE 官方文档 — Configuring horizontal Pod autoscaling（多指标示例）
  <https://docs.cloud.google.com/kubernetes-engine/docs/how-to/horizontal-pod-autoscaling>
