# Logging（网关日志）概念详解

> 定位：API Gateway 五大基础能力之一 —— **Routing / Auth / Rate Limit / Transform / Logging**
> 本文回答：**"Logging" 在网关语境下到底包含什么？怎么设计字段？怎么落地？什么时候用日志而不是指标或链路追踪？**

---

## 1. 一句话定义

> **Logging（网关日志）= 网关对"每一个经过它的请求"所发生事情的结构化记录。**

它是 API Gateway **五大能力里唯一的"读"能力**（Routing / Auth / Rate Limit / Transform 都是"改"或"拦"），
也是唯一能回答下面这类问题的地方：

- 这次 5xx 是**网关自己产生的**，还是**上游返回的**？
- 哪个客户端在凌晨 3 点打爆了限流？
- 某个 user 的请求**有没有经过鉴权**？鉴权结果是什么？
- 从**入口到出口**总共花了多久？其中多少花在上游？
- 这次请求**有没有被改写**（Transform）？改前改后长什么样？

> 网关是链路上**唯一同时看到"客户端视角"和"上游视角"的点**——
> 这就是网关日志不可替代的原因。

---

## 2. 先分清：Logs / Metrics / Traces

这是最常被混淆的三件事，三者解决不同问题：

| | Logs（日志） | Metrics（指标） | Traces（链路追踪） |
|---|---|---|---|
| **形态** | 离散事件，一行/一条记录 | 数值时间序列，可聚合 | 一次请求的调用链 span |
| **回答** | "**这一次**具体发生了什么" | "整体**趋势**如何、现在正常吗" | "这次请求在**各环节**耗时分布" |
| **成本** | 高（存储量大） | 低 | 中（采样后可控） |
| **典型问题** | 这次请求为什么 403？ | QPS / 错误率 / 延迟 P99 | 下游是数据库慢还是网络慢 |
| **网关典型实现** | access log、file-log、http-log、syslog | Prometheus 插件、OTel metrics | OTel 插件、propagate trace header |

**实践分工**：

- 日常值班看 **Metrics**（大盘告警：5xx 率、P99、QPS）。
- 告警 triggered 后用 **Trace** 定位"是哪一跳慢"。
- 需要"这次具体发生了什么 / 哪个客户端干的" → 查 **Logs**。
- 三者用 **同一个 trace id / request id** 串起来，才能互相跳转。

---

## 3. 网关日志的四种类型

```mermaid
flowchart TD
    subgraph L["网关日志的四种类型"]
        A["① 访问日志 Access Log<br/>每个请求一行：谁/何时/到哪/结果/耗时"]
        B["② 错误日志 Error Log<br/>网关自身异常、插件报错、上游连接失败"]
        C["③ 事件/审计日志 Audit Log<br/>配置变更、鉴权决策、限流命中、密钥操作"]
        D["④ 调试日志 Debug Log<br/>排障用，插件级 trace，默认关闭"]
    end
    A --> E["日志后端<br/>ELK / Loki / Cloud Logging / Splunk"]
    B --> E
    C --> F["审计存储<br/>不可篡改 / 长保留"]
    D --> G["临时排障<br/>高开销，禁止常开"]
```

| 类型 | 谁写 | 生命周期 | 关键要求 |
|---|---|---|---|
| **① 访问日志** | 网关数据面，每个请求 | 短期（7～30 天） | **高吞吐、低成本**；结构化；带 request id |
| **② 错误日志** | 网关自身 | 短期 | 区分"网关错"和"上游错" |
| **③ 审计日志** | 控制面 + 插件事件 | **长期（1 年以上）** | **不可删、不可改**；谁在什么时候改了配置 / 用了哪个 key |
| **④ 调试日志** | 插件 / Lua | 临时 | **默认关闭**，按需按路由打开，有性能代价 |

> ⚠️ 混淆点：**审计日志 ≠ 访问日志**。访问日志回答"请求怎么样"，审计日志回答"**谁动了系统**"。
> 平台方（API 平台）对外承诺"可审计"时，指的是第 ③ 类。

---

## 4. 字段设计：网关访问日志该记什么

### 4.1 推荐字段清单

