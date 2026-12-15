# Transform（报文转换）概念详解

> 定位：API Gateway 五大基础能力之一 —— **Routing / Auth / Rate Limit / Transform / Logging**
> 本文回答一个问题：**"Transform" 到底指什么？为什么各大网关都把它单列成一类能力？**

---

## 1. 一句话定义

> **Transform（转换 / 改写）= 网关在转发前后，对请求或响应报文做"结构化改写"的能力。**

它不是"转发"（Routing）、不是"鉴权"（Auth）、也不是"限流"（Rate Limit），
而是**改报文本身**：改 URL、改 Header、改 Query、改 Body、改协议、改格式。

最朴素的一句话：**Routing 决定"发给谁"，Transform 决定"发成什么样"。**

---

## 2. 为什么需要 Transform：四个真实动机

| 动机 | 场景 | 例子 |
|---|---|---|
| **① 契约屏蔽（解耦）** | 后端换了实现/字段，前端不想改 | 后端把 user_name 改成 username，网关侧改写，出参仍是 user_name |
| **② 协议适配** | 北向一种协议，南向另一种 | OpenAPI/JSON 转 gRPC；GraphQL 转 REST；HTTP 转 Kafka 消息 |
| **③ 安全与合规** | 敏感信息不能出网关 | 出站前删掉 idCard；入站前剥掉 Authorization 再转给内部服务 |
| **④ 上下文注入 / 路由增强** | 网关是唯一的全局入口 | 注入 X-Tenant-Id；把 body 里的字段提取到 Header，从而支持"按 body 路由" |

> ⚠️ 注意第 ④ 条：**Transform 和 Routing 会互相影响**——改了 Host/Path/Header 后，
> 路由匹配结果可能变化，这就是后文要讲的"重新路由（reroute / clear route cache）"。

---

## 3. Transform 的分层（L0 → L4）

按"改动的深度"从浅到深排列，这一层划分是理解各家网关能力边界的关键：

```mermaid
flowchart TD
    L0["L0 元数据改写<br/>Host / Path / Query / Method / Scheme"]
    L1["L1 头部改写<br/>add / remove / rename / replace"]
    L2["L2 消息体改写<br/>JSON 字段增删改查 / 字段映射 / 格式转换"]
    L3["L3 协议转换<br/>REST↔gRPC / GraphQL↔REST / HTTP↔Kafka"]
    L4["L4 内容级转换<br/>AI prompt 改写 / 语义脱敏 / 模型名映射"]
    L0 --> L1 --> L2 --> L3 --> L4
    style L0 fill:#e8f5e9
    style L1 fill:#e8f5e9
    style L2 fill:#fff8e1
    style L3 fill:#fff8e1
    style L4 fill:#ffebee
```

| 层级 | 能改什么 | 典型实现 | 性能影响 |
|---|---|---|---|
| **L0** 元数据 | 请求行相关：Host、Path 前缀、Query、Method、Scheme | Kong strip_path / preserve_host；URL Map urlRewrite；Gateway API URLRewrite | 几乎为零 |
| **L1** 头部 | Header 增删改、Host 改写、响应头改写 | Kong request-transformer；Gateway API RequestHeaderModifier | 极低 |
| **L2** 消息体 | JSON 字段增删改、字段映射、值改写、格式转换 | Kong request-transformer（body）/ jq；Higress transformer；Envoy transform filter | **需要缓冲 body**，内存与延迟上升 |
| **L3** 协议 | 协议形态整体转换 | gRPC-Web、DeGraphQL、Envoy grpc-json transcoder；ESPv2 transcoding | 最高，链路整体重写 |
| **L4** 内容级 | 语义层改写 | Kong ai-request-transformer；Higress ai-transformer | 最高，且引入外部模型依赖 |

**经验法则：L0/L1 是"网关的日常"，L2 是"谨慎使用"，L3/L4 是"另起一个网关"。**

---

## 4. Transform 发生在请求链路的哪一段

这是最容易踩坑的地方。Transform 不是"转发前改一下、转发后改一下"这么简单，它有两个方向 × 两个时机：

