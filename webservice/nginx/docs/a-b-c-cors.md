# 跨域 CORS 链路定位与配置指南（A UI → B / C）

> **📌 本文已合并进统一手册**: [cors-unified-guide.md](cors-unified-guide.md)（CORS 场景 → 定位 → Nginx 白名单配置 的单一入口）。本文保留作为该专题的细节参考。
>
> **📊 交互图解**（Archify 生成，浏览器直接打开）: [CORS 链路与各层职责](../diagrams/a-b-c-cors-chain.html) · [跨域故障排查流程](../diagrams/a-b-c-cors-triage.html)


## 1. 问题分析：先纠正一个关键点

你的理解大方向是对的：CORS 由浏览器强制执行，由被调用方的响应头决定放行与否。但有两点需要补充：

| 你的理解 | 修正 |
|---|---|
| "Origin Domain 调用后端，后端 nginx 要配置" | 正确。**谁被浏览器直接调用，谁就要返回 CORS 头**。 |
| "A → B，然后 B → C，C 也要配置" | **B → C 是服务端到服务端的调用，不经过浏览器，不存在 CORS。** 只有浏览器直接请求 C 时，C 才需要配置。 |

**Origin 的定义**：`scheme + host + port`，指发起请求的页面地址，而不是被调用方的地址。在本场景中，Origin 是 `https://www.aibang.com`（A UI 页面）。

### 完善后的场景拆分

| 场景 | 调用方 | 被调用方 | 是否有 CORS | 谁需要配置 |
|---|---|---|---|---|
| ① | 浏览器（Origin = A） | B API | **有** | B 侧 |
| ② | 浏览器（Origin = A） | C API | **有**（仅当浏览器直连 C） | C 侧 |
| ③ | B 后端服务 | C API | **无**（服务端调用） | 无需 CORS |
| ④ | 浏览器 → A → B → C，结果经 B 返回 | 仅 B 面向浏览器 | 仅 ① | 仅 B 侧 |

```mermaid
graph LR
    U[User Browser<br/>Origin: https://www.aibang.com] -->|"① 跨域 XHR/fetch<br/>需要 CORS"| LB_B[GCP LB TLS<br/>api.aibang.com]
    U -->|"② 跨域 XHR/fetch<br/>需要 CORS 仅浏览器直连时"| LB_C[GCP LB TLS<br/>www.clienta.com]

    subgraph B_Chain[B API 链路]
        LB_B --> NB[Nginx]
        NB --> SB[Squid]
        SB --> KB[Kong DP]
        KB --> RB[Runtime B]
    end

    subgraph C_Chain[C API 链路]
        LB_C --> NC[Nginx]
        NC --> SC[Squid]
        SC --> KC[Kong DP]
        KC --> RC[Runtime C]
    end

    RB -.->|"③ 服务端调用<br/>无 CORS"| LB_C
```

你的理解完全正确，这正是我文档里**场景 ①+②同时成立**的情况。补充一下关键点。

## 1. 问题分析

当 A UI 的前端 JS **直接**调用 B 和 C 两个不同域名时，浏览器对每个目标域名**独立**做 CORS 校验：

| 请求 | Origin | 目标 | 校验方 | 需要配置的位置 |
|---|---|---|---|---|
| A → B | `https://www.aibang.com` | `api.aibang.com` | 浏览器 | B 链路 |
| A → C | `https://www.aibang.com` | `www.clienta.com` | 浏览器 | C 链路 |

**要点**：
- **Origin 始终是 A**，与 B、C 的关系无关。B 和 C 的白名单里填的都是 A 的地址。
- B 配好**不代表** C 也通，二者互不影响，各自有预检和缓存。
- 排查时要**分开看**：Network 面板按域名过滤，B 和 C 的 OPTIONS 请求各自独立。

```mermaid
graph LR
    Br[Browser<br/>Origin: https://www.aibang.com]
    Br -->|"请求 1，独立 CORS 校验"| B[B 链路<br/>Nginx 白名单: www.aibang.com]
    Br -->|"请求 2，独立 CORS 校验"| C[C 链路<br/>Nginx 白名单: www.aibang.com]
```

## 2. 配置原则