| 类别 | 字段 | 用途 |
|---|---|---|
| **标识** | request_id / trace_id | 串联网关日志、上游日志、业务日志；**最重要字段** |
| **请求** | method、path、query、host、scheme、protocol(HTTP 版本)、user_agent、referer | 定位与归因 |
| **客户端** | client_ip、consumer_id / api_key_id、client_cert_subject | 谁发起的 |
| **路由** | route_id / service_id、matched_rule、upstream_service、upstream_addr | 走了哪条路 |
| **鉴权** | auth_method、auth_result(ok/fail)、auth_reason、principal(用户/租户) | 安全审计、401/403 归因 |
| **限流** | rate_limit_hit、limit_bucket、retry_after | 429 归因 |
| **响应** | status、bytes_sent、request_length | 基本面 |
| **耗时** | request_time（总）、upstream_connect_time、upstream_header_time、upstream_response_time | **区分"网关慢"还是"上游慢"** |
| **变换** | transform_applied、body_bytes_in/out | 是否发生了 Transform |
| **TLS/网络** | tls_version、cipher、region、trace_context | 安全与合规 |
| **错误** | error_type、error_message、upstream_status | 错误归因 |

### 4.2 最小可行字段集（预算紧张时）

```text
timestamp | request_id | method | path | status | latency_ms | upstream_addr | client_ip | consumer_id | auth_result
```

这 10 个字段能覆盖 80% 的排障场景。**request_id 和 latency（分总 / 上游）不可省。**

### 4.3 为什么"总耗时"必须拆成两段

```text
request_time = 客户端 → 网关（网络 + TLS + 排队 + 插件）
             + 网关 → 上游（连接 + 首字节 + 传输）
             + 网关 → 客户端（回传）
```

- 只记 request_time → 看到 3s，不知道是网关插件慢还是上游慢。
- 记 upstream_response_time 与 request_time 之差 → 差值大 = 网关侧慢（插件 / 转换 / 缓冲），
  两者都大 = 上游慢。**这一个差值能砍掉一半的排障时间。**

---

## 5. 落地方式：各平台怎么记日志

| 平台 | 机制 | 特点 |
|---|---|---|
| **Kong Gateway** | ① Nginx access log（kong.conf 里 nginx_http_log_format 自定义格式）② 独立日志插件：file-log / http-log / syslog / tcp-log / udp-log / kafka-log / loggly / solace-log | 日志插件跑在 **log 阶段**（file-log 的 PRIORITY=9），异步写；支持 custom_fields_by_lua 追加自定义字段 |
| **Envoy** | access log（可自定义 format / JSON formatter）+ Tap filter（抓包）+ %REQ(...) 等命令 | 能力最细，日志格式完全自定义 |
| **Higress** | 复用 Envoy access log；插件事件走独立通道 | 与 Istio 生态一致 |
| **Google Cloud** | Cloud Logging：LB 日志（Cloud Load Balancing）、GKE 日志（容器 stdout/stderr）、Cloud Armor 日志 | 与 GCP 原生集成，检索体验好，注意配额与分账 |
| **Konnect / Enterprise** | 平台化收集 + 分析看板 | 免运维，但注意数据出境与合规 |

Kong 日志插件对照（名字均为 Kong Plugin Hub 官方插件）：

| 插件 | 落地位置 | 适用场景 |
|---|---|---|
| file-log | 本地文件（JSON Lines） | 采集 agent 往中央日志系统推 |
| http-log | HTTP 端点 | 已有日志接收服务 |
| syslog / tcp-log / udp-log | 传统日志协议 | 对接 rsyslog、Splunk HEC 兼容端 |
| kafka-log | Kafka topic | 大流量、异步、可回放 |

---

## 6. 采样与成本

网关日志是**最容易把成本做爆**的一项（全量 access log 的量级 = QPS × 每天秒数 × 事件数）。

| 策略 | 做法 | 适用 |
|---|---|---|
| **全量** | 每个请求都记 | 低流量核心系统、审计要求高 |
| **错误优先采样** | 5xx / 4xx / 限流命中全记，其余按比例 | **大多数生产环境的推荐起点** |
| **慢请求采样** | 超过 P99 阈值的请求全记 | 性能问题排查 |
| **按消费者采样** | 重要客户全记，长尾客户按比例 | 多租户平台 |
| **尾部采样（tail-based）** | 先全量进内存缓冲，按规则决定是否落盘 | 保留"异常链路全量"能力，成本可控 |

**估算公式**（用于容量规划）：

```text
日日志条数 ≈ QPS × 86400 × (1 + 放大系数)
日存储量 ≈ 日日志条数 × 单条字节数 × 副本数 × 保留天数
```

- 单条 JSON 日志典型 **300 B ~ 1 KB**；带 body 的日志轻易到 **10 KB+**。
- **不要把 request / response body 默认落盘**——那是日志成本与合规风险的双重炸弹。

---

