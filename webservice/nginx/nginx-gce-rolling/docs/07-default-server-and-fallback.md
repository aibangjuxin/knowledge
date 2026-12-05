# 07 — 默认 server 与兜底行为：请求到底落到了哪里

> **本章从 [docs/03-layout.md](03-layout.md) 单独摘出**，因为它讲的不是「目录怎么摆」，
> 而是 **「一个没被任何 server 块匹配上的请求，最终会打到谁身上」**。
>
> 这是多租户 nginx 里 **最容易出事、也最容易被忽略** 的一处。

---

## 0. 为什么值得单独讲

真实场景里踩过的坑：

> 「我们没有做兜底配置，结果用户请求直接 pass 到了默认的后端。」

翻译成 nginx 语义就是：

> **nginx 找不到匹配的 server 块时，会把请求交给该 listen socket 的「默认 server」。
> 如果那个默认 server 里恰好有一条 `proxy_pass`，那么任何未知域名都会被转发到那条 upstream。**

在这个项目里（一个 nginx 承载 N 个 team 的域名），后果是 **跨租户请求泄漏**：
请求 team1 域名的人，可能拿到 team2 后端的响应。

---

## 1. 前提澄清：TLS 在哪里终止

你提到「没有在 GCE 的 Nginx 上做 TLS termination」。这取决于拓扑，
**两套语义都要考虑**：

### 场景 A｜TLS 在 GCE nginx 终止（目标形态）

```nginx
listen 443 ssl;
ssl_certificate     /etc/pki/tls/certs/team1.cer;
```

- nginx 自己选证书、自己解密、自己路由。
- **SNI 与 Host 都在 nginx 这一层可见** → 下面的矩阵完整适用。

### 场景 B｜TLS 在上游 LB 终止，GCE nginx 是 HTTP / L4

- LB 用 SNI（或 Host）分流，GCE nginx 只看到已解密的 HTTP；
- 或者 GCE nginx 是 L4 `stream` 透传（没有 `ssl_preread` 就 **连 SNI 都看不到**）。

- 此时「证书在不在 GCE 上」与 nginx **完全无关**（证书在 LB 上）；
- 但 **「Host 匹配不上 → 落到 default server → proxy_pass」** 这个风险 **一模一样存在**。

> 本文以 **场景 A** 为主线写矩阵；场景 B 的结论是它的 **退化版**（去掉 SNI 那一维）。

---

## 2. nginx 的两段式路由：SNI 与 Host 各管一半

这是理解全部行为的基础。

```
TLS 握手阶段        →  用 SNI 选 server 块 →  决定「出示哪张证书」
请求处理阶段        →  用 Host 选虚拟主机   →  决定「转给哪个 upstream」
```

**两个阶段是独立的两件事**，可以各选各的：

| SNI | Host | 出示的证书 | 转发到的 upstream |
| --- | --- | --- | --- |
| team1 | team1 | team1 的 | team1 的 ✅ |
| team1 | **未知** | team1 的 | **default server 的** ⚠️ |
| **未知** | team1 | **default 的证书** | team1 的 ⚠️⚠️ |
| 未知 | 未知 | default 的 | default 的 |

> **SNI 决定「客户端信谁」（信任路径）；Host 决定「请求去谁」（数据路径）。**
> 两者不一致时，nginx **不会报错**，而是各走各的。

---

## 3. 「默认 server」到底是怎么选出来的

这是本节最需要精确的部分，因为「默认」不是你想的那个意思。

### 3.1 规则

nginx 为 **每个 listen 地址:端口** 维护一个 default server：

| 情况 | 结果 |
| --- | --- |
| 某个块写了 `listen 443 ssl default_server;` | 它就是该 socket 的 default server |
| 没有任何块写 `default_server` | **该 socket 上第一个 server 块**（按配置解析顺序）成为 default |
| 没有任何块写 `default_server` 且只有一个块监听该端口 | 它既是 default 也是唯一，行为正常 |