B 和 C 的 Nginx 配置**结构相同**，只有 `server_name` 不同，白名单都是 A 的 Origin。可以抽成公共片段复用，避免两处漂移：

```nginx
# /etc/nginx/conf.d/cors_map.conf（B、C 共用，http 块）
map $http_origin $cors_origin {
    default                      "";
    "https://www.aibang.com"     $http_origin;
}
```

```nginx
# /etc/nginx/snippets/cors.conf（B、C 共用）
if ($request_method = OPTIONS) {
    add_header Access-Control-Allow-Origin      $cors_origin always;
    add_header Access-Control-Allow-Methods     "GET, POST, PUT, PATCH, DELETE, OPTIONS" always;
    add_header Access-Control-Allow-Headers     "Authorization, Content-Type, X-Requested-With" always;
    add_header Access-Control-Allow-Credentials "true" always;
    add_header Access-Control-Max-Age           86400 always;
    add_header Vary                             "Origin" always;
    return 204;
}

proxy_hide_header Access-Control-Allow-Origin;
proxy_hide_header Access-Control-Allow-Credentials;
proxy_hide_header Access-Control-Allow-Methods;
proxy_hide_header Access-Control-Allow-Headers;

add_header Access-Control-Allow-Origin      $cors_origin always;
add_header Access-Control-Allow-Credentials "true" always;
add_header Vary                             "Origin" always;
```

```nginx
# B 的 server
server {
    server_name api.aibang.com;
    location / {
        include snippets/cors.conf;
        proxy_pass http://squid_upstream;
    }
}

# C 的 server
server {
    server_name www.clienta.com;
    location / {
        include snippets/cors.conf;
        proxy_pass http://squid_upstream;
    }
}
```

> 注意：`add_header` 的继承规则是"当前层级只要定义了任何 `add_header`，就不再继承上层的"，所以 `include` 要放在**同一个 location 内**。

## 3. 混合场景的定位技巧

A 同时调用 B 和 C 时，常见的"一个通一个不通"情况：

| 现象 | 最可能的原因 |
|---|---|
| B 正常，C 报 CORS | C 链路没配，或 C 的白名单漏了 A 的 Origin |
| 两个都报 CORS | 共同点：A 的 Origin 写错（如 `http` vs `https`、多了端口）、请求头（如自定义 Header）两边都没放行 |
| B、C 偶发 CORS | Squid / CDN 缓存串了 Origin，检查 `Vary: Origin` |
| C 的 OPTIONS 失败而 B 成功 | 两条链路上 Kong 插件、Cloud Armor 规则不一致 |

**快速对比 B 与 C 的差异**（核心手段）：

```bash
for host in api.aibang.com www.clienta.com; do
  echo "===== $host ====="
  curl -s -i -o /dev/null -D - -X OPTIONS "https://$host/v1/xxx" \
    -H "Origin: https://www.aibang.com" \
    -H "Access-Control-Request-Method: POST" \
    -H "Access-Control-Request-Headers: authorization,content-type" \
  | grep -iE "^HTTP|^access-control|^vary"
done
```

输出对比：两者的 `Access-Control-Allow-*` 应该一致，不一致的那一边就是问题所在。

## 4. 注意事项

- **Origin 白名单要统一管理**：A 新增域名（如测试环境）时，B 和 C **两处都要加**，漏一处就会出现"只有部分接口跨域失败"。
- **Header 要覆盖 A 实际发出的所有自定义头**：B、C 的 `Allow-Headers` 取并集，否则任一方缺失都会导致该域名的预检失败。
- **B → C 的服务端调用仍然不涉及 CORS**，但如果 B 转发了浏览器的 `Origin` 头给 C，部分网关会按 CORS 逻辑处理，可能产生干扰。必要时在 B 调用 C 时剔除 `Origin` 头。
- **减少预检开销**：A 同时调 B、C 时，每个域名各一次预检。适当设置 `Access-Control-Max-Age` 可以减少重复 OPTIONS。

---

## 2. 浏览器如何判断：简单请求 vs 预检请求

