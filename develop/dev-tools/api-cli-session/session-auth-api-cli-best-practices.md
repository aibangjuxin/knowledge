# 会话型 API 的命令行客户端最佳实践

> **适用场景**：手里有一个 Swagger / OpenAPI 文档，但后端**只支持「浏览器页面登录」**——
> 没有长期 API Token、没有 OAuth2 client_credentials、登录后靠 Session Cookie 维持会话。
> 你想在终端/脚本里自动登录，然后调用这些 API 做 POST / GET。

> **TL;DR**：
> 1. **先查契约**：`openapi.json` 里的 `components.securitySchemes` 若有 `apiKey` / `oauth2` / `bearer`，
>    直接用机器鉴权，**不要模拟浏览器**（这是根治，不是绕过）。
> 2. **只能用会话时**：核心只有两件事——**用 Cookie Jar 维持会话**（`curl -c/-b`）
>    + **正确处理 CSRF**（双提交 token）。这两件事搞定，其余都是脚本工程。
> 3. **一次会话内完成登录+取会话+发请求是可行的**：`curl -c jar -b jar` 先登录一次，
>    后续所有请求都带同一份 jar；推荐封装成脚本而不是堆一长串命令。

---

## 1. 先搞清楚：这个 API 用的到底是哪种鉴权

「必须 login 才能用」的 API 通常落在下面几种形态之一，**能不能脚本化、该怎么脚本化完全不同**：

| 形态 | 凭证载体 | 脚本化难度 | 备注 |
|---|---|---|---|
| Session Cookie + CSRF | `Set-Cookie: sessionid=...` + `csrf_token` | 中 | 本文主线；表单登录的典型组合 |
| Bearer Token（登录后换发） | `Authorization: Bearer <jwt>` | 低 | 登录一次、拿到 token 后按 token 走，最省事 |
| OAuth2 client_credentials | `Authorization: Bearer <access_token>` | 低 | 服务端机器账号，**最推荐服务端提供** |
| API Key | `X-API-Key` / `api_key` query | 最低 | 服务端给静态 key 时应有此项 |
| Basic Auth | `Authorization: Basic base64(user:pass)` | 最低 | 仅在 HTTPS 下用 |
| mTLS / 签名 | 客户端证书 + 签名 | 中 | 金融/政企常见 |
| JS 挑战 / Cloudflare / SSO 跳转 | 浏览器执行 JS 后才发 cookie | 高 | 需要无头浏览器（见 §3 L5） |

> **判断动作**：
> ```bash
> curl -sS https://api.example.com/openapi.json | jq '.components.securitySchemes'
> ```
> 输出为空 = 契约里没有任何机器鉴权定义，只能走会话（或者推动服务端补一个，见 §2）。

---

## 2. 根治方案：推动服务端暴露机器鉴权

模拟浏览器会话永远是**兜底**，因为它会随前端改版而失效。推动服务端补一项，成本远低于长期维护脚本：

- **机器账号 + API Key**（最小改动）：加一个 `X-API-Key` 认证方式，脚本直接带 key，无 Cookie 无 CSRF。
- **OAuth2 client_credentials**：给 CI/脚本发 service account，走 `curl -u client:secret -d grant_type=client_credentials`。
- **登录接口返回 Token**：让 `/login` 在 `Accept: application/json` 时返回 `{ "token": "..." }`，
  脚本即可 `Authorization: Bearer`。
- **给脚本账号只读权限 + IP 白名单**：会话模型里也建议准备一个专用账号，避免用个人账号跑批。

```bash
# client_credentials 型（服务端支持后）
> TOKEN=$(curl -sS -u "$ID:$SECRET" -d "grant_type=client_credentials" \
         https://api.example.com/oauth/token | jq -r .access_token)
> curl -sS -H "Authorization: Bearer $TOKEN" https://api.example.com/api/v1/orders
```

---

## 3. 阶梯式方案：从最轻到最重

### L0 — 契约里已有机器鉴权

直接用 §1 的方式，**到此为止**，不需要本文后面的任何东西。

### L1 — 用 DevTools 反查真实登录请求（必做的一步）

浏览器登录一次 → F12 → Network → 勾选 `Preserve log` → 刷新登录页 → 找到 `POST /login`：

