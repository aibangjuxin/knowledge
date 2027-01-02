# 本地 Copilot 网关 —— 真实模型联调测试记录

- **日期**：2027-01-02
- **环境**：macOS；VS Code 已登录企业 Copilot 账号；扩展宿主进程内跑 HTTP 服务
- **被测对象**：**自研插件** `vscode-local-copilot-gateway` **v0.2.0**（工作区版本，已打包 `vscode-local-copilot-gateway-0.2.0.vsix`）
- **监听地址**：`127.0.0.1:3030`（插件默认端口）；**3031 未监听**（当前没有并行跑的旧插件实例）
- **目的**：用真实企业 Copilot 模型验证「本地网关 → VS Code Language Model API → 企业模型」整条链路

> 本文所有 key 均已脱敏为 `"your key"`。测试所用的是一把临时本地 key，
> 只存在于当时的 shell 环境变量与终端历史里，未写入仓库。

---

## 0. 先确认「3030 上跑的是谁」

一开始的怀疑是：3030 上跑的是旧第三方插件（`github-copilot-api-vscode`），
自研插件还没验证过。**实测结论相反：3030 上跑的就是自研插件。**

判定依据（`/v1/status`）：

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/status -H "x-api-key: $API_KEY"
{"status":"ok","service":"local-copilot-gateway","version":"0.2.0","host":"127.0.0.1","port":3030,"vendor":"copilot","models":["gpt-4o-mini","auto","copilot-utility-small","copilot-utility","copilot-dictation-cleanup-nano","copilot-dictation-cleanup-luna","gpt-5.6-luna"],"stats":{"requests":7,"errors":0,"toolCalls":3,"promptTokens":0,"completionTokens":0,"totalLatencyMs":6324,"byModel":{"gpt-4o-mini":{"requests":7,"errors":0,"toolCalls":3}},"byEndpoint":{"/v1/chat/completions":6,"/v1/messages":1},"lastRequestAt":"2027-01-02T03:56:07.628Z","lastModel":"gpt-4o-mini","activeRequests":0,"uptimeSeconds":238,"avgLatencyMs":903}}
```

四个独立证据互相印证：

| 证据 | 值 | 说明 |
|:---|:---|:---|
| `service` | `"local-copilot-gateway"` | 服务名就是本项目名，不是第三方插件 |
| `version` | `"0.2.0"` | 与仓库 `extension/package.json` 的 `"version": "0.2.0"` 一致 |
| `/openapi.json` 的 `info.title` | `"Local Copilot Gateway"` | 同上 |
| `/openapi.json` 的 `paths` | `/health, /v1/models, /v1/chat/completions, /v1/messages, /v1/usage, /v1/status` | 与 `extension/src/gateway.js:553-620` 的路由表**逐条一致** |

另外，404 错误文案 `"No route for POST /v1/responses"` 也与
`extension/src/gateway.js:636` 的 `No route for ${req.method} ${path}` 字面一致。

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/openapi.json -H "x-api-key: $API_KEY" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["info"]);print(list(d["paths"].keys()))'
{'title': 'Local Copilot Gateway', 'version': '0.2.0'}
['/health', '/v1/models', '/v1/chat/completions', '/v1/messages', '/v1/usage', '/v1/status']
```

---

## 1. 验证进度总览

| # | 验证项 | 结果 | 状态 |
|:---|:---|:---|:---|
| 1 | 无 key 访问被拒 | 401 `invalid api key` | ✅ |
| 2 | 错误 key 访问被拒 | 401 | ✅ |
| 3 | `GET /health` | `{"status":"ok"}` | ✅ |
| 4 | `GET /v1/status` | 返回 service/version/models/stats | ✅ |
| 5 | `GET /v1/models` | 7 个模型 | ✅ |
| 6 | `GET /v1/models/{id}` | 单模型详情 | ✅ |
| 7 | 鉴权头 `x-api-key` | 200 | ✅ |
| 8 | 鉴权头 `Authorization: Bearer` | 200 | ✅ |
| 9 | `POST /v1/chat/completions` | 200 + 正常内容 | ✅ |
| 10 | tool calling：选工具 + 参数结构 | `finish_reason: tool_calls` | ✅ |
| 11 | **tool calling 闭环**（回填 tool 结果后作答） | 模型给出自然语言答案 | ✅ |
| 12 | **SSE 流式** | chunk 序列 + `data: [DONE]` | ✅ |
| 13 | **SSE 流式 + tool_calls** | delta 里带 tool_calls | ✅ |
| 14 | `POST /v1/messages`（Anthropic 形状） | 200 + `content[].text` | ✅ |
| 15 | `GET /v1/usage` | 统计正常 | ✅ |
| 16 | Origin 校验（跨源 OPTIONS） | 403 | ✅ |
| 17 | 未实现的端点 | 404 + 明确文案 | ✅（符合预期） |

