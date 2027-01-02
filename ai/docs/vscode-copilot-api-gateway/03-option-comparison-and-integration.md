# 03 · 方案对比、消费端接入与风险清单

## 1. 先把「需求」拆清楚

用户原话里其实混了**两个不同需求**，方案差别很大：

| # | 需求 | 本质 |
|---|---|---|
| **N1** | 让 pi / OpenCode 这类外部工具**用上公司的 Copilot** | 只需要一个「Copilot 的 OpenAI 兼容端点」 |
| **N2** | 让外部工具**共享 VS Code 这个身份 + 工作区上下文 + 内置工具** | 需要一个跑在 VS Code 里的中转层 |

**N1 有更简单的解法**（pi / OpenCode 原生支持 GitHub Copilot 且支持 GHE），
**N2 才必须走 VS Code 插件**。评估时先确认到底是哪个。

## 2. 候选方案对比

| 方案 | 做法 | 满足 N1 | 满足 N2 | 开发量 | 依赖 VS Code | 主要风险 |
|---|---|:--:|:--:|---|---|---|
| **A. 现成第三方插件** | 已装的 `github-copilot-api-vscode`，3030 端口 | ✅ | ✅ | 0 | 是 | 供应链 / 审计 / 版本漂移 / ToS |
| **B. 自研 VS Code 网关插件** | 公司自写扩展，`vscode.lm` → 本地 HTTP | ✅ | ✅ | 1.5–2 人周 | 是 | 维护成本、多窗口、宿主生命周期 |
| **C. 不依赖 VS Code 的本地代理** | 用 GitHub Copilot CLI / `@github/copilot` SDK 自起一个 OpenAI 兼容服务 | ✅ | ❌ | 3–5 天 | 否 | 依赖非公开 API，协议易变；凭据要自己管；ToS |
| **D. 消费端原生 provider** | pi `/login github-copilot`（可填 GHE 域名）；OpenCode `/connect` → GitHub Copilot → GitHub Enterprise | ✅ | ❌ | 0 | 否 | 无法共享 VS Code 身份与工作区；需各自授权 |
| **E. 公司统一 AI 网关** | LiteLLM / 自建网关统一暴露，公司侧管配额与审计 | ✅ | ❌ | 大（平台级） | 否 | 需要后端与运维体系 |
| **F. MCP 方向** | 另写 **MCP server** 把 VS Code 能力（文件/终端/诊断）暴露给 pi / OpenCode | ❌ | ✅（能力而非模型） | 2–4 天 | 是 | 只解决「工具」不解决「模型来源」 |
| **C2. Copilot CLI ACP server** | `copilot --acp --port 3000` 起 ACP server，另写 ACP client 驱动 | ✅（agent 级） | ❌ | 2–5 天（写 client） | 否 | CLI 专有闭源；ACP 是 agent 协议不是 chat 协议；**pi 不支持 ACP** |
| **G. VS Code 作 Agent Host（AHP）** | VS Code ≥1.121 的 Agent Host Protocol（MIT，JSON-RPC / WebSocket） | ❌ | ✅（agent 级） | 5–10 天 | 是 | 协议年轻（1.1.0）；Local harness 将于 2027-02 移除 |
| **H. 反向：VS Code 消费我们的端点** | VS Code 1.121 “Custom Endpoint” provider（`chatLanguageModels.json`） | — | — | 数小时 | 是 | 方向相反；但可用来闭环验证 |
| **C3. 社区 Copilot→OpenAI 代理** | coxy / copilot2api / copilot-proxy 等，用 PAT 直连 `api.githubcopilot.com` | ✅ | ❌ | 0 | 否 | **ToS 风险最高**：绕开 VS Code consent、不在 CLI 许可范围 |

### 关键判断

- **D 是最低成本的 N1 解法**：pi 与 OpenCode 都内置 GitHub Copilot provider 且都支持 GitHub Enterprise
  （pi `/login github-copilot` 会问 GHE 域名；OpenCode `/connect` 里可填 deployment URL）。
  **如果目标只是「用上公司 Copilot」，先试 D，别写代码。**
- **A/B 是 N2 的唯一解**（VS Code 语言模型 API 只有在 VS Code 里才能调）。
- **C 是「既要 Copilot 又不要 VS Code」的解法**，技术上可行，但把「凭据自己管 + 非公开 API」两个风险接了过来。
- **F 与 A/B 互补**：模型走网关，工具走 MCP，别混。
- **H 是「反向」用法**：让 VS Code 去消费我们自建的 Copilot 代理，几小时就能验证端点是否合规可用。

