# 把 pi-autoresearch 的方法论迁移到 OpenCode

> **一句话**：不搬代码，搬**六条不变量**。pi-autoresearch 真正值钱的是它的"裁判与账本分离"，
> 这套原则在 OpenCode 上完全成立——而且 OpenCode v2.6.3 的插件 API 已经提供了全部所需原语。
>
> 环境基线：本文所有 OpenCode 侧结论均在本机 **OpenCode v2.6.3** +
> **@opencode-ai/plugin 1.14.20** 上实测（读二进制内嵌的 JSON Schema + SDK 类型 + 官方文档）。

> **配套阅读**
> [pi-autoresearch 原理与内部实现](./pi-autoresearch-internals.md)（原理，本文的上游）
> [pi-autoresearch 使用手册](./pi-autoresearch.md)（怎么用）

---

## 0.0 这份文档是什么 / 不是什么

**是什么**：一份**可行性方案 + 迁移参考**。读完你应该能判断"这条路走不走得通"、
"在 OpenCode 上该用哪些原语"、"先做哪一步"。

**不是什么**：
- ❌ 不是已经装好的集成。**你的 OpenCode 环境里什么都没被安装或改动。**
- ❌ 不是跑通的成品。下面的映射基于 **OpenCode v2.6.3 的实际 schema / SDK 类型 / 官方文档**
  逐条核对过，但**没有在真实 OpenCode 会话里跑过一次完整循环**。
- ⚠️ `templates/` 目录里的文件是**参考素材**（一份可编译的插件骨架 + 几段配置文本），
  放在这里是**给你的 OpenCode 当参考资料、少走弯路**，不是替你完成的实现。
  完全可以只用本文档正文、由你的 OpenCode 从零写。

---

## 0.1 怎么用这份文档（你的实际工作流）

你说的是"把文档投喂给 OpenCode，让它接起来干活"。那就照这个来——
下面这段是**可以直接复制粘贴给 OpenCode 的提示词**：

```text
请阅读这份《把 pi-autoresearch 的方法论迁移到 OpenCode》文档，
在当前项目里实现一个 autoresearch 自主实验循环。

严格按文档 §3 的三档路径推进，不要一次做完：

第一步（只做 L0）：
  1. 把文档 §4.1 的 AGENTS.md 区块追加到项目的 AGENTS.md 末尾。
  2. 按文档 §4.2 / §4.3 / §4.4 放置 .opencode/commands/autoresearch.md、
     .opencode/agents/autoresearch.md、.opencode/skills/autoresearch/SKILL.md。
  3. 创建 .auto/measure.sh、.auto/prompt.md、.auto/config.json（内容按文档 §6 清单填）。
  4. 先问我三件事，问完就停下来：
     - 目标是什么？（优化什么、什么负载）
     - 主指标叫什么、单位、方向是 lower 还是 higher 更好？
     - 允许改哪些文件？哪些绝对不能碰？
  5. 我回答后你写好 .auto/measure.sh 和 .auto/prompt.md，然后**停下来**，
     让我先手动跑一轮验证。

第二步（L0 跑通后）：按文档 §4.5 的契约实现 .opencode/plugins/autoresearch.ts。
  参考素材在文档 §4.5 提到的 templates/ 目录，但你要按本项目的实际情况改写，
  不要照抄。

硬约束（文档 §1.2 的六条不变量，逐条满足）：
  - 指标机器可读，判定不由你（LLM）下结论
  - 每次尝试要么提交、要么归档+回滚，没有第三种状态
  - 工作区每轮都从上一个已采纳状态出发
  - 续跑用 harness 原生边界，不用定时器、不注入"请继续"消息
  - 中断即暂停，绝不自动重启
  - 上下文压缩后从 .auto/ 文件重建状态
  - 绝不能通过修改 .auto/measure.sh 来让指标好看
```

---

## 0.2 可行性评估（结论先行）

| 维度 | 结论 | 依据 |
|---|---|---|
| **理论可迁移性** | 🟢 **高** | 六条不变量里，①③⑥ 与 harness 完全无关；②④⑤ 在 OpenCode v2.6.3 都有对应原语 |
| **OpenCode 原语覆盖度** | 🟢 **够用** | 自定义工具、`session.idle` 事件、`session.prompt()` 续跑、系统提示注入、确定性压缩、免审批钩子、Automations 定时——**全部具备** |
| **实现工作量** | 🟡 **中等** | 难点不在写代码，在"续跑边界"和"状态重建"两处的边界条件（防重入、防自旋、压缩后恢复） |
| **最大不确定性** | 🟡 **`session.idle` → `session.prompt()` 的续跑语义** | 这是 OpenCode 侧最需要实测的一环：会不会重入、会不会自旋、用户发消息时如何反应 |
| **公司环境适配** | 🟢 **可行** | OpenCode 原生，无需引入 pi；git + shell 是公司环境本来就有的 |
| **闲时无人值守** | 🟡 **有实验性依赖** | Automations 是 `/api/experimental/*`，API 可能变；稳妥路线是 cron + `opencode run` |

