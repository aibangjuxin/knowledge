# 运维（Ops）

本目录收录日常运维实操：**平台信息采集与巡检脚本**、**资源清理规范**、**容量与高可用设计笔记**、**通用命令行小工具**。

共 **30** 个文件（其中 18 个 Markdown），分 4 个子目录。

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---:|
| [gcp-infor/](gcp-infor/) | GCP 平台信息采集工具集（neofetch 风格）：`gcpfetch`、`gcp-explore.sh`、函数库；下含 [assistant/](gcp-infor/assistant/) 与 [linux-scripts/](gcp-infor/linux-scripts/) | 15 |
| [housekeep/](housekeep/) | 资源清理规范：闲置实例等资源的回收流程 | 1 |
| [misc/](misc/) | 杂项笔记：容量规划与备份策略、高可用与弹性设计、大内存/CPU 分析、拓扑草图 | 11 |
| [tools/](tools/) | 通用小工具：jq 过滤写法、git 脚本 | 3 |

## 重点内容

- [gcp-infor/README.md](gcp-infor/README.md) — 平台信息工具集总入口与快速开始
- [gcp-infor/gcpfetch-README.md](gcp-infor/gcpfetch-README.md) — `gcpfetch` 命令详解与适用场景
- [gcp-infor/REVIEW-REPORT.md](gcp-infor/REVIEW-REPORT.md) — 脚本集评审报告
- [gcp-infor/assistant/README.md](gcp-infor/assistant/README.md) — Linux 环境笔记与校验辅助脚本
- [gcp-infor/linux-scripts/gcp-knowledge.md](gcp-infor/linux-scripts/gcp-knowledge.md) — GCP 平台知识在 Linux 环境下的落地
- [housekeep/instance-delete.md](housekeep/instance-delete.md) — GCP 资源清理指南
- [misc/resilience/resilience.md](misc/resilience/resilience.md) — GCP API 平台弹性增强规划
- [misc/resilience/high-availability.md](misc/resilience/high-availability.md) — 高可用配置现状与改造思路
- [misc/capacity/capacity-planning-and-backup.md](misc/capacity/capacity-planning-and-backup.md) — 容量规划与备份策略
- [tools/filter-jq.md](tools/filter-jq.md) — jq 过滤 JSON 的实用写法

## 相关

- [GCP 知识库总览](../README.md)
- [可观测性（Observability）](../observability/README.md)
- [迁移（Migration）](../migration/README.md)
- [架构决策记录（ADR）](../adr/README.md)