**nginx 不会为「没有 default_server」发出任何警告。** 这是它最坑的地方。

### 3.2 「第一个」的顺序由什么决定

配置解析顺序 = `include` 的展开顺序：

1. `include /etc/nginx/conf.d/*.conf;` → 目录内文件 **按文件名排序**（glob 展开顺序）
2. `include /etc/nginx/conf.d/teams/*.conf;` → 同上

> ⚠️ **所以「新增一个 team 配置文件」有可能改变默认 server**，
> 进而改变所有未知域名的行为 —— 而这跟新增 team 的意图毫无关系。
> **不要依赖文件名顺序，必须显式写 `default_server`。**

### 3.3 还有两个容易漏的分支

- **按地址分别建 socket**：
  `listen 443 ssl default_server;`（绑 0.0.0.0）与
  `listen 10.0.0.1:443 ssl;`（绑具体 IP）是 **两个不同的 socket**，
  各自有自己的 default server。给其中一个标了 `default_server` **管不到另一个**。
- **80 与 443 是两个 socket**，要 **各配各的** default server。

---

## 4. 核心矩阵：配置 × 证书 × 请求

### 4.1 状态侧（部署态）

| | **证书在** 实例磁盘上 | **证书不在** |
| --- | --- | --- |
| **有** team 的 server 块（配置在） | ✅ 正常：`-t` 通过、SNI 命中拿 team 证书、Host 命中走 team upstream | ❌ **`nginx -t` 失败**，整个配置加载不了 |
| **没有** team 的 server 块（配置不在） | ⚠️ **证书是惰性的**：文件躺在磁盘上但没人引用，nginx **永远不会读它** | ⚠️ 请求落到 default server |

> **这张表最重要的一行是下面这条**：
>
> **左下角与右下角的行为完全一样。**
>
> 「证书在不在」**只决定 nginx 能不能起来**，
> **完全不决定请求去哪**。
> 请求去哪只由两件事决定：
> ① 有没有匹配的 server 块；② default server 干什么。

这正是你的直觉的精确版本：

> 「配置文件里加载了对应的证书，但证书不存在 → 语法校验过不去。」
> 「没有配置文件但证书在 → 请求可能到 proxy_pass 的 upstream。」
>
> ✅ 完全正确。而且第二句还要再加一句：
> **「证书不在」时的请求行为，和「证书在」时也完全一样** ——
> 因为它俩都走 default server。**证书文件的存在与否对请求路由零影响。**

### 4.2 请求侧（运行态，以场景 A 为例）

| 情况 | SNI 阶段 | Host 阶段 | 客户端看到 | 业务看到 |
| --- | --- | --- | --- | --- |
| 完全匹配 | team 块 | team 块 | team 证书 ✅ | team upstream ✅ |
| Host 未匹配 | team 块 | **default** | team 证书 | **default 的处理** ⚠️ |
| SNI 未匹配 | **default** | team 块 | **default 证书** | team upstream ⚠️⚠️ |
| 都未匹配 | default | default | default 证书 | default 的处理 |

### 4.3 default server 的四种写法 → 四种后果

| default server 的行为 | 未知 Host 的结果 | 评价 |
| --- | --- | --- |
| `return 444;` | 直接关闭连接，客户端看到 "empty reply" | ✅ **最安全**：零信息泄漏、零开销 |
| `return 421;` / `404;` / `403;` | 明确的 HTTP 状态码 | ✅ 安全，且对客户端更友好（421 专门表示「这个 server 不服务你」） |
| `proxy_pass https://upstream;` | **请求被转发到那条 upstream** | ❌ **跨租户泄漏**：未授权 Host 拿到了业务响应 |
| `return 200 "<html>";` | 一个静态页 | ⚠️ 不泄漏，但**掩盖了「配置缺失」这个事实**，排障时会误导 |

