# Circuit Breaker（熔断）概念详解

> 定位：API Gateway 基础能力之一 —— **Routing / Auth / Rate Limit / Transform / Logging / Circuit Breaker**
> 本文回答：**"Circuit Breaker" 到底是什么？为什么网关语境下的"熔断"和微服务语境下的"熔断"其实是两种东西？**

---

## 1. 一句话定义

> **Circuit Breaker（熔断器）= 当下游已经不可用时，网关主动"停止再打它"，快速返回失败，从而保护自己（和下游）不被拖垮。**

关键词是三个：**快速失败（fail fast）**、**保护下游**、**自愈探测（recover smart）**。

它解决的问题是一个经典的雪崩链条：

```mermaid
flowchart LR
    A["下游服务变慢/挂掉"] --> B["网关请求堆积<br/>线程/连接被占满"]
    B --> C["网关自身变慢"]
    C --> D["客户端超时重试"]
    D --> E["更多请求涌向已经挂掉的下游"]
    E --> A
    style A fill:#ffebee
    style E fill:#ffebee
```

熔断器在中间切断这个循环：**与其等它超时，不如立刻告诉客户端"不行"**。

---

## 2. ★ 先纠正一个常见误解：网关里的"熔断"其实是两套东西

你提到的 **closed → open → half-open** 是**经典三态状态机**（Hystrix / Resilience4j / Polly 那一套，
主要用在**应用侧**）。但**大多数网关实现的是另一套东西**——**并发/资源型熔断**，
它**没有 closed/open/half-open 状态机**，判据是"资源用量"而不是"错误率"。

| | **A. 失败率型熔断（经典三态）** | **B. 并发/资源型熔断（网关主流）** |
|---|---|---|
| 判据 | 最近一段时间的**错误率 / 失败次数** | **并发连接数、排队请求数、在途请求数、重试数** |
| 状态 | closed / open / half-open 三态 | **无状态**，只有"有没有超过阈值" |
| 触发后 | 一段时间内**完全不调用**下游，之后半开探测 | **超过阈值的那一刻**就不再接收新请求（排队或直接 503） |
| 恢复方式 | 等待超时 → half-open 试探 | **阈值回落即自动恢复**（没有"冷却期"概念） |
| 典型实现 | Hystrix、Resilience4j、Polly、Spring Cloud Gateway filter | **Envoy**（默认行为）、Envoy Gateway |
| 解决的问题 | 下游**逻辑性失败**（一直报错） | 下游**过载/资源耗尽**（变慢、连接打满） |

再加两个常被混为一谈、但作用维度不同的机制：

| | **C. 异常实例摘除（Outlier Detection）** | **D. 重试预算（Retry Budget）** |
|---|---|---|
| 作用维度 | **单个实例**（endpoint） | **全局重试流量占比** |
| 做什么 | 某实例连续失败 → 把它**踢出负载均衡池** | 允许偶发失败重试，但限制"重试量 / 总请求量"不超过 X% |
| 恢复 | 冷却后重新纳入（类似 half-open 的探测） | 预算按时间窗口滚动恢复 |
| 典型实现 | Istio / Envoy outlier detection、ASM、Higress | Envoy（官方推荐）、Envoy Gateway 的 retryBudget |

> 💡 **一句话区分**：
> A 管"**这个下游整体是不是坏了**"，B 管"**我还能不能再往上加**"，
> C 管"**这个实例是不是坏了**"，D 管"**重试会不会把系统压垮**"。

---

## 3. 经典三态状态机（你提到的那个模型，修正版）

你的流程**大方向是对的**，需要补三个细节：

1. **closed 不是"无脑放行"**，而是"放行 + 统计"（滑动窗口内记失败率）。
2. **open 是"完全不调下游"**，直接快速失败（fail fast），不是"报错给上游"。
3. **half-open 不是"恢复全量"**，而是**放少量探测请求**：成功 → 回到 closed；失败 → 立刻回到 open 并重置冷却计时。

```mermaid
stateDiagram-v2
    [*] --> Closed
    Closed --> Open: 失败率 > 阈值（滑动窗口内最小调用数达到）
    Open --> HalfOpen: 冷却时间 wait duration 到期
    HalfOpen --> Closed: 探测请求成功
    HalfOpen --> Open: 探测请求失败
    Closed --> Closed: 正常放行 + 统计窗口滚动
    note right of Closed
        正常态
        允许全部流量
        持续统计失败率
    end note
    note right of Open
        熔断态
        快速失败，不打下游
        计时器运行中
    end note
    note right of HalfOpen
        试探态
        只放少量探测请求
        成功则恢复
    end note
```

