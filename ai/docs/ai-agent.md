# AI Agent 到底是什么

> **一句话定义**
> Agent = **一个能自己决定「下一步做什么」并且真的去做**的 LLM 程序。
> 不是更聪明的模型，而是**多了一个回路（loop）+ 一双能动手的手（tools）**。

> **读法**
> 本文是概念层（What / Why），实操层见
> [ai-agent-raw-notes.md](./ai-agent-raw-notes.md)（早期抓取笔记）、
> [skill-authoring-playbook.md](./skill-authoring-playbook.md)（怎么把能力写成 Skill）、
> [vscode-agent-migration/README.md](./vscode-agent-migration/README.md)（工程落地）。

---

## 0. 三十秒版

一个能被称为 Agent 的系统，必须凑齐 **5 件事**：

| # | 组件 | 一句话 | 缺了会怎样 |
|---|------|--------|-----------|
| 1 | **模型** Model | 负责"想"的那颗大脑（LLM / reasoning model） | 没有推理能力 |
| 2 | **指令** Instructions | 告诉它"你是谁、边界在哪、怎么做事" | 变成通用问答机 |
| 3 | **工具** Tools | 读写外部世界的接口（CLI / API / MCP / 文件） | 只会说，不会做 |
| 4 | **回路** Loop | 「思考 → 选工具 → 执行 → 读结果 → 再思考」的循环 | 只能一次性回答 |
| 5 | **状态** State | 记住已经做过什么、下一步要做什么（记忆 / 任务清单） | 长任务跑偏 |

再配上第 6 件（安全边界）：**权限与护栏**——哪些动作需要人工批准。

```text
Agent = Model ⊗ Instructions ⊕ Tools ⊕ Loop ⊕ State ⊕ Guardrails
```

---

## 1. 先拆掉三个常见误解

| 常见说法 | 事实 |
|:--|:--|
| "Agent 就是 LLM" | LLM 是**大脑**；Agent = 大脑 + 手（工具）+ 眼睛（感知）+ 记事本（记忆）+ 权限 |
| "Agent 就是聊天机器人" | 聊天机器人**被动应答**；Agent **主动**、可多步、可产生副作用（改了文件、发了消息） |
| "Agent 就是 RAG" | RAG 是"给模型喂知识"；Agent 是**自己决定要不要检索、检索什么** |
| "Agent 就是 Prompt" | Prompt 表达意图；Agent 需要**执行回路**才能把意图变成动作 |
| "用了 Agent 就不需要人" | 真正的生产 Agent 大多带**人在环（Human-in-the-loop）**：计划审批、危险动作二次确认 |

一句话区分：

```text
LLM  = 会思考
RAG  = 会查资料
Workflow = 按剧本干活（确定性强，不可乱来）
Agent = 自己决定剧本怎么演（自主性高，代价是可控性下降）
```

---

## 2. 经典定义与工程定义

**经典（Russell & Norvig, AIMA）**：Agent 是**任何通过传感器感知环境、通过执行器作用于环境**的东西。
Agent 的行为由**感知函数（perception function）** 映射到**动作（action）**。

**工程（今天大家说的那个）**：一个以 LLM 为策略（policy）的程序，
它在一个**循环**里反复做四件事：

```mermaid
flowchart LR
    U["用户目标 / 事件触发"] --> O["感知<br/>Observe"]
    O --> T["思考<br/>Think / Plan"]
    T --> D{"需要外部动作?"}
    D -- "是" --> A["执行<br/>Act：调用工具"]
    A --> O
    D -- "否" --> F["交付<br/>Answer / Artifact"]
    F --> U
    T -. "达到终止条件?" .-> X["停止"]
```

这段图就是 **ReAct**（Reason + Act）范式，也是所有现代 coding agent（Claude Code、pi、Copilot Agent）的骨架。
区别只在于：**工具有多强、上下文怎么管、护栏怎么设、循环跑多久**。

---

## 3. 核心概念清单

