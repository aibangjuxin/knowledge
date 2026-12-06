# Nginx CORS 白名单详解

> **📌 本文已合并进统一手册**: [cors-unified-guide.md](cors-unified-guide.md)（CORS 场景 → 定位 → Nginx 白名单配置 的单一入口）。本文保留作为该专题的细节参考。


## 1. 问题分析：你的理解对一半

你的理解方向是对的：**把允许的域名写进本服务的 Nginx 配置**。但有两处需要修正：


① 服务端到服务端的调用，不需要任何配置，没有 CORS 问题

# 确认：你的两点表述基本准确

## 1. 问题分析

| 你的表述 | 评价 |
|---|---|
| ① 服务端到服务端的调用，不需要任何配置，没有 CORS 问题 | **完全正确**。CORS 是浏览器的安全策略，curl、后端 HTTP Client 等不会校验。 |
| ② CORS 只出现在浏览器调用跨域域名时，解决方法是在**被浏览器直接访问的域名**的 Nginx 上配置 | **基本正确**，有三处需要精确化（见下）。 |

## 2. 精确化的三点

### 2.1 "跨域"的判定是 scheme + host + port 三者组合

只要页面 Origin 与目标地址的三者中**任一项不同**，就是跨域：

| 页面 Origin | 目标 | 是否跨域 |
|---|---|---|
| `https://www.aibang.com` | `https://api.aibang.com` | 是（host 不同，即使同一主域） |
| `https://www.aibang.com` | `https://www.clienta.com` | 是 |
| `https://www.aibang.com` | `https://www.aibang.com/api/b` | **否**（同源） |

### 2.2 "在哪个 Nginx 配置"：指整条链路里负责 CORS 的那一层

你说的"upstream Nginx"在你的场景里就是**浏览器直接访问的那个域名所对应链路的 Nginx**（LB 之后的第一个可控 HTTP 层）。需要注意：

- 本质是"**响应浏览器的那条链路上，选一层统一输出 CORS 头**"，Nginx 是推荐位置，但 Kong `cors` 插件也可以。
- **只能选一层**，否则会出现重复的 `Access-Control-Allow-Origin`。
- 如果选了 Nginx，就要确保 Kong、Runtime 不再重复添加（或用 `proxy_hide_header` 隐藏）。

### 2.3 配置的内容是"放行谁"，白名单里填的是页面 Origin

在 B 的 Nginx 上，白名单填的是 **A 的 Origin**（`https://www.aibang.com`），而不是 B 自己的域名。

## 3. 总结模型

```mermaid
graph TD
    Q{调用方是浏览器吗}
    Q -->|否 服务端到服务端| N1[无 CORS 问题<br/>无需任何配置]
    Q -->|是| Q2{页面 Origin 与目标<br/>scheme host port 是否完全相同}
    Q2 -->|相同 同源| N2[无 CORS 问题]
    Q2 -->|不同 跨域| Cfg[在目标域名所属链路的<br/>某一层统一配置 CORS<br/>推荐 Nginx<br/>白名单填页面 Origin]
```

**一句话版本**：

> CORS 只发生在**浏览器发起的跨域请求**上；解决方法是在**被浏览器直接访问的那个域名所对应的链路上**（推荐其 Nginx 层），配置放行**页面 Origin** 的响应头，且整条链路只配一层。

## 4. 对应你的场景

| 调用关系 | 是否有 CORS | 配置位置 |
|---|---|---|
| Browser（A 页面）→ B | 有 | B 链路的 Nginx，白名单填 A |
| Browser（A 页面）→ C | 有 | C 链路的 Nginx，白名单填 A |
| B 服务端 → C | 无 | 不需要配置 |


---
| 你的理解 | 修正 |
|---|---|
| "下游访问我，就给下游加白名单" | 白名单里填的是**浏览器页面的 Origin**（`scheme + host + port`），不是"调用我的服务"。服务端到服务端的调用不需要加。 |
| "加了白名单就是放行" | 白名单**不是访问控制**。Nginx 不会拦截请求，只是决定"要不要在响应里带 `Access-Control-Allow-Origin` 头"，真正拦截的是**浏览器**。 |

### 白名单到底做了什么

```mermaid
graph TD
    R[浏览器请求到达 Nginx<br/>带 Origin: https://www.aibang.com] --> M{Origin 是否在白名单 map 中}
    M -->|在| Y[响应带<br/>Access-Control-Allow-Origin: https://www.aibang.com]
    M -->|不在| N[响应不带 ACAO 头]
    Y --> B1[浏览器校验通过<br/>JS 可读取响应]
    N --> B2[浏览器报 CORS 错误<br/>JS 读不到响应]
```

**关键认知**：对于简单请求（如不带自定义头的 GET），请求其实**已经到达并被后端处理了**，只是浏览器因为响应里缺少 ACAO 头，不让前端 JS 读取结果。所以不要把它当作安全防线，后端鉴权（Token、Kong 认证）仍然必须做。

---