> **结论：default server 里绝对不能出现 `proxy_pass`。**
> 这是本项目里唯一一条 **必须硬性禁止** 的配置规则。

---

## 5. 两条链路的失败传播：reload 失败 ≠ 启动失败

「配置引用了不存在的证书」这个失败，**后果取决于你怎么触发 nginx**：

| 触发方式 | 结果 | 影响 |
| --- | --- | --- |
| `nginx -s reload`（配置有错） | reload **被拒绝**，master 保留旧配置继续服务 | ✅ 服务不中断 |
| `systemctl restart nginx`（配置有错） | **nginx 起不来** | ❌ 整台实例不可用 |
| 实例冷启动（配置有错） | 同上 | ❌ 整台实例不可用 |

> **reload 是安全的，restart / 冷启动是灾难性的。**
> 这是「动态化」这个项目最需要盯住的一条边界。

### 5.1 在动态化之后，这条风险怎么变

- ✅ **正常路径**：release 提交前就跑 `nginx -t`，证书缺失会在提交前被拦下，
  **线上永远不会出现「配置引用了不存在的证书」**；
- ⚠️ **绕过路径**（仍然存在）：
  1. 有人手工往 `/etc/nginx/conf.d/teams/` 里塞文件，绕过 agent；
  2. `current` 指向的 release 被人手工改坏；
  3. 磁盘写满导致 release 不完整，而实例随后重启。

→ **对策**（已列入 [docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md) 的冷启动回落）：
bootstrap 时先校验 `current` 指向的 release 是否完整（`RELEASE.json` 在 + 证书文件都在），
不合格就回落到 **镜像内烘焙的 baseline release**，绝不带着坏配置启动 nginx。

---

## 6. 第二层风险：SNI 与 Host 不一致

即使 default server 配得很安全，下面这条路径依然值得单独看：

| SNI | Host | 出示证书 | 转发到 | 危害 |
| --- | --- | --- | --- | --- |
| team1 | team2 | **team1 的证书** | team2 的 upstream | 客户端会因证书不匹配而报错；非浏览器客户端可能不报 |

- **危害等级：低**（数据路径仍然按 Host 走，upstream 侧还能再做一层鉴权）；
- 但它说明 **SNI 与 Host 的一致性校验不能省**：
  - 两个 team 的 `server_name` 不允许重叠（`*.team1.fqdn.com` 与 `*.fqdn.com` 就重叠）；
  - 一个 team 的证书 SAN 必须覆盖它的 `server_name`（见 doc 06 §2.5）。

---

## 7. 一个必须知道的陷阱：`nginx -t` 返回 0 ≠ 配置正确

nginx 在解析配置时发现 **server_name 冲突**，会打印：

```
nginx: [warn] conflicting server name "*.team1.fqdn.com" on 0.0.0.0:443, ignored
```

**但退出码仍然是 0。**

- 后果：两个 team 的 `server_name` 写重了 → **后一个被静默忽略** →
  请求会被转给前一个 team 的 upstream（**又是跨租户**）；
- 而「自动化的发布流水线只看退出码」就会 **把这个当成功放过去**。

→ **发布闸门必须同时做两件事**：
1. 检查退出码；
2. **扫描输出里的 `conflicting server name` / `duplicate` / `warn`** → 命中就拒绝。

这条同样适用于 `nginx -s reload` 的输出：**reload 成功但带 warning，等于发布了一个有问题的配置。**

---

## 8. 落地清单（可直接当 checklist 用）

### 8.1 default server

