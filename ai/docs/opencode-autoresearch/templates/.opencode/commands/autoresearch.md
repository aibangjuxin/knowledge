---
description: 启动或恢复一个自主实验循环（改代码 → 跑基准 → 判定 → 循环）
---

进入 autoresearch 模式。目标：$ARGUMENTS

按顺序做：

1. 读 `.auto/prompt.md`（不存在就创建它：目标 / 指标 / 作用域 / 禁改清单 / 约束）。
   读 `.auto/config.json` 了解预算和指标配置。
2. 读 `.auto/log.jsonl`（如果有）——了解已经试过什么、当前基线和最好成绩是多少。
   不要重复已经失败且没有新想法的尝试。
3. 如果没有基准脚本，提示用户创建 `.auto/measure.sh`（或从目标推断一个），
   确认它输出 `METRIC <name>=<number>`。
4. 调用 `experiment_set` 记录本会话的指标定义与方向（lower / higher）。
5. 立刻执行第一轮：改代码 → 调 `experiment`。
6. 之后持续循环：每轮一个假设、一次改动、一次 `experiment`。
   不要停下来问用户，除非遇到 `experiment` 报错或达到预算上限。

如果 `.auto/prompt.md` 已存在且本轮有明确的 continuation 上下文，
把它当作"继续上一轮"处理：先读 `.auto/log.jsonl` 尾部，避开已经试过的思路。
