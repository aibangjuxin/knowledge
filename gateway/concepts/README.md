# 网关核心概念：Transform / Logging / Circuit Breaker

> 本目录聚焦 API Gateway 的**基础能力**中容易被跳过、却最容易被误解的三项：
> **Transform（报文转换）**、**Logging（网关日志）**、**Circuit Breaker（熔断）**。

---

## 1. 为什么单独开这个目录

讲 API Gateway 时，大家通常熟悉的是 **Routing（路由）、Auth（鉴权）、Rate Limit（限流）**——
这三项都是"**拦**"或"**转**"的"动作型"能力，一说就懂。

但 **Transform**、**Logging**、**Circuit Breaker** 经常停在"听过、没细想"的状态：

| 能力 | 一句话 | 常见误解 |
|---|---|---|
| Routing | 决定**发给谁** | —— |
| Auth | 决定**让不让过** | —— |
| Rate Limit | 决定**能过多少** | —— |
| **Transform** | 决定**发成什么样** | 以为只是"改个 Header" → 实际包含报文体、协议级别的转换 |
| **Logging** | 决定**事后能查清什么** | 以为只是"打一行访问日志" → 实际包含访问/错误/审计/调试四类 |
| **Circuit Breaker** | 决定**下游不行时怎么办** | 以为就是 closed/open/half-open 三态 → 网关主流实现其实是"资源上限型"熔断 |

本目录把这三项讲透，并把概念**对齐到具体产品**（Kong / Higress / Envoy / Envoy Gateway / Gateway API / GKE Gateway）。

---

## 2. 各项能力的整体关系

```mermaid
flowchart LR
    C[Client] --> R[Routing<br/>路由]
    R --> A[Auth<br/>鉴权]
    A --> L[Rate Limit<br/>限流]
    L --> T[Transform<br/>转换]
    T --> CB[Circuit Breaker<br/>熔断]
    CB --> U[Upstream]
    U --> T2[Transform<br/>响应转换]
    T2 --> G[Logging<br/>日志]
    G --> OBS[Metrics / Traces / Audit]
```

- **前三项决定"放不放行"**，后三项决定"**放行之后变成什么样、下游挂了怎么办、留下什么痕迹**"。
- **Transform 会反过来影响 Routing**：改了 Host / Path / Header 后可能要**重新匹配路由**。
- **Circuit Breaker 与 Rate Limit 是一对镜像**：限流按"客户端"拦，熔断按"上游"断。
- **Logging 是唯一的"读"能力**：前面几项的效果，只能靠日志来验证。

---

## 3. 文档清单

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [transform.md](transform.md) | Transform 是什么、为什么需要、L0–L4 分层、在链路哪个阶段发生、重新路由机制、Body 转换的硬约束、操作原语、10 条常见坑 | 想知道"转换"到底包含什么、边界在哪 |
| [logging.md](logging.md) | 日志 vs 指标 vs 链路追踪的分工、网关日志四种类型、字段设计清单（含最小可行字段集）、各平台落地方式、采样与成本估算、安全合规红线、标准排障流程 | 想设计一套能用的网关日志 |
| [circuit-breaker.md](circuit-breaker.md) | Circuit Breaker 是什么、**网关熔断 vs 应用熔断是两套东西**、经典三态状态机、Envoy 5 类资源断路器、平台现状对照、与限流/超时/重试的区别、阈值容量公式、配置示例、11 条常见坑 | 想知道"熔断"在网关里到底指什么、阈值怎么定 |
| [implementations-comparison.md](implementations-comparison.md) | Kong / Higress / Envoy / Envoy Gateway / Gateway API / GKE Gateway / Apigee / NGINX 的 Transform + Logging + Circuit Breaker 能力对照、命名对照表、按需求反推的选型建议 | 在做技术选型、要查"某个平台到底能不能做" |

---

## 4. 30 秒速记

**Transform**
- 改报文：URL / Header / Query / Body / 协议。
- 分五层：L0 元数据 → L1 头部 → L2 消息体 → L3 协议 → L4 内容级。
- 改 Host/Path/Header → 可能需要**重新路由**。
- 改 Body → 必须**缓冲整个 body**，流式接口不可用，必须重算 Content-Length。

**Logging**
- 四类：访问日志、错误日志、**审计日志**、调试日志。
- 最小字段集：timestamp / request_id / method / path / status / latency(总+上游) / upstream_addr / client_ip / consumer_id / auth_result。
- 最重要两件事：**request_id 贯穿全链路**；**总耗时与上游耗时分开记**。
- 红线：**不落 body**、**屏蔽 Authorization/Cookie**、**审计日志独立存储**。

**Circuit Breaker**
- 网关里的熔断主要是**资源上限型**（连接/排队/在途请求/重试数），**没有 closed/open/half-open**；
  三态模型主要在应用侧（Resilience4j / Polly）。
- 一句话区分：**限流保护"我"，熔断保护"它"**（429 vs 503）。
- 触发即 **fail fast**：不排队、直接 503 + Retry-After。
- 阈值按容量算：**阈值 = 上游能承受的并发量**；扩容后必须同步调大。

---

## 5. 相关既有文档

- [../docs/Design.md](../docs/Design.md) —— 平台级网关设计（Kong 职责图里就有"认证鉴权 / 限流 / 日志 / 请求转换"）
- [../docs/current-q.md](../docs/current-q.md) —— 当前热点问题（GKE Gateway 配额与 URL Map 规模）
- [circuit-breaker.md](circuit-breaker.md) —— 熔断：定义、状态机、平台现状、阈值公式
- [../kong/docs/API-Rate-Limiting.md](../kong/docs/API-Rate-Limiting.md) —— 限流实战
- [../kong/docs/kong-auth.md](../kong/docs/kong-auth.md) —— 鉴权实战
- [../kong/docs/capture-kong-log.md](../kong/docs/capture-kong-log.md) —— Kong 日志采集实战
- [../kong/docs/kong-opentelemetry.md](../kong/docs/kong-opentelemetry.md) —— OTel：metrics / traces 的接入
- [../higress/Higress.md](../higress/Higress.md) —— Higress 插件目录（含 transformer / traffic-editor）
- [../../gcp/observability/logs/](../../gcp/observability/logs/) —— GCP Cloud Logging 实践