> 每一节都是：**是什么 → 关键词 → 在本仓库的对应物 → 常见误解**。

### 3.1 模型（Model / LLM）

- **是什么**：执行推理的引擎。分「通用对话模型」和「推理模型（reasoning model）」两类；后者会先"想"再答，适合长链路任务。
- **关键词**：temperature、max tokens、context window、structured output、tool calling、thinking tokens。
- **本仓库**：[ollama.md](./ollama.md)、[llam-server.md](./llam-server.md)、[llama-server-install-macos.md](./llama-server-install-macos.md)（本地跑）。
- **误解**：模型越强 Agent 就越好。**错**——Agent 的效果往往卡在工具描述、上下文组织和护栏上，而不是模型智力。

### 3.2 指令层（Instructions）

- **是什么**：系统级约束——角色、输出格式、边界、流程。与"用户这次说的话"（task prompt）不是一回事。
- **关键词**：system prompt、routing rules、CLAUDE.md / AGENTS.md、custom agent 定义。
- **本仓库**：[AGENTS.md](../../AGENTS.md)（仓库级硬规则）、[ai/.claude/agents/](../.claude/agents/)（30+ 角色人格）、[skills/](../../skills/)（可按需加载的能力包）。
- **误解**：Prompt 写得越长越好。**错**——长指令会挤占上下文预算，且降低遵从度。**指令要分层、要可路由**。

### 3.3 工具（Tools / Function Calling / MCP）

- **是什么**：Agent 唯一能"改变世界"的通道。每个工具都有：**名字、参数 schema、描述、副作用**。
- **关键词**：tool schema、function calling、MCP（Model Context Protocol）、tool result、副作用标记。
- **本仓库**：[vscode-agent-migration/templates/mcp/mcp-config.json](./vscode-agent-migration/templates/mcp/mcp-config.json)、[ai-agent-raw-notes.md](./ai-agent-raw-notes.md) 里的本地 Ollama / LM Studio 调用。
- **误解**：工具越多越强。**错**——工具多了会**误选**。经验值：给 Agent 暴露 5~15 个高质量工具，而不是 100 个。

> **工具描述就是 Prompt**。模型靠 tool 的 description 判断"什么时候用它"，描述含糊 → 选错工具。

### 3.4 控制回路（Agent Loop）

- **是什么**：驱动 Agent 反复"想—做—看"的循环，以及它的**终止条件**。
- **关键词**：max iterations、stop condition、step budget、trajectory、sub-loop。
- **关键**：必须有**硬上限**。没有上限的 Agent = 会话烧钱小怪兽（见 §8 失败模式）。
- **本仓库**：[README.md](./README.md) 中记录的 Pi / OpenCode / VS Code Agent 的循环差异。

### 3.5 状态与记忆（State & Memory）

| 类型 | 存哪 | 生命周期 | 典型实现 |
|:--|:--|:--|:--|
| **短期记忆** | 上下文窗口 | 单次任务 | message history、scratchpad |
| **任务状态** | 结构化 state / todo | 单次任务 | 待办清单、计划文件 |
| **长期记忆（语义）** | 向量库 / 知识库 | 跨会话 | Embedding + 检索（本仓库的 `ai/concept/`） |
| **长期记忆（情节）** | 日志 / trace | 跨会话 | 历史轨迹、失败案例库 |

- **关键词**：context window、compaction（压缩历史）、RAG、episodic / semantic memory、checkpoint、session。
- **本仓库**：[ai/concept/](../concept/)（把整个知识库变成本地可检索的 RAG）、[chunk_size_overlap_batch_size_explorer.md](./chunk_size_overlap_batch_size_explorer.md)（chunk / batch / context 三者关系——**检索不准的根因常在这里**）。
- **误解**：上下文窗口大就等于记得住。**错**——窗口大 ≠ 记得准，注意力被稀释后**中段信息**会丢失。

### 3.6 规划（Planning / Task Decomposition）