- 右键该请求 → **Copy → Copy as cURL**，得到一份「事实上的」登录请求；
- 重点看四件事：**请求体字段名**（`username`? `email`? `account`?）、
  **CSRF 字段/头**、**成功后的 `Set-Cookie`**、**必需请求头**（`Referer` / `Origin` / `X-Requested-With` / `User-Agent`）。
- 有些前端登录是 **JSON body**（`{"user":...,"pwd":...}`），不是表单编码——这决定你用 `-d` 还是 `--data-urlencode`。

> 这一步的价值：把「猜」变成「抄」。后面所有脚本的参数都来自这里。

### L2 — curl Cookie Jar：最小可用的会话模型

**核心就两个参数**：

| 参数 | 含义 |
|---|---|
| `-c <file>` | 把本次响应收到的 cookie **写入** jar 文件（Netscape 格式） |
| `-b <file>` | 把 jar 文件里的 cookie **带进**请求；同时存在 `-b` 时 curl 会**合并**两者 |

```bash
JAR=/tmp/api-jar.txt; chmod 600 "$JAR"   # jar 里有 sessionid, 等同于凭据

# 1) 先取登录页（拿到 csrf cookie / 初始 cookie）
curl -sS -c "$JAR" -b "$JAR" https://api.example.com/login -o login.html

# 2) 登录（成功会 Set-Cookie: sessionid=...，curl 自动写进 jar）
curl -sS -c "$JAR" -b "$JAR" -X POST https://api.example.com/login \
     --data-urlencode "username=$USER" --data-urlencode "password=$PASS" \
     --data-urlencode "csrf_token=$CSRF" -o /dev/null -w '%{http_code}\n'

# 3) 之后所有请求都复用同一份 jar
curl -sS -b "$JAR" https://api.example.com/api/v1/orders
```

要点：

- **`-c` 与 `-b` 要成对出现**：`-c` 负责存，`-b` 负责取；漏一个就「每次都是新会话」。
- **登录用 `-X POST` 且不加 `-L`**：加 `-L` 会跟随 302，把「登录页 → 目标页」的请求也带出去，
  容易在响应里混淆 cookie；`Set-Cookie` 已经在 302 响应里给了，`-c` 会照样存下来。
- **jar 文件权限 600**，且**不要提交进仓库**（见 §7）。

### L3 — 封装成脚本（本目录 `api-cli-session.sh` 的做法）

把 L2 的四个动作（取页 → 抠 CSRF → 登录 → 带会话请求）固化成一个脚本：

```bash
export BASE_URL=https://api.example.com API_USER=me@example.com
./api-cli-session.sh login                                  # 交互输入密码, 落盘会话
./api-cli-session.sh get  /api/v1/orders
./api-cli-session.sh post /api/v1/orders '{"item":"widget"}'
./api-cli-session.sh status                                  # 会话是否还有效
./api-cli-session.sh logout
```

脚本负责的「脏活」：CSRF 抽取、密码不进 argv、jar 权限、登录后校验会话是否真的建立、
写操作自动带 CSRF 头、会话过期提示。**调用方只关心「发什么请求」。**

### L4 — 换一个更懂会话的客户端

| 工具 | 会话模型 | 适合 |
|---|---|---|
| **HTTPie** | `http --session=name` 自动持久化 cookie 与 auth | 手工调试最省心 |
| **requests.Session** | 连接池 + cookie jar + 自动重定向 | Python 批处理首选 |
| **Postman CLI / Newman** | collection 里带 cookie | 用 Postman 已有 collection 跑 CI |
| **Insomnia CLI** | 类似 Postman | 已有 Insomnia 项目 |
| **openapi-generator** | 由契约生成 client | 契约准确时最正规 |
| **httpyac** | 类似 Postman, 开源 | 团队协作 |

```bash
# HTTPie: 一次登录, 后续自动复用会话
http --session=svc POST https://api.example.com/login username=me password=***
http --session=svc GET https://api.example.com/api/v1/orders
```

```python
# requests.Session: 连接复用 + cookie 自动保持
import requests

S = requests.Session()
S.headers.update({"User-Agent": "batch-script/1.0"})

login = S.post(f"{BASE}/login", data={"username": USER, "password": PASS})
login.raise_for_status()

r = S.get(f"{BASE}/api/v1/orders", timeout=30)
r.raise_for_status()
print(r.json())
```

### L5 — 无头浏览器取会话，再交给 curl（应对 JS 挑战 / SSO）

当登录页需要执行 JS、跑验证码、走 SSO 跳转时，纯 curl 做不到。业界做法是
**用浏览器登录一次，把会话状态导出，再让 curl/脚本复用**：

