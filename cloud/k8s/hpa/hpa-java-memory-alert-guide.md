# Java 应用的内存策略：为什么 HPA 不用 memory，以及如何用告警替代

> 关联文档：`hpa-multi-metric-cpu-memory-java.md`（多指标语义与阈值推导）、
> `memory-hpa.md`、`cpu-and-memory.md`、`min-max-replicas.md`。
> 仓库内可直接复用：`skills/.agents/skills/gke-alert-configuration/`（GKE 指标与告警目录）。
>
> 本文展开三个问题：
> 1. 为什么 **Java 应用**不该把 `resource memory` 放进 HPA 的 `metrics[]`？机制层面到底发生了什么？
> 2. HPA 既然支持内存、又支持 CPU 共存，那它**是不是只对 Java 不适合、对别的应用适合**？
> 3. 内存改走「告警」这条路，**在 GKE 上具体怎么落地**？告警来了之后怎么处置？

---

## 0. 结论速览

| 问题 | 结论 |
|:---|:---|
| 为什么 JVM 不适合用内存做 HPA 信号 | 因为**JVM 的内存不回落**（堆 committed 不归还、metaspace/direct buffer/线程栈常驻），内存指标对 JVM 表现为「**高水位锁**」而非「负载信号」。叠加多指标 HPA 的 **MAX 语义**，它会一票否决缩容建议 → 净效果是**只扩不缩**。 |
| 是不是只对 Java 不适合 | **不是「Java 不适合」，而是「内存可逆的应用才适合」**。判据是运行时/应用形态，不是语言标签。Go/Node 的无状态服务、内存随请求严格增减的 worker、内存受限型批处理 → 适合；JVM 长驻服务、带本地缓存的服务 → 不适合。 |
| 内存告警怎么做 | 三层信号：**① 容器层**（GKE 原生 `kubernetes.io/container/memory/limit_utilization` / `used_bytes`，GMP 的 `container_memory_working_set_bytes`）；**② JVM 层**（Micrometer `jvm.memory.used` / `jvm.memory.max`，**这层比容器层更重要**）；**③ 事件层**（OOMKilled / `OutOfMemoryError`，走 Cloud Logging）。每层给不同阈值、持续时间与处置动作。 |
| 关键陷阱 | 容器层告警**救不了 Java 堆 OOM**：JDK 默认 `MaxRAMPercentage=25%`，堆在容器用到 25% 时就可能抛 `OutOfMemoryError`，而容器 working set 才 30%——**容器层指标根本没到阈值，进程已经死了**。所以必须补 JVM 堆层的告警。 |

---

## 1. 为什么 JVM 的内存不能当 HPA 信号（深入）

### 1.1 先分清「容器内存」和「Java 堆」

一个 Java 容器的内存账本长这样：

```
容器 working set (cgroup memory.current) ≈
    ├─ Java 堆 (heap)              ← -XX:MaxHeapSize / MaxRAMPercentage 控制
    ├─ Metaspace + CodeCache        ← 类元数据，常驻，只增不减（除非类卸载）
    ├─ Thread stacks                ← 线程数 × 栈大小
    ├─ Direct / Mapped buffers      ← NIO、Netty、JNI
    ├─ GC 自身结构 (G1 region/remembered set、ZGC 转发表)
    └─ 其它 native / malloc arena
```

**只有第一项跟「负载」有关，其余都是「常驻税」。** 而 HPA 的 `resource memory` 指标拿的是
**整个容器的 working set**（cgroup 视角），它把常驻税和负载增量混在一起，无法区分。

### 1.2 机制一：堆的 committed ≠ used，Full GC 后 RSS 不回落

- G1 默认在 Full GC 之后**保留已 committed 的堆**（`-XX:G1PeriodicGCInterval` 触发的周期性 GC
  也只是做一次 young collection，不一定归还）；
- 即使触发了 Full GC，`used` 降下来，**cgroup 的 memory.current 也不会立刻同步下降**
  （JVM 把已 unmap 的 arena 归还给 OS 需要额外动作，且受 glibc arena 行为影响）；
- 结果是：内存曲线呈现「**锯齿 + 高位平台**」，而不是随负载回到原点。

> 更新的 JDK（21+ 的 Generational ZGC / GZGC）在「把未使用的堆归还给 OS」方面确实比 G1 更好，
> 但这**只解决堆这一项**：metaspace、direct buffer、线程栈、GC 自身开销依旧是常驻的，
> 容器 working set 依然回不到基线。**换 GC 不能改变「内存不可逆」这个根本属性。**

### 1.3 机制二：两种 OOM，两种死法

