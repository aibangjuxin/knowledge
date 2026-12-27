# Pi Pocket 公司内部落地可行性评估

> 评估对象：<https://github.com/TannerMidd/pi-pocket>（MIT 开源，"A durable, multiplayer, mobile-first web app for Pi agents, built on Pi Durable"，TypeScript，npm 包名 `pi-pocket`，当前 `0.37.1`）
> 评估问题：能否在公司受管的 macOS 电脑上安装、能否走公司内部 npm 源安装、能否对接公司允许的 GitHub Enterprise
> 补充：需求方澄清"**只要命令行，不装这个应用**" → 见 **§2.5 只用 Pi CLI + gh CLI 的轻量方案（推荐）**
> 说明：本文所有主机名/组织名均为占位符（`*.internal.example.com`、`example-org`、`example-project`），不含真实内部标识。

---

## 0. 结论速览

| 你的诉求 | 结论 | 关键条件 |
| --- | --- | --- |
| 在公司 macOS 电脑安装 | 可行 | 无需管理员权限（装在 `~/Library/Application Support/Pi Pocket` 与 `~/Applications`）；但未签名/未公证的 pkg 会被 Gatekeeper 拦，需 IT 放行或改用 npm 源码安装 |
| 从公司内部 npm 源安装 | 可行 | 内部源需能代理 `pi-pocket` 与整个 `@earendil-works/*` scope（7 个包）；用 `npm install -g` 需有全局写权限，否则用 `npm install --prefix` 或 `npx` |
| 接入公司 GitHub Enterprise | 可行（重点） | Pi Pocket **不自己实现 GitHub API**，全部通过本机 `gh` CLI；GHE 需要 `gh auth login --hostname <ghe-host>`（仅设 `GH_ENTERPRISE_TOKEN` 不算） |
| 模型 API 走公司内部网关 | 可行 | 内置自定义 Provider（OpenAI 兼容 `baseUrl` + `apiKey`），不需要连外网 |
| **只要命令行，不装 Pi Pocket** | **可行（更推荐）** | 只需 `pi` CLI（npm `@earendil-works/pi-coding-agent`）+ `gh` CLI：无常驻服务、无未签名 pkg、无"邀请码即主机钥匙"的权限模型，IT 评审面小很多 |
| 无 IT 审批直接上生产 | 不建议 | 权限模型上"能 steer 的人 = 你"，内置浏览器可达内网，扩展以本机用户权限运行，必须走安全评审 |

**一句话**：技术上完全可行（本质就是"在自己 macOS 上跑一个 Node 服务 + 官方 `gh` CLI"），真正的卡点不在安装，而在于 **① 内部 npm 源能否镜像 `@earendil-works/*`，② `gh` 能否登录你们的 GHE，③ 安全评审（本地服务 + 可达内网的浏览器 + 高权限 agent）**。

> **但如果只要命令行：直接看 §2.5，跳过 Pi Pocket。** Pi Pocket 的 GitHub 能力就是调 `gh`，所以装 `pi` CLI + `gh` CLI 即可接上你们的 GHE，连 npm 内部源要代理的包都比 Pi Pocket 少一半，还没有"未签名 pkg / 常驻 Web 服务 / 邀请码即主机钥匙"这些评审负担。

---

## 1. Pi Pocket 是什么

- 一个 Node 服务（`src/server/`）+ 一个 PWA 前端（`web/`），把 Pi（终端 coding agent）包装成**可多人协作、可移动端访问、可持久化（Pi Durable）**的 Web 应用。
- 核心能力：多会话、多人同场对话、steer（中途接管 agent）、git worktree 隔离、PR watch（自动盯 CI 失败/冲突/评论）、内置浏览器、扩展机制、Trigger（定时/事件触发）。
- 依赖：Node `>=22.19`、`git`、`gh`（仅 GitHub 集成需要）。
- 许可：MIT，内部使用、二次开发、闭源分发均允许（保留版权声明即可）。
- 已知限制（上游自述）：一个 server 进程独占 SQLite；**git worktree 不是沙箱**；内置浏览器需要宿主 Chromium；Pi Pocket 有自己的扩展 API，**Pi CLI 的扩展不能原样运行**。

---

## 2. 安装路径对比（三选一）

### 路径 A：内部 npm 源（你设想的方式）