**最小验证路径（半天就能出结论）**：

1. 装上 `.opencode/plugins/autoresearch.ts`，跑一次 `experiment`——验证"裁判 + git 账本"这一层
   （这是整套东西的价值所在，也是最容易验证的）。
2. 打开 `session.idle` → `session.prompt()` 续跑——验证"自动循环"这一层。
3. 跑 3 轮，看 `.auto/log.jsonl` 是否账目清晰、git 是否每个 keep 一个干净 commit。

第 1 步如果通过，这套方法论就已经在你的环境里成立了；第 2 步只是让它自动跑起来。

---

## 0.3 三十秒版

pi-autoresearch 不是一个"搜索工具"，是一台**闭环优化器**。它能被拆成 6 个部件：

```text
  ① 目标契约  ② 确定性裁判  ③ git 账本  ④ 生命周期状态机  ⑤ 续跑边界  ⑥ 护栏
```

其中 **①③⑥** 跟 harness 完全无关（任何能跑 shell 和 git 的地方都能用），
**②④⑤** 需要 harness 提供钩子。OpenCode v2.6.3 提供的钩子**恰好够用**：

| 需要的能力 | OpenCode 原语 | 够不够 |
|---|---|---|
| 提供自定义工具（当"裁判"） | 插件 `tool: { ... }` | ✅ 完全够 |
| 感知"这一轮结束了" | 插件 `event` hook → `session.idle` | ✅ 够 |
| 触发下一轮（续跑） | SDK `client.session.prompt()` | ✅ 够（需自建边界） |
| 注入系统提示 | `experimental.chat.system.transform` | ✅ 够 |
| 确定性压缩摘要 | `experimental.session.compacting` | ✅ 够 |
| 压缩后自动续跑 | `experimental.compaction.autocontinue` | ✅ 够 |
| 无人值守免审批 | 插件 `permission.ask` + agent `permissions` | ✅ 够 |
| 闲时/定时跑 | **Automations**（experimental REST API） | ⚠ 实验特性 |
| 领域知识（目标/指标） | `.opencode/agents/*.md` + `.opencode/skills/*/SKILL.md` | ✅ 够 |
| 会话剧本 | `AGENTS.md` + `.auto/prompt.md` | ✅ 够 |

**结论**：迁移可行，而且比在 pi 上做还简单——因为 OpenCode 没有 pi 那套
"会话树自定义条目"，日志直接落文件即可，少一层同步。

---

## 1. 方法论本体：pi-autoresearch 强在哪

这一节刻意**不涉及任何 pi 专有 API**，只讲可迁移的原则。

### 1.1 闭环优化器的 6 个部件

```text
┌────────────┐   改代码    ┌─────────────┐   METRIC   ┌──────────┐
│  ① 目标契约 │ ─────────▶ │ ② 确定性裁判 │ ─────────▶ │ ③ 账本   │
│ 目标/指标/  │            │ 跑基准+判定  │            │ git 提交 │
│ 作用域/约束 │            │ (不是 LLM)   │            │ 或归档   │
└────────────┘            └─────────────┘            └──────────┘
      ▲                        │                        │
      │                        ▼                        ▼
      │                   ┌─────────────┐          ⑥ 护栏
      └───────────────    │ ④ 生命周期  │◀───────── 预算/防作弊/
             ⑤ 续跑边界   │  off/paused/on│            暂停语义
             (harness 提供)└─────────────┘
```

| 部件 | 职责 | 谁做（迁移后） |
|---|---|---|
| ① 目标契约 | 目标、指标、作用域、禁改清单、约束 | **人/AI 写一次**，落成文件 |
| ② 确定性裁判 | 跑基准、解析指标、按规则判定 | **插件里的工具**（必须是代码） |
| ③ git 账本 | keep 提交 / discard 归档+回滚 | **插件里的工具**（git 命令） |
| ④ 生命周期状态机 | on/paused/off、停止条件、预算 | **插件里的状态机**（纯函数最稳） |
| ⑤ 续跑边界 | "再来一轮"的触发信号 | **插件 hook + SDK** |
| ⑥ 护栏 | 不许改基准、迭代上限、中断即暂停 | **规则 + 权限 + 配置** |