- **是什么**：把一个大目标拆成可执行的小步，决定顺序与依赖。
- **关键词**：planner、task decomposition、todo list、scratchpad、re-planning。
- **两种流派**：
  - **先规划后执行（Plan-then-Act）**：一次出完整计划，人审批后照做——**可预测，适合生产**。
  - **边做边规划（ReAct）**：走一步看一步——**灵活，适合探索型任务**。
- **本仓库**：[vscode-agent-migration/06-迁移执行手册.md](./vscode-agent-migration/06-迁移执行手册.md)（Phase 0-6 分解即典型计划模板）。

### 3.7 反思与校验（Reflection / Verifier）

- **是什么**：执行前后自我检查——"这个结果对吗？""要不要重来？"
- **关键词**：self-critique、critic / verifier、retry、guardrail check、LLM-as-judge。
- **本仓库**：[api-docs-to-skills.md](./api-docs-to-skills.md)（录制的回归集 = 给 Skill 装的验证器）。
- **注意**：反思**不能替代**确定性检查。能用脚本判定的，就别让模型自己"感觉"。

### 3.8 多 Agent（Multi-Agent）

| 拓扑 | 结构 | 适合 |
|:--|:--|:--|
| **Orchestrator–Worker**（主管-工人） | 主管 Agent 拆任务 → 多个 worker 并行 → 汇总 | 任务可并行、边界清晰 |
| **Supervisor**（监督者） | 主管既是执行者，也是路由者 | 任务类型多样、需要动态派活 |
| **Handoff**（交接） | Agent 之间互相转交，链路短 | 客服分流、流水线 |
| **Swarm**（群体） | 无中心，自组织协作 | 开放式探索（成本高，可控性差） |
| **Subagent**（子代理） | 主 Agent 派一个隔离上下文的子任务 | 大范围搜索（避免污染主上下文） |

- **关键词**：delegation、context isolation、role、shared state、blackboard。
- **本仓库**：[agent-tree.md](./agent-tree.md)（30+ 角色按职能分 7 组）、[ai/.claude/agents/](../.claude/agents/)、[Genkit agents-multi-agent.md](../../skills/.qwen/skills/developing-genkit-go/references/agents-multi-agent.md)。
- **误解**：多 Agent 一定比单 Agent 强。**错**——**协调成本是真实的**。单 Agent + 好工具通常能解决 80% 的问题；多 Agent 要在"任务确实可并行分解"时才划算。

### 3.9 人在环（Human-in-the-loop, HITL）

- **是什么**：在关键节点把决定权交回人。
- **三种常见形态**：
  1. **计划审批**：Agent 出计划，人点"同意"才执行。
  2. **动作审批**：高危动作（删资源、发生产请求、花钱）单独确认。
  3. **结果复核**：Agent 干完，人只看产出。
- **关键词**：approval mode、plan mode、escalation、dry-run、guardrail gate。
- **本仓库**：[vscode-agent-migration/05-环境变量与密钥影响评估.md](./vscode-agent-migration/05-环境变量与密钥影响评估.md)（Agent 下 token 是否生效——**人在环之前必须先想清楚权限边界**）。

### 3.10 权限与护栏（Guardrails / Sandbox）

- **是什么**：限制 Agent 能碰什么、碰到什么程度、碰之前要不要问。
- **关键词**：permission model、allow-list、sandbox、blast radius、read-only mode、audit log。
- **本仓库**：仓库根 [AGENTS.md](../../AGENTS.md) 里的脱敏闸门规则（这就是一条**机器执行的护栏**）。

### 3.11 可观测性与评估（Observability & Eval）

- **是什么**：记录 Agent 做过什么（trace），并判断它做得好不好（eval）。
- **关键词**：trace / span、session、trajectory eval、LLM-as-judge、regression set、golden set。
- **本仓库**：[api-docs-to-skills.md](./api-docs-to-skills.md) 的"回归集"、Pi 的 codemode 调用日志。

### 3.12 上下文工程（Context Engineering）