```javascript
// Playwright: 登录后把 storage_state 导出成 cookies
import { chromium } from 'playwright';

const browser = await chromium.launch();
const page = await browser.newPage();
await page.goto(process.env.LOGIN_URL);
await page.fill('input[name="username"]', process.env.API_USER);
await page.fill('input[name="password"]', process.env.API_PASS);
await page.click('button[type="submit"]');
await page.waitForLoadState('networkidle');

const state = await page.context().storageState();
// state.cookies -> 转成 Netscape jar 交给 curl 用
```

> Playwright 官方还提供 `playwright codegen` / `--save-storage` 做录制与状态落盘；
> 把它当成「**登录方式的一种**」，而不是把整个业务脚本都搬进浏览器。

### 选型速查

| 你的情况 | 用什么 |
|---|---|
| 契约里有 apiKey / oauth2 | 直接用（L0），**停止往下看** |
| 表单登录 + cookie，无 JS 挑战 | curl jar + 脚本（L2/L3） |
| 想要更顺手的交互式调试 | HTTPie `--session`（L4） |
| Python 批量任务 | `requests.Session`（L4） |
| 需要跑已有的 Postman collection | Postman CLI / Newman（L4） |
| 登录要过 JS / 验证码 / SSO | Playwright 拿会话 + curl 复用（L5） |
| 只是想跑一次性的查询 | 直接 DevTools Copy as cURL（L1） |

---

## 4. 纯 curl：一次会话内完成「登录 → 取会话 → 发请求」

**可以**，而且这是最经典的写法。完整的一次会话（4 条命令，注意 jar 是同一份）：

```bash
BASE=https://api.example.com
JAR=/tmp/api-jar.txt
umask 077; : > "$JAR"          # 权限 600

# ① 取登录页: 顺便拿到 CSRF token 与初始 cookie
CSRF=$(curl -sS -c "$JAR" -b "$JAR" "$BASE/login" \
       | grep -oE 'name="csrf_token"[^>]*value="[^"]+"' \
       | sed -E 's/.*value="([^"]+)".*/\1/')

# ② 登录: 成功会 Set-Cookie: sessionid=...（curl 已写进 jar）
curl -sS -c "$JAR" -b "$JAR" -X POST "$BASE/login" \
     --data-urlencode "username=$USER" \
     --data-urlencode "password=$PASS" \
     --data-urlencode "csrf_token=$CSRF" \
     -o /dev/null -w 'login: %{http_code}\n'

# ③ 用同一份 jar 发业务请求（GET）
curl -sS -b "$JAR" -H "X-CSRF-Token: $CSRF" "$BASE/api/v1/orders" | jq .

# ④ 同一会话内 POST（写操作要带 CSRF 头）
curl -sS -b "$JAR" -H "X-CSRF-Token: $CSRF" -H "Content-Type: application/json" \
     -d '{"item":"widget"}' "$BASE/api/v1/orders" | jq .
```

**每个 flag 的用意**：

| flag | 为什么必须有 |
|---|---|
| `-c "$JAR"` | 把 `Set-Cookie` 落盘 → 这就是「保持会话」的全部机制 |
| `-b "$JAR"` | 把 jar 里的 cookie 带上去 → 这就是「复用会话」 |
| `--data-urlencode` | 正确 URL-encode 密码里的 `&` `=` `+` 等字符（`--data` 不会） |
| `-o /dev/null -w "%{http_code}"` | 只看状态码，不把登录页 HTML 打到终端 |
| `--fail-with-body` | 4xx/5xx 时返回非 0 退出码，但**保留响应体**便于排错（curl ≥ 7.76） |
| `-H "X-CSRF-Token: ..."` | 写操作的双提交 token（名字随框架而变） |

**什么时候不该用「一长串命令」**：

- CSRF 抽取逻辑会随前端改版失效 → 抽成脚本 + 明确报错，比每次人肉 sed 强；
- 密码会进 shell history → 脚本用 `read -rs` + `--data-urlencode "password@$tmpfile"` 规避；
- 需要重试 / 过期重登 → 脚本里统一处理。

> **一句话结论**：**一次会话内完成「登录 + 取会话 + 发请求」完全可行**，
> 关键就两点——**`-c/-b` 同一份 jar** + **CSRF 处理正确**。

---

## 5. CSRF：脚本最容易翻车的一环