| 死法 | 触发点 | 现象 | 容器层告警能提前看到吗 |
|:---|:---|:---|:---|
| **Java 堆 OOM** | `used` 逼近 `-Xmx` | 应用日志出现 `java.lang.OutOfMemoryError: Java heap space`；进程**还活着**，可能抛异常、可能卡死 | ❌ **看不到**（容器层可能才 30% limit） |
| **容器 cgroup OOMKilled** | working set 逼近 `limits.memory` | 内核 SIGKILL，`kubectl describe pod` 显示 `Reason: OOMKilled` / `Exit Code: 137`，**日志戛然而止** | ✅ 能（这就是容器层告警的价值） |

> ⚠️ **这是 Java 场景最关键的一点。** JDK 10+ 默认 `-XX:MaxRAMPercentage=25`
> （`UseContainerSupport` 默认开启，JVM 感知 cgroup limit）。
> 也就是说：**堆上限默认只有容器 limit 的 25%**，堆打满抛 `OutOfMemoryError` 时，
> 容器 working set 可能才 30% 出头。此时你所有「working set / limit > 80%」的告警**一个都不会响**，
> 进程已经死了。
>
> 所以 Java 场景的内存告警**必须包含 JVM 堆层**（`jvm.memory.used / jvm.memory.max`），
> 只盯容器层是不够的。

### 1.4 机制三：叠加 HPA 的三段机制，形成「只扩不缩」

回顾 `hpa-multi-metric-cpu-memory-java.md` 第 1 节，这里把链条串起来：

```
① JVM 内存不回落（常驻税 + 高水位平台）
        ↓
② 多指标 HPA 的 MAX 语义：CPU 说缩到 2，内存说留 5 → 取 max = 5
        ↓
③ tolerance 滞回带：缩容本就要跌到 target×(1−tol)
        ↓
④ scaleDown.stabilizationWindowSeconds 默认 300s，取窗口内最高推荐值
        ↓
⑤ 缩容方向上「指标缺失的 Pod」按 100% target 保守假设
        ↓
    实际效果：扩容积极（CPU + 内存都能推），缩容几乎不发生
```

**这不是 bug，是三个独立机制叠加后的必然结果。** 内存指标在这里的角色从「辅助信号」
悄然变成了「**缩容否决权**」。

### 1.5 用你的实际数字算一遍

假设：`request.memory = 1Gi`，`limit.memory = 2Gi`，稳态 working set 约 **59%**（≈ 1.18Gi），
内存 target 设为 85%（即 1.7Gi working set 为目标点）：

| 阶段 | working set | 相对 request | 相对 limit | 内存指标给出的 desired（以 N=3 为例） |
|:---|:---|:---|:---|:---|
| 稳态 | 1.18Gi | 118% | 59% | ceil(3 × 118/85) = ceil(4.16) = **5** |
| 流量高峰 | 1.75Gi | 175% | 87% | ceil(3 × 175/85) = ceil(6.17) = **7** |
| 高峰过后 | 1.30Gi（只降了 25%） | 130% | 65% | ceil(3 × 130/85) = ceil(4.58) = **5** |
| 再过 1 小时 | 1.22Gi | 122% | 61% | ceil(3 × 122/85) = ceil(4.3) = **5** |

**注意第 1 行：稳态状态下，内存指标就已经要求 5 个副本**（而 CPU 可能只要 2 个）。
这就是为什么内存指标一旦进 HPA，副本数会被「锁」在高位——**它连稳态都过不去**。

根因是：**你的 59% 里，绝大部分是常驻税（堆 committed + metaspace + direct buffer），
而不是随负载涨落的增量。** 用它当利用率，等于把「税」当成「负载」。

### 1.6 一句话总结

> 对 JVM 而言，`resource memory` 不是「负载信号」，而是「**这台进程已经占住的地**」。
> HPA 想问的是「还需要更多机器吗」，而内存指标回答的是「这些机器已经被占满了」——
> 后者对扩容有意义，对缩容是**死结**。

---

## 2. 那多指标 HPA 到底适合谁？

### 2.1 先纠正一个可能的误解

> 「HPA 既支持内存又支持 CPU，也支持共存」——这**只说明 API 能力存在**，
> 不代表**任何工作负载都该这么配**。K8s 文档把多指标 HPA 定位为
> 「当单一指标无法刻画负载时的增强手段」，而不是「默认推荐配置」。

### 2.2 判据：三个问题（比语言标签可靠）

把「这个应用的内存是不是 HPA 的好信号」拆成三个可验证的问题：