### 3.1 "recover smart" 体现在哪

- **慢启动（slow start）**：从 half-open 恢复到 closed 时，**不要立刻放全量**，而是逐步放量
  （每成功一次把并发上限放大一点），避免刚恢复就被二次打挂。
- **重试预算**：允许偶发失败重试，但限制重试占总流量的比例，防止"重试 × 熔断 = 雪崩"。
- **降级（fallback）**：熔断打开时返回**有意义的降级响应**（缓存数据、默认值、"服务暂不可用"），
  而不是裸 503。

### 3.2 关键参数（以 Resilience4j 为例）

| 参数 | 作用 | 经验值 |
|---|---|---|
| slidingWindowSize | 统计窗口大小（次数或时间） | 10～100 次调用 |
| minimumNumberOfCalls | 窗口内最少调用数，低于它不判定 | 避免"1 次失败就熔断" |
| failureRateThreshold | 失败率阈值 | 50% |
| slowCallRateThreshold | 慢调用率阈值 | 60% |
| waitDurationInOpenState | open 态持续时间 | 30s 起，配合退避 |
| permittedNumberOfCallsInHalfOpenState | half-open 允许的探测请求数 | 1～10 |
| automaticTransition | open → half-open 是否自动 | 生产环境建议开 |

---

## 4. 资源型熔断（网关主流）：Envoy 的实现

Envoy 官方文档把它叫 **Circuit breaking**，但语义是**资源上限**，共 5 类：

| 断路器 | 含义 | 溢出计数器 |
|---|---|---|
| **max_connections** | 到上游 cluster 的最大连接数（活跃 + draining 都算） | upstream_cx_overflow |
| **max_pending_requests** | 等待可用连接的**排队请求数**上限 | upstream_rq_pending_overflow |
| **max_requests** | 到上游的**在途请求数**上限 | upstream_rq_active_overflow |
| **max_retries** | 在途**重试数**上限 | upstream_rq_retry_overflow |
| **max_concurrent_connection_pools** | 并发连接池数上限 | upstream_cx_pool_overflow |

关键特性（均来自 Envoy 官方文档）：

- **默认开启**，默认值比较保守（例如每 cluster 1024 条连接）。
- **按 cluster + priority 维度**统计，不同 priority 可以配不同阈值。
- **所有 worker 线程共享额度**：阈值 500 时，worker1 已占 498，worker2 只能再开 2 条；
  由于实现是最终一致的，线程竞争时**可能略微超过阈值**。
- 触发时 router filter 会给响应加上 **x-envoy-overloaded** 头。
- 超限时**直接失败**（本地返回 503），不排队等待 —— 这就是 "fail fast"。
- 官方推荐：**优先用 retry budget**，而不是把重试并发硬压死。

> ⚠️ 注意语义差别：Envoy 的 max_pending_requests 是"**排队上限**"，
> 超过就直接拒绝；它**不是**"等一会儿再试"。想要"排队 + 超时"要另外配 timeout。

---

## 5. 平台现状对照

| 平台 | 熔断支持 | 具体形态 |
|---|---|---|
| **Envoy（原生）** | ✅ 内置，默认开启 | 5 类资源断路器（连接/排队/在途请求/重试/连接池），per-cluster + per-priority |
| **Envoy Gateway** | ✅ 声明式 | BackendTrafficPolicy.spec.circuitBreaker：maxConnections / maxPendingRequests / maxParallelRequests / maxParallelRetries / maxRequestsPerConnection / perEndpoint / retryBudget（默认均为 1024） |
| **Istio / ASM / Higress** | ⚠️ 走 **outlier detection**（摘除坏实例），而非全局三态熔断 | DestinationRule.outlierDetection：consecutive5xxErrors、consecutiveGatewayErrors、interval、baseEjectionTime、maxEjectionPercent、minHealthPercent |
| **Kong Gateway** | ❌ **无官方熔断插件**（Plugin Hub 142 个插件中无 circuit breaker） | 靠 rate-limiting（限流）+ retry（重试）+ Lua 插件自定义；也可在 upstream 前用 mesh |
| **GKE Gateway / Cloud Load Balancing** | ❌ **不支持** | 只能靠：后端服务**健康检查**（摘除坏实例）+ **超时** + **Cloud Armor 限流** |
| **应用侧** | ✅ | Resilience4j（Java）、Polly（.NET）、Hystrix（已停止演进）、Spring Cloud Gateway filter、Go 的 sony/gobreaker |

> 🔍 对本仓库的重点含义：**如果你在 GKE Gateway 上要"真熔断"，原生做不到**——
> 只能靠"健康检查摘除 + 超时 + 限流"拼出近似效果，或在前面加一层 Envoy / Higress，
> 或把熔断下沉到应用/mesh 里做。