### 2.1 消费端能力矩阵（决定「谁调谁」）

| 消费端 | OpenAI 兼容 base URL | Anthropic 兼容 base URL | MCP stdio | MCP HTTP | ACP |
|---|---|---|---|---|---|
| OpenCode | ✅ `settings.baseURL` | ✅ 覆盖 `anthropic` 的 baseURL | ✅ | ✅ | ✅ 作为 **agent**（`opencode acp`） |
| pi | ✅ `api: "openai-completions"` | ✅ `api: "anthropic-messages"` | ✅ | ✅ streamable HTTP | ❌ |
| Continue CLI | ✅ `apiBase` | ✅ | ✅ | ✅ | ❌（无证据） |
| aider | ✅ `OPENAI_API_BASE` | ✅ `ANTHROPIC_API_BASE` | ❌ | ❌ | ❌ |

> 两条硬约束：**aider 只能吃裸 chat 端点**（既无 MCP 也无 ACP）；
> **pi 不支持 ACP**，所以走 Copilot CLI ACP 路线（方案 C2）时 pi 必须额外写适配层。

### 方案 C 补充：GitHub Copilot CLI / 官方 SDK（2026-12 核实）

> ⚠️ 关键事实：**GitHub Copilot CLI 是专有许可、闭源**（GitHub 只发布二进制与 SDK，
> 许可禁止修改并要求遵守 GitHub/Microsoft 服务条款）。这一点直接决定它能不能进公司基线。

- npm 包：`@github/copilot`（CLI 分发，latest 1.0.129，**专有许可**）、
  `@github/copilot-sdk`（1.0.34，**MIT**，TypeScript SDK，通过 JSON-RPC 控制 CLI）、
  `@microsoft/copilot-sdk`（2.0.16，MIT，含各平台 runtime 包）。
- **本地 server 模式**：`copilot --acp --port 3000` 起一个 **ACP（Agent Client Protocol）server**
  （NDJSON over socket，默认只绑 127.0.0.1）；`copilot --acp --stdio` 走 stdio。
  ⚠️ **ACP 是 agent 协议，不是 chat-completions 协议**：拿到的是一个自带工具的 agent，
  不是可以自由 prompt 的裸模型 —— 与 pi / OpenCode 期望的「模型端点」不是一回事。
- **GHE 支持**：`copilot login --host https://<ghe-domain>`（GHES 数据驻留），
  也可用 `COPILOT_GH_HOST` / `GH_HOST`；认证接受带 “Copilot Requests” 权限的 v2 PAT、
  Copilot-CLI-app OAuth token 与 `gh` app token（经典 `ghp_` 不支持）。
- **编程式调用**：`copilot -p "<prompt>"`、`--allow-tool=TOOL`、`--output-format=json`（JSONL）、
  `copilot workflow run --args … --result-file …`（有文档化退出码）。
- **云端 agent REST API**（public preview）：`POST /agents/repos/{owner}/{repo}/tasks`，
  需 user-to-server token（PAT / OAuth / GitHub App），**不支持 server-to-server token**；
  异步状态 `queued → in_progress → completed`。
- **反向用法**：Copilot CLI 也能当 OpenAI 兼容**客户端**（`COPILOT_PROVIDER_BASE_URL`、
  `COPILOT_PROVIDER_TYPE=openai`、`COPILOT_MODEL`），即「CLI 去调本地模型」。
- **待实测**：GHE 托管策略下 `--acp/--server/--stdio` 是否被管理员强制禁用；
  ToS 对 programmatic access 的表述；CLI 在无交互环境下的稳定性。

### 方案 C3 补充：社区现成的 Copilot→OpenAI 代理（仅作对比，不建议进公司基线）

| 项目 | 形态 | 备注 |
|---|---|---|
| `suhaibbinyounis/github-copilot-api-vscode` | VS Code 扩展 | 就是本插件 |
| `ryonakae/vscode-lm-proxy` | VS Code 扩展 | MIT，最后提交 2025-09-30 |
| `coxy-proxy/coxy` | Node | 用 PAT/Copilot token 直连 `api.githubcopilot.com` |
| `whtsky/copilot2api` | Go | 同上 |
| `rezrov/copilot-proxy` | Node | 基于 Copilot CLI SDK 做 OpenAI 兼容端点 |

> 这类**绕开 VS Code 的 consent 流程、也不在 Copilot CLI 许可范围内**，
> 是 ToS 风险最高的一档，只适合个人实验。

### 2.2 顺带核实：官方路线里没有「VS Code 内嵌模型」这个接口