```bash
# 1) 先确认内部源能拉到包
npm view pi-pocket version --registry=https://npm.internal.example.com
npm view @earendil-works/pi-coding-agent version --registry=https://npm.internal.example.com

# 2) 安装（全局可写时）
npm install -g pi-pocket --registry=https://npm.internal.example.com
pi-pocket

# 3) 全局目录不可写时（企业机常见）
npm install --prefix ~/.local pi-pocket --registry=https://npm.internal.example.com
export PATH="$HOME/.local/bin:$PATH"
pi-pocket
```

**内部源必须覆盖的包**（来自 `package.json` 依赖树）：

- 顶层：`pi-pocket`
- scope：`@earendil-works/chord`、`@earendil-works/pi-ai`、`@earendil-works/pi-codemode`、`@earendil-works/pi-coding-agent`、`@earendil-works/pi-durable`、`@earendil-works/pi-mcp`、`@earendil-works/pi-schema`
- 第三方：`dompurify`、`heic-convert`、`htm`、`jiti`、`katex`、`marked`、`minimatch`、`pele`、`preact`、`qrcode`、`@sinclair/typebox`、`undici`

这些包在公共 npm 上都有，所以**只要内部源是 npmjs 的代理（Nexus/Artifactory 的 npm-proxy + 一个 npmjs remote），配一次即可**，不需要逐个手动上传。若公司是"离线仓库"，则需 `npm pack` 逐个打包再 `npm install ./xxx.tgz`。

**注意点**

1. `npm-shrinkwrap.json` 锁死了每个包的精确版本与 `integrity` 哈希 → 内部源必须提供**完全相同的 tarball**，否则 integrity 校验失败。用代理源一般没问题；离线 tarball 时要连同同版本依赖一起搬。
2. `pi-pocket` 发布时 `prepack` 会从 `package-lock.json` 生成 shrinkwrap，因此锁文件里已包含 `@earendil-works/*` 的版本约束。
3. 更新：Pi Pocket 的 "Menu → Update Pi Pocket" 走 npm registry，公司环境需把更新源指向内部源，否则更新功能不可用，只能手动 `npm i -g pi-pocket@new`。
4. 离线 tarball 方案：
   ```bash
   npm pack pi-pocket@0.37.1 --registry=https://npm.internal.example.com
   # 逐个 pack 依赖后：
   npm install -g ./pi-pocket-0.37.1.tgz --registry=https://npm.internal.example.com
   ```

### 路径 B：官方 macOS `.pkg`（完全绕开 npm）

- 官方提供 `Pi-Pocket-<version>.pkg`：**内置 Node.js + pi-pocket + 桌面 App + 登录项**。
- 上游文档明确："不需要互联网也不需要 npm，可穿透挡 npm 的公司代理/防火墙"。
- 安装位置：`~/Library/Application Support/Pi Pocket`、`~/Applications` → **不需要管理员密码**，不需要 root。
- **卡点**：pkg **未签名、未公证** → Gatekeeper 会拦（"无法验证开发者"），需右键 Open Anyway，或让 IT 做 MDM 例外/公证白名单。若公司策略禁止运行未签名应用，这条路直接不通。
- 卸载：`uninstall.sh`；日志：`~/Library/Logs/Pi Pocket/launcher.log`。
- 需要 macOS 13.5+。

### 路径 C：源码安装（IT 审计最友好）

```bash
git clone https://github.com/TannerMidd/pi-pocket.git
cd pi-pocket
npm ci --registry=https://npm.internal.example.com   # 走 shrinkwrap，可复现
node bin/pi-pocket.js
```

优点：版本完全可控、审计的是自己的代码树、无需签名/公证（属于"自建脚本"，比"下载未签名 pkg"更容易过审）；缺点：升级要自己 pull + `npm ci`。

### 推荐

- 公司允许装"未签名第三方应用" → 路径 B 最省事。
- 安全评审严格 / 需要可审计 → **路径 C**（内部源配好 + 锁定 commit + 记录 SHA256）。
- 路径 A 作为长期的自动更新通道。

---

## 2.5 更轻的方案：只用命令行，不装 Pi Pocket（推荐给"我只想有命令行"的场景）

### 结论：可以，而且**你本来就不需要 Pi Pocket**

关键事实：**Pi Pocket 的 GitHub 能力没有一行私有实现，它就是调用本机 `gh` CLI**（`src/server/github.ts:23` 的 `spawn("gh", ...)`）。也就是说：

