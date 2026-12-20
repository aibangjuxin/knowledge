#!/usr/bin/env bash
# 基准脚本：这是"裁判"。不要改它——改了等于作弊。
#
# 契约：
#   - 必须整行输出 METRIC <name>=<number>
#   - 值必须是有限数；指标名只允许 \w . µ
#   - 第一个成功运行会成为 baseline
#   - 整个脚本建议控制在 5 分钟以内
set -euo pipefail

# ---- 前置检查（快速失败，别让缺依赖变成"指标变差"）----
# command -v pnpm >/dev/null || { echo "missing pnpm" >&2; exit 1; }

# ---- 跑负载 ----
# pnpm test

# ---- 输出指标 ----
echo "METRIC total_ms=15200"

# 次要指标（可选，用于观察权衡）
# echo "METRIC p99_ms=44.5"
# echo "METRIC bundle_kb=812"