```mermaid
sequenceDiagram
    participant Br as Browser<br/>Origin A
    participant B as B API 链路

    Note over Br: 请求带 Authorization 或<br/>Content-Type: application/json<br/>或非 GET/POST 方法 → 触发预检
    Br->>B: OPTIONS /v1/xxx<br/>Origin: https://www.aibang.com<br/>Access-Control-Request-Method: POST<br/>Access-Control-Request-Headers: authorization,content-type
    B-->>Br: 2xx + Access-Control-Allow-Origin / Methods / Headers
    Note over Br: 浏览器校验预检响应头
    Br->>B: POST /v1/xxx<br/>Origin: https://www.aibang.com
    B-->>Br: 业务响应 + Access-Control-Allow-Origin
    Note over Br: 校验实际响应头，通过后 JS 才能读取响应
```

**关键点**：
- 预检 `OPTIONS` 请求**不带 Cookie 和 Authorization**，必须由链路中的某一层直接响应成功。
- 预检响应**不能是重定向**（301/302 会导致失败）。
- 虽然你说"状态码都正常"，但**业务请求正常不代表 OPTIONS 正常**。Kong 的认证插件、Squid ACL、Cloud Armor 规则常常对 OPTIONS 单独表现不同。

---

## 3. 定位问题：分层排查

### 3.1 第一步：看浏览器报错，判断问题类型

打开 DevTools，查看 **Console** 和 **Network** 两个面板。

| Console 报错关键字 | 含义 | 问题出在哪 |
|---|---|---|
| `No 'Access-Control-Allow-Origin' header is present` | 响应里没有 ACAO 头 | 链路某层没加，或 OPTIONS 被拦截返回了不含 CORS 头的响应 |
| `The 'Access-Control-Allow-Origin' header contains multiple values 'x, x'` | **多层重复添加** | Nginx、Kong、Runtime 中有多层加了头 |
| `does not match the supplied origin` | ACAO 值与 Origin 不一致 | 白名单配置错误，或缓存了别的 Origin 的响应 |
| `Response to preflight request doesn't pass access control check: It does not have HTTP ok status` | 预检返回了非 2xx | OPTIONS 被 Kong 认证、Squid ACL 或 Cloud Armor 拦截 |
| `Redirect is not allowed for a preflight request` | 预检被重定向 | HTTP→HTTPS 跳转、尾斜杠重定向 |
| `Request header field authorization is not allowed by Access-Control-Allow-Headers` | `Allow-Headers` 缺少请求头 | 补充 `Access-Control-Allow-Headers` |
| `Method PUT is not allowed by Access-Control-Allow-Methods` | `Allow-Methods` 缺少方法 | 补充 `Access-Control-Allow-Methods` |
| `The value of the 'Access-Control-Allow-Origin' header must not be the wildcard '*' when the request's credentials mode is 'include'` | 带凭证时不能用 `*` | 改为明确的 Origin，并加 `Access-Control-Allow-Credentials: true` |

### 3.2 第二步：用 curl 模拟浏览器，逐层绕过

**核心思路**：从最外层向内逐层直连，看哪一层的响应头"丢失、重复或变形"。

```bash
# 1) 模拟预检请求，从最外层 LB 开始
curl -i -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST" \
  -H "Access-Control-Request-Headers: authorization,content-type"

# 2) 模拟实际请求
curl -i -X POST "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Content-Type: application/json" \
  -d '{}'
```

重点检查响应中是否包含：

```text
Access-Control-Allow-Origin: https://www.aibang.com
Access-Control-Allow-Methods: ...
Access-Control-Allow-Headers: ...
Vary: Origin
```

**逐层直连**（在能访问内网的机器或 Pod 上执行，替换为实际地址）：

```bash
# LB 之后：直连 Nginx
curl -i -X OPTIONS "http://<nginx-ip>:<port>/v1/xxx" \
  -H "Host: api.aibang.com" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# Nginx 之后：直连 Squid 做代理请求
curl -i -x http://<squid-ip>:3128 -X OPTIONS "http://<kong-dp-host>/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# Squid 之后：直连 Kong DP
curl -i -X OPTIONS "http://<kong-dp-ip>:8000/v1/xxx" \
  -H "Host: api.aibang.com" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"

# Kong 之后：直连 Runtime
curl -i -X OPTIONS "http://<runtime-svc>:<port>/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST"
```

### 3.3 判读规则