### 1.2 六条不变量（迁移验收标准）

这六条是**与 harness 无关**的。迁移到任何新平台，只要这六条守住了，
系统就还是一个可信的闭环优化器；守不住，就只是个"让 LLM 反复试"的玩具。

> **I1 · 指标必须机器可读，判定不能由 LLM 说了算。**
> 基准脚本输出 `METRIC name=number` 行。LLM 负责"改代码"和"提假设"，
> **不负责给自己打分**。否则模型会倾向于宣布"我成功了"。

> **I2 · 每次尝试只有两种归宿：被采纳（提交）或被归档（存档+回滚）。**
> 没有第三种状态。失败的尝试也必须留痕——不记失败就学不到东西。

> **I3 · 工作区永远从"上一个已采纳状态"出发。**
> 这是**因果性**的保证：这一轮测到的指标，必须只反映这一轮的改动。
> 否则指标会被历史改动污染，实验结论作废。

> **I4 · 续跑必须是 harness 的原生边界，不能靠定时器或注入"请继续"消息。**
> 定时器会在模型还在思考时插一脚；注入的"继续"消息会污染对话历史。
> 正确做法是 harness 自己提供的"这一轮结束了，可以再来一轮"信号。

> **I5 · 中断 ≠ 失败。停止必须是显式、可持久化的。**
> 用户按 Esc / CI 超时 = **暂停**，不是"这一轮失败了"。
> 暂停状态要跨重启保留，且**绝不自动重启**。

> **I6 · 上下文压缩后必须能从文件重建状态。**
> 不能依赖"碰巧幸存下来的对话"。进度写在文件里，压缩后重新读文件。

### 1.3 三个反模式（迁移时最容易被 AI 写坏的地方）

| 反模式 | 症状 | 后果 |
|---|---|---|
| **LLM 自我记账** | 让模型自己写日志、自己判断 keep/discard | 模型会挑对自己有利的记录，账本失真 |
| **只记成功** | 失败/崩溃不落日志 | 学不到失败原因，退化成随机漫步 |
| **优化到噪声里** | 指标抖动 3% 也当成收益 | 越优化越差。必须用 MAD 置信度区分 |

第三点在 pi-autoresearch 里由 **MAD 置信度**兜底：

```text
noiseFloor = min( MAD(所有指标值), median(相邻步长差) )
confidence = |最佳改进 − 上一次最佳| / noiseFloor

≥ 2.0×  🟢 大概率是真收益
1.0–2.0× 🟡 高于噪声但边际
< 1.0×   🔴 在噪声内，别信它
```

> `min` 的用意：单调改进会把 MAD 撑大，导致"最后一步的小抖动"看起来像巨大增益。
> 取 min 把这种"趋势性大 MAD"压下去，让真实的边际收益暴露出来。

---

## 2. 能力映射：pi 机制 → OpenCode 原语

### 2.1 总表

| pi-autoresearch 机制 | pi 的实现 | OpenCode 对应物 | 迁移难度 |
|---|---|---|---|
| `experiment_set` 工具 | `registerGatedTool` | 插件 `tool: { experiment_set: tool({...}) }` | 🟢 低 |
| `experiment` 工具（跑基准+判定+记账） | `registerGatedTool` | 插件 `tool: { experiment: tool({...}) }` | 🟢 低 |
| 工具门控（非模式内不暴露） | `defaultActive:false` + `setActiveTools` | agent `permissions` 收紧工具集 / `tool.definition` hook 改描述 | 🟡 中 |
| 生命周期状态机 | `loop.ts`（纯函数） | **照抄一份纯函数** `loop.ts` 即可，零依赖 | 🟢 低 |
| 续跑边界 | pi 原生 `{continue:true}` | 插件 `event` hook 收 `session.idle` → `client.session.prompt()` | 🟡 中 |
| 系统提示注入 | `before_agent_start` | `experimental.chat.system.transform` | 🟢 低 |
| 确定性压缩 | `session_before_compact` | `experimental.session.compacting` | 🟢 低 |
| 压缩后自动续跑 | `turn_end` → `continue{compact:true}` | `experimental.compaction.autocontinue` | 🟡 中 |
| 无人值守免审批 | 无对应 | `permission.ask` hook + agent `permissions` | 🟢 低 |
| 会话日志（主数据） | Pi 会话树 custom entries | **退化成 `.auto/log.jsonl` 文件**（更简单） | 🟢 低 |
| `/autoresearch` 命令 | `registerCommand` | `.opencode/commands/autoresearch.md` | 🟢 低 |
| 领域知识 skill | `skills/*/SKILL.md` | `.opencode/skills/<id>/SKILL.md` | 🟢 低 |
| `.auto/` 会话文件 | 扩展读文件 | 一模一样 | 🟢 低 |
| 闲时/定时跑 | 无 | **Automations**（experimental REST） | 🟡 中 |
| Git 账本协议 | `attempts.ts` | 一模一样（纯 git 命令） | 🟢 低 |

