# Autoresearch: <把目标写这里>

> 这是会话的"心脏"。上下文被压缩后，agent 会重新读这个文件重建状态。
> 每轮实验后更新 "What's Been Tried"。

## Objective
<具体优化什么？工作负载是什么？>

## Metrics
- **Primary**: <name> (<unit>, lower/higher is better)
- **Secondary**: <name>, <name> — 独立权衡观察项（不是优化目标）

## How to Run
`./.auto/measure.sh` — 输出 `METRIC name=number`。

## Files in Scope
- <file> — <它是什么，允许改什么>

## Off Limits
- .auto/measure.sh — 基准本身，改它等于作弊
- .auto/checks.sh — 正确性检查
- <file/path> — <为什么不能碰>

## Constraints
- 测试必须全部通过
- 不许降低精度/正确性来换指标
- 不许为了指标好看而特化基准

## What's Been Tried
<按轮次追加：>
- **#N (keep, metric 152 → 140)** — <用了什么手段，为什么有效>
- **#N (discard)** — <试了什么，为什么不行> ← **死路，别重复**