- 想用 Pi + GitHub Enterprise → **装 `pi` CLI + `gh` CLI 就够了**；
- Pi Pocket 额外提供的是 **Web/PWA 多人协作、移动端访问、PR 自动巡检（watch_pr）、Trigger 定时触发、内置浏览器**，这些是"Web 应用层"的东西，不是"接 GHE"的前提。

所以按你的诉求（只要命令行），推荐路径是 **Pi CLI + gh CLI**，完全跳过 Pi Pocket 的安装、pkg 签名、内网 npm 源代理 `pi-pocket` 及其 19 个依赖等一整串事情。

### 需要装的东西（只有两样）

**① Pi CLI**（npm 包 `@earendil-works/pi-coding-agent`，当前 `1.12.0`；Node ≥ 22.19）

```bash
# 官方 npm 方式（推荐；不需要 pi.dev 出网）
npm install -g --ignore-scripts @earendil-works/pi-coding-agent \
  --registry=https://npm.internal.example.com

# 全局目录不可写时
npm install --prefix ~/.local --ignore-scripts @earendil-works/pi-coding-agent \
  --registry=https://npm.internal.example.com
export PATH="$HOME/.local/bin:$PATH"

pi --version
```

- `--ignore-scripts` 是官方文档写法（Pi 正常安装**不需要**依赖的 lifecycle 脚本），企业环境也更干净。
- 内部 npm 源需要镜像的 scope：`@earendil-works/pi-coding-agent`、`pi-agent-core`、`pi-ai`、`pi-codemode`、`pi-mcp`、`pi-schema`、`pi-tui`（比 Pi Pocket 少一半依赖）。
- **不建议**用 `curl -fsSL https://pi.dev/install.sh | sh`：它要访问 pi.dev，且策略是"pin 住所有依赖 + `pi update` 自我更新"，公司环境里 pi.dev 大概率不可达。

**② gh CLI**（GHE 访问，见第 3 节）

```bash
brew install gh        # 或公司软件中心的 gh.pkg
gh auth login --hostname ghe.internal.example.com
```

### 模型接入：内部网关 + models.json

Pi 的 agent 目录默认 `~/.pi/agent`（可用 `PI_CODING_AGENT_DIR` 改），关键文件：

| 文件 | 用途 |
| --- | --- |
| `<agent-dir>/models.json` | 兼容端点（OpenAI/Anthropic 兼容网关）、模型列表与覆盖 |
| `<agent-dir>/auth.json` | `/login` 或 `pi auth login` 保存的凭据 |
| `<agent-dir>/settings.json` | 用户级设置、默认工具、资源路径、Pi 包声明 |
| `<agent-dir>/mcp.json` | 全局 MCP 服务器 |
| `<agent-dir>/AGENTS.md` | 跨目录生效的用户级指令（可放公司使用规范） |

把模型指向公司内部网关（`docs/models.md` 的 "Configure a compatible endpoint"）：

```json
{
  "$schema": "https://pi.dev/schemas/models.schema.json",
  "providers": {
    "corp-gateway": {
      "baseUrl": "https://llm-gateway.internal.example.com/v1",
      "api": "openai-completions",
      "apiKey": "$CORP_LLM_KEY",
      "models": [
        { "id": "<model-id>" }
      ]
    }
  }
}
```

要点：

- `apiKey` 支持 `$NAME` / `${NAME}` 环境变量插值，也支持 `!command`（每次请求时执行命令取 key，适合对接公司密钥管理）；**不要把明文 key 写进文件**。
- 改完在 Pi 里执行 `/model` 会重新加载该文件。
- 想把内置 provider（如 anthropic）整体走代理，只需改它的 `baseUrl`，模型与认证不变：`{"providers": {"anthropic": {"baseUrl": "https://proxy.example.com/v1"}}}`。
- `$schema` 指向 `pi.dev` 只是编辑器校验用，**不通网也不影响运行**（可以删掉这行）。

### GHE 怎么在 CLI 里用

Pi CLI **没有内建 GitHub 工具**（没有 `watch_pr`、没有 PR 巡检），但它有 bash 工具，可以直接跑 `gh`：

```bash
# 常用 GHE 命令（Pi 的 bash 工具能直接执行，或你在终端手敲）
gh pr list --repo example-org/example-project --limit 20
gh pr checks 123 --repo example-org/example-project
gh pr view 123 --repo example-org/example-project --comments
gh api --hostname ghe.internal.example.com repos/example-org/example-project
gh run list --repo example-org/example-project
```