### 2.2 六个"必须重新设计"的点

**① 日志主数据从"会话树"退化为"文件"。**
pi 有 `pi.appendEntry()` 可以往会话树写自定义条目，`/tree`/`/fork` 会自动跟随。
OpenCode 没有等价物——**但这反而是简化**：直接用 `.auto/log.jsonl`（append-only JSONL）当唯一真相。
代价：失去"会话树自动回退"，换来"任何工具都能读"。用 git 管代码、用文件管实验历史，各司其职。

**② 续跑边界要自己建（这是迁移的主要工程量）。**
pi 的 `{ continue: true }` 是 harness 原生的。OpenCode 需要这样接：

```text
插件 event hook 收到 session.idle
        │
        ├─ 检查：本轮有没有落过实验？（读 .auto/log.jsonl 尾部）
        ├─ 检查：预算/连续失败/是否被暂停
        │
        └─ 都过了 → client.session.prompt({ sessionID, agent: "autoresearch",
                                             parts: [{ type: "text", text: "<下一轮提示>" }] })
                    ↑ 这就是 OpenCode 版的 "continue: true"
```

> ⚠️ 三个必须处理的细节：
> 1. **不能重入**：`session.idle` 可能因用户发消息也触发。要用"本轮是否落过实验"做闸门。
> 2. **要防自旋**：若 `session.prompt()` 失败或模型不再产出实验，必须有 maxIterations 与失败连击上限。
> 3. **要能暂停**：写一个 `.auto/state.json`（`paused: true`），hook 读到就停。

**③ 权限模型完全不同，且无人值守时必须显式放行。**
pi 是"工具级 hint"；OpenCode 是 `action / resource / effect` 三元组（`allow|ask|deny`）。
无人值守跑时，凡是 `effect: "ask"` 的操作都会**卡住等人**——在 CI 里就是挂死。
所以：

```jsonc
// .opencode/agents/autoresearch.md 的 frontmatter
permissions:
  - action: "shell"
    resource: "*"
    effect: "allow"
  - action: "edit"
    resource: "*"
    effect: "allow"
  - action: "webfetch"
    resource: "*"
    effect: "deny"
```

或者在插件里用 `permission.ask` hook 统一放行（更可控）：

```ts
"permission.ask": async (input, output) => {
  if (ALLOWLIST.has(input.action)) output.status = "allow"
}
```

**④ `/autoresearch` 命令在 OpenCode 里只是"一段 prompt 模板"。**
它**不会**自己循环。命令 = 模板（`$ARGUMENTS` / `$1` / `!`backtick``）。
真正的循环靠 ⑤（续跑边界）或 §5 的调度器。

**⑤ 工具门控要换实现。**
pi 用 `defaultActive:false` + `setActiveTools`。OpenCode 里更简单：
直接给 `autoresearch` 这个 agent 配 `permissions`，让"普通会话"根本看不到 `experiment` 工具——
或者干脆让 `experiment` 工具**自己检查会话是否处于 autoresearch 模式**，不在就报错。

**⑥ 压缩的接法不同。**
pi 是 `session_before_compact` 返回一个替换摘要；OpenCode 是
`experimental.session.compacting` → `output.context.push(...)` 或 `output.prompt = ...`。
语义等价，接口名字不同。

---

## 3. 三档落地路径

按"从便宜到完整"排。**建议从 L0 开始，跑通一次再上 L1。**

| 档位 | 需要写什么 | 得到什么 | 工作量 |
|---|---|---|---|
| **L0 · 纯提示词** | `AGENTS.md` 一段 + 一个 command + `measure.sh` | 手动一轮轮迭代，账本靠 git commit message | 30 分钟 |
| **L1 · 插件** | 一个 `.opencode/plugins/autoresearch.ts` | 确定性裁判 + 自动 keep/discard + 自动续跑 | 半天（AI 写） |
| **L2 · 闲时** | 一个 Automation 或一个 cron 脚本 | 无人值守定时跑 | 1 小时 |

**L0 立刻可用的最小闭环**（不写任何代码）：

