# 01 · 插件剖析：github-copilot-api-vscode 到底做了什么

> 仓库：https://github.com/suhaibbinyounis/github-copilot-api-vscode
> Marketplace：https://marketplace.visualstudio.com/items?itemName=SuhaibBinYounis.github-copilot-api-vscode
> 本地快照：`/tmp/gcapivsc`（v2.16.0，MIT，`engines.vscode = ^1.95.0`）

## 1. 一句话概括

它**不是**一个自己实现 Copilot 协议的客户端，而是一个 **「VS Code Language Model API → 本地 HTTP 网关」的转接层**：

```
外部工具 (pi / OpenCode / LangChain / Aider / curl)
   │  OpenAI / Anthropic / Gemini 兼容 HTTP + SSE
   ▼
127.0.0.1:3030  ← Node http.createServer，跑在 VS Code 扩展宿主进程内
   │  协议转换（把 OpenAI 报文翻译成 VS Code LanguageModelChatMessage）
   ▼
vscode.lm.selectChatModels() → LanguageModel.sendRequest(messages, options, token)
   │
   ▼
VS Code 内置的 Copilot / Gemini / Ollama 扩展（各自已登录的账号）
```

**关键推论**：
- 它**不持有 Copilot token**、不直接访问 GitHub Copilot 的 HTTP 接口 ⇒ 凭据不落在插件手里，
  身份、席位、企业策略、模型白名单**全部继承当前 VS Code 登录的那个账号**。
- 因此**公司 GitHub Enterprise 天然可用**：插件根本不需要知道 GHE 的地址，
  VS Code 侧连的是 GHE，插件连的仍然是 VS Code。
- 反过来说：**插件没有 Copilot 就没有 Copilot**。VS Code 没开、没登录、Copilot 扩展没装 ⇒ 网关返回空模型列表。

## 2. 代码结构（`src/`，13 774 行 TS）

| 文件 | 行数 | 职责 | 自研是否需要 |
|---|---:|---|---|
| `CopilotApiGateway.ts` | 7 029 | **核心**：HTTP server、路由、协议适配、鉴权、限流、审计、统计 | 骨架需要，细节按需 |
| `CopilotPanel.ts` | 3 580 | Webview 面板：dashboard / 聊天 / 请求历史 UI | **不需要**（除非要 UI） |
| `extension.ts` | 720 | 激活、命令注册、配置读取、生命周期 | 需要（简化版约 150 行） |
| `services/AuditService.ts` | 354 | 审计日志（落盘 + 保留天数 + 脱敏） | 建议保留 |
| `services/TelemetryService.ts` | 381 | 遥测 | 不需要 |
| `services/PerfMetrics.ts` | 218 | 性能指标 | 不需要 |
| `services/VSCodeToolProvider.ts` | 195 | 聚合 VS Code 原生工具 + MCP 工具到 `/v1/tools` | 可选 |
| `services/ExtensionHostProfiler.ts` | 96 | 扩展宿主 CPU 剖析 | 不需要 |
| `McpService.ts` | 182 | 作为 **MCP client** 连接外部 MCP server | 不需要 |
| `toolFilter.ts` | 121 | 工具 include/exclude glob 过滤 | 可选 |
| `anthropicToolPairs.ts` | 263 | Anthropic tool_use / tool_result 配对修复 | 做 Anthropic 协议时抄 |
| `compatibility.ts` | 141 | 模型名兼容映射 | 可选 |
| `commands/createDesktopShortcut.ts` | 42 | 桌面快捷方式 | 不需要 |

**结论：真正必须自己写的只有「HTTP server + 路由 + 协议适配 + 调用 VS Code LM」这四块，
大约 800–1500 行 TS 就够做一个内部基线。**

## 3. 路由清单（从 `url.pathname` 分支反推，`src/CopilotApiGateway.ts:1904-2512`）