| # | 规则 | 理由 |
| --- | --- | --- |
| 1 | 必须存在，且 **显式** 写 `default_server` | 不能依赖文件顺序（§3.2） |
| 2 | 每个 listen socket 各有一个（80 和 443 分开，绑不同 IP 的分开） | §3.3 |
| 3 | **绝不出现 `proxy_pass`** | §4.3，跨租户泄漏的根因 |
| 4 | 绝不出现 `proxy_pass` 之外的业务逻辑（`try_files`、`rewrite` 到后端等） | 同上 |
| 5 | 证书 **独立于任何 team**，用长期有效的内部/自签证书 | 未知 SNI 不应暴露某个 team 的生产证书 |
| 6 | 行为选 `return 444;`（静默丢弃）或 `return 421;`（明确拒绝） | §4.3 |
| 7 | nginx ≥ 1.19.4 可加 `ssl_reject_handshake on;` | 在 **握手阶段** 就拒绝未知 SNI，而不是给一张错证书 |

> ⚠️ 注意 7 与 **健康检查** 冲突：`ssl_reject_handshake on` 会让所有到 default server 的
> TLS 握手失败，所以 **健康检查必须放到独立端口**（例如 `listen 9443` 的纯 HTTP）。

### 8.2 兜底配置的归属

| # | 规则 | 理由 |
| --- | --- | --- |
| 8 | **default server 放在镜像里（静态），不要放进 release** | release 坏了 / 为空时，兜底必须还在 |
| 9 | 每个 team 的 **80→443 跳转** 放在该 team 的动态配置里 | 这样跳转与 server 块一起原子切换；且 `$host` 受该 team 的 `server_name` 约束，**不会成为 open redirect** |
| 10 | 静态 base 的 80 端口只做 `return 444;`，不做 301 | 避免 `return 301 https://$host$request_uri` 这种 **开放重定向**（`$host` 由客户端控制） |

### 8.3 发布闸门（agent 侧）

| # | 规则 | 对应本项目 |
| --- | --- | --- |
| 11 | 候选配置里必须存在一个 default server，且带 `default_server` | 依赖闸门同级的新检查 |
| 12 | default server 的块里 **不得出现 `proxy_pass`** | 同上 |
| 13 | `nginx -t` 的 **warning 必须扫描**（`conflicting server name` 等） | §7 |
| 14 | 证书语义校验（配对 / 过期 / SAN） | doc 06 §2.5 已定义 |
| 15 | 证书 ↔ 配置 **双向台账**：发布前对账，识别「证书在但没人引用」 | §9 |

### 8.4 监控

| # | 指标 | 说明 |
| --- | --- | --- |
| 16 | default server 的请求计数（按 `$host` / `$ssl_server_name` 分组） | 突增 = 有人在扫域名，或某个 team 的配置没生效 |
| 17 | `conflicting server name` 告警 | §7 |
| 18 | 证书与配置的台账差异告警 | §9 |

---

## 9. 双向台账：把「证书在但没人用」暴露出来

回到你的观察：「没有配置文件，但证书已经在实例上了」。

这种情况 **完全无害**（惰性文件），但它是一个 **有用的信号**：

| 台账差异 | 含义 | 该做什么 |
| --- | --- | --- |
| 配置引用了证书，但 bucket 里没有 | **会炸**（`-t` 失败） | 最高优先级：补发布 |
| bucket 里有证书，但没有任何配置引用 | **无害**，但说明 | 有人上传了证书却忘了发配置；或者配置被删了但证书没清 |
| 证书在、配置在，但 `server_name` 与 SAN 不匹配 | **握手失败** | doc 06 §2.5 |
| 实例上有证书，但 bucket 里没有 | **本地脏数据** | 重启后就没了；说明有人绕过平台手工放过证书 |

→ **建议**：平台侧维护一张「证书台账 × 配置台账」的对照表，
在发布前对账，把上表第一行当 **阻断项**，第二行当 **提醒项**。

---

## 10. `00-base.conf` 的推荐写法

> 这一节从 [docs/03-layout.md](03-layout.md) §2.5 摘出并扩写。
> 仓库里的示例文件：[nginx/conf.d/00-base.conf](../nginx/conf.d/00-base.conf)

### 10.1 骨架

