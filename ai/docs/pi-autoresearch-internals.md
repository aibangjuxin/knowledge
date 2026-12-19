# pi-autoresearch 原理与内部实现

> pi 扩展 **autonomous experiment loop**——**试一个想法 → 量化度量 → 保留有效 / 回滚无效 → 无限循环**。
> 上游：<https://github.com/davebcn87/pi-autoresearch> ｜ 站点：<https://davebcn87.github.io/pi-autoresearch/>
> 灵感来源：[karpathy/autoresearch](https://github.com/karpathy/autoresearch)

> **配套阅读**
> [pi-autoresearch 使用手册](./pi-autoresearch.md) 讲**怎么用**（命令、参数、模板、故障排查）；
> 本文讲**它到底怎么工作**——源码级原理、状态机、判定算法、git 账本协议，以及本机的一次实测复盘。

本文基于**本机已安装版本 v2.4.0**（`~/.pi/agent/npm/node_modules/pi-autoresearch`），
所有结论均来自阅读源码 + 在本机实跑验证（验证数据见 [§12](#12-本机实测跑通了一次完整会话)）。

---

## 0. 三十秒版

**它不是"搜索引擎"，是一个闭环优化器（closed-loop optimizer）。**

普通 coding agent 是"你问一句、它答一句"；pi-autoresearch 在 pi 这层加了一个**会自己往下走的回路**：

```text
     ┌──────────────────────────────────────────────────────────┐
     │                                                          │
     ▼                                                          │
  LLM 改代码 ──▶ experiment 工具 ──▶ 跑基准 ──▶ 解析 METRIC      │
  (只负责"改"和"猜")            (扩展负责)  (裁判)   (指标)       │
     │                                                          │
     │                                                          │
     ├── keep    ──▶ 只提交纯代码进 git，写进 Pi 会话树 ─────────┤
     │                                                          │
     └── discard ──▶ 尝试存进 git ref ──▶ 工作区回滚到上一个 keep │
                    (cherry-pick 可取回)                          │
     ▲                                                          │
     └──────────────────────────────────────────────────────────┘
              ↑ 由 Pi 的原生 { continue: true } 边界驱动（不是定时器！）
```

三个角色分工得很干净：

| 角色 | 谁扮演 | 干什么 |
|---|---|---|
| **实验员** | LLM | 改代码、提出假设（`hypothesis`）、根据上一轮结果调整方向 |
| **裁判** | `experiment` 工具 | 跑基准、解析指标、按规则判 keep/discard/crash |
| **账本** | 扩展 + git + Pi 会话树 | 记结果、提交/回滚代码、支撑上下文压缩与跨会话恢复 |

**关键设计取舍：LLM 不许自己记账，也不许自己判定。**
它只能调 `experiment` 工具（`destructiveHint: true`），判定逻辑全在 TypeScript 里。
这样做的结果是：模型再"不听话"也破坏不了账本的一致性。

---

## 1. 它在 Pi 生态里的位置

pi 是 **harness（外壳）**：模型是发动机，pi 提供会话、工具、压缩、树/分叉、UI。
pi-autoresearch 是装在 harness 上的一个**领域无关的插件**：

```text
┌─────────────────── pi (harness) ───────────────────┐
│  会话树 / 压缩 / /tree /fork / 工具注册 / TUI      │
│                                                    │
│   ┌──────────── pi-autoresearch ─────────────┐   │
│   │  2 个工具: experiment_set / experiment    │   │
│   │  1 个命令: /autoresearch (+8 子命令)      │   │
│   │  1 套状态机: loop.ts                     │   │
│   │  3 个 skill: create / finalize / hooks    │   │
│   └───────────────────────────────────────────┘   │
│                                                    │
│   ┌──────── pi-codemode-extension ──────────┐    │
│   │  把 read/write/bash/grep 包装成 exec 工具 │    │
│   └───────────────────────────────────────────┘    │
└────────────────────────────────────────────────────┘
```

> ⚠️ **已知冲突**：codemode 的 `exec` 工具和 autoresearch 的 `experiment` 工具会同时被暴露。
> 实测中 agent 仍能正确调用 `experiment`，但如果 agent 习惯性地用 `exec` 跑 bash，
> 会绕过"只允许跑 measure.sh"的守卫。详见手册 §18.2。

---

## 2. 源码地图

扩展本体 `extensions/pi-autoresearch/`，**共 7399 行 TypeScript**：

| 文件 | 行数 | 职责 |
|---|---:|---|
| `index.ts` | 4590 | 扩展入口：工具定义、UI（widget/overlay/browser）、命令、Pi 事件接线、判定逻辑 |
| `pareto.ts` | 451 | 多目标支配关系、ε-dominance 前沿、加权几何均值"knee" |
| `loop.ts` | 427 | **生命周期纯状态机**（event → step → effect），有 TLA+ 模型对应 |
| `projection.ts` | 314 | 把目标/权重投影成视图模型（TUI 与 dashboard 共用） |
| `jsonl.ts` | 310 | 日志条目解析、状态重建（会话树与文件共用一套语义） |
| `compaction.ts` | 276 | 确定性压缩摘要（不调 LLM，直接从文件合成） |
| `session-log.ts` | 204 | 会话树 ⇄ `.auto/log.jsonl` 镜像的对齐逻辑 |
| `hooks.ts` | 180 | before/after hook 的执行与 steer 消息生成 |
| `timing.ts` | 140 | `TIMING` 标记采集、嵌套 span 扣除、longest 计算 |
| `tips.ts` | 129 | 情境化"教练提示"（连续失败、跑太慢、缺假设…） |
| `shortcuts.ts` | 125 | 可选快捷键（默认全不绑定） |
| `commands.ts` | 83 | `/autoresearch` 子命令解析与补全 |
| `attempts.ts` | 82 | **git 账本协议**：keep 提交 / discard 存尝试 + 回滚 |
| `paths.ts` | 88 | `.auto/` 路径解析（新布局 + legacy `autoresearch.*` 兼容） |

Skills（`skills/`）：

| Skill | 作用 |
|---|---|
| `autoresearch-create` | 问清目标/指标/范围 → 写 `.auto/prompt.md` + `measure.sh` → 立刻开跑 |
| `autoresearch-finalize` | 把噪声分支整理成**可独立评审的干净分支**（一组改动一个分支） |
| `autoresearch-hooks` | 教用户写 `.auto/hooks/before.sh` / `after.sh`（附 10 个参考脚本） |

---

## 3. 分层：基建 vs 领域知识

这是整个项目最关键的一条设计原则：

| 层 | 内容 | 换领域要改吗 |
|---|---|---|
| **Extension**（基建） | 跑基准、解析指标、判定、提交/回滚、记账、UI、状态机 | ❌ 不用改 |
| **Skill**（领域知识） | 你的目标、用什么命令、指标叫什么、哪些文件能动 | ✅ 改这个 |
| **`.auto/prompt.md`**（会话记忆） | 目标 / 指标 / 作用域 / 禁改清单 / 已试过什么 / 死路 | ✅ 每次会话改 |

```text
   Extension (domain-agnostic)        Skill (per-domain)
 ┌──────────────────────────┐      ┌──────────────────────────┐
 │ experiment (auto-commit)  │◄─────│ command: pnpm test       │
 │ keep/discard 判定         │      │ metric: seconds (lower)  │
 │ widget + dashboard        │      │ scope: vitest configs    │
 │ loop.ts 状态机            │      │ ideas: pool, parallel…   │
 └──────────────────────────┘      └──────────────────────────┘
```

所以"自动在目录下面配置一些东西"这件事，实际由 **Skill 负责生成 `.auto/` 目录**，
Extension 只负责**消费**这些文件：

```text
.auto/
├── prompt.md    会话剧本（目标/指标/作用域/禁改/已试过）  ← 扩展读它注入 system prompt
├── measure.sh   基准脚本，必须输出 METRIC name=number     ← 扩展跑它
├── checks.sh    背压检查（测试/类型/lint），失败=回滚       ← 可选
├── ideas.md     想法池与死路                               ← 可选
├── config.json  maxIterations / workingDir / 策略 / 权重  ← 可选
├── log.jsonl    每次运行的镜像（主数据在 Pi 会话树里）      ← 扩展写
└── hooks/       before.sh / after.sh                      ← 可选
```

---

## 4. 核心机制一：生命周期状态机（`loop.ts`）

这是插件的心脏。整个生命周期是**一个纯函数**：

```text
   event ──▶ step(state, event) ──▶ new state
     ▲              │                    │
     │              ▼                    ▼
     │           effects              perform(effect)
     │        (想要做什么)         (index.ts：唯一做 I/O 的地方)
     └──────────────────────────────────────────┘
```

`step` 的三条纪律（源码注释里明确写了）：

1. **没有时钟**——不自己读时间，需要时间就让事件带进来；
2. **没有文件系统**——不碰磁盘；
3. **不认识 Pi**——只认识 `Event` 和 `Effect`。

好处：同一个 state + event 永远给同一个答案 → 每条转移都能一行测试、
能从 trace 重放、还能被 `formal/Loop.tla` 的 TLA+ 模型校验（`pnpm model`）。

### 4.1 三个相位

| phase | 含义 | 工具是否可见 |
|---|---|---|
| `off` | 完全关闭 | ❌ 不可见 |
| `paused` | 可见但停着（Esc 后 / 手动 pause） | ✅ 可见（可以手动跑一次试试） |
| `on` | 自主循环运行中 | ✅ 可见 |

`on` 态额外记住 5 个事实：`sinceCompaction`（压缩后跑了几次）、`resumes`（续跑次数）、
`logged`（上次结算后有没有落过实验）、`loggedThisTurn`、`compacted`、`staleAbort`。

### 4.2 事件与副作用

**Event（20 种）** 大致分四类：

| 类别 | 事件 |
|---|---|
| 会话 | `session_restored`、`files_observed`、`session_reloaded` |
| Pi 的运行 | `turn_end`、`agent_before_settle`、`agent_settled`、`session_compact`、`session_compact_failed` |
| 工具 | `experiment_initialized`、`experiment_logged` |
| 用户 | `create_skill_invoked`、`start_requested`、`pause_requested`、`off_requested`、`clear_requested`、`finalize_requested` |

**Effect（15 种）** 是状态机对世界的唯一诉求：
`abort`、`record`、`notify`、`notify_stopped`、`continue`、`repair_turn`、`reload_session`、
`announce_iteration`、`kickoff`、`clear_ui`、`clear_log`、`await_idle`、`load_finalize_skill`。

### 4.3 "无限循环"到底是谁实现的？—— **不是定时器！**

这是最容易误解的一点。README 里写 "Continuation uses Pi's native `{ continue: true }` boundary,
not timers or injected 'continue' messages"——**确实如此**。

真正的续跑链路：

```text
  agent 调 experiment 工具
        │
        ▼
  experiment 跑完 → dispatch({type:"experiment_logged"})   ──▶ 状态机记 logged=true
        │
        ▼
  Pi 这一轮 turn 结束 → dispatch({type:"turn_end"})
        │   状态机检查：loggedThisTurn && outcome==="completed"？
        │   → 若是：什么都不做（继续留给 agent_before_settle）
        ▼
  Pi 准备收尾 → dispatch({type:"agent_before_settle"})
        │   状态机检查：compacted || logged ?
        │   → 若是：产生 effect { type:"continue", turn, compact:false }
        ▼
  boundaryResult() 把它翻译成 Pi 认识的边界返回：
        { entries: [...], continue: true }     ← Pi 原生边界，模型接着跑下一轮
```

> **含义**：续跑是**会话层面的**（Pi 的 continuation 边界），不是"定时器每隔 N 秒戳一下模型"。
> 好处是：Esc、LLM 报错、上下文溢出、压缩，全部走 Pi 自己的原生恢复路径，
> 两套机制不会打架。

### 4.4 停止条件（谁能让它停下来）

| 触发 | 结果 | 状态 |
|---|---|---|
| 用户按 Esc | `agent_settled{aborted:true}` → `paused` | **持久暂停**，跨 reload 保留，绝不自动重启 |
| LLM 报错 / 重试耗尽 | `agent_before_settle{outcome!=="completed"}` → `paused` | 不用新 prompt 重开重试预算 |
| 手动 `/compact` | `session_compact{reason:"manual"}` → `paused` | 暂停等用户显式 resume |
| 达到 `maxIterations` | `experiment_logged{limitReached:true}` → `off` 或 `paused` | 停 |
| 续跑次数超限 | `resumes >= 200` | 停 |
| 连续失败超限 | `failureStreak > 20`（连续 discard/crash） | 停 |
| 删掉 `.auto/` 目录 | `files_observed{present:false}` → `off` | 停 |

> `LIMITS = { resumes: 200, failureStreak: 20 }` 是**兜底**，不是日常用的旋钮；
> 日常成本控制用 `.auto/config.json` 的 `maxIterations`。

### 4.5 工具门控（gated tools）

`experiment_set` / `experiment` 注册时带 `defaultActive: false`，只有进入 autoresearch 模式后
才被放进活动工具集：

```ts
const registerGatedTool = (tool) => {
  gatedToolNames.add(tool.name);
  pi.registerTool({ ...tool, defaultActive: false });   // ← 默认对模型不可见
};

const syncGatedTools = (enabled: boolean) => {
  const activeTools = new Set(pi.getActiveTools());
  for (const tool of gatedToolNames) {
    enabled ? activeTools.add(tool) : activeTools.delete(tool);
  }
  pi.setActiveTools([...activeTools]);
};
```

**含义**：在非 autoresearch 会话里，模型**根本看不到**这两个工具，不会误用。
而 `paused` 状态下工具仍然可见——方便你手动跑一次验证。

### 4.6 状态机实测（本机跑的）

直接 import `loop.ts`（Node 26 原生剥类型，需把文件拷出 `node_modules`）驱动一遍：

```text
=== PART 1: loop.ts state machine ===
init phase: off
after start_requested        -> phase: on      | effects: record,notify,kickoff
after experiment_initialized -> phase: on      | effects: record
after experiment_logged      -> logged: true   | effects: announce_iteration
after turn_end               -> phase: on      | effects:
after agent_before_settle    -> phase: on      | effects: continue     ← 自主续跑就在这里
after agent_settled(aborted) -> phase: paused  | effects: record       ← Esc = 暂停
after resume                 -> phase: on      | effects: record,notify,kickoff
```

第 5 行 `continue` 就是"无限循环"的全部魔法；第 6 行证明 **Esc = 暂停而不是失败**。

---

## 5. 核心机制二：`experiment` 工具的执行管线

这是插件干重活的地方。一次 `experiment` 调用会依次做：

```text
 1. 刷新配置          读 .auto/config.json 的策略/权重/上限（即时生效）
 2. 解析命令          默认 ./.auto/measure.sh；守卫：measure.sh 存在时只准跑它
 3. 前置检查          maxIterations 已满 → 直接拒绝
 4. 挂载 prev_learning 把上一轮的学习写回上一条日志（零额外 turn）
 5. 起进程            spawn("bash", ["-c", cmd], { detached:true })
 6. 流式采集          滚动缓冲（2×上限）+ 全量 tee 到 tmp 日志
 7. 超时/中止          默认 600s；kill(-pid) 杀进程组；监听 abort 信号
 8. 跑 checks.sh      存在才跑；默认 300s 独立超时；失败=checks_failed
 9. 解析输出          METRIC / TIMING 行（stdout+stderr 都解析）
10. 格式闸门          缺 METRIC / higher 目标为 0 → 报错，不落日志不动 git
11. 判定              keep / discard / crash / checks_failed
12. 记账              git commit(keep) 或 存 attempt+回滚(非 keep)
13. 落日志            pi.appendEntry(会话树) + 追加 .auto/log.jsonl
14. 汇总计时          run/checks/loop 秒数 + 最长独占阶段
15. 教练提示          连续失败、跑太慢、缺 hypothesis…（tips.ts）
16. 触发 hook         after.sh → stdout 作为 steer 消息注入
17. 派发事件          dispatch({type:"experiment_logged"})
18. 返回给 LLM        只给最后 10 行 / 4KB（省 context），全量在 tmp 日志
```

### 5.1 指标协议（`METRIC` 行）

基准脚本靠 stdout 里的结构化行和扩展通信：

```bash
#!/bin/bash
set -euo pipefail
pnpm test
echo "METRIC total_ms=15200"     # 主指标（必需）
echo "METRIC p99_ms=44.5"        # 次要指标（可选）
echo "METRIC bundle_kb=812"      # 可选
```

解析规则（`parseMetricLines`）：

- 正则 `^METRIC\s+([\w.µ]+)=(\S+)\s*$`，**必须整行独占**；
- 名字只允许 `\w`、`.`、`µ`（拒绝 `=` 等特殊字符）；
- 值必须是**有限数**（`Infinity`/`NaN`/`abc` 全部丢弃）；
- 重名**后者覆盖**（允许脚本先粗测再精测）；
- **拒绝 `__proto__` / `constructor` / `prototype`**（原型污染防护）。

### 5.2 计时协议（`TIMING` 行）

```bash
printf 'TIMING start build\n'
pnpm build
printf 'TIMING end build\n'
```

- 第三段可带绝对 Unix 毫秒时间戳，避免 stdout 缓冲造成的误差；
- 支持**嵌套 span**：内层会从外层里扣除（32s 命令里含 30s build，不会算成 62s）；
- 保留名：`experiment`、`checks`、`agent/other`；
- 解析不到的 span 只给提示，**绝不当作基准失败**。

产出的 `timing` 结构：`runSeconds`（命令墙钟）、`checksSeconds`、`loopSeconds`（上轮落盘到本轮落盘）、
`spans`、`longest`（最长独占阶段）。

> `agent/other` 是**未归因的余量**，不是"全部都是 LLM 推理时间"——这个措辞是刻意保守的。

### 5.3 判定规则

**单目标**（`metric_name` + `direction`）：

| 情况 | 结果 |
|---|---|
| 第一次成功运行 | `keep`（建立 baseline） |
| 比当前 best 更好 | `keep` |
| 持平 | `discard`（除非 `keep_on_tie: true`） |
| 更差 | `discard` |
| 基准命令非 0 退出 / 超时 | `crash`（metric 记 0） |
| `checks.sh` 失败 / 超时 | `checks_failed` |
| 缺必需的 METRIC 行 | **格式错误**：不落日志、不动 git、不改 HEAD |

**多目标**（2+ `objectives`）：

| 策略 | 含义 | git 行为 |
|---|---|---|
| `geomean`（默认） | 加权几何均值的 Pareto "knee" | 线性单分支 |
| `pareto` | 完整非支配前沿 | 每个非支配 keep 建 `autoresearch/frontier/run-<N>` 分支，严格被支配的自动剪枝 |

> **格式闸门很重要**：如果基准脚本退出 0 却没吐 METRIC，扩展**拒绝记账**。
> 否则一个"坏掉的基准"会悄悄把 baseline 锚到 0 上，后面所有比较都失去意义。
> 同理，`higher is better` 的目标输出 0 会被拒绝（`prefill_tps=0` 这种）。

---

## 6. 核心机制三：git 账本协议（`attempts.ts`）

这是插件最"有侵入性"也最精巧的部分。

### 6.1 keep：只提交纯代码

```ts
git add -A -- . ':(exclude,glob)**/.auto' ':(exclude,glob)**/.auto/**'
                ':(exclude,glob)**/autoresearch.*' ':(exclude,glob)**/autoresearch.*/**'
git diff --cached --quiet        // 没变化就不提交
git commit -m "<description>\n\nResult: {\"status\":\"keep\",\"runtime_ms\":0}"
```

commit message 里带上了指标结果，所以 **git log 本身就是实验历史**。

### 6.2 discard / crash / checks_failed：**先存档，再回滚**

```text
① saveAttempt()
     git add -A -- . <排除 .auto>
     git diff --cached --quiet          → 有改动才继续
     git write-tree                     → 得到 tree 对象
     git commit-tree <tree> -p HEAD -m "autoresearch #N discard (not kept)"
     git update-ref refs/autoresearch/attempts/<N> <sha>
     ↑ 用 ref 而不是 branch：不污染 branch 列表，不影响 checkout

② discardUncommittedCode()
     git reset -q HEAD -- . <排除 .auto>
     git checkout -- . <排除 .auto>
     git clean -fdq -e .auto -e '**/.auto/**' -e 'autoresearch.*' -e '**/autoresearch.*/**'

③ 告诉 agent 怎么取回：
     📝 Git: reverted to the last kept code (discard).
        Attempt saved: `git cherry-pick -n 4c3835b` brings it back.
```

**为什么用 `refs/autoresearch/attempts/<N>` 而不是普通分支？**

- 不出现在 `git branch` 里，不干扰你的分支管理；
- 不影响 `git checkout`（切分支不会带走 attempt）；
- `git for-each-ref refs/autoresearch/attempts` 一列就是全部"没被采纳但值得看"的尝试；
- 取回只要 `git cherry-pick -n <sha>`（`-n` = 不自动 commit，可以改了再提交）。

### 6.3 为什么"每次都从干净代码开始"很重要

> 如果 discard 之后改动还留在工作区，下一轮测的就是"上一轮的改动 + 这一轮的改动"，
> 指标就不再是"这一轮改动的效果"了——实验就失去因果性了。
> （这是 v2.2.0 修的一个真 bug，见 CHANGELOG。）

### 6.4 实测行为（本机跑的）

直接 import `attempts.ts` 的 `restoreLastKeptCode()`，在一个临时 git 仓库里模拟"agent 改坏了"：

```text
worktree before revert: ["M a.txt","?? b.txt","?? smoke.ts"]
restoreLastKeptCode -> 📝 Git: reverted to the last kept code (discard).
                       Attempt saved: `git cherry-pick -n 4c3835b` brings it back.
worktree after revert: ""
a.txt content now: "hello"          ← 回到 HEAD 的内容
attempt refs: refs/autoresearch/attempts/3 4c3835b
HEAD unchanged: 238fab5

=== 取回尝试 ===
$ git cherry-pick -n 4c3835b     → exit 0
worktree now: ["M  a.txt","A  b.txt","A  smoke.ts"]
a.txt content: "optimized"        ← 尝试被完整还原
```

**注意**：`git clean -fdq` 会**删掉所有未被跟踪的文件**（上面 `smoke.ts` 就没了），
`git reset`+`checkout` 会**丢弃已跟踪文件的未提交修改**。

👉 **务必在专用分支或独立 worktree 里跑 autoresearch，工作区先弄干净。**
（手册 §15「安全须知」也强调了这一点，但没说清楚 `git clean` 会删未跟踪文件。）

---

## 7. 核心机制四：持久化——Pi 会话树为主，文件为辅

这是 v2.2.0 之后最重要的架构变更。

```text
        写入（唯一真相）              读取（重建状态）
 ┌──────────────────────┐    ┌────────────────────────┐
 │  Pi 会话树           │    │  ctx.sessionManager     │
 │  custom entries:     │───▶│  .getBranch()          │
 │   autoresearch-config│    │  → reconstructFrom...   │
 │   autoresearch-run   │    │  → reconstructJsonl...  │
 │   autoresearch-ignore│    │                        │
 └──────────────────────┘    └────────────────────────┘
            │                          ▲
            │ 镜像                     │ 兜底
            ▼                          │
 ┌──────────────────────┐             │
 │ .auto/log.jsonl       │─────────────┘
 │ （gitignore，供 jq /  │
 │   finalize.sh / 浏览器 │
 │   dashboard 读取）     │
 └──────────────────────┘
```

**为什么把日志放进 Pi 会话树？**

| 好处 | 说明 |
|---|---|
| **零 git 污染** | 代码分支里只有纯代码 commit，实验记录不落 git 历史 |
| **切分支不打架** | `git checkout autoresearch/frontier/run-3` 不会把实验日志"倒带" |
| **`/tree` `/fork` 原生跟随** | 在 Pi 里回退/分叉会话，实验历史跟着一起回退/分叉 |
| **压缩不丢** | Pi 压缩不会删 custom entries，历史永远在 |
| **设置跟着走** | `/tree` 回到某点时，连当时生效的策略/权重/方向一起恢复 |

`ensureAutoGitExcluded()` 往 **`.git/info/exclude`**（不是 `.gitignore`！）追加 `.auto/`——
本机实测确认：

```text
# .git/info/exclude
# pi-autoresearch local session files
.auto/
```

> 用 `.git/info/exclude` 而不是 `.gitignore`：不污染仓库的 `.gitignore`，也不会被提交，
> 且对 worktree 场景也生效。

---

## 8. 核心机制五：上下文与压缩

长跑必然撞上下文上限。插件的做法是**确定性压缩**——**不调 LLM 做摘要**：

```ts
pi.on("session_before_compact", async (event, ctx) => {
  if (!isAutoresearchActive(getRuntime(ctx))) return undefined;
  return {
    compaction: {
      summary: buildAutoresearchCompactionSummary(
        autoresearchSummaryPathsFor(resolveWorkDir(ctx.cwd)),
      ),
      firstKeptEntryId: event.preparation.firstKeptEntryId,
      tokensBefore: event.preparation.tokensBefore,
    },
  };
});
```

摘要内容直接从三个源合成：`.auto/prompt.md`（目标与约束）、`.auto/ideas.md`（想法池）、
`.auto/log.jsonl` 的尾部（最近若干轮 + 被 keep 的里程碑）。

**关键**：压缩后的那一轮是**从文件重建**的，不依赖"碰巧幸存下来的上下文"。
另外 `buildAutoresearchCompactionSummary` 还会**合成被 keep 的里程碑**，
以防 `prompt.md` 里过期的文字掩盖真实进度。

三种压缩触发：

| 配置 | 默认 | 作用 |
|---|---|---|
| `compactAtPercent` | `70` | 上下文占用超过 70% 就压缩 |
| `compactAtTokens` | 关 | 绝对 token 上限（覆盖百分比） |
| `compactEvery` | 关 | 每 N 次实验做一次周期性压缩 |

压缩发生后 `turn_end` 会产生 `{type:"continue", compact:true}`——
**先压缩，再续跑**，而不是压缩完就停。

---

## 9. 核心机制六：判定算法细节

### 9.1 置信度（Confidence）——区分真收益 vs 噪声

跑 3 次以上才计算。公式：

```text
noiseFloor = min( MAD(所有值), median(相邻步长差) )
confidence = | bestKept − prevBestKept | / noiseFloor
```

- **MAD**（Median Absolute Deviation，绝对中位差）= 稳健的噪声估计量，比标准差抗离群值；
- **为什么要 `min(MAD, 步长中位数)`？**
  如果一路单调改进（150→140→130→120），MAD 会被"进步趋势"撑大，
  于是**最后一步的小幅抖动**（120→121）看起来像"巨大增益"（分母虚高）。
  取 min 就能把这种"趋势性大 MAD"压下来，让微小的边际收益暴露出来。
- 需要 ≥3 个有效数据点，且噪声不为 0。

| confidence | 颜色 | 含义 |
|---|---|---|
| ≥ 2.0× | 🟢 | 改进大概率是真的 |
| 1.0–2.0× | 🟡 | 高于噪声但边际 |
| < 1.0× | 🔴 | 在噪声内，建议复跑确认 |

> **只是建议，从不自动 discard。** 最终 keep/discard 仍由判定规则决定。

### 9.2 Pareto 前沿

- `geomean`（默认）：加权几何均值的 "knee"——各目标的百分比改进按权重在**对数空间**做象限和，
  再反解成等效的百分比。单个目标上"少赚一点"但其他目标"赚很多"也能被接受。
- 每个目标可带 `min_delta_percent`（噪声护栏），这些 margin 在对数空间按象限传播，
  合成出等效的 keep 阈值（`experiment_set` 会打印出来）。
- `pareto`：完整非支配前沿 + ε-dominance，每个非支配 keep 建
  `autoresearch/frontier/run-<N>` 分支，被严格支配的自动 `git branch -D` 剪掉。
  可以 `git checkout` 到任意专精分支，或 `git diff A..B` 合成 crossover commit。

---

## 10. Hooks：唯一"agent 无感"的扩展点

```.auto/hooks/
├── before.sh   每次迭代前（在 /autoresearch 激活时 + 每次实验落盘后）
└── after.sh    每次实验落盘后
```

- **stdin**：一行 JSON。before 拿 `{event,cwd,next_run,last_run,session}`，
  after 拿 `{event,cwd,run_entry,session}`；
- **stdout**：作为 **steer 消息**注入给 agent（上限 8KB，空输出=静默）；
- 非 0 退出或 >30s 超时 → 以错误 steer 形式暴露给 agent；
- 必须 `chmod +x`；`.auto/` 整体在回滚时保留。

**为什么 hooks 对 agent 透明很重要？**
agent 看不到 hook 的存在，它只看到"突然多了一段上下文"。这样 hook 不会污染 agent 的
自我认知（它不会以为自己在"调用某个工具"），也不会被模型试图"优化掉"。

随包附了 10 个参考脚本：`external-search`、`qmd-search`、`learnings-journal`、`macos-notify`、
`auto-tag-winners`、`anti-thrash`、`idea-rotator`、`hypothesis-reflection`、`context-rotation`。

> `anti-thrash` 和 `idea-rotator` 特别有意思：前者防止模型在同一坑里反复打转，
> 后者强制模型轮换思路——都是在对抗"LLM 优化时的两个经典病"。

---

## 11. UI 三层

| 层 | 入口 | 内容 |
|---|---|---|
| **Widget** | 常驻编辑器上方 | 4–5 行紧凑摘要：Runs / Baseline / Progress / 彩色 sparkline |
| **Fullscreen overlay** | `/autoresearch dashboard` | 全屏可滚动表格（`↑↓`/`j``k`/`PageUp`/`g`/`G`），带运行中 spinner |
| **Browser dashboard** | `/autoresearch export` | 起一个本地 HTTP server（127.0.0.1 + 随机端口），SSE 实时推送 |

浏览器层实现得挺讲究：`node:http` 起静态服务，SSE（`/events`）推送 `jsonl-updated`，
`/view.json` 把日志投影成视图模型，模板来自 `assets/template.html`（logo 以 base64 内联）。

---

## 12. 本机实测跑通了一次完整会话

> 这一节是**可复现的实证**，不是转述文档。

### 12.1 环境与方法

- pi-autoresearch **v2.4.0**（`npm:pi-autoresearch`），Node v26.13.1
- 目标：把一个 Python 求平方和循环的运行时间从 O(N) 优化掉
- 驱动方式：**pi 的 RPC 模式**（`pi --mode rpc`），脚本化跑完整回路

选 RPC 而非 `pi -p` 的原因：`pi -p` 收到 `/autoresearch <目标>` 后，
命令确实执行了（会话树里能看到 `pi-autoresearch.activation` 条目、`active:true`），
但 **print 模式在命令处理完就退出**，排队的 kickoff 消息没机会跑。
手册 §18 给了"两段式"（先跑再 `-c` 续跑）的绕法，RPC 模式更干净。

### 12.2 搭的会话文件

```text
/auto-demo/
├── target.py                 # 唯一允许改的文件
└── .auto/
    ├── measure.sh            # 输出 METRIC runtime_ms=<整数>
    ├── prompt.md             # 目标/指标/作用域/禁改清单
    └── config.json           # { "maxIterations": 2 }
```

### 12.3 结果

```text
run  metric  status  commit    description
 1      8ms  keep    ad3eaa0   Baseline: original sum-of-squares loop in target.py
 2      0ms  keep    10165dc   Replace O(N) loop with closed-form sum-of-squares identity
 3      0ms  keep    9a1e633   Add self-verifying closed-form helper
 4      0ms  keep    d9f3dd4   Trim self-check to 5 values and shorten source
```

最终代码（agent 自动发现的 O(1) 闭式解 + 自校验）：

```python
def _sum_squares(n):
    # Sum of i*i for i in range(n) via the closed form (n-1)*n*(2n-1)/6: O(1), not O(n).
    m = n - 1
    return m * (m + 1) * (2 * m + 1) // 6

def work():
    return _sum_squares(200000)

# Self-check: the closed form must agree with the naive loop for small n.
for _k in (0, 1, 2, 10, 100):
    assert _sum_squares(_k) == sum(i * i for i in range(_k))

work()
```

**观察到的现象（全部符合设计）**：

1. **基线自动建立**：第 1 次成功运行 = baseline（8ms），无需人工指定；
2. **每个 keep 一个干净 commit**，message 里带 `Result: {"status":"keep","runtime_ms":0}`；
3. `.auto/log.jsonl` 完整记录了 metric / status / commit / timing / `asi.hypothesis`；
4. **自主续跑**：`timing.loopSeconds` 显示每轮间隔 9–22s，其中 `longest` 是 `agent/other`
   ——即时间花在 agent 思考与改代码上，而不是跑基准（`runSeconds` 只有 0.05s）；
5. **`maxIterations` 生效**：到上限后 agent 停止并让会话 settled；
6. `.auto/` 自动进了 `.git/info/exclude`。

一次典型的日志条目（`.auto/log.jsonl`）：

```json
{"run":2,"commit":"10165dc","metric":0,"metrics":{},"status":"keep",
 "description":"Replace O(N) loop with closed-form sum-of-squares identity",
 "segment":0,"confidence":null,
 "asi":{"hypothesis":"sum of squares of 0..N-1 equals (N-1)*N*(2N-1)/6, ..."},
 "timing":{"loopSeconds":10.486,"runSeconds":0.052,"checksSeconds":0,
           "spans":[{"name":"experiment","source":"automatic",...}],
           "longest":{"name":"agent/other","seconds":10.434}},
 "metricName":"runtime_ms","metricUnit":"ms","direction":"lower"}
```

### 12.4 可复现的 RPC 驱动脚本

```js
#!/usr/bin/env node
import { spawn } from "node:child_process";

const pi = spawn("pi", ["--mode", "rpc", "--no-session"], {
  cwd: "/auto-demo", stdio: ["pipe", "pipe", "pipe"],
});

let buf = "", settled = false;
pi.stdout.on("data", (d) => {
  buf += d.toString();
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i).trim(); buf = buf.slice(i + 1);
    if (!line) continue;
    const rec = JSON.parse(line);
    if (rec.type === "tool_execution_start") {
      console.log("TOOL:", rec.toolName, JSON.stringify(rec.args).slice(0, 200));
    }
    if (rec.type === "agent_settled") { settled = true; console.log("=== SETTLED ==="); }
  }
});

pi.stdin.write(JSON.stringify({
  id: "p1", type: "prompt",
  message: "/autoresearch optimize the runtime of target.py, metric runtime_ms lower is better",
}) + "\n");

const start = Date.now();
setInterval(() => {
  if (settled && Date.now() - start > 12000) {
    pi.stdin.write(JSON.stringify({ id: "bye", type: "abort" }) + "\n");
    setTimeout(() => { pi.kill(); process.exit(0); }, 1500);
  }
  if (Date.now() - start > 240000) { pi.kill(); process.exit(0); }
}, 500);
```

---

## 13. 设计取舍与已知坑

### 13.1 会清掉你的未提交工作

见 §6.4。`git clean -fdq` 删未跟踪文件、`git reset` 丢未提交修改。
**跑之前先 commit 或 stash，并在专用分支/worktree 里跑。**

### 13.2 `git add -A` 会把无关文件卷进实验 commit

`keep` 时执行的是 `git add -A -- .`（只排除 `.auto/`），
所以**工作区里任何其他未提交文件都会被一起提交进实验 commit**。

本机实测就中招了：我的 RPC 驱动脚本 `rpc.log` 被卷进了 run 2 的 commit：

```text
$ git show --stat 10165dc
 rpc.log   | 4 ++++
 target.py | 8 ++++----
```

👉 保持工作区干净；否则 `/autoresearch finalize` 分组时会把这些文件算进某个组。

### 13.3 `min_delta_percent` 太大会锁死真实收益

如果某个目标的 `min_delta_percent` 远高于真实 A/A 抖动，
真实的小幅改进会被静默丢弃。**每次 discard 都去看 `Discard reason:` 那行**，
区分"真的变差了"和"阈值太严"。

### 13.4 `measure.sh` 存在时只准跑它

`isAutoresearchShCommand()` 会剥掉 `env`/`time`/`nice`/`nohup` 前缀和 `FOO=bar`
环境变量前缀，然后要求**基准脚本是第一个真实命令**（防止 `evil.py; measure.sh` 绕过）。
绕过会直接被拒绝：

```text
❌ .auto/measure.sh exists — you must run it instead of a custom command.
```

这是**防作弊闸门**，防止 agent 偷偷改基准来"优化"指标。

### 13.5 metric 记 0 的语义

`crash` 的 metric 记 0、`checks_failed` 记"解析到的主指标或 0"、discard 记实测值。
所以看 `.auto/log.jsonl` 时**必须结合 `status` 字段**，别只看 metric。

### 13.6 目录里有 `.auto/` ≠ 自动开跑

v2.3.0 起改成**必须显式激活**（`/autoresearch`、`/autoresearch resume` 或某个 skill），
避免在新开 pi 时被老目录"劫持"面板。

### 13.7 上下文压缩会丢掉 agent 手里的细节

压缩摘要来自文件（prompt.md / ideas.md / log 尾部），不是"幸存下来的对话"。
所以**重要的中间结论必须写进 `.auto/prompt.md` 的 "What's Been Tried" 或 `.auto/ideas.md`**，
否则压缩后会丢。

### 13.8 与 codemode-extension 同时使用

`exec`（codemode）和 `experiment`（autoresearch）都在活动工具集里。
agent 如果用 `exec` 跑 bash，就绕过了"只准跑 measure.sh"的守卫。
**建议：在 autoresearch 会话里只用 `experiment` 通道。**

### 13.9 工具重命名史（写 playbook 要注意）

`init_experiment` → `experiment_init`（v2.2.0）→ `experiment_set`（v2.3.0）；
`run_experiment` → `experiment_run`（v2.2.0）→ `experiment`（v2.3.0）。
旧名字的 `TIMING` span 仍能加载，但**自己写的 playbook/hook 里提到旧工具名要改**。

---

## 14. 什么时候不该用它

| 场景 | 为什么不适合 |
|---|---|
| 没有可量化指标的目标（"写得更优雅"） | 没有基准就没有裁判，循环退化成空转 |
| 一次性修改 | 建 `.auto/` + 跑基准 + finalize 的开销远大于手工做 |
| 指标噪声 ≫ 收益 | 优化器会稳定地"优化到噪声里"，看 confidence < 1.0 就是信号 |
| 生产代码库 / 脏工作区 | 见 §13.1、§13.2 |
| 探索性研究（需要人做判断） | `finalize` 只能做机械分组，判断还得人来做 |

**适合的画像**：有明确的可测量目标（时间/体积/分数/吞吐）、有可重复的基准脚本、
改动集中在少数文件、且愿意花几十次 LLM turn 的时间和钱。

---

## 15. 一页速查

| 想做什么 | 命令 |
|---|---|
| 起一个会话 | `/autoresearch <目标描述>` |
| 继续之前的会话 | `/autoresearch resume` |
| 暂停（Esc 也是这个） | `/autoresearch pause` |
| 看全屏面板 | `/autoresearch dashboard` |
| 浏览器实时面板 | `/autoresearch export` |
| 实时改策略/权重/方向 | `/autoresearch config`（或面板里按 `c`） |
| 整理成可评审分支 | `/autoresearch finalize` |
| 清空实验结果 | `/autoresearch clear` |
| 彻底停掉 | `/autoresearch finalize` 或删掉 `.auto/` |

**五个 session 文件一句话**：

| 文件 | 一句话 |
|---|---|
| `.auto/prompt.md` | 会话剧本（目标/指标/作用域/禁改/已试过） |
| `.auto/measure.sh` | 基准脚本，**必须**输出 `METRIC name=number` |
| `.auto/checks.sh` | 背压检查（测试/类型/lint），失败即回滚 |
| `.auto/ideas.md` | 想法池与死路（压缩时会被带进摘要） |
| `.auto/config.json` | 迭代上限、workingDir、策略、权重、压缩节奏 |

---

## 附录 A：源码索引（文件 → 关键位置）

| 想查什么 | 去哪 |
|---|---|
| 生命周期状态机 | `extensions/pi-autoresearch/loop.ts` |
| 工具定义、UI、事件接线 | `extensions/pi-autoresearch/index.ts` |
| keep/discard 的 git 协议 | `extensions/pi-autoresearch/attempts.ts` |
| 会话树 ⇄ 日志镜像 | `extensions/pi-autoresearch/session-log.ts` |
| 日志解析与状态重建 | `extensions/pi-autoresearch/jsonl.ts` |
| Pareto / 几何均值 | `extensions/pi-autoresearch/pareto.ts` |
| 压缩摘要合成 | `extensions/pi-autoresearch/compaction.ts` |
| `.auto/` 路径（含 legacy 兼容） | `extensions/pi-autoresearch/paths.ts` |
| Hook 契约 | `skills/autoresearch-hooks/SKILL.md` + `examples/` |
| 收尾成干净分支 | `skills/autoresearch-finalize/finalize.sh`（448 行） |

## 附录 B：上游链接

- 仓库：<https://github.com/davebcn87/pi-autoresearch>
- 文档站：<https://davebcn87.github.io/pi-autoresearch/>
- 灵感来源：<https://github.com/karpathy/autoresearch>
- npm：`pi-autoresearch`
- 本机安装位置：`~/.pi/agent/npm/node_modules/pi-autoresearch`
- License：MIT ｜ 作者：David Cortés（`davebcn87`）
