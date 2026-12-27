# 02 · 自建可行性：基于 VS Code 写一个自己的网关插件

> 回答用户原问题：「**如果这个插件没有，我们自己能不能基于 VS Code 写一个类似的工具？**」
> 答案：**能，而且不难**。难点不在代码，在边界条件和公司策略。

## 1. 需要用到的 VS Code 能力（全部是官方稳定 API）

| 能力 | API | 备注 |
|---|---|---|
| 发现模型 | `vscode.lm.selectChatModels()` | 返回 `LanguageModelChat`[]，含 id / vendor / family / maxInputTokens |
| 发请求 | `model.sendRequest(messages, options, token)` | `options` 可带 `modelOptions`、`tools`、`toolChoice`、`justification` |
| 流式 | `sendRequest(..., {stream:true})` → `response.text` 是 AsyncIterable | 需要自己转成 SSE |
| 原生工具 | `vscode.lm.tools` / `vscode.lm.invokeTool(name, input)` | VS Code 自己的工具（读文件、搜索等） |
| 取消 | `CancellationTokenSource` | 客户端断开时 `cancel()` |
| 生命周期 | `activate(context)` / `deactivate()` | `context.subscriptions` 里 `server.close()` |
| 文件/工作区 | `vscode.workspace.fs`、`vscode.workspace.workspaceFolders` | 做工作区上下文注入 |
| Node 能力 | 扩展宿主是 Node 进程 | 可以直接 `import http from 'node:http'` 起服务 |

> VS Code 版本要求：该插件用 `engines.vscode = ^1.95.0`。
> Language Model API 从 1.90 起逐步稳定，工具调用与流式在 1.95+ 相对完整 —— 自研时**建议直接要求 `^1.95.0` 或更高**。

### 1.1 三个必须先知道的前提（2026-12 核实）

1. **VS Code 自己不提供本地 API。** 逐条扫过 1.95 → 1.148 的 release notes，
   没有任何「Copilot 本地 OpenAI 兼容端点」的官方特性；VS Code 里的 OpenAI 兼容能力
   全是**反向**的（VS Code 去消费你的端点，见 VS Code 1.121 的 “Custom Endpoint” provider，
   写 `chatLanguageModels.json`）。→ 想让 VS Code **提供**模型，只能自己写扩展。
2. **Copilot 已经进了 VS Code 内核。** 内核自带的 `copilot` 扩展（copilot-chat 0.80.0）
   注册了 vendor 为 `copilot` 的 Language Model provider，第三方扩展用
   `vscode.lm.selectChatModels({ vendor: 'copilot' })` 就能拿到 Copilot 模型；
   在 GHE 托管环境下 auth provider id 会自动切成 `github-enterprise`，
   **公司 GHE 不需要额外适配**。
3. **取模型会弹用户同意（consent）框。** 官方文档明确：Copilot 模型需要用户同意，
   同意以授权对话框实现，因此 `selectChatModels` **应当在一个用户触发的动作里调用**
   （例如命令面板的 “Start Gateway”）。自研扩展不能一激活就静默拉起。

### 1.2 现成可参考的实现

| 项目 | 许可 | 说明 |
|---|---|---|
| `suhaibbinyounis/github-copilot-api-vscode` | MIT | 就是本插件：功能最全，但 src 合计 ~13.7k 行，UI 占大头 |
| `ryonakae/vscode-lm-proxy` | MIT | **更贴近自研目标**：纯 `vscode.lm` → OpenAI/Anthropic HTTP，体量小；但 2025-09-30 后无提交，可能跟不上当前 API |

> 两者都是 MIT，可以合法参考（保留 LICENSE 与版权声明、注明修改）；
> 但**不要直接 fork 7k 行巨石**。

## 2. 最小骨架（自研版，约 150 行）

