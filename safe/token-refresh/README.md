# API Token 刷新机制（本地保存 + 周期刷新）

> 场景：访问 API 需要 Token，Token 有有效期；希望**每隔一段时间自动刷新**，并把新 Token 保存到本地。
> 本文给出这套机制的一般处理方式、可直接改造的代码示例，以及本目录的文件清单。

---

## 1. 先把概念分层

刷新机制里最容易翻车的地方，是把不同生命周期的凭据混为一谈。先明确三层：

| 层级 | 例子 | 有效期 | 存放位置 |
| --- | --- | --- | --- |
| **长期凭据**（bootstrap） | 用户名/密码、`client_id`/`client_secret`、API Key | 天~年 | 环境变量 / 密钥管理服务 |
| **可续期凭据**（refresh token） | `refresh_token` | 天~月 | 本地状态文件（600） |
| **短期凭据**（access token） | JWT / `access_token` | 小时~天 | 本地状态文件（600） |

**核心结论**：拿「短期 token」换「短期 token」的接口（你描述的「用现有 Token 获取新 Token」）只在
少数系统里存在，且**换出来的 token 有效期通常不更长**。通用做法是：

> 短期 token → 用 refresh token（或长期凭据）换新的短期 token，
> 并且**始终保留一条"不依赖短期 token"的兜底路径**（bootstrap）。

所以下面的实现里，刷新有两条路径：

- **主路径**：`refresh_token` → 新 `access_token`（+ 新的 `refresh_token`）
- **兜底路径（bootstrap）**：用户名/密码 或 `client_id/secret` → 新 `access_token`

兜底路径存在的意义：refresh token 本身也会过期、也会被服务端轮换（rotation）甚至吊销。
没有兜底，一次 refresh token 失效就意味着彻底需要人工介入。

---

## 2. 一般处理方式

### 2.1 时间模型：刷新周期 vs Token 有效期

「每 10 天刷新一次」是**策略**，不是**事实**。真正的到期时间由服务端决定。两条硬约束取交集：

```
刷新触发点 = min( 距上次刷新 ≥ 10 天 ,  距 token 过期 ≤ 安全窗口 )
```

- **有效期来源优先级**：JWT 的 `exp`（最准）> 响应里的 `expires_in` > 配置的默认值（兜底）。
- **安全窗口（skew）**：在真正过期前 5 分钟就刷新，避免"刷新请求发出时 token 刚好过期"。
- **不要只用一个条件**：只按 10 天判，若 token 有效期只有 7 天 → 必然过期；
  只按过期判，则 token 有效期 90 天时会 90 天不换一次，失去"轮换"意义（长期 token 泄露面更大）。
- **服务端给的实际 TTL 若小于计划周期**：按实际的走，并在日志里告警（自适应缩短周期）。

### 2.2 状态模型：本地要存什么

一个 JSON 文件足够，字段如下：

```json
{
  "access_token": "eyJhbGci...",
  "refresh_token": "rt_xxx",
  "issued_at": 1730000000,
  "expires_at": 1732592000,
  "last_refresh_at": 1730000000,
  "generation": 3,
  "token_fingerprint": "a1b2c3d4"
}
```

- `expires_at`：绝对时间戳，别只存"还有多久"——机器重启/休眠后相对时间就失真了。
- `last_refresh_at`：支撑"每 10 天"这类**周期型**策略。
- `generation`：单调递增的代次号，用来识别"旧状态覆盖新状态"这类并发/乱序问题。
- `token_fingerprint`：token 的 sha256 前 8 位。**日志里只打指纹，不打明文**，
  既能确认"换没换"又不泄露凭据。

### 2.3 刷新流程

```mermaid
flowchart TD
    A[定时触发] --> B[读取本地状态]
    B --> C{状态存在?}
    C -->|否| F[bootstrap 路径]
    C -->|是| D{需要刷新?}
    D -->|否: 未到周期且未临近过期| E[记日志后退出 no-op]
    D -->|是| F
    F --> G[获取文件锁 防并发]
    G --> H{拿到锁?}
    H -->|否| I[已有实例在跑 直接退出]
    H -->|是| J[重读状态 避免等待期间已被刷新]
    J --> K[调用 token 接口 refresh_token 优先]
    K --> L{成功?}
    L -->|否 401/403| M[降级: bootstrap]
    L -->|否 网络/5xx| N[指数退避重试]
    N --> K
    M --> O{成功?}
    L -->|是| O
    O -->|否| N
    O -->|是| P[解析 token 与有效期]
    P --> Q[与旧 token 比对 相同则不落盘]
    Q --> R[健康检查 用新 token 打一次]
    R -->|失败| S[保留旧 token 不落盘并告警]
    R -->|通过| T[原子写入 tmp chmod 600 rename]
    T --> U[保留上一代 .bak 可回滚]
    U --> V[记录审计日志 只打指纹]
```

