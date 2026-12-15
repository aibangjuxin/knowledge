# 各平台 Transform / Logging 能力对照

> 配套文档：[transform.md](transform.md) ｜ [logging.md](logging.md) ｜ [circuit-breaker.md](circuit-breaker.md)
> 目的：把"能力模型"落到具体产品上——**同一个概念，不同产品的叫法、边界、限制都不一样。**

---

## 1. 总览对照表

| 平台 | Transform：头部/路径 | Transform：消息体 | Transform：协议 | 日志输出方式 | 日志可编程性 | 本仓库文档 |
|---|---|---|---|---|---|---|
| **Kong Gateway** | ✅ request-transformer / response-transformer（headers、paths、querystrings、body） | ✅ JSON / x-www-form-urlencoded / multipart；*-advanced 走 jq 表达式 | ✅ grpc-gateway、grpc-web、degraphql、kafka-upstream 等 | Nginx access log + 8 个日志插件（file/http/syslog/tcp/udp/kafka/loggly/solace） | ✅ Lua 插件、custom_fields_by_lua | [../kong/docs/](../kong/docs/) |
| **Higress（Istio + Envoy）** | ✅ traffic-editor（set/concat/copy/delete/rename + 条件） | ✅ transformer（remove/rename/replace/add/append/map/dedupe），支持 body→header 映射 | ✅ ai-transformer、jsonrpc-converter、de-graphql 等 Wasm 插件 | Envoy access log + Wasm 插件事件 | ✅ Wasm 插件可完全自定义 | [../higress/Higress.md](../higress/Higress.md) |
| **Envoy（原生）** | ✅ Header Mutation filter、Router | ✅ Transform filter（headers_mutations + body_transformation json_format MERGE + 替换格式串） | ✅ grpc_json_transcoder 等 | access log（自定义 format / JSON formatter）、Tap 抓包 | ✅ 最高（xDS 全可配） | — |
| **Envoy Gateway** | ✅ 声明式（URLRewrite / HeaderModifier 类资源） | ⚠️ 随版本演进，body 改写需查对应版本文档 | ⚠️ 同上 | ✅ 复用 Envoy access log | ✅ CRD 声明式 | — |
| **Gateway API 标准** | ✅ URLRewrite、RequestHeaderModifier、ResponseHeaderModifier | ❌ **标准内不支持 body 改写**（只能靠 ExtensionRef 扩展开源插件） | ❌ | ❌ 标准不定义，靠实现方 | ❌ | [../no-gateway/](../no-gateway/) |
| **GKE Gateway（Cloud LB）** | ✅ URL Map：path 前缀重写 + 请求/响应头增删 | ❌ 不支持 | ❌ | ✅ Cloud Logging（LB 日志） | ⚠️ 字段固定 | [../docs/gke-gateway-quota.md](../docs/gke-gateway-quota.md) |
| **Apigee** | ✅ AssignMessage 策略 | ✅ XML ↔ JSON 双向 | ✅ 依赖 flow 配置 | ✅ 分析 + 审计日志 | ✅ Java 脚本 | — |
| **NGINX / Ingress** | ✅ rewrite / proxy_set_header | ❌（需 Lua / njs） | ❌ | ✅ access log | ⚠️ 有限 | [../../webservice/nginx/](../../webservice/nginx/) |

---

## 2. 三个最容易踩的"能力天花板"

### 2.1 Gateway API / GKE Gateway：只能改头和路径

Gateway API 的 HTTPRoute filter 只有：

```text
RequestHeaderModifier / ResponseHeaderModifier
URLRewrite / RequestRedirect / RequestMirror
ExtensionRef（扩展点，指向厂商自定义实现）
```

**没有 body 改写。** 如果你的需求里有"在网关改 JSON 字段"，
那么 GKE Gateway（数据面是 Cloud Load Balancing）**原生做不了**，可选路径：

1. 前面加一层 Envoy / Higress / Kong；
2. 用 mesh（Istio Ambient / ASM）做；
3. 把改写逻辑推到业务侧（BFF / API Server）。

### 2.2 Envoy Gateway：版本敏感

Envoy Gateway 把 Envoy 能力用 CRD 包了一层，但**并非所有 Envoy filter 都有对应 CRD**。
body 改写、复杂 Lua/Wasm 这类能力，需要查**目标版本的官方文档**确认是否已支持，
不要凭印象假设"Envoy 支持 = Envoy Gateway 支持"。

### 2.3 声明式网关 vs 编程式网关

| | 声明式（Gateway API / K8s CRD） | 编程式（Kong 插件 / Envoy xDS / Lua） |
|---|---|---|
| 优势 | 生态统一、可移植、GitOps 友好 | 能力上限高、定制自由 |
| 代价 | 能力受限于标准 + 厂商实现 | 平台锁定、升级维护成本高 |

> 本仓库 [../no-gateway/version-control/](../no-gateway/version-control/) 那套"版本控制 + 平滑切换"思路，
> 之所以能成立，正是因为**声明式配置可被 Git 管理**——这是选型时值得优先考虑的非功能属性。

