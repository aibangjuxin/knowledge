# 03 · 指令、自定义 Agent、Hooks 与 pi 扩展的迁移

> 读者：负责把 pi / OpenCode 的“全局提示词、subagent、TypeScript 扩展”搬进 VS Code 的人。

---

## 1. 全局系统提示词 → 用户级 custom instructions

pi 的 `~/.pi/agent/APPEND_SYSTEM.md` 是“每次对话都追加的系统提示”。
VS Code 对应物是 **用户级 custom instructions**：

```
~/.copilot/copilot-instructions.md          # 全局通用规范（每次请求注入）
~/.copilot/instructions/<topic>.instructions.md   # 模块化指令
```

迁移规则：

1. **原样复制正文**，去掉 pi 特有的措辞（如“当你在 Pi 中渲染消息时”）。
2. 把与“工具行为”绑定的内容拆出去：
   - 与模型输出格式相关的 → 留在 instructions；
   - 与具体工具调用相关的 → 写成 skill 或 hook。
3. pi 的 `APPEND_SYSTEM.md` 里有一段专门描述 “Rex Markdown 扩展如何扫描链接”——
   这在 VS Code 里**不成立**，应改写为通用规范：
   “引用本地 `.md` 文件时使用 Markdown 链接，不要用裸路径或行内代码。”

### 1.1 项目级指令

| 用法 | 文件 | 生效时机 |
| --- | --- | --- |
| 全项目 | `AGENTS.md`（跨 harness 通用，推荐）或 `.github/copilot-instructions.md` | 每次请求 |
| 按文件类型 | `.github/instructions/<area>.instructions.md` | 命中 `applyTo` glob 时 |

`*.instructions.md` 格式：

```yaml
---
name: 'GCP 资源改动'
description: '涉及 gcloud 资源变更时的规范'
applyTo: '**/*.tf,**/*.yaml'
---
只读优先；任何 create/update/delete 必须先给出计划并等待确认。
```

> 注意：
> - `applyTo` 是**相对仓库根**的 glob，不是相对 instructions 文件所在目录。
> - `applyTo` 在 Copilot harness 里是按“Agent 正在处理的文件”匹配，
>   所以别把 description 当成 applyTo 的替代条件。
> - 嵌套 `AGENTS.md` 在 Copilot harness 里会沿路径被发现并合并。

### 1.2 Claude 格式的迁移

pi/OpenCode 生态里常见的 `CLAUDE.md` / `.claude/rules/*.md`：
Copilot harness **不读** `.claude/rules`（那是 Claude harness 的格式）。
若你的资产里有大量 `.claude/rules`，转成 `.github/instructions/*.instructions.md`：

| Claude rules | VS Code instructions |
| --- | --- |
| `paths:` 数组 | `applyTo:` 逗号分隔字符串 |
| `.claude/CLAUDE.md` | `AGENTS.md` 或 `.github/copilot-instructions.md` |

---

## 2. Subagent / agent 定义 → Custom agent

### 2.1 文件格式

```
~/.copilot/agents/<name>.agent.md          # 用户级
.github/agents/<name>.agent.md             # 工作区级（可提交共享）
```

```yaml
---
name: Code Simplifier
description: Simplifies and refines recently modified code without changing behavior. Use when cleaning up recently written code.
tools: ['read', 'search', 'edit']
model-policy: preferred
---
你是代码简化专家……
```

### 2.2 常用字段（Copilot harness）

| 字段 | 说明 | 备注 |
| --- | --- | --- |
| `name` | UI 显示名 | Copilot schema 下 `description` 必填 |
| `description` | 做什么、何时用 | 决定模型何时把它当子代理 |
| `tools` | 允许的工具 | 内置别名：execute / read / edit / search / agent / web / todo；星号 = 全部；MCP 用 server 名加斜杠星号 |
| `skills` | 预加载到该 agent 上下文的 skill 名数组 | Copilot 专属 |
| `model` / `model-policy` / `reasoning-effort` | 模型偏好 | model-policy 为 required 时会锁死模型选择 |
| `user-invocable` | 是否出现在 Agent 下拉框 | false = 只做子代理 |
| `disable-model-invocation` | 是否禁止其它 agent 调它 | 与上一条是**两件事** |
| `mcp-servers` | agent 级 MCP 定义 | 编辑器能校验，但转换到运行时**不保证透传**，仍建议用全局 MCP 配置 |
| `hooks` | agent 级 hooks | Local 与 Copilot 都支持 |
| `target` | vscode / github-copilot，只影响**编辑器如何解释**该文件 | 不会切换会话 harness |

> ⚠️ 重要限制（官方原文）：转换为 SDK/运行时 agent 配置时，
> **不会透传** model-policy、mcp-servers、github、deferred-tool-loading、
> strict-tools-list、include-custom-instructions。
> 所以**不要依赖 agent 文件里的 mcp-servers 字段来给 MCP 授权**，用全局/工作区 MCP 配置。

### 2.3 pi/OpenCode 的 subagent 怎么转

以本机 `~/.config/opencode/agents/code-simplifier.md` 为例：

```yaml
# 源（OpenCode）
---
description: Simplifies and refines code ...
mode: subagent
---
（正文）
```

转为：