---

## 6. 熔断 vs 限流 vs 超时 vs 重试 vs 健康检查

这五个最容易混：

| 机制 | 触发条件 | 作用维度 | 失败时行为 | 典型状态码 |
|---|---|---|---|---|
| **Rate Limit（限流）** | 请求**数量/速率**超阈值 | **客户端**（谁打太多） | 拒绝 | 429 + Retry-After |
| **Circuit Breaker（熔断）** | 下游**过载或失败率**超阈值 | **上游**（下游不行） | 快速失败 | 503（+ Retry-After） |
| **Timeout（超时）** | 等待**超过时长** | 单次请求 | 中断 | 504 |
| **Retry（重试）** | 失败后**再试** | 单次请求 | 放大流量 | 最终仍失败 |
| **Health Check（健康检查）** | 实例**不健康** | 单个实例 | 摘除实例 | —（透明） |
| **Load Balancing（负载均衡）** | 始终 | 实例选择 | 换实例 | —（透明） |

一句话记法：
**限流保护"我"，熔断保护"它"，超时兜住"这一次"，重试放大"机会"，健康检查换掉"坏节点"。**

---

## 7. 触发之后返回什么

| 场景 | 建议响应 | 原因 |
|---|---|---|
| 熔断打开（下游不健康） | **503 Service Unavailable** + Retry-After | 服务端问题；带 Retry-After 让客户端自己退避 |
| 限流命中 | **429 Too Many Requests** + Retry-After | 客户端问题（打太多） |
| 排队超时 / 无可用连接 | **503** 或 **504** | 视是否真的发出去过请求 |
| 熔断 + 降级 | **200 + 降级数据**（或业务约定的 206/业务码） | 有缓存/兜底时优先保住可用性 |

- **429 和 503 的语义区别要跟客户端讲清楚**：429 = "你太频繁"；503 = "我这边暂时不行"。
  客户端的重试策略完全不同。
- **一定要带 Retry-After**，否则客户端会用指数退避瞎猜。
- **别裸返回 503**：给结构化错误体（error code + message + request_id），
  否则客户端无法区分"该重试"和"该换路径"。

---

## 8. 阈值怎么定（容量公式）

**熔断阈值 = 上游能承受的并发量**，不是拍脑袋：

```text
单实例安全并发  ≈ CPU 核数 × 每核可处理并发（如 100～200）
cluster 总并发  = 实例数 × 单实例安全并发 × 安全系数(0.6～0.8)
max_connections ≈ cluster 总并发
max_requests    ≈ cluster 总并发 × (1 + 平均排队/在途系数)
max_retries     ≈ 总请求量的 5%～10%（或直接用 retry budget）
max_pending_requests ≈ 总并发的 10%～20%（排队是负担，不是好事）
```

要点：

- **多网关副本时，每个副本的额度是独立的**（Envoy 的额度在单个进程内共享 worker），
  所以真实总量 = 副本数 × 单副本阈值。
- **上游扩容后必须同步调大阈值**，否则扩容等于没扩（这是最常见的"限流配置没跟着扩容走"事故）。
- **重试必须单独限制**，否则一次超时风暴会通过重试把上游彻底打死。

---

## 9. 配置示例

### 9.1 Envoy（原生 xDS）

```yaml
clusters:
- name: upstream_service
  connect_timeout: 1s
  circuit_breakers:
    thresholds:
    - priority: DEFAULT
      max_connections: 1024
      max_pending_requests: 256
      max_requests: 1024
      max_retries: 64
```

### 9.2 Envoy Gateway（声明式）

```yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: BackendTrafficPolicy
metadata:
  name: cb-policy
spec:
  targetRefs:
  - group: gateway.networking.k8s.io
    kind: HTTPRoute
    name: my-route
  circuitBreaker:
    maxConnections: 1024
    maxPendingRequests: 256
    maxParallelRequests: 1024
    maxParallelRetries: 64
    maxRequestsPerConnection: 0   # 0 = 不限
    retryBudget:
      budgetPercent: 20           # 重试量占总请求量的比例上限
```

### 9.3 应用侧（Resilience4j 风格伪代码）

```java
CircuitBreaker cb = CircuitBreaker.ofDefaults();
cb.configurer()
  .failureRateThreshold(50)
  .slowCallRateThreshold(60)
  .slowCallDurationThreshold(Duration.ofSeconds(2))
  .waitDurationInOpenState(Duration.ofSeconds(30))
  .permittedNumberOfCallsInHalfOpenState(5)
  .slidingWindowSize(100)
  .minimumNumberOfCalls(20)
  .build();
```