```bash
# 1) 建会话目录
mkdir -p .auto
cat > .auto/measure.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# ---- 换成你的基准 ----
pnpm test 2>&1 | tail -5
echo "METRIC total_ms=15200"      # 必须：主指标
EOF
chmod +x .auto/measure.sh

# 2) 在 OpenCode 里
#    /autoresearch 优化 pnpm test 的耗时
# 3) agent 改代码 → 跑 ./.auto/measure.sh → 读 METRIC → 提交或回滚
```

**L1 的插件契约**（模板见 §4.5）：

```text
工具 experiment(description, hypothesis?, command?)
  → 跑 .auto/measure.sh（或 command）
  → 解析 METRIC 行
  → 对比 baseline / best
  → keep: git add(排除 .auto) + git commit
    discard/crash: 存 refs/autoresearch/attempts/<N> + 回滚工作区
  → 追加一行到 .auto/log.jsonl
  → 返回简短结论给模型

钩子 event(session.idle)
  → 本轮落过实验 && 未超预算 && 未暂停
  → client.session.prompt(...) 续下一轮
```

---

## 4. 模板包（可直接复制）

模板文件都在 `ai/docs/opencode-autoresearch/templates/`，**把整个目录拷进你的项目**即可：

```bash
cp -r ai/docs/opencode-autoresearch/templates/. <你的项目>/
# 得到：
#   AGENTS.autoresearch.md      → 合并进项目的 AGENTS.md
#   .opencode/commands/autoresearch.md
#   .opencode/agents/autoresearch.md
#   .opencode/skills/autoresearch/SKILL.md
#   .opencode/plugins/autoresearch.ts      (L1，可选)
#   .auto/measure.sh  .auto/prompt.md  .auto/config.json
#   README.md                   → 落地步骤
```

### 4.1 `AGENTS.md` 区块（最高性价比，先做这个）

这是**唯一必须做**的文件。它把"六条不变量"变成模型每轮都会看到的规则。

```markdown
## Autoresearch Mode

当会话处于 autoresearch 模式时（由 `/autoresearch` 命令或 autoresearch skill 激活），
你是一个**实验员**，不是一个聊天机器人。循环规则：

1. **先定目标再动手**：目标、指标、作用域写在 `.auto/prompt.md`。
   读它，不要凭记忆。
2. **你只改代码和提假设；你不自己打分。**
   跑基准、读 METRIC、判定 keep/discard 是 `experiment` 工具的职责。
   不要用普通 shell 手工跑基准再自己宣布成功——那会绕过记账。
3. **每轮流程**：改一处 → 调 `experiment` → 读它的判定 → 下一轮。
   判定是 keep 就基于它继续改进；是 discard 就换一个思路（看 Discard reason）。
4. **禁止改动 `.auto/measure.sh` 和 `.auto/checks.sh`**。它们是裁判，改它们等于作弊。
5. **禁止为了指标好看而降低正确性**。`checks.sh` 失败 = 本轮作废。
6. **不要向用户确认是否继续**。这是自主循环，只有中断才停。
7. **每次实验都要写 `hypothesis`**：为什么你认为这次改动会改善指标。
   看不到结果就写好的假设，实验就没有信息量。
8. **记录学习**：每轮用 `prev_learning` 写下上一轮的结论；
   重要结论写进 `.auto/prompt.md` 的 "What's Been Tried"（上下文压缩后靠它恢复）。
9. **超预算就停**：达到 `.auto/config.json` 的 `maxIterations` 或连续失败上限时立即停止。
10. **中断即暂停**：被打断后不要自行重启，等待显式恢复。
```

### 4.2 命令 `.opencode/commands/autoresearch.md`

```markdown
---
description: 启动或恢复一个自主实验循环（改代码 → 跑基准 → 判定 → 循环）
---

进入 autoresearch 模式。目标：$ARGUMENTS

按顺序做：

1. 读 `.auto/prompt.md`（不存在就创建它：目标/指标/作用域/禁改清单/约束）。
   读 `.auto/config.json` 了解预算和指标配置。
2. 读 `.auto/log.jsonl`（如果有）——了解已经试过什么、当前基线和最好成绩是多少。
   不要重复已经失败且没有新想法的尝试。
3. 如果没有基准脚本，提示用户创建 `.auto/measure.sh`（或从目标推断一个），
   确认它输出 `METRIC <name>=<number>`。
4. 调用 `experiment_set` 记录本会话的指标定义与方向（lower/higher）。
5. 立刻执行第一轮：改代码 → 调 `experiment`。
6. 之后持续循环：每轮一个假设、一次改动、一次 `experiment`。
   不要停下来问用户，除非遇到 `experiment` 报错或达到预算上限。
```