## 2. 为什么需要"白名单"这个概念

`Access-Control-Allow-Origin` 头**只能写一个值**：要么是 `*`，要么是**单个** Origin，不能写成逗号分隔的列表。

```text
# 合法
Access-Control-Allow-Origin: https://www.aibang.com
Access-Control-Allow-Origin: *

# 非法，浏览器不认
Access-Control-Allow-Origin: https://a.com, https://b.com
```

因此多个前端要访问同一个后端时，Nginx 必须**根据请求的 Origin 动态回显**匹配的那一个，这个"匹配并回显"的逻辑就是白名单。

---

## 3. Nginx 白名单的实现：`map`

```nginx
# http 块中
map $http_origin $cors_origin {
    default                       "";                # 不在名单：变量为空
    "https://www.aibang.com"      $http_origin;      # 在名单：回显请求的 Origin
    "https://test.aibang.com"     $http_origin;
}
```

**逐行解释**：

| 配置 | 含义 |
|---|---|
| `$http_origin` | 请求头里的 `Origin` 值（Nginx 内置变量） |
| `$cors_origin` | 自定义变量，存放"最终要返回的 ACAO 值" |
| `default ""` | 没匹配上，变量为空 |
| `"https://..." $http_origin` | 匹配上，原样回显 |

使用时：

```nginx
add_header Access-Control-Allow-Origin $cors_origin always;
add_header Vary "Origin" always;
```

**为什么不匹配时能"不放行"**：`add_header` 的值为空字符串时，Nginx **不会输出该响应头**，浏览器看不到 ACAO，就会拦截。

---

## 4. 匹配规则与写法

### 4.1 精确匹配（推荐）

```nginx
map $http_origin $cors_origin {
    default                       "";
    "https://www.aibang.com"      $http_origin;
}
```

### 4.2 正则匹配（多个子域名）

```nginx
map $http_origin $cors_origin {
    default                                         "";
    "~^https://[a-z0-9-]+\.aibang\.com$"            $http_origin;
}
```

- `~` 表示正则（区分大小写），`~*` 表示不区分大小写。
- **务必加 `^` 和 `$`**，且 `.` 要转义为 `\.`，否则 `https://www.aibang.com.evil.com` 也会匹配成功。

### 4.3 Origin 必须完全一致

下面这些在浏览器看来**都是不同的 Origin**：

| Origin | 与 `https://www.aibang.com` 是否相同 |
|---|---|
| `http://www.aibang.com` | 否（scheme 不同） |
| `https://aibang.com` | 否（host 不同） |
| `https://www.aibang.com:8443` | 否（port 不同） |
| `https://www.aibang.com/` | 注意：Origin 头**不带路径和结尾斜杠**，白名单里也不要写 `/` |

---

## 5. 常见错误写法

| 写法 | 问题 |
|---|---|
| `add_header Access-Control-Allow-Origin *;` | 允许任意站点；且**不能**与 `Allow-Credentials: true` 同时使用 |
| `add_header Access-Control-Allow-Origin $http_origin;`（不过 map） | 等于"任意 Origin 都回显"，和 `*` 一样不安全，带凭证时风险更大 |
| 正则不加 `^$` 或不转义 `.` | 可被 `aibang.com.evil.com` 之类域名绕过 |
| 漏了 `Vary: Origin` | Squid、CDN 可能把 Origin X 的响应缓存后发给 Origin Y |
| 漏了 `always` | 4xx、5xx 响应没有 CORS 头，真实错误被浏览器误报为 CORS |

---

## 6. 回到你的场景

```mermaid
graph LR
    Br[Browser<br/>页面 Origin: https://www.aibang.com] --> NB[B 的 Nginx<br/>白名单: https://www.aibang.com]
    Br --> NC[C 的 Nginx<br/>白名单: https://www.aibang.com]
```

- B 和 C 的白名单里写的都是 **A 的 Origin**。
- **谁被浏览器直接调用，谁的 Nginx 就要有白名单**。
- B → C 的服务端调用不经过浏览器，C 的白名单**不需要**加 B 的域名。

## 7. 注意事项

- 修改后先 `nginx -t` 校验，再 `nginx -s reload`。
- 新增前端域名（如测试环境）时，**所有被它直接调用的后端 Nginx 都要同步更新白名单**。
- 白名单只解决浏览器侧的跨域放行，**不替代**后端的认证与授权。
- 验证白名单是否生效，分别用在名单内和不在名单内的 Origin 测试：

```bash
# 在名单内：应返回 Access-Control-Allow-Origin
curl -s -D - -o /dev/null -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://www.aibang.com" \
  -H "Access-Control-Request-Method: POST" | grep -i "^access-control"

# 不在名单内：不应返回 Access-Control-Allow-Origin
curl -s -D - -o /dev/null -X OPTIONS "https://api.aibang.com/v1/xxx" \
  -H "Origin: https://evil.example.com" \
  -H "Access-Control-Request-Method: POST" | grep -i "^access-control"
```