> 前提不变：`gh auth login --hostname <ghe-host>` 必须做，`.git/config` 里 remote 的 host 要是你们的 GHE 域名，`gh` 才会用对主机。

### 想要"自动盯 PR"怎么办：脚本化，而不是装 Web 应用

Pi Pocket 的 watch_pr 用 `gh` 轮询实现，CLI 下可以用一个 cron/launchd 脚本复刻（不需要任何 Pi Pocket 组件）：

```bash
#!/usr/bin/env bash
# watch-pr.sh —— 轮询 PR 检查状态，有失败就调 pi 分析
set -euo pipefail
REPO="example-org/example-project"
PR="${1:-}"
STATE="/tmp/pr-state-$PR"

CHECKS="$(gh pr checks "$PR" --repo "$REPO" 2>/dev/null || true)"
if echo "$CHECKS" | grep -qE "fail|pending"; then
  if [ "$(cat "$STATE" 2>/dev/null || echo)" != "$CHECKS" ]; then
    echo "$CHECKS" > "$STATE"
    gh pr view "$PR" --repo "$REPO" --comments \
      | pi --print "分析这个 PR 的 CI 失败原因，给出修复建议" \
      | mail -s "PR #$PR CI failed" you@example.com
  fi
fi
```

配合 Pi 的其他非交互形态做自动化：

```bash
pi --print "Review this change"                # 跑一次就退出，输出最终文本
git diff | pi --print "Review this change"     # 管道输入
pi --mode json "..." > events.jsonl            # JSONL 事件流
pi --mode rpc                                # RPC 控制
```

Pi 还提供 TypeScript SDK，可以自己写常驻守护进程（等价于"自己实现一个极简版 Pi Pocket"）。

### CLI 方案 vs Pi Pocket：能力对照

| 能力 | Pi CLI + gh CLI | Pi Pocket |
| --- | --- | --- |
| GitHub Enterprise 读写（PR/issue/CI） | ✅（`gh`） | ✅（内部同样调 `gh`） |
| PR 自动巡检并推送结论 | ⚠️ 需自己写脚本（见上） | ✅ 内置 `watch_pr` |
| 多人同场协作 / steer | ❌ | ✅ |
| 手机 PWA 访问 | ❌ | ✅ |
| Trigger 定时/事件触发 | ⚠️ 用 cron/launchd | ✅ 内置 |
| 内置浏览器（agent 上网） | ❌ | ✅（但也是安全风险源） |
| 会话持久化 | ✅（Pi 自己的 session 机制） | ✅ Pi Durable |
| 安装复杂度 | **低**：2 个包，无常驻服务、无 pkg 签名问题 | 高：20MB+、desktop app、SQLite、登录项 |
| IT 评审面 | 小（无网络暴露、无邀请码权限模型） | 大（常驻服务 + Web 访问 + 浏览器出网） |

### CLI 方案的安全面（比 Pi Pocket 小很多）

去掉的部分：常驻 Web 服务与端口暴露、邀请码即主机钥匙、steer 权限模型、内置浏览器出网、桌面 App 自动登录项。

仍需注意：

- Pi 的 **bash 工具 = 你的 shell 权限**（同 worktree 非沙箱的老问题）；建议给公司项目配 `<agent-dir>/AGENTS.md` 写死红线（如"不得读取 ~/.ssh、不得访问生产域名"）。
- `gh` token 落 `~/.config/gh/hosts.yml`、模型 key 落 `~/.pi/agent/auth.json` 或 `models.json` → 权限 600，走公司密钥管理下发短期 token。
- 项目级 `.pi/` 目录会加载配置（settings / SYSTEM.md / 扩展），需注意 **project trust** 概念（`docs/security.md`）——不要盲目信任来路不明的仓库目录。
- pi.dev 相关：模型目录刷新（`pi update --models`，**目录缓存离线可用**）、`pi update` 自更新、MCP OAuth 的 `https://pi.dev/oauth/client.json` 客户端元数据。第三项若公司要接 OAuth 型 MCP 且 pi.dev 不可达，需在 MCP 配置里显式给 `clientId`，或改用 `auth` 方式直传 bearer 凭据。
- 建议在 `settings.json` 里把自更新命令改成内部源形式，避免 `pi update` 去访问 pi.dev：

