# VS Code ↔ Copilot 本地网关：可行性评估

> **调研目标**：评估「能否自己写一个简单的 API，通过 VS Code 暴露本地服务，让 OpenCode / pi 这类外部 Agent 工具调用」，
> 以及「如果没有现成插件，能否基于 VS Code 写一个类似的工具」。
> **状态**：01–03 为可行性评估；2027-01-02 已在 `self-hosted/` 落地自研精简插件实现
> （opencode 已在公司内部经第三方插件跑通，现做可控替代）。自研版已过假模型单测，
> 并于 2027-01-02 在已登录企业 Copilot 的 VS Code 里用**真实企业模型**完成联调验证：
> 鉴权、chat completions、tool calling（含工具结果回填的完整闭环）、SSE 流式、
> Anthropic `/v1/messages` 形状均通过，详见 [`self-hosted/test.md`](self-hosted/test.md)。
> 尚未完成：opencode / pi 端到端接入、以及 `/v1/responses`、Gemini 形状端点（第三方插件有、自研版暂无）。

## 参考链接（可直接复制到钉钉文档）

| # | 名称 | 链接 |
|---|---|---|
| 1 | GitHub 仓库：suhaibbinyounis/github-copilot-api-vscode | https://github.com/suhaibbinyounis/github-copilot-api-vscode |
| 2 | VS Code Marketplace：GitHub Copilot API Gateway | https://marketplace.visualstudio.com/items?itemName=SuhaibBinYounis.github-copilot-api-vscode |

补充参考（消费端接入方式，见 03）：
- OpenCode Providers 文档（内置 GitHub Copilot / 自定义 provider）：https://opencode.ai/docs/providers
- OpenCode MCP Servers 文档（local=stdio / remote=streamable HTTP）：https://opencode.ai/docs/mcp-servers
- pi（本地 agent harness）文档目录：`~/.local/lib/node_modules/@earendil-works/pi-coding-agent/docs/`
  （`providers.md` / `subscriptions.md` / `models.md` / `mcp.md` / `custom-provider.md`）
- 另一个更贴近自研目标的参考实现（MIT，体量小）：https://github.com/ryonakae/vscode-lm-proxy
- VS Code Language Model API 官方指南（consent 机制、工具调用）：https://code.visualstudio.com/api/extension-guides/language-model

## 一句话结论

**技术上完全可行，而且实现难度不高；但更值得先问的是「要不要走 VS Code 这条路」**——
pi 与 OpenCode **都原生内置了 GitHub Copilot provider 且支持 GitHub Enterprise**，
「让外部工具用上公司 Copilot」这个诉求本身不需要 VS Code 中转。
VS Code 网关真正不可替代的价值在于：复用 VS Code 会话里已登录的 Copilot 身份与公司策略、
把 VS Code 的工作区上下文暴露给外部 agent、以及对外只暴露一个受控的本地端点。

## 文档地图

| 文件 | 内容 |
|---|---|
| [01-plugin-anatomy.md](01-plugin-anatomy.md) | 逐层拆解 `github-copilot-api-vscode`：它到底做了什么（VS Code Language Model API → 本地 HTTP 网关）、接口清单、安全模型、代码规模、哪些部分可以照着抄 |
| [02-self-build-feasibility.md](02-self-build-feasibility.md) | 自研 VS Code 网关插件的可行性：需要哪些 VS Code API、MVP 边界、坑（扩展宿主生命周期、headless 不可能、工具调用闭环、SSE）、工作量估算 |
| [03-option-comparison-and-integration.md](03-option-comparison-and-integration.md) | 10 条候选路径对比表 + 消费端能力矩阵 + 推荐路线与两周 spike 排期 + pi / OpenCode 接入配置片段 + 风险与合规清单 |
| `templates/` | 可直接粘贴的配置片段：`pi-models.json`（OpenAI 形状）、`pi-models-anthropic.json`、`opencode.jsonc`、`opencode-discovery.jsonc`、`vscode-settings.json`（网关侧设置） |
| [`self-hosted/`](self-hosted/README.md) | **已落地的自研替代**：精简 VS Code 插件（`extension/`，OpenAI 兼容端点 + 流式 + tool calling + SecretStorage 鉴权）+ Go/Rust 为何做不到的分析 + 与旧插件并行验证再切换的迁移步骤 |

## 关键事实速查

- 该插件**不直接调 Copilot 的 HTTP 接口、不持有 token**，而是用 VS Code 官方 Language Model API
  （`vscode.lm.selectChatModels()` → `LanguageModel.sendRequest()`），
  所以它天然继承「当前 VS Code 登录的那个 Copilot 账号 / 企业策略」，也天然支持公司 GHE。
- HTTP 服务跑在 **VS Code 扩展宿主进程内**（Node `http.createServer`），默认 `127.0.0.1:3030`。
  ⇒ VS Code 不运行，端口就不存在。
- 协议面很全：OpenAI `/v1/chat/completions`、Anthropic `/v1/messages`、OpenAI Responses `/v1/responses`、
  Gemini `/v1beta/models/{model}:generateContent`、`/v1/models`、`/v1/usage`、`/v1/tools`、`/v1/tokenize` 等，流式走 SSE。
- 安全面：默认只绑本机；可选 Bearer API Key；Host / Origin 白名单；IP 白名单；限流（默认 60 rpm）；
  最大并发 4；请求超时 180s；payload 上限 1MB；可选自签 HTTPS。
- 规模不小：`src/` 约 13.3k 行，核心 `CopilotApiGateway.ts` 单文件 7k 行 —— 但其中 **70% 是「协议适配 + 工具聚合 + 面板 UI」**，
  自研 MVP 只需其中的骨架（见 02）。
- **VS Code 自己不提供本地 API**：逐条核过 1.95 → 1.148 的 release notes，没有任何
  「Copilot 本地 OpenAI 兼容端点」的官方特性；VS Code 里的 OpenAI 兼容能力全是**反向**的
  （1.121 的 “Custom Endpoint” provider 让 VS Code 去消费你的端点）。
  ⇒ 想让 VS Code **提供**模型，只能自己写扩展。
- **Copilot 已进 VS Code 内核**（内置 `copilot` 扩展注册 vendor `copilot` 的 provider），
  第三方扩展用 `selectChatModels({ vendor: 'copilot' })` 直接拿到模型；
  GHE 托管环境下 auth provider 自动切 `github-enterprise` ⇒ **公司 GHE 无需额外适配**。
- **取模型会弹用户同意框**（consent）：官方要求 `selectChatModels` 在**用户触发的动作**里调用，
  所以网关必须做成显式命令启动，不能一激活就静默拉起。
- **Copilot CLI 是专有闭源许可**（`@github/copilot`；SDK `@github/copilot-sdk` / `@microsoft/copilot-sdk` 是 MIT），
  且它起的是 **ACP agent 协议**（`copilot --acp --port 3000`），不是 chat-completions —— pi 不支持 ACP。
- **GitHub Models 已于 2026-07-30 全部退役**，`models.github.ai` 这条路不存在。

## 给决策者的一句话

如果目标只是「让 pi / OpenCode 用上公司的 Copilot」→ **先试原生 provider**（10 分钟，零开发）。
如果目标是「让外部 Agent 共享 VS Code 这个身份 + 工作区上下文，并且由公司统一管控」→ **自研一个精简版网关插件**（约 1–2 人周 MVP）。
现成第三方插件可作为**验证阶段的临时基线**，但不建议长期作为公司基线（供应链 + 审计 + 版本漂移）。
