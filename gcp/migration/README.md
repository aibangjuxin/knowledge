# 迁移（Migration）

本目录收录跨项目 / 跨产品的搬迁方案：**DNS 切换**、**Secret Manager 迁移**、**GKE Namespace 导出导入**，以及 **POP 平台迁移到联邦 GCP** 的整体规划。

共 **67** 个文件（其中 31 个 Markdown），按「迁移对象」归入 8 个子目录。

> 与交付相关的 GitOps / Release 内容不在本目录，见 [platform/](../platform/)。

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---:|
| [migrate-dns/](migrate-dns/) | DNS 跨项目迁移：发现 → 预置目标 → 执行 → 回滚 → 清理五阶段脚本；下含 [examples/](migrate-dns/examples/) | 17（9 md） |
| [migrate-secret-manage/](migrate-secret-manage/) | Secret Manager 跨项目迁移：准备 → 发现 → 导出 → 导入 → 校验 → 应用更新 | 12（4 md） |
| [pop-migrate/](pop-migrate/) | GKE 跨项目 Namespace 迁移工具：export / import / validate / cleanup + 配置与模板；下含 [docs/](pop-migrate/docs/) | 18（5 md） |
| [pop-plan/](pop-plan/) | POP 平台迁移到联邦 GCP 的整体方案、权重切分与概念脑图 | 4（4 md） |
| [ns-stats/](ns-stats/) | 迁移前的 namespace 信息采集与资源统计脚本（盘点视角） | 10（4 md） |
| [redis-migration/](redis-migration/) | GCP Redis 实例跨项目迁移方案（VPC 对等 + 中转机） | 1（1 md） |
| [migration-info/](migration-info/) | 迁移过程中的 namespace 统计报告存档 | 3（3 md） |
| [samples/](samples/) | 迁移演练用的样例清单 | 1 |

## 重点内容

- [pop-plan/migrate-concepts.md](pop-plan/migrate-concepts.md) — 先看这张概念脑图，建立 POP 迁移的整体认知
- [pop-plan/kiro-pop-plan.md](pop-plan/kiro-pop-plan.md) — POP 平台迁移到联邦 GCP 的完整方案
- [pop-plan/plan.md](pop-plan/plan.md) — 权重切分示例
- [migrate-dns/README.md](migrate-dns/README.md) — DNS 迁移工具入口：零停机切换与 5 分钟回滚
- [migrate-dns/examples/migration-checklist.md](migrate-dns/examples/migration-checklist.md) — DNS 迁移检查清单
- [migrate-secret-manage/README.md](migrate-secret-manage/README.md) — Secret Manager 迁移工具入口
- [pop-migrate/README.md](pop-migrate/README.md) — namespace 迁移工具入口：导出 / 导入 / 校验 / 清理
- [pop-migrate/docs/USAGE.md](pop-migrate/docs/USAGE.md) — 使用指南
- [pop-migrate/COMPATIBILITY.md](pop-migrate/COMPATIBILITY.md) — 工具兼容性说明
- [redis-migration/migrate-gcp-redis.md](redis-migration/migrate-gcp-redis.md) — Redis 实例跨项目迁移（私有网络通道方案）
- [ns-stats/README.md](ns-stats/README.md) — 迁移盘点脚本入口

## 相关

- [GCP 知识库总览](../README.md)
- [可观测性（Observability）](../observability/README.md)
- [运维（Ops）](../ops/README.md)
- [平台工程（Platform）](../platform/README.md)
- [架构决策记录（ADR）](../adr/README.md)