| # | 问题 | 通过 | 不通过的后果 |
|:---|:---|:---|:---|
| Q1 | 内存占用是否**随负载线性变化**？ | 负载↑ → 内存↑ | 内存只反映「服务了多少人」而非「有多忙」，与扩容诉求脱钩 |
| Q2 | 负载下降后，内存**会回落**吗？ | 会 | 内存成为高水位锁，MAX 语义下缩容被否决 |
| Q3 | 回落得**够彻底**吗（回到基线附近）？ | 是 | 缩容阈值 = `target×(1−tol)`，基线抬高后**永远达不到** |

三个都通过 → 内存是合格的 HPA 信号。
**Q1 通过但 Q2/Q3 不通过**（典型：JVM、Go 服务带本地缓存、Node 服务带 LRU 缓存）
→ 内存**不适合做缩容依据**，最多作为扩容护栏。

### 2.3 分类对照表

| 工作负载类型 | 内存随负载 | 能否回落 | 适不适合做 HPA 指标 | 建议 |
|:---|:---|:---|:---|:---|
| **Java / JVM 长驻服务**（Spring Boot 等） | 部分（常驻税为主） | ❌ | ❌ **不适合** | HPA 用 CPU；内存走告警 + JVM 参数 |
| Go / Rust 无状态服务 | ✅ | ✅ 通常能（GC 归还较积极） | ⚠️ 可以，但需先验证回落曲线 | 可用双指标，target 设高些 |
| Node.js 服务 | ✅ | ⚠️ V8 老生代不一定归还 | ⚠️ 谨慎 | 先实测回落 |
| Python（无大缓存） | ✅ | ✅ | ✅ 可以 | 双指标可行 |
| **无状态批处理 / 短任务 worker** | ✅（每任务处理完即释放） | ✅ 彻底 | ✅ **非常适合** | 内存是很好的信号 |
| **内存数据库副本**（Redis/Cache 近似） | ✅ | ✅ 淘汰机制保证 | ✅ **适合** | 内存正是其瓶颈 |
| 有本地缓存的服务（Caffeine/Redis client 缓存） | ⚠️ 缓存在稳态下锚定 | ❌ 锚定在缓存大小 | ❌ 不适合 | 缓存大小独立配置，别让它锚定 HPA |
| **长生命周期 JVM + 大对象池 / 堆外缓存** | 部分 | ❌ | ❌ **最不适合** | 同 JVM，另配专用监控 |

### 2.4 「内存受限型」工作负载——内存指标真正的主场

有一类工作负载，**内存就是它唯一的瓶颈**，这时内存不仅适合，而是**必须**用：

- 单请求需要吃大量内存（图像处理、视频转码、报表聚合、ML 推理、大反序列化）；
- 副本数受「每副本内存需求」硬约束，扩容是唯一出路；
- 内存使用与负载**严格可逆**（每处理完一个任务就释放）。

例：转码 worker，内存 target 85%、CPU target 60%——CPU 先满就按 CPU 扩，
内存先满就按内存扩，MAX 语义在这里是**正确的**（取最紧张的瓶颈）。

### 2.5 对 Java 意味着什么

Java 应用中，**CPU 才是与「忙不忙」对应的信号**（JVM 的 CPU 消耗 ≈ 有效工作量 + GC 成本），
而内存是「成本」而非「负载」。所以：

```
HPA 信号    = CPU（负载）        ← 回答「要不要加机器」
内存        = 约束与护栏          ← 回答「会不会爆、爆了怎么办」
```

把两者混在一个 HPA 里，等于让「成本」去否决「负载」的决策。

### 2.6 反向也要说清楚：什么情况下 Java 也能双指标

如果你的 Java 应用是**无状态短任务型**（每请求/每任务处理完即释放全部内存），
或者你用的是**自定义指标**（堆用量 after GC，而非容器 RSS），那么内存是可以用的：

- 用 Micrometer 的 `jvm.memory.used`（按 `id=PS Old Gen` 等 area）而非容器 working set；
- 或者用 `jvm_memory_used_after_gc` 这类自定义指标经 Prometheus Adapter 接入
  （**注意**：需自行实现/暴露，`jvm.memory.used` 是已 used 值，不等于 after-GC 值）；
- 目标是「堆占 Xmx 的比例」，它**会随 GC 回落**，因而满足 Q2/Q3。

**结论**：不是「Java 不适合内存 HPA」，而是「**容器 RSS 口径的内存**不适合 JVM」。
换成堆口径或 after-GC 口径，Java 也能用。

---

## 3. 内存告警在 GKE 上怎么落地

### 3.1 三个信号源

