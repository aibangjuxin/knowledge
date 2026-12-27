
# CORS 统一实战手册：场景 → 定位 → Nginx 白名单配置

> **文档版本**: 1.0.0
> **更新日期**: 2026-05-12
> **定位**: 把 CORS 相关的问题收敛成**一份**可执行的文档 —— 每个场景会出现什么 CORS 问题、怎么定位、**Nginx 的白名单改在哪一行**、改完怎么验证
> **合并来源**: [a-b-c-cors.md](a-b-c-cors.md)、[cors-chain-locate.md](cors-chain-locate.md)、[cros-whitelist.md](cros-whitelist.md)、[cross-nginx-header.md](file:///Users/lex/git/gcp/safe/cross-nginx-header.md)、[nginx-cors-deep-dive.md](nginx-cors-deep-dive.md)
> **配套脚本**: [cors-preflight-check.sh](cors-preflight-check.sh)（预检自检）、[cors-chain-probe.sh](cors-chain-probe.sh)（逐跳探针）、[nginx-cors-snippet.conf](nginx-cors-snippet.conf)（可直接落地的配置）

---

## Table of Contents

0. [一页速览](#0-一页速览)
1. [心智模型：先把三件事说清](#1-心智模型先把三件事说清)
2. [场景总表：每种场景改哪里](#2-场景总表每种场景改哪里)
3. [定位手册：出问题怎么查](#3-定位手册出问题怎么查)
4. [Nginx 白名单配置](#4-nginx-白名单配置)
5. [落地清单：改什么文件、加什么、怎么验](#5-落地清单改什么文件加什么怎么验)
6. [验证脚本与自检](#6-验证脚本与自检)
7. [归因决策树](#7-归因决策树)
8. [架构规避：从源头消除 CORS](#8-架构规避从源头消除-cors)
9. [安全红线](#9-安全红线)
10. [上线检查清单](#10-上线检查清单)
- [附录 A：配套文件与源文档索引](#附录-a配套文件与源文档索引)

---

## 0. 一页速览

### 0.1 三条铁律（贯穿全文）

| # | 铁律 | 推论 |
|---|---|---|
| 1 | **CORS 只发生在"浏览器发起的跨域请求"上** | 服务端到服务端（A→B、B→C）**根本没有 CORS**，不要为它加白名单 |
| 2 | **谁被浏览器直接调用，谁的链路就要配 CORS**；**整条链路只配一层** | B、C 被直连则两条链路各配一次；同一条链路里 Nginx 与 Kong 只能选一个 |
| 3 | **白名单里填的是"页面 Origin"，不是"调用我的服务"**；白名单**不是访问控制** | 白名单只是决定"要不要在响应里带 ACAO 头"，真正拦截的是浏览器；后端鉴权仍必须做 |

### 0.2 场景 → 配置位置 一览

| 场景 | UI（页面 Origin） | 被调用方 | 有 CORS？ | 白名单填什么 | 改哪个 Nginx |
|---|---|---|---|---|---|
| S1 同域不同路径 | `https://www.aibang.com` | `https://www.aibang.com/api` | 否 | 不需要 | 只需加一个 `location /api/` 转发 |
| S2 跨域简单 GET | `https://www.aibang.com` | `https://api.aibang.com` | **是** | `https://www.aibang.com` | **B 链路** Nginx（api.aibang.com） |
| S3 跨域 + Bearer Token | `https://www.aibang.com` | `https://api.aibang.com` | **是**（预检） | 同上 | **B 链路** Nginx，必须短路 OPTIONS |
| S4 跨域 + Cookie 凭据 | `https://www.aibang.com` | `https://api.aibang.com` | **是** | 同上 | **B 链路** Nginx + Cookie 属性 |
| S5 公网入口 + Host 改写 | `https://www.aibang.com` | `https://www.clienta.com` | **是** | 同上 | **C 链路** Nginx（`www.clienta.com`） |
| S6 浏览器同时直连 B 和 C | `https://www.aibang.com` | B 与 C 两个域名 | **是**（各自独立校验） | 两边都填 A 的 Origin | **B、C 两条链路** Nginx 都要配 |
| S7 A→B→C 链式 | `https://www.aibang.com` | 只直连 B | **只有第一跳** | 只在 B 链路填 A 的 Origin | **只改 B 链路**；C 无需 CORS |
| S8 第三方 UI（AWS）调我们的 API | `https://partner.example.com` | `https://api.aibang.com` | **是** | 对方的 Origin | **我方** Nginx（对方零配置） |
| S9 服务间调用 B→C | 无浏览器 | C | **否** | 不需要 | **不改**；改的是 mTLS / API Key / 超时 |
| S10 同源网关 / BFF | `https://www.aibang.com` | 同域路径 | 否 | 不需要 | A 侧加转发 |

> **一句话**：**"浏览器直连了谁，就去谁的链路上把页面 Origin 加进白名单"**。链式的中间跳、服务间调用，一概不管。

### 0.3 出问题时的第一动作

| 问题 | 答案 |
|---|---|
| CORS 的"错误码"是什么？ | **没有**。它是浏览器策略判定，不是 HTTP 状态码。形态一真实状态码通常是 **200**；形态二是上游给的 **401/403/500/502/504**。**502 是链式里最常见的"伪 CORS"信号，但它不是 CORS 的错误码** |
| 第一步做什么？ | **curl 复现拿到真实状态码**（浏览器看不到 body，curl 能看到） |
| 第二步做什么？ | **画链路图，标出每一跳的客户端**，找出"浏览器直连的端点"有几个 |
| 第三步做什么？ | **形态判定**：形态一（头不对）→ 改白名单；形态二（上游错被掩盖）→ 改上游跳，A 侧补 `always` |

---

## 1. 心智模型：先把三件事说清

### 1.1 Origin 的定义与"跨域"判定

**Origin = scheme + host + port**，指**发起请求的页面地址**，不是被调用方的地址。

| 页面 Origin | 目标 | 是否跨域 | 原因 |
|---|---|---|---|
| `https://www.aibang.com` | `https://api.aibang.com` | **是** | host 不同（即使同一主域） |
| `https://www.aibang.com` | `https://www.clienta.com` | **是** | host 不同 |
| `https://www.aibang.com` | `http://www.aibang.com` | **是** | scheme 不同 |
| `https://www.aibang.com` | `https://www.aibang.com:8443` | **是** | port 不同 |
| `https://www.aibang.com` | `https://www.aibang.com/api/b` | **否** | 同源 |

> 路径、query、fragment 不影响判定。`www` 与非 `www` 是不同 host；浏览器**不**按注册域放宽。

### 1.2 CORS 只约束浏览器

| 调用方 | 受同源策略约束？ | 需要 CORS 头？ | 出错表现 |
|---|---|---|---|
| 浏览器 JS（fetch / XHR / axios） | 是 | **需要** | Console 报 CORS 错误，JS 读不到 body |
| 服务端 HTTP Client（curl / Java HttpClient / requests） | **否** | **不需要** | 无 CORS 概念，只有 401/502/504 等常规错误 |
| WebSocket | 不受同源策略，但受 **Origin 白名单**校验 | 需要 Origin 白名单 | 连接被拒 |
| img / script / link 资源 | 部分 | 通常不需要 | 静默失败 |

> **推论**：团队里报的"CORS 报错" 100% 来自浏览器。服务端链路的问题归到"鉴权 / 连接 / 超时 / 证书 / 重定向"。

### 1.3 场景拆分：A UI 调 B / C 的四种调用关系

```mermaid
graph LR
    U["User Browser<br/>Origin: https://www.aibang.com"] -->|"① 跨域 XHR/fetch<br/>需要 CORS"| LB_B["GCP LB TLS<br/>api.aibang.com"]
    U -->|"② 跨域 XHR/fetch<br/>需要 CORS (仅浏览器直连时)"| LB_C["GCP LB TLS<br/>www.clienta.com"]

    subgraph BCHAIN["B API 链路"]
        LB_B --> NB[Nginx]
        NB --> SB[Squid]
        SB --> KB[Kong DP]
        KB --> RB[Runtime B]
    end

    subgraph CCHAIN["C API 链路"]
        LB_C --> NC[Nginx]
        NC --> SC[Squid]
        SC --> KC[Kong DP]
        KC --> RC[Runtime C]
    end

    RB -.->|"③ 服务端调用<br/>无 CORS"| LB_C
```

| 场景 | 调用方 | 被调用方 | 有 CORS？ | 谁需要配置 |
|---|---|---|---|---|
| ① | 浏览器（Origin = A） | B API | **有** | **B 侧** |
| ② | 浏览器（Origin = A） | C API | **有**（仅当浏览器直连 C） | **C 侧** |
| ③ | B 后端服务 | C API | **无**（服务端调用） | 无需 CORS |
| ④ | 浏览器 → A → B → C，结果经 B 返回 | 仅 B 面向浏览器 | 仅 ① | **仅 B 侧** |

> **要点**：Origin 始终是 **A**，与 B、C 的关系无关。B 和 C 的白名单里填的都是 A 的地址。B 配好**不代表** C 也通，两条链路各自独立预检、独立缓存。

### 1.4 白名单到底做了什么（**不是访问控制**）

```mermaid
graph TD
    R["浏览器请求到达 Nginx<br/>带 Origin: https://www.aibang.com"] --> M{"Origin 是否在白名单 map 中"}
    M -->|"在"| Y["响应带<br/>Access-Control-Allow-Origin: https://www.aibang.com"]
    M -->|"不在"| N["响应不带 ACAO 头"]
    Y --> B1["浏览器校验通过<br/>JS 可读取响应"]
    N --> B2["浏览器报 CORS 错误<br/>JS 读不到响应"]
```

**关键认知**：

- Nginx **不会拦截**请求，只是决定"要不要在响应里带 ACAO 头"。真正拦截的是**浏览器**。
- 对简单请求（如不带自定义头的 GET），请求**其实已经到达并被后端处理了**，只是浏览器不让前端 JS 读取结果。
- 因此：**白名单 ≠ 访问控制**。后端鉴权（Token / Kong 认证）必须照做。

### 1.5 为什么需要"白名单"这个概念

`Access-Control-Allow-Origin` **只能写一个值**：

```
# 合法
Access-Control-Allow-Origin: https://www.aibang.com
Access-Control-Allow-Origin: *

# 非法，浏览器不认（不会当成列表解析）
Access-Control-Allow-Origin: https://a.com, https://b.com
```

所以多个前端访问同一个后端时，Nginx 必须**根据请求的 Origin 动态回显匹配的那一个** —— 这个"匹配并回显"的逻辑就是白名单。

---

## 2. 场景总表：每种场景改哪里

> 每个场景给出：**调用关系 → 会出现什么 CORS 问题 → 白名单填什么 → 改哪个 Nginx 的哪个位置 → 后续处理步骤**。

### S1 · 同域不同路径（最省心）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → `https://www.aibang.com/api/v1/user` |
| 是否报错 | **不报错**（同源，浏览器不做跨源校验，也无预检） |
| 白名单 | **不需要** |
| 改哪里 | A 侧入口 Nginx 增加一个 `location /api/` 反代到 B 链路 |
| 额外收益 | Cookie 变同站 Cookie，规避 Firefox ETP / Safari ITP 第三方 Cookie 拦截 |
| 后续步骤 | ① Nginx 加 location 转发；② 前端基址改成同域相对路径；③ 确认 Cookie `SameSite=Lax` 即可 |

```
location /api/ {
    proxy_pass http://squid_upstream;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

### S2 · 跨域 + 简单 GET（无凭据）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器（Origin = `https://www.aibang.com`）→ `https://api.aibang.com` |
| 是否报错 | **报错**：响应缺 `Access-Control-Allow-Origin` |
| 白名单填什么 | `https://www.aibang.com` |
| 改哪里 | **B 链路** Nginx（`server_name api.aibang.com`）的 `http` 层 map + server 层 add_header |
| 后续步骤 | ① 加 map 白名单；② 加 ACAO + Vary；③ curl 验证；④ **无预检，不需要处理 OPTIONS** |

### S3 · 跨域 + Bearer Token / JSON body（**最常见的真实场景**）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → `https://api.aibang.com`，请求带 `Authorization: Bearer xxx` 或 `Content-Type: application/json` |
| 是否报错 | **报错**：预检失败。浏览器先发 OPTIONS，若 OPTIONS 返回 405/404/缺 ACAH，**真实请求根本不会发出** |
| 白名单填什么 | `https://www.aibang.com` |
| 改哪里 | **B 链路** Nginx：完整预检头 + **本地短路 OPTIONS 返回 204** |
| 后续步骤 | ① 短路 OPTIONS；② ACAM 列全方法；③ ACAH **逐个列出**前端所有自定义头；④ Max-Age 减少预检；⑤ curl 复现预检验证 |

> **关键推论**：只要用 Bearer Token 或 JSON body 就一定走预检，**API 侧必须正确处理 OPTIONS**，否则 100% 失败。

### S4 · 跨域 + Cookie 凭据（credentials: include）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → `https://api.aibang.com`，`fetch(url, { credentials: 'include' })` |
| 是否报错 | **报错**：ACAO 若是 `*`，浏览器报 "must not be the wildcard '*' when credentials mode is 'include'" |
| 白名单填什么 | `https://www.aibang.com`（**必须精确**） |
| 改哪里 | **B 链路** Nginx：ACAO 精确值 + `Access-Control-Allow-Credentials: true` |
| 额外坑 | Cookie 必须 `SameSite=None; Secure`，否则 Firefox/Safari 直接拦掉 |
| 后续步骤 | ① 精确 ACAO；② 加 ACAC；③ 我们发 Cookie 带 `SameSite=None; Secure; HttpOnly`；④ **强烈建议改用 Bearer Token** 或改成 S1 同源网关 |

> **需要双方协调**：这是唯一必须 UI 侧配合确认的场景（前端 `credentials` 模式 + Cookie 属性）。

### S5 · 公网入口 + Host 改写（**最容易配错**）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → `https://www.clienta.com/apiname1/v1/xxx`（公网入口），Nginx 内部把 Host 改写成 `www.aibang.com` 给 Kong |
| 是否报错 | **报错**，且极易写成"ACAO 里是内部域名而不是 UI 域" |
| 根因 | 用 `$host`（= server_name = 改写后的目标域名）生成 ACAO。浏览器期望的是**页面的 Origin** |
| 白名单填什么 | `https://www.aibang.com` |
| 改哪里 | **C 链路** Nginx（`server_name www.clienta.com`）：白名单用 `$http_origin`，**绝不能用 `$host`** |
| 后续步骤 | ① 加 map 白名单（`$http_origin` 回显）；② 短路 OPTIONS；③ **保留 `X-Original-Host`** 便于排障；④ Kong 侧 `preserve-host: "false"` 保持一致；⑤ curl 对比公网域名与内部域名两条链路的 CORS 头 |

```
# 错误写法：ACAO 会变成 www.aibang.com（内部域名），浏览器期望 www.aibang.com 的 UI 域 -> 失败
add_header Access-Control-Allow-Origin '$host' always;

# 正确写法：用 $http_origin（浏览器发来的 Origin 原样回显）
map $http_origin $cors_origin {
    default                                 '';
    '~^https://(www|app)\.aibang\.com$'   $http_origin;
}
add_header Access-Control-Allow-Origin '$cors_origin' always;
```

### S6 · 浏览器同时直连 B 和 C（**"一个通一个不通"**）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器（Origin = A）**分别**请求 `api.aibang.com` 与 `www.clienta.com` |
| 是否报错 | 两个目标**各自独立**做 CORS 校验 |
| 白名单填什么 | **两条链路的白名单里填的都是 A 的 Origin** |
| 改哪里 | **B、C 两条链路都要配**，且结构相同，只有 `server_name` 不同 |
| 后续步骤 | ① 抽公共 snippet 复用，避免两处漂移；② A 新增域名时**两处同步**；③ ACAH 取两边并集；④ 用对比脚本一次验两条链路 |

**"一个通一个不通"的速查**：

| 现象 | 最可能原因 |
|---|---|
| B 正常，C 报 CORS | C 链路没配，或 C 的白名单漏了 A 的 Origin |
| 两个都报 CORS | 共同点：A 的 Origin 写错（http vs https、多个端口），或请求头两边都没放行 |
| B、C 偶发 CORS | Squid / CDN 缓存串了 Origin，检查 `Vary: Origin` |
| C 的 OPTIONS 失败而 B 成功 | 两条链路的 Kong 插件、Cloud Armor、Squid ACL 规则不一致 |

### S7 · A → B → C 链式（浏览器只连 B）

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → B → C（服务端调用） |
| 是否报错 | **只有第一跳（浏览器→B）有 CORS**；B→C 是服务端调用，**不存在 CORS** |
| 白名单填什么 | 只在 **B 链路**填 A 的 Origin；**C 链路不需要 CORS 白名单** |
| 改哪里 | **只改 B 链路**；B→C 出问题改的是 mTLS / API Key / 超时 / 透传，不是 CORS |
| 后续步骤 | ① B 链路配 CORS；② B→C 用 mTLS / client_credentials 授信；③ 关联 ID 贯穿全链；④ 出错时用 Hop Ladder 定位（见 §3） |

> **注意一个例外**：如果 B **转发了浏览器的 `Origin` 头**给 C，某些网关会按 CORS 逻辑处理，产生干扰。必要时在 B 调用 C 时**剔除 `Origin` 头**。

### S8 · 第三方 UI（他方平台，如 AWS）调用我们的 API

| 项 | 内容 |
|---|---|
| 调用关系 | 对方页面（Origin = `https://partner.example.com`）→ 我们的 `https://api.aibang.com` |
| 是否报错 | 会（跨源），**但只需要我方配置** |
| 对方要配什么 | **零 CORS 配置**。对方 AWS/CloudFront/S3 的 CORS 与此无关（S3 CORS 只管"谁能读你桶里的静态资源"） |
| 白名单填什么 | 对方的精确 Origin（主域 + www + 灰度 + 预发，逐个列举） |
| 改哪里 | **我方** B 链路 Nginx（入口） |
| 后续步骤 | ① 与对方对齐 3 件事（Origin 清单 / 是否用 Cookie / 自定义头清单）；② 我方白名单加对方域名；③ 预检短路；④ 双方约定我们发 `Set-Cookie; SameSite=None; Secure`（若用 Cookie）；⑤ 排查时先取真实 Origin → 比对白名单 → curl 复现 |

### S9 · 服务间调用（B → C，无浏览器）

| 项 | 内容 |
|---|---|
| 调用关系 | B（服务端）→ C |
| 是否报错 | **没有 CORS**。所谓"CORS 报错"实际是：401 鉴权 / 502 连接或 mTLS / 504 超时 / 302 跳登录页 / SSRF 被拦 |
| 白名单 | **不加** |
| 改哪里 | 授信（mTLS / client_credentials / API Key）、超时预算、`proxy_set_header Authorization` 透传 |
| 后续步骤 | ① mTLS 配好客户端证书与完整链；② 显式透传 Authorization / X-Request-Id；③ 逐跳对齐超时预算；④ 关联 ID 贯穿 |

### S10 · 架构规避：同源网关 / BFF

| 项 | 内容 |
|---|---|
| 调用关系 | 浏览器 → A 的同域路径 → （服务端）B / C |
| 是否报错 | **完全不出现 CORS**（也没有预检开销） |
| 白名单 | 不需要 |
| 改哪里 | A 平台（对方侧）加反向代理或 BFF |
| 后续步骤 | ① A 侧加 `location /api/b/`、`location /api/c/` 转发；② 前端改相对路径；③ 我方只需保证服务端调用正常 |
| 代价 | A 承担转发；跨云链路成本 |

---

## 3. 定位手册：出问题怎么查

### 3.1 第一步：形态判定（真 CORS vs 伪 CORS）

**CORS 没有专属错误码。** 它是浏览器收到响应后做的一次策略判定，判定失败时只做两件事：Console 报错 + **不把 body 暴露给 JS**。

| 形态 | curl 拿到的真实状态码 | 浏览器表现 | 真正的修法位置 |
|---|---|---|---|
| **形态一 · 真 CORS** | **200**（多数） | Network (failed) / Firefox status 0 / Console 明确说缺 ACAO | **被浏览器直连的那个端点的 CORS 配置** |
| **形态二 · 伪 CORS** | **401 / 403 / 500 / 502 / 504**（上游给的） | (failed) 或只显示"网络错误" | **故障源所在的下游跳**；A 侧补 `always` 只是可观测性 |

> **502 是链式里最常见的"伪 CORS"信号，但它不是 CORS 的错误码。**
> **一句话**：别问"CORS 的错误码是多少"，要问"**curl 拿到的真实状态码是多少**"。

**真实状态码 → 首查项**：

| curl 状态码 | 含义 | 首查 |
|---|---|---|
| 200（JS 读不到 body） | 响应头不合格 | ACAO 缺失 / 值不等 / 重复 / 星号+凭据 |
| 401 / 403 | 鉴权失败 | 服务端跳有没有带 Authorization / Cookie |
| 500 | 业务异常 | 上游应用日志 |
| 502 | 上游异常或连不上 | `$upstream_status` 是否为 `-`；连接 / DNS / SNI / mTLS；头大小超限 |
| 504 | 超时 | 逐跳测耗时，找最慢的一跳 |
| 302 / 301 | 跨域重定向被拒 | SSO 拦截 / 目标域缺 CORS 头 |
| 预检 404 / 405 | OPTIONS 没被短路 | 入口层短路 OPTIONS → 204 |
| 预检 204 但头不全 | ACAM / ACAH 缺 | 补全预检头 |

### 3.2 第二步：Console 报错 → 根因对照表

| Console 报错关键字 | 含义 | 问题在哪 |
|---|---|---|
| `No 'Access-Control-Allow-Origin' header is present` | 响应里没有 ACAO | 链路某层没加；或 OPTIONS 被拦截返回了不含 CORS 头的响应 |
| `The 'Access-Control-Allow-Origin' header contains multiple values 'x, x'` | **多层重复添加** | Nginx / Kong / Runtime 中有多层加了头 |
| `does not match the supplied origin` | ACAO 值与 Origin 不一致 | 白名单配置错误，或缓存了别的 Origin 的响应，或用了 `$host` |
| `Response to preflight request doesn't pass access control check: It does not have HTTP ok status` | 预检返回非 2xx | OPTIONS 被 Kong 认证 / Squid ACL / Cloud Armor 拦截 |
| `Redirect is not allowed for a preflight request` | 预检被重定向 | HTTP→HTTPS 跳转、尾斜杠重定向 |
| `Request header field authorization is not allowed by Access-Control-Allow-Headers` | `Allow-Headers` 缺请求头 | 补充 `Access-Control-Allow-Headers` |
| `Method PUT is not allowed by Access-Control-Allow-Methods` | `Allow-Methods` 缺方法 | 补充 `Access-Control-Allow-Methods` |
| `must not be the wildcard '*' when the request's credentials mode is 'include'` | 带凭证时不能用星号 | 改为精确 Origin + `Allow-Credentials: true` |
| `CORS request external redirect not allowed` | 跨域重定向 | 消除重定向或给目标加 CORS 头 |
| Mixed Content / 证书错误 / (blocked by client) | 与 CORS 无关 | 混合内容 / TLS / 浏览器扩展策略 |

### 3.3 第三步：画链路，标出每一跳的客户端

```
graph LR
    Br["Browser<br/>Origin: https://www.aibang.com"] -->|"leg-1 跨源, 唯一受 CORS 约束"| A["A / B 入口 Nginx<br/>api.aibang.com"]
    A -->|"leg-2 服务端调用, 无 CORS"| B["中台 B<br/>mid.aibang.com"]
    B -->|"leg-3 服务端调用, 无 CORS"| C["下游 C<br/>core.aibang.com"]
```

| 跳 | 客户端 | 受同源策略约束？ | 需要 CORS 头？ | 谁负责返回 |
|---|---|---|---|---|
| leg-1 | 浏览器 | **是** | **是** | **A（浏览器直连的端点）** |
| leg-2 | A（服务端） | 否 | 否 | 无 |
| leg-3 | B（服务端） | 否 | 否 | 无 |

> **铁律**：CORS 头是"**浏览器面向的端点**"的属性，不是"跳"的属性。链上有几个浏览器直连端点，那几处就要各自配 CORS。
> **不要在服务端跳上找 CORS 配置** —— 那是方向性错误。

### 3.4 第四步：逐层直连（从外往内找"头在哪丢的"）

**核心思路**：从最外层向内逐层直连，看哪一层的响应头"丢失、重复或变形"。

```
# 1) 模拟预检（从最外层）
curl -i -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST" \
  -H "Access-Control-Request-Headers: authorization,content-type"

# 2) 模拟实际请求
curl -i -X POST "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Content-Type: application/json" \
  -d '{}'

# 3) LB 之后：直连 Nginx
curl -i -X OPTIONS "http://<nginx-ip>:<port>/v1/xxx" \
  -H "Host: api.aibang.com" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# 4) Nginx 之后：直连 Squid 做代理请求
curl -i -x http://<squid-ip>:3128 -X OPTIONS "http://<kong-dp-host>/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# 5) Squid 之后：直连 Kong DP
curl -i -X OPTIONS "http://<kong-dp-ip>:8000/v1/xxx" \
  -H "Host: api.aibang.com" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# 6) Kong 之后：直连 Runtime
curl -i -X OPTIONS "http://<runtime-svc>:<port>/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"
```

**判读规则**：

| 现象 | 结论 |
|---|---|
| Runtime 直连就有 CORS 头，经过 Kong 后消失 | Kong 插件或路由配置问题（OPTIONS 未被路由 / 被认证拦截） |
| Kong 有、Squid 之后没有 | Squid 剥离头，或缓存了无 `Vary: Origin` 的响应 |
| Nginx 有、LB 之后没有 | LB 层问题：Cloud CDN 缓存、Cloud Armor、URL Map 路由 |
| 某一层出现**两份**相同 ACAO | **多层重复添加**，需收敛到一层 |
| 每一层都没有 | 没有任何一层配置了 CORS |
| 某一层状态码是 4xx/5xx | **形态二**：真问题在这一层或更下游 |

### 3.5 第五步：Hop Ladder（链式场景专用，自下而上）

**这是定位链式问题最有效的手段**：从链尾往链头打，每一跳都用**和真实调用完全一样的头**，找出"第一个不正常"的跳。

| 顺序 | 探针 | 做法 | 正常判据 |
|---|---|---|---|
| 1 | **C 直接** | 集群内 curl C（带 B 会带的认证头） | 200 + 数据正确 |
| 2 | **B 直接**（跳过 A） | curl B，让 B 去调 C | 200，无 5xx / 超时 |
| 3 | **B 直连 A 的等价请求** | curl B，**复刻 A 发给 B 的全部头** | 200；说明 A→B 请求形态没问题 |
| 4 | **A 直连** | curl A（带浏览器 Origin + 凭据） | 状态码/body 正确，且 ACAO 正确 |
| 5 | **浏览器** | 真实浏览器 | 端到端通 |

**探针纪律**：每跳带**相同的认证头**与**自定义头**；在与生产**相同的网络位置**打；记录**每一跳耗时**；探针也带 `Origin` 头。

### 3.6 第六步：关联 ID 跨跳追踪

```
# Nginx：生成/透传关联 ID 并记入日志
map $http_x_request_id $req_id {
    default   $request_id;      # 请求带了就用带的
    ""        $request_id;      # 没带就用 nginx 自带的
}

log_format chain '$time_iso8601 rid=$req_id '
                  'client=$remote_addr "$request" $status rt=$request_time '
                  'up=$upstream_addr ustatus=$upstream_status urt=$request_uri '
                  'origin="$http_origin" host="$host"';

server {
    access_log /var/log/nginx/access.log chain;

    location / {
        proxy_set_header X-Request-Id $req_id;
        proxy_pass http://squid_upstream;
    }
}
```

```
# 在每一跳的日志里搜同一个 ID
grep 'rid=<UUID>' a.log b.log c.log
# a.log  rid=xxx ... 200 rt=1.02 up=10.0.0.5:8080
# b.log  rid=xxx ... 502 rt=30.01 up=10.0.0.9:8080   <-- 慢且失败
# c.log  rid=xxx ... (无记录)                        <-- C 根本没收到请求
```

| 日志形态 | 结论 |
|---|---|
| A 有、B 无 | 请求没离开 A（连接 / 路由 / ACL） |
| A 有、B 有、B 的 upstream 有、C 无 | B→C 断了（upstream / DNS / ACL / 证书） |
| 三跳都有，B 是 5xx | 问题在 B 自身或 B→C 的响应处理 |
| 三跳都有、全 200，浏览器仍报 CORS | 回到形态一，查 A 的 CORS 头 |
| C 有记录但耗时极长 | 超时类：逐跳加超时，找先超时的那一跳 |

### 3.7 排查流程图

```mermaidx
graph TD
    Start["浏览器报 CORS 错误"] --> Q1{"Network 面板里<br/>是否有 OPTIONS 请求"}
    Q1 -->|"没有 OPTIONS"| Simple["简单请求<br/>检查实际响应是否缺 ACAO"]
    Q1 -->|"有 OPTIONS"| Q2{"OPTIONS 状态是否为 2xx"}
    Q2 -->|"否"| Block["被某层拦截<br/>Kong 认证插件 / Squid ACL / Cloud Armor / 重定向"]
    Q2 -->|"是"| Q3{"响应头是否含<br/>ACAO / ACAM / ACAH"}
    Q3 -->|"否"| Missing["用 curl 逐层直连<br/>找到丢失头的那一层"]
    Q3 -->|"是"| Q4{"ACAO 是否重复<br/>或值不匹配"}
    Q4 -->|"重复"| Dup["多层都加了头<br/>只保留一层 其余 proxy_hide_header"]
    Q4 -->|"值不匹配"| Wl["检查白名单 map<br/>检查 Squid / CDN 缓存 Vary Origin"]
    Q4 -->|"正常"| Q5{"是否带 Cookie / withCredentials"}
    Q5 -->|"是"| Cred["ACAO 不能为 *<br/>需 ACAC true<br/>Cookie 需 SameSite None Secure"]
    Q5 -->|"否"| Hdr["检查 Allow-Headers 和<br/>Allow-Methods 是否覆盖请求"]
    Simple --> Missing
```

### 3.8 链式专有陷阱速查表

| 现象 | 首查 | 责任跳 |
|---|---|---|
| 浏览器 (failed) + ACAO 缺失 | A 的 CORS 配置 | leg-1 |
| 浏览器 (failed) + 多个 ACAO | A 与 B 是否都加了 | leg-1 |
| 浏览器 (failed) + ACAO 值不等 | A 是否用了 `$host` | leg-1 |
| 状态码 401 | Authorization / Cookie 是否透传 | leg-2 |
| 状态码 502 + 上游无记录 | 连接 / DNS / SNI / mTLS | leg-2 或 leg-3 |
| 状态码 502 + **所有**请求都挂 | 头大小超限（`large_client_header_buffers` / `proxy_buffer_size`） | leg-2 或 leg-3 |
| 状态码 504 | 超时，逐跳测耗时 | 最慢的那一跳 |
| 状态码 302 | SSO 拦截 | leg-1 或 leg-2 |
| 偶发失败 | `Vary: Origin` / 缓存 | 中间缓存层 |
| C 无日志 | B 的上游配置 | leg-3 |
| 跨域重定向被拒 | 目标域也要有 CORS 头 | 目标端点 |

### 3.9 定位结论模板（交接用）

```
现象: 浏览器 Console 报 CORS 错误，Network 状态 (failed)
真实状态码: curl 复现 leg-1 -> 502 Bad Gateway
故障面: leg-1 (浏览器 -> A)
故障源: leg-2 (A -> B)，B 返回 502
形态: 形态二（伪 CORS）
证据:
  - A 日志: rid=xxx 502 rt=30.02 up=10.0.0.5:8080 ustatus=502
  - B 日志: rid=xxx 502 rt=30.01 up=10.0.0.9:8080 ustatus=-
  - C 日志: 无 rid=xxx 记录 -> B 未把请求送到 C
判定: B -> C 这一跳失败（B 的上游解析/连接/证书）
责任: B 侧
附带风险: A 的 502 响应未带 CORS 头 -> 浏览器把 502 显示成 CORS 错误
```

> 结论里通常有**两条**：一条是**故障源**（真错），一条是**掩盖原因**（错误响应没带 CORS 头）。**两条都要修**。

---

## 4. Nginx 白名单配置

### 4.1 白名单的实现：`map`

```
# http 块中
map $http_origin $cors_origin {
    default                       "";                # 不在名单：变量为空
    "https://www.aibang.com"      $http_origin;      # 在名单：回显请求的 Origin
    "https://test.aibang.com"     $http_origin;
}
```

| 配置 | 含义 |
|---|---|
| `$http_origin` | 请求头里的 `Origin` 值（Nginx 内置变量） |
| `$cors_origin` | 自定义变量，存放"最终要返回的 ACAO 值" |
| `default ""` | 没匹配上，变量为空 |
| `"https://..." $http_origin` | 匹配上，原样回显 |

> **为什么不匹配时能"不放行"**：`add_header` 的值为空字符串时，Nginx **不会输出该响应头**，浏览器看不到 ACAO，就会拦截。

### 4.2 匹配规则与写法

| 写法 | 说明 |
|---|---|
| **精确匹配**（推荐） | `"https://www.aibang.com" $http_origin;` |
| **正则匹配**（多个子域名） | `"~^https://[a-z0-9-]+\.aibang\.com$" $http_origin;` |
| 前缀 `~` 与 `~*` | `~` 区分大小写，`~*` 不区分 |
| **必须加锚定符** | 正则必须以 `^` 开头、`$` 结尾，否则 `https://www.aibang.com.evil.com` 也会匹配成功 |
| **点号必须转义** | 同上 |

**Origin 必须完全一致**：

| Origin | 与 `https://www.aibang.com` 是否相同 |
|---|---|
| `http://www.aibang.com` | 否（scheme 不同） |
| `https://aibang.com` | 否（host 不同） |
| `https://www.aibang.com:8443` | 否（port 不同） |
| `https://www.aibang.com/` | 注意：Origin 头**不带路径和结尾斜杠**，白名单里也不要写斜杠 |

### 4.3 完整可复制模板（B / C 两条链路通用）

**文件 1：`/etc/nginx/conf.d/cors_map.conf`（http 上下文，白名单唯一来源）**

```
map $http_origin $cors_origin {
    default                                            "";
    "~^https://(www|app|console)\.aibang\.com$"        $http_origin;
    "~^https://www\.clienta\.com$"                       $http_origin;
}
```

**文件 2：`/etc/nginx/snippets/cors.conf`（include 到 location 内）**

```
# 预检请求：Nginx 直接响应，不转发后端
if ($request_method = OPTIONS) {
    add_header Access-Control-Allow-Origin      $cors_origin always;
    add_header Access-Control-Allow-Methods     "GET, POST, PUT, PATCH, DELETE, OPTIONS" always;
    add_header Access-Control-Allow-Headers     "Authorization, Content-Type, X-Requested-With" always;
    add_header Access-Control-Allow-Credentials "true" always;
    add_header Access-Control-Max-Age           86400 always;
    add_header Vary                             "Origin" always;
    add_header Content-Length                   0;
    return 204;
}

# 隐藏上游可能已有的 CORS 头，避免重复
proxy_hide_header Access-Control-Allow-Origin;
proxy_hide_header Access-Control-Allow-Credentials;
proxy_hide_header Access-Control-Allow-Methods;
proxy_hide_header Access-Control-Allow-Headers;
proxy_hide_header Access-Control-Expose-Headers;

# 实际请求
add_header Access-Control-Allow-Origin      $cors_origin always;
add_header Access-Control-Allow-Credentials "true" always;
add_header Access-Control-Expose-Headers    "X-Request-Id" always;
add_header Vary                             "Origin" always;
```

**文件 3：B 与 C 各自的 server（结构相同，只有 `server_name` 不同）**

```
# B 链路
server {
    listen 443 ssl http2;
    server_name api.aibang.com;

    location / {
        include snippets/cors.conf;
        proxy_pass http://squid_upstream;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}

# C 链路（公网入口 + Host 改写）
server {
    listen 443 ssl http2;
    server_name www.clienta.com;

    location / {
        include snippets/cors.conf;
        proxy_set_header Host www.aibang.com;        # Host 改写给内部 Kong
        proxy_set_header X-Original-Host $host;     # 保留原始域名供排障
        proxy_pass http://squid_upstream;
    }
}
```

> **重要**：`add_header` 的继承规则是"当前层级只要定义了任何 `add_header`，就不再继承上层的"。所以 `include` 必须放在**同一个 location 内**（或同一 server 层级），否则上层配置会被静默丢弃。

### 4.4 与 Host 改写共存时的铁律

| 目标 | 用哪个变量 | 说明 |
|---|---|---|
| `Access-Control-Allow-Origin` | **`$http_origin`** | 浏览器发来的**页面 Origin** |
| `Host` 转发给内部 Kong | 常量或 `$upstream_host` | 内部服务认识的域名 |
| 保留原始域名 | `X-Original-Host $host` | 仅排障用，生产可移除 |

> 混用是最常见的低级错误：写成 `add_header Access-Control-Allow-Origin '$host' always;` 会返回**改写后的内部域名**，浏览器期望的是**页面的 Origin**，必然失败。

### 4.5 十个必知的 Nginx 陷阱

| # | 陷阱 | 现象 | 正解 |
|---|---|---|---|
| 1 | `add_header` **不继承**父级 | location 里写了任意 add_header，server/http 层全失效 | 每层写全或用 `include` 复用同一 snippet |
| 2 | 缺 `always` | 4xx/5xx 响应没有 CORS 头 | 所有 CORS 头加 always |
| 3 | `$host` 当 Origin 用 | ACAO 返回 server_name | 用 `$http_origin` |
| 4 | ACAO = 星号 + credentials | 浏览器直接拒绝 | 星号仅用于**无凭据**的公开 API |
| 5 | 忘记 OPTIONS 短路 | 预检 405 | 入口层短路 OPTIONS 返回 204 |
| 6 | 漏列自定义头 | 预检失败，ACAH 不含 X-Request-Id | 与前端约定 header 白名单并同步 |
| 7 | 缺 `Vary: Origin` | 缓存串味、间歇失败 | 加 Vary，OPTIONS 也加 |
| 8 | 多层都加 ACAO | Multiple ACAO | 单一权威层 + proxy_hide_header |
| 9 | 预检响应被缓存 | 偶发失败 | OPTIONS 分支加 `Cache-Control: no-store` |
| 10 | 用 `if ($http_origin ...)` 直接判字符串 | 注入风险（正则未锚定） | 用 `map` 白名单精确匹配，未命中返回空 |

### 4.6 其他层需要注意的地方

| 层 | 注意事项 |
|---|---|
| **GCP LB / TLS** | 通常不加 CORS 头。检查：① Cloud CDN 是否缓存了响应（缓存键需含 Origin，或不缓存带 CORS 的接口）；② Cloud Armor 是否拦截 OPTIONS；③ URL Map 是否对 OPTIONS 做了不同路由 |
| **Squid** | 开启缓存时需确保响应带 `Vary: Origin`，否则会把 Origin X 的响应缓存后返回给 Origin Y。API 流量建议不缓存（本仓库 squid.conf 已 `cache deny all`） |
| **Kong** | 认证插件（key-auth / jwt / oauth2）会拒绝不带凭证的 OPTIONS；需让 CORS 插件**先于**认证处理，或由 Nginx 直接响应 OPTIONS。Route 的 `methods` 限定了 GET/POST 时必须加上 OPTIONS |
| **Runtime** | 框架自带 CORS 配置（Spring / Express / FastAPI）要关闭，避免与 Nginx 重复 |
| **Kong preserve-host** | 配合 Host 改写：`preserve-host: "false"`，否则 Kong 会用请求的 Host 做路由匹配 |

### 4.7 如果选择在 Kong 上配置（则 Nginx 不要再加）

```
# decK 声明式配置示例
plugins:
  - name: cors
    service: b-service        # 或绑定到 route
    config:
      origins:
        - https://www.aibang.com
      methods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
      headers: [Authorization, Content-Type, X-Requested-With]
      exposed_headers: [X-Request-Id]
      credentials: true
      max_age: 3600
      preflight_continue: false
```

> Kong 的 `cors` 插件会**自动短路 OPTIONS**（不转发上游），这是它相对 Nginx 的最大优势；但配置分散在多个 Service/Route 时容易漂移。

### 4.8 多租户开放平台：Origin 白名单动态管理

当对方是开放平台（每个客户一个域名）时，白名单不能手工维护：

| 方案 | 做法 | 适用 |
|---|---|---|
| **A. 生成配置文件 + reload** | 控制面导出 `/etc/nginx/conf.d/generated/cors-tenant-*.conf`，主配置 include，`nginx -t && nginx -s reload` | 最简单，推荐 |
| **B. Nginx + njs** | `js_set` 实时查外部存储（本地缓存 + TTL 兜底） | 需要秒级生效 |
| **C. Kong CORS Plugin + Admin API** | 动态挂载/卸载 plugin | 已在 Kong 体系内 |

**安全红线**：禁止"通配域名 + `Allow-Credentials: true`"；只按顶级域相同放行等于不设防；不做域名归属校验就自动放行等于允许冒名；必须记录放行审计日志。

---

## 5. 落地清单：改什么文件、加什么、怎么验

> 每个场景一行，直接当工单用。

| 场景 | 改哪个文件 | 加什么 | 验证命令 | 通过标准 |
|---|---|---|---|---|
| **S1 同源网关** | A 侧入口 Nginx | `location /api/` 反代 | curl 同域路径 | 200，无 CORS 头也无 CORS 报错 |
| **S2 简单 GET** | B 链路 Nginx（http 层 map + location） | map 白名单 + ACAO + Vary | curl -X OPTIONS | 204/200 且 `ACAO` == Origin |
| **S3 Token / JSON** | B 链路 Nginx | 同上 + **短路 OPTIONS** + ACAM + ACAH + Max-Age | curl -X OPTIONS 带 ACRM/ACRH | 204/200 且三头齐全 |
| **S4 Cookie 凭据** | B 链路 Nginx + 应用（Set-Cookie） | 精确 ACAO + ACAC true；Cookie `SameSite=None; Secure` | curl 带 `credentials` 场景 | ACAO 非星号 + ACAC true |
| **S5 公网入口 + Host 改写** | C 链路 Nginx（`server_name www.clienta.com`） | 白名单用 `$http_origin`；保留 `X-Original-Host` | curl 公网域名 + 直连内部域名对比 | 两条链路 CORS 头一致 |
| **S6 直连 B 和 C** | B、C 两条链路 Nginx | 同一份 snippet（include 复用） | 循环对比脚本（§6.2） | 两者 `Access-Control-*` 完全一致 |
| **S7 A→B→C 链式** | **仅 B 链路** Nginx | 白名单 + 预检短路；B→C 改 mTLS / 透传 | 逐跳探针脚本（§6.3） | 第一跳 2xx 且 ACAO 正确；下游跳按普通故障查 |
| **S8 第三方 UI** | 我方 B 链路 Nginx | 加对方 Origin 白名单 + 预检短路 | 用对方真实 Origin curl | 命中白名单并回显 |
| **S9 服务间调用** | B（调用方）/ C（被调方）Nginx | **不加 CORS**；加 mTLS / API Key / 超时 / 透传 | 直接 curl C（带 B 的认证头） | 200 + 数据正确 |
| **S10 BFF 聚合** | A 平台侧 | 聚合接口 | curl BFF 接口 | 200 |

### 5.1 变更前后的标准动作

```
# 1) 备份
cp /etc/nginx/conf.d/cors_map.conf /etc/nginx/conf.d/cors_map.conf.bak-$(date +%Y%m%d)

# 2) 语法自检（必做）
nginx -t

# 3) 平滑重载
nginx -s reload

# 4) 确认生效配置（确认 map / include 真的被加载）
nginx -T | grep -A8 'map $http_origin $cors_origin'

# 5) 双向验证：在名单内 -> 有 ACAO；不在名单内 -> 无 ACAO
curl -s -D - -o /dev/null -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST" | grep -i "^access-control"

curl -s -D - -o /dev/null -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://evil.example.com" \
  -H "Access-Control-Request-Method: POST" | grep -i "^access-control"
# 期望: 第一条有 ACAO, 第二条没有
```

---

## 6. 验证脚本与自检

### 6.1 预检自检（单 URL）

[cors-preflight-check.sh](cors-preflight-check.sh) —— 复现预检并逐条判定：

```
./cors-preflight-check.sh https://api.aibang.com/v1/user https://www.aibang.com
./cors-preflight-check.sh https://api.aibang.com/v1/user https://www.aibang.com POST authorization,content-type include
# 退出码: 0 = 预检通过; 1 = 不通过; 2 = 用法错误
```

### 6.2 B / C 两条链路对比（"一个通一个不通"的核心手段）

```
for host in api.aibang.com www.clienta.com; do
  echo "===== $host ====="
  curl -s -i -o /dev/null -D - -X OPTIONS "https://$host/v1/xxx" \
    -H "Origin: https://www.aibang.com" \
    -H "Access-Control-Request-Method: POST" \
    -H "Access-Control-Request-Headers: authorization,content-type" \
  | grep -iE "^HTTP|^access-control|^vary"
done
```

> 输出对比：两者的 `Access-Control-*` 应该一致；**不一致的那一边就是问题所在**。

### 6.3 逐跳探针（链式定位）

[cors-chain-probe.sh](cors-chain-probe.sh) —— 自下而上逐跳探测：

```
./cors-chain-probe.sh 'https://shop.aibang.com' POST 'authorization,content-type' \
  'https://api.aibang.com/v1/orders' \
  'https://mid.aibang.com/v1/settlement' \
  'https://core.aibang.com/v1/inventory'
```

> 输出：每一跳的预检状态码、真实状态码、ACAO 出现次数、Vary、耗时。**某一跳开始出现 5xx → 故障源就在那一跳或它下面一跳**。

### 6.4 白名单双向验证（必须同时做）

| 测试 | 期望 |
|---|---|
| Origin = 白名单内 | 响应**有** `Access-Control-Allow-Origin: <该 Origin>` |
| Origin = 白名单外 | 响应**没有** ACAO（但请求本身会被正常处理） |
| Origin = 白名单外且带凭据 | 浏览器明确拒绝；服务端仍应正常鉴权 |
| 两个不同白名单 Origin 各测一次 | ACAO 分别回显对应值（验证 `Vary: Origin` 生效） |

---

## 7. 归因决策树

```
浏览器/客户端报"跨域/CORS"错误
      |
      +-- [Q1] 是浏览器发起的吗?
      |        |
      |        +-- 否 (服务端发起)
      |        |     -> 这条链上没有 CORS。直接查常规故障:
      |        |        401 鉴权 / 502 连接 / 504 超时 / 302 登录页 / TLS / SSRF
      |        |
      |        +-- 是
      |              |
      |              +-- [Q2] 画链路, 标出"浏览器直连的端点"有几个?
      |                    每个直连端点各自需要 CORS 头; 服务端跳不需要
      |              |
      |              +-- [Q3] curl 复现直连那一跳, 拿到真实状态码
      |                    |
      |                    +-- 2xx -> [形态一] 响应头不满足浏览器校验
      |                    |        |
      |                    |        +-- 缺 ACAO -> 该端点没配 / Origin 不在白名单
      |                    |        +-- ACAO 值不等 -> 用了 $host / 值写错
      |                    |        +-- 多个 ACAO -> 多层都加了头
      |                    |        +-- ACAO 是星号但带凭据 -> 改精确值 + ACAC
      |                    |        +-- 302 -> 跨域重定向
      |                    |        +-- 真实请求没发出 -> 预检失败 (ACAM/ACAH/状态码)
      |                    |
      |                    +-- 4xx/5xx -> [形态二] 真实错误在下游跳
      |                             |
      |                             +-- 响应里有 ACAO 吗?
      |                             |    +-- 有 -> 浏览器本应显示状态码;
      |                             |    |         没显示 = 被别的拦截(扩展/混合内容/证书)
      |                             |    +-- 无 -> 该端点错误响应缺 CORS 头 (掩盖了真相)
      |                             |
      |                             +-- [Q4] Hop Ladder: 先打 C, 再打 B, 再打 A
      |                             |    找"第一个不正常"的跳 = 故障源所在跳
      |                             |
      |                             +-- [Q5] 用关联 ID 在每一跳日志里 grep
      |                                  A有B无 -> A->B 断
      |                                  B有C无 -> B->C 断
      |                                  ustatus=- -> 连接/证书/SNI 问题
      |                                  rt 接近超时值 -> 超时
      |                                  全部 200 但浏览器报错 -> 回到形态一
```

---

## 8. 架构规避：从源头消除 CORS

如果不想维护多条链路的 CORS 配置，可以让浏览器只访问**同源地址**。

```
graph LR
    Br["Browser"] -->|"同源请求<br/>https://www.aibang.com/api/b/..."| A["A 平台 反向代理 或 BFF"]
    A -->|"服务端调用"| B["B API"]
    A -->|"服务端调用"| C["C API"]
```

| 方案 | 做法 | 优点 | 缺点 |
|---|---|---|---|
| **同源反向代理** | 在 A 的入口（AWS 上的 Nginx / ALB / CloudFront）把 `/api/b/` 转发到 B，`/api/c/` 转发到 C | 彻底无 CORS，也无预检开销 | A 平台承担转发，增加跨云链路 |
| **BFF 聚合** | A 的后端统一调用 B、C，再返回给前端 | 前端简单，鉴权集中 | 开发成本较高 |
| **维持跨域** | 按 §4 在各条链路配 | 改动小 | 每个被浏览器直连的域名都要维护白名单 |

---

## 9. 安全红线

| # | 禁止写法 | 后果 |
|---|---|---|
| 1 | ACAO 星号 + `Access-Control-Allow-Credentials: true` | 浏览器拒绝；且配置本身就是漏洞（CWE-942） |
| 2 | `add_header Access-Control-Allow-Origin '$http_origin';`（无 map 白名单） | 任意站点可读你的 API 数据 + 带 Cookie → **全站沦陷** |
| 3 | 用 `if ($http_origin ...)` 直接判字符串（未锚定、未转义） | 正则注入，攻击者可构造匹配 Origin |
| 4 | 白名单写成通配域名但没转义点号 | 实际匹配的是"任意字符 + 域名 + 任意字符" |
| 5 | 内部管理接口也开放 CORS | 扩大暴露面 |
| 6 | ACAO 写成 null | 沙箱 iframe / 某些隐私场景会发 `Origin: null` |
| 7 | 白名单只按顶级域相同放行 | 攻击者注册冒名子域即可绕过 |

**另外**：白名单**不是访问控制**。请求已经到达后端并被处理了，白名单只是决定浏览器让不让前端读结果。**后端鉴权必须照做**。

---

## 10. 上线检查清单

### 10.1 配置阶段

- [ ] `map` 白名单带锚定符 + 正则点号转义
- [ ] 白名单里填的是**页面 Origin**（不是被调方域名）
- [ ] 所有 CORS 头都带 `always`
- [ ] OPTIONS 在入口层短路，返回 204
- [ ] ACAM 列全要用的方法
- [ ] ACAH 列全前端所有自定义头（Authorization / Content-Type / X-Request-Id ...）
- [ ] 带凭据时 ACAO 精确 + ACAC true
- [ ] 加 `Vary: Origin`（**包括 OPTIONS 响应**）
- [ ] 下游重复头用 `proxy_hide_header` 清洗
- [ ] **每个被浏览器直连的域名都配了**（B、C 两条链路都配）
- [ ] ACAO 用 `$http_origin` 而非 `$host`
- [ ] `include` 放在同一个 location 内（避免 add_header 不继承）
- [ ] `nginx -t` 通过 + `nginx -T` 确认 map / include 生效

### 10.2 验证阶段

- [ ] 预检：2xx + ACAO / ACAM / ACAH 齐全
- [ ] 真实请求：200 + ACAO + Vary
- [ ] 错误路径（401 / 404 / 500）：**也要有** ACAO
- [ ] 白名单内 / 外各测一次（双向验证）
- [ ] 两个不同 Origin 各测一次（验证 Vary 生效，无串味）
- [ ] 浏览器 DevTools：预检 204 → 真实请求 200 → 响应可读
- [ ] Chrome / Firefox / Safari 各测一遍（Cookie 场景尤其重要）
- [ ] 确认 LB / CDN 未缓存掉带 Origin 的响应

### 10.3 运行期

- [ ] Nginx 日志记录 `$http_origin` 与 `$upstream_status`
- [ ] 关联 ID 贯穿全链（`X-Request-Id`）
- [ ] 监控 CORS 失败率（前端上报）
- [ ] 白名单变更走变更流程（新增前端域名要同步所有直连后端）

---

## 附录 A：配套文件与源文档索引

### A.1 本手册配套文件（同目录）

| 文件 | 用途 |
|---|---|
| [nginx-cors-snippet.conf](nginx-cors-snippet.conf) | 可直接落地的 Nginx 配置（http 层 map + server 层预检短路 + 清洗下游头 + 第三方/多租户变体） |
| [cors-preflight-check.sh](cors-preflight-check.sh) | 单 URL 预检自检，退出码即结论 |
| [cors-chain-probe.sh](cors-chain-probe.sh) | 逐跳探针，定位链式中第一个异常的跳 |

### A.2 源文档（本文档的合并来源）

| 文档 | 位置 | 贡献内容 |
|---|---|---|
| a-b-c-cors.md | [同目录](a-b-c-cors.md) | A UI → B/C 的场景拆分、B/C 两条链路对比定位、nginx 分层直连排查、架构规避 |
| cors-chain-locate.md | [同目录](cors-chain-locate.md) | 链式形态判定（真/伪 CORS）、Hop Ladder、关联 ID 跨跳追踪、链式陷阱清单 |
| cros-whitelist.md | [同目录](cros-whitelist.md) | 白名单的本质（不是访问控制）、map 实现、匹配规则与常见错误写法 |
| cross-nginx-header.md | [safe/cross-site/](../../../safe/cross-site/cross-nginx-header.md) | 公网域名入口 + Host 改写架构（与 CORS 共存时的变量使用铁律） |
| nginx-cors-deep-dive.md | [同目录](nginx-cors-deep-dive.md) | 完整原理、12 个场景、Nginx 配置模板全集、服务间授信、第三方 UI 接入 |
| cors-chain-locate.md 配套 | [同目录](cors-chain-locate.md) | 链式定位的完整演练与决策树 |

### A.3 相关外部文档

| 文档 | 位置 |
|---|---|
| [cross-analysis.md](../../safe/cross-site/cross-analysis.md) | 跨站 Cookie / SameSite 分析 |
| [samesite-deep-dive.md](../../safe/cross-site/samesite-deep-dive.md) | SameSite 深度解析 |
| [nginx-map-single-config.md](nginx-map-single-config.md) | map / geo 白名单范式 |
| [nginx-mtls.md](nginx-mtls.md) | mTLS 双向认证 |
| [nginx-proxy_hide_header.md](nginx-proxy_hide_header.md) | 清洗下游响应头 |
| [nginx-log.md](nginx-log.md) | 日志格式增强 |
| [squid-conf.md](../squid/docs/squid-conf.md) | Squid 配置与缓存策略 |
| [cwe-942 / nginx-header-violation-cwe-16.md](../../safe/cwe/nginx-header-violation-cwe-16.md) | 头配置违规类 CWE |