---

## 3. 命名对照（同一个东西，不同产品不同叫法）

| 通用概念 | Kong | Higress | Envoy | Gateway API |
|---|---|---|---|---|
| 请求头改写 | request-transformer | traffic-editor / transformer | Header Mutation | RequestHeaderModifier |
| 响应头改写 | response-transformer | transformer（respRules） | Header Mutation | ResponseHeaderModifier |
| JSON 字段改写 | request-transformer（body）/ jq | transformer（body） | Transform filter（body_transformation） | ❌ |
| 路径改写 | Route.strip_path / route-transformer | transformer / traffic-editor | Router（prefix_rewrite 等） | URLRewrite |
| 基于 body 的路由 | 需自定义插件 | ✅ transformer（mapSource: body） | 需 ext_proc / Lua | ❌ |
| 访问日志 | Nginx access log / file-log 等 | Envoy access log | access log | 由实现方决定 |
| 日志后端 | http-log / kafka-log / syslog… | 同 Envoy | access log sink | — |
| 链路追踪 | opentelemetry 插件 | OTel 集成 | OTel tracer | — |

---

## 4. 选型建议（按需求反推）

| 需求 | 推荐 | 理由 |
|---|---|---|
| 只需要路由 + 头改写 + 限流 | GKE Gateway / Cloud LB | 零运维、与 GCP 原生集成 |
| 需要改 JSON body | Kong / Higress / Envoy | 标准 Gateway API 做不到 |
| 需要 GraphQL / gRPC 协议转换 | Kong（grpc-web、degraphql）或 Envoy transcoder | 成熟插件 |
| 需要按 body 字段路由 | Higress（现成能力）或自研 Envoy ext_proc | 现成方案少 |
| 需要强审计（谁改了配置） | Kong / Apigee / 云厂商托管网关 | 控制面有审计事件流 |
| 需要多云 + GitOps | Envoy Gateway / Higress | 声明式、GitOps 友好 |
| 已经在 GCP 且只缺 body 改写 | 前置 Envoy / Higress，或把改写下沉到业务侧 | 别硬改 LB |

---

## 5. Circuit Breaker / 韧性能力对照

| 平台 | 熔断形态 | 三态状态机 | 异常实例摘除 | 重试预算 | 备注 |
|---|---|---|---|---|---|
| **Envoy（原生）** | ✅ 5 类资源断路器（连接/排队/在途/重试/连接池），per-cluster + per-priority，默认开启 | ❌ | ✅ outlier detection | ✅ 官方推荐 | 触发时响应带 x-envoy-overloaded 头 |
| **Envoy Gateway** | ✅ BackendTrafficPolicy.spec.circuitBreaker（maxConnections / maxPendingRequests / maxParallelRequests / maxParallelRetries / maxRequestsPerConnection / perEndpoint，默认 1024） | ❌ | ✅ | ✅ retryBudget（按百分比限制重试量，优先级高于 maxParallelRetries） | 未配置时也启用默认阈值 |
| **Istio / ASM / Higress** | ⚠️ 主要是连接池上限 | ❌ | ✅ DestinationRule.outlierDetection（consecutive5xxErrors / baseEjectionTime / maxEjectionPercent / minHealthPercent） | ✅ retry 注解可配 | 走的是"摘坏实例"路线，不是全局熔断 |
| **Kong Gateway** | ❌ 无官方熔断插件 | ❌ | ❌ | ❌ | 靠 rate-limiting + retry + Lua 自定义 |
| **GKE Gateway / Cloud Load Balancing** | ❌ | ❌ | ⚠️ 仅后端服务**健康检查**摘除 | ❌ | 配 Cloud Armor 限流 + 后端超时 |
| **应用侧库** | ✅ Resilience4j / Polly / Hystrix / gobreaker | ✅ closed/open/half-open | ❌ | 部分支持 | 真正的三态熔断在这里 |

> 详细的熔断概念、阈值公式与踩坑清单见 [circuit-breaker.md](circuit-breaker.md)。

---

## 6. 参考资料

- Kong Plugin Hub：<https://developer.konghq.com/plugins/>
- Envoy Transform filter：<https://www.envoyproxy.io/docs/envoy/latest/configuration/http/http_filters/transform_filter>
- Envoy Circuit breaking：<https://www.envoyproxy.io/docs/envoy/latest/intro/arch_overview/upstream/circuit_breaking>
- Envoy Gateway 扩展类型（含 CircuitBreaker / RetryBudget）：<https://gateway.envoyproxy.io/docs/api/extension_types/>
- Higress 插件仓库（transformer / traffic-editor）：<https://github.com/alibaba/higress/tree/main/plugins/wasm-go/extensions>
- Gateway API HTTPRoute filters：<https://gateway-api.sigs.k8s.io/reference/spec/#gateway.networking.k8s.io/v1.HTTPRouteFilter>