| 层 | 信号 | 数据源 | 回答什么问题 |
|:---|:---|:---|:---|
| L1 容器层 | working set / limit | GKE 原生指标 / GMP `container_memory_working_set_bytes` | **会不会被内核 OOMKill** |
| L2 JVM 层 | 堆 used / 堆 max | Micrometer → Prometheus → GMP | **会不会抛 OutOfMemoryError**（Java 专属，**最关键**） |
| L3 事件层 | OOMKilled / OutOfMemoryError | Cloud Logging + `kubectl describe` | **已经死了没有** |

> L1 与 L2 缺一不可：L2 挡「堆 OOM」，L1 挡「cgroup OOMKilled」。

### 3.2 L1 容器层：GKE 原生指标（Tier 1，无需额外采集）

GKE 自动把容器指标送到 Cloud Monitoring（`kubernetes.io/` 命名空间）：

| 指标 | 含义 | 用法 |
|:---|:---|:---|
| `kubernetes.io/container/memory/limit_utilization` | **working set / limit 的比例**（官方文档明确说明其值不超过 1） | ⭐ **首选告警指标**：天然是比例，不用自己算除法 |
| `kubernetes.io/container/memory/used_bytes` | 容器实际内存用量（字节） | 绝对值看板、趋势分析 |
| `kubernetes.io/container/memory/request_bytes` | 配置的 memory request | 算 request 占比 |
| `kubernetes.io/container/restart_count` | 容器重启次数 | 兜底：重启异常上升 |

常用标签：`namespace_name`、`pod_name`、`container_name`、`cluster_name`。

**比例型告警策略（Cloud Monitoring，MQL 过滤）**：

```yaml
# Terraform 示例：google_monitoring_alert_policy
conditions:
  - condition_threshold:
      filter: |
        metric.type="kubernetes.io/container/memory/limit_utilization"
        AND resource.labels.namespace_name="my-ns"
        AND resource.labels.container_name="my-app"
      aggregations:
        - alignment_period: 300s
          per_series_aligner: ALIGN_MAX
      comparison: COMPARISON_GT
      threshold:
        value: 0.85          # 85%
      trigger:
        count: 2             # 连续 2 个 5 分钟窗口都超 → 触发
        period: 300s
```

**GMP PromQL 写法**（仓库内 `skills/.agents/skills/gke-alert-configuration/references/metrics_and_alerts_catalog.md`
的「Container Memory Saturation and OOM Risk」一节已经给了官方推荐模板）：

```promql
sum(container_memory_working_set_bytes{namespace="my-ns", container!=""}) by (pod, container)
/
sum(container_spec_memory_limit_bytes{namespace="my-ns", container!=""}) by (pod, container)
> 0.90
```

> 💡 **直接复用你仓库里已有的能力**：`gke-alert-configuration` 技能已包含
> GKE 公开指标目录（Tier 1/Tier 2 分级）、KSM 成本护栏、以及「用 GKE 原生指标替代
> kube-state-metrics」的等价实现。本文不重复造轮子，只补 Java 特有的 L2/L3。

### 3.3 L1-Plus：预测型告警（在 OOM 之前 30 分钟就响）

静态阈值只能告诉你「现在高了」；`predict_linear` 能告诉你「按当前速度，什么时候会撞上限」：

```promql
max by (namespace, pod, container) (
  predict_linear(container_memory_working_set_bytes{namespace="my-ns", container!="", container!="POD"}[30m], 30*60)
)
>
max by (namespace, pod, container) (
  kube_pod_container_resource_limits{namespace="my-ns", resource="memory"}
)
```

**两个必须知道的盲区（对 Java 尤其致命）**：

1. **GC 看起来像泄漏**：JVM 堆是锯齿状，短窗口的上升沿会被线性外推直接冲到上限。
   → 窗口至少 30–60 分钟，或改用**堆 after-GC 指标**（L2）。
2. **重启会重置曲线**：每 40 分钟被 OOMKill 一次的泄漏，可能永远待在阈值以下。

### 3.4 L2 JVM 层：Java 专属，也是最该做的一层

Micrometer 暴露的标准 JVM 指标（Spring Boot Actuator `/actuator/prometheus` 默认已开）：

| Micrometer 指标 | 含义 | 告警用法 |
|:---|:---|:---|
| `jvm.memory.used` | 各内存区当前已用字节（`id` 区分 `PS Old Gen`/`G1 Old Gen`/`Metaspace`/`CodeCache`…） | 堆：`jvm_memory_used_bytes{id=~".*Old Gen"}` |
| `jvm.memory.max` | 各内存区上限（`id="PS Old Gen"` 等有值） | **堆上限**（容器感知后 ≈ MaxRAMPercentage × limit） |
| `jvm.buffer.memory.used` / `.max` | direct buffer / mapped buffer | **常被忽略的 OOM 来源**（Netty/NIO） |
| `jvm.gc.pause` | GC 停顿 | 延迟毛刺排查 |
| `jvm.gc.collections.*` | GC 次数 | 判断 GC 是否在狂转 |
| `process.resident_memory_bytes` | 进程 RSS | 与容器 working set 交叉验证 |