- **GitHub Models 已下线**（2026-07-30 全部退役：playground、模型目录、推理 API、BYOK 均不可用），
  `models.github.ai` 这条路直接排除。
- GitHub/M365 官方给的「OpenAI 兼容端点」是 **Azure AI Foundry / Azure OpenAI** ——
  但那是**你自己的 key、自己的账单**，不是「VS Code 里内嵌的那个模型」。
- `code tunnel` 暴露的是**编辑器**不是模型；`code serve-web` 已从官方文档移除（2026 不可用）。
- VS Code 侧唯一「官方支持的让 VS Code 调外部模型」的方式是 1.121 的
  “Custom Endpoint” provider（方案 H）。

## 3. 推荐路线（三阶段）

```
阶段 0（0.5 天）  用现成插件 A 打通链路 + 同时试 D
                 └─ 目的：确认「外部工具到底缺什么」
                    如果 D 就够了 → 到此为止，别自研

阶段 1（1–2 人周）自研 B（精简版：/v1/models + /v1/chat/completions + /v1/messages + 安全闸门）
                 └─ 打成 .vsix 放内网仓库，锁版本，可签名

阶段 2（按需）    加 C（无 VS Code 场景）/ F（MCP 工具侧）/ E（团队级统一网关）
```

### 3.1 若决定自研：两周 spike 分解（可直接排期）

| 天 | 内容 | 验收 |
|---|---|---|
| D1–D3 | 参考 `ryonakae/vscode-lm-proxy`（MIT）做现代化，验证 `selectChatModels({vendor:'copilot'})` 能拿到模型、consent 框能过 | 在 **GHE 托管**的 VS Code 上跑通 |
| D4–D6 | 加工具调用（`LanguageModelTool`）、SSE 流式、`/v1/models`、只绑 loopback + 本地 bearer token | pi 与 OpenCode 端到端跑通 |
| D7–D9 | 加 MCP（stdio）模式，让 pi / Continue 不靠改 base URL 也能用 | pi / Continue 通过 MCP 拿到工具 |
| D10–D12 | 工程化：崩溃后自启、模型热切换、不落 secret 的请求日志、配额/错误映射 | 运维手册可写 |
| D13–D14 | 写 runbook：VS Code 必须开着、怎么重新授权、怎么轮换本地 token、VS Code 升级会坏什么 | 交付文档 |

> 兜底：如果法务否掉「代理编辑器里的 Copilot 会话」，
> 退到 **方案 C（Copilot CLI + 官方 SDK）** 或 **方案 F（自建本地模型服务）** ——
> 两者都比「把编辑器里的 Copilot 身份暴露给第三方 CLI」更容易在内部解释。

## 4. 消费端接入本机网关的具体配置

### 4.1 先用 curl 验证网关

```bash
curl -s http://127.0.0.1:3030/v1/models | jq '.data[].id'
curl -s http://127.0.0.1:3030/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"gpt-4o-copilot","messages":[{"role":"user","content":"ping"}]}'
```

> 若插件配了 `githubCopilotApi.server.apiKey`，所有请求都要带 `Authorization: Bearer <key>`。

### 4.2 pi（OpenAI 兼容形状）

写进 `~/.pi/agent/models.json`（或项目 `.pi/models.json`）：

```json
{
  "$schema": "https://pi.dev/schemas/models.schema.json",
  "providers": {
    "copilot-gateway": {
      "baseUrl": "http://127.0.0.1:3030/v1",
      "api": "openai-completions",
      "apiKey": "$COPILOT_GATEWAY_KEY",
      "models": [
        { "id": "gpt-4o-copilot" }
      ]
    }
  }
}
```

- `apiKey` 支持 `$NAME` / `${NAME}` 环境变量插值，也支持字面量或 `!command`。
- 开了 `/model` 即会重载该文件。
- 若想走 Anthropic 形状：把 `"api": "anthropic-messages"` 并把 baseUrl 指向 `http://127.0.0.1:3030`
  （Anthropic 形状的路径是 `/v1/messages`）。
- 完整片段见同目录 `templates/pi-models.json`（Anthropic 形状见 `templates/pi-models-anthropic.json`）。

### 4.3 OpenCode（自定义 provider）