```ts
// extension.ts（自研精简版，借鉴 CopilotApiGateway.ts 的结构）
import * as vscode from 'vscode';
import http from 'node:http';

const CFG = vscode.workspace.getConfiguration('corpCopilotGateway');
let server: http.Server | undefined;

export async function activate(ctx: vscode.ExtensionContext) {
  if (!CFG.get<boolean>('server.enabled')) return;

  server = http.createServer(async (req, res) => {
    // ① 安全闸门（照抄现成插件的顺序）
    if (!hostAllowed(req.headers.host)) return end(res, 403, { error: 'host not allowed' });
    if (!originAllowed(req.headers.origin)) return end(res, 403, { error: 'origin not allowed' });
    const key = CFG.get<string>('server.apiKey');
    if (key && req.headers.authorization !== `Bearer ${key}`) {
      return end(res, 401, { error: 'invalid api key' });
    }

    // ② 路由
    if (req.method === 'GET' && req.url === '/v1/models') {
      const models = await vscode.lm.selectChatModels();
      return end(res, 200, {
        object: 'list',
        data: models.map(m => ({ id: m.id, object: 'model', owned_by: m.vendor })),
      });
    }

    if (req.method === 'POST' && req.url === '/v1/chat/completions') {
      const body = await readJson(req);
      const models = await vscode.lm.selectChatModels();
      const model = models.find(m => m.id === body.model)
        ?? models.find(m => m.family === 'gpt')
        ?? models[0];
      if (!model) return end(res, 503, { error: 'no model available (is Copilot logged in?)' });

      // ③ 协议翻译：OpenAI messages -> vscode LanguageModelChatMessage
      const cts = new vscode.CancellationTokenSource();
      req.on('close', () => cts.cancel());          // 客户端断开 -> 取消上游
      const lmMessages = body.messages.map(toLmMessage);

      const resp = await model.sendRequest(lmMessages, {}, cts.token);
      const text = await resp.text;

      // ④ 协议翻译：回到 OpenAI 形状
      return end(res, 200, {
        id: 'chatcmpl-' + randomUUID(),
        object: 'chat.completion',
        created: Math.floor(Date.now() / 1000),
        model: model.id,
        choices: [{ index: 0, message: { role: 'assistant', content: text }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 0, completion_tokens: 0, total_tokens: 0 },
      });
    }

    return end(res, 404, { error: `No route for ${req.method} ${req.url}` });
  });

  await new Promise<void>(r => server!.listen(CFG.get('server.port'), CFG.get('server.host'), r));
  ctx.subscriptions.push(new vscode.Disposable(() => server?.close()));
}
export function deactivate() { server?.close(); }
```

**这段代码已经能覆盖绝大多数场景**（非流式、单轮对话）。
流式（`stream:true`）需要额外把 `response.text` 的异步迭代器转成
`text/event-stream` 的 `data: {...}\n\n` 帧，约 +80 行。

## 3. MVP 边界建议（内部基线只做这些）

**做**：
- `GET /v1/models`（带缓存，30s）
- `POST /v1/chat/completions`（非流式 + 流式）
- `POST /v1/messages`（Anthropic 形状）—— 因为 pi 的 `anthropic-messages` api 类型和
  部分 Claude Code 兼容工具需要它
- Bearer Key + Host/Origin 白名单 + 限流 + 审计日志
- 一个命令：`Copilot Gateway: Start / Stop / Status`

**不做**（除非有人提需求）：
- WebView 面板 / dashboard（现成插件的 3.5k 行 UI，自研纯浪费）
- Realtime WebSocket
- Gemini / Llama / Responses 三套协议（先 OpenAI + Anthropic 两套）
- 工具聚合 `/v1/tools`（先不做；外部 agent 自己有工具）
- MCP client 聚合
- 遥测、性能剖析

## 4. 真正会踩的坑