**推荐 PromQL 规则**：

```promql
# 规则 1：堆使用率逼近上限（Java 堆 OOM 的真正前兆）
(
  sum by (pod) (jvm_memory_used_bytes{id=~".*Old Gen"})
  /
  sum by (pod) (jvm_memory_max_bytes{id=~".*Old Gen"})
) > 0.85
```

```promql
# 规则 2：堆使用率趋势（即使当前不高，也在往上爬 → 泄漏）
deriv(
  sum by (pod) (jvm_memory_used_bytes{id=~".*Old Gen"})[30m]
) > 0
```

```promql
# 规则 3：Direct Buffer 逼近上限（Netty/NIO 场景最常见的隐形 OOM）
(
  sum by (pod) (jvm_buffer_memory_used_bytes{id="direct"})
  /
  sum by (pod) (jvm_buffer_memory_max_bytes{id="direct"})
) > 0.8
```

> ⚠️ Micrometer **没有**标准的 `used after GC` 指标。若要「GC 后的堆用量」这种**真正可逆**的信号，
> 需要自定义暴露（例如暴露一个 Gauge 记录上次 Full GC 后的 old gen used），
> 或用 JMX/`jcmd` 采集成自定义指标。**这一步是让 Java 内存重新变得「可逆」的关键**，
> 也是未来把内存接回 HPA 的前提。

**落地方式**：Spring Boot Actuator 暴露 `/actuator/prometheus` → 用 GMP 的 `PodMonitoring`
采集 → 规则写在 GMP 的 `Rules` CRD 里：

```yaml
apiVersion: monitoring.googleapis.com/v1
kind: Rules
metadata:
  namespace: my-ns
  name: java-memory-rules
spec:
  groups:
    - name: java-memory
      interval: 60s
      rules:
        - alert: JavaHeapNearMax
          expr: |
            (sum by (pod) (jvm_memory_used_bytes{id=~".*Old Gen"})
             / sum by (pod) (jvm_memory_max_bytes{id=~".*Old Gen"})) > 0.85
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "Java heap {{ $labels.pod }} 已达上限的 85%"
```

### 3.5 L3 事件层：已经 OOM 之后的确认与归因

**看 Pod 状态（最直接）**：

```bash
kubectl -n my-ns get pods -l app=my-app \
  -o custom-columns='NAME:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount,\
LAST:.status.containerStatuses[0].lastState.terminated.reason,CODE:.status.containerStatuses[0].lastState.terminated.exitCode'
# NAME            RESTARTS   LAST         CODE
# my-app-7d9f-x2k1 3          OOMKilled    137
```

`Reason: OOMKilled` + `Exit Code: 137` = **内核 cgroup OOMKill**（SIGKILL = 9，128+9=137）。

**看 Cloud Logging（找「看不见」的 OOM）**：

- GKE 官方排障文档给出的 Logs Explorer 查询：
  `log_id("events")` 配合 `resource.type="k8s_node"` 过滤 OOMKilling；
- 容器级：`resource.type="k8s_container"` 且 `jsonPayload.reason="OOMKilling"`；
- 应用级（堆 OOM）：在容器日志里搜 `OutOfMemoryError`。

> ⚠️ 已知局限：`OOMKilling` 事件挂在 **`k8s_node` 资源**上，**不带 namespace**，
> 只能靠「同节点上紧随其后的 container Started 事件」反查是哪个 Pod。
> 若要精确到 Pod，更可靠的是 **L3 指标法**：
> `kubernetes.io/container/restart_count` 在窗口内上升 + Pod 的 `lastState.terminated.reason == OOMKilled`。

### 3.6 告警分层表（可直接照抄的最小集）

| ID | 层 | 条件 | 阈值 | 持续 | 级别 | 处置动作 |
|:---|:---|:---|:---|:---|:---|:---|
| A1 | L2 JVM | 堆 used / 堆 max | > 0.85 | 10m | warning | 查 heap dump；评估 GC 参数 / 泄漏；必要时上调 limit 或回滚 |
| A2 | L2 JVM | 堆 used 线性趋势 | deriv > 0 | 30m | warning | 疑似泄漏 → 抓 heap dump 对比 |
| A3 | L1 容器 | `memory/limit_utilization` | > 0.85 | 10m | warning | 查常驻税；检查 direct buffer / metaspace / 线程数 |
| A4 | L1 容器 | 同上 | > 0.95 | 5m | critical | 准备重启 / 扩容；检查是否会被 OOMKill |
| A5 | L1 预测 | `predict_linear` 30m 后超 limit | 命中 | 10m | warning | 提前处置，**Java 场景务必配 L2 而不是只配这条** |
| A6 | L3 事件 | `restart_count` 上升 + `OOMKilled` | ≥1 次 | 0s | critical | 立即介入：查上次容器日志、判定泄漏 or 限值过低 |
| A7 | L1 容器 | direct buffer / max | > 0.8 | 10m | warning | 调 `-XX:MaxDirectMemorySize` 或改 Netty 用量 |
| A8 | L3 事件 | 应用日志 `OutOfMemoryError` | ≥1 条 | 0s | critical | Java 堆 OOM，容器层指标不会提前报，必须靠这条 |