- **是什么**：2025 年后取代"Prompt Engineering"的说法——**决定每一轮把什么放进窗口**。
- **关键词**：progressive disclosure（渐进披露）、compaction、sub-agent 隔离、just-in-time 加载、token budget、cache（prompt cache）。
- **对应物**：**Skill** 就是渐进披露的工程形态——`SKILL.md` 先只暴露一行描述，用到了才加载全文。
- **本仓库**：[skill-authoring-playbook.md](./skill-authoring-playbook.md)（description 路由公式 / 渐进披露 / 决策表）、[skills/](../../skills/)。

---

## 4. Agent 与相邻概念对照

| 概念 | 主动性 | 有工具 | 有回路 | 有状态 | 典型用途 |
|:--|:--:|:--:|:--:|:--:|:--|
| **LLM 调用** | ✗ | ✗ | ✗ | ✗ | 单次生成 |
| **Chatbot** | 低 | 少量 | ✗ | 会话级 | 问答 |
| **RAG 应用** | 低 | 检索 | ✗ | 知识库 | 知识问答 |
| **Workflow / 流水线** | ✗（剧本固定） | ✓ | ✓（预设） | ✓ | 确定性批处理 |
| **Copilot** | 半（人主导） | ✓ | 短 | ✓ | 人机结对写码 |
| **Agent** | ✓ | ✓ | ✓ | ✓ | 开放式多步任务 |
| **Skill / 插件** | ✗（无回路） | 附带脚本 | ✗ | ✗ | 复用能力包 |
| **MCP Server** | ✗（被动服务） | 提供工具 | ✗ | ✗ | 标准化工具接入 |

---

## 5. 自主度分级 L0–L5

| 级别 | 名称 | 谁做决定 | 例子 |
|:--|:--|:--|:--|
| **L0** | 纯生成 | 人 | "帮我写封邮件" |
| **L1** | 建议式 | 人（AI 给方案） | 补全代码、给 diff |
| **L2** | 局部代理 | AI（单步） | "查一下这个 Pod 为什么 CrashLoop" |
| **L3** | 流程代理 | AI（多步 + 人审批计划） | "排查并修复这个集群的证书过期问题" |
| **L4** | 监督代理 | AI（多步 + 关键动作需确认） | "升级 GKE 并验证，升级前问我" |
| **L5** | 自治代理 | AI（自己定计划、执行、验收） | 夜间"巡检-修复-出报告"闭环 |

> **工程建议**：从 L2/L3 起步，不要一上来就奔 L5。
> 每升一级，**可控性下降、成本上升、审计难度增加**。
> 仓库里 [nightly-plan.md](../nightly-plan.md) 就是 L5 形态的尝试。

---

## 6. 形态分类

**按编排方式**：单 Agent · 顺序工作流 · 并行扇出 · 层级（主管-工人）· 群体。

**按部署形态**：

| 形态 | 代表 | 特点 |
|:--|:--|:--|
| CLI coding agent | Claude Code、pi、OpenCode | 终端即工作台，人在环密集 |
| IDE Agent | VS Code Copilot Agent | 编辑器上下文 + diff 审查 |
| 平台型 | Vertex AI Agent Engine / AgentSpace、LangGraph、AutoGen、Genkit | 有会话/状态/部署托管 |
| 嵌入式 | 客服机器人、后台任务代理 | 事件驱动，边界窄 |
| 自定义 Agent | `.claude/agents/`、`skills/` 里的角色 | 人格 + 职责 + 输出格式 |

**按领域**：客服 · SRE 运维 · 数据分析 · 研究 · 编码 · 安全运营。

---

## 7. 最小可用 Agent（真的能跑的骨架）