```json
{
  "selfUpdateCommand": ["npm", "install", "-g", "--ignore-scripts", "@earendil-works/pi-coding-agent", "--registry=https://npm.internal.example.com"]
}
```

### 给"只要命令行"场景的落地步骤（最短路径）

1. 内部 npm 源确认能解析 `@earendil-works/pi-coding-agent` 及其 scope 依赖。
2. `npm install -g --ignore-scripts @earendil-works/pi-coding-agent --registry=...`，验证 `pi --version`。
3. 装 `gh`，`gh auth login --hostname <ghe-host>`，`gh api` 验证。
4. 写 `~/.pi/agent/models.json` 指向内部网关，key 用环境变量；`/model` 选模型。
5. `cd` 到公司仓库目录，跑 `pi`，让它用 `gh` 读 PR / 查 CI。
6. 如需自动巡检 → 加 cron/launchd 脚本（上面给了骨架）。

---

## 3. GitHub Enterprise 对接（你的核心问题）

### 结论：可行，且是 Pi Pocket 的原生路径

Pi Pocket **不实现 GitHub REST/GraphQL 调用**，而是通过 `spawn("gh", ...)` 调本机 `gh` CLI：

- `src/server/github.ts:23` — `spawn("gh", args, ...)`
- `src/server/github.ts:84-92` — 生成 `gh api --hostname <host> ...`，并支持 `host/owner/name` 形式
- `src/server/github.ts:204-232` — `requireHost()`：非 `github.com` 主机必须 `gh config get -h <host> user` 有值，否则 403 并提示 `gh auth login --hostname <host>`
- `src/server/watches.ts:375-382` — "Pi watches PRs only on github.com or this folder's GitHub host."

### 配置步骤

```bash
# 1) 安装 gh（brew 或公司内部分发）
brew install gh                       # 或公司软件中心的 gh.pkg

# 2) 登录公司 GHE（关键：必须是 gh 的登录态，不是环境变量）
gh auth login --hostname ghe.internal.example.com
gh auth status --hostname ghe.internal.example.com

# 3) 验证 API 可达（gh 自动走 GHE 的 /api/v3）
gh api --hostname ghe.internal.example.com repos/example-org/example-project
```

### 必须知道的限制

| 限制 | 说明 | 对你的影响 |
| --- | --- | --- |
| 只认 `gh` 的登录态 | 官方文档："a token only in `GH_ENTERPRISE_TOKEN` does not count" | CI/容器里注入 token 的方式**不可用**，必须 `gh auth login` 落盘到 `~/.config/gh/hosts.yml` |
| PR watch 的主机范围 | Pi 只在 `github.com` **或该 folder 自己的 GHE host** 上 watch | 一个 Pi Pocket 实例只对接**一个** GHE 主机；多 GHE 需多实例 |
| PR 定位方式 | 地址形式（`owner/repo#123`）只在 `github.com` 或本 folder 的 host 上有效；纯编号 `/watch 123` 只对本 folder 仓库有效 | 给别的仓库 watch 时要用地址形式，并保证该仓库 remote host 就是当前 GHE |
| 权限模型 | `repoInfo` 额外做 `requirePush`：只有 `gh` 账号**能 push** 的仓库 Pi 才会操作；fork 到别人仓库的 PR，只认 owner 的评论 | 需要给 Pi 的 `gh` 账号足够权限（否则功能被静默降级） |
| 触发条件 | Triggers（自动触发）关闭时，Pi **完全不问 GitHub** | 建议生产环境先关 Triggers，只在需要时手动 watch |
| GHE 版本 | `gh api --hostname` 使用 GHE 的 `/api/v3` 前缀 | 需要 GHE 3.x 及以上（现代版本均可），企业版特有端点差异一般不影响 |

### 顺带影响

- `gh` 的 token 落在 `~/.config/gh/hosts.yml` → **这台 macOS 上的任何本地进程都能拿到 GHE 权限**，需纳入公司终端安全基线（等同 PAT 的保管要求）。
- Pi Pocket 需要 `gh` 二进制在 `PATH` 里；用 `.pkg` 安装时，pkg 自带 Node 但**不带 gh**，需另行安装。

---

## 4. 模型 API 接入（别让流量出网）