**结论：自研插件的真实企业模型调用已验证通过**，此前「真实模型调用待验证」的状态可以更新掉。

---

## 2. 鉴权

### 2.1 无 key / 错误 key → 401

```
➜ knowledge git:(main) ✗ curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3030/v1
401
➜ knowledge git:(main) ✗ curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3030/v1/models -H "x-api-key: wrongkey"
401
```

首次探测的完整 401 响应体：

```
{"error":{"message":"invalid api key","type":"gateway_error","param":null,"code":null}}
```

### 2.2 两种鉴权头都接受

```
➜ knowledge git:(main) ✗ curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3030/v1/models -H "x-api-key: $API_KEY"
200
➜ knowledge git:(main) ✗ curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3030/v1/models -H "Authorization: Bearer $API_KEY"
200
```

对应实现 `extension/src/gateway.js:122-124`：优先取 `Bearer`，回退到 `x-api-key`。
**消费端（opencode / pi / 任意 SDK）用哪种都行。**

---

## 3. 模型列表

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/models -H "x-api-key: $API_KEY"
{"object":"list","data":[
  {"id":"gpt-4o-mini","name":"GPT-4o mini","family":"gpt-4o-mini","version":"gpt-4o-mini-2024-07-18","max_input_tokens":12078,"owned_by":"copilot"},
  {"id":"auto","name":"Auto","family":"albatross","version":"albatross","max_input_tokens":130862,"owned_by":"copilot"},
  {"id":"copilot-utility-small","name":"GPT-4o mini","family":"copilot-utility-small","version":"gpt-4o-mini-2024-07-18","max_input_tokens":12078,"owned_by":"copilot"},
  {"id":"copilot-utility","name":"GPT-4.1","family":"copilot-utility","version":"gpt-4.1-2025-04-14","max_input_tokens":111409,"owned_by":"copilot"},
  {"id":"copilot-dictation-cleanup-nano","name":"GPT-5.4 nano","family":"copilot-dictation-cleanup-nano","version":"gpt-5.4-nano","max_input_tokens":271790,"owned_by":"copilot"},
  {"id":"copilot-dictation-cleanup-luna","name":"GPT-5.6 Luna","family":"copilot-dictation-cleanup-luna","version":"gpt-5.6-luna","max_input_tokens":921793,"owned_by":"copilot"},
  {"id":"gpt-5.6-luna","name":"GPT-5.6 Luna","family":"gpt-5.6-luna","version":"gpt-5.6-luna","max_input_tokens":921793,"owned_by":"copilot"}
]}
```

（上表为原文的 JSON 重新排版，字段顺序与值未改。）

| id | 名称 | max_input_tokens | 说明 |
|:---|:---|---:|:---|
| `gpt-4o-mini` | GPT-4o mini | 12078 | **通用对话首选**，本次全部测试都用它 |
| `auto` | Auto | 130862 | Copilot 自动选模型 |
| `gpt-5.6-luna` | GPT-5.6 Luna | 921793 | 大上下文模型 |
| `copilot-utility` | GPT-4.1 | 111409 | Copilot 内部工具模型 |
| `copilot-utility-small` | GPT-4o mini | 12078 | Copilot 内部工具模型 |
| `copilot-dictation-cleanup-nano` | GPT-5.4 nano | 271790 | 听写/清理专用 |
| `copilot-dictation-cleanup-luna` | GPT-5.6 Luna | 921793 | 听写/清理专用 |

> ⚠️ **`gpt-4o-mini` 的 `max_input_tokens` 只有 12078**（不是 OpenAI 官方的 128k）。
> 这是企业 Copilot seat 给这个模型的实际上下文额度。
> opencode 配置里的 `limit.context` 必须按这个值填，否则会在请求超限时炸掉。
>
> 后三个 `copilot-utility*` / `copilot-dictation-*` 是 Copilot 内部模型，
> **不要**配进 opencode——它们不面向通用 agent，且 id 会随 Copilot 版本漂移。
> 想稳定用 `gpt-4o-mini`，用插件的 `localCopilotGateway.modelAliases` 起一个固定别名。

---

## 4. 基础 chat 请求

```
➜ knowledge git:(main) ✗ export API_KEY='"your key"'
➜ knowledge git:(main) ✗ curl -v http://127.0.0.1:3030/v1/chat/completions \
     -H "x-api-key: $API_KEY" \
     -H "Content-Type: application/json" \
     -d '{"model":"gpt-4o-mini","messages":[{"role":"user","content":"hello"}]}'