```python
# 最小 Agent：模型 + 工具 + 循环 + 状态 + 硬上限 + 审批闸门
import json, subprocess

TOOLS = {
    "read_file":  {"desc": "读取文件内容", "args": ["path"], "side_effect": False},
    "run_cmd":    {"desc": "执行只读 shell 命令", "args": ["cmd"], "side_effect": False},
}

def call_tool(name, args):
    spec = TOOLS[name]
    if name == "read_file":
        with open(args["path"]) as f:
            return f.read()
    if name == "run_cmd":
        return subprocess.run(args["cmd"], shell=True, capture_output=True,
                              text=True, timeout=30).stdout
    raise ValueError(name)

def agent_loop(llm, goal, max_steps=8, need_approval=()):
    """llm(messages, tools) -> {tool_call: (name, args)} | {text: str}"""
    messages = [{"role": "user", "content": goal}]
    todo, steps = [], 0
    while steps < max_steps:                       # ← 硬上限，防止烧钱/死循环
        steps += 1
        out = llm(messages, list(TOOLS))
        if "text" in out:                          # 模型认为完成了
            return {"answer": out["text"], "steps": steps, "todo": todo}
        name, args = out["tool_call"]
        if name in need_approval:                  # ← 人在环闸门
            if input(f"允许执行 {name}({args}) ? [y/N] ") not in ("y", "yes"):
                messages.append({"role": "user", "content": "用户拒绝了该操作，请换方案"})
                continue
        result = call_tool(name, args)
        messages.append({"role": "assistant", "content": json.dumps(out, ensure_ascii=False)})
        messages.append({"role": "tool", "name": name, "content": str(result)[:8000]})  # 截断，防上下文爆
    return {"answer": "达到步数上限，未完成", "steps": steps, "todo": todo}
```

要点只有五条，但每条都是实战里踩出来的：

1. `max_steps` 硬上限；
2. 工具结果**截断**，否则一次 `cat` 就撑爆上下文；
3. 高副作用动作走审批闸门；
4. 失败时**把错误喂回模型**，而不是直接崩；
5. `todo` 显式记录"已完成什么"，这比让模型自己回忆可靠。

---

## 8. 常见失败模式 ↔ 防御手段

| 症状 | 根因 | 防御 | 本仓库相关 |
|:--|:--|:--|:--|
| 选错工具 | tool description 含糊 | 写"什么时候用/什么时候不用"；精简工具集 | [api-docs-to-skills.md](./api-docs-to-skills.md) |
| 无限循环 | 没有终止条件 | max_steps + 进度检查点 | §7 代码 |
| 检索不准 | chunk / overlap / 上下文窗口配置错 | 用三参数决策树调参 | [chunk_size_overlap_batch_size_explorer.md](./chunk_size_overlap_batch_size_explorer.md) |
| 上下文污染 | 多任务混在一个会话 | 子代理隔离 + 阶段性压缩 | [skill-authoring-playbook.md](./skill-authoring-playbook.md) |
| 幻觉参数 | 让模型"猜" API | 契约化 + 预检脚本 + 录制的回归集 | [api-docs-to-skills.md](./api-docs-to-skills.md) |
| 越权执行 | 权限模型缺失 | 只读默认 + 危险动作审批 | [vscode-agent-migration/05](./vscode-agent-migration/05-环境变量与密钥影响评估.md) |
| 成本失控 | 无 token 预算 | 分层模型 + 缓存 + 步数上限 | [tokeneconomizer](../../skills/tokeneconomizer/) |
| 结果不可信 | 没有验证器 | 给 Skill 装回归集 | [api-docs-to-skills.md](./api-docs-to-skills.md) |

---

## 9. 把概念落到本仓库（Agent 映射表）