```mermaid
flowchart LR
    C[Client] -->|① 请求进入| P1[Pre-Routing<br/>路由匹配前]
    P1 -->|② 路由决策| P2[Post-Routing<br/>路由确定后]
    P2 -->|③ 转发| UP[Upstream]
    UP -->|④ 响应返回| P3[Response Phase]
    P3 --> C
    P1 -.->|"改了 Host/Path/Header<br/>→ 需要重新匹配路由"| R1{{"reroute?"}}
    R1 -.-> P1
```

### 4.1 请求方向

| 时机 | 作用 | 说明 |
|---|---|---|
| **Pre-Routing（路由前）** | 决定"这次请求要去哪" | body 提取到 header、注入租户标识、剥掉内部 header |
| **Post-Routing（路由后）** | 决定"这次请求长什么样" | 把北向路径改写成南向路径、加签（AWS SigV4）、改写 body |

### 4.2 ★ 关键机制：改完要不要重新路由？

- 改了 **Host / Path / Header** → **可能要重新匹配路由**。
  - Envoy：clear_route_cache（Transform filter 文档明确提到 "refresh the routes accordingly"）。
  - Higress transformer 插件有 reroute 开关，默认 true。
  - Kong：路由在 access 阶段先于插件执行，改 Host/Path 的插件（如 route-transformer-advanced）本身就是"改路由"，不是"改完再路由"。
- 改了 **Body** → **不影响路由匹配**（除非网关支持基于 body 的路由，如 Higress 通过 map 把 body 字段提取到 header 后再匹配）。

> 💡 实践建议：**把"决定去哪"的改写（Host/Path/Header）和"改内容"的改写（Body）分开配置**，
> 前者放在路由前、后者放在路由后，行为可预测性最高。

### 4.3 Body 转换的硬约束

一旦要改 body，网关必须**完整缓冲请求体**，随之而来：

| 约束 | 影响 |
|---|---|
| **必须能解析 content-type** | 非 JSON/XML 的二进制、protobuf、multipart 通常只能"整体透传"或"整体替换"，不能字段级改写 |
| **流式请求不可用** | SSE / gRPC streaming / chunked 大文件上传，改写会破坏流式语义或耗尽内存 |
| **Content-Length 必须重算** | 不重算 → 上游截断或挂起；这是最常见的"改完 body 就 400/502"的原因 |
| **压缩体需要先解压** | Content-Encoding: gzip 时，字段级改写前必须解压、再改、再决定是否重新压缩 |
| **HMAC 签名会失效** | 客户端对 body 签名，网关改写后签名不匹配 → 必须在网关侧重签（Kong aws-request-signing） |
| **缓存 / ETag 失效** | 改写后的 body 与 ETag、If-None-Match 不再一致 |

---

## 5. 各家网关的 Transform 能力对比

> 详细配置见 [implementations-comparison.md](implementations-comparison.md)。

| 平台 | L0/L1 | L2 消息体 | 特色 |
|---|---|---|---|
| **Kong Gateway** | request-transformer / response-transformer（headers / paths / querystrings / body） | ✅ 支持 JSON、form、multipart；*-advanced 变体用 jq 表达式 | 插件生态最全；request-transformer 的 PRIORITY=801（access 阶段） |
| **Higress** | traffic-editor（set/concat/copy/delete/rename + 条件） | ✅ transformer 插件：remove/rename/replace/add/append/map/dedupe | 支持 mapSource: body → **基于 Body 路由**；reroute 默认开启 |
| **Envoy / Envoy Gateway** | Header Mutation、Router | ✅ Transform filter：headers_mutations + body_transformation（json_format MERGE）+ 替换格式串 %REQUEST_BODY(model)% | 能力最强但最底层，要自己写 xDS |
| **Gateway API / GKE Gateway** | ✅ URLRewrite / RequestHeaderModifier / ResponseHeaderModifier | ❌ **不支持 body 改写** | 声明式、厂商中立，但能力天花板低 |
| **Google Cloud Load Balancing** | ✅ URL Map：path 前缀重写 + 请求/响应头增删 | ❌ 不支持 | GKE Gateway 的实际数据面就是它 |
| **Apigee** | ✅ AssignMessage 策略 | ✅ XML/JSON 双向 | 成熟的企业级 API 管理 |