## 7. 安全与合规（网关日志最容易踩的红线）

| 风险 | 处理 |
|---|---|
| **Authorization / Cookie / Token 泄漏** | 默认屏蔽，或只保留前 4 位（形如 Bearer abcd****） |
| **PII（手机号 / 身份证 / 地址）** | 字段级脱敏；日志管道侧再做一次兜底正则 |
| **body 落盘** | 默认不记；确需记录时白名单字段 + 单独存储 + 加密 |
| **日志注入** | 对 client 提供的字段（UA、path、header）做转义，防止伪造日志行 |
| **审计日志被篡改** | 审计日志走独立存储（WORM / 只追加），与普通日志分权 |
| **保留期过长** | 按日志类型分级设定保留期，过期自动删除 |
| **跨项目 / 跨账号共享** | GCP 有独立的日志共享策略与配额限制，需单独评估 |

> 参考本仓库 [../../gcp/observability/logs/](../../gcp/observability/logs/) 下的 Cloud Logging 实践（配额、过滤、跨项目共享、Splunk 对接）。

---

## 8. 日志如何驱动排障：一个标准流程

```mermaid
flowchart TD
    A["告警：5xx 率上升"] --> B["看 Metrics<br/>确认是 5xx 还是 4xx、哪个上游"]
    B --> C["用 trace_id 拉 Trace<br/>看是哪一跳慢 / 错"]
    C --> D["用 request_id 拉 Access Log<br/>看请求全貌字段"]
    D --> E{"错误归因"}
    E -->|"无 upstream_status"| F["网关自身错误<br/>看 error log / 插件配置"]
    E -->|"有 upstream_status 且非 2xx"| G["上游错误<br/>转上游团队"]
    E -->|"4xx 且 auth_result=fail"| H["鉴权 / 授权问题<br/>查客户端凭证"]
    E -->|"429"| I["限流命中<br/>查限流策略与配额"]
    E -->|"200 但耗时高"| J["慢请求<br/>看 upstream_response_time 拆分"]
```

**关键前提：request_id 必须贯穿全链路。**

- 客户端带来的 request id（X-Request-Id）→ 网关沿用，不要覆盖；
- 网关自己生成时，要**下发到上游请求头**，并写进 access log；
- 上游服务回传的 id 与网关 id 的映射关系要能被检索。

---

## 9. 常见坑清单

1. **没有 request_id**，只能用"时间 + path + IP"猜 → 排障效率差 10 倍。
2. **只记总耗时，不记上游耗时** → 不知道慢在哪。
3. **记了 body** → 成本爆炸 + 合规事故。
4. **把 5xx 不区分"网关生成"和"上游返回"** → 归因全靠猜。
5. **时区不统一**（UTC vs 本地）→ 跨系统对不上时间线。
6. **日志格式与解析器不匹配**（改了格式没改 pipeline）→ 字段被解析成 null。
7. **采样策略没有覆盖错误路径** → 最需要日志的时候恰好没日志。
8. **调试日志常年开着** → 性能与磁盘双重损失。
9. **鉴权失败的请求没记审计日志** → 安全事件无法追溯。
10. **限流命中没记 consumer** → 无法定位"是谁打爆的"。

---

## 10. 关联文档

- [transform.md](transform.md) —— 另一项常被并列讨论的能力（报文改写）
- [implementations-comparison.md](implementations-comparison.md) —— 各平台 Transform / Logging 能力对照表
- [../kong/docs/capture-kong-log.md](../kong/docs/capture-kong-log.md) —— Kong 日志采集实战
- [../kong/docs/kong-opentelemetry.md](../kong/docs/kong-opentelemetry.md) —— Kong 与 OpenTelemetry（metrics / traces）
- [../kong/docs/kong-log-vault-lua.md](../kong/docs/kong-log-vault-lua.md) —— Kong 日志相关 Lua 脚本
- [../../gcp/observability/logs/](../../gcp/observability/logs/) —— GCP Cloud Logging 实践（配额、过滤、共享）

## 11. 参考资料

- Kong Plugin Hub（Logging 分类）：<https://developer.konghq.com/plugins/>
- Kong 插件日志阶段实现（file-log，PRIORITY=9）：<https://github.com/Kong/kong/blob/master/kong/plugins/file-log/handler.lua>
- Kong access log 格式模板（kong_log_format）：<https://github.com/Kong/kong/blob/master/kong/templates/nginx_kong.lua>
- Envoy access log 文档：<https://www.envoyproxy.io/docs/envoy/latest/configuration/observability/access_log/usage>