```nginx
# ============================================================
# 静态兜底（镜像内，不随 release 切换）
#
# 职责：
#   1. 接管所有「没有匹配到 server 块」的请求 —— 未知 SNI / 未知 Host
#   2. 提供独立端口的健康检查（不占用 443，避免和 ssl_reject_handshake 冲突）
#
# ⚠️ 铁律：这里永远不能出现 proxy_pass。
#    出现了 = 任何未知域名都会被转发到那条 upstream = 跨租户泄漏。
# ============================================================

# 健康检查：独立端口，纯 HTTP，不参与 TLS，不受 default_server 影响
server {
    listen 9443;
    server_name _;

    access_log off;
    default_type text/plain;
    return 200 "ok\n";
}

# 兜底 TLS server：未知 SNI 在握手阶段就被拒绝
server {
    listen 443 ssl default_server;
    server_name _;

    # 未知 SNI 直接拒绝握手（nginx >= 1.19.4，低版本请注释掉这一行）
    # ssl_reject_handshake on;

    # 老版本 nginx 兜底：握手成功后对未知 Host 静默丢弃
    # （nginx >= 1.19.4 时下面两行其实用不到了，但保留无害）
    ssl_certificate     /etc/nginx/tls/default/default.cer;
    ssl_certificate_key /etc/nginx/tls/default/default.key;

    access_log /var/log/nginx/access_default.log main;

    location / {
        return 444;
    }
}

# 兜底 80：只丢弃，不做 301，避免开放重定向
# 每个 team 的 80 -> 443 跳转放在该 team 的动态配置里
server {
    listen 80 default_server;
    server_name _;

    access_log off;

    location / {
        return 444;
    }
}
```

### 10.2 关于 `ssl_reject_handshake on`

| | 说明 |
| --- | --- |
| 版本 | nginx **≥ 1.19.4** |
| 效果 | 未知 SNI 在 **TLS 握手阶段** 就被拒绝（`unrecognized_name` alert），客户端 **拿不到任何证书** |
| 相比「给一张兜底证书再 return 444」 | 更严格：连证书都不暴露，TLS 层就断掉 |
| 代价 | 健康检查不能走这个 server（所以 §10.1 用了独立端口 9443） |
| 老版本 | 去掉这一行，靠 `return 444;` 兜底即可；**证书仍要保留**（`listen ... ssl` 需要） |

> ⚠️ 兜底证书 **不能是任何 team 的生产证书** ——
> 否则未知 SNI 的客户端会拿到 team1 的证书，等于把 team1 的身份暴露给全网。

### 10.3 每个 team 的配置里补上 80→443

```nginx
server {
    listen 80;
    server_name team1.fqdn.com *.team1.fqdn.com;

    # $host 受本 server_name 约束（只能命中 team1 的域名），不会成为开放重定向
    return 301 https://$host$request_uri;
}
```

---

## 11. 与本项目其余部分的关系

| 主题 | 文档 |
| --- | --- |
| 配置 ↔ 证书的解耦与耦合点 | [docs/02-decoupling-design.md](02-decoupling-design.md) |
| 解密与热加载的完整推导 | [docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md) |
| 目录树与 runtime symlink | [docs/03-layout.md](03-layout.md) |
| 发布闸门与告警 | [docs/04-operations.md](04-operations.md) |
| IAM 与 KMS | [docs/05-alternatives.md](05-alternatives.md) |

---

## 12. 小结

> 1. **请求去哪，只由「有没有匹配的 server 块」和「default server 干什么」决定。**
>    **证书在不在磁盘上，对请求路由零影响** —— 它只决定 nginx 能不能加载配置。
> 2. **default server 里绝对不能有 `proxy_pass`。** 这是跨租户泄漏的根因。
> 3. **必须显式写 `default_server`**，不要依赖文件顺序。
> 4. **`nginx -t` 返回 0 不代表配置正确** —— 必须扫 warning。
> 5. **reload 失败不痛，restart / 冷启动失败才痛** —— 动态化之后要守住冷启动这条线。