---

## 10. 常见坑清单

1. **把 4xx 算进失败率** → 客户端参数写错就把整个上游熔断。失败率应只统计 5xx / 网络错误。
2. **重试放大** → 熔断 + 重试 + 客户端重试三层叠加，故障时流量放大几十倍。
   必须单独限制重试并发或用 retry budget。
3. **阈值拍脑袋** → 太小误熔（正常抖动就熔），太大失去保护意义。按容量公式算。
4. **扩容后没调阈值** → 新实例加上了，但网关仍然按老阈值限制，白扩。
5. **half-open 探测请求太多** → 探测流量本身把刚恢复的服务再次打挂。
6. **熔断后没有降级** → 客户端只看到 503，可用性白白损失。缓存/默认值该用就用。
7. **只熔断不配超时** → 请求挂在那里占着连接，熔断阈值根本不会触发（因为并发没涨到阈值）。
8. **把限流和熔断的阈值混用** → 客户端被打错 429/503，SDK 重试策略全乱。
9. **多网关副本各自熔断** → 全局实际保护阈值 = 副本数 × 单副本阈值，容易被低估。
10. **只记熔断不记指标** → 事后无法判断"熔断对不对"。必须监控溢出计数器和熔断状态变更。
11. **熔断打开时仍打上游做健康检查以外的动作**（如某些插件的探测流量）→ 违背 fail fast 初衷。

---

## 11. 可观测性：必须监控什么

| 信号 | 含义 |
|---|---|
| upstream_cx_overflow | 连接数溢出次数 |
| upstream_rq_pending_overflow | 排队溢出次数（说明上游已经扛不住） |
| upstream_rq_active_overflow | 在途请求溢出 |
| upstream_rq_retry_overflow | 重试溢出（重试在放大） |
| upstream_cx_pool_overflow | 连接池溢出 |
| x-envoy-overloaded 响应头 | 这次请求是被熔断挡掉的 |
| 熔断状态切换次数 | 频繁 open/closed 抖动 = 阈值不合理 |
| 熔断期间返回的 503 占比 | 客户端体验的直接指标 |

日志侧：把"是否被熔断"写进 access log（见 [logging.md](logging.md) 的字段清单），
并把熔断命中和 upstream_status 区分开——否则 503 归因会全错。

---

## 12. 什么时候不该用熔断

| 场景 | 更好的做法 |
|---|---|
| 客户端打太多 | 限流（429），不是熔断 |
| 上游只是偶发慢 | 超时 + 有限重试 + 退避，不要熔断 |
| 依赖返回错误结果给用户看（如查询接口） | 降级 / 缓存 / 兜底数据 |
| 需要"部分成功"语义 | 异步化、批量化，不要靠熔断 |
| 服务本身有全局锁/共享资源瓶颈 | 排队 + 限速（bulkhead），不是熔断 |

---

## 13. 关联文档

- [transform.md](transform.md) —— 报文转换
- [logging.md](logging.md) —— 网关日志（熔断命中的记录方式）
- [implementations-comparison.md](implementations-comparison.md) —— 各平台能力对照
- [../docs/Design.md](../docs/Design.md) —— 平台级网关设计（Kong 职责模型）
- [../kong/docs/API-Rate-Limiting.md](../kong/docs/API-Rate-Limiting.md) —— 限流实战（与熔断最容易混）
- [../kong/docs/kong-retry-and-describe.md](../kong/docs/kong-retry-and-describe.md) —— Kong 重试配置
- [../higress/Higress.md](../higress/Higress.md) —— Higress（Istio/Envoy 内核）能力
- [../no-gateway/gateway-safe-control.md](../no-gateway/gateway-safe-control.md) —— 无网关模式下的安全控制

## 14. 参考资料

- Envoy Circuit breaking（架构文档）：<https://www.envoyproxy.io/docs/envoy/latest/intro/arch_overview/upstream/circuit_breaking>
- Envoy Gateway API（CircuitBreaker / RetryBudget）：<https://gateway.envoyproxy.io/docs/api/extension_types/>
- Istio Outlier Detection：<https://istio.io/latest/docs/tasks/traffic-management/outlier-detection/>
- Google SRE Book · Handling Overload（重试预算、客户端节流）：<https://sre.google/sre-book/handling-overload/>
- Resilience4j CircuitBreaker：<https://resilience4j.readme.io/docs/circuitbreaker/>
- Polly（.NET 韧性库，含 CircuitBreaker 策略）：<https://www.pollydocs.org/strategies/circuit-breaker.html>
