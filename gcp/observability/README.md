# 可观测性（Observability）

本目录收录 GCP / GKE 环境的可观测性实践：**成本采集与优化**、**日志检索与配额治理**、**报表看板与数据管道**。

共 **118** 个文件（其中 91 个 Markdown），分 3 个子目录。

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---:|
| [cost/](cost/) | 成本采集与分析：Cloud Logging 成本、GKE 资源消耗与成本分摊、跨项目 TLS 暴露的计费原则；下含 [gcp-cost/](cost/gcp-cost/) 工具包 | 23 |
| [dashboard/](dashboard/) | 报表看板：BigQuery 查询 + Looker Studio 看板文档、HTML 计算器与统计脚本，实体集中在 [report/](dashboard/report/) | 64 |
| [logs/](logs/) | 日志检索与治理：跨项目日志共享、Shared VPC 日志追踪、Fluentd 采集、Splunk 对接；下含 [docs/](logs/docs/)、[scripts/](logs/scripts/)、[splunk/](logs/splunk/) | 31 |

## 重点内容

- [cost/README.md](cost/README.md) — 成本知识库索引：定价拉取、SQL 成本、GKE 成本分摊一览
- [cost/cross-project-public-tls-mtls-billing.md](cost/cross-project-public-tls-mtls-billing.md) — 跨 Project × Public TLS/mTLS 服务暴露的计费原则与月费估算模型
- [cost/gcp-cost/README.md](cost/gcp-cost/README.md) — Cloud Logging 成本优化工具包：审计脚本 + Terraform 模块 + 日志桶归档
- [cost/gcp-cost/gcp-logging-cost-optimization-guide.md](cost/gcp-cost/gcp-logging-cost-optimization-guide.md) — 日志成本优化完整指南
- [cost/gke-cost-allocations.md](cost/gke-cost-allocations.md) — GKE 费用分配与集群用量计量的完整操作步骤
- [dashboard/report/README.md](dashboard/report/README.md) — 报表知识库索引：docs / html / scripts 三类资产说明
- [dashboard/report/docs/looker-studio.md](dashboard/report/docs/looker-studio.md) — Looker Studio 关键概念与建表、看板实践
- [logs/README.md](logs/README.md) — 日志知识库索引：分析、采集、跨项目追踪三条主线
- [logs/log-limition.md](logs/log-limition.md) — GCP 日志监控与配额限制最佳实践
- [logs/cross-project-sharing-logs.md](logs/cross-project-sharing-logs.md) — 跨项目日志共享最佳实践

## 相关

- [GCP 知识库总览](../README.md)
- [运维（Ops）](../ops/README.md)
- [迁移（Migration）](../migration/README.md)
- [架构决策记录（ADR）](../adr/README.md)