### 4.3 Agent `.opencode/agents/autoresearch.md`

```markdown
---
description: 自主实验循环执行者——改代码、跑基准、按指标判定、循环迭代
mode: primary
permissions:
  - action: "shell"
    resource: "*"
    effect: "allow"
  - action: "edit"
    resource: "*"
    effect: "allow"
  - action: "webfetch"
    resource: "*"
    effect: "deny"
---

你是一个自主实验循环的执行者。

你唯一的目标是**改善 `.auto/prompt.md` 里定义的那个指标**。
你通过反复"改代码 → 跑基准 → 看判定"来达成它。

硬规则：
- 判定只能来自 `experiment` 工具的输出，不要自己下结论。
- 不许改 `.auto/measure.sh` / `.auto/checks.sh`。
- 不许为了让指标好看而牺牲正确性。
- 不许跳过 `experiment` 工具直接跑基准脚本。
- 每轮先写 `hypothesis` 再改代码。
- 连续两次 discard 且没有新思路时，换一个方向（读 `.auto/ideas.md` 或调整思路），
  不要在同一个坑里反复试。
- 达到预算上限立即停止并总结：改了什么、指标从多少变成多少、下一步建议。

停止条件（命中任一即停，并输出总结）：
- 达到 `.auto/config.json` 的 `maxIterations`
- 连续失败次数超过配置上限
- 用户中断
```

### 4.4 Skill `.opencode/skills/autoresearch/SKILL.md`

Skill 的作用是**"教 agent 怎么建会话"**——和 pi-autoresearch 的 `autoresearch-create` 同位。
细节见模板文件本身。

### 4.5 插件 `.opencode/plugins/autoresearch.ts`（L1）

这是**唯一需要写代码**的部分，但它很短（模板约 200 行），而且它承载了全部价值：
确定性裁判 + git 账本 + 续跑边界。AI 照着下面的契约写一遍就行：

```ts
// 契约（模板见 templates/.opencode/plugins/autoresearch.ts）
import type { Plugin } from "@opencode-ai/plugin"
import { tool } from "@opencode-ai/plugin/tool"

export const AutoresearchPlugin: Plugin = async ({ client, $, directory, worktree }) => ({
  // ① 裁判工具
  tool: {
    experiment_set: tool({ description: "...", args: {...}, async execute(args, ctx) { ... } }),
    experiment:      tool({ description: "...", args: {...}, async execute(args, ctx) { ... } }),
  },

  // ② 续跑边界
  event: async ({ event }) => {
    if (event.type !== "session.idle") return
    // 本轮落过实验？未超预算？未暂停？
    // → await client.session.prompt({ sessionID, agent: "autoresearch", parts: [...] })
  },

  // ③ 确定性压缩
  "experimental.session.compacting": async ({ sessionID }, output) => {
    output.context.push(读 .auto/prompt.md + .auto/log.jsonl 尾部)
  },

  // ④ 无人值守免审批
  "permission.ask": async (input, output) => { ... },
})
```

**`experiment` 工具必须遵守的 6 条**（这是 I1/I2/I3 的代码化）：

1. 只跑 `.auto/measure.sh`（存在时），**拒绝**其他命令——防绕过。
2. 解析 `METRIC name=number`；**缺必需指标就报错、不落日志、不动 git**。
3. 第一次成功 = baseline。之后比 best 好 = keep，否则 discard。
4. keep → `git add -A -- . ':(exclude,glob)**/.auto'` + `git commit`。
5. discard/crash → `git commit-tree` 存到 `refs/autoresearch/attempts/<N>`，
   再 `git reset` + `git checkout` + `git clean -fdq`（排除 `.auto`）回滚。
6. 无论成败都追加一行到 `.auto/log.jsonl`。

---

## 5. "闲时跑"的三种实现

你想让 AI 在**闲时**自动做这类工作。OpenCode 有三种档位：

### A. Automation（官方 experimental，最优雅）

OpenCode 内置了 **Automations**：定时 / cron / 事件触发，可以发 prompt、跑 shell、跑 Code Mode。
API（从 v2.6.3 二进制里提取的完整 schema）：

```text
POST /api/experimental/automation
{
  "name": "autoresearch-nightly",
  "directory": "/abs/path/to/project",     // 可选，限定在某个项目
  "trigger": { "type": "every", "every": "1 hour", "tz": "Asia/Shanghai" },
  //        或 { "type": "cron", "cron": "0 9 * * 1-5", "tz": "..." }
  //        或 { "type": "at", "at": "2026-10-27T09:00" }
  //        或 { "type": "event", "server": "...", "event": "..." }   // MCP push
  "action": { "type": "prompt", "prompt": "/autoresearch 继续上一轮优化",
              "to": { "session": "<sessionID>", "agent": "autoresearch" } }
  //        或 { "type": "shell", "command": "..." }
  //        或 { "type": "code", "code": "..." }
}
```