| 类别 | 端点 | 说明 |
|---|---|---|
| 元信息 | `GET /`、`GET /health`、`GET /openapi.json`、`GET /docs` | `/` 直接返回 `models: '/v1/models'` |
| 模型 | `GET /v1/models`、`GET /v1/models/{id}` | 数据来自 `vscode.lm.selectChatModels()` |
| OpenAI | `POST /v1/chat/completions`、`POST /v1/completions` | 支持流式 SSE |
| Anthropic | `POST /v1/messages`、`POST /v1/messages/count_tokens` | Messages API 原生格式 |
| OpenAI Responses | `POST /v1/responses`、`GET|DELETE /v1/responses/{id}` | |
| Gemini | `POST /v1beta/models/{model}:generateContent`、`:streamGenerateContent` | |
| Llama | `POST /llama/v1/chat/completions` | 兼容本地 Llama 端点形态 |
| 工具 | `GET /v1/tools`、`POST /v1/tools/call` | 列出并调用 VS Code 原生 / MCP 工具 |
| MCP | `GET /v1/mcp/servers`、`POST /v1/mcp/servers/refresh` | 插件作为 MCP client 的视角 |
| 计数 | `POST /v1/tokenize`、`POST /v1/count_tokens` | |
| 统计 | `GET /v1/usage` | 按端点统计请求数 |
| Realtime (WS) | `/v1/realtime`、`/anthropic/v1/realtime`、`/google/v1/realtime`、`/llama/v1/realtime` | 默认关闭 |
| 占位 | `POST /v1/embeddings`、`/v1/images*`、`/v1/audio*` | 返回未实现提示 |

未命中 ⇒ `404 { "No route for {METHOD} {path}" }`。

## 4. 配置项（`contributes.configuration`，全部 `githubCopilotApi.*` 前缀）

关键默认值（`package.json` 实测）：

| 配置 | 默认 | 备注 |
|---|---|---|
| `server.enabled` | **false** | **默认不开**，需手动开启 |
| `server.host` / `server.port` | `127.0.0.1` / `3030` | 本机回环 |
| `server.apiKey` | 空 | 空 = 不鉴权；设了则要求 `Authorization: Bearer` |
| `server.defaultModel` | `gpt-4o-copilot` | OpenAI 兼容端点的默认模型名 |
| `server.rateLimitPerMinute` | 60 | 0 = 关闭 |
| `server.maxConcurrentRequests` | 4 | |
| `server.maxConnectionsPerIp` | 10 | |
| `server.requestTimeoutSeconds` | 180 | |
| `server.maxPayloadSizeMb` | 1 | |
| `server.allowedHosts` / `allowedOrigins` | 空 | 精确匹配白名单，防 DNS rebinding / 浏览器跨域 |
| `server.ipAllowlist` | 空 | 支持 IP / CIDR |
| `server.enableHttps` / `tlsCertPath` / `tlsKeyPath` | false / 空 / 空 | 可自签 TLS |
| `server.enableWebSocket` | false | realtime 默认关闭 |
| `audit.retentionDays` / `audit.logRequestBodies` | 30 / false | 审计日志留存 |
| `tools.include/exclude/maxTools` | 空 / 空 / 128 | 工具暴露过滤（VS Code 上限 128） |

> 注意：**默认 `enabled=false`**。用户说「已经装好、能暴露 3030」，说明已经手动开过这个开关。

## 5. 安全模型（照抄价值最高的部分）

请求进入顺序（`CopilotApiGateway.ts:1640-1981`）：

1. **Host 校验**（WS 与 HTTP 各一道）→ 不在 `allowedHosts` 白名单 ⇒ 403
   （防 DNS rebinding：浏览器能解析到 127.0.0.1 就能打你的本地服务）