```yaml
# 目标（VS Code）
---
name: Code Simplifier
description: Simplifies and refines recently modified code for clarity without changing behavior. Use when cleaning up recently written or modified code.
tools: ['read', 'search', 'edit']
---
（正文原样保留）
```

改动只有三处：加 name、把 mode: subagent 换成 tools:、补 description 的触发语。

### 2.4 子代理编排

- Copilot harness 用**内置 task 工具**做委派（不是 agent/runSubagent 这种名字）。
- Local harness 里用 agents 数组 + tools 里含 agent 来显式列出可委派的 worker；
  名字**大小写敏感**。
- user-invocable 为 false 且 disable-model-invocation 为 false
  = “只做子代理，不出现在下拉框”。

---

## 3. pi / OpenCode 的 TypeScript 扩展怎么办

pi 的扩展（`~/.pi/agent/extensions/*.ts`）与 OpenCode 插件（`~/.config/opencode/plugins/*.ts`）
是**宿主进程内运行的 TypeScript**，直接操作 TUI（渲染、状态栏、按键、prefill）。
**VS Code 没有插件运行时**，因此必须降级重写。三选一：

| 原始诉求 | VS Code 对应物 | 做法 |
| --- | --- | --- |
| 改变 **UI/交互**（状态栏 spinner、标题栏、快捷键） | **VS Code 扩展 API** | 需真正写一个 VS Code 扩展；若只是“展示信息”，改用 skill + 终端输出即可 |
| 在 **模型请求前/后** 注入或校验内容 | **Hooks**（preToolUse / postToolUse 等） | 写脚本，事件通过 stdin 传 JSON，脚本输出空对象表示不做权限决策 |
| 提供 **新工具/新数据源** | **MCP server** | 把能力包成 MCP tool，Agent 自动发现 |
| **纯提示词/流程** | **Skill** | 直接写成 SKILL.md |

### 3.1 本机 5 个 pi 扩展的逐个结论

| 扩展 | 功能 | 结论 |
| --- | --- | --- |
| rex-markdown.ts | 把消息里的 .md 链接改写成 rex-md 协议，交给终端侧预览 | **无法迁移**（依赖 Pi 渲染层）。改为：指令层要求“用 Markdown 链接引用 .md”；预览用 VS Code 自带 Markdown 预览 |
| orca-agent-status.ts / orca-titlebar-spinner.ts | 状态栏/标题栏显示 Agent 状态与动画 | **功能重复**（VS Code 自带 Agent 状态与 spinner），弃用 |
| orca-prefill.ts | 预填输入框 | 弃用（VS Code 有 Continue in options / handoffs 等原生能力） |
| herdr-agent-state.ts | 跨会话记录 agent 状态 | 改用 VS Code 的 memory 能力，或把状态写进工作区文件 |

> **迁移结论**：本机 5 个 pi 扩展 **没有一个需要原样迁移**：
> 3 个是 UI 增强（VS Code 已内置）、1 个是渲染层 hack（可替代）、1 个是状态持久化（有原生替代）。

---

## 4. Hooks：把“确定性动作”从模型手里拿走

### 4.1 位置与格式

```
~/.copilot/hooks/<name>.json      # 个人级
.github/hooks/<name>.json          # 工作区级
```

```json
{
  "version": 1,
  "hooks": {
    "preToolUse": [
      {
        "type": "command",
        "command": "node .github/hooks/log-tool-use.cjs",
        "timeoutSec": 10
      }
    ]
  }
}
```

脚本从 **stdin 读 JSON 事件**（如 event.toolName），向 **stdout 输出空对象** 表示“不做权限决策”。
输出空对象**不会**自动批准工具调用（这是两个不同概念）。

### 4.2 在本场景最有价值的三个 hook

| Hook | 用途 | 实现要点 |
| --- | --- | --- |
| preToolUse | **拦截危险命令**：命中 kubectl delete、gcloud delete 类命令时拒绝并要求人工确认 | 脚本读 event.toolInput.command，命中危险正则时输出拒绝决策 |
| preToolUse | **审计留痕**：把每次终端命令写入本地日志 | 只记录命令，不记录输出里的凭据 |
| postToolUse | **变更后校验**：Agent 改完 yaml 后自动跑 kubeconform / yamllint | 脚本读 event.toolInput.filePath |

### 4.3 组织策略提示

官方明确：**企业托管策略下 Claude / Codex harness 会被禁用**，且组织可限制 hook 运行。
所以 hook 是“加分项”，不是“唯一防线”——**真正的防线是审批级别 + 沙箱 + skill 里的只读纪律**。

---

## 5. 迁移对照清单（本章）

| 源 | 目标 | 动作 |
| --- | --- | --- |
| ~/.pi/agent/APPEND_SYSTEM.md | ~/.copilot/copilot-instructions.md | 复制 + 去除 Pi 专属措辞 |
| ~/.config/opencode/agents/*.md | ~/.copilot/agents/*.agent.md | 加 name/description/tools，删 mode 字段 |
| CLAUDE.md / .claude/rules/* | AGENTS.md / .github/instructions/*.instructions.md | paths 数组 → applyTo 字符串 |
| ~/.pi/agent/extensions/*.ts | — | 90% 弃用；需要的能力改 MCP / hook / skill |
| 无（想加审计/拦截） | .github/hooks/*.json | 新建 |