| 现象 | 结论 |
|---|---|
| Runtime 直连就有 CORS 头，经过 Kong 后消失 | Kong 插件或路由配置问题（如 OPTIONS 未被路由或被认证拦截） |
| Kong 有、Squid 之后没有 | Squid 剥离头或缓存了无 `Vary: Origin` 的响应 |
| Nginx 有、LB 之后没有 | LB 层问题：Cloud CDN 缓存、Cloud Armor、URL Map 路由 |
| 某一层出现两份相同 ACAO | **多层重复添加**，需要收敛到一层 |
| 每一层都没有 | 没有任何一层配置了 CORS |

### 3.4 排查流程图

```mermaid
graph TD
    Start[浏览器报 CORS 错误] --> Q1{Network 面板里<br/>是否有 OPTIONS 请求}
    Q1 -->|没有 OPTIONS| Simple[简单请求<br/>检查实际响应是否缺 ACAO]
    Q1 -->|有 OPTIONS| Q2{OPTIONS 状态是否为 2xx}
    Q2 -->|否| Block[被某层拦截<br/>检查 Kong 认证插件 / Squid ACL / Cloud Armor / 重定向]
    Q2 -->|是| Q3{响应头是否含<br/>ACAO / ACAM / ACAH}
    Q3 -->|否| Missing[用 curl 逐层直连<br/>找到丢失头的那一层]
    Q3 -->|是| Q4{ACAO 是否重复<br/>或值不匹配}
    Q4 -->|重复| Dup[多层都加了头<br/>只保留一层 其余 proxy_hide_header 或关闭]
    Q4 -->|值不匹配| Wl[检查白名单 map<br/>检查 Squid 缓存 Vary Origin]
    Q4 -->|正常| Q5{是否带 Cookie / withCredentials}
    Q5 -->|是| Cred[ACAO 不能为 *<br/>需 ACAC true<br/>Cookie 需 SameSite None Secure]
    Q5 -->|否| Hdr[检查 Allow-Headers 和<br/>Allow-Methods 是否覆盖请求]
    Simple --> Missing
```

---

## 4. 解决方案：应该改哪里

### 4.1 核心原则

1. **哪个域名被浏览器直接调用，就在那条链路上配置**，即 B 配 B，C 配 C。
2. **整条链路只能有一层负责 CORS**，否则会出现重复头。
3. **推荐位置**：链路最前端、你能控制的一层。你的链路里推荐顺序是：
   - **首选：Nginx**（第一个可控的 HTTP 层，且可直接响应 OPTIONS，不必打到后端）
   - **次选：Kong `cors` 插件**（如果希望按 API / Route 粒度管理，且 Nginx 不方便改）
   - **不推荐**：在 Runtime 应用里写，除非前面各层都不处理

```mermaid
graph LR
    Br[Browser] --> LB[GCP LB<br/>不配 CORS]
    LB --> N[Nginx<br/>推荐在此配置 CORS]
    N --> S[Squid<br/>不配 注意缓存 Vary]
    S --> K[Kong DP<br/>如在此配则 Nginx 不配]
    K --> R[Runtime<br/>不配]
```

### 4.2 Nginx 配置示例（B 与 C 各自的 Nginx 都按此配置）

```nginx
# 放在 http 块：白名单映射，只有匹配的 Origin 才会被回显
map $http_origin $cors_origin {
    default                      "";
    "https://www.aibang.com"     $http_origin;
    # 如有多个前端，继续追加
    # "https://other.aibang.com" $http_origin;
}

server {
    listen 80;
    server_name api.aibang.com;   # C 则为 www.clienta.com

    location / {
        # 1) 预检请求：Nginx 直接响应，不转发后端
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

        # 2) 实际请求：先隐藏上游可能已有的 CORS 头，避免重复
        proxy_hide_header Access-Control-Allow-Origin;
        proxy_hide_header Access-Control-Allow-Credentials;
        proxy_hide_header Access-Control-Allow-Methods;
        proxy_hide_header Access-Control-Allow-Headers;
        proxy_hide_header Access-Control-Expose-Headers;

        add_header Access-Control-Allow-Origin      $cors_origin always;
        add_header Access-Control-Allow-Credentials "true" always;
        add_header Access-Control-Expose-Headers    "X-Request-Id" always;
        add_header Vary                             "Origin" always;

        proxy_pass http://squid_upstream;
    }
}
```