Pi Pocket 支持在 Providers 表里添加**自定义 OpenAI 兼容端点**（`src/server/custom-providers.ts`）：填 `baseUrl` + `apiKey`，服务端会 `GET <baseUrl>/models` 自动发现模型；无鉴权时填占位 key（Pi 对 Ollama 的做法）。

因此可以指向公司内部的 LLM 网关：

```
baseUrl = https://llm-gateway.internal.example.com/v1
apiKey  = <公司发的短期 token；网关不校验时填 "none">
```

同时把内置官方 provider（`api.anthropic.com`、`api.openai.com`、`api.minimax.io` 等）在配置里**禁用**，避免 agent 自己切到外网模型。

可选的本地分类模型（`src/server/local-classifier.ts`，Pulse Nano，默认从 GitHub Releases 下载）也要能访问 `github.com`，或改成内部镜像；不启用则不需要。

---

## 5. 出网清单（部署前请网络团队逐条放行/阻断）

**几乎必须可达**：

- `ghe.internal.example.com`（你们的 GHE，走内网）
- 内部 npm 源 `npm.internal.example.com`（安装与更新）
- 内部 LLM 网关

**可选功能（如需开启才放行）**：

| 域名 | 用途 | 建议 |
| --- | --- | --- |
| `github.com` / `api.github.com` / `raw.githubusercontent.com` | 公共仓库、扩展画廊、更新检查 | 仅放行白名单仓库；或全部阻断，扩展改用本地 drop-in 目录 |
| `registry.npmjs.org` | npm 官方源 | 阻断（由内部源代理） |
| `cdn.jsdelivr.net` | 前端资源/扩展分发 | 可阻断 |
| `api.openai.com`、`chatgpt.com`、`api.anthropic.com`、`api.minimax.io`、`api.deepseek.com`、`api.z.ai`、`cli-chat-proxy.grok.com` | 官方模型 provider | 阻断，全部走内部网关 |
| `api.telegram.org`、`discord.com`、`slack.com`、`matrix.org` | Relay 渠道（把 agent 消息推到 IM） | 按需，通常阻断 |
| `tailscale.com`、`developers.cloudflare.com` | 远程访问（Tailnet / Cloudflare Tunnel） | 二选一，或都不开 |

---

## 6. 安全与合规风险清单（必须过评审的部分）

来自上游 `SECURITY.md` 与代码行为：

| # | 风险 | 依据 | 缓解 |
| --- | --- | --- | --- |
| S1 | **邀请码 = 服务器总钥匙** | owner 的登录链接即主机钥匙；邀请码哈希存储、HttpOnly cookie、host-only | 只发给受信任的人；定期轮换；不用公共频道发链接 |
| S2 | **能 steer 的人 = 你** | "Anyone who can steer can do what you can" | 只在受控网络暴露；参与者收敛到项目组 |
| S3 | **扩展以本机用户权限运行** | 扩展机制 | 只装审计过的扩展；禁止从公共画廊一键装 |
| S4 | **内置浏览器可达本机网络与互联网** | Lancet Guard 不做检查 | agent 联网需审批；必要时用出口代理/网络隔离 |
| S5 | **agent teams 开了会扩大 prompt injection 面** | 上游安全章节 | 保持默认关闭 |
| S6 | **worktree 不是沙箱** | 上游限制 | 用容器/独立用户跑，勿挂生产凭据 |
| S7 | **Pi 可切换到别的模型 provider**（可能出网） | 代码行为 | 锁定 provider 配置，只留内部网关 |
| S8 | **模型 API key / GHE token 落盘** | `models.json`、`~/.config/gh/hosts.yml` | 用公司密钥管理下发短期 token；文件权限 600 |
| S9 | **单人 SQLite 独占** | 上游限制 | 一台机器一个 server；备份 `~/.pi-pocket` |
| S10 | **远程访问模式** | local / lan(明文 HTTP) / tailscale / cloudflare | 禁止 lan 明文；优先 tailscale 或 SSH 隧道 + 反代 |
| S11 | **MCP 服务器 / 自定义扩展** | 可挂任意外部能力 | 逐个审批，走公司 MCP 白名单 |
| S12 | **未签名 pkg / 未公证二进制** | 官方发布说明 | 走路径 C（源码 + 锁定 commit）或让 IT 加白名单 |

另需 IT 确认的**流程项**：终端是否允许后台常驻进程（Pi Pocket 是常驻 server + 登录项）、是否允许写 `~/Applications`、npm 全局目录是否免 sudo、内网访问是否需 VPN/MDM 代理。