`opencode.jsonc`：

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "copilot-gateway": {
      "npm": "@opencode-ai/plugin",
      "options": {
        "baseURL": "http://127.0.0.1:3030/v1"
      },
      "models": {
        "gpt-4o-copilot": { "name": "Copilot via VS Code gateway" }
      }
    }
  }
}
```

- 若不想写死模型，可用 `discovery`：`"discovery": { "format": "openai", "path": "/models" }`，
  OpenCode 会定期拉 `/v1/models`（约 10 分钟刷新）自动发现模型。
- OpenCode 内置 GitHub Copilot provider 时，`/connect` → GitHub Copilot → 选 **GitHub Enterprise**
  并填公司 deployment URL / 域名即可（这属于方案 D，不需要网关）。
- 完整片段见同目录 `templates/opencode.jsonc`（自动发现模型版见 `templates/opencode-discovery.jsonc`）。

### 4.4 想让 pi / OpenCode 用上 VS Code 的「工具」而不是「模型」

那不是这个插件的能力，要另写 **MCP server**：

- pi：`pi mcp add vscode --url http://127.0.0.1:PORT/mcp --bearer-token-env-var VSCODE_MCP_TOKEN`
  （pi 支持 stdio 与 streamable HTTP；改完 `/reload`）
- OpenCode：`opencode mcp add vscode --url https://host/mcp --header 'K=V'`，
  配置里 `"type": "remote"`（streamable HTTP）或 `"type": "local"`（stdio）

## 5. 风险与合规清单（**建议在钉钉文档里同步给法务/安全**）

| 风险 | 说明 | 建议 |
|---|---|---|
| **服务条款（ToS）** | 把 Copilot 能力以「programmatic / 非交互方式」提供给第三方工具，属于灰色区 | 需法务确认；A/B 都涉及（官方 Language Model API 面向扩展授权，比 C 风险低） |
| **席位与配额** | 一个 Copilot seat 被多个工具共享使用，是否违反公司策略 | 与 GitHub 管理员/内部 IT 确认配额与并发策略 |
| **数据流向** | 代码经 VS Code → Copilot 后端（公司 GHE）→ 回到本地工具 | 按公司数据分级确认「哪些仓库允许交给 Copilot」 |
| **本地端口暴露** | 3030 无鉴权时，同机任意进程/容器可访问；改 host 到 0.0.0.0 则全网可访问 | **必须**：绑 127.0.0.1 + 设 API Key + Host 白名单；禁止对外监听 |
| **提示注入 / 工具误用** | 外部 agent 通过模型可间接触发 VS Code 工具 | MVP 不暴露 `/v1/tools`；或严格过滤 |
| **供应链** | 第三方扩展拿到「你的 Copilot 身份」的全部能力 | 长期基线用自研 B，或锁定扩展版本 + 内网分发 |
| **审计** | 请求日志默认在本机；是否记录 prompt 内容需明确 | 内部基线默认 `logRequestBodies=false`，必要时上报 |
| **许可与条款（补充）** | Copilot CLI 是**专有闭源许可**（禁止修改，须遵守 GitHub/Microsoft 条款）；Language Model API 文档另指向一份 private-preview 的 Copilot 扩展开发政策 | 法务确认；**不要在内部文档里转发那份 private-preview 链接** |
| **企业托管策略** | GHE 管理员可强制禁用 `--server` / `--stdio` / `--ahp-host` 等 flag，也能限制可用模型与 MCP 白名单 | **必须在 GHE 托管租户里实测**，不要拿 github.com 代替 |
| **配额与 premium request** | 外部 CLI 的高频调用消耗的是编辑器那份 Copilot 配额，可能触发滥用检测 | 限流 + 并发上限；与 GitHub 管理员确认每 seat 并发策略 |

## 6. 还需要公司/团队确认的问题

1. 公司 Copilot 条款是否允许「programmatic access / 被外部 agent 调用」？
2. 是否有统一的 AI 网关（方案 E）可以承接，而不是让每个开发机各起一个 3030？
3. 是否已有统一的 VS Code 扩展分发/签名流程（内网 .vsix 仓库）？
4. 需要暴露哪些能力给外部工具：仅模型，还是也包括 VS Code 内置工具与工作区上下文（N2）？
5. 审计要求：是否需要记录每次调用的用户、项目、模型与用量？

## 7. 结论

- **可行性：成立。** 「通过 VS Code 暴露本地服务给 pi / OpenCode」在技术上没有障碍，
  现成插件已经证明；自研版本工作量约 1.5–2 人周。
- **必要性：存疑。** 若需求只是 N1，pi / OpenCode 原生的 GitHub Copilot provider
  （均支持 GitHub Enterprise）已经够用，**零开发**。
- **建议**：先做阶段 0（半天，用现成插件 + 原生 provider 各试一遍），
  拿到「外部工具到底缺什么」的答案后再决定要不要自研。