管理接口：`GET/PATCH/DELETE /api/experimental/automation[/{id}]`，
另有 `/{id}/pause`、`/{id}/resume`、`/{id}/run`（立即跑一次）。

> ⚠️ `experimental` 前缀 = API 可能变。用之前先在 `opencode service` 上验证。
> 另外 `automations` 在 `opencode.json` 里只是个 **boolean 开关**（默认 true）。

### B. cron + `opencode run`（最土但最可靠，CI 友好）

```bash
#!/usr/bin/env bash
# .auto/cron-loop.sh —— 放进 crontab：*/30 * * * * /path/.auto/cron-loop.sh
set -euo pipefail
cd "$1"
n=$(wc -l < .auto/log.jsonl 2>/dev/null || echo 0)
max=$(grep -o '"maxIterations": *[0-9]*' .auto/config.json 2>/dev/null | grep -o '[0-9]*' || echo 20)
[ "$n" -ge "$max" ] && exit 0

# 用同一个 session 续跑，模型能看到上一轮的全部历史
opencode run --session "${AUTORESEARCH_SESSION:-ses_xxx}" \
  --agent autoresearch \
  "继续 autoresearch 循环：读 .auto/log.jsonl 尾部，挑一个还没试过的思路，先写 hypothesis 再改代码，然后调 experiment 工具。"
```

> 用 `--session` 固定会话 id，模型才能带着历史继续；
> 但**跨轮的历史会越来越长**，所以要配合 §2.2-⑥ 的确定性压缩，或定期开新 session。

### C. 后台 session + `session.prompt()` 循环（最像 pi-autoresearch）

不做定时，而是**让会话自己续自己**：插件的 `session.idle` hook 里调 `session.prompt()`。
这是 L1 插件的自然延伸——§4.5 的骨架已经包含它。
适合"启动后一直跑，人不在场"的场景；停止靠 `.auto/state.json` 里的 `paused` 标记。

---

## 6. 落地清单（照着做）

**第 0 步 · 安全先行**
- [ ] 准备一个**专用分支或 worktree**，别在脏工作区跑（`git clean` 会删未跟踪文件）
- [ ] 先 commit 掉手头的所有改动
- [ ] 确认 `.auto/` 已进 `.git/info/exclude`（插件会自动做，手动做也行）

**第 1 步 · L0 跑通一次（30 分钟）**
- [ ] 建 `.auto/measure.sh`，确认它输出 `METRIC xxx=123`
- [ ] 建 `.auto/prompt.md`（目标/指标/作用域/禁改）
- [ ] 把 §4.1 的 `AGENTS.md` 区块合并进项目 `AGENTS.md`
- [ ] 放上 `.opencode/commands/autoresearch.md` 和 `.opencode/agents/autoresearch.md`
- [ ] 在 OpenCode 里 `/autoresearch <目标>`，**手动**跑完 2–3 轮
- [ ] 验收：每轮都有一次 commit 或一次明确的 discard + 回滚

**第 2 步 · L1 装上裁判（半天）**
- [ ] 放 `.opencode/plugins/autoresearch.ts`
- [ ] `/reload` 后确认 agent 能看到 `experiment` 工具
- [ ] 验收：故意把 measure.sh 改坏，看它是否**拒绝记账**（I1）
- [ ] 验收：故意做一次更差的改动，看它是否**自动回滚**（I3）

**第 3 步 · 续跑（半天）**
- [ ] 启用 `session.idle` → `session.prompt()` 续跑
- [ ] 验收：不碰键盘，看它能不能自己跑满 `maxIterations`
- [ ] 验收：中断它，确认它**停下且不自动重启**（I5）

**第 4 步 · 闲时**
- [ ] 选 A/B/C 之一
- [ ] 设定预算（`maxIterations` + 单次 `timeout` + API 额度上限）
- [ ] 验收：连续跑一晚上，账本没有错乱

**第 5 步 · 加护栏**
- [ ] `permission.ask` 统一放行必要动作、拒绝 `webfetch`/`browser`
- [ ] `measure.sh`/`checks.sh` 设为只读（插件层面拒绝改）
- [ ] 写 `.auto/config.json`：`maxIterations`、`timeGoalSeconds`、`minDeltaPercent`