### 2.4 失败处理矩阵

| 情况 | 处理 | 是否重试 |
| --- | --- | --- |
| 网络超时 / DNS 抖动 | 指数退避 + 抖动（2s → 4s → 8s） | ✅ |
| HTTP 429 / 5xx | 同上，遵守 `Retry-After`（有则优先） | ✅ |
| HTTP 401 / 403（refresh token 失效） | 降级到 bootstrap；仍失败则告警 | ❌ |
| HTTP 400（请求格式错） | 不重试，直接报错 | ❌ |
| 响应里没有 token 字段 | 不重试（重试也没用），告警 | ❌ |
| 落盘失败（磁盘满/权限） | 保留旧 token，告警 | ❌ |

**关键原则**：只有"重试有可能成功"的错误才重试。凭据类错误重试只会撞限流。

### 2.5 并发与幂等

- **cron 每小时跑，但只有到点才真正刷新**——判定逻辑放在脚本里，而不是靠 cron 的周期。
  这样机器宕机 3 天后恢复，脚本能立刻补上（catch-up），不会"漏掉"那一次刷新。
- **文件锁**保证同一台机器上不会有两个实例同时刷新（macOS 无 `flock`，用 `mkdir` 原子性或 Python `fcntl`）。
- **拿到锁后重读状态**：等待锁期间另一个实例可能已经刷过，避免重复刷新触发服务端限流。
- **generation 单调递增**：新状态的 generation 必须大于旧状态，发现更小的说明是旧数据回写，丢弃。
- **相同 token 不落盘**：服务端返回同一个 token 时跳过写盘，省 IO 也避免无意义变更。

### 2.6 原子落盘与回滚

直接 `> token.json` 写文件，进程被 kill 的瞬间会留下**半截 JSON**，下次读到就崩。
标准做法：

```
写 tmp 文件 → chmod 600 → fsync → rename(tmp, target) → fsync(目录)
```

同目录 `rename` 在 POSIX 上是原子的，读者要么看到旧文件、要么看到新文件，不会看到半截。
再加一条：保留 `token.json.bak`（上一代），刷新后新 token 不符合预期可立即回滚。

### 2.7 调度

| 环境 | 方式 | 建议 |
| --- | --- | --- |
| Linux | `cron` | `17 * * * *`（每小时判定一次，避开整点高峰） |
| macOS | `launchd` + `StartInterval` | `3600`，比 cron 更可靠（错过会补跑） |
| K8s | `CronJob` | `schedule: "17 * * * *"` + `concurrencyPolicy: Forbid` |
| CI | GitHub Actions `schedule` | 注意 GitHub 的 schedule 最短 5 分钟且不保证准点 |

```cron
# 每小时跑一次；脚本内部判断是否到刷新点
17 * * * * /usr/bin/env bash /path/to/token-refresh/refresh-token.sh --env /path/to/token-refresh/.env >> ~/.local/state/token-refresh/refresh.log 2>&1
```

### 2.8 安全基线

1. 状态文件 `600`，所在目录 `700`。
2. `.env` 与状态文件**不进 Git**（本目录已带 `.gitignore`）。
3. 日志只打 token 指纹，不打明文；curl 加 `-s` 且不要 `-v`（`-v` 会打印请求头）。
4. 生产环境优先用密钥管理服务（GCP Secret Manager / Vault）取 bootstrap 凭据，
   本地只落 access token；或直接用 macOS Keychain / `pass`。
5. 定期轮换长期凭据；token 一旦疑似泄露，先吊销再刷新，别指望刷新能"洗白"。

### 2.9 可观测性

至少盯这几个指标：

| 指标 | 意义 |
| --- | --- |
| `refresh_success_total` / `refresh_fail_total` | 刷新健康度 |
| `seconds_remaining`（token 剩余有效期） | 最关键：逼近 0 就是快挂了 |
| `last_refresh_timestamp` | 距上次刷新时长 |
| `refresh_latency` | 换取耗时 |

