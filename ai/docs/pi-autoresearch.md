# pi-autoresearch 使用手册

> pi 扩展：自主实验回路（autonomous experiment loop）——**试一个想法 → 量化度量 → 保留有效 / 回滚无效 → 无限循环**。
> 上游：<https://github.com/davebcn87/pi-autoresearch> ｜ 官方站点：<https://davebcn87.github.io/pi-autoresearch/>
> 灵感来源：[karpathy/autoresearch](https://github.com/karpathy/autoresearch)

> **姊妹篇**
> [pi-autoresearch 原理与内部实现](./pi-autoresearch-internals.md) 讲**它到底怎么工作**——
> 源码级状态机（loop.ts）、判定算法、git 账本协议，以及一次本机实测复盘。

本文档基于**本机已安装版本 v2.4.0**（安装位置 `~/.pi/agent/npm/node_modules/pi-autoresearch`）整理，
覆盖安装校验、命令、工具参数、`.auto/` 会话文件、Pareto 多目标、置信度、计时、hooks、finalize、快捷键与故障排查。

---

## 1. 它解决什么问题

普通 coding agent 是"你问一句、它答一句"。pi-autoresearch 把它变成**闭环优化器**：

```text
改代码 → 跑基准(METRIC) → 自动判定 keep / discard
        ├─ keep    → 只提交纯代码进 git，记录到 pi 会话树
        └─ discard → 存下尝试(cherry-pick 可取回) + 回滚到上一个 keep 的代码
                    ↓
              继续下一轮（除非你按 Esc）
```

核心分工：**扩展 = 与领域无关的基建**（跑基准、判定、记日志、自动提交、UI），
**Skill = 领域知识**（你的目标、命令、指标、范围）。所以一套扩展可以服务于任意优化目标：

| 场景 | 指标 | 命令示例 |
|---|---|---|
| 测试速度 | 秒 ↓ | `pnpm test` |
| 包体积 | KB ↓ | `pnpm build && du -sb dist` |
| 构建速度 | 秒 ↓ | `pnpm build` |
| LLM 训练 | val_bpb ↓ | `uv run train.py` |
| Lighthouse | perf 分 ↑ | `lighthouse http://localhost:3000 --output=json` |

---

## 2. 安装与本机状态

### 官方安装

```bash
pi install npm:pi-autoresearch          # 永久安装
pi -e npm:pi-autoresearch               # 仅本次会话加载
pi install npm:pi-autoresearch@2.4.0    # 锁定版本（可复现安装）
```

装完后在 pi 里执行 `/reload` 生效。

### 本机现状（已安装）

```
~/.pi/agent/npm/package.json
  "pi-autoresearch": "^2.4.0"

~/.pi/agent/npm/node_modules/pi-autoresearch/
├── extensions/pi-autoresearch/   # 扩展本体（工具 + widget + dashboard）
└── skills/
    ├── autoresearch-create/      # 建会话、起循环
    ├── autoresearch-finalize/    # 把噪声分支整理成可评审分支
    └── autoresearch-hooks/       # 可选：迭代前后钩子
```

> pi 包以**当前用户完整权限**运行。请在**独立分支 / worktree + 干净工作区**里跑它。

### 校验是否可用

在 pi 会话里执行：

```text
/autoresearch help
```

能打印出子命令列表 = 扩展已加载、可用。

---

## 3. 快速开始（三步）

### 第 1 步：进到一个有基准能力的项目目录

```bash
cd ~/git/your-project && git status   # 建议工作区干净
```

### 第 2 步：在 pi 里说一句话启动

```text
/autoresearch optimize unit test runtime, monitor correctness
```

或更具体的：

```text
/autoresearch model training, run 5 minutes of train.py and note the loss ratio as optimization target
```

**发生了什么**：

1. 激活 autoresearch 模式，两个实验工具（`experiment_set` / `experiment`）开始可用；
2. 若 `.auto/prompt.md` 不存在，自动加载 `autoresearch-create` skill，由它问清楚
   **目标 / 指标 / 命令 / 可改文件范围 / 约束**，并写出 `.auto/prompt.md` + `.auto/measure.sh`；
3. agent **先调 `experiment_set`**（写死指标方向），再建分支、写脚本；
4. 第一次成功运行 = **baseline**，之后以 baseline 为参照不断优化。

### 第 3 步：观察 / 干预

| 操作 | 作用 |
|---|---|
| 编辑器上方 widget | 实时结果表（commit / metric / status / 描述） |
| `/autoresearch dashboard` | 全屏滚动面板 |
| `/autoresearch export` | 浏览器实时看板 + 可分享结果图 |
| **按 Esc** | **中止当前 run 并持久化暂停**（不会自动重启） |
| `/autoresearch resume` | 恢复（不重置 baseline 与历史） |

---

## 4. `/autoresearch` 子命令全表

| 子命令 | 说明 |
|---|---|
| `/autoresearch` 或 `/autoresearch help` | 只显示帮助，**不**激活 autoresearch 模式（`--help` / `-h` 同效） |
| `/autoresearch <文本>` | 进入模式。若 `.auto/prompt.md` 已存在 → 带着这段上下文**续跑**；否则**新建会话** |
| `/autoresearch pause` | 暂停循环，保留历史，顶栏显示 *autoresearch paused*；会中止进行中的 run |
| `/autoresearch resume` | 恢复被暂停的会话，不重置 baseline / 历史 |
| `/autoresearch off` | 旧版别名：若存在 `.auto/prompt.md` 则**只暂停**而非真关闭 |
| `/autoresearch finalize` | 停止循环（含暂停态），并在有实验记录时加载 finalize skill |
| `/autoresearch clear` | 删除 `.auto/log.jsonl`、重置结果 |
| `/autoresearch export` | 打开浏览器实时看板，随实验自动刷新 |
| `/autoresearch dashboard` | 终端内全屏可滚动面板（`↑↓jk` / `PgUp PgDn ud` / `g G` 导航，`Esc` 或 `q` 关闭） |

子命令有**自动补全**：输入 `/autoresearch ` 后选，或直接前缀匹配（`/autoresearch fi` → `finalize`）。

> **Esc 的语义**：在 dashboard 里按 Esc 只是关 UI；在跑实验时按 Esc 是**中止 + 暂停**。
> 循环的延续走 pi 原生 `{ continue: true }` 边界，不是定时器或注入的"继续"提示。

---

## 5. 扩展工具

### 5.1 `experiment_set` —— 配置会话指标

单指标模式：

| 参数 | 说明 |
|---|---|
| `name` | 会话名（会出现在 hook 的 `session.goal`） |
| `metric_name` | 基准脚本里 `METRIC <name>=<number>` 的名字 |
| `metric_unit` | 显示单位，如 `ms`、`KB`、`tok/s` |
| `direction` | `lower` 或 `higher` 表示哪个方向更好 |

多目标（Pareto）模式：

| 参数 | 说明 |
|---|---|
| `objectives[]` | 2~4 个平级目标：`{ name, unit?, direction, weight?, min_delta_percent? }`；`weight=0` 表示仅监控不参与判定 |
| `strategy` | `geomean`（默认，加权几何平均"膝点"，单条线性分支）/ `pareto`（完整非支配前沿，维护 `autoresearch/frontier/run-<N>` 分支） |
| `max_regression_percent` | geomean 模式下每个目标允许的最大回退比例（`null` = 不限制） |
| `reset_baseline` | 开启新的 baseline 段（换了基准/负载时用） |
| `max_iterations` | 最大实验次数（`null` = 不限） |
| `time_goal_seconds` | 单次实验目标墙钟时间（默认 300s） |
| `ignore_runs` / `unignore_runs` | 把某次运行标记为"忽略"（附理由，如 harness 坏了 / 抖动 / 过拟合）或取消忽略 |

副作用：写入 pi 会话树（`autoresearch-config` 条目），并**自动把 `.auto/` 加进 `.git/info/exclude`**，
所以代码分支保持 100% 纯净。

> **`min_delta_percent` 要保守**：先量 A/A 抖动（同一 commit 跑 N 次），一般留空或设 `0.5`~`2.0`。
> 拍脑袋设成 `4`~`6` 会**静默丢掉真实的增量收益**（+3~5% 的优化会被当成噪声回滚）。

### 5.2 `experiment` —— 跑一次实验

| 参数 | 说明 |
|---|---|
| `description` | 本次尝试的一句话描述（必填，进日志与看板） |
| `hypothesis` | **事前**写下的预期："为什么认为它能改善主指标"（看到结果前写，防止事后合理化） |
| `command` | 覆盖默认命令（默认执行 `.auto/measure.sh`） |
| `timeout_seconds` | 基准超时（默认 600s） |
| `checks_timeout_seconds` | `.auto/checks.sh` 单独超时（默认 300s） |
| `keep_on_tie` | 指标打平时是否也保留 |
| `revisits_run` | 声明这是重试第 N 次被丢弃的运行（前提是假设已改变，不是"再试一次"） |
| `prev_learning` | 上一次的结论 |
| `asi` | 自由结构化字段（`hypothesis` / `learned` / `next_focus` 等），供 hooks 挖掘 |

判定结果状态：

| 状态 | 含义 | git 行为 |
|---|---|---|
| `keep` | 指标改善 | **只提交纯代码**（Pareto 模式下更新 `autoresearch/frontier/run-<N>`） |
| `discard` | 指标变差 / 阈值不够 | 存下尝试（可 `git cherry-pick -n <sha>` 取回），**回滚**到上一个 keep |
| `crash` | 基准命令崩了 | 不提交，回滚 |
| `checks_failed` | 基准过了但正确性检查没过 | 不提交，回滚 |

> 基准命令**成功但缺少必须的 `METRIC <primary>=<number>` 行** → 报格式错误，不写日志、不碰 git。

---

## 6. 会话文件 `.auto/`

所有会话文件都在**工作目录根下的 `.auto/`** 一个文件夹里（便于回滚时保留、被 gitignore、易清理）。
旧的扁平文件 `autoresearch.*` 仍会被读取（兼容在途会话）。

| 文件 | 必需 | 作用 |
|---|---|---|
| `.auto/prompt.md` | ✅ | **会话心跳**：目标、指标、可改文件范围、禁改项、约束、已试过的想法与死路。换一个全新 agent 读它就能续跑 |
| `.auto/measure.sh` | ✅ | 基准脚本：前置检查 → 跑负载 → 输出 `METRIC name=number` 行 |
| `.auto/log.jsonl` | 自动 | 每次运行的日志（pi 会话树的 gitignore 镜像，可 `jq` 分析） |
| `.auto/ideas.md` | 可选 | 想法池 / 死路记录，resume 时 agent 会先剪枝再试 |
| `.auto/checks.sh` | 可选 | **背压检查**（测试 / 类型 / lint）。每次基准通过后自动跑，失败则阻止 keep |
| `.auto/config.json` | 可选 | 会话配置 |
| `.auto/hooks/{before,after}.sh` | 可选 | 迭代前后钩子，stdout 会作为 steer message 送给 agent |

### 6.1 `.auto/prompt.md` 模板

```markdown
# Autoresearch: <目标>

## Objective
<具体优化什么、用什么负载>

## Metrics
- **Primary / Objectives**: <name(s)> (<unit>, lower/higher is better)
- **Secondary**: <name>, <name> — 独立的权衡监控项

## How to Run
`./.auto/measure.sh` — 输出 `METRIC name=number` 行。

## Files in Scope
<允许修改的每个文件 + 一句话说明>

## Off Limits
<绝对不能碰的东西>

## Constraints
<硬约束：测试必须过、不能牺牲精度、不能对基准过拟合…>

## What's Been Tried
<定期更新：关键胜利、架构洞察、死路>
```

### 6.2 `.auto/measure.sh` 模板

```bash
#!/usr/bin/env bash
set -euo pipefail

# 快速前置检查（依赖是否就绪、输入数据是否存在）
# ...

# 跑负载
# pnpm test

# 输出指标（主指标必须有；可附加次要指标）
printf 'METRIC total_ms=1234\n'
printf 'METRIC bundle_kb=56789\n'
```

要点：

- 默认目标单次实验 **≤ 300s**（`experimentTimeGoalSeconds` 可调）；
- **快而抖的基准（< 5s）**：在脚本里跑多轮取**中位数**，否则置信度与 Pareto 判定都不准；
- 名字建议带单位（`total_ms`、`bundle_kb`），方向由 `experiment_set` 的 `direction` 决定。

### 6.3 `.auto/checks.sh` 模板（背压检查）

```bash
#!/usr/bin/env bash
set -euo pipefail
pnpm test --run
pnpm typecheck
```

- 文件不存在 → 行为完全不变；
- 存在 → 每次基准 exit 0 后自动执行；
- 检查耗时**不计入主指标**；
- 检查失败 → 状态记 `checks_failed`（等同 crash：不提交、回滚），看板里与 crash 分开展示。

### 6.4 `.auto/config.json`

```json
{
  "workingDir": "/path/to/project",
  "maxIterations": 30,
  "experimentTimeGoalSeconds": 300,
  "compactEvery": 10,
  "compactAtPercent": 70
}
```

| 字段 | 类型 | 行为 |
|---|---|---|
| `workingDir` | string | 把文件操作、命令执行、git 全部放到另一个已存在目录（相对路径相对 pi 会话 cwd）。**配置文件本身始终留在会话目录** |
| `maxIterations` | number | 记录到这么多次实验后自动停止（可见暂停），需开新段或抬高上限才继续 |
| `experimentTimeGoalSeconds` | number | 单次实验目标墙钟秒数（默认 300），超时会给节流提示 |
| `compactEvery` | number | 每 N 次实验做一次**确定性压缩**（无损状态压缩边界） |
| `compactAtPercent` | number | false | 上下文窗口占用百分比上限（默认 70），超出则在实验间确定性压缩 |
| `compactAtTokens` | number | false | 用绝对 token 数替代百分比上限 |

> **重试/退避配在 pi 自己的 settings 里**，不是 `.auto/config.json`：
> ```json
> { "retry": { "enabled": true, "maxRetries": 3, "baseDelayMs": 2000 } }
> ```

---

## 7. 多目标 / Pareto 前沿模式

真正多维权衡（例如"单流 TPS ↑ + 并发 TPS ↑ + TTFT ↓"）时用：

```text
objectives: [
  { name: "single_tps",  unit: "tok/s", direction: "higher", weight: 1.0 },
  { name: "conc_tps",   unit: "tok/s", direction: "higher", weight: 1.0 },
  { name: "ttft_ms",    unit: "ms",    direction: "lower",  weight: 1.0 }
]
```

两种 strategy：

| strategy | 行为 |
|---|---|
| `geomean`（默认） | 加权几何平均找"膝点"，全部跑在**一条线性分支**上。各目标的 `min_delta_percent` 噪声余量会在对数空间里正交传播，形成等效几何平均 keep 阈值（`experiment_set` 会打印出来） |
| `pareto` | 完整非支配前沿 + 每目标 ε-支配。每个非支配 keep 会创建/更新 `autoresearch/frontier/run-<N>`；被严格支配的前沿分支自动剪枝（`git branch --list 'autoresearch/frontier/*'` 永远等于存活前沿） |

前沿模式下可以切到任意专精分支：

```bash
git checkout autoresearch/frontier/run-2
git diff autoresearch/frontier/run-A..autoresearch/frontier/run-B   # 合成统一的 crossover commit
```

---

## 8. 置信度评分（区分真收益 vs 噪声）

3 次以上实验后自动计算：用所有指标值的 **MAD（Median Absolute Deviation，中位绝对偏差）** 做稳健噪声估计，

```text
confidence = |best_improvement| / MAD
```

| 置信度 | 颜色 | 含义 |
|---|---|---|
| ≥ 2.0× | 🟢 | 提升很可能是真的 |
| 1.0 ~ 2.0× | 🟡 | 高于噪声但勉强 |
| < 1.0× | 🔴 | 落在噪声里，建议重跑确认 |

**只是建议，不会自动丢弃**。最终 keep/discard 由 agent 决定。结果写入 `.auto/log.jsonl` 便于事后分析。

> 判定被 discard 时**一定看 `Discard reason:` 那行**——区分"真的回退了"和"`min_delta_percent` / `max_regression_percent` 卡得太死"。

---

## 9. 计时（TIMING）

每次 `experiment` 自动输出一对计时，无需改脚本：

```text
TIMING start experiment 1795811000000
TIMING end experiment 1795811032000
```

在 `.auto/measure.sh` 里可以再细分阶段：

```bash
printf 'TIMING start build\n'
pnpm build
printf 'TIMING end build\n'
printf 'TIMING start benchmark\n'
pnpm bench
printf 'TIMING end benchmark\n'
```

- 可选第三字段 = **Unix 毫秒绝对时间戳**：`printf 'TIMING start build %s\n' "$(date +%s%3N)"`（否则用"收到输出的时刻"，stdout 被缓冲时会有偏差）；
- 名字允许字母/数字/`_ . : / -`（≤80 字符），支持嵌套与重名；
- **保留名**：`experiment`、`checks`、`agent/other`；
- 非法 / 未闭合的 span 只产生提示，**不算基准失败**。

日志里每次运行的 `timing` 字段：

| 字段 | 含义 |
|---|---|
| `runSeconds` | 命令墙钟时间（含命令内的构建） |
| `checksSeconds` | 单独测的正确性检查时间 |
| `loopSeconds` | 整轮迭代墙钟时间（上次记录到本次），含 agent 推理、编辑、其他工具、上轮 git/hook 开销；暂停/reload 会开新窗口 |
| `spans` | 命名的 span（`startedAt`/`endedAt` Unix ms + `source`） |
| `longest` | 最长的**独占**阶段（嵌套子 span 会从父 span 扣除，30s 的 build 不会在 32s 的命令里算两遍） |

面板上的紧凑展示：

```text
Loop 7m 2s · run 32s · checks 10s · longest: agent/other 6m 20s
```

> `agent/other` 是**未归因的剩余时间**，不代表全是 LLM 推理时间。

---

## 10. Hooks（可选）

在 `.auto/hooks/` 放可执行脚本，在迭代边界运行。**对 agent 透明**——agent 照常调工具，hook 只是并行执行。

| 文件 | 触发时机 | 适合做 |
|---|---|---|
| `.auto/hooks/before.sh` | 激活时 + 每轮实验结束后（`after.sh` 之后） | 前瞻性工作：抓资料、轮换想法、为下一轮预热上下文 |
| `.auto/hooks/after.sh` | 每次记录实验后 | 回溯性工作：写经验日志、发通知、自动打 tag |

契约：

- 必须 `chmod +x`，否则静默忽略；
- **stdin**：单行 JSON，用 `jq` 解析；
- **stdout** → 作为 steer message 交给 agent（上限 8 KB），空输出 = 静默；
- 非零退出或 > 30s 超时 → 给 agent 一条错误 steer；
- 每次触发往 `.auto/log.jsonl` 追加一条 `{"type":"hook",...}`；
- 整个 `.auto/`（含 hooks）在 discard 回滚时**原样保留**。

`before.sh` 的 stdin：

```json
{
  "event": "before",
  "cwd": "/path/to/workdir",
  "next_run": 6,
  "last_run": {
    "run": 5, "status": "discard", "metric": 42.1,
    "description": "…",
    "asi": { "hypothesis": "…", "next_focus": "…" }
  },
  "session": {
    "metric_name": "total_ms", "metric_unit": "ms", "direction": "lower",
    "baseline_metric": 40.7, "best_metric": 33.5,
    "run_count": 5, "goal": "optimize sort speed"
  }
}
```

`after.sh` 的 stdin：结构相同，`last_run` 换成 `run_entry`（`{ run, status, metric, description, asi }`）。

最小 after hook：

```bash
#!/usr/bin/env bash
set -euo pipefail
run="$(jq -r '.run_entry.run' <&0)"
printf 'Run %s logged. Review the result before repeating.\n' "$run"
```

```bash
chmod +x .auto/hooks/before.sh .auto/hooks/after.sh
```

官方 skill `autoresearch-hooks` 附了 **10 个参考脚本**（本机路径）：

```
~/.pi/agent/npm/node_modules/pi-autoresearch/skills/autoresearch-hooks/examples/
├── before/  anti-thrash.sh  idea-rotator.sh  qmd-search.sh
│           external-search.sh  hypothesis-reflection.sh  context-rotation.sh
└── after/   auto-tag-winners.sh  macos-notify.sh  learnings-journal.sh
```

直接复制到 `.auto/hooks/` 改一改即可。

---

## 11. 收尾：把噪声分支变成可评审分支

```text
/autoresearch finalize
```

流程：停止循环（会中止进行中的 run）→ 加载 `autoresearch-finalize` skill →
读 `.auto/log.jsonl` 只取 **kept** 的实验 → 按"逻辑变更集"分组 → **先给你确认** → 从 merge-base 建独立分支。

分组规则：

1. 保持应用顺序（Group N 在 Group N+1 之前）；
2. **两个组不能碰同一个文件**（否则独立分支会冲突，必须合并成一组）；
3. 跨文件依赖要在提案里标注（"group 2 依赖 group 1，建议一起 review"）；
4. 每组小而聚焦，不预设组数。

提案长这样：

```text
Proposed branches (each from merge-base, independent):

1. **Switch test runner to forks pool** (commits abc1234, def5678)
   Files: vitest.config.ts, package.json
   Metric: 42.3s → 38.1s (-9.9%)

2. **Tune worker count and timeouts** (commits ghi9012, jkl3456)
   Files: test/setup.ts
   Metric: 38.1s → 31.7s (-16.8%)
```

确认后 agent 写 `groups.json` 并跑 `finalize.sh`（脚本会建分支、校验并集与原分支一致、失败自动回滚）。

> 直接 `/skill:autoresearch-finalize` **不会**停循环；只有 `/autoresearch finalize` 会先停。

---

## 12. 键盘快捷键（默认不绑定，需显式开启）

默认**一个都不绑**，避免和 pi 内置 keymap 冲突（所有动作都有子命令可用）。

开启方式：新建 `~/.pi/agent/extensions/pi-autoresearch.json`
（agent 目录一般是 `~/.pi/agent`，或 `PI_CODING_AGENT_DIR` 指定）：

```json
{
  "shortcuts": {
    "fullscreenDashboard": "ctrl+shift+y",
    "export": "alt+shift+e",
    "off": null
  }
}
```

- `fullscreenDashboard` → `dashboard`，`export` → `export`，`off` → `off`；
- 省略或 `null` = 不绑定。

**挑一个没被占用的键**（别猜）：

```bash
PI_ROOT=$(ls -d ~/.pi/pkg/pi-* 2>/dev/null | sort -V | tail -1)
[ -n "$PI_ROOT" ] || PI_ROOT="$(npm root -g)/@earendil-works/pi-coding-agent"
node --input-type=module -e '
const { KEYBINDINGS } = await import(process.argv[1] + "/dist/core/keybindings.js");
const taken = new Set(Object.values(KEYBINDINGS).flatMap(({ defaultKeys }) => defaultKeys).map((k) => k.toLowerCase()));
console.log(taken.has(process.argv[2].toLowerCase()) ? "TAKEN" : "FREE");
' "$PI_ROOT" ctrl+shift+y
```

`~/.pi/agent/keybindings.json` 里用过的键也算占用。**扩展快捷键冲突时优先**，会劫持内置动作。
写完执行 `/reload`，确认没有 *Extension shortcut conflict* 警告。

> 参考：`ctrl+shift+y`、`ctrl+shift+u`、`alt+shift+f`、`ctrl+alt+d` 在 pi 0.84.x 上空闲——但**每次都要重新验证**，keymap 会随版本增长。

---

## 13. 面板与监控

- **widget**（编辑器上方常驻）：完整结果表 —— commit / metric / status / 描述；
- **置信度**：3 次运行后出现，≥2.0× 绿 / 1.0–2.0× 黄 / <1.0× 红；
- **全屏面板** `/autoresearch dashboard`：可滚动，运行中显示转圈 + 已用时长；
- **浏览器看板** `/autoresearch export`：带图表和可分享结果图，随实验自动刷新。

---

## 14. 成本控制与暂停/恢复语义

| 手段 | 说明 |
|---|---|
| `maxIterations` | 每次会话的实验次数上限（`config.json`） |
| Provider 侧预算 | 大多数 provider 支持 per-key / 月度预算，去控制台设 |

暂停/恢复行为（重要）：

- **Esc = 暂停**，且是**持久化**的：重载后仍显示 *autoresearch paused*，**不会**自动重启；
- LLM 瞬时错误 → 走 pi 原生重试/退避/上下文溢出恢复/自动压缩；
- 重试预算耗尽或不可恢复 → **暂停**，而不是发新请求重置预算；
- 手动 `/compact` → 也会留下暂停状态（压缩通知不会自己发模型请求）；
- 恢复用 `/autoresearch resume` 或 `/autoresearch <上下文>`；
- 退出循环的正规方式：`/autoresearch finalize`（整理分支）或**删掉 `.auto/`**。

---

## 15. 安全须知（务必读）

- pi 包以**完整用户权限**运行 → 在**独立分支 / worktree + 干净工作区**里跑；
- autoresearch 会**改文件、建 commit、回滚 commit**，并**执行** `.auto/measure.sh`、`.auto/checks.sh`、`.auto/hooks/*.sh`；
- 这些脚本 = **可执行代码**，每次会话前 review；
- 凭据 / 敏感文件不要放进 scope；
- 不信任的项目请用沙箱或受限环境；
- 想要可复现安装就锁版本：`pi install npm:pi-autoresearch@2.4.0`（npm 发布带 provenance 证明）。

---

## 16. 故障排查

| 症状 | 原因 | 处理 |
|---|---|---|
| `/autoresearch` 命令不存在 | 扩展未加载 | `/reload`；确认 `~/.pi/agent/npm/package.json` 里有 `pi-autoresearch`；`pi -e npm:pi-autoresearch` 试一次 |
| 基准跑完但"缺 METRIC 行" | `measure.sh` 没输出 `METRIC <primary>=<number>` | 改脚本输出格式后重跑；此错误不写日志、不动 git |
| 有价值的改动被 discard | `min_delta_percent` / `max_regression_percent` 卡太死 | 看 `Discard reason:`；量 A/A 抖动后把阈值调到 0.5~2% |
| 置信度一直红色 | 基准抖动大于真实收益 | 在 `measure.sh` 里跑多轮取中位数；或换更稳的指标 |
| 循环莫名停了 | 达到 `maxIterations`、按了 Esc、手动 `/compact`、LLM 重试耗尽 | 看顶栏状态；`/autoresearch resume` |
| 面板显示 `agent/other` 特别长 | 未归因时间多 | 在 `measure.sh` 里加 `TIMING start/end` 细分；检查是否有慢 hook |
| 改了 `checks.sh` 但没生效 | 忘了 `chmod +x` / 文件名拼错 | `chmod +x .auto/checks.sh`；确认路径是 `.auto/` 而非旧的扁平路径 |
| 想找回被 discard 的尝试 | 每次非 keep 都会保存 sha | 结果里给的 `git cherry-pick -n <sha>` 取回后再调 `experiment` |
| 实验历史丢了 | 只删了 `.auto/log.jsonl` | 主记录在 **pi 会话树**里，用 `/resume` / `/tree` / `/fork` 找回 |

---

## 17. 一次完整会话的样子

```text
$ cd ~/git/your-project && pi
> /autoresearch optimize unit test runtime, monitor correctness

[autoresearch] 目标确认：pnpm test 总耗时↓（秒），约束：测试必须全绿
[autoresearch] 写入 .auto/prompt.md / .auto/measure.sh
[autoresearch] 基线建立：total_s = 42.3

#1  keep    42.3s  baseline
#2  discard 44.1s  并行度调到 8 —— 机器只有 4 核，抢不到资源
#3  keep    38.1s  换 vitest forks pool
#4  checks_failed 38.0s  改了 setup.ts 后类型检查失败 → 已回滚
#5  keep    31.7s  调 worker 数与 timeout

confidence 3.4x (likely real)
Loop 7m 2s · run 32s · checks 10s · longest: agent/other 6m 20s

> /autoresearch finalize
[finalize] 提议 2 个独立分支（来自 merge-base）：
  1. Switch test runner to forks pool   42.3s → 38.1s (-9.9%)
  2. Tune worker count and timeouts     38.1s → 31.7s (-16.8%)
  确认后创建分支
```

---

## 18. 脚本化 / 非交互驱动（实战踩坑，v2.4.0 实测）

### 18.1 必须显式激活：目录里有 `.auto/` ≠ 自动开跑

扩展源码 `extensions/pi-autoresearch/index.ts` 里的 `shouldAutoActivateAutoresearch()`：

```ts
if (!hasSessionFiles) return false;
// Every Pi session must explicitly opt in (/autoresearch, /autoresearch resume, or a skill).
// Opening a brand-new Pi in a directory that already has .auto/ stays cleanly off (no panel hijack).
return recordedDecision === true;
```

结论：**新开一个 pi，即使当前目录已经有 `.auto/prompt.md`，模式仍是 off**。
必须在这个会话里显式执行过一次 `/autoresearch`（或 `/autoresearch resume` / 调用 create skill），
扩展才会把 `pi-autoresearch.activation{active:true}` 写进**会话树**；之后的 `pi -c` 续跑才可能自动恢复。

而两个实验工具是用 `defaultActive: false` 注册的（`registerGatedTool`），
只有 loop 的 phase ≠ `"off"` 时才由 `syncGatedTools()` 暴露给模型。
**没激活 = 模型根本看不到 `experiment_set` / `experiment`**，它只会用 bash/read 自己瞎搞。

### 18.2 与 pi-codemode-extension 冲突（本机实测，最容易踩）

本机还装着 `pi-codemode-extension`：它把内置工具收进单个 `exec` 工具，
而 codemode API 只暴露**内置**那几把（read / write / edit / bash / grep / find / ls）。
扩展自己带的工具（experiment_set / experiment）**不在 codemode API 里**。

结果：开着 codemode 时，模型只看得到 `exec`，永远调不到 autoresearch 的工具
（会话记录里 toolName 只有 exec，而 `experiment` 一个都没出现）。

两种解法：

- 交互式：TUI 里执行 `/codeMode` 把 codemode 关掉；
- 脚本化：`pi --no-extensions -e npm:pi-autoresearch ...` —— 只加载 autoresearch 这一个扩展。

### 18.3 可用的脚本化配方（两段式，实测有效）

`pi -p`（print 模式）只处理一个 prompt 就退出，所以要分两段：

```bash
cd /path/to/project

# 第一段：执行斜杠命令 → 模式置 on，目标文本作为 user message 注入。
# print 模式随后那一轮会被中止（会话里 stopReason=aborted），扩展随即把状态置为 paused。
pi --no-extensions -e npm:pi-autoresearch -p "/autoresearch <目标描述>"

# 第二段：续跑同一会话。扩展从会话树恢复为 paused，
# 而 paused 状态下工具仍然可见 → 可以正常调 experiment_set / experiment。
pi --no-extensions -e npm:pi-autoresearch -c -p "先 experiment_set 配置指标，再跑 N 次 experiment，然后停止并汇报"
```

两个坑：

1. `-c` 是"续跑**当前目录最近一次**会话"，所以同一时刻这个目录里只能有一个 pi 进程
   （并发跑会互相污染 `.auto/` 与 git 分支）；
2. 一定要显式限制实验次数（`experiment_set` 的 `max_iterations` 或 `.auto/config.json` 的
   `maxIterations`），否则 skill 里的 "LOOP FOREVER" 会一直跑。

### 18.4 怎么验证"工具到底有没有被暴露"

直接看会话记录里的 toolName：

```bash
f=$(ls -t ~/.pi/agent/sessions/<目录slug>/*.jsonl | head -1)
grep -o '"toolName":"[A-Za-z_]*"' "$f" | sort | uniq -c
```

| 观察到的 toolName | 结论 |
|---|---|
| 只有 `exec` | codemode 挡住了扩展工具 → 按 18.2 处理 |
| 只有 `bash` / `read` | autoresearch 没激活 → 先执行 `/autoresearch` |
| 出现 `experiment_set` / `experiment` | 工具已暴露，可以跑循环了 |

---

## 19. 实战案例：mp（微信公众号发布机）渲染提速 5×

在 `/Users/lex/git/mp` 上跑的真实一轮（2026-12-17，pi-autoresearch v2.4.0）。

### 19.1 这个项目算不算"有基准能力的项目目录"

**算，而且相当典型**：

| 条件 | mp 的情况 |
|---|---|
| 有可自动化的度量 | 渲染一篇文章的墙钟耗时（`render_ms`） |
| 有本地可跑的负载 | `card_render.render_file()` —— 纯本地，node + marked，**不碰网络、不碰凭证** |
| 有确定性输出 | 渲染结果逐字节可比对（sha256） |
| 有现成的正确性口径 | `lib/verify.py`（空 li / 残留换行 / 非法 code style / 卡片数） |
| 跑得够快 | 单次渲染 ~0.5s，5 次取中位 ≈ 2.7s，远低于 300s 目标 |

### 19.2 搭好的会话文件（`.auto/`）

| 文件 | 内容要点 |
|---|---|
| `prompt.md` | 目标 / 主指标 `render_ms` / 可改范围（只 `lib/card_render.py`）/ 禁改项（`.env`、`build/`、`articles/`）/ 约束（输出必须逐字节不变）/ 已知热点 |
| `measure.sh` | 调 `.auto/bench.py`：每次都起**全新进程**渲染 5 次取中位 → `METRIC render_ms=...` |
| `checks.sh` | 调 `.auto/check.py`：sha256 比对基线 + `verify.py` 验收口径；任一不过 → `checks_failed` → 阻止 keep |
| `config.json` | `{"maxIterations": 3}` |

> 关键设计：**基准必须按"全新进程"测**。mp 的真实用法是"一条命令推一篇"，每次 CLI 都是新进程；
> 只在进程内测会把 `_MARKED_CACHE` 之类的缓存藏起来，测出来的数对真实用户毫无意义。

### 19.3 跑出来的结果

```text
run 1  keep   515.0 ms  baseline: 未修改任何代码            commit f696c11
run 2  keep   101.9 ms  优化 resolve_marked：快路径优先       commit 48a073f
```

- **-80.2%，5.05× 提速**，且 `.auto/` 全程没进 git（`commit 48a073f` 只含 `lib/card_render.py` 一个文件）；
- commit message 自动带上度量结果：`Result: {"status":"keep","render_ms":101.9,...}`；
- `.auto/log.jsonl` 逐条记录（`type=config` / run / status / metric / description / commit）；
- 独立复测 HEAD：`render_ms=102.4`；背压检查：HTML 与基线**逐字节一致** + 验收口径全绿 → 行为零变化，纯提速。

真正的优化点是原代码的顺序问题：`resolve_marked()` 的候选里**已经有一个能命中的已知路径**，
但代码在**检查候选之前**就先跑了 `npm root -g` + 对全局 node_modules 的**递归 glob** ——
每次新进程都要为此付 0.5~1.3 秒。改成"快路径（纯 stat）先查，全落空才走慢路径"即可。

### 19.4 这个案例说明什么

- **基准要按真实使用方式来测**（新进程 vs 进程内），否则测的是缓存不是产品；
- **背压检查用"输出逐字节不变"** 比"跑通测试"更强：它把"性能优化"和"改行为"彻底分开；
- 扩展的 git 行为很干净：keep 时只提交纯代码，`.auto/` 走 `.git/info/exclude`；
- 热点往往不是"算法慢"，而是**顺序错了**——把廉价的判断放到昂贵的判断前面。

## 附录 A：相关文件位置（本机）

| 用途 | 路径 |
|---|---|
| 安装包 | `~/.pi/agent/npm/node_modules/pi-autoresearch/` |
| 扩展源码 | `~/.pi/agent/npm/node_modules/pi-autoresearch/extensions/pi-autoresearch/` |
| Skills | `~/.pi/agent/npm/node_modules/pi-autoresearch/skills/`（create / finalize / hooks） |
| Hooks 参考脚本 | `.../skills/autoresearch-hooks/examples/{before,after}/` |
| 快捷键配置（可选） | `~/.pi/agent/extensions/pi-autoresearch.json` |
| 会话产物（每个项目） | `<项目根>/.auto/`（prompt.md / measure.sh / checks.sh / log.jsonl / ideas.md / config.json / hooks/） |

## 附录 B：上游链接

- 仓库：<https://github.com/davebcn87/pi-autoresearch>
- 站点：<https://davebcn87.github.io/pi-autoresearch/>
- 配置文档：<https://davebcn87.github.io/pi-autoresearch/configuration.html>
- CHANGELOG：仓库内 `CHANGELOG.md`
- 原理参考：[karpathy/autoresearch](https://github.com/karpathy/autoresearch)