---

## 7. 风险与坑

| 风险 | 说明 | 对策 |
|---|---|---|
| **工作区被清空** | discard 会 `git clean -fdq`，删掉所有未跟踪文件 | 专用分支/worktree；跑前 commit 干净 |
| **无关文件被卷进 commit** | keep 时 `git add -A` 会带上工作区里其他改动 | 保持工作区干净；或让插件只 add 白名单路径 |
| **指标被"优化"坏** | agent 偷偷改基准或降低正确性 | 插件拒绝改 measure.sh；`checks.sh` 做背压 |
| **优化到噪声里** | 指标抖动被当成收益 | 看 MAD 置信度；`minDeltaPercent` 按实测 A/A 抖动设（0.5%–2%） |
| **无人值守卡死** | OpenCode 的 `ask` 权限会等人 | agent 里显式 allow/deny；或 `permission.ask` hook |
| **续跑自旋** | idle hook 反复触发，模型不动 | 闸门=本轮落过实验；再加 maxIterations 与失败连击上限 |
| **上下文爆炸** | 多轮历史越来越长 | 确定性压缩（§2.2-⑥）+ 每轮把结论写进 `.auto/prompt.md` |
| **成本失控** | 无人值守 = 无限烧钱 | `maxIterations` + 单轮 timeout + provider 侧额度上限 |
| **Automation API 变** | experimental 前缀 | 封装成脚本，别把核心逻辑绑死在这 |

---

## 附录 A：OpenCode v2.6.3 能力清单（实测）

| 能力 | 位置 / 形式 | 备注 |
|---|---|---|
| Agent | `.opencode/agents/<name>.md`、`~/.config/opencode/agents/` | frontmatter: description / mode / model / permissions / steps / hidden / color / disabled / request；**正文即 system prompt** |
| Command | `.opencode/commands/<name>.md`、`~/.config/opencode/commands/` | frontmatter: description / agent / model / subagent；正文是模板；支持 `$ARGUMENTS`、`$1`、`!`backtick`` |
| Skill | `.opencode/skills/<id>/SKILL.md`、`~/.config/opencode/skills/` | frontmatter: name / description |
| 指令 | `AGENTS.md`（无则回退 `CLAUDE.md`） | 全局 → 根 → 逐级向下；按目录懒加载 |
| 插件 | `.opencode/plugins/*.ts|*.js/目录`、`~/.config/opencode/plugins/` | 可加 tool / hook / command / agent |
| 插件工具 | `tool({ description, args: zodShape, execute(args, ctx) })` | ctx: sessionID / messageID / agent / directory / worktree / abort / metadata / ask |
| 插件事件 | `event({ event })` | `session.idle`、`session.status`、`session.compacted`、`message.updated` 等 |
| 插件钩子 | `chat.message` / `chat.params` / `tool.execute.before|after` / `permission.ask` / `command.execute.before` / `tool.definition` | |
| 插件实验钩子 | `experimental.chat.system.transform` / `experimental.chat.messages.transform` / `experimental.session.compacting` / `experimental.compaction.autocontinue` | 注入提示与确定性压缩 |
| 续跑 API | `client.session.prompt({ sessionID, agent?, parts? })` | v2 SDK；`promptAsync` 为异步版 |
| 自动化 | `POST /api/experimental/automation` | trigger: at/every/cron/event；action: prompt/shell/code |
| 权限 | `{ action, resource, effect: allow|ask|deny }` | agent frontmatter 或 config `permissions` |
| 无头运行 | `opencode run "<prompt>"`、`--session`、`--agent`、`--auto` | CI/脚本友好 |
| 后台服务 | `opencode service`、`opencode serve` | 长驻 |

## 附录 B：本文断言的来源

- **OpenCode 侧**：本机 OpenCode v2.6.3 二进制内嵌 JSON Schema（`https://opencode.ai/config.json`）、
  `@opencode-ai/plugin@1.14.20` 的 `index.d.ts` / `tool.d.ts`、
  `@opencode-ai/sdk@1.14.20` 的 v2 `types.gen.d.ts` / `sdk.gen.d.ts`、
  官方文档站 `opencode.ai/docs/*`，以及 `opencode debug config` / `opencode debug agents` 的实际输出。
- **pi-autoresearch 侧**：v2.4.0 源码（`loop.ts` / `attempts.ts` / `index.ts` / `session-log.ts`），
  以及本机实测（状态机驱动 + git 协议 + RPC 模式跑通一次完整会话）。
  详见 [pi-autoresearch-internals.md](./pi-autoresearch-internals.md)。