> **说明**：`$cors_origin` 为空时 `add_header` 不会输出该头，因此非白名单 Origin 不会拿到放行头。

### 4.3 如果选择在 Kong 上配置（则 Nginx 不要再加）

```yaml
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

**注意**：Kong 的 `cors` 插件要生效于 OPTIONS，路由必须能匹配到 OPTIONS 方法（Route 的 `methods` 如果限定了 GET/POST，需要加上 OPTIONS，或不限定）。

### 4.4 其他层需要注意的地方

| 层 | 注意事项 |
|---|---|
| **GCP LB** | 通常不加 CORS 头。检查：①Cloud CDN 是否缓存了响应（需 cache key 包含 Origin，或不缓存带 CORS 的接口）；②Cloud Armor 是否拦截 OPTIONS；③URL Map 是否对 OPTIONS 做了不同路由 |
| **Squid** | 如果开启缓存，需确保响应带 `Vary: Origin`，否则会把 Origin X 的响应缓存后返回给 Origin Y。API 流量建议不缓存 |
| **Kong** | 认证插件（key-auth、jwt、oauth2 等）会拒绝不带凭证的 OPTIONS，需要用 CORS 插件先于认证处理，或让 Nginx 直接响应 OPTIONS |
| **Runtime** | 如果框架（Spring、Express 等）自带 CORS 配置，需要关闭，避免与 Nginx 重复 |

---

## 5. 规避方案：从架构上消除 CORS

如果不想维护多条链路的 CORS 配置，可以让浏览器只访问**同源地址**。

```mermaid
graph LR
    Br[Browser] -->|"同源请求<br/>https://www.aibang.com/api/b/..."| A[A 平台 反向代理 或 BFF]
    A -->|服务端调用| B[B API]
    A -->|服务端调用| C[C API]
```

| 方案 | 做法 | 优点 | 缺点 |
|---|---|---|---|
| **同源反向代理** | 在 A 的入口（AWS 上的 Nginx / ALB / CloudFront）把 `/api/b/` 转发到 B，`/api/c/` 转发到 C | 彻底无 CORS，也无预检开销 | A 平台承担转发，增加跨云链路 |
| **BFF 聚合** | A 的后端统一调用 B、C，再返回给前端 | 前端简单，鉴权集中 | 开发成本较高 |
| **维持跨域** | 按第 4 节在 B、C 配置 | 改动小 | 每个被浏览器直连的域名都要维护白名单 |

---

## 6. 注意事项与最佳实践

- **改配置前先备份**，Nginx 修改后先 `nginx -t` 校验，再 `nginx -s reload`。
- **带 Cookie 的跨站场景**：`aibang.com` 与 `clienta.com` 是**不同站点（cross-site）**，Cookie 需要 `SameSite=None; Secure`，且浏览器可能拦截第三方 Cookie。建议改用 `Authorization` 头携带 Token，避免依赖 Cookie。
- **不要用 `*` 当白名单**，尤其是带凭证时；使用 `map` 精确匹配 Origin。
- **务必加 `Vary: Origin`**，否则 Squid、CDN、浏览器缓存可能返回错误的 ACAO 值。
- **`always` 参数不能省**：否则 4xx、5xx 响应不带 CORS 头，浏览器会把真实错误误报成 CORS 错误，增加排障难度。
- **单一职责**：CORS 只在一层配置，其他层要么不配，要么用 `proxy_hide_header` 隐藏上游的头。
- **B → C 的服务端调用不要加 `Origin` 相关逻辑**，也不需要为它配置 CORS。如果 B → C 调用失败，那是网络、证书或鉴权问题，不是 CORS。

### 快速自检清单

```text
□ 浏览器直接调用的每个域名，是否都有 CORS 配置
□ 整条链路是否只有一层添加 CORS 头
□ OPTIONS 请求是否能得到 2xx 且不被认证拦截
□ ACAO 是否精确等于页面 Origin，而非 * 或错误值
□ 带凭证时是否有 ACAC true，且 Cookie 满足 SameSite None Secure
□ Allow-Headers 是否覆盖了 Authorization 等自定义头
□ 响应是否带 Vary: Origin，缓存层是否会串 Origin
```