> A8 是 Java 专属兜底：**堆 OOM 发生时容器层指标可能完全正常**。

### 3.7 成本提示

- GKE **原生 `kubernetes.io/` 指标是 Tier 1**，集群默认开启，通常不计（或极低）额外摄入费；
- GMP + kube-state-metrics 按**摄入样本数**计费，全量 KSM 在大集群里成本可观——
  你自己的 `gke-alert-configuration` 技能里已经写明这条护栏（**优先用 Tier 1 原生指标替代 KSM**）；
- Micrometer 指标只按你的 Pod 数抓取，量级很小；
- ⚠️ **日志类告警同样有摄入成本**：A6/A8 依赖日志检索，注意 `log_id("events")` 这类
  events 日志的量，不要把 `severity>=DEFAULT` 全量导出到计费 sink。

---

## 4. 内存告警来了之后：处置 Runbook

### 4.1 分诊树（先判断是哪一类，再动手）

```
内存告警
  │
  ├─ Q1: 日志里有 OutOfMemoryError？
  │     └─ 是 → Java 堆 OOM → 看 4.2「堆 OOM」分支
  │
  ├─ Q2: Pod 有 OOMKilled / exit 137？
  │     ├─ 是 → cgroup OOMKill → 看 4.3「容器 OOM」分支
  │     └─ 否 ↓
  │
  └─ Q3: 是「持续偏高」还是「斜率上升」？
        ├─ 曲线平但贴近 limit → 限值太低 / 常驻税大 → 4.4「限值不足」
        └─ 曲线持续爬升 → 泄漏 → 4.4「泄漏」
```

### 4.2 堆 OOM 分支（`OutOfMemoryError`）

```bash
# 1) 现状
kubectl -n my-ns top pod -l app=my-app --containers

# 2) 堆信息（Pod 里需要 jcmd，或用 ephemeral container / debug 容器）
jcmd 1 GC.heap_info
# 输出里的 "G1 Heap Region Size / Heap Capacity / Used" 直接告诉你 Xmx 是多少、用了多少

# 3) 存活对象分布（找泄漏对象类型）
jcmd 1 GC.class_histogram | head -30

# 4) 完整快照（生产慎用，STW 且会拖慢）
jcmd 1 GC.heap_dump /tmp/heap.hprof
#    下载后用 Eclipse MAT / VisualVM 分析：dominator tree → leak suspects
```

**按 `heap_info` 判读**：

| 现象 | 结论 | 处置 |
|:---|:---|:---|
| Heap Capacity 远小于 limit | `-XX:MaxRAMPercentage` 太小 / `-Xmx` 写死太小 | 调 `-XX:MaxRAMPercentage=70`（或按实测峰值设定），重启生效 |
| Heap Capacity ≈ limit，Used 已满 | 堆确实需要那么多 | 上调 limit + request，或减并发（限流） |
| Heap 已回收很多但 RSS 仍高 | **非堆占用**：metaspace / direct buffer / 线程栈 | 查 `-XX:MaxMetaspaceSize`、`MaxDirectMemorySize`、线程数 |
| Used 正常但 Metaspace 爆 | 类加载泄漏 / 动态代理泄漏 | 查依赖版本、是否用了会泄漏 ClassLoader 的框架 |

### 4.3 容器 OOM 分支（OOMKilled / 137）

```bash
# 上一次容器启动前的日志（SIGKILL 不会有告别日志）
kubectl -n my-ns logs <pod> -c my-app --previous | tail -50

# 是否有频繁重启
kubectl -n my-ns get pods -l app=my-app -o wide

# 节点级 OOM（整机内存不足）vs 容器级 OOM
# 容器级：kernel 日志形如 "Memory cgroup out of memory"
# 节点级："Out of memory: Killed process <pid>"（无 cgroup）
gcloud compute ssh <node> --command="sudo journalctl -k | grep -i 'out of memory' | tail -20"
```