### 三种常见形态

| 形态 | token 在哪 | 脚本怎么取 |
|---|---|---|
| 隐藏表单字段 | `<input type="hidden" name="csrf_token" value="...">` | 从 HTML 里正则/HTMLParser 抽取 |
| 双提交 Cookie | `Set-Cookie: csrf_token=abc` | 从 jar 里读，**原样回填到请求头** |
| meta 标签 | `<meta name="csrf-token" content="...">` | 从 HTML 抽取 |
| JS 变量 | `window.__CSRF = "..."` | 正则兜底匹配 |

**Django** 常见：`csrfmiddlewaretoken`（表单）+ `csrftoken`（cookie），写操作需 `X-CSRF-Token` 头；
**Spring Security**：`CSRF-TOKEN` cookie + `X-CSRF-TOKEN` 头；
**Angular/Axios**：`XSRF-TOKEN` cookie + `X-XSRF-TOKEN` 头（Angular 会自动带，脚本要手动带）。

### 三个容易踩的坑

1. **token 会轮换**：登录成功后服务端通常会换一个新的 CSRF token → **登录后要重新取一次**，
   不要复用登录页里那个（否则第一次写操作就 403）。
2. **双提交必须一致**：请求头里的值必须与 cookie 里的值**完全相同**，缺一个都 403。
3. **别把 CSRF 当认证**：CSRF 只防跨站请求伪造，**不能替代 session 校验**。

---

## 6. 会话过期、重登与并发

- **探测端点**：找一个「登录后必定 200、未登录必 401」的轻接口（如 `/api/v1/me`）作为 `SESSION_CHECK_PATH`。
  用 `/` 探测会拿到 404，**无法区分「会话过期」和「路径写错」**。
- **过期判定**：GET 探测返回 `401`（或 `302` 到登录页）→ 重新走登录流程。
- **并发**：多个进程共用同一份 jar 会互相覆盖 `Set-Cookie`。做法是**每个进程独立 jar**
  （`COOKIE_JAR=/tmp/jar-$$.txt`），或串行化。
- **长跑任务**：每 N 次请求探测一次会话；或直接用 §2 的 token 方案，天然无状态。

---

## 7. 安全红线

| 红线 | 正确做法 |
|---|---|
| cookie jar 泄露 = 账号泄露 | `chmod 600`、放 `$XDG_CACHE_HOME`、**加进 `.gitignore`** |
| 密码进 argv（`ps` 可见） | `read -rs` + `--data-urlencode "password@$tmpfile"`（tmpfile 600 + trap 清理） |
| 密码进 shell history | 用 `read -rs` 交互输入；或 `API_PASS` 走环境变量 + `history -c` |
| `curl -v` 把 header/cookie 打进日志 | 生产日志里禁用；调试时先脱敏 |
| 用个人账号跑批 | 建专用脚本账号，只读 + IP 白名单 + 审计 |
| 把会话当长期凭据 | 会话可随时被服务端撤销；敏感操作前重新登录 |
| 明文 HTTP | 全程 HTTPS（session cookie 只有在 TLS 下才有意义） |

> `--data-urlencode "password@file"` 中的 `@` 表示「值来自文件内容」，这是 curl 官方支持的语法，
> 目的是**让密码不出现在进程命令行**（`ps aux` / `/proc/<pid>/cmdline` 都看不到）。

---

## 8. 排错手册

| 症状 | 常见原因 | 处理 |
|---|---|---|
| 每次请求都 401 | jar 没写入 / 路径写错 | `cat $JAR` 看有没有 `sessionid`；确认 `-c` 与 `-b` 同路径 |
| 登录返回 302 但仍 401 | 登录接口实际是 **JSON body** 或字段名不对 | DevTools Copy as cURL 核对字段名与 content-type |
| 登录返回 403 | CSRF 缺失/过期 | 检查登录页 HTML 里的 token；确认登录请求带了它 |
| GET 正常、POST 一律 403 | 写操作要 CSRF 头，或缺 `Referer`/`Origin` | 带上 `X-CSRF-Token` 与 `Referer` |
| 首次请求成功、第二次 401 | 会话被并发覆盖 / jar 被清 | 每个进程独立 jar |
| 响应是登录页 HTML | 重定向到了登录页 | 会话已过期，重新 login |
| `curl: (60)` TLS 证书错误 | 自签证书 | 自签环境加 `--cacert ca.pem`，**不要**用 `-k` |
| 间歇性 429 | 限流 | `--retry 3 --retry-delay 2 --retry-all-errors` + 降低频率 |