| 坑 | 现象 | 应对 |
|---|---|---|
| **扩展宿主生命周期** | 关掉 VS Code 窗口 ⇒ 端口消失；扩展崩溃/更新 ⇒ 连接断 | 客户端必须做**重连 + 健康检查**（`GET /health`）；别假设 7×24 |
| **无法 headless** | VS Code 没有无界面常驻模式，CI / 服务器上跑不了 | 若需要 7×24，走 03 文档里的方案 C（不依赖 VS Code） |
| **模型 id 不稳定** | VS Code 暴露的 id 随版本变（`gpt-4o-copilot` 等），没有稳定契约 | 自定义模型别名映射（抄 `compatibility.ts`），对外暴露稳定名字 |
| **工具调用闭环** | 模型发起 tool_call ⇒ 你要把结果回灌给模型，构成多轮循环 | MVP 先**不支持 tools**，或只支持「一次性」工具调用 |
| **流式不是标准 SSE** | VS Code 的流是 AsyncIterable，要自己转帧 | 自己写转换器；注意 `data: [DONE]` 收尾 |
| **匿名/未登录** | VS Code 未登录 Copilot ⇒ `selectChatModels()` 返回空 | `/v1/models` 返回空数组 + 明确错误文案，客户端能识别 |
| **配额共享** | 一个 seat 被多个工具并发打 ⇒ 触发 Copilot 限流 | 限流 + 并发上限（4）照抄 |
| **扩展版本兼容** | Language Model API 在 1.90→1.95 间有变动 | `engines.vscode` 锁 `^1.95.0`+，并写清最低版本 |
| **多窗口** | 开多个 VS Code 窗口 ⇒ 多个扩展宿主 ⇒ **端口冲突** | 绑定失败要给出清晰提示；或只允许单实例监听 |
| **分发与信任** | 内网同事如何装？第三方扩展受 Marketplace 信任模型约束 | 打成 **.vsix 离线包**放内网仓库；公司自研扩展可签名，避免 Marketplace 审核 |
| **consent 弹窗** | 首次 `selectChatModels()` 弹授权对话框；非用户触发时机调用可能直接失败或卡住 | 启动网关做成显式命令（`Copilot Gateway: Start`），在命令里做模型发现 |
| **API 漂移** | 模型/provider 面变化很快（1.106 → 1.121 几个版本就换一轮 provider 机制） | 锁 `engines.vscode` 下限；保持代理层薄；每次 VS Code 升级回归一次 |

## 5. 工作量估算（单人）

| 阶段 | 内容 | 估时 |
|---|---|---|
| P0 验证 | 用现成插件打通 pi / OpenCode 调用链 | 0.5 天 |
| P1 骨架 | HTTP server + /v1/models + /v1/chat/completions（非流式）+ 安全闸门 | 2–3 天 |
| P2 协议 | 流式 SSE + Anthropic /v1/messages + 模型别名 | 2–3 天 |
| P3 工程化 | 打包 vsix、内网分发、审计日志、命令面板、文档 | 2–3 天 |
| P4 增强 | 工具调用、MCP server 侧、多窗口处理、指标 | 视需求 |
| **合计（MVP）** | | **约 1.5–2 人周** |

## 6. 与「直接用现成插件」的对比

| 维度 | 现成第三方插件 | 自研内部插件 |
|---|---|---|
| 上手速度 | 装完即用 | 需开发 + 内网分发 |
| 代码审计 | 外部 MIT 代码，审计成本高但可读 | 自有代码，审计容易 |
| 供应链风险 | 依赖 Marketplace 分发与作者 | 内部构建、可签名、可锁版本 |
| 功能广度 | 非常全（20+ 端点、UI、工具、MCP） | 需要什么做什么 |
| 跟随上游 | 作者更新即得 | 自己维护 |
| 与公司策略结合 | 难（配置项有限） | 容易（可加 seat 策略、审计上报、白名单） |

**建议**：把第三方插件当**验证阶段的基线**（P0），把自研当**目标态基线**（P1–P3）。
自研时**可以合法参考 MIT 代码**（保留 LICENSE 与版权声明、注明修改），但不要直接 fork 7k 行巨石。