---

## 6. Transform 的操作原语（各家基本通用）

| 操作 | 语义 | 典型用途 |
|---|---|---|
| add | key 不存在才添加 | 注入默认租户、注入 trace id |
| replace | key 存在则替换，不存在则等价于 add | 覆盖 client 传来的版本号 |
| remove | 删除 | 剥离 X-Internal-*、剥离敏感字段 |
| rename | 改名并移动值 | 字段契约适配 |
| append | 追加（数组或字符串拼接） | 收集多来源的标签 |
| map | 把 A 处的值映射到 B 处（源保留） | **body 字段 → header**（实现按 body 路由） |
| dedupe | 去重（保留首个/末个/全部唯一） | 多值 header 去重 |
| set / concat / copy | Higress traffic-editor 的命令式写法 | 条件化改写（equals / prefix 条件） |

---

## 7. 常见坑清单（实战踩过的都记在这）

1. **改 body 后忘了更新 Content-Length** → 上游截断 / 超时。
2. **改 body 后忘了改 Content-Type** → 上游按旧类型解析失败。
3. **流式接口（SSE / 大文件上传）开了 body 改写** → 内存暴涨或流式语义破坏。
4. **在网关改写后，客户端的 Content-MD5 / 签名 / ETag 全部失效** → 要么关掉改写，要么网关侧重签。
5. **把 PII 写进 transform 的配置或日志** → 敏感信息落盘；Authorization / Cookie 必须脱敏。
6. **在网关里做业务语义转换**（字段换算、状态映射）→ 后端和网关两处逻辑，**双份维护**，应放到业务侧或 BFF。
7. **transform 与 OpenAPI 契约不一致** → 契约校验插件（Kong oas-validation）直接拒流量。
8. **改写 Host 后忘了同步 SNI / TLS 校验** → mTLS 场景握手失败。
9. **改写 Path 后忘了同步鉴权规则的路径匹配** → 鉴权按旧路径算，出现越权。
10. **把"改 Header"和"改路由"混在一个插件里** → 行为不可预测，出问题极难定位。

---

## 8. 什么时候**不该**在网关做 Transform

| 场景 | 更好的位置 |
|---|---|
| 业务字段换算、状态机映射 | 后端服务 / BFF |
| 需要 DB 查询才能决定路由 | 业务侧；网关做不了有状态决策 |
| 复杂协议转换（gRPC ↔ 内部 RPC） | 服务网格（Istio / Ambient）或独立 ESB |
| 大批量 body 加工 | 异步管道 / 消息队列消费者 |

> 网关做 Transform 的**甜蜜区**是：**跨团队、跨系统的"契约适配层"**——
> 一次性把 N 个上游的差异吸收掉，让所有客户端看到统一契约。

---

## 9. 关联文档

- [logging.md](logging.md) —— 另一项常被并列讨论的能力（可观测性）
- [implementations-comparison.md](implementations-comparison.md) —— 各平台 Transform / Logging 能力对照表
- [../docs/Design.md](../docs/Design.md) —— 平台级网关设计（Kong 职责图：认证鉴权 / 限流 / 日志 / 请求转换）
- [../kong/docs/route.md](../kong/docs/route.md) —— Kong Route / Service 与路径改写
- [../higress/Higress.md](../higress/Higress.md) —— Higress 插件目录（含 transformer / traffic-editor）

## 10. 参考资料

- Envoy Transform filter：<https://www.envoyproxy.io/docs/envoy/latest/configuration/http/http_filters/transform_filter>
- Kong Plugin Hub（Transformations / Logging 分类）：<https://developer.konghq.com/plugins/>
- Higress transformer 插件：<https://github.com/alibaba/higress/tree/main/plugins/wasm-go/extensions/transformer>
- Higress traffic-editor 插件：<https://github.com/alibaba/higress/tree/main/plugins/wasm-go/extensions/traffic-editor>
