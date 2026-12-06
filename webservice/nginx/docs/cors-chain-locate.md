
# 链式调用（A 调 B 调 C）的 CORS 问题定位手册

> **📌 本文已合并进统一手册**: [cors-unified-guide.md](cors-unified-guide.md)（CORS 场景 → 定位 → Nginx 白名单配置 的单一入口）。本文保留作为该专题的细节参考。


> **文档版本**: 1.0.0
> **更新日期**: 2026-05-12
> **定位目标**: 面对 A 调 B 调 C 的链式调用，**先判断问题出在哪一跳、错在哪一环**，再谈怎么修
> **主文档**: [nginx-cors-deep-dive.md](nginx-cors-deep-dive.md)（修法与配置模板在那里）
> **配套脚本**: [cors-chain-probe.sh](cors-chain-probe.sh)（逐跳探针）

---

> **速览：两个高频问题的直接回答**
>
> **Q1：定位出来之后，是不是改 A 的 nginx 配置就行了？**
> **不一定。** 只有"形态一（真 CORS）"才改 A 的 CORS 配置；"形态二（伪 CORS）"的真正故障源在 **leg-2 / leg-3**（B 或 C），A 侧只是"**掩盖原因**"（错误响应没带 CORS 头），只需补一个 `always`，让下次一眼看出真实状态码。
>
> **Q2：遇到 CORS 问题，错误码是什么？是 502 吗？**
> **CORS 没有专属错误码。** 它是浏览器的策略判定，不是 HTTP 状态码。
> - **形态一**：curl 拿到的真实状态码通常是 **200**（响应成功到达，只是头不合格）；浏览器显示 **(failed)** / Firefox **status 0**；JS 侧拿到 `TypeError: Failed to fetch`。
> - **形态二**：真实状态码是上游给的 **401 / 403 / 500 / 502 / 504**，被 CORS 头缺失掩盖成 CORS 错误。**502 是链式里最常见的"伪 CORS"信号，但它不是 CORS 的错误码。**
>
> | 形态 | curl 真实状态码 | 浏览器显示 | 要改哪里 |
> |---|---|---|---|
> | **形态一 · 真 CORS** | **200**（多数） | (failed) / status 0 | **A 的 CORS 配置**（map 白名单 + 预检短路 + always + Vary，单一权威层） |
> | **形态二 · 伪 CORS** | **401 / 403 / 500 / 502 / 504** | (failed)（body 被隐藏） | **故障源在 leg-2 / leg-3**；A 侧只补 always（可观测性） |
>
> 展开见 [§1.4](#14-两个高频问题的展开回答)；修法见 [nginx-cors-deep-dive.md](nginx-cors-deep-dive.md)。

## Table of Contents

0. [一句话结论](#0-一句话结论)
1. [关键前提：CORS 只存在于"浏览器那一跳"](#1-关键前提cors-只存在于浏览器那一跳)
2. [定位总流程（6 步法）](#2-定位总流程6-步法)
3. [三种典型表面症状的定位流程](#3-三种典型表面症状的定位流程)
4. [链式场景专有陷阱清单](#4-链式场景专有陷阱清单)
5. [完整定位演练：shop → api → mid → core](#5-完整定位演练shop--api--mid--core)
6. [归因决策树](#6-归因决策树)
7. [探针脚本用法](#7-探针脚本用法)
8. [定位完成后，转修复](#8-定位完成后转修复)
9. [定位侧检查清单](#9-定位侧检查清单)

---

## 0. 一句话结论

> **链式调用里，CORS 只会出现在"浏览器直接调用的那一跳"。其余所有跳都是服务端调用，不存在 CORS。**
> 真正要定位的，是"**故障面**"（浏览器看到的失败）与"**故障源**"（真正出错的那一跳）**是不是同一跳**。

| 结论 | 说明 |
|---|---|
| 浏览器报的 CORS 错误，**只可能**来自浏览器直连的那一跳 | 其余跳的错误只能通过"错误响应里有没有 CORS 头"来间接暴露 |
| 如果浏览器显示的是 401/403/500/502 | **那不是 CORS 问题**，只是错误响应没带 CORS 头，导致真实状态码被浏览器隐藏 |
| 如果浏览器显示的是 (failed) 或 status 0 | 响应头层面就没通过 CORS 校验（也可能混合内容 / 证书 / 策略拦截） |
| 定位第一步永远是 | **拿到真实状态码**（curl 复现 + DevTools 看 Status 列），而不是先改配置 |
| 定位第二步是 | **自下而上逐跳探针**（先打 C，再打 B，再打 A），找出第一处不正常的跳 |

---

## 1. 关键前提：CORS 只存在于"浏览器那一跳"

### 1.1 链路模型（先给每一跳打标签）

以你问的 A 调 B 调 C 为例，先画出链路，并标注**每一跳的客户端是谁**：

```
  [浏览器]  用户在 https://shop.aibang.com 打开页面
      |
      | leg-1  浏览器 -> A     (跨源: shop.aibang.com  vs  api.aibang.com)
      |        ★ 只有这一跳受 CORS 约束
      v
  [A]  https://api.aibang.com/v1/orders        (聚合层 / BFF, 对浏览器暴露)
      |
      | leg-2  A -> B        (服务端调用: 无 CORS)
      v
  [B]  https://mid.aibang.com/v1/settlement    (中台, 内网)
      |
      | leg-3  B -> C        (服务端调用: 无 CORS)
      v
  [C]  https://core.aibang.com/v1/inventory    (下游, 内网)
```

| 跳 | 客户端 | 受同源策略约束？ | 需要 CORS 头？ | 谁负责返回 CORS 头 |
|---|---|---|---|---|
| leg-1 | 浏览器 | **是** | **是** | **A**（A 的对外入口 Nginx / 网关 / 应用） |
| leg-2 | A（服务端） | 否 | 否 | 无 |
| leg-3 | B（服务端） | 否 | 否 | 无 |

### 1.2 由此推出的四条铁律

| # | 铁律 | 含义 |
|---|---|---|
| 1 | **CORS 头是"浏览器面向的端点"的属性，不是"跳"的属性** | 一条链上可能有多个端点同时被浏览器直接调用（浏览器→A、浏览器→B），**那两处都要各自配 CORS**；只被服务端调用的 B、C 不需要 |
| 2 | **服务端跳的错误，只能通过 A 的响应"泄露"出来** | B→C 挂了 → B 返回 502 → A 收到 502 → A 决定怎么返回给浏览器 |
| 3 | **错误响应带不带 CORS 头，决定了浏览器能否说出真相** | A 的 502 响应**带** ACAO → 浏览器显示 502，我们立刻知道是上游问题；**不带** → 浏览器只说 CORS 错误，"故障面"把"故障源"掩盖了 |
| 4 | **不要在服务端跳上找 CORS 配置** | 在 B、C 上翻 CORS 配置是**方向性错误**，它们根本不参与浏览器握手 |

### 1.3 由此得到两种可能的故障形态

| 形态 | 描述 | 定位方向 |
|---|---|---|
| **形态一：真 CORS** | leg-1 的响应**头**不满足浏览器校验（缺 ACAO / ACAO 值不等于 Origin / 多个 ACAO / ACAO 是星号但带凭据） | 定位 **A 的 CORS 头配置** |
| **形态二：伪 CORS** | leg-1 的响应**状态码**是 4xx/5xx（真正的问题在 leg-2 / leg-3），只是 A 在错误响应上没带 CORS 头，浏览器把"读不到 body"报成 CORS 错误 | 定位 **leg-2 / leg-3 的真实错误**（鉴权、超时、TLS、上游 5xx） |

> **这两种形态的区分是本次定位的核心。** 链式场景里绝大多数"链路 CORS 问题"其实是形态二。

### 1.4 两个高频问题的展开回答

#### Q1：定位落点是不是 A 的 nginx？

| 定位结论 | 要改哪里 | 具体改什么 |
|---|---|---|
| 形态一：leg-1 的响应头不合格 | **A 的 CORS 权威层**（A 的入口 Nginx / Kong / 应用，三选一） | map 白名单精确列举 Origin；预检 OPTIONS 本地短路 204；ACAM / ACAH 列全；所有头带 always；Vary: Origin；下游重复头 proxy_hide_header |
| 形态二：上游 4xx / 5xx 被掩盖 | **故障源所在的跳**（B 或 C） | 鉴权透传 / 超时预算 / mTLS 证书 / upstream 配置 / 头大小……见 §4 陷阱清单 |
| 形态二 + 掩盖原因 | **A 的错误响应也带 CORS 头** | `add_header ... always`（可观测性改造：让下次一眼看出真实状态码） |
| 链上有多个浏览器直连端点 | **每个直连端点各自配 CORS** | A、B 若都被浏览器直连，两处都要配；否则会出现 Multiple ACAO |

> **一句话**：*定位决定改哪里*。定位到形态一 → 改 A 的 CORS；定位到形态二 → 改 B / C（真实的错），A 只负责"别再把真相藏起来"。

#### Q2：CORS 的"错误码"是什么？

**CORS 没有错误码。** 它不是 HTTP 状态码，而是浏览器在**收到响应之后**做的一次策略判定。判定失败时浏览器只做两件事：

1. 在 Console 报错；
2. **不把响应体暴露给 JS**（`fetch` 抛 `TypeError` / Network Error）。

所以"错误码"要分三层看：

| 层 | 你看到什么 | 作用 |
|---|---|---|
| 浏览器策略层 | Console 的 CORS 报错文本；Network 里 (failed) 或 Firefox status 0；JS 侧 TypeError | 只是**表象** |
| HTTP 层（真实状态码） | 只有 curl 能拿到 | **定位的唯一真相** |
| 链内层 | 每跳的 `$status` / `$upstream_status` | 指出**谁真正出的错** |

**真实状态码 → 含义对照（定位时直接查这张表）**：

| curl 拿到的真实状态码 | 形态 | 含义 | 首查 |
|---|---|---|---|
| **200**（响应体正常但 JS 读不到） | 形态一 | 响应头不合格 | ACAO 缺失 / 值不等于 Origin / 重复 / 星号+凭据 |
| **401 / 403** | 形态二 | 鉴权失败 | 服务端跳有没有带 Authorization / Cookie |
| **500** | 形态二 | 业务异常 | 上游应用日志 |
| **502** | 形态二 | 上游异常或连不上 | `$upstream_status` 是否为 `-`；连接 / DNS / SNI / mTLS；头大小超限 |
| **504** | 形态二 | 超时 | 逐跳测耗时，找出最慢的一跳 |
| **302 / 301** | 形态一 | 跨域重定向被拒 | SSO 拦截 / 目标域缺 CORS 头 |
| 预检 **404 / 405** | 形态一 | OPTIONS 没被短路 | 入口层短路 OPTIONS → 204 |
| 预检 **204 但头不全** | 形态一 | ACAM / ACAH 缺 | 补全预检头 |

**浏览器怎么读（Chrome / Firefox 差异）**：

| 浏览器表现 | 含义 |
|---|---|
| Chrome：Network 显示 **200**，Console 报 CORS 错误 | 响应到了但头不合格 → 形态一 |
| Chrome：Network 显示 **(failed)** | 可能在头层被否决（形态一），也可能是错误响应缺头（形态二）→ 用 curl 区分 |
| Firefox：请求显示 **status 0** | 与 Chrome 的 (failed) 等价 |
| 真实请求**根本没发出**（Network 里只有 OPTIONS） | 预检失败 → 修预检响应 |
| Console 报 Mixed Content | 与 CORS 无关，是 http / https 混用 |
| Network 显示 (blocked by client) | 浏览器扩展 / 企业策略拦截，与我们无关 |

> **一句话**：**别问"CORS 的错误码是多少"，要问"curl 拿到的真实状态码是多少"。** 前者永远没有答案，后者才是定位的起点。

---

## 2. 定位总流程（6 步法）

### Step 1 · 确认这条链上到底有没有浏览器参与

| 问题 | 怎么判断 | 结论 |
|---|---|---|
| 失败调用是**谁**发起的？ | 看浏览器 DevTools / 客户端日志 | 浏览器发起 → 形态一或形态二；服务端发起 → **没有 CORS**，直接查 leg-2/3 |
| 链路上有**几个**浏览器直连的端点？ | 画出链路图，标出所有来自浏览器的箭头 | 每个直连端点**各自**需要 CORS 头 |

> 服务端发起却报"CORS"的，几乎总是：401 鉴权失败、502/504 超时、302 跳登录页、TLS 失败、SSRF 被拦。**此时不要往 CORS 上想**。

### Step 2 · 拿到"真实状态码"（区分形态一与形态二）

| 观测点 | 现象 | 判定 |
|---|---|---|
| DevTools Network 的 Status 列 | **200 / 4xx / 5xx 等具体数字** | 浏览器**收到了响应**，只是 body 被隐藏 → **形态二**（或 ACAO 值不对）。立刻去看 CORS 头是否缺失 / 不匹配 |
| DevTools Network 的 Status 列 | **(failed)**，或 Firefox 显示 **status 0** | 浏览器在**响应头层面**就否决了 → **形态一**（也可能混合内容 / 证书 / 企业策略拦截） |
| Console 报错 "No 'Access-Control-Allow-Origin' header is present" | — | 形态一，且是**缺头** |
| Console 报错 "must not be the wildcard '*' ... credentials mode is 'include'" | — | 形态一，且是**星号 + 凭据**冲突 |
| Console 报错 "value ... is not equal to the supplied origin" | — | 形态一，且是**值不匹配**（典型：用了 `$host`） |
| Console 报错 "Response contains multiple Access-Control-Allow-Origin headers" | — | 形态一，且是**多层重复**（链式里很常见：A 和 B 都加了） |
| Console 报错 "CORS request external redirect not allowed" | — | 形态一 + **重定向**（A 返回 302，跨域） |
| Console 报 CORS 错误但 Network 有明确状态码 | — | **形态二** |

**用 curl 复现（关键一步，能拿到浏览器看不到的真实状态码与响应头）**：

```
# 用与浏览器完全相同的 Origin 与预检头复现 leg-1
curl -sk -X OPTIONS 'https://api.aibang.com/v1/orders' \
  -H 'Origin: https://shop.aibang.com' \
  -H 'Access-Control-Request-Method: POST' \
  -H 'Access-Control-Request-Headers: authorization,content-type' \
  -D - -o /dev/null
它在问服务器：“https://shop.aibang.com 这个来源，想用 POST 方法，带 authorization 和 content-type 这两个头，能不能调你？”

关键看返回里有没有这几项：

- HTTP/1.1 204 或 200：预检本身通过了状态码这一关。如果是 404、405、401，说明服务器根本没正确处理 OPTIONS 请求
- Access-Control-Allow-Origin: https://shop.aibang.com：允许的来源必须是这个精确值，或者 *。没有这一行，浏览器直接拦
- Access-Control-Allow-Methods: POST：必须包含 POST
- Access-Control-Allow-Headers: authorization, content-type：必须包含这两个头，大小写不敏感
- Access-Control-Max-Age：可选，预检结果能缓存多久
- Access-Control-Allow-Credentials: true：只有前端用了 credentials: include 才需要。如果这里是 * 又要带凭证，那也是错的

预检还有一个要点：OPTIONS 请求本身不应该要求登录。如果预检返回 401，基本就是后端把鉴权中间件套到了 OPTIONS 上，配置错了。

# 再复现真实请求
curl -sk -X POST 'https://api.aibang.com/v1/orders' \
  -H 'Origin: https://shop.aibang.com' \
  -H 'Authorization: Bearer dummy' \
  -H 'Content-Type: application/json' \
  -D - -o /dev/null


预检通过不等于真实请求就能用，这一步验证真实请求回来时，服务器是不是也带了 CORS 响应头。

这里故意用 Bearer dummy，是一个假 token，目的是把 CORS 问题和业务鉴权问题分开。这一步即使返回 401 也是正常的，重点看响应头里有没有 Access-Control-Allow-Origin：

- 返回 401 但带了 Access-Control-Allow-Origin: https://shop.aibang.com：CORS 是对的，问题在 token 无效，换真 token 就行
- 返回 401 且没有这个头：浏览器会先报 CORS 错误，把真正的 401 盖住，你在浏览器里永远看不到真实原因
- 返回 200 但没有这个头：curl 看着是通的，浏览器照样拦，因为 curl 不执行 CORS 策略，浏览器才执行。curl 只是帮你把头打印出来，让你自己判断

另外注意，这条命令没有发请求体，POST 的是空 body。服务器可能因为缺字段返回 400，这对 CORS 验证没影响，但不能用它来证明“下单业务逻辑是通的”。

公共参数是什么意思
- -s：静默，不输出进度条
- -k：跳过 TLS 证书校验。内网、自签证书时方便，但它会掩盖证书问题，正式环境验证时不要加
- -D -：把响应头打印到标准输出
- -o /dev/null：丢掉响应体，只看状态码和头
它能验证什么，不能验证什么

能验证：

- 服务器有没有正确处理 OPTIONS 预检
- Allow-Origin、Allow-Methods、Allow-Headers 三项是否都对得上
- 预检和真实请求是不是都带了 CORS 头
- 到底是 CORS 拦了，还是鉴权、业务逻辑拦了

不能验证：

- 浏览器里的真实行为，比如 fetch 的 mode、credentials 设置、cookie 策略
- 换真 token、带真实请求体之后，下单业务能不能跑通
- 证书、DNS、负载均衡这些 curl 之外的问题，-k 还会把证书问题藏起来




这两条命令是在用 curl 手动复现浏览器发 CORS 请求的两个阶段，目的是把浏览器只在控制台报一句 CORS error 的问题，拆开看服务器到底在哪个阶段、哪一项上拒绝了。

浏览器本身不会告诉你真实状态码和响应头，curl 可以。

背景：为什么要分两步

shop.aibang.com 要调 api.aibang.com/v1/orders，这是跨域请求。浏览器在真正发 POST 之前，会先判断这个请求是不是“简单请求”。

这里不是，因为同时满足了两个触发预检的条件：

- 自定义头 Authorization: Bearer ...
- Content-Type: application/json，不是简单请求的三种类型之一

所以浏览器会先发一次预检，再发真实请求。两条 curl 正好对应这两步。


```

> **判读**：curl 拿到 502 → 形态二，继续 Step 3-4 找 leg-2/leg-3 的原因；curl 拿到 200 但没有 ACAO → 形态一，回到 A 的 CORS 配置。

### Step 3 · 自下而上逐跳探针（Hop Ladder）

**这是定位链式问题最有效的手段**：从链尾往链头打，每一跳都用**和真实调用完全一样的头**，找出"第一个不正常"的跳。

| 顺序 | 探针 | 做法 | 正常判据 |
|---|---|---|---|
| 1 | **C 直接** | 在集群内 curl C 的接口（带 B 会带的认证头） | 200 + 业务数据正确 |
| 2 | **B 直接**（跳过 A） | curl B，让 B 去调 C | 200；**没有** 5xx / 超时 |
| 3 | **B 直连 A 的等价请求** | curl B，**复刻 A 发给 B 的全部头**（Authorization / X-Request-Id / 自定义头 / body） | 200；说明 A→B 这一跳的请求形态没问题 |
| 4 | **A 直连** | curl A（带浏览器的 Origin + 凭据） | 状态码与 body 正确；且 ACAO 正确（形态一检查） |
| 5 | **浏览器** | 真实浏览器 | 端到端通 |

**探针纪律**（不遵守就白测）：

| 纪律 | 原因 |
|---|---|
| 每跳都带**相同的认证头** | 服务端跳最容易丢的就是 Authorization / Cookie / X-Request-Id |
| 每跳都带**相同的自定义头** | 少带一个头，可能触发不同的鉴权分支或 400 |
| 探针要在**与生产相同的网络位置**打 | 从办公网 curl 内网服务会超时 / 被 ACL 拦，容易误判 |
| 记录**每一跳的耗时** | 定位超时类问题（预检超时、leg-3 慢导致 leg-2 超时） |
| 探针也带 `Origin` 头 | 有些网关的行为会因有无 Origin 而不同（有的只在带 Origin 时才加 CORS 头） |

### Step 4 · 用关联 ID 跨跳追踪

链式调用最怕"日志对不上"。必须让**同一个 ID 贯穿每一跳**。

| 组件 | 做法 |
|---|---|
| 浏览器 → A | A 在收到请求时**生成** `X-Request-Id`（若请求已带则沿用） |
| A → B | `proxy_set_header X-Request-Id $http_x_request_id;`（透传） |
| B → C | 同上透传 |
| 日志 | 每一跳都打印 `X-Request-Id` 与上游地址 |

```
# Nginx：生成/透传关联 ID 并记入日志
map $http_x_request_id $req_id {
    default   $request_id;              # 请求带了就用带的
    ""        $request_id;              # 没带就用 nginx 自带的
}

log_format chain '$time_iso8601 rid=$req_id '
                  'client=$remote_addr "$request" $status rt=$request_time '
                  'up=$upstream_addr ustatus=$upstream_status urt=$request_uri '
                  'origin="$http_origin" host="$host"';

server {
    access_log /var/log/nginx/access.log chain;

    location / {
        proxy_set_header X-Request-Id $req_id;
        proxy_pass http://mid-upstream;
    }
}
```

**定位手法**：拿浏览器侧拿到的 `X-Request-Id`（或时间窗内的 `$request_id`），在**每一跳的日志**里 grep：

```
# 在 A、B、C 的日志里同时搜同一个 ID
grep 'rid=<UUID>' a.log b.log c.log
# 输出形如:
# a.log  rid=xxx ... 200 rt=1.02 up=10.0.0.5:8080
# b.log  rid=xxx ... 502 rt=30.01 up=10.0.0.9:8080   <-- 慢且失败
# c.log  rid=xxx ... (无记录)                        <-- C 根本没收到请求
```

**判读表**：

| 日志形态 | 结论 |
|---|---|
| A 有、B 无 | 请求没离开 A（A→B 的连接 / 路由 / ACL 问题） |
| A 有、B 有、B 的 upstream 有、C 无 | B→C 这一跳断了（B 的上游配置、DNS、ACL、证书） |
| 三跳都有，但 B 的状态是 5xx | 问题在 B 自身或 B→C 的响应处理 |
| 三跳都有、全部 200，但浏览器报 CORS | 回到形态一，查 A 的 CORS 头 |
| C 有记录但耗时极长 | 超时类问题：leg-3 慢 → 逐跳加超时，定位哪一跳先超时 |

### Step 5 · 判定"哪一跳的哪一环"

用三张表交叉定位：§1.1 链路标签表（这一跳是否涉及 CORS）、§4 陷阱清单（现象 → 该跳最可能的原因）、§6 归因决策树（从现象倒推）。

### Step 6 · 出结论（定位报告模板）

定位完成后，产出一份可交接的结论：

```
现象: 浏览器控制台报 CORS 错误，Network 中该请求状态为 (failed)
真实状态码: curl 复现 leg-1 得到 502 Bad Gateway
故障面: leg-1 (浏览器 -> A)
故障源: leg-2 (A -> B)，B 返回 502
证据:
  - A 日志: rid=xxx 502 rt=30.02 up=10.0.0.5:8080 ustatus=502
  - B 日志: rid=xxx 502 rt=30.01 up=10.0.0.9:8080 ustatus=-
  - C 日志: 无 rid=xxx 记录  -> B 未把请求送到 C
判定: B -> C 这一跳失败；B 对 C 的上游解析/连接/证书有问题
责任: B 侧（B 的 nginx upstream / mTLS 客户端证书）
附带风险: A 的 502 响应没有 CORS 头 -> 浏览器把 502 显示成 CORS 错误，掩盖了真实原因
```

---

## 3. 三种典型表面症状的定位流程

### 3.1 症状一：Network 里显示 (failed)，无状态码

**含义**：浏览器连响应头都没接受。

| 排查顺序 | 检查 | 手段 |
|---|---|---|
| 1 | 响应是否真的带了 ACAO | curl 看 leg-1 响应头 |
| 2 | ACAO 值是否**等于** Origin | curl 对比 |
| 3 | 是否**多个** ACAO | curl 数一下出现次数（链式里 A、B 都加就会重复） |
| 4 | 是否 ACAO 是星号但前端带凭据 | 看 ACAO 与前端 fetch 配置 |
| 5 | 是否**重定向** | curl 看 3xx；注意 curl 跟随重定向后看到的是落地页，容易被误导 |
| 6 | 是否**混合内容**（页面 https，API http） | DevTools Console 是否有 Mixed Content 警告 |
| 7 | 是否**证书 / TLS**问题 | curl 加 -v 看握手；DevTools 看证书错误 |
| 8 | 是否被**浏览器扩展 / 企业策略**拦截 | DevTools Network 显示 (blocked by client) |
| 9 | 是否**预检失败**（真实请求根本没发出） | Network 里只有 OPTIONS，没有真实请求 → 问题在预检响应（状态码 / ACAM / ACAH） |

### 3.2 症状二：Network 里有**明确状态码**（401 / 500 / 502），但前端说"网络错误"

**含义**：形态二。真实错误被"没有 CORS 头"掩盖。

| 定位动作 | 说明 |
|---|---|
| 1. 用 curl 拿到**真实状态码和响应体** | 浏览器看不到 body，curl 能看到 |
| 2. 定位是哪一跳产生的这个状态码 | 看 A 的 `$upstream_status`：A 返回 502 且 `ustatus=502` → 是上游给的；`ustatus=-` → A 自己生成（超时 504、连不上） |
| 3 | 若是 401 / 403 | 是**鉴权**：服务端跳没带上 Authorization / Cookie（最常见）；或 token 过期 |
| 4 | 若是 504 | 是**超时**：逐跳加超时，看哪一跳先超时 |
| 5 | 若是 502 | 上游连接 / 证书 / SNI 问题；或**响应头过大**（见 §4.1） |
| 6 | 若是 500 | 业务异常，查上游应用日志 |
| 7 | 若上游返回 502 且 `ustatus=-` | A 连不上上游：upstream 配置、端口、ACL、SNI |

> **这一步是链式定位的核心分水岭**：有状态码 = 不是 CORS 的锅，别再往 CORS 方向查。

### 3.3 症状三：状态码 200，但 JS 读不到 body

| 检查 | 说明 |
|---|---|
| ACAO 是否缺失 | 最常见 |
| ACAO 值是否等于 Origin | 链式里常见：A 是网关、B 也加了头导致重复；或 A 用了 `$host` |
| 是否多个 ACAO | A 与 B 都加 → 重复 |
| 响应体是不是被前端代码主动丢弃 | 例如 A 返回 200 但 body 是错误 JSON，前端 catch 后抛网络错误 |

---

## 4. 链式场景专有陷阱清单

### 4.1 头放大导致 502（链式最隐蔽的一类）

每一跳都可能加头：`X-Forwarded-For`、`X-Forwarded-Proto`、`X-Request-Id`、`traceparent`、`X-Client-Cert-CN`、Cookie、Authorization……

| 现象 | 根因 | 定位手段 |
|---|---|---|
| A → B 突然 502，**所有**请求都失败，不随业务变化 | 请求头总大小超过 B 的 `large_client_header_buffers`（默认 8k） | 在 A 侧记录出站请求头大小；对比 B 的 `client_header_buffer_size` / `large_client_header_buffers` 配置 |
| B → C 502，上游 `ustatus=-` | 同上，发生在 B→C | 在 B 侧测量 |
| 只有**特定长度的 Cookie / JWT** 时失败，短的就正常 | 头大小处于临界点 | 用真实最长的 Cookie / Token 复现；逐步加头定位临界点 |
| 上游返回 502 且日志里出现 "upstream sent too big header" | **响应头**过大（下游返回了一堆头，A 侧 `proxy_buffer_size` 装不下） | 检查下游返回头数量；调大 `proxy_buffer_size` / `proxy_buffers` |

### 4.2 ACAO 重复（链式里很常见）

| 现象 | 根因 | 定位手段 |
|---|---|---|
| 浏览器报 "Response contains multiple Access-Control-Allow-Origin headers" | A 和 B 都配了 CORS，A 又把 B 的 ACAO 原样透传给浏览器 | curl leg-1，用 `grep -ci 'access-control-allow-origin:'` 数出现次数；再逐跳 curl 看是谁先加的 |
| 链上有两个浏览器直连端点 | A、B 都被浏览器直接调用 | 两个端点**各自**配 CORS（这是**正常**的，不是重复） |

> **区分**：重复 = 同一个响应里有 2 个 ACAO；两个端点 = 两个不同 URL 各有 1 个 ACAO。定位时先确认是哪个。

### 4.3 302 跳登录页（看起来最像 CORS）

| 现象 | 根因 | 定位手段 |
|---|---|---|
| 浏览器报 "CORS request external redirect not allowed" 或跨域重定向被拒 | A 或 B 返回 302 到 SSO 登录域 | curl 不跟随重定向看 3xx；再用跟随重定向的 curl 看最终落地页是哪里的 HTML |
| 链式里：leg-2 返回 302，A 跟随后把登录页 HTML 透传给浏览器 | 服务端客户端默认跟随 302 | 在 A→B 的 curl 上跟随重定向观察；或让 B 对 XHR 类请求返回 **401** 而不是 302 |
| 302 目标是我们自己的另一个域 | 跨域重定向仍需 CORS 头 | 目标端点也要有 CORS 配置 |

### 4.4 认证信息在服务端跳丢失

| 丢失的东西 | 后果 | 定位手段 |
|---|---|---|
| **Authorization** | B 返回 401 → 形态二 | 对比"A 发给 B 的请求头"与"B 收到的请求头"；检查 A 的 nginx 是否漏配 `proxy_set_header Authorization $http_authorization;` |
| **Cookie** | B 认为未登录 | 服务端跳默认**不会**转发浏览器 Cookie；A 若要以用户身份调 B，必须显式透传 |
| **X-Request-Id / X-Tenant-Id / traceparent** | 下游鉴权 / 审计维度错乱，甚至 400 | 同上，比对两侧头部 |

**定位命令（对比两侧头部）**：

```
# A 侧（出站）
tcpdump -i any -A 'tcp port 8000 and host 10.0.0.5' | grep -iE 'authorization|cookie|x-request-id'
# B 侧（入站）
tcpdump -i any -A 'tcp port 8080' | grep -iE 'authorization|cookie|x-request-id'
```

> 用 nginx 日志更稳：把 `$http_authorization` 是否存在记进日志（**注意脱敏**，只记存在性与前几位）。

### 4.5 hop-by-hop 头与路径改写

| 现象 | 根因 | 定位手段 |
|---|---|---|
| B 收不到某个头 | nginx 默认不转发 hop-by-hop 头（Connection、Keep-Alive、TE、Upgrade、Proxy-*） | 显式 `proxy_set_header` |
| B 返回 404 | A 的 `proxy_pass` 带 URI 部分导致路径变了 | 对比"A 收的 `$request_uri`"与"B 收的 `$request_uri`" |
| WebSocket 升级失败 | Upgrade / Connection 未透传 | `proxy_set_header Upgrade $http_upgrade;` 与 `proxy_set_header Connection "upgrade";` |
| A→B 走了 https 但证书域名不符 | SNI 未设置 | `proxy_ssl_server_name on;` 与 `proxy_set_header SNI xxx;` |

### 4.6 内层 mTLS 失败

| 现象 | 根因 | 定位手段 |
|---|---|---|
| B→C 返回 **495**（client certificate error） | C 拒绝了 B 的客户端证书（链不全 / 已过期 / CN 不在白名单） | B 侧看 TLS 错误日志；核对证书链与有效期 |
| B→C 返回 **496**（no client certificate sent） | B 没配置发送客户端证书 | 检查 B 的 `proxy_ssl_certificate` / `proxy_ssl_certificate_key` |
| B→C 返回 502 且 `ustatus=-` | TLS 握手失败 | B 侧把 `error_log` 调到 debug 看握手细节 |

### 4.7 缓存串味（间歇性）

| 现象 | 根因 | 定位手段 |
|---|---|---|
| A 用户正常、B 用户失败，刷新又好了 | 中间缓存层把带 Origin A 的 ACAO 发给了 Origin B | 用两个不同 Origin 各请求一次，对比 ACAO 值；检查每一跳的 `Vary: Origin` |

### 4.8 超时类

| 现象 | 根因 | 定位手段 |
|---|---|---|
| 预检 pending 很久后失败 | 预检请求打到应用，应用不处理 OPTIONS 而挂住 | 看 A 的日志里 OPTIONS 的 `$request_time`；预检应被 A 短路 |
| leg-1 返回 504 | A→B 或 B→C 超时 | 逐跳测耗时；**先找出最慢的一跳**，不要在超时跳上找 CORS |
| 链式放大 | 三跳各有超时预算，累加超限 | 逐跳设置明确的 `proxy_read_timeout` 并对齐总预算 |
| 浏览器预检就超时 | A 的预检处理要等上游 | A 必须**本地短路** OPTIONS，不要转发 |

### 4.9 链式专有陷阱速查表

| 现象 | 首查 | 责任跳 |
|---|---|---|
| 浏览器 (failed) + ACAO 缺失 | A 的 CORS 配置 | leg-1 |
| 浏览器 (failed) + 多个 ACAO | A 与 B 是否都加了 | leg-1 |
| 浏览器 (failed) + ACAO 值不等 | A 是否用了 `$host` | leg-1 |
| 状态码 401 | Authorization / Cookie 是否透传 | leg-2 |
| 状态码 502 + 上游无记录 | 连接 / DNS / SNI / mTLS | leg-2 或 leg-3 |
| 状态码 502 + 所有请求都挂 | 头大小超限 | leg-2 或 leg-3 |
| 状态码 504 | 超时，逐跳测耗时 | 找出最慢的那一跳 |
| 状态码 302 | SSO 拦截 | leg-1 或 leg-2 |
| 间歇性失败 | `Vary: Origin` / 缓存 | 中间缓存层 |
| C 无日志 | B 的上游配置 | leg-3 |

---

## 5. 完整定位演练：shop → api → mid → core

### 5.1 场景设定

| 项 | 值 |
|---|---|
| UI（浏览器） | `https://shop.aibang.com` |
| A（聚合层，对浏览器暴露） | `https://api.aibang.com/v1/orders` |
| B（中台，内网） | `https://mid.aibang.com/v1/settlement` |
| C（下游，内网） | `https://core.aibang.com/v1/inventory` |
| 浏览器请求 | POST + `Authorization: Bearer xxx` + `Content-Type: application/json` |
| 现象 | 浏览器 Console 报 CORS 错误；Network 里该请求状态 **(failed)**，看不到真实状态码 |

### 5.2 第 1 轮：确定形态（形态一 还是 形态二）

**动作 1**：DevTools 看 Status 列 = **(failed)**，且 Console 报 "No 'Access-Control-Allow-Origin' header is present"。

**动作 2**：curl 复现 leg-1。

```
curl -sk -X POST 'https://api.aibang.com/v1/orders' \
  -H 'Origin: https://shop.aibang.com' \
  -H 'Authorization: Bearer dummy' \
  -H 'Content-Type: application/json' \
  -D - -o /tmp/body.txt
```

**输出（关键）**：

```
HTTP/2 502
content-type: application/json
x-request-id: 7f3c1a20-...
# 注意：没有任何 access-control-allow-origin
```

**判定**：

| 观察 | 结论 |
|---|---|
| 真实状态码 **502**（不是 200） | **形态二**：CORS 只是"表象"，真问题在上游 |
| 响应里**完全没有** ACAO | 这是"真凶之一"：A 的错误响应没带 CORS 头 → 浏览器把 502 显示成 CORS 错误 |
| Console 提示缺 ACAO | 与 curl 结果一致，不是浏览器误报 |

> **这一步就排除了"形态一"**：不需要去改 A 的 CORS 白名单，先找谁返回了 502。

### 5.3 第 2 轮：Hop Ladder 自下而上

**探针 1 —— 直接打 C**（在集群内 Pod 里执行，模拟 B→C 的网络位置）：

```
kubectl -n mid exec -it deploy/mid -- \
  curl -s -o /dev/null -w 'status=%{http_code} time=%{time_total}\n' \
  'https://core.aibang.com/v1/inventory?sku=123' \
  -H 'Authorization: Bearer dummy'
# 输出: status=200 time=0.03      -> C 正常
```

**探针 2 —— 打 B，让 B 去调 C**：

```
kubectl -n api exec -it deploy/api -- \
  curl -s -o /dev/null -w 'status=%{http_code} time=%{time_total}\n' \
  'https://mid.aibang.com/v1/settlement?sku=123' \
  -H 'Authorization: Bearer dummy'
# 输出: status=502 time=30.01     -> B 调 C 失败，且耗时 30s（像超时）
```

**探针 3 —— A 的位置打 B**（复刻 A 发给 B 的头）：

```
kubectl -n api exec -it deploy/api -- \
  curl -s -o /dev/null -w 'status=%{http_code} time=%{time_total}\n' \
  'https://mid.aibang.com/v1/settlement?sku=123' \
  -H 'Authorization: Bearer dummy' \
  -H 'X-Request-Id: 7f3c1a20-...' \
  -H 'X-Tenant-Id: t-88'
# 输出: status=502 time=30.01     -> 与探针 2 一致
```

**判定**：**B→C 这一跳坏了**（探针 1 绿、探针 2 红）。故障源 = leg-3，B 或 B→C 之间。

### 5.4 第 3 轮：在 B 里定位"为什么"

**动作**：查 B 的 nginx 日志（用关联 ID 串起来）：

```
grep 'rid=7f3c1a20' api.log mid.log core.log
# mid.log: rid=7f3c1a20 ... 502 rt=30.01 up=10.0.0.9:8443 ustatus=-
# core.log: (无该 rid 记录)            -> C 根本没收到请求
```

**判读**：

| 字段 | 含义 |
|---|---|
| `ustatus=-` | **上游没有返回任何状态** → 不是 C 返回 5xx，而是 B **根本没连上 / 没发出去** |
| `rt=30.01` | 耗时正好 30 秒 → 命中了 `proxy_read_timeout 30s` |
| core.log 无记录 | 请求**没有到达 C**（连接阶段就失败了） |

**继续下钻**（在 B 的 Pod 里直接连 C）：

```
kubectl -n mid exec -it deploy/mid -- \
  curl -sv --max-time 10 'https://core.aibang.com/v1/inventory?sku=123' 2>&1 | head -20
# 典型输出:
#   *   Trying 10.0.0.9:8443...
#   *   SSL certificate problem: unable to get local issuer certificate
#   或
#   *   OpenSSL SSL_read: error:1408F10C:SSL routines:ssl3_read_bytes:tlsv1 alert internal error
```

**根因**：B → C 走 https，但 **B 没有配置发送客户端证书**（或证书链不全），C 是 mTLS 保护的入口 → 握手失败 → B 挂到 30s 超时 → B 返回 502 → A 原样透传 502 → A 的 502 响应**没有 CORS 头** → 浏览器显示 CORS 错误。

### 5.5 定位结论（套用 §2 Step 6 模板）

```
现象: 浏览器 Console 报 "No 'Access-Control-Allow-Origin' header is present"，Network 状态 (failed)
真实状态码: curl 复现 leg-1 -> 502 Bad Gateway
故障面: leg-1 (浏览器 -> A)
故障源: leg-3 (B -> C)，B 与 C 的 mTLS 握手失败（B 未发送客户端证书 / 证书链不全）
形态: 形态二（伪 CORS）
证据:
  - 探针1 直接打 C: 200, 0.03s
  - 探针2 打 B: 502, 30.01s
  - mid.log: ustatus=- (上游无响应), rt=30.01 (命中 proxy_read_timeout)
  - core.log: 无该 rid 记录
  - B 内 curl -v: SSL certificate problem / tlsv1 alert internal error
责任: B 侧（B 的 nginx proxy_ssl_certificate / proxy_ssl_certificate_key / 证书链）
掩盖原因: A 对 502 响应未返回 Access-Control-Allow-Origin（add_header 缺 always）
```

> 注意结论里**有两条**：一条是"故障源"（B 的 mTLS），一条是"掩盖原因"（A 的错误响应没带 CORS 头）。
> **两条都要修**：只修 B → 功能恢复但下次还会被掩盖；只修 A → 浏览器能看到 502 了但功能仍然坏。

### 5.6 同一条链上的"形态一"对照（说明为什么必须先分形态）

假设另一个场景：B、C 都正常，A 也返回 200，但 A 与 B **都**加了 CORS 头：

```
curl -sk -X POST 'https://api.aibang.com/v1/orders' \
  -H 'Origin: https://shop.aibang.com' -H 'Authorization: Bearer dummy' \
  -D - -o /dev/null | grep -i access-control-allow-origin
# 输出:
# access-control-allow-origin: https://shop.aibang.com     <- A 加的
# access-control-allow-origin: https://shop.aibang.com     <- B 透传上来的
# 浏览器: "Response contains multiple Access-Control-Allow-Origin headers"
```

**形态一**的定位止步于 leg-1：查"A 与 B 谁加了头"，**不需要**去碰 leg-2/leg-3。

### 5.7 三种形态的对比总表

| | 形态一（真 CORS） | 形态二 A（上游错 + 头缺失） | 形态二 B（上游错 + 头齐全） |
|---|---|---|---|
| curl 真实状态码 | 200 | 4xx / 5xx | 4xx / 5xx |
| 响应里有 ACAO | 缺失 / 不对 / 重复 | 缺失 | **有且正确** |
| 浏览器看到 | (failed) | (failed)（或隐藏 body） | **明确的 5xx** |
| 定位范围 | leg-1 | leg-1 → leg-2 → leg-3 | leg-2 → leg-3（最快） |
| 修复点 | A 的 CORS 配置 | 真实错误 + A 的 always | 真实错误 |

> **形态二 B 是最理想的形态**：错误响应带了 CORS 头，浏览器直接显示 502，排障成本最低。
> **推论**：给错误响应加 CORS 头（`add_header ... always`）本身就是一项**可观测性改造**，能让链式排障从"猜"变成"看"。

---

## 6. 归因决策树

```
浏览器/客户端报"跨域/CORS"错误
      |
      +-- [Q1] 失败调用是浏览器发起的吗？
      |        |
      |        +-- 否 (服务端/后端发起)
      |        |     -> 这条链上没有 CORS。直接按常规故障查:
      |        |        401 鉴权 / 502 连接 / 504 超时 / 302 登录页 / TLS / SSRF
      |        |
      |        +-- 是
      |              |
      |              +-- [Q2] 画出链路, 标出"浏览器直连的端点"有几个?
      |                    每个直连端点各自需要 CORS 头; 服务端跳不需要
      |              |
      |              +-- [Q3] curl 复现浏览器直连那一跳, 拿到真实状态码
      |                    |
      |                    +-- 2xx -> [形态一] 响应头不满足浏览器校验
      |                    |        |
      |                    |        +-- 缺 ACAO -> A 没配 / Origin 不在白名单
      |                    |        +-- ACAO 值不等 -> 用了 $host / 值写错
      |                    |        +-- 多个 ACAO -> 链上多层都加了 (A 与 B)
      |                    |        +-- ACAO=* 但带凭据 -> 改成精确值 + ACAC
      |                    |        +-- 302 -> 重定向跨域
      |                    |        +-- 没有真实请求发出 -> 预检失败 (ACAM/ACAH/状态码)
      |                    |
      |                    +-- 4xx/5xx -> [形态二] 真实错误在下游跳
      |                             |
      |                             +-- 响应里有 ACAO 吗?
      |                             |    +-- 有 -> 浏览器本应显示状态码;
      |                             |    |         没显示说明是别的拦截(扩展/混合内容/证书)
      |                             |    +-- 无 -> A 的错误响应缺 CORS 头 (掩盖了真相)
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

## 7. 探针脚本用法

配套脚本：[cors-chain-probe.sh](cors-chain-probe.sh)

### 7.1 基本用法

```
# 用法: cors-chain-probe.sh <origin> <method> <req-headers> <url1> [url2 ...]
# 示例: 逐跳探测 A / B / C
./cors-chain-probe.sh 'https://shop.aibang.com' POST 'authorization,content-type' \
  'https://api.aibang.com/v1/orders' \
  'https://mid.aibang.com/v1/settlement' \
  'https://core.aibang.com/v1/inventory'
```

### 7.2 输出解读

脚本对每一跳输出：预检状态码、真实请求状态码、ACAO（值与出现次数）、ACAM、ACAH、ACAC、Vary、耗时，并给出 PASS/FAIL 标记。

| 看到什么 | 含义 |
|---|---|
| 某一跳起状态码变成 5xx | **该跳就是故障源**（往上找它下面一跳的区别） |
| ACAO 出现次数 = 2 | 该响应里有重复 ACAO → 该跳的上游也加了 CORS 头 |
| ACAO 为空但状态码 2xx | 该跳没有 CORS 逻辑（若它是被浏览器直连的端点，则需配置） |
| Vary 缺失 | 该跳存在缓存串味风险 |
| 耗时接近 30s | 命中读超时 |

### 7.3 手工逐跳探测（脚本不可用时）

```
for U in 'https://api.aibang.com/v1/orders' \
         'https://mid.aibang.com/v1/settlement' \
         'https://core.aibang.com/v1/inventory'
do
  echo "=== $U"
  curl -sk -o /dev/null -w 'status=%{http_code} time=%{time_total}\n' \
    -X POST "$U" \
    -H 'Origin: https://shop.aibang.com' \
    -H 'Authorization: Bearer dummy' \
    -H 'Content-Type: application/json' \
    -D - | grep -iE '^(HTTP/|access-control|vary)'
done
```

> **注意**：每一跳都要带 **与生产一致的认证头**。少带 Authorization，很多链路会直接 401，看起来像"这一跳坏了"。

---

## 8. 定位完成后，转修复

定位和修复要分开做，顺序如下：

| 阶段 | 动作 | 参考 |
|---|---|---|
| 1 | **定位**（本文档） | 确定故障面、故障源、形态 |
| 2 | 修**故障源** | 真实错误（鉴权 / 超时 / TLS / 上游 5xx / 头大小）→ 见主文档第 9 章与 Nginx 通用排障 |
| 3 | 修**掩盖原因**（可观测性改造） | 让错误响应也带 CORS 头（`add_header ... always`），下次一眼看出真实状态码 → 见主文档 §7.1 模板 A、§8.2 |
| 4 | 修**形态一**（若存在） | A 的 CORS 白名单 / 预检短路 / 单点权威 → 见主文档第 7 章 |
| 5 | 加**防复发**能力 | 关联 ID 贯穿、日志记录 Origin 与 upstream_status、预检本地短路、`Vary: Origin` |

**主文档对应章节**：

| 主题 | 主文档章节 |
|---|---|
| CORS 头配置模板（map 白名单 + 预检短路 + always + Vary） | [nginx-cors-deep-dive.md](nginx-cors-deep-dive.md) 第 7 章 |
| 错误对照表与 curl 复现 | 同上第 8 章 |
| 服务间调用（leg-2 / leg-3）的授信：mTLS / client_credentials / API Key | 同上第 9 章 |
| 第三方 UI 接入 | 同上第 13 章 |
| hop-by-hop 头、proxy_hide_header、upstream 细节 | [nginx-header.md](nginx-header.md)、[nginx-proxy_hide_header.md](nginx-proxy_hide_header.md) |

---

## 9. 定位侧检查清单

### 9.1 定位前（准备）

- [ ] 画出链路图，标出**每一跳的客户端**与**哪些端点被浏览器直连**
- [ ] 拿到失败请求的**真实状态码**（curl 复现，不要只看 Console）
- [ ] 拿到失败请求的**真实 Origin**（从我们日志读，不要猜）
- [ ] 拿到**关联 ID**（浏览器侧或服务端侧）
- [ ] 确认链路上每一跳的**认证方式**（Authorization / Cookie / mTLS / API Key）

### 9.2 定位中

- [ ] 形态判定：形态一（头不对）还是形态二（真实错误被掩盖）
- [ ] Hop Ladder 完成，找到**第一个不正常**的跳
- [ ] 每一跳日志里 grep 关联 ID，画出**每一跳的状态与耗时**
- [ ] 检查 `$upstream_status`：是上游给的 5xx，还是本跳自己生成的（`ustatus=-`）
- [ ] 检查头透传：Authorization / Cookie / X-Request-Id 是否在每一跳都在
- [ ] 检查是否存在**多层 ACAO**（链上多个端点都配了 CORS）

### 9.3 定位后（结论与防复发）

- [ ] 写清**故障面 / 故障源 / 形态 / 证据 / 责任方**
- [ ] 真实错误已修（不只改 CORS）
- [ ] 错误响应已带 CORS 头（避免下次再被掩盖）
- [ ] 关联 ID 已贯穿全链，日志含 Origin 与 upstream_status
- [ ] 预检已在最外层短路（不再打到应用）
- [ ] 每一跳都带 `Vary: Origin`（若该跳可能被缓存）
