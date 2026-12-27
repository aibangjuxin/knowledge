# CORS 深度解析：从 UI/API 域名拓扑到 Nginx 全链路授信配置

> **文档版本**: 1.0.0
> **更新日期**: 2026-05-12
> **场景**: UI (www.aibang.com) 与 API (api.aibang.com / www.clienta.com) 跨域，链路 Browser → GCP LB/TLS → Nginx → Squid → Kong DP → Runtime
> **关联文档**: [Access-Control-Allow-Origin.md](Access-Control-Allow-Origin.md)、[nginx-header.md](nginx-header.md)、[cross-nginx-header.md](file:///Users/lex/git/knowledge/safe/cross-site/cross-nginx-header.md)、[samesite-deep-dive.md](file:///Users/lex/git/knowledge/safe/cross-site/samesite-deep-dive.md)
> **统一入口**: [cors-unified-guide.md](cors-unified-guide.md)（场景 → 定位 → Nginx 白名单配置 的单一手册；本文为其原理与模板详版）
> **配套文件**: [nginx-cors-snippet.conf](nginx-cors-snippet.conf)（可直接落地的 Nginx 配置）、[cors-preflight-check.sh](cors-preflight-check.sh)（预检一键自检脚本）
> **延伸阅读**: [cors-chain-locate.md](cors-chain-locate.md)（链式调用 A→B→C 的 CORS 问题**定位**手册）、[cors-chain-probe.sh](cors-chain-probe.sh)（逐跳探针脚本）

---

## Table of Contents

0. [一句话结论：问题归属速查](#0-一句话结论问题归属速查)
1. [基础：同源判定（Origin 三要素）](#1-基础同源判定origin-三要素)
2. [CORS 只约束浏览器](#2-cors-只约束浏览器)
3. [什么情况下会遇到 CORS 问题（触发矩阵）](#3-什么情况下会遇到-cors-问题触发矩阵)
4. [责任边界：UI 侧还是 API 侧](#4-责任边界ui-侧还是-api-侧)
5. [全链路拓扑：CORS 头应该加在哪一跳](#5-全链路拓扑cors-头应该加在哪一跳)
6. [场景实例：从域名到配置的完整映射](#6-场景实例从域名到配置的完整映射)
7. [Nginx 配置详解（含可直接复制的模板）](#7-nginx-配置详解含可直接复制的模板)
8. [Debug 手册：症状 → 根因 → 修复点](#8-debug-手册症状--根因--修复点)
9. [复杂 API 相互调用时的授信设计](#9-复杂-api-相互调用时的授信设计)
10. [安全红线：CWE-942 / CIE-16](#10-安全红线cwe-942--cwe-16)
11. [上线前检查清单](#11-上线前检查清单)
12. [Header 速查表](#12-header-速查表)
13. [第三方 UI（他方平台）调用我们的 API](#13-第三方-ui他方平台如-aws调用我们的-api)
- [附录 A：Kong CORS Plugin](#附录-a-kong-cors-plugin)
- [附录 B：Squid 作为出口代理时的注意事项](#附录-b-squid-作为出口代理时的注意事项)
- [附录 C：本地文档索引](#附录-c本地文档索引)

---

## 0. 一句话结论：问题归属速查

| 你的问题 | 结论 |
|---|---|
| UI 域名 / API 域名长什么样？ | UI = `https://www.aibang.com`（页面所在 origin）；API = `https://api.aibang.com`（被调用 origin）。**不同 origin = 跨源** |
| 什么情况下不会出现 CORS 问题？ | UI 与 API **完全同源**（scheme+host+port 三者相同）；或请求**不是浏览器发起**（curl、后端调用、App 原生网络栈） |
| 问题集中在 UI 还是 API？ | **集中在 API 侧**。浏览器只校验"被调用方返回的响应头"，UI 侧无论如何配置都不会产生 CORS 响应头 |
| 要在前端配 CORS 吗？ | **不要**。前端只能"规避触发"（改同源路径、去掉自定义头、关掉 credentials），不能"解决" |
| 要在 API 侧配吗？ | **要**。`Access-Control-*` 头必须由 API 侧（应用 / 网关 / 入口 Nginx）返回 |
| 只在 API 侧配就够吗？ | **够**，前提：① 由**单一权威层**返回（多层重复反而失败）；② 该层在**所有对外入口**（公网域名 + 内网域名）都生效；③ 预检 OPTIONS 被正确短路；④ 缓存层带 `Vary: Origin` |
| 上游 / 下游 Nginx 都配吗？ | **不要都配**。推荐最靠近浏览器的**入口 Nginx** 统一加一次，并对下游透传上来的重复头做 `proxy_hide_header` |
| API 与 API 服务间调用需要 CORS 吗？ | **不需要**。服务端调用不受同源策略约束。改用 **mTLS / OAuth2 client_credentials / API Key / Service Mesh** 做授信 |
| 出问题了我去 UI 侧还是 API 侧查？ | 先用 curl 复现 → 定位到"哪一跳丢了头" → **改 API 侧那一个跳**。UI 侧只确认（是否带 credentials / 自定义头触发预检） |

---

## 1. 基础：同源判定（Origin 三要素）

浏览器把 URL 拆成三部分组成 **Origin**：

| 要素 | 说明 | 同源判定 |
|---|---|---|
| **scheme** | `https://` / `http://` | 必须完全一致（https 不等于 http） |
| **host** | 域名（含端口） | 必须完全一致（www.aibang.com 不等于 api.aibang.com） |
| **port** | 显式或默认端口 | 必须一致（https 下的 443 等价于显式 443；8443 不同） |

> **注意**：路径、query、fragment **不影响**同源判定。
> **注意**：`www.aibang.com` 与 `api.aibang.com` 是**跨源**，尽管共享 aibang.com 这个注册域。浏览器不按注册域放宽。

### 1.1 同源 / 跨源判定表

| # | UI（页面） | API（调用） | 同源？ | 是否触发 CORS 校验 |
|---|---|---|---|---|
| 1 | `https://www.aibang.com/app` | `https://www.aibang.com/api/v1/x` | 同源 | 不触发 |
| 2 | `https://www.aibang.com/app` | `https://api.aibang.com/v1/x` | 跨源 | **触发** |
| 3 | `https://www.aibang.com/app` | `http://api.aibang.com/v1/x` | 跨源（scheme 不同） | **触发**（且浏览器会先拦混合内容） |
| 4 | `https://www.aibang.com/app` | `https://api.aibang.com:8443/v1/x` | 跨源（port 不同） | **触发** |
| 5 | `https://www.aibang.com:8443/app` | `https://www.aibang.com:8443/api` | 同源 | 不触发 |
| 6 | `https://www.aibang.com/app` | `https://www.clienta.com/apiname1/v1/x` | 跨源（完全不同域） | **触发** |
| 7 | `https://www.aibang.com/app` | `https://www.aibang.com:443/api` | 同源 | 不触发（443 是 https 默认端口） |

### 1.2 "同源网关"方案：最省事的解法

把 API 挂到 UI 域名下，让前端永远同源：

```
浏览器  --->  https://www.aibang.com/api/v1/user
                   |
                   +-- Nginx 反向代理 ---> http://kong-dp.internal:8000/api/v1/user
```

| 维度 | 说明 |
|---|---|
| CORS | **完全不出现**，浏览器不做跨源校验，也没有预检 |
| Cookie | 同站 Cookie，**不受 Firefox ETP / Safari ITP 第三方 Cookie 拦截**（对比 [cross-analysis.md](file:///Users/lex/git/knowledge/safe/cross-site/cross-analysis.md)） |
| 运维 | 需要在入口 Nginx 增加一段 `location /api/` 转发 |
| 代价 | 入口 Nginx 承担全部流量；多前端复用同一套 API 时路径容易冲突 |

> **判断**：如果 API 只服务这一个 UI，**优先选同源网关**。只有在"多个互不相关的客户端（官网 / 开放平台 / 第三方 App）共用同一套 API"时，才需要真正的 CORS。

---

## 2. CORS 只约束浏览器

这是最容易被误解的一点，也是回答"问题集中在 UI 还是 API"的关键。

| 调用方 | 受同源策略约束？ | 需要 CORS 头？ | 出错时的表现 |
|---|---|---|---|
| 浏览器 JS（fetch / XHR / axios） | 受约束 | 需要 | Console 报 CORS 错误，JS 拿不到响应体 |
| img / script / link 资源加载 | 部分（简单 GET、无凭据） | 通常不需要 | 静默失败，不报错 |
| WebSocket | 不受同源策略（但受 Origin 白名单校验） | 需要 Origin 白名单 | 连接被拒 |
| curl / wget / Postman | 不受约束 | 不需要 | 无 |
| 后端服务调后端服务（API 调 API） | 不受约束 | 不需要 | 无 |
| 服务端渲染 SSR / 移动 App 原生网络栈 | 不受约束 | 不需要 | 无 |
| iframe 跨域嵌入 | 受 frame-ancestors / X-Frame-Options 约束 | 不是 CORS | 空白页 |

**推论（回答"问题集中在 UI 还是 API"）**：

1. 凡是后端到后端的调用，**根本不存在 CORS 问题**。团队里报的 "CORS 报错" 100% 来自浏览器控制台。
2. 因此**能改的只有被调用方（API 侧）**，UI 侧改配置改不出 CORS 响应头。
3. UI 侧唯一"能做的事"是**避免触发**：换同源地址、去掉自定义头、去掉 `credentials: 'include'`。

---

## 3. 什么情况下会遇到 CORS 问题（触发矩阵）

### 3.1 两类请求

| 类型 | 定义 | 浏览器行为 | 服务器需返回 |
|---|---|---|---|
| **简单请求** | method 属于 GET/HEAD/POST **且** Content-Type 属于 application/x-www-form-urlencoded、multipart/form-data、text/plain **且** 无自定义请求头 | 直接发送，**不预检** | 只需 `Access-Control-Allow-Origin` |
| **预检请求** | 其余全部 | 先发 OPTIONS，**预检通过才发真实请求** | ACAO + ACAM + ACAH（+ ACAC） |

### 3.2 触发预检的典型"元凶"

| 元凶 | 前端写法 | 是否预检 | 备注 |
|---|---|---|---|
| 带 Authorization | `headers: { Authorization: 'Bearer xxx' }` | 预检 | **最常见**。即使不用 Cookie，只要用 Token 就预检 |
| JSON body | `Content-Type: 'application/json'` | 预检 | 非简单 Content-Type |
| 自定义头 | X-Request-Id / X-Tenant-Id / traceparent | 预检 | 每个自定义头都要在 ACAH 中列出 |
| 非简单 method | PUT / DELETE / PATCH | 预检 | |
| 携带凭据 | `credentials: 'include'` | 不触发预检 | 但**响应**必须带 ACAC:true 且 ACAO 不能是星号 |
| 简单 GET | 默认 | 不触发 | 最省心，但通常无法满足业务 |

> **关键推论**：**只要 API 用 Bearer Token 或 JSON body，就一定会走预检**。这意味着 API 侧**必须正确处理 OPTIONS**，否则 100% 失败。这一点在很多团队被忽略。

### 3.3 完整触发矩阵

| # | UI 域名 | API 域名 | 请求形态 | 是否报错 | 典型报错 | 配点 |
|---|---|---|---|---|---|---|
| T1 | www.aibang.com | www.aibang.com | 同源 GET | 不报错 | 无 | 无需 |
| T2 | www.aibang.com | api.aibang.com | 跨源 GET（简单） | 报错 | 缺 ACAO | API 侧加 ACAO |
| T3 | www.aibang.com | api.aibang.com | 跨源 GET + Authorization | 报错 | 预检失败 | API 侧加 ACAO+ACAM+ACAH 并处理 OPTIONS |
| T4 | www.aibang.com | api.aibang.com | 跨源 POST JSON + credentials | 报错 | 预检失败 / ACAO 是星号 | API 侧 ACAO 精确值 + ACAC:true + 完整预检头 |
| T5 | www.aibang.com | www.clienta.com | 跨域 + 入口 Nginx 改写 Host | 报错 | ACAO 用了 `$host` | 改用 `$http_origin` |
| T6 | www.aibang.com | api.aibang.com | 跨源 + Nginx/网关/应用**都**加了 ACAO | 报错 | Multiple ACAO | 只留一层加，其余 hide |
| T7 | www.aibang.com | api.aibang.com | 跨源 + API 返回 401 | 报错 | 显示 CORS 错误但实际是 401 | `add_header ... always` |
| T8 | www.aibang.com | api.aibang.com | 跨源 + 预检落到后端 | 报错 | 预检 405/404 | 入口短路 OPTIONS 返回 204 |
| T9 | www.aibang.com | api.aibang.com | 跨源 + CDN/LB 缓存 | **间歇性** | 时好时坏 | Vary: Origin + 预检也带 Vary |
| T10 | www.aibang.com | api.aibang.com | 跨源 + 302 跳转 | 报错 | Redirect not allowed | 跳转目标也要有 CORS 头 |

---

## 4. 责任边界：UI 侧还是 API 侧

### 4.1 铁律

> **`Access-Control-*` 响应头只能由"被调用方"（API 侧）返回。**
> 浏览器只读取**响应**里的这些字段；请求侧无论怎么配都不会产生 CORS 响应头。

所以：

- 在 UI 侧 Nginx / 前端代码里加 `Access-Control-Allow-Origin` 是**完全无效**的（那是响应头，而你控制不了 API 的响应）。
- 在 API 侧（应用 / Kong / 入口 Nginx）加才有效。

### 4.2 UI 侧能做什么（"规避触发"，不是"解决"）

| 手段 | 做法 | 效果 | 代价 |
|---|---|---|---|
| 同源网关 | 前端改成调用同域路径，Nginx 反代 | CORS 彻底消失 | 需要 Nginx 配合 |
| 去掉自定义头 | 不用 X-Request-Id 等 | 少一次预检 | Token 放 query 不安全 |
| 简化 Content-Type | 表单编码代替 JSON | 变简单请求 | 数据结构受限 |
| 关闭 credentials | `credentials: 'omit'` + Token 走 header | 不需要 ACAC | header 仍触发预检 |
| 全局 fetch 拦截器 | 统一注入 token | 便于审计 | 不改变 CORS 行为 |

> **前端还应做的**：把 CORS 失败**显式上报**（不要 catch 后静默降级），否则线上问题会被"降级页面"掩盖。

### 4.3 API 侧必须做什么（完整清单）

| # | 动作 | 缺失后果 |
|---|---|---|
| 1 | 对可信 Origin 返回 `Access-Control-Allow-Origin: 精确值` | JS 拿不到响应 |
| 2 | 预检返回 `Access-Control-Allow-Methods`（含真实 method） | 预检 405，真实请求根本不发 |
| 3 | 预检返回 `Access-Control-Allow-Headers`（含前端所有自定义头） | 预检失败 |
| 4 | 使用凭据时返回 `Access-Control-Allow-Credentials: true` | 浏览器丢弃响应 |
| 5 | 凭据模式下 ACAO **绝不能**是星号 | 浏览器直接拒绝 |
| 6 | 用 `add_header ... always`（覆盖 4xx/5xx） | 错误响应无 CORS 头，真实错误码被掩盖 |
| 7 | 加 `Vary: Origin` | 缓存串味，间歇性失败 |
| 8 | 正确短路 OPTIONS（204/200），不要转发到应用 | 预检 405/404/超时 |
| 9 | 拒绝不在白名单的 Origin（**不返回** ACAO） | 安全漏洞 |

---

## 5. 全链路拓扑：CORS 头应该加在哪一跳

### 5.1 现状链路（对齐本仓库 cross-nginx-header.md）

```
        公网客户端 (Browser)
              |  (Origin: https://www.aibang.com)
              v
   +---------------------------+
   | GCP HTTPS LB / TLS 终止     |  <-- 通常不产生也不修改 CORS 头
   +---------------------------+
              v
   +---------------------------+
   | Nginx 入口 (公网域名)        |  <-- 候选加头点 A
   | server_name www.clienta.com   |
   | Host 改写为 www.aibang.com  |     (TLS termination)
   +---------------------------+
              v
   +---------------------------+
   | Squid (出口/正向代理 3128)   |  <-- 通常透传；注意缓存与 header 改写
   +---------------------------+
              v
   +---------------------------+
   | Kong DP (API 网关)           |  <-- 候选加头点 B (CORS Plugin)
   | CORS Plugin 可短路 OPTIONS   |
   +---------------------------+
              v
   +---------------------------+
   | Runtime Pod (应用)           |  <-- 候选加头点 C
   +---------------------------+
              v
   +---------------------------+
   | 下游内部 API (Service B)     |  <-- 服务间调用，不涉及 CORS
   +---------------------------+
```

### 5.2 关键原则

| 原则 | 说明 |
|---|---|
| **单一权威层（Single Source of Truth）** | CORS 头**只由一层**产生。多层都加会出现两个 `Access-Control-Allow-Origin`，**浏览器直接拒绝** |
| **越靠近客户端越好（就近短路）** | 入口层短路 OPTIONS 可以省掉一次到应用的 RTT，且避免后端 405 |
| **但入口层要"看得见"所有入口** | 你的 Nginx 同时服务 www.clienta.com（公网）和 www.aibang.com（内网），**两套入口都要覆盖**，否则内网调用 OK、外网调用挂 |
| **不要用 `$host` 生成 ACAO** | `$host` 是 server_name（你 rewrite 后的目标域名），**不是浏览器发来的 Origin**。必须用 `$http_origin` |
| **下游透传上来的头要清洗** | 用 `proxy_hide_header Access-Control-Allow-Origin;` 等，避免与入口层叠加 |

### 5.3 三种可选架构

| 架构 | 加头点 | 优点 | 缺点 | 推荐度 |
|---|---|---|---|---|
| **A. 入口 Nginx 统一加** | Nginx（公网 + 内网两套） | 可控、可审计、OPTIONS 可本地短路、不改应用 | 需维护两套入口配置；应用被直连（绕过 Nginx）时无 CORS 头 | 五星，首选 |
| **B. Kong CORS Plugin** | Kong DP | 天然短路 OPTIONS；路由级策略细 | 内部域名/直连应用路径绕过；多集群需同步配置 | 四星 |
| **C. 应用层返回** | Runtime Pod | 逻辑离数据最近 | 每种语言每个服务都要实现；预检要打到应用；易与网关重复 | 两星 |

> **推荐组合**：**A 为主 + C 的清洗**。入口 Nginx 负责产生 CORS 头（含 OPTIONS 短路），并用 `proxy_hide_header` 把下游（Kong / 应用）透传上来的同名头剥掉。Kong 侧则**不启用** CORS Plugin（或只保留内网路由的独立策略）。

### 5.4 逐跳验证（定位"头在哪一跳丢的"）

排障核心动作：**从外到内逐跳 curl，对比 `Access-Control-*` 头**。

```
# 1) 浏览器实际会发的预检
curl -sk -X OPTIONS 'https://www.clienta.com/apiname1/v1/user' \
  -H 'Origin: https://www.aibang.com' \
  -H 'Access-Control-Request-Method: GET' \
  -H 'Access-Control-Request-Headers: authorization,content-type' \
  -D - -o /dev/null

# 2) 直连内网入口（绕过公网 LB）
curl -sk -X OPTIONS 'https://www.aibang.com/apiname1/v1/user' \
  -H 'Origin: https://www.aibang.com' -D - -o /dev/null

# 3) 直连 Kong DP（集群内）
kubectl -n <ns> exec -it <pod> -- \
  curl -sk -X OPTIONS 'http://kong-dp:8000/apiname1/v1/user' \
  -H 'Origin: https://www.aibang.com' -D - -o /dev/null

# 4) 直连 Runtime（只读排查用）
kubectl -n <ns> port-forward svc/runtime 8080:8080 &
curl -s -X OPTIONS 'http://localhost:8080/apiname1/v1/user' \
  -H 'Origin: https://www.aibang.com' -D - -o /dev/null
```

**判读表**：

| 现象 | 结论 | 动作 |
|---|---|---|
| 公网 204 无 ACAO，内网有 | 入口 Nginx **漏配** | 在入口 Nginx 补 CORS 块 |
| 公网有、内网无 | 入口 Nginx 只配了一边 | 补齐另一套 server |
| 每一跳都有 ACAO 但值不同 | 多层重复 | 只保留一层，其余 hide |
| 每一跳都无 ACAO | 应用层没实现 | 查 Kong Plugin / 应用代码 |
| 预检返回 405/404/500 | OPTIONS 未短路 | 入口层短路 OPTIONS |
| 预检返回 200 但缺 ACAM/ACAH | 头不全 | 补全预检头 |

---

## 6. 场景实例：从域名到配置的完整映射

下面 12 个场景覆盖了绝大多数真实组合。**每个场景给出：UI 域名、API 域名、是否报错、问题集中在哪侧、应该在哪配、怎么配。**

### 场景 1：同域名不同路径（最推荐）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://www.aibang.com/api/v1`（**同域**） |
| 是否报错 | **不报错**，浏览器不做跨源校验，也无预检 |
| 集中在哪侧 | 都不需要 |
| 在哪配置 | **入口 Nginx**：新增 `location /api/` 反代到 Kong/Runtime |
| 代价 | 入口 Nginx 承担流量；Cookie 变成同站 Cookie，规避第三方 Cookie 拦截 |

```
location /api/ {
    proxy_pass http://kong_dp_internal;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

### 场景 2：不同子域名 + 无凭据 + 简单 GET

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 是否报错 | **报错**：`Access-Control-Allow-Origin` 缺失 |
| 集中在哪侧 | **API 侧** |
| 在哪配置 | 入口 Nginx（api.aibang.com 的 server 块）或 Kong CORS Plugin |
| 需要吗 | 只需 ACAO，不需要 ACAM/ACAH（无预检） |

```
map $http_origin $cors_origin {
    default                                    '';
    '~^https://(www|app)\.aibang\.com$'        $http_origin;
}
server {
    listen 443 ssl http2;
    server_name api.aibang.com;

    add_header Access-Control-Allow-Origin '$cors_origin' always;
    add_header Vary 'Origin' always;

    location / { proxy_pass http://kong_dp_internal; }
}
```

### 场景 3：不同子域名 + Bearer Token（**最常见的真实场景**）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 请求形态 | `fetch(url, { headers: { Authorization: 'Bearer xxx' } })` |
| 是否报错 | **报错**：预检失败。浏览器先发 OPTIONS，若 OPTIONS 返回 405 / 404 / 缺 ACAH，真实请求**根本不会发出** |
| 集中在哪侧 | **API 侧** |
| 在哪配置 | 入口 Nginx：完整预检头 + **短路 OPTIONS** |
| 关键点 | ACAH 必须**逐个列出**前端用到的自定义头；漏一个就失败 |

### 场景 4：不同子域名 + Cookie 凭据（credentials: include）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 请求形态 | `fetch(url, { credentials: 'include' })` |
| 是否报错 | **报错**：ACAO 若是 `*`，浏览器报 "must not be the wildcard when credentials mode is include" |
| 集中在哪侧 | **API 侧** |
| 在哪配置 | API 侧，且 ACAO 必须是**精确 Origin**（回显 `$http_origin`） |
| 额外坑 | Cookie 的 `SameSite` 属性必须是 `None; Secure`，否则 Firefox/Safari 直接拦掉 Cookie（见 [cross-analysis.md](file:///Users/lex/git/knowledge/safe/cross-site/cross-analysis.md)） |
| 双保险 | 更好方案：改成**同源网关**（场景 1），Cookie 变同站，`SameSite=Lax` 即可 |

### 场景 5：不同子域名 + JSON POST（无凭据）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 请求形态 | `Content-Type: application/json` + POST |
| 是否报错 | **报错**（预检），因为 JSON 不是简单 Content-Type |
| 集中在哪侧 | **API 侧** |
| 在哪配置 | 同场景 3 |
| 注意 | ACAH 里 **必须有** `Content-Type` |

### 场景 6：公网域名入口 + Host 改写（你现有架构）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://www.clienta.com/apiname1/v1`（公网入口，Nginx 内部改写 Host 为 www.aibang.com） |
| 是否报错 | **报错**，且极容易写成"ACAO 里是内部域名而不是 UI 域" |
| 根因 | 用 `$host`（= server_name = www.aibang.com）生成 ACAO。浏览器期望的是 UI 的 Origin |
| 修法 | **必须用 `$http_origin`**（浏览器发来的 Origin 原样回显） |
| 额外 | 公网入口 + 内网入口**两个 server 块都要配**，否则内网调通、外网挂 |

```
# 错误写法
add_header Access-Control-Allow-Origin '$host';        # 得到 www.aibang.com，不是 UI 的 origin

# 正确写法
map $http_origin $cors_origin {
    default                                 '';
    '~^https://(www|app)\.aibang\.com$'   $http_origin;
}
add_header Access-Control-Allow-Origin '$cors_origin' always;
```

### 场景 7：Nginx / Kong / 应用**三层都加了** ACAO

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 是否报错 | **报错**："Response contains multiple Access-Control-Allow-Origin headers" |
| 根因 | 多层各自 add_header，响应里出现两个 ACAO |
| 修法 | 选定**唯一权威层**；其余层用 `proxy_hide_header` 剥掉 |

```
proxy_hide_header Access-Control-Allow-Origin;
proxy_hide_header Access-Control-Allow-Credentials;
proxy_hide_header Access-Control-Allow-Methods;
proxy_hide_header Access-Control-Allow-Headers;
proxy_hide_header Access-Control-Max-Age;
```

### 场景 8：API 返回 401/403/500，浏览器只报 CORS 错误

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 是否报错 | **报错**，且 DevTools 里看到的是 CORS 错误而非 401（真实状态码被浏览器隐藏） |
| 根因 | `add_header` 默认**只对 2xx/3xx 生效**；4xx/5xx 响应没有 CORS 头，浏览器判定失败 |
| 修法 | 所有 add_header 加 `always` 参数 |

```
add_header Access-Control-Allow-Origin '$cors_origin' always;   # 缺 always 是最隐蔽的坑
```

> **这是最难排查的一类**：前端拿到的是"网络错误"而不是 401。排查时**先用 curl 看真实状态码**，再看 CORS 头。

### 场景 9：预检请求被转发到应用，返回 405

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 是否报错 | **报错**，预检返回 405 Method Not Allowed |
| 根因 | 入口 Nginx 把 OPTIONS 原样 proxy 给应用；应用没实现 OPTIONS 路由；或 Spring/Express 默认拦截 OPTIONS |
| 修法 | 入口 Nginx **短路 OPTIONS**，直接 204 返回，不转发 |

```
location /apiname1/ {
    if ($request_method = 'OPTIONS') {
        add_header Access-Control-Allow-Origin      '$cors_origin' always;
        add_header Access-Control-Allow-Credentials 'true' always;
        add_header Access-Control-Allow-Methods     'GET, POST, PUT, PATCH, DELETE, OPTIONS' always;
        add_header Access-Control-Allow-Headers     'Authorization, Content-Type, X-Request-Id, X-Correlation-Id, traceparent' always;
        add_header Access-Control-Max-Age           '86400' always;
        add_header Vary                             'Origin' always;
        return 204;
    }
    ...
}
```

### 场景 10：有 CDN / LB 缓存，表现为"时好时坏"

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com` |
| 是否报错 | **间歇性报错**：A 用户正常，B 用户失败；刷新一下又好了 |
| 根因 | 缓存把"为 Origin A 返回的 ACAO"存了下来，发给 Origin B；或把 OPTIONS 响应缓存给了所有 Origin |
| 修法 | 响应必须带 `Vary: Origin`；**OPTIONS 预检响应也要带 Vary: Origin**；必要时对 OPTIONS 单独禁缓存 |
| 附加 | GCP LB / Cloudflare 侧要确认缓存键是否含 Origin |

```
add_header Vary 'Origin' always;
# 预检响应额外禁缓存（防止把某个 Origin 的预检结果共享出去）
add_header Cache-Control 'no-store' always;   # 仅 OPTIONS 分支需要
```

### 场景 11：跨域请求被 301/302 重定向

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com` |
| API 域名 | `https://api.aibang.com/v1/x` → 302 → `https://api.aibang.com/v2/x` |
| 是否报错 | **报错**："CORS request external redirect not allowed" / 跨域重定向被拦 |
| 根因 | 浏览器把重定向后的请求当作新的跨域请求，**目标地址也必须有完整 CORS 头** |
| 修法 | 重定向目标同样返回 CORS 头；更优：入口 Nginx 直接 rewrite 到最终路径，**不产生重定向** |

### 场景 12：UI 侧与 API 侧**同一个 Nginx**（最简单）

| 项 | 内容 |
|---|---|
| UI 域名 | `https://www.aibang.com`（UI 静态页 + API 同 server） |
| API 域名 | `https://www.aibang.com/api`（同 server，**同源**） |
| 是否报错 | **不报错** |
| 集中在哪侧 | 都不需要 |
| 在哪配置 | 只需一个 `location /api/` |
| 结论 | 同源 = 零 CORS 配置成本，且 Cookie / 第三方 Cookie 策略最友好 |

### 场景对照总表

| 场景 | UI 域名 | API 域名 | 报错？ | 集中在哪侧 | 在哪一层配 | 是否需要双方协调 |
|---|---|---|---|---|---|---|
| 1 同域不同路径 | www.aibang.com | www.aibang.com/api | 否 | 无 | 入口 Nginx 转发 | 否 |
| 2 跨域简单 GET | www.aibang.com | api.aibang.com | 是 | API | API 入口 Nginx | 否 |
| 3 跨域 + Token | www.aibang.com | api.aibang.com | 是 | API | API 入口 Nginx（含 OPTIONS） | 否（UI 只需改对 header 名） |
| 4 跨域 + Cookie | www.aibang.com | api.aibang.com | 是 | API | API 入口 Nginx | **是**（Cookie 的 SameSite / Secure 要前后端一起定） |
| 5 跨域 + JSON | www.aibang.com | api.aibang.com | 是 | API | API 入口 Nginx | 否 |
| 6 公网入口 Host 改写 | www.aibang.com | www.clienta.com | 是 | API | 入口 Nginx（用 $http_origin） | 否 |
| 7 三层重复头 | www.aibang.com | api.aibang.com | 是 | API | 选一层，其余 hide | 是（架构层面要定谁权威） |
| 8 4xx/5xx 丢头 | www.aibang.com | api.aibang.com | 是 | API | 入口 Nginx 加 always | 否 |
| 9 预检 405 | www.aibang.com | api.aibang.com | 是 | API | 入口 Nginx 短路 OPTIONS | 否 |
| 10 缓存串味 | www.aibang.com | api.aibang.com | 间歇 | API | 入口 Nginx 加 Vary + LB 配置 | 是（LB 团队） |
| 11 跨域重定向 | www.aibang.com | api.aibang.com | 是 | API | 重定向目标也加头 | 否 |
| 12 同一 Nginx 同源 | www.aibang.com | www.aibang.com/api | 否 | 无 | 一个 location | 否 |

> **回答"是不是我只在 API 侧做授信就能解决"**：
> 除**场景 4（Cookie）**和**场景 10（缓存）**外，**只在 API 侧配置即可解决**。
> 场景 4 需要 UI 侧配合确认 `credentials` 模式与 Cookie 属性；场景 10 需要 LB/CDN 团队配合尊重 `Vary`。

---

## 7. Nginx 配置详解（含可直接复制的模板）

### 7.0 十个必知的 Nginx 陷阱（先看这个）

| # | 陷阱 | 现象 | 正解 |
|---|---|---|---|
| 1 | `add_header` **不继承**父级 | 在 location 里写了任意一个 add_header，server/http 层的 add_header **全部失效** | 每个层级自行写全，或用 `include` 复用同一份 snippet |
| 2 | 缺 `always` | 4xx/5xx 响应没有 CORS 头 | 所有 CORS 头都加 always |
| 3 | `$host` 当 Origin 用 | ACAO 返回的是 server_name | 用 `$http_origin` |
| 4 | ACAO = 星号 + credentials | 浏览器直接拒绝 | 星号仅用于**无凭据**的公开 API |
| 5 | 忘记 OPTIONS 短路 | 预检 405 | 入口层短路 OPTIONS 返回 204 |
| 6 | 漏列自定义头 | 预检失败，ACAH 不含 X-Request-Id | 与前端约定一份 header 白名单并同步 |
| 7 | 缺 `Vary: Origin` | 缓存串味、间歇失败 | 加 Vary，OPTIONS 也加 |
| 8 | 多层都加 ACAO | Multiple ACAO | 单一权威层 + proxy_hide_header |
| 9 | 预检响应被缓存 | 偶发失败 | OPTIONS 分支加 `Cache-Control: no-store` |
| 10 | 用 `if ($http_origin ...)` 直接判字符串 | 注入风险（正则未锚定） | 用 `map` 白名单精确匹配，未命中返回空 |

### 7.1 模板 A：通用生产模板（map + 短路 OPTIONS + 清洗下游头）

**文件：`/etc/nginx/conf.d/cors.conf`**（放在 `http` 块级，map 需要 http 上下文）

```
# ================= http 层：Origin 白名单 =================
# 未命中白名单 -> 空字符串 -> 不返回 ACAO（安全默认）
map $http_origin $cors_origin {
    default                                        '';
    '~^https://(www|app|console)\.aibang\.com$'    $http_origin;
    '~^https://www\.clienta\.com$'                   $http_origin;
}

# 允许携带凭据（Cookie / Authorization）
map $http_origin $cors_credentials {
    default                                        'true';
    '~^https://(www|app|console)\.aibang\.com$'    'true';
    '~^https://www\.clienta\.com$'                   'true';
}

# ================= server 层：应用 =================
server {
    listen 443 ssl http2;
    server_name api.aibang.com;

    ssl_certificate     /etc/nginx/ssl/api.aibang.com.crt;
    ssl_certificate_key /etc/nginx/ssl/api.aibang.com.key;

    # ---- CORS：预检短路 ----
    if ($request_method = 'OPTIONS') {
        add_header Access-Control-Allow-Origin      '$cors_origin'      always;
        add_header Access-Control-Allow-Credentials '$cors_credentials' always;
        add_header Access-Control-Allow-Methods     'GET, POST, PUT, PATCH, DELETE, OPTIONS' always;
        add_header Access-Control-Allow-Headers     'Authorization, Content-Type, X-Request-Id, X-Correlation-Id, X-Tenant-Id, traceparent' always;
        add_header Access-Control-Max-Age           '86400'             always;
        add_header Vary                             'Origin'            always;
        add_header Cache-Control                   'no-store'          always;
        return 204;
    }

    # ---- CORS：真实请求 ----
    add_header Access-Control-Allow-Origin      '$cors_origin'      always;
    add_header Access-Control-Allow-Credentials '$cors_credentials' always;
    add_header Vary                             'Origin'            always;

    location /apiname1/ {
        # 清洗下游透传上来的 CORS 头，避免重复
        proxy_hide_header Access-Control-Allow-Origin;
        proxy_hide_header Access-Control-Allow-Credentials;
        proxy_hide_header Access-Control-Allow-Methods;
        proxy_hide_header Access-Control-Allow-Headers;
        proxy_hide_header Access-Control-Max-Age;

        proxy_pass http://kong_dp_internal;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Origin            $http_origin;   # 透传给下游，便于下游做审计
    }
}
```

> **注意**：`if` 块是一个新的配置层级，里面的 `add_header` 会**替换**外层同层级的 add_header 集合，所以 OPTIONS 分支里必须把需要的头**全部写全**（上面的模板已经写全）。

### 7.2 模板 B：公网入口 + Host 改写 + CORS（对齐你的实际架构）

```
server {
    listen 443 ssl http2;
    server_name www.clienta.com;                 # 公网对外域名

    ssl_certificate     /etc/nginx/ssl/clienta.com.crt;
    ssl_certificate_key /etc/nginx/ssl/clienta.com.key;

    # 预检：本地短路，不进内网
    if ($request_method = 'OPTIONS') {
        add_header Access-Control-Allow-Origin      '$cors_origin' always;
        add_header Access-Control-Allow-Credentials 'true'        always;
        add_header Access-Control-Allow-Methods     'GET, POST, PUT, PATCH, DELETE, OPTIONS' always;
        add_header Access-Control-Allow-Headers     'Authorization, Content-Type, X-Request-Id, X-Correlation-Id, traceparent' always;
        add_header Access-Control-Max-Age           '86400'        always;
        add_header Vary                             'Origin'       always;
        return 204;
    }

    add_header Access-Control-Allow-Origin      '$cors_origin' always;
    add_header Access-Control-Allow-Credentials 'true'        always;
    add_header Vary                             'Origin'       always;

    location /apiname1/ {
        proxy_hide_header Access-Control-Allow-Origin;
        proxy_hide_header Access-Control-Allow-Credentials;

        # Host 改写：公网域名 -> 内网 Kong 认识的域名
        proxy_set_header Host              www.aibang.com;
        proxy_set_header X-Original-Host   $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        proxy_pass https://kong.dp.internal;
        proxy_ssl_server_name on;
        proxy_set_header SNI kong.dp.internal;
    }
}
```

> **关键**：ACAO 用 `$cors_origin`（来自 `$http_origin`），而 Host 改写用常量。两件事互不干扰。
> **反例**：写成 `add_header Access-Control-Allow-Origin '$host' always;` → 返回 www.clienta.com，浏览器期望 www.aibang.com（UI 域），**必然失败**。

### 7.3 模板 C：多套入口共用一份 CORS 策略（include 复用）

```
# /etc/nginx/conf.d/cors-policy.conf  （http 上下文）
map $http_origin $cors_origin { ... }        # 唯一白名单定义
map $http_origin $cors_credentials { ... }

# /etc/nginx/conf.d/cors-snippet.conf   （server/location 上下文可用）
# 注意：add_header 不继承，所以用 include 保证各 server 行为一致
```

```
# /etc/nginx/conf.d/www.aibang.com.conf
server {
    listen 443 ssl http2;
    server_name www.aibang.com;
    include /etc/nginx/conf.d/cors-snippet.conf;
    location / { proxy_pass http://kong_dp_internal; }
}

# /etc/nginx/conf.d/www.clienta.com.conf
server {
    listen 443 ssl http2;
    server_name www.clienta.com;
    include /etc/nginx/conf.d/cors-snippet.conf;
    location /apiname1/ { proxy_pass https://kong.dp.internal; }
}
```

### 7.4 模板 D：按 API 分域差异化策略

不同 API 家族有不同的可信前端（例如"开放平台 API"允许外部开发者站点，"内部 API"只允许内网 UI）：

```
map $http_origin $cors_origin {
    default                                       '';
    '~^https://(www|app)\.aibang\.com$'             $http_origin;   # 内部 UI
    '~^https://partner-[a-z0-9]+\.example\.com$'    $http_origin;   # 开放平台合作方
}

server {
    listen 443 ssl http2;
    server_name api.aibang.com;

    # 开放平台 API：允许外部 Origin，但不允许凭据
    location /openapi/ {
        if ($request_method = 'OPTIONS') {
            add_header Access-Control-Allow-Origin  '$cors_origin' always;
            add_header Access-Control-Allow-Methods 'GET, POST, OPTIONS' always;
            add_header Access-Control-Allow-Headers 'Content-Type, X-Api-Key' always;
            add_header Vary 'Origin' always;
            return 204;
        }
        add_header Access-Control-Allow-Origin '$cors_origin' always;
        add_header Vary 'Origin' always;
        proxy_pass http://kong_dp_internal;
    }

    # 内部 API：仅内部 UI，且允许凭据
    location /internal/ {
        if ($request_method = 'OPTIONS') {
            add_header Access-Control-Allow-Origin      '$cors_origin' always;
            add_header Access-Control-Allow-Credentials 'true' always;
            add_header Access-Control-Allow-Methods     'GET, POST, PUT, DELETE, OPTIONS' always;
            add_header Access-Control-Allow-Headers     'Authorization, Content-Type' always;
            add_header Vary 'Origin' always;
            return 204;
        }
        add_header Access-Control-Allow-Origin      '$cors_origin' always;
        add_header Access-Control-Allow-Credentials 'true' always;
        add_header Vary 'Origin' always;
        proxy_pass http://kong_dp_internal;
    }
}
```

### 7.5 模板 E：Kong 侧（如果不用入口 Nginx 而用网关加头）

Kong CORS Plugin 会**自动短路 OPTIONS**（不把预检转发到上游），这是它的最大优势。

```
# 通过 Admin API 给某个 Service / Route 挂 CORS 插件
curl -X POST http://kong-admin:8001/services/apiname1/plugins \
  --data 'name=cors' \
  --data 'config.origins=https://www.aibang.com' \
  --data 'config.credentials=true' \
  --data 'config.methods=GET,POST,PUT,PATCH,DELETE,OPTIONS' \
  --data 'config.headers=Authorization,Content-Type,X-Request-Id' \
  --data 'config.exposed_headers=X-Trace-Id' \
  --data 'config.max_age=86400' \
  --data 'config.preflight_continue_status=204'
```

| Kong 参数 | 对应 HTTP 头 | 必填 | 说明 |
|---|---|---|---|
| `config.origins` | ACAO | 是 | 支持逗号分隔多个 Origin；Kong 会回显匹配的 Origin |
| `config.credentials` | ACAC | 否 | 对应前端 `credentials: 'include'` |
| `config.methods` | ACAM | 否 | 预检允许的方法 |
| `config.headers` | ACAH | 否 | 预检允许的请求头 |
| `config.exposed_headers` | ACEH | 否 | 允许前端 JS 读取的响应头（如 X-Trace-Id） |
| `config.max_age` | ACMA | 否 | 预检结果缓存秒数，减少预检次数 |
| `config.preflight_continue_status` | 无 | 否 | 预检响应状态码，默认 200，可设 204 |

> **与入口 Nginx 二选一**：如果选了 Kong，**入口 Nginx 就不要再加 ACAO**；反之亦然。两处都加 = 场景 7。

### 7.6 模板 F：应用层兜底（不推荐作为唯一来源，但可作为双保险）

以 Spring Boot 为例（其它框架同理）：

```
# application.yml
spring:
  mvc:
    cors:
      allowed-origins: 'https://www.aibang.com,https://www.clienta.com'
      allowed-origin-patterns: 'https://*.aibang.com'
      allow-credentials: true
      allowed-methods: 'GET,POST,PUT,PATCH,DELETE,OPTIONS'
      allowed-headers: '*'
      exposed-headers: 'X-Trace-Id'
      max-age: 86400
```

| 框架 | 配置位置 | 备注 |
|---|---|---|
| Spring Boot | `spring.mvc.cors.*` | 简单好用 |
| Express (Node) | `cors` npm 包 / 手写中间件 | 注意 `origin: true` 会回显任意 Origin（漏洞） |
| FastAPI | `CORSMiddleware` | `allow_origins` 不要写星号数组 + `allow_credentials=True` |
| Flask | `flask-cors` | 同上 |
| Gin | 中间件 | |
| Django | `django-cors-headers` | 全允许与允许凭据不可同时为真 |

### 7.7 预检请求的完整生命周期（谁发什么、谁回什么）

```
Browser                      Nginx(入口)                 Kong DP            Runtime
  |                               |                        |                  |
  |-- OPTIONS /v1/user ---------->|  (预检)                 |                  |
  |   Origin: https://www.aibang.com                        |                  |
  |   ACRM: GET                   |                        |                  |
  |   ACRH: authorization         |                        |                  |
  |                               |                        |                  |
  |   短路 -> 204 + ACAO/ACAM/ACAH/ACAC/Max-Age/Vary        |                  |
  |<-- 204 ------------------------|                        |                  |
  |                               |                        |                  |
  |-- GET /v1/user + Authorization -------------------------->|                  |
  |                               |--- 代理 ------------->|--- 代理 --------->|
  |<-- 200 + ACAO + Vary: Origin  |<-- 200 + ACAO --------|<-- 200 ----------|
```

**必须逐条核对**：

| 浏览器发的头 | 服务器必须回的头 | 缺失后果 |
|---|---|---|
| `Origin` | `Access-Control-Allow-Origin`（值必须**等于** Origin） | 失败 |
| `Access-Control-Request-Method: GET` | `Access-Control-Allow-Methods` 含 GET | 失败 |
| `Access-Control-Request-Headers: authorization` | `Access-Control-Allow-Headers` 含 authorization | 失败 |
| 前端 `credentials: 'include'` | `Access-Control-Allow-Credentials: true` | 失败 |
| 无 | ACAO 不能是 `*`（带凭据时） | 失败 |

---

## 8. Debug 手册：症状 → 根因 → 修复点

### 8.1 浏览器 DevTools 错误信息 → 根因对照表

| DevTools Console 报错 | 根因 | 修复位置 |
|---|---|---|
| "CORS policy: No 'Access-Control-Allow-Origin' header is present on the requested resource." | 响应缺 ACAO | API 侧加 ACAO |
| "The value of the 'Access-Control-Allow-Origin' header in the response must not be the wildcard '*' when the request's credentials mode is 'include'." | ACAO 是星号但用了凭据 | API 侧改为精确 Origin |
| "The 'Access-Control-Allow-Origin' header has a value that is not equal to the supplied origin." | ACAO 值与 Origin 不一致（常见：用了 $host） | API 侧改用 `$http_origin` |
| "Response contains multiple Access-Control-Allow-Origin headers." | 多层重复添加 | 单一权威层 + hide |
| "Method PATCH is not allowed by Access-Control-Allow-Methods in preflight response." | ACAM 缺方法 | API 侧补 ACAM |
| "Request header field authorization is not allowed by Access-Control-Allow-Headers in preflight response." | ACAH 缺头 | API 侧补 ACAH |
| "Response to preflight request doesn't pass access control check: No 'Access-Control-Allow-Origin' header" | 预检没被短路 / 没带头 | 入口短路 OPTIONS |
| "CORS request external redirect not allowed." | 跨域重定向 | 目标也加头，或消除重定向 |
| 凭据被丢弃 / "Access-Control-Allow-Credentials header is unsupported" | 缺 ACAC | API 侧加 ACAC |
| "Request forbidden by administrative rules" | 浏览器扩展/企业策略拦截 | 与 CORS 无关 |
| Network 里请求 **sent 但 pending 很久**然后失败 | 预检超时（后端没响应 OPTIONS） | 入口短路 OPTIONS |
| **请求根本没发出**（Network 里只有 OPTIONS） | 预检失败被浏览器拦下 | 修预检头 |
| 请求发了但状态是 **(failed)** | 响应缺 ACAO 或被拦 | 看响应头 |
| 请求发了但状态是 **401**，前端却报网络错误 | 401 响应没有 CORS 头（缺 always） | 加 always |
| 同一接口有时成功有时失败（多用户） | 缓存串味，缺 Vary | 加 Vary: Origin + LB 配置 |
| 换浏览器就好（Chrome 挂 Firefox 通） | 浏览器策略差异、第三方 Cookie 拦截 | 看 Firefox ETP / Safari ITP |

### 8.2 curl 复现预检（**最常用的第一步**）

```
#!/usr/bin/env bash
# 用法: cors-preflight-check.sh <url> <origin> [method] [headers]
URL="$1"
ORIGIN="$2"
METHOD="$3"
HDRS="$4"
[ -z "$METHOD" ] && METHOD=GET
[ -z "$HDRS" ] && HDRS=authorization,content-type

echo "== 预检 OPTIONS =="
curl -sk -X OPTIONS "$URL" \
  -H "Origin: $ORIGIN" \
  -H "Access-Control-Request-Method: $METHOD" \
  -H "Access-Control-Request-Headers: $HDRS" \
  -D - -o /dev/null

echo
echo "== 真实请求 =="
curl -sk -X "$METHOD" "$URL" \
  -H "Origin: $ORIGIN" \
  -H "Authorization: Bearer dummy" \
  -D - -o /dev/null
```

**判读顺序**：

1. OPTIONS 的**状态码**是否 2xx？（不是 → 预检短路问题）
2. 有 `Access-Control-Allow-Origin` 吗？值 == Origin 吗？（不是 → ACAO 问题）
3. 有 `Access-Control-Allow-Methods` 吗？含真实 method 吗？
4. 有 `Access-Control-Allow-Headers` 吗？含前端所有自定义头吗？
5. 用凭据时，有 `Access-Control-Allow-Credentials: true` 吗？
6. 有 `Vary: Origin` 吗？
7. 真实请求也带上了同样的 CORS 头吗？（尤其是 4xx/5xx 时）

### 8.3 逐跳对比脚本（定位"哪一跳丢头"）

```
#!/usr/bin/env bash
# 逐跳对比 Access-Control-* 头
ORIGIN="https://www.aibang.com"
for U in \
  "https://www.clienta.com/apiname1/v1/user" \
  "https://www.aibang.com/apiname1/v1/user" \
  "http://kong-dp.internal:8000/apiname1/v1/user" \
  "http://runtime.default.svc.cluster.local:8080/apiname1/v1/user"
do
  echo "=============== $U"
  curl -sk -X OPTIONS "$U" -H "Origin: $ORIGIN" \
    -H "Access-Control-Request-Method: GET" \
    -H "Access-Control-Request-Headers: authorization" \
    -D - -o /dev/null | grep -iE '^(HTTP/|access-control|vary)'
done
```

### 8.4 Nginx 日志增强（把 CORS 上下文写进日志）

默认日志看不到 Origin，出问题时无法判断请求从哪来。增强：

```
log_format cors '$remote_addr [$time_local] "$request" $status '
                'origin="$http_origin" '
                'acrm="$http_access_control_request_method" '
                'acrh="$http_access_control_request_headers" '
                'host="$host" xhost="$http_x_original_host" '
                'upstream=$upstream_addr urt=$request_uri '
                'ref="$http_referer" ua="$http_user_agent" rt=$request_time';

server {
    ...
    access_log /var/log/nginx/access.log cors;
}
```

**用法**：`grep 'origin="https://www.aibang.com"' access.log` 就能筛出所有跨域请求；`origin=""` 说明是同源请求。

### 8.5 Nginx 侧"现地验证"技巧

| 技巧 | 命令 | 用途 |
|---|---|---|
| 看最终生效配置 | `nginx -T` | 确认 map / include 是否真的被加载 |
| 语法自检 | `nginx -t` | 上线前必做 |
| 模拟预检 | `curl -X OPTIONS -H 'Origin: ...' https://host/path` | 复现 |
| 确认预检分支命中 | 临时在 if 里加 `add_header X-Debug-Cors-Preflight 1 always;` | 看响应是否有该头 |
| 看 nginx 收到的原始头 | `tcpdump -i any -A 'tcp port 443' | grep -i origin` | 排查中间设备改头 |
| 对比 LB 前后 | 同一 URL 分别打 LB 与直连后端 | 定位 GCP LB / Squid |

### 8.6 中间设备的"隐形破坏者"

| 设备 | 可能做的事 | 如何确认 |
|---|---|---|
| GCP HTTPS LB | 一般不改 CORS 头，但会做缓存/重定向 | 对比 LB 前后响应头 |
| Cloudflare | 可能缓存；各类改写功能会动响应 | 加 `Vary: Origin` 后看是否还复现 |
| Squid（正向代理） | 缓存响应导致 Origin 串味；reply_header_add / reply_header_replace 可能改头 | 查 squid.conf 的 reply_header_* 指令；本仓库 squid.conf 中 `cache deny all` 是关闭缓存的关键行 |
| Kong | CORS Plugin 自动加头 | `curl 'http://kong-admin:8001/plugins?name=cors'` |
| Envoy / Istio | 可能加 / 改头 | 查 EnvoyFilter |
| WAF / 扫描器 | 可能注入头 | 对比直连应用 vs 直连入口 |

> **Squid 提示**（对齐本仓库 [squid-conf.md](../squid/docs/squid-conf.md)）：你的 Squid 配置里已有 `cache deny all`，这能避免缓存串味；但如果将来开启缓存，**必须**确保上游响应带 `Vary: Origin`，且 Squid 尊重 Vary。

### 8.7 排障决策树

```
浏览器报 CORS 错误
      |
      +-- 是服务端调用吗?(curl/后端) -- 是 --> 不是 CORS 问题，去查网络/证书/超时
      |
      +-- 真实请求发出去了吗？
      |      |
      |      +-- 没发出去(只有 OPTIONS) --> 预检失败
      |      |        |
      |      |        +-- OPTIONS 状态码非 2xx --> 入口层短路 OPTIONS
      |      |        +-- 状态码 2xx 但缺 ACAM/ACAH --> 补预检头
      |      |        +-- 缺 ACAO --> ACAO 逻辑问题(白名单 / $host 用错)
      |      |
      |      +-- 发出去了但 (failed)
      |               |
      |               +-- 响应里有 ACAO 吗？
      |                      |
      |                      +-- 有多个 ACAO --> 多层重复，选一层
      |                      +-- 有 1 个但值不等于 Origin --> 用 $http_origin
      |                      +-- 没有 ACAO --> 逐跳 curl 定位丢头的那一跳
      |
      +-- 状态码是 4xx/5xx 但前端只显示网络错误 --> 加 always
```

---

## 9. 复杂 API 相互调用时的授信设计

### 9.1 先纠正一个概念

> **服务之间的调用（API 调 API）不存在 CORS 问题。**
> CORS 是浏览器强制的同源策略，服务端发出的 HTTP 请求不受它约束。

所以当有人说"API 之间调用报 CORS 错误"时，真正的问题几乎一定是下面之一：

| 真实症状 | 实际根因 |
|---|---|
| 服务端调用返回 401/403 | **认证失败**，不是 CORS |
| 服务端调用返回 502/504 | 下游不可达 / 超时 / TLS 失败 |
| 服务端调用返回 403 且提示需要证书 | mTLS 未配置或证书链不匹配 |
| 服务端调用被代理拦截（administrative rules prohibited） | 企业代理 / 出口 Squid ACL 未放行 |
| 服务端调用被重定向到登录页 | SSO 网关拦截了 XHR（**这个最像 CORS**） |

> **特别提醒**：SSO / OAuth2 网关（如 oauth2-proxy、Keycloak）对未登录请求返回 **302 到登录页**。浏览器会把 302 跟随到登录域，然后报"CORS / 跨域重定向被拒"。此时真实问题是"**会话已失效**"，而不是 CORS。对策：API 返回 **401 + WWW-Authenticate** 而不是 302。

### 9.2 授信方案对比（服务间）

| 方案 | 强度 | 实施成本 | 适用场景 | Nginx 落地难度 |
|---|---|---|---|---|
| **mTLS（双向证书）** | 最高（身份 + 通道加密） | 中（需 CA、证书轮转） | 内部服务间、敏感数据 | 中（见 9.3） |
| **OAuth2 client_credentials** | 高（可审计、可撤销、有 scope） | 中高（需 IdP） | 多团队、多环境 | 低（Kong 有插件；Nginx 用 auth_request） |
| **Signed JWT（服务签名）** | 高（无需共享密钥） | 中 | 已有 IdP / K8s SA | 低 |
| **API Key（静态密钥）** | 中（泄露即失守，无过期） | 低 | 开放平台、低风险内部调用 | 低（header 校验） |
| **IP / CIDR 白名单** | 低（易被 SSRF 绕过） | 低 | 兜底手段 | 低（本仓库已有 geo + map 范式，见 [nginx-map-single-config.md](nginx-map-single-config.md)） |
| **Service Mesh（Istio / Envoy）** | 高（自动 mTLS + 授权策略） | 高 | 已有 Mesh | 低（零代码） |
| **CORS** | **不适用** | 无 | 只用于浏览器 | 无 |

### 9.3 Nginx 落地：mTLS + 客户端身份透传

对齐本仓库已有的 mTLS 范式（[nginx-mtls.md](nginx-mtls.md)、[nginx-map-single-config.md](nginx-map-single-config.md)）：

```
# ---------- http 层：证书 CN 提取与白名单 ----------
map $ssl_client_s_dn $ssl_client_s_dn_cn {
    default                     '';
    '~(^|,)CN=(?<CN>[^,]+)'     $CN;
}

# 只允许这些"服务身份"访问内部 API
map $ssl_client_s_dn_cn $svc_identity_ok {
    default                            0;
    '~^svc-(order|gateway|billing)\.aibang\.com$'   1;
}

server {
    listen 8443 ssl;
    server_name internal-api.aibang.com;

    ssl_certificate           /etc/nginx/ssl/internal.crt;
    ssl_certificate_key       /etc/nginx/ssl/internal.key;

    # 客户端证书：带了就校验，没带先放行到 location 再判
    ssl_client_certificate    /etc/nginx/ssl/ca-chain.crt;
    ssl_verify_client         optional_no_ca;
    ssl_verify_depth          2;

    location /internal/ {
        # 没有合法服务证书 -> 403
        if ($svc_identity_ok = 0) {
            return 403;
        }

        # 把调用方身份透传给下游，供下游做授权
        proxy_set_header X-Client-Cert-CN   $ssl_client_s_dn_cn;
        proxy_set_header X-Client-Verify   $ssl_client_verify;
        proxy_set_header X-Real-IP          $remote_addr;
        proxy_set_header X-Forwarded-For    $proxy_add_x_forwarded_for;

        proxy_pass http://kong-dp.internal:8000;
    }
}
```

**要点**：

| 点 | 说明 |
|---|---|
| `ssl_verify_client optional_no_ca` | 允许"无证书"的请求先进来，再在 location 用 `$svc_identity_ok` 判定（等价于"必须带证书"的语义，但能返回明确的 403 而不是 TLS 层失败） |
| 身份透传 | 用 `X-Client-Cert-CN` 而不是直接信任客户端传来的同名头（否则可伪造）；**入口层必须覆盖该头**（`proxy_set_header` 就是覆盖） |
| 双重校验 | mTLS（通道层）+ 白名单（应用层）+ Kong key-auth（网关层） |
| 与 CORS 的关系 | **互斥**：服务端调用不需要 CORS 头；但同一入口 Nginx 还要服务浏览器，因此 CORS 头仍需存在，**只是对服务端调用无害** |

### 9.4 组合架构：浏览器入口 + 服务间授信同时存在

这是"复杂 API 相互调用"最典型的落地形态：

```
                     浏览器 (Origin: https://www.aibang.com)
                              |  1) OPTIONS 预检
                              v
              +-----------------------------------+
              |  公网入口 Nginx  www.clienta.com       |
              |  - CORS: map 白名单 + 短路 OPTIONS  |  <-- CORS 只在这里
              |  - 清洗下游重复 CORS 头            |
              +-----------------------------------+
                              |  2) mTLS 客户端证书
                              v
              +-----------------------------------+
              |  内部 API 网关 Nginx / Kong          |
              |  - ssl_verify_client on             |  <-- 服务间授信在这里
              |  - X-Client-Cert-CN 透传            |
              |  - key-auth / ACL                   |
              +-----------------------------------+
                 |                    |
                 v                    v
        Runtime A (订单)      Runtime B (计费)
                 |                    |
                 +---- API A 调 API B --+
                        (mTLS / client_credentials)
```

**职责划分表**：

| 通道 | 授信方式 | 谁负责 | 典型配置位置 |
|---|---|---|---|
| 浏览器 → 入口 Nginx | **CORS**（不是认证，是"允许读取响应"） | 入口 Nginx / Kong CORS Plugin | 入口 Nginx 的 `map` + `add_header` |
| 浏览器 → API（认证） | Cookie / Bearer Token / OIDC | 应用 + IdP | 应用；入口 Nginx 透传 |
| 入口 Nginx → Kong | mTLS 或内网 IP | 入口 Nginx | `ssl_verify_client` + `proxy_ssl` |
| API A → API B | **mTLS / client_credentials / API Key** | 调用方 + 被调方 | 调用方 Nginx / 应用；被调方 Nginx 校验 |

### 9.5 服务间调用的 Nginx 三种落地方式

**方式 1：mTLS（推荐，见 9.3）**

**方式 2：静态 API Key（校验 header）**

```
map $http_x_api_key $api_key_ok {
    default                        0;
    '~^svc-order-[0-9a-f]{32}$'   1;
}

server {
    ...
    location /internal/ {
        if ($api_key_ok = 0) { return 403; }
        proxy_pass http://kong-dp.internal:8000;
    }
}
```

> **注意**：静态 key 一旦泄露即可无限使用。生产上建议"短期 key + 定期轮转"，并把 key 放在 **header** 而不是 query（避免进日志）。

**方式 3：转发到 IdP 校验（OAuth2 client_credentials / JWT）**

Nginx 本身不做 JWT 校验，常见做法是把校验委托给 Kong / Envoy / IdP：

```
server {
    location /internal/ {
        # 交给上游网关校验 token（Nginx 只做转发）
        proxy_pass http://kong-dp.internal:8000;
        proxy_set_header Authorization $http_authorization;
    }
}
```

或用 `auth_request` 调一个内网鉴权服务：

```
location /internal/ {
    auth_request /_verify_token;
    proxy_pass http://kong-dp.internal:8000;
}

location = /_verify_token {
    internal;
    proxy_pass http://idp.intranet/verify;
    proxy_pass_request_body off;
    proxy_set_header Content-Length '';
    proxy_set_header X-Original-URI $request_uri;
}
```

### 9.6 服务间调用的常见坑

| 坑 | 表现 | 解法 |
|---|---|---|
| 证书链不完整 | 握手失败（无法获取本地签发者证书） | `ssl_client_certificate` 要给**完整链**（CA + 中间 CA） |
| 客户端不发送证书 | 403 / TLS 失败 | 客户端配置 `ssl_cert` / `ssl_key`；服务端 `ssl_verify_client on` |
| SNI 不匹配 | 握手失败 | `proxy_ssl_server_name on` + `proxy_set_header SNI xxx` |
| 用 IP 直连但证书是域名 | 校验失败 | 用域名 + `proxy_ssl_name` 指定 |
| 服务间调用走公网入口 | 多一跳、暴露公网、可能撞 CORS | 内部走 ClusterIP / 内网域名，不经公网 LB |
| 递归调用（API A → B → A） | 死循环、栈溢出 | 传递并校验 `X-Correlation-Id` / 调用深度头 |
| 服务间请求被 SSO 网关 302 | 前端看到"跨域重定向" | 内部路径排除 SSO；或让 API 返回 401 |
| 出口 Squid ACL 拦截 | 403（administrative rules prohibited） | 检查 squid.conf 的 `http_access` 顺序（见 [squid-conf.md](../squid/docs/squid-conf.md)） |

---

## 10. 安全红线（CWE-942 / CWE-16）

### 10.1 绝对禁止的写法

| # | 禁止写法 | 后果 |
|---|---|---|
| 1 | `add_header Access-Control-Allow-Origin '*';` 加 `Access-Control-Allow-Credentials: true;` | 浏览器拒绝，但**配置本身就是漏洞**（CWE-942） |
| 2 | `add_header Access-Control-Allow-Origin '$http_origin';`（无白名单） | 任意站点可读你的 API 数据 + 带 Cookie → **全站沦陷** |
| 3 | `if ($http_origin ~* 'example')`（未锚定、未转义） | 正则注入，攻击者可构造匹配 Origin |
| 4 | 白名单写成通配域名但没转义点 | 实际匹配的是"任意字符 + 域名 + 任意字符 + 后缀" |
| 5 | 内部管理接口也开放 CORS | 扩大暴露面 |
| 6 | 把 ACAO 写成 null | 沙箱 iframe / 某些隐私场景会发 `Origin: null`，等于放开给本地文件 |
| 7 | 入口 Nginx 写死 ACAO、应用里另有一份 | 两处不一致，容易绕过 |

### 10.2 正确写法（本文模板 A 的三点保证）

1. **白名单用 `map` 精确正则匹配**，未命中返回空字符串 → **不输出 ACAO**（而不是输出一个错的 Origin）。
2. **锚定首尾**，正则里的点号必须转义。
3. **凭据模式下不使用星号**。

### 10.3 审计建议

| 检查项 | 方法 |
|---|---|
| 全网搜索是否有人写了星号 | 在配置仓库 grep 'Access-Control-Allow-Origin' |
| 检查是否有"回显但无白名单" | grep 'http_origin' conf.d/ 逐条看是否有 map 白名单 |
| 检查多层重复 | 对每个对外 URL 执行 curl，看响应头里 ACAO 出现几次 |
| 检查错误响应是否有 CORS 头 | curl 一个必定 401/404 的路径 |
| 检查缓存是否串味 | 用两个不同 Origin 各请求一次，对比 ACAO 值 |

---

## 11. 上线前检查清单

### 11.1 设计阶段

- [ ] UI 与 API 是否**必须**跨域？如果不是 → 走**同源网关**（场景 1），彻底消灭 CORS
- [ ] 是否只有一个前端在用？如果是 → 只允许**一个精确 Origin**，不要用通配
- [ ] 是否需要携带 Cookie？如果是 → 确认 `SameSite=None; Secure` 或改同源
- [ ] 服务间调用是否误用 CORS 解决？→ 改用 mTLS / client_credentials
- [ ] 谁是**唯一权威层**（Nginx 还是 Kong 或应用）？写进架构文档

### 11.2 配置阶段

- [ ] `map` 白名单带首尾锚定 + 正则转义
- [ ] 所有 CORS 头都带 `always`
- [ ] OPTIONS 在入口层短路，返回 204
- [ ] ACAH 列全前端所有自定义头（Authorization / Content-Type / X-Request-Id / traceparent 等）
- [ ] ACAM 列全要用的方法
- [ ] 带凭据时 ACAO 是精确值 + ACAC true
- [ ] 加 `Vary: Origin`（**包括 OPTIONS 响应**）
- [ ] 下游重复头用 `proxy_hide_header` 清洗
- [ ] 公网入口 + 内网入口**都配了**
- [ ] ACAO 用 `$http_origin` 而非 `$host`
- [ ] `nginx -t` 通过 + `nginx -T` 确认 map/include 生效

### 11.3 验证阶段

- [ ] curl 复现预检：状态码 2xx + ACAO/ACAM/ACAH 齐全
- [ ] curl 真实请求：200 + ACAO + Vary
- [ ] curl 错误路径（401/404/500）：**也要有** ACAO
- [ ] 用**两个不同的 Origin** 各测一次，确认 ACAO 分别回显正确
- [ ] 浏览器 DevTools：预检 204 → 真实请求 200 → 响应可读
- [ ] Chrome / Firefox / Safari 各测一遍（Cookie 场景尤其重要）
- [ ] 预检次数验证：设置 `Access-Control-Max-Age` 后，刷新页面第二次不应再发 OPTIONS
- [ ] 确认 LB/CDN 未缓存掉带 Origin 的响应

### 11.4 运行期

- [ ] Nginx 日志记录 `$http_origin`
- [ ] 监控 CORS 失败率（前端上报）
- [ ] Origin 白名单变更走变更流程（新增前端域名要同步）

---

## 12. Header 速查表

| Header | 方向 | 作用 | 必需条件 |
|---|---|---|---|
| `Origin` | 请求 | 发起方的 origin | 浏览器自动带 |
| `Access-Control-Request-Method` | 请求（预检） | 真实请求要用的方法 | 浏览器自动带 |
| `Access-Control-Request-Headers` | 请求（预检） | 真实请求要用的自定义头 | 浏览器自动带 |
| `Access-Control-Allow-Origin` | 响应 | 允许哪个 origin 读响应 | 必返（值必须精确等于 Origin） |
| `Access-Control-Allow-Credentials` | 响应 | 允许携带 Cookie / 凭据 | 用凭据时必返 true，且 ACAO 不能是星号 |
| `Access-Control-Allow-Methods` | 响应 | 允许哪些 method | 预检必需 |
| `Access-Control-Allow-Headers` | 响应 | 允许哪些请求头 | 预检必需 |
| `Access-Control-Expose-Headers` | 响应 | 允许 JS 读取哪些响应头 | 想让前端读 X-Trace-Id 时必返 |
| `Access-Control-Max-Age` | 响应 | 预检结果可缓存秒数 | 可选（减少预检） |
| `Vary: Origin` | 响应 | 告诉缓存响应随 Origin 变化 | **强烈建议** |

### 12.1 Nginx 指令与 HTTP 头对照

| Nginx 指令 | 对应头 |
|---|---|
| `add_header Access-Control-Allow-Origin ... always;` | ACAO |
| `add_header Access-Control-Allow-Credentials ... always;` | ACAC |
| `add_header Access-Control-Allow-Methods ... always;` | ACAM |
| `add_header Access-Control-Allow-Headers ... always;` | ACAH |
| `add_header Access-Control-Expose-Headers ... always;` | ACEH |
| `add_header Access-Control-Max-Age ... always;` | ACMA |
| `add_header Vary 'Origin' always;` | Vary |
| `proxy_hide_header Access-Control-Allow-Origin;` | 剥掉下游同名头 |
| `map $http_origin $cors_origin { ... }` | 生成 ACAO 的值 |

### 12.2 预检缓存时长参考

| 浏览器 | 默认 Max-Age | 上限 |
|---|---|---|
| Chromium | 5 秒 | 7200 秒（2 小时） |
| Firefox | 5 秒 | 86400 秒（实际以服务端返回为准） |
| Safari | 5 秒 | 视版本而定 |

> **运维建议**：返回 3600~86400 秒，可把"每次页面操作一次预检"降为"每小时一次"，显著降低入口层 CPU 与后端压力。

---

## 附录 A：Kong CORS Plugin

Kong CORS Plugin 的行为要点：

| 行为 | 说明 |
|---|---|
| 预检短路 | 收到 OPTIONS 且匹配 origins 时，**直接返回**（不转发上游），状态码由 `config.preflight_continue_status` 决定 |
| origins 匹配 | 精确匹配或正则；不匹配则**不加** ACAO（安全默认） |
| credentials | `config.credentials=true` 时返回 ACAC: true |
| 重复头风险 | 若上游（应用）也返回 ACAO，Kong 默认会**追加**，导致响应里有两个 ACAO → 浏览器拒绝。解法：应用侧不返回 ACAO，或在 Kong 用 response-headers 插件去重 |
| 与 Nginx 叠加 | 同上，**二选一** |

查询与挂载：

```
# 查看已挂载的 CORS 插件
curl 'http://kong-admin:8001/plugins?name=cors'

# 按 Service 挂载
curl -X POST http://kong-admin:8001/services/apiname1/plugins \
  --data 'name=cors' \
  --data 'config.origins=https://www.aibang.com' \
  --data 'config.credentials=true' \
  --data 'config.max_age=86400'

# 删除
curl -X DELETE http://kong-admin:8001/plugins/plugin-id
```

> 开源版 Kong 的 CORS Plugin 在"按 Route 生效 + 只对特定 method 生效"的组合上能力有限；企业版支持更多定制。

---

## 附录 B：Squid 作为出口代理时的注意事项

你的 Squid 是**正向代理**（`http_port 3128`，见 [squid-conf.md](../squid/docs/squid-conf.md)），主要影响**服务间出网**，而不是浏览器入口。与 CORS 的交集只有两点：

| 交集 | 说明 | 建议 |
|---|---|---|
| 缓存串味 | Squid 缓存了带 ACAO 的响应，另一 Origin 拿到同样的响应 | 保持 `cache deny all`（你当前配置已经是）；若要开缓存，确保上游带 `Vary: Origin` 且 Squid 尊重 Vary |
| 头改写 | `reply_header_add` / `reply_header_replace` 可能动 CORS 头 | 检查 squid.conf 中是否有 `reply_header_*` 指令 |

若要用 Squid 统一加 CORS 头（例如所有出网 API 都从 Squid 走）：

```
# squid.conf（示意）
reply_header_add Access-Control-Allow-Origin https://www.aibang.com
reply_header_add Vary Origin
```

> **但**：Squid 是**正向代理**，浏览器不会经由它访问你的 API，所以这条路只在"浏览器流量也经 Squid"时才成立。正常架构下 CORS 应该由**入口 Nginx**负责。

---

## 附录 C：本地文档索引

| 文档 | 位置 | 关联点 |
|---|---|---|
| Access-Control-Allow-Origin.md | [同目录](Access-Control-Allow-Origin.md) | 基础配置与 CWE-942 |
| a-c-a-o.md | [同目录](a-c-a-o.md) | 多层代理下 ACAO 来源排查（含 Kong / Squid 链路） |
| nginx-header.md | [同目录](nginx-header.md) | 响应头整体调试方法 |
| nginx-map-single-config.md | [同目录](nginx-map-single-config.md) | map / geo 白名单范式 |
| nginx-mtls.md | [同目录](nginx-mtls.md) | mTLS 基础 |
| nginx-proxy_hide_header.md | [同目录](nginx-proxy_hide_header.md) | 清洗下游头 |
| nginx-log.md | [同目录](nginx-log.md) | 日志格式增强 |
| squid-conf.md | [squid/docs/](../squid/docs/squid-conf.md) | Squid 配置 |
| cross-nginx-header.md | [safe/cross-site/](../../safe/cross-site/cross-nginx-header.md) | 公网入口 Host 改写架构 |
| cross-analysis.md | [safe/cross-site/](../../safe/cross-site/cross-analysis.md) | 跨站 Cookie / SameSite |
| samesite-deep-dive.md | [safe/cross-site/](../../safe/cross-site/samesite-deep-dive.md) | SameSite 深度 |
| nginx-header-violation-cwe-16.md | [safe/cwe/](../../safe/cwe/nginx-header-violation-cwe-16.md) | 头配置违规 |
| cwe-16-nginx.md | [safe/cwe/](../../safe/cwe/cwe-16-nginx.md) | CWE-16 与 Nginx |
| ingress-snippet.md | [gcp/network/ingress/](../../../gcp/network/ingress/ingress-snippet.md) | Ingress 侧配置 |

---

## 13. 第三方 UI（他方平台，如 AWS）调用我们的 API

> 场景：**UI 由对方平台维护并托管**（例如 AWS 上的一套应用），**API 在我们平台**（GCP）。
> 双方域名不同（对方 = `https://partner.example.com`，我们 = `https://api.aibang.com`）。
> 我们的角色是**平台方**，只负责 API。

### 13.1 结论先说

| 你的疑问 | 答案 |
|---|---|
| 对方站点需要做任何 CORS 配置吗？ | **不需要，一行都不用**。对方站点不产生也不消费 CORS 响应头 |
| 我们 API 侧配了就够吗？ | **够**。CORS 是**响应侧**机制，只有被调用方能返回 `Access-Control-*` |
| 对方的 AWS（CloudFront / S3 / EC2）需要配 CORS 吗？ | **不需要**。S3 / CloudFront 的 CORS 配置只管"谁可以读你桶里的静态资源"，与"你的 JS 能不能读我们 API 的响应"是两回事（**最常见的误解**） |
| 那 UI 侧到底要不要做点啥？ | **不用配 CORS**，但有 **3 件事需要与我们对齐**（见 13.5）：① 精确的 Origin 域名清单；② 是否用 Cookie 凭据；③ 用到哪些自定义请求头 |
| 什么情况下会 trigger CORS？ | 无论对方平台是谁，只要 **浏览器发起的请求跨源**，且我们没返回正确的 CORS 头，就会触发。对方平台是什么、部署在哪，**不影响这个判定** |
| 什么情况下要**对方**动手？ | 只有一种：**第三方 Cookie 被浏览器策略拦截**（Firefox ETP / Safari ITP / Chrome 3PC 弃用）→ 只能让对方改用 Bearer Token 认证，或改成"他们的 BFF 代理转发" |

### 13.2 浏览器到底做了什么（对方站点 + 我们的 API）

```
  对方浏览器（用户在 partner.example.com 上打开页面）
      |
      |  1) 页面 JS 发起 fetch 到我们 API
      |     浏览器自动带上:  Origin: https://partner.example.com
      |     若带 Authorization / JSON -> 先发预检
      v
  +------------------------------------------------------+
  |  预检 OPTIONS https://api.aibang.com/v1/user            |
  |  请求头: Origin / ACRM / ACRH                          |
  +------------------------------------------------------+
      |  (注意：AWS / CloudFront / S3 完全不在这条路径上)
      v
  +------------------------------------------------------+
  |  我们的入口 Nginx (GCP)  <- CORS 只在这里判定         |
  |  回: 204 + ACAO + ACAM + ACAH + ACAC + Vary           |
  +------------------------------------------------------+
      |
      v
  浏览器校验通过 -> 发出真实请求 -> 我们返回业务数据
```

**关键认知**：

1. CORS 是**浏览器与我们 API 之间的握手**，对方的服务器（AWS）不参与这条请求链路。
2. 对方平台唯一的作用是"把页面送到浏览器手里"；页面里的 JS 怎么调我们，是**浏览器**发起的事。
3. 因此**排障点在我们这边**：只要我们的 API 正确返回 CORS 头，对方不配置任何东西也能跑通。

### 13.3 我们（API 侧）必须做的四件事

| # | 动作 | 落地 | 不做的后果 |
|---|---|---|---|
| 1 | 把对方的 Origin **精确**加入白名单 | 入口 Nginx 的 `map` 块 | 响应无 ACAO → 浏览器拒绝，前端报"缺少 Access-Control-Allow-Origin" |
| 2 | 预检短路 + 返回完整预检头 | 入口 Nginx：`if ($request_method = 'OPTIONS')` 分支返回 204 | 对方只要用了 Bearer Token 或 JSON body 就一定预检；预检 405 → 真实请求根本不发 |
| 3 | 所有 CORS 头带 `always` 与 `Vary: Origin` | 入口 Nginx | 4xx/5xx 响应没 CORS 头 → 真实错误码被"网络错误"掩盖；缓存串味 → 时好时坏 |
| 4 | 单一权威层 + 下游 `proxy_hide_header` | 入口 Nginx（Kong / 应用侧不重复加） | 多个 ACAO → 浏览器直接拒绝 |

配置形态与内部自用完全一样，只是**白名单里多几个第三方域名**：

```
map $http_origin $cors_origin {
    default                                            '';
    # 我方 UI
    '~^https://(www|app|console)\.aibang\.com$'         $http_origin;
    # 第三方平台 UI（对方提供的确切域名）
    '~^https://partner\.example\.com$'                  $http_origin;
    '~^https://(www|app)\.partner\.example\.com$'      $http_origin;
    # 对方其它环境（预发 / 灰度）
    '~^https://staging\.partner\.example\.com$'         $http_origin;
}
```

> **注意**：白名单必须**逐个列举**，不要图省事写通配（详见 13.8 的多租户方案与风险）。

### 13.4 与对方对接的确认清单（可直接发给对方）

| # | 需要对方确认 | 为什么需要 | 影响我们哪条配置 |
|---|---|---|---|
| 1 | **页面 URL 的完整 Origin**（协议 + 域名 + 端口） | 浏览器发的 `Origin` 就是它 | 白名单条目 |
| 2 | 是否有**多个**对外域名（主域 / www / 灰度 / 预发 / 嵌入式 / App WebView） | 每个都是不同的 Origin，都要加 | 白名单条目数量 |
| 3 | 是否用 **Cookie 凭据**（`credentials: 'include'`） | 决定我们是否必须返回 ACAC: true、ACAO 能否用星号 | ACAC + Cookie 属性 |
| 4 | 是否带 **自定义请求头**（Authorization / X-Tenant-Id / X-Request-Id 等） | 决定预检 `Access-Control-Allow-Headers` 列表 | ACAH |
| 5 | 请求的 **Content-Type**（JSON 还是表单） | JSON 会触发预检 | 是否需要短路 OPTIONS |
| 6 | 是否会用 **HTTP** 页面或 **HTTP** API | 混合内容会被浏览器直接拦 | 与 CORS 无关，但要提前说清 |
| 7 | 是否由他们自己的 **BFF 代理**转发到我们 | 若有，则变成服务间调用，**完全不需要 CORS** | 授信方式变成 mTLS / API Key |
| 8 | 调用频率与并发量 | 决定 Max-Age 与是否需要 CDN 缓存 | ACMA |

### 13.5 UI 侧到底要做什么（**不是 CORS 配置**）

| # | 对方要做的事 | 性质 | 说明 |
|---|---|---|---|
| 1 | 把他们页面 URL 告诉我方 | **信息同步** | 我们要把它加进白名单。没有这一步，我们只能放行未知域名（= 安全漏洞）或全部拒绝（= 功能不通） |
| 2 | 明确是否使用 Cookie 凭据 | **协议约定** | 若用 Cookie：他们必须 `credentials: 'include'`；我们必须发 `Set-Cookie; SameSite=None; Secure` |
| 3 | 告知自定义请求头清单 | **协议约定** | 我们要逐个写进 ACAH；漏一个就预检失败 |

> **不需要**对方做的事：不需要在 AWS / CloudFront / S3 上配 CORS；不需要在他们的后端加任何响应头；不需要他们代理我们的 API。
> **他们唯一可能需要做的技术动作**：如果他们选择使用 Cookie 凭据，而目标用户的浏览器启用了第三方 Cookie 拦截，则他们必须改成 Token 认证（见 13.6）。

### 13.6 第三方 UI 场景的隐形坑（多为对方侧问题，但我们要能识别）

| 现象 | 归因 | 我们侧对策 | 对方侧对策 |
|---|---|---|---|
| 浏览器报 Mixed Content（页面 https，API http） | 混合内容 | 我们的 API 必须 https | 页面必须 https |
| Firefox / Safari 下 Cookie 不带、接口返回未登录 | **第三方 Cookie 被浏览器策略拦截**（Firefox ETP / Safari ITP / Chrome 3PC 弃用） | 若必须用 Cookie：`Set-Cookie: sid=xxx; SameSite=None; Secure; HttpOnly`（必须是 Secure，否则整条被拒） | **强烈建议改用 Bearer Token**（唯一能彻底规避浏览器策略的做法） |
| 我方返回 302 到登录页，浏览器报"跨域重定向被拒" | SSO 网关拦截了 XHR | API 对未认证请求返回 **401 + WWW-Authenticate**，不要 302 | 同左 |
| 偶发失败、刷新又好了 | 我们的 CDN / LB 缓存了带旧 Origin 的响应 | 响应加 `Vary: Origin`；OPTIONS 响应禁缓存 | 无 |
| 对方的浏览器扩展 / 企业策略拦了预检 | 预检根本没到我们 | 无 | 换浏览器 / 关扩展 |
| 对方的 UI 是 iframe 嵌在我们页面里 | 被我们的 `X-Frame-Options` / CSP `frame-ancestors` 拦 | 那是**点击劫持**防护，不是 CORS；按需放行对方域名 | 无 |
| 对方的 UI 走他们自己的 BFF 代理再调我们 | **服务端调用，无 CORS** | 改用 mTLS / API Key 授信（见第 9 章） | 配合出证书 / 密钥 |

### 13.7 我方排障检查点（按顺序做，5 分钟定位）

| 步骤 | 动作 | 判读 |
|---|---|---|
| 1 | 从我方 Nginx / Kong 日志拿到**真实的 `Origin`**（不是猜的） | 日志里没有 Origin？先加 log_format（见 §8.4） |
| 2 | 比对白名单：真实 Origin 是否命中 `map` | 没命中 → **我方问题**：加白名单。注意协议、www、端口要完全一致 |
| 3 | curl 复现预检（用 `cors-preflight-check.sh`） | 状态码非 2xx → 我方要短路 OPTIONS；缺 ACAO / ACAM / ACAH → 我方补头 |
| 4 | 看真实请求响应头里 ACAO 是否**恰好等于** Origin | 不等 → 多半用了 `$host`，或多了一层重复 |
| 5 | 4xx / 5xx 路径也 curl 一次 | 没 ACAO → 加 `always` |
| 6 | 确认是否带凭据 | 带凭据却 ACAO 是星号 → 我方改精确值 + ACAC |
| 7 | 若以上全 OK 仍然失败 | 大概率是**对方侧**：第三方 Cookie 策略 / 混合内容 / 浏览器扩展 / 他们的预检没发出来 → 让他们用无痕窗口、关扩展、打印 Network 里是否有 OPTIONS |

**责任判定表**：

| 判据 | 责任方 |
|---|---|
| 我方响应里没有 ACAO / 预检不通过 / ACAO 值不对 / 4xx 缺头 | **我方（API 侧）** |
| 我方响应完全正确，但浏览器仍拒绝，且请求用 Cookie 凭据 | **对方（UI 侧）**：第三方 Cookie 策略 |
| 我方响应完全正确，请求根本没发到我们（我们的日志里没有记录） | **对方（UI 侧）**：预检被扩展 / 策略拦，或他们的 JS 逻辑问题 |
| 我方响应完全正确，浏览器报 Mixed Content | **对方（UI 侧）**：页面是 http |

### 13.8 多租户开放平台：Origin 白名单怎么动态管

当对方是**开放平台**（每个客户一个自己的域名）时，白名单不能手工维护。三种落地：

**方案 A：生成配置文件 + 定期 reload（最简单，推荐）**

```
# 1) 由控制面服务导出（每 10 分钟或按事件）
#    /etc/nginx/conf.d/generated/cors-tenant-a.conf
map $http_origin $cors_tenant_origin {
    default  '';
    '~^https://tenant-a\.example\.com$'  $http_origin;
}

# 2) 主配置 include 所有租户文件
include /etc/nginx/conf.d/generated/cors-tenant-*.conf;

# 3) reload
nginx -t && nginx -s reload
```

| 要点 | 说明 |
|---|---|
| 白名单来源 | 数据库里的"租户注册域名"表；注册时校验域名归属（DNS 验证），避免冒名 |
| 生效延迟 | reload 有秒级延迟；对时效敏感的租户先用"临时放行 + 事后清理" |
| 数量上限 | 单个 map 条目过多会拖慢 reload，建议按租户分片 |

**方案 B：Nginx + njs 实时查外部存储**

```
# 需要 nginx -V 含 --add-module=njs
js_set $cors_origin_lookup $cors_origin_lookup;
js_set $cors_origin_lookup.text "...";
```

> 适合"必须秒级生效"的场景；代价是每请求一次外部查询（用本地缓存 + TTL 兜底）。

**方案 C：Kong CORS Plugin + Admin API 动态挂载**

| 优点 | 缺点 |
|---|---|
| 增删租户即时生效（API 调用） | 每个租户一个 plugin 实例，量大时管理面压力大 |

**安全红线（无论哪种方案）**：

| 禁止 | 原因 |
|---|---|
| 通配域名 + `Access-Control-Allow-Credentials: true` | 任意站点可带用户 Cookie 读你的响应 → 全站沦陷 |
| 只按"顶级域相同"放行（例如任意子域） | 攻击者注册一个冒名子域即可绕过 |
| 不做域名归属校验就自动放行 | 冒名攻击 |
| 不记录放行审计日志 | 出事无法追溯 |

**折中建议**：若必须"一次放行整个租户域"，至少做到 ① 域名归属验证 ② 禁止 credentials ③ 对该租户单独限速与审计 ④ 定期复核。

### 13.9 本章小结

1. **对方站点零 CORS 配置**；CORS 全部由我们 API 侧负责。
2. **我们侧四个动作**：白名单精确列举对方 Origin、预检短路、`always` 与 `Vary`、单点权威。
3. **对方侧三件事**：告诉我们 Origin 清单、确认是否用 Cookie、确认自定义请求头清单。
4. **唯一需要对方动手的情形**：第三方 Cookie 被浏览器策略拦截 → 改用 Bearer Token，或由他们的 BFF 代理转发（服务端调用，无 CORS）。
5. **排障顺序**：先取真实 Origin → 比对白名单 → curl 复现预检 → 看真实响应头 → 判责任方（对照 §13.7 责任判定表）。

---

## 结语：三句话记住

1. **CORS 是 API 侧的事**：`Access-Control-*` 必须由被调用方返回；UI 侧只能"规避触发"。
2. **加在一处、覆盖所有入口**：入口 Nginx 用 `map` 白名单 + `add_header ... always` + 短路 OPTIONS + `Vary: Origin`，下游用 `proxy_hide_header` 清洗。
3. **服务间调用不靠 CORS**：用 mTLS / client_credentials / API Key / Service Mesh 做授信；遇到"像 CORS 的报错"先查 302 重定向、401、mTLS 与出口代理 ACL。