---

## 9. 参考实现（本目录）

| 文件 | 作用 |
|---|---|
| `api-cli-session.sh` | 参考实现：会话型 API 的命令行客户端（login / get / post / status / logout / raw） |
| `mock-api.py` | 本地假服务端：表单登录 + CSRF + Session Cookie，用来端到端自测 |

### 端到端自测

```bash
# 终端 A: 起假服务端
python3 mock-api.py                 # 监听 127.0.0.1:8765

# 终端 B: 跑脚本
export BASE_URL=http://127.0.0.1:8765 API_USER=demo API_PASS=s3cret
./api-cli-session.sh login
./api-cli-session.sh get  /api/orders
./api-cli-session.sh post /api/orders '{"item":"widget"}'
./api-cli-session.sh status
./api-cli-session.sh logout
```

预期：`login` 报「登录成功 (HTTP 302)」并把 `sessionid` 写进 jar；
`get` 返回 `{"orders": [...]}`；`post` 返回 `{"created": true}`；
`logout` 清掉本地会话后再 `get` 会直接报「还没有会话, 先执行 login」。

> 本目录脚本的验证方式：以上流程已用**桩 curl**（模拟 `-c/-b/-w/--data-urlencode` 语义）跑通
> login / get / post / status / logout / 密码错误 / 会话缺失等分支；
> 真实端到端请用上面的 `mock-api.py` 在本机验证。

### 环境变量速查

| 变量 | 默认值 | 说明 |
|---|---|---|
| `BASE_URL` | 空 | API 根地址，必填 |
| `LOGIN_PATH` | `/login` | 登录接口路径 |
| `LOGIN_METHOD` | `POST` | 登录方法（`POST`/`PUT`） |
| `USER_FIELD` / `PASS_FIELD` | `username` / `password` | 登录表单字段名 |
| `CSRF_FIELD` | `csrf_token` | CSRF 表单字段名 |
| `CSRF_COOKIE` | 空 | 双提交 cookie 名（填了就优先从 jar 读） |
| `CSRF_HEADER` | `X-CSRF-Token` | 写操作携带的 CSRF 头 |
| `SESSION_CHECK_PATH` | `/` | 会话探测路径，建议改成 `/api/v1/me` 这类真实接口 |
| `COOKIE_JAR` | `$XDG_CACHE_HOME/api-cli-session/cookies.txt` | cookie jar 路径 |
| `API_USER` / `API_PASS` | 空 | 用户名/密码（`API_PASS` 仅供非交互场景） |
| `CURL_OPTS` | `--compressed` | 追加给 curl 的公共参数 |
| `TIMEOUT` | `30` | 单次请求超时（秒） |

---

## 10. 业界参考

- curl 手册：`--cookie-jar` / `--cookie` / `--data-urlencode` / `--fail-with-body` / `--config`
  <https://curl.se/docs/manpage.html>
- RFC 6265 HTTP State Management Mechanism（Cookie 规范）<https://www.rfc-editor.org/rfc/rfc6265>
- OWASP CSRF Prevention Cheat Sheet（双提交 cookie 模式）
  <https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html>
- OWASP REST Security Cheat Sheet（认证信息不要放 URL / 日志脱敏）
  <https://cheatsheetseries.owasp.org/cheatsheets/REST_Security_Cheat_Sheet.html>
- OpenAPI 3.1 `securitySchemes` 规范 <https://spec.openapis.org/oas/v3.1.0#security-scheme-object>
- HTTPie 会话文档 <https://httpie.io/docs/cli/sessions>
- Python `requests.Session` 文档 <https://requests.readthedocs.io/en/latest/user/advanced/#session-objects>
- Playwright `storageState` 文档 <https://playwright.dev/python/docs/auth>（保存/复用登录态）

---

## 附：什么时候**应该**放弃会话模拟

- 对方能改：请求服务端加 `X-API-Key` 或 `client_credentials`（§2）；
- 一次性的调试：DevTools Copy as cURL 就够了，别造轮子；
- 数据量大 / 高频：会话模型天生会过期，token 模型才扛得住。

> 反过来，**只要对方改不了**，会话模拟就是唯一路：
> `Cookie Jar + CSRF 正确处理 + 安全存储`，这三件事做对，其余都是工程细节。