> cgroup v2 上 kubelet 默认设置 `memory.oom.group=1`，
> **一个子进程超限会连带杀掉容器内所有进程**（包括 PID 1），所以整个容器重启。
> GKE 1.32.4+ / 1.33.0+ 的 Standard 节点池支持 `singleProcessOOMKill` 配置项。

### 4.4 三类根因对应的处置动作

| 根因 | 特征 | 处置 | 注意 |
|:---|:---|:---|:---|
| **限值过低** | 曲线平、贴近 limit、无重启或低频重启 | ↑ `limits.memory`（同步 ↑ `requests.memory`）+ 调 `MaxRAMPercentage` | 只是延后 OOM；**先确认不是泄漏** |
| **流量尖峰** | 与业务指标同步起伏 | 临时 ↑ limit；长期做限流/背压；必要时**扩容副本**（CPU HPA 会自动做） | 扩副本对「每请求吃内存」的场景更有效 |
| **内存泄漏** | 每次重启后从基线单调爬升 | **回滚版本**；抓 heap dump 定位；修代码 | ↑ limit 只是**推迟**死亡，不是修复 |
| **缓存锚定** | 稳态高但平，缓存大小固定 | 缓存大小独立配置（`-XX:MaxRAMPercentage` 留余量）；别让缓存决定 limit | 缓存大小不随副本数线性摊薄时，扩容也救不了 |

### 4.5 扩容能不能作为内存告警的应急手段？

**分情况**：

- **内存随负载可逆**（每请求吃内存，处理完释放）→ ✅ **能**。加副本分摊内存是正解，
  这正是「内存指标适合做 HPA」的那类工作负载。
- **内存是泄漏 / 常驻税**（JVM 典型）→ ⚠️ **加副本只能稀释总量，不能消除单 Pod 的增长**。
  10 个各泄漏 100Mi 的 Pod 依然会各自到顶。**扩容不是内存告警的解药**。

---

## 5. Java 应用内存治理完整基线（可直接落清单）

### 5.1 容器与 JVM 参数

```yaml
resources:
  requests:
    cpu: "1000m"      # 与 limit 一致 → Guaranteed QoS
    memory: "2Gi"
  limits:
    cpu: "1000m"
    memory: "2Gi"
```

```bash
# JVM 参数（容器感知已默认开启）
-XX:MaxRAMPercentage=70        # 堆上限 = 70% × 2Gi ≈ 1.4Gi；默认 25% 太小
-XX:+ExitOnOutOfMemoryError    # OOM 时立刻退出而不是半死不活
-XX:MaxDirectMemorySize=256m   # 显式约束 direct buffer（否则默认≈堆大小）
-XX:MaxMetaspaceSize=256m      # 约束类元数据
-XX:+HeapDumpOnOutOfMemoryError
-XX:+ExitOnOutOfMemoryError
```

> `-XX:MaxRAMPercentage=70` 留出的 30%（≈600Mi）给 metaspace + direct buffer + 线程栈 + GC 自身。
> **这个 30% 的余量就是容器层与 JVM 层之间必须分层告警的根本原因**——两层的天花板不在同一个地方。

### 5.2 HPA

- **只用 CPU**（`autoscaling/v2`），`requests.cpu == limits.cpu`，target 取稳态的 60%–75%；
- 不用内存的**理由**：MAX 语义 + JVM 内存不可逆 = 只扩不缩；
- 缩容手感用 `behavior.scaleDown.tolerance` / `stabilizationWindowSeconds` 调（K8s ≥1.37 支持 tolerance 字段）；
- 优雅缩容：`preStop: sleep 15` + `terminationGracePeriodSeconds: 60` + readinessProbe。

### 5.3 内存相关监控（三层）

| 层 | 落地方式 |
|:---|:---|
| L1 容器 | GKE 原生 `kubernetes.io/container/memory/limit_utilization` + `used_bytes` + `restart_count`（Tier 1，零额外采集） |
| L2 JVM | Micrometer（Actuator `/actuator/prometheus`）+ GMP `PodMonitoring` + `Rules` CRD；规则见 3.4 |
| L3 事件 | Cloud Logging：`k8s_container` 的 `OOMKilling`、`k8s_node` 的 `OOMKilling`、应用日志 `OutOfMemoryError` |

### 5.4 规格校准（VPA）

GKE 会自动上报 VPA 推荐值：

- `kubernetes.io/autoscaler/container/memory/per_replica_recommended_request_bytes`
- `kubernetes.io/autoscaler/container/cpu/per_replica_recommended_request_cores`

用 VPA 的 **Off 模式**（只给建议）做规格校准，
或用 Auto 模式但**只让 VPA 管 memory、HPA 只用 CPU**——两者管同一维度会互相打架
（VPA 抬高 request → 利用率下降 → HPA 缩副本 → 每 Pod 负载上升 → 循环）。