---

## 7. 建议的落地路径（3 阶段）

**阶段 0｜只要命令行 → 直接走 §2.5（推荐起点）**

- 装 `pi` CLI（内部源）+ `gh`，`gh auth login --hostname <ghe-host>`；`models.json` 指向内部网关。
- 日常用法就是终端里 `cd` 到仓库跑 `pi`，让它用 `gh` 查 PR / CI。
- 只有当确实需要"多人协作 + 手机访问 + PR 自动巡检 + 定时触发"时，才继续走下面的 Pi Pocket 路线。

**阶段 1｜只读 PoC（1～2 天，Pi Pocket 路线）**

- 路径 C 源码安装，锁 commit；数据目录放工作目录。
- 关闭 Triggers、关闭内置浏览器自动联网、agent teams 保持关闭。
- `gh auth login --hostname ghe.internal.example.com`，用 `gh api` 验证可读。
- 模型指向内部网关；选一个只读仓库试验：只读代码、回答问题，不给写权限。

**阶段 2｜团队内测**

- 接入 `example-project`（占位仓库），开启 PR watch；用 `/watch <address>`，确认该仓库 remote host 就是你们的 GHE。
- 给 Pi 的 `gh` 账号最小权限（只读；push 权限单独申请）。
- 明确参与者名单（S1/S2）。

**阶段 3｜生产化**

- 固定安装方式（脚本化 + SHA256 校验），走内部源，禁用公共 registry。
- 密钥走公司密钥管理，定期轮换。
- 访问方式收敛到 tailscale / 内网反代 + TLS。
- 形成"扩展白名单"与"provider 白名单"清单。

---

## 8. 落地前验证清单（可直接贴给 IT）

- [ ] **（CLI 路线）** 内部 npm 源可解析 `@earendil-works/pi-coding-agent`（及其 scope 依赖 `pi-agent-core`/`pi-ai`/`pi-codemode`/`pi-mcp`/`pi-schema`/`pi-tui`）
- [ ] 内部 npm 源可解析 `pi-pocket` 与全部 `@earendil-works/*`（`npm view` 逐个验证，Pi Pocket 路线才需要）
- [ ] 内部源 tarball integrity 与 shrinkwrap 一致（`npm ci` 能成功）
- [ ] Node 22.19+ 可用（`node -v`）；或走 pkg 自带 Node
- [ ] macOS ≥ 13.5，架构（arm64/x64）匹配
- [ ] `gh` 已安装且 `gh auth login --hostname <ghe-host>` 成功（不是仅设环境变量）
- [ ] `gh api --hostname <ghe-host> repos/<org>/<repo>` 返回 200
- [ ] 内部 LLM 网关 `GET <baseUrl>/models` 可达，key 策略已定
- [ ] 出网策略已定（公共 GitHub / npmjs / 官方模型 API 是否放行）
- [ ] 密钥落盘位置与权限策略（`~/.pi-pocket`、`~/.config/gh/hosts.yml`）
- [ ] 安全评审已覆盖 S1～S12

---

## 9. 快速命令速查

```bash
# 版本/元数据
npm view pi-pocket version dist-tags --registry=https://npm.internal.example.com
npm view pi-pocket dist.unpackedSize dist.fileCount --registry=https://npm.internal.example.com

# 离线搬运
npm pack pi-pocket@<ver> --registry=https://npm.internal.example.com

# GHE
gh auth login --hostname ghe.internal.example.com
gh auth status --hostname ghe.internal.example.com
gh api --hostname ghe.internal.example.com repos/example-org/example-project

# 运行
pi-pocket            # 或 node bin/pi-pocket.js（源码方式）
```

---

## 10. 参考

- 源码：<https://github.com/TannerMidd/pi-pocket>
- 关键实现位置（本报告结论的取证点）：
  - `src/server/github.ts:23`（`spawn("gh", ...)`）、`src/server/github.ts:84-92`（`--hostname`）、`src/server/github.ts:204-232`（`requireHost`）
  - `src/server/watches.ts:375-382`（PR watch 主机范围）
  - `src/server/custom-providers.ts`（自定义 OpenAI 兼容 provider）
  - `SECURITY.md`（权限模型与风险）、`docs/macos.md`（pkg 安装与免 npm）、`docs/features.md:61`（PR watch 与 `gh` 登录要求）