2. **Origin 校验** ⇒ 403（防网页跨域偷打）
3. **API Key 校验**（若配置了）⇒ 401，`/health` 除外
4. **客户端 IP 白名单** ⇒ 403
5. **限流**（per-minute）⇒ 429，并记 telemetry
6. **单 IP 连接数** ⇒ 429
7. **payload 大小 / 超时** ⇒ 413 / 超时
8. 记审计 + 统计（按端点聚合）

这套东西**非常值得内部基线原样继承**——它把「本地 HTTP 服务最容易被攻击的四个面」（Host/Origin rebinding、无鉴权、无限流、连接耗尽）都堵上了。

## 6. 调用 VS Code LM 的关键调用点（自研时照抄）

```ts
const models = await vscode.lm.selectChatModels();          // 发现可用模型
const model = pick(models, m => m.id === requestedId);
const response = await model.sendRequest(lmMessages, options, cts.token);
// 流式：options = { stream: true }，逐块读 response.text / response.stream
```

- 工具：`vscode.lm.tools`（VS Code 原生工具）＋ `vscode.lm.invokeTool(name, input)`。
- `cts.token` = `CancellationTokenSource`：把**客户端断开**映射成 `token.cancel()`，避免请求泄漏。
- 该插件还会**猴补 `vscode.lm.selectChatModels`**（`:609-664`）用于自检/模拟，属实验性技巧，自研不必学。
- ⚠️ **consent 门槛（自研必踩）**：Copilot 模型需要用户同意，官方以授权对话框实现，
  并明确要求 `selectChatModels` 应在**用户触发的动作**里调用
  ⇒ 网关的「Start」必须做成显式命令，不能在 `activate` 时静默拉起。
- 只想拿 Copilot 的模型可以加过滤：`selectChatModels({ vendor: 'copilot' })` ——
  VS Code 内核自带的 `copilot` 扩展注册了 vendor 为 `copilot` 的 provider，
  GHE 托管环境下 auth provider 会自动切成 `github-enterprise`（**公司 GHE 无需额外适配**）。

## 7. 这个插件的「副产品」：它其实也是 MCP 的两端

- **作为 MCP client**：`McpService.ts` + `githubCopilotApi.mcp.servers` ⇒ 插件能连外部 MCP server，
  并把它们的工具混进 `/v1/tools` 一起交给模型。
- **它自己不是 MCP server**。想用 MCP 协议让 pi / OpenCode 调 VS Code，
  正确做法是**另写一个 MCP server**（暴露 VS Code 的文件/终端/诊断能力），
  然后 pi `--url` 或 OpenCode `type:"remote"` 接。**方向别搞反。**

## 8. 值得注意的取舍与局限

1. **代码量偏大**：单文件 7k 行 + 3.5k 行 UI，自研时**不要照抄规模**。
2. **绑死 VS Code**：没有 VS Code 就没有服务 ⇒ CI / 定时任务 / 无头环境不可用。
3. **模型名不统一**：对外暴露的是 VS Code 的模型 id（如 `gpt-4o-copilot`、gpt-5.x 系），
   换模型要客户端跟着改，兼容性靠 `compatibility.ts` 兜。
4. **配额/计费归属 Copilot 侧**：网关只是转发，不解决「一个 seat 被 N 个工具共享」的问题；
   公司 Copilot 席位策略（是否允许 programmatic access）才是真正的约束点。
5. **审计在本地**：`AuditService` 落本地文件，公司若要求集中审计需自行上报。
6. **受 VS Code API 演进牵制**：`vscode.lm` 本身是 stable API，但周围的 provider 机制变化很快
   （1.106 → 1.121 几个版本就换了一轮 provider / endpoint 支持）⇒ 升级 VS Code 后必须回归。
7. **协议覆盖 ≠ 语义完整**：VS Code 的 LM API 只给「消息 + 工具调用 + token 计数」，
   没有 logprobs、prompt cache 统计、通用 embedding、批处理等；
   外面的 OpenAI/Anthropic 形状只能做「最接近可用」的映射。