简易做法：每次运行把状态摘要（指纹 + 剩余秒数）追加到一行 JSON 日志，用 `jq` 就能喂给日志系统。

### 2.10 反模式清单

| ❌ 反模式 | 后果 | ✅ 正确做法 |
| --- | --- | --- |
| 用 access token 换 access token，无兜底 | refresh 链一断就死 | 保留 bootstrap 凭据路径 |
| 只按固定周期刷新，不看有效期 | TTL < 周期时必然过期 | 周期与过期取交集 |
| 直接覆盖写 token 文件 | 半截文件、状态损坏 | tmp + rename 原子写 |
| 日志/终端回显完整 token | 凭据泄露进 CI 日志 | 只打指纹 |
| 多个 cron 实例并发刷新 | 触发服务端限流、状态回退 | 文件锁 + generation 校验 |
| 刷新失败就退出，不告警 | 静默过期，业务大面积 401 | 失败必须留痕 + 告警 |
| 把 token 提交进 Git | 永久泄露（历史也难清） | `.gitignore` + 密钥管理 |

---

## 3. 代码示例

本目录提供两个可运行版本：

| 文件 | 语言 | 依赖 | 适用场景 |
| --- | --- | --- | --- |
| `refresh_token.py` | Python 3.8+ | 仅标准库 | **推荐**：原子写、flock、退避重试、bootstrap 降级都写全了 |
| `refresh-token.sh` | Bash 4+ | `curl`、`jq` | 与仓库里 `get-token/curl-token.sh` 风格一致，零 Python 环境也能跑 |

两个脚本逻辑等价，都实现了：周期判定 → 加锁 → refresh → 失败降级 bootstrap → 健康检查 → 原子落盘。

### 3.1 配置

```bash
cd /Users/lex/git/knowledge/safe/token-refresh
cp .env.example .env
$EDITOR .env        # 填 TOKEN_URL 等
```

### 3.2 Python 版

```bash
# 查看当前状态
python3 refresh_token.py --status

# 按状态自动判断（cron 里跑的就是这条）
python3 refresh_token.py

# 强制刷新
python3 refresh_token.py --force

# 强制走 bootstrap（refresh token 已失效时）
python3 refresh_token.py --bootstrap
```

关键片段（完整实现见 `refresh_token.py`）：

```python
def decide(state, interval, skew, force):
    """是否需要刷新——整个机制最核心的一段逻辑。"""
    if force:
        return True, "强制刷新"
    if state is None or not state.access_token:
        return True, "无本地 token，需要 bootstrap"

    now = int(time.time())

    # 条件一：周期型策略（每 10 天）
    if now - state.last_refresh_at >= interval:
        return True, f"距上次刷新已 {now - state.last_refresh_at}s"

    # 条件二：临近过期（比周期更硬的约束）
    exp = state.expires_at
    if exp and exp - now <= skew:
        return True, f"token 剩余 {exp - now}s，进入安全窗口"

    return False, "未到刷新点"
```

```python
def refresh_once(client, state, use_bootstrap=False):
    """换取新 token；refresh 失败自动降级到 bootstrap。"""
    if use_bootstrap:
        body = client.bootstrap()
    else:
        try:
            body = client.refresh(state.refresh_token)
        except TokenError as exc:
            if re.search(r"HTTP (400|401|403)", str(exc)):
                log(f"refresh_token 失效（{exc}），回落到 bootstrap", "WARN")
                body = client.bootstrap()
            else:
                raise

    token = pick(body, TOKEN_FIELDS)
    if not token:
        raise TokenError("响应中没有 token 字段")

    now = int(time.time())
    expires_at = now + int(pick(body, EXPIRES_IN_FIELDS) or 0)
    jwt_exp = decode_jwt_exp(token)
    if jwt_exp:                       # JWT 自带 exp 更准
        expires_at = jwt_exp

    return {
        "access_token": token,
        "refresh_token": pick(body, REFRESH_TOKEN_FIELDS) or state.refresh_token,
        "issued_at": now,
        "expires_at": expires_at,
        "last_refresh_at": now,
        "generation": state.generation + 1,
        "token_fingerprint": fingerprint(token),
    }
```

原子落盘 + 锁：

