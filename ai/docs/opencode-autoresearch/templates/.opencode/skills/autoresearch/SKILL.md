---
name: Autoresearch
description: 为 OpenCode 搭建并启动一个自主实验循环（改代码 → 跑基准 → 自动判定保留或回滚 → 循环）。当用户说"跑 autoresearch""优化 X""循环优化""自动实验"时使用。
---

# Autoresearch

在当前项目里搭建一个**自主实验回路**：改代码 → 跑基准 → 按指标判定保留或回滚 → 继续下一轮。

这个 skill 只负责**搭建**，不负责跑循环。跑循环靠 `experiment` 工具 + `/autoresearch` 命令。

## 搭建步骤

### 1. 问清（或推断）四件事

| 项 | 说明 |
|---|---|
| **目标** | 具体优化什么？工作负载是什么？ |
| **指标** | 主指标叫什么、单位、**lower 还是 higher 更好**？ |
| **命令** | 跑基准的命令是什么？ |
| **作用域** | 允许改哪些文件？哪些绝对不能碰？ |

如果用户没明确说，就从上下文推断，并**明确写进 `.auto/prompt.md`** 让他确认。
不要在指标方向上猜——lower/higher 反了会让整个循环优化到相反方向。

### 2. 建 `.auto/measure.sh`

```bash
#!/usr/bin/env bash
set -euo pipefail

# ---- 前置检查（快速失败）----
# command -v pnpm >/dev/null || { echo "missing pnpm" >&2; exit 1; }

# ---- 跑负载 ----
# pnpm test

# ---- 输出指标（必须整行独占）----
echo "METRIC total_ms=15200"
echo "METRIC p99_ms=44.5"     # 次要指标（可选）
```

要求：

- `chmod +x .auto/measure.sh`
- **必须**输出 `METRIC <name>=<number>`，整行独占，值必须是有限数
- 指标名只允许 `\w`、`.`、`µ`
- 快速且噪声低的基准：跑多轮取中位数再输出
- 目标耗时控制在 5 分钟以内（对应 `timeGoalSeconds`）

### 3. 建 `.auto/prompt.md`

```markdown
# Autoresearch: <目标>

## Objective
<具体优化什么，工作负载是什么。>

## Metrics
- **Primary**: <name> (<unit>, lower/higher is better)
- **Secondary**: <name> — 独立权衡观察项

## How to Run
`./.auto/measure.sh` — 输出 `METRIC name=number`。

## Files in Scope
- <file> — <它是什么，允许改什么>

## Off Limits
- <file/path> — <为什么不能碰>

## Constraints
- <硬约束：测试必须过 / 不许降精度 / 不许改基准 …>

## What's Been Tried
<每次实验后更新：关键胜利、架构洞察、死路。>
```

### 4. 建 `.auto/config.json`（可选）

```json
{
  "maxIterations": 20,
  "timeGoalSeconds": 300,
  "minDeltaPercent": 1.0
}
```

### 5. 确保 `.auto/` 不进 git

```bash
grep -qxF '.auto/' .git/info/exclude 2>/dev/null || echo '.auto/' >> .git/info/exclude
```

### 6. 启动

在 OpenCode 里执行：

```text
/autoresearch <用一句话说清目标>
```

## 常见坑

- **指标方向搞反** → 整个循环往反方向优化。第一件事确认方向。
- **基准噪声大于收益** → `minDeltaPercent` 按实测 A/A 抖动设（0.5%–2%），别拍脑袋。
- **工作区脏** → discard 会 `git clean -fdq` 删掉未跟踪文件。先 commit 干净。
- **改基准作弊** → 基准脚本在 Off Limits 里，且插件层会拒绝改它。