*   Trying 127.0.0.1:3030...
* Connected to 127.0.0.1 (127.0.0.1) port 3030
* using HTTP/1.x
> POST /v1/chat/completions HTTP/1.1
> Host: 127.0.0.1:3030
> User-Agent: curl/8.14.1
> Accept: */*
> x-api-key: "your key"
> Content-Type: application/json
> Content-Length: 70
>
* upload completely sent off: 70 bytes
< HTTP/1.1 200 OK
< Content-Type: application/json
< Content-Length: 297
< Date: Sat, 02 Jan 2027 03:40:44 GMT
< Connection: keep-alive
< Keep-Alive: timeout=5
<
* Connection #0 to host 127.0.0.1 left intact
{"id":"chatcmpl-mydvjbhry27wkczl","object":"chat.completion","created":1798861239,"model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"Hello! How can I assist you today?"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":9,"total_tokens":14}}%
```

---

## 5. tool calling

### 5.1 模型选工具 + 参数结构 ✅

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/chat/completions \
  -H "x-api-key: $API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gpt-4o-mini",
    "messages": [{"role":"user","content":"读一下 README.md 的第一行"}],
    "tools": [{
      "type": "function",
      "function": {
        "name": "read_file",
        "description": "读取文件内容",
        "parameters": {
          "type": "object",
          "properties": {"path": {"type": "string"}},
          "required": ["path"]
        }
      }
    }],
    "tool_choice": "auto"
  }'
{"id":"chatcmpl-mydvytxmk8jqaws4","object":"chat.completion","created":1798861963,"model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"{\"path\":\"README.md\"}","tool_calls":[{"id":"call_gCAzcis6cx5TLRLyMKYvTQPE","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"README.md\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":11,"completion_tokens":6,"total_tokens":17}}%
```

逐字段核对：

| 字段 | 值 | 含义 |
|:---|:---|:---|
| `finish_reason` | `"tool_calls"` | 模型决定调工具，**没有**直接结束对话 |
| `tool_calls[0].function.name` | `"read_file"` | 选对了工具 |
| `tool_calls[0].function.arguments` | `"{\"path\":\"README.md\"}"` | 参数结构正确；OpenAI 规范要求是 **JSON 字符串**，这里合规 |
| `tool_calls[0].id` | `call_gCAzcis6cx5TLRLyMKYvTQPE` | 可用作回填结果的 `tool_call_id` |
| `tool_calls[0].type` | `"function"` | 标准类型 |

### 5.2 闭环最后一跳 ✅（关键验收项）

第 5.1 步只是模型「请求」读文件。完整的 agent 循环要求：客户端执行工具后，
把结果按 `tool` 角色带 `tool_call_id` 送回去，模型据此作答。**实测通过：**

**第 1 步**（拿到 `tool_call_id`）：

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/chat/completions \
  -H "x-api-key: $API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"gpt-4o-mini","messages":[{"role":"user","content":"读一下 README.md 的第一行"}],"tools":[{"type":"function","function":{"name":"read_file","description":"读取文件内容","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}}],"tool_choice":"auto"}'
{"id":"chatcmpl-mydw2w8knrjjejar","object":"chat.completion","created":1798862152,"model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"{\"path\":\"README.md\"}","tool_calls":[{"id":"call_eXJqLOSK7z6Yh2awYbyAkaAK","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"README.md\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":11,"completion_tokens":6,"total_tokens":17}}
tool_call_id=call_eXJqLOSK7z6Yh2awYbyAkaAK
```

**第 2 步**（把工具结果回填）：

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/chat/completions \
  -H "x-api-key: $API_KEY" -H "Content-Type: application/json" \
  -d '{
    "model": "gpt-4o-mini",
    "messages": [
      {"role":"user","content":"读一下 README.md 的第一行"},
      {"role":"assistant","content":null,"tool_calls":[
        {"id":"call_eXJqLOSK7z6Yh2awYbyAkaAK","type":"function",
         "function":{"name":"read_file","arguments":"{\"path\":\"README.md\"}"}}
      ]},
      {"role":"tool","tool_call_id":"call_eXJqLOSK7z6Yh2awYbyAkaAK",
       "content":"# Local Copilot Gateway (self-hosted)"}
    ],
    "tools": [{"type":"function","function":{"name":"read_file","description":"读取文件内容","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}}],
    "tool_choice":"auto"
  }'
{"id":"chatcmpl-mydw2xb7i011meli","object":"chat.completion","created":1798862154,"model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"第一行内容是： \n\n# Local Copilot Gateway (self-hosted)"},"finish_reason":"stop"}],"usage":{"prompt_tokens":62,"completion_tokens":16,"total_tokens":78}}
```

**期望（拿到自然语言答案、`finish_reason` 变回 `stop`）完全达成。**
这说明 `tool` 角色消息 + `tool_call_id` 的回填路径是通的，agent 循环闭合。

### 5.3 ⚠️ 一个实现细节：content 被塞进了工具参数

注意 5.1/5.2 第 1 步的响应里，`message.content` **不是 `null`**，而是
`"{\"path\":\"README.md\"}"`——**网关把工具参数同时塞进了 content**。

标准 OpenAI 行为是：有 `tool_calls` 时 `content` 应为 `null`。
有些客户端会先读 `content` 再看 `tool_calls`，遇到这种双重填充可能显示出一段 JSON 噪音，
甚至（更糟）把这段 JSON 当成模型的最终答案。

opencode / pi 这类成熟客户端会优先看 `tool_calls`，一般不受影响；
但自己写客户端时，**优先判 `finish_reason == "tool_calls"` 或 `tool_calls` 数组非空，不要先读 content**。

---

## 6. SSE 流式 ✅

### 6.1 纯文本流式

```
➜ knowledge git:(main) ✗ curl -sN http://127.0.0.1:3030/v1/chat/completions \
  -H "x-api-key: $API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"gpt-4o-mini","stream":true,"messages":[{"role":"user","content":"数到5"}]}'
data: {"id":"chatcmpl-mydw2xy2wlbzukwv","object":"chat.completion.chunk","created":1798862154,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}

data: {"id":"chatcmpl-mydw2xy2wlbzukwv","object":"chat.completion.chunk","created":1798862154,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"content":"1"},"finish_reason":null}]}

data: {"id":"chatcmpl-mydw2xy2wlbzukwv","object":"chat.completion.chunk","created":1798862154,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"content":","},"finish_reason":null}]}
...
data: {"id":"chatcmpl-mydw321xkyh3fziz", ... ,"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: [DONE]
```

要点：首 chunk 带 `delta.role`；内容逐 token 增量；收尾 chunk `delta` 为空且
`finish_reason: "stop"`；最后一行是 `data: [DONE]`。**协议完全符合 OpenAI SSE 规范。**

### 6.2 流式 + tool_calls

```
data: {"id":"chatcmpl-mydw32jrjqkyxeet","object":"chat.completion.chunk",...,"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_xuRrfWaZoEaoZuwQdNoeft1K","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"README.md\"}"}}]},"finish_reason":null}]}

data: {"id":"chatcmpl-mydw32jrjqkyxeet","object":"chat.completion.chunk",...,"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
```

流式下的 tool_calls 也是标准形状：`delta.tool_calls[].index / id / type / function.name / function.arguments`。

---

## 7. Anthropic 形状 `POST /v1/messages` ✅

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/messages \
  -H "x-api-key: $API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"gpt-4o-mini","max_tokens":64,"messages":[{"role":"user","content":"say OK"}]}'
{"id":"msg_mydw36vskebtxaql","type":"message","role":"assistant","model":"gpt-4o-mini","content":[{"type":"text","text":"OK"}],"stop_reason":"end_turn","stop_sequence":null,"usage":{"input_tokens":6,"output_tokens":1}}
```

`type: "message"`、`content[].type: "text"`、`stop_reason: "end_turn"`、
`usage.input_tokens/output_tokens` —— Anthropic 形状正确。

---

## 8. 用量统计 `GET /v1/usage` ✅

```
➜ knowledge git:(main) ✗ curl -s http://127.0.0.1:3030/v1/usage -H "x-api-key: $API_KEY"
{"requests":4,"errors":0,"toolCalls":2,"promptTokens":0,"completionTokens":0,"totalLatencyMs":3694,"byModel":{"gpt-4o-mini":{"requests":4,"errors":0,"toolCalls":2}},"byEndpoint":{"/v1/chat/completions":4},"lastRequestAt":"2027-01-02T03:55:55.538Z","lastModel":"gpt-4o-mini","activeRequests":0,"uptimeSeconds":217,"avgLatencyMs":924}
```

> 注意 `promptTokens: 0` / `completionTokens: 0` —— **用量统计只数请求数，不累加 token**，
> 因为 Language Model API 不回传 token 用量。真实 token 数只在每次响应的 `usage` 里。
> 依赖 `/v1/usage` 做配额监控的话，别指望它给 token 数。

---

## 9. 安全面：Origin 校验 ✅

```
➜ knowledge git:(main) ✗ curl -s -o /dev/null -w '%{http_code}\n' -X OPTIONS \
  http://127.0.0.1:3030/v1/chat/completions \
  -H 'Origin: http://example.com' -H 'Access-Control-Request-Method: POST'
403
```

非白名单 Origin 的跨源预检被拒（403）。

---

## 10. 未实现的端点 → 404（符合当前范围）

```
➜ knowledge git:(main) ✗ for p in /v1/responses /v1/tokenize /v1/tools /v1beta/models/gemini-2.5-pro:generateContent; do
  curl -s -o /dev/null -w "$p -> %{http_code}\n" -X POST "http://127.0.0.1:3030$p" \
    -H "x-api-key: $API_KEY" -H 'Content-Type: application/json' -d '{}'
done
/v1/responses -> 404
/v1/tokenize -> 404
/v1/tools -> 404
/v1beta/models/gemini-2.5-pro:generateContent -> 404
```

404 响应体：

```
{"error":{"message":"No route for POST /v1/responses","type":"gateway_error","param":null,"code":null}}
```

当前 v0.2.0 的协议面 = `/health` + `/v1/models` + `/v1/models/{id}` +
`/v1/chat/completions` + `/v1/messages` + `/v1/usage` + `/v1/status` + `/openapi.json`。

**与旧第三方插件的差距**：第三方插件还提供 `/v1/responses`（OpenAI Responses API）、
`/v1/tokenize`、`/v1/tools`、Gemini `/v1beta/*` 等端点，自研版没有。
如果消费端只用 OpenAI Chat Completions 或 Anthropic Messages 形状，**够用**；
若要用 Responses API 或 Gemini 形状，需要自研版补上。

---

## 11. 遗留问题 / 建议

| # | 问题 | 影响 | 建议 |
|:---|:---|:---|:---|
| 1 | 有 `tool_calls` 时 `message.content` 被塞进工具参数 JSON | 弱客户端可能把 JSON 当最终答案 | 按 OpenAI 规范置 `content: null` |
| 2 | `/v1/usage` 的 `promptTokens/completionTokens` 恒为 0 | 无法用它做 token 级配额监控 | 文档写明；或从响应 `usage` 里聚合 |
| 3 | 模型列表暴露 `copilot-utility-*` / `copilot-dictation-*` 内部模型 | 消费端可能误选 | opencode 侧只配 `gpt-4o-mini`（或别名） |
| 4 | `gpt-4o-mini.max_input_tokens` 只有 12078 | opencode 的 `limit.context` 配大了会超限 | 严格按 `/v1/models` 返回值填 |
| 5 | 采样参数（temperature 等）不转发 | 行为与 OpenAI 不完全一致 | 已知取舍，LM API 无稳定字段 |
| 6 | 模型 id 随 Copilot 版本漂移 | 配置会失效 | 用 `modelAliases` 起稳定别名 |
| 7 | 自研版缺 `/v1/responses`、Gemini 等端点 | 换用这些 API 形状的客户端接不上 | 按需补 |

---

## 12. 下一步

- [x] 真实企业模型调用验证（本文档）
- [x] tool calling 闭环验证（5.2）
- [x] SSE 流式验证（6）
- [ ] 用 opencode / pi 接 3030 做一次真实的「读文件 + 改文件」任务（端到端）
- [ ] 按 opencode 的模型 id 规则配好 `modelAliases` + `limit.context: 12078`
- [ ] 决定是否补 `/v1/responses` 与 Gemini 形状端点
- [ ] 修 `message.content` 与 `/v1/usage` token 统计两个小问题

---

## 13. 安全提示

- 测试用的是一把**临时本地 key**，只出现在 shell 环境变量与终端历史里，**未写入仓库**；
  全文均脱敏为 `"your key"`。若它同时也是上游真实凭据，建议轮换一次。
- 写文档/贴日志时统一脱敏；用 `export API_KEY=...` 而不是把 key 直接写在命令行参数里。
- 自研插件把 key 存在 VS Code `SecretStorage`，不落盘到仓库——保持这个做法。

---

## 相关文档

- [`../README.md`](../README.md) —— 自研插件整体说明、架构、迁移步骤
- [`../03-option-comparison-and-integration.md`](../03-option-comparison-and-integration.md) —— 方案对比与消费端接入配置
- [`../templates/`](../templates) —— opencode / pi 接入配置片段
- [`../extension/README.md`](../extension/README.md) —— 扩展自身说明