```python
def atomic_write_json(path, data, mode=0o600):
    directory = os.path.dirname(os.path.abspath(path))
    os.makedirs(directory, exist_ok=True, mode=0o700)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".token-", suffix=".tmp")
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w") as fh:
            json.dump(data, fh, indent=2)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)          # 原子替换
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
```

### 3.3 Bash 版

```bash
./refresh-token.sh --status
./refresh-token.sh
./refresh-token.sh --force
./refresh-token.sh --env .env.prod
```

刷新判定（Bash 版）：

```bash
needs_refresh() {
    local state="$1" now last exp remain
    now=$(date +%s)
    [ -z "${state}" ] && return 0                       # 没有 token -> bootstrap

    last=$(printf '%s' "${state}" | jq -r '.last_refresh_at // 0')
    exp=$(printf '%s' "${state}" | jq -r '.expires_at // 0')
    [ "${exp}" -eq 0 ] && exp=$(jwt_exp "$(printf '%s' "${state}" | jq -r '.access_token')" || true)

    # 临近过期 -> 刷新
    if [ "${exp}" -gt 0 ] 2>/dev/null; then
        remain=$((exp - now))
        [ "${remain}" -le "${SKEW_SECONDS}" ] && return 0
    fi
    # 到周期 -> 刷新
    [ $((now - last)) -ge "${REFRESH_INTERVAL}" ] && return 0
    return 1
}
```

### 3.4 接入现有凭据

仓库里已有的 `safe/get-token/curl-token.sh` 用「用户名/密码 → token」，可以直接作为本机制的
bootstrap 路径：把 `API_USERNAME` / `API_PASSWORD` 填进 `.env`，请求体格式保持一致即可。

> 提示：如果你们的 token 接口不是标准 OAuth2 形态（比如上面那种 `input_token_state` 嵌套 JSON），
> 只需要改两个函数：`TokenClient.refresh()` 与 `TokenClient.bootstrap()` 的请求体，
> 解析部分已经用"多字段候选"做了兼容（`access_token` / `token` / `jwt`）。

---

## 4. 本地自测（不用真实接口）

用一个小 mock server 验证整条链路：

```bash
# 终端 A：起一个 mock token 服务（按 refresh_token 续期）
python3 - <<'PY'
import json, time
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(n) or b"{}")
        if body.get("grant_type") == "refresh_token":
            assert body["refresh_token"] == "rt_bootstrap", "refresh token 无效"
        now = int(time.time())
        payload = {"access_token": f"tok-{now}", "refresh_token": "rt_bootstrap",
                   "expires_in": 3600}
        raw = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)
    def log_message(self, *a): pass

HTTPServer(("127.0.0.1", 8899), H).serve_forever()
PY

# 终端 B：跑刷新
cd /Users/lex/git/knowledge/safe/token-refresh
cat > /tmp/mock.env <<EOF
TOKEN_URL=http://127.0.0.1:8899/token
STATE_DIR=/tmp/token-refresh-test
REFRESH_INTERVAL_DAYS=10
EOF
python3 refresh_token.py --env /tmp/mock.env --force
python3 refresh_token.py --env /tmp/mock.env --status
```

预期：第一次跑生成 `/tmp/token-refresh-test/token.json`（权限 600），
第二次跑因为未到 10 天周期直接 no-op。

---

## 5. 目录清单

```
safe/token-refresh/
├── README.md              # 本文：一般处理方式 + 代码说明
├── refresh_token.py       # Python 实现（推荐）
├── refresh-token.sh       # Bash 实现（curl + jq）
├── .env.example           # 配置模板
└── .gitignore             # 排除 .env / token 状态文件
```

运行期产生的文件（不进 Git）：

```
~/.local/state/token-refresh/
├── token.json       # 当前状态（600）
├── token.json.bak   # 上一代（600），用于回滚
└── refresh.lock     # 并发锁目录
```

---

## 6. 相关文档

- [OAuth 2.0 Refresh Token 规范](https://datatracker.ietf.org/doc/html/rfc6749#section-6)
- [JWT (RFC 7519) 的 exp / iat 声明](https://datatracker.ietf.org/doc/html/rfc7519#section-4.1.4)
- 同仓库：`safe/get-token/` —— 首次获取 token 的脚本
- 同仓库：`safe/secret-manage/` —— 凭据存储的工程化方案
- macOS launchd 定时任务：`man launchd.plist`