| 概念 | 本仓库对应物 |
|:--|:--|
| **指令层** | [AGENTS.md](../../AGENTS.md)、[ai/prompt/](../prompt/) |
| **角色人格（Subagent 的一种）** | [ai/.claude/agents/](../.claude/agents/)（7 组 30+ 角色） |
| **能力包（渐进披露）** | [skills/](../../skills/)、[skill-authoring-playbook.md](./skill-authoring-playbook.md) |
| **工具协议（MCP）** | [templates/mcp/mcp-config.json](./vscode-agent-migration/templates/mcp/mcp-config.json) |
| **人在环** | Pi / Copilot 的 approval + plan 模式；[vscode-agent-migration/03](./vscode-agent-migration/03-指令与自定义Agent与Hooks.md) |
| **权限与护栏** | [AGENTS.md](../../AGENTS.md) 的脱敏闸门；[README.md](./README.md) 的环境变量影响评估 |
| **长期记忆 / RAG** | [ai/concept/](../concept/)（本地知识库检索） |
| **可观测性** | Pi codemode 调用日志、[verify-search.md](../../verify-search.md) |
| **评估** | [api-docs-to-skills.md](./api-docs-to-skills.md) 的回归集 |
| **本地模型** | [ollama.md](./ollama.md)、[llam-server.md](./llam-server.md) |
| **L5 自治尝试** | [nightly-plan.md](../nightly-plan.md) |

---

## 10. 术语表（EN → CN）

| English | 中文 | 一句话 |
|:--|:--|:--|
| Agent | 智能体 | 会自己决定下一步并执行的程序 |
| LLM | 大语言模型 | 推理引擎 |
| Reasoning model | 推理模型 | 先思考后作答的模型 |
| Tool / Function calling | 工具 / 函数调用 | 模型请求外部动作的机制 |
| MCP | 模型上下文协议 | 标准化接入工具与数据源 |
| Agent loop | 智能体回路 | 思考—执行—观察的循环 |
| ReAct | 推理+行动 | 交替进行推理与调用工具的范式 |
| Plan-then-Act | 先规划后执行 | 出计划→人批准→执行 |
| Orchestrator | 编排者 | 拆分与调度任务的 Agent |
| Subagent | 子代理 | 独立上下文执行子任务 |
| Handoff | 交接 | Agent 之间转交任务 |
| Swarm | 群体 | 无中心的多 Agent 协作 |
| HITL | 人在环 | 关键节点交回人决定 |
| Guardrail | 护栏 | 限制行为的规则与闸门 |
| Sandbox | 沙箱 | 隔离的执行环境 |
| Blast radius | 影响半径 | 一次错误操作的最大破坏范围 |
| State | 状态 | 任务进展的结构化记录 |
| Checkpoint | 检查点 | 可恢复的中间快照 |
| Compaction | 压缩 | 上下文超限时的历史摘要 |
| Context engineering | 上下文工程 | 决定每轮塞什么进窗口 |
| Progressive disclosure | 渐进披露 | 用到才加载（Skill 的核心） |
| RAG | 检索增强生成 | 先检索再生成 |
| Embedding | 向量化 | 文本的稠密向量表示 |
| Chunking | 分块 | 文档切分策略 |
| Trajectory | 轨迹 | 一次任务的完整动作序列 |
| LLM-as-judge | 模型评委 | 用模型给输出打分 |
| Eval / Golden set | 评估集 | 固定用例 + 期望答案 |
| Prompt cache | 提示缓存 | 复用前缀以省 token |

---

## 11. 延伸阅读（本仓库内）

- [ai-agent-raw-notes.md](./ai-agent-raw-notes.md) —— 早期抓取笔记（原理、API 平台、本地 Ollama/LM Studio 实践）
- [skill-authoring-playbook.md](./skill-authoring-playbook.md) —— 怎么把能力写成可路由的 Skill
- [api-docs-to-skills.md](./api-docs-to-skills.md) —— 从 API 文档到可验证 Agent 能力的流水线
- [agent-tree.md](./agent-tree.md) —— 30+ Agent 人格的目录结构
- [ai/ai-mindmap.md](../ai-mindmap.md) —— `ai/` 全目录知识地图
- [Genkit agent 概念参考](../../skills/.qwen/skills/developing-genkit-go/references/) —— state / sessions / multi-agent / HITL / background / branching / deployment
- [vscode-agent-migration/](./vscode-agent-migration/) —— 把这套概念迁移到 VS Code Copilot Agent 的完整方案