### 5.5 上线前检查清单

- [ ] `requests.memory == limits.memory`，且 limit 有 30% 余量给非堆
- [ ] `-XX:MaxRAMPercentage` 已按 limit 显式设定（不是默认 25%）
- [ ] `-XX:MaxDirectMemorySize` / `MaxMetaspaceSize` 已设
- [ ] HPA 只有 CPU 指标
- [ ] A1（堆 85%）与 A8（OutOfMemoryError）两条告警已生效
- [ ] 压测时观察过**堆使用率回落曲线**（确认 GC 后能降下来）
- [ ] `startupProbe` 覆盖 JVM 预热，避免预热期 CPU 尖峰把副本数打飞
- [ ] 告警规则做过「静默期验证」：先以 `severity: info` 跑一周观察命中率，再升级

---

## 6. 常见误区 FAQ

**Q：内存扩出去缩不回来，是 HPA 的 bug 吗？**
不是。是「MAX 语义 + ±tolerance 滞回 + 300s 稳定窗口 + JVM 内存不可逆」四个机制叠加的必然结果。
K8s 官方文档明确写了多指标取最大值，也明确写了缩容窗口取最高推荐值。

**Q：既然不能分指标设阈值，我把内存 target 设成 99% 不就行了？**
可以缓解，不能根治。target 设高后内存**平时不参与**（变成纯护栏），
但一旦撞上 99% 就会一票主导扩容，且**仍然永久否决缩容**。
如果你接受「只扩不缩」，那不如直接写 `behavior.scaleDown.selectPolicy: Disabled`，
把意图表达得更清楚。

**Q：换成 ZGC / GZGC，内存能回落了吗？**
堆这一项会明显改善（较新 JDK 的 ZGC 会把未使用的堆归还给 OS）。
但 metaspace、direct buffer、线程栈、GC 自身开销仍是常驻，**容器 working set 回不到基线**。
另外 GC 暂停变短会让 CPU 曲线更平顺，CPU 反而成了更可靠的信号。

**Q：`kubernetes.io/container/memory/used_bytes` 就是 Java 堆吗？**
**不是。** 它是容器整体用量，包含堆 + 非堆 + native。
看堆要用 Micrometer 的 `jvm.memory.used`（带 `id` 标签区分 area）。

**Q：不用内存 HPA，那内存涨了谁来管？**
就是本文第 3 节的三层告警 + 第 4 节的 runbook。
本质区别是：**扩容是「加资源」，告警是「人（或自动化）做决策」**——
内存问题往往不是「加机器」能解决的，而是要改代码、改参数或回滚。

**Q：那什么时候我该认真考虑把内存接回 HPA？**
满足 2.2 的三个判据（Q1 线性、Q2 回落、Q3 彻底回落）时。
对 Java，路径是：**先实现一个 after-GC 堆用量指标** → 验证它的回落曲线 →
再考虑接成 HPA 的 custom metric。在此之前，内存归告警。

---

## 7. 参考

- Kubernetes 官方文档 — Horizontal Pod Autoscaling（多指标取最大值、缩容窗口取最高推荐值）
  <https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/>
- GKE 官方文档 — Troubleshoot OOM events（容器级 vs 系统级 OOM、`exit 137`、Logs Explorer 查询）
  <https://docs.cloud.google.com/kubernetes-engine/docs/troubleshooting/oom-events>
- GKE 官方文档 — Perform proactive monitoring with Cloud Monitoring
  （`kubernetes.io/container/memory/limit_utilization` 等容器性能与健康指标）
  <https://docs.cloud.google.com/kubernetes-engine/docs/troubleshooting/introduction-monitoring>
- GKE 官方文档 — GKE system metrics（`kubernetes.io/` 全量指标清单）
  <https://docs.cloud.google.com/monitoring/api/metrics_kubernetes>
- Cloud Monitoring 官方文档 — Managed rule evaluation and alerting（GMP 的 `Rules` CRD）
  <https://cloud.google.com/stackdriver/docs/managed-prometheus/rules-managed>
- 本仓库 — `skills/.agents/skills/gke-alert-configuration/references/metrics_and_alerts_catalog.md`
  （GKE 指标目录、KSM 成本护栏、原生指标替代 KSM 的等价实现）
- 本仓库 — `cloud/k8s/hpa/hpa-multi-metric-cpu-memory-java.md`（多指标语义与阈值推导）
- 本仓库 — `cloud/k8s/hpa/memory-hpa.md`、`cloud/k8s/hpa/min-max-replicas.md`
