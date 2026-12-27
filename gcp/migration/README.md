# 迁移（Migration）

本目录收录跨项目 / 跨产品的搬迁方案：**DNS 切换**、**Secret Manager 迁移**、**GKE Namespace 导出导入**，以及 **POP 平台迁移到联邦 GCP** 的整体规划。

共 **70** 个文件（其中 34 个 Markdown）：4 个子目录，加上根目录散落的 20 个文件。

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---:|
| [migrate-dns/](migrate-dns/) | DNS 跨项目迁移：发现 → 预置目标 → 执行 → 回滚 → 清理五阶段脚本；下含 [examples/](migrate-dns/examples/) | 17 |
| [migrate-secret-manage/](migrate-secret-manage/) | Secret Manager 跨项目迁移：准备 → 发现 → 导出 → 导入 → 校验 → 应用更新 | 12 |
| [migration-info/](migration-info/) | 迁移过程中的 namespace 统计报告存档 | 3 |
| [pop-migrate/](pop-migrate/) | GKE 跨项目 Namespace 迁移工具：export / import / validate / cleanup + 配置与模板；下含 [docs/](pop-migrate/docs/) | 18 |

### 根目录散落文件（20 个）

| 文件 | 说明 |
|:---|:---|
| [migrate-concepts.md](migrate-concepts.md) | POP 平台迁移核心概念脑图 |
| [plan.md](plan.md) | POP 迁移方案与权重切分示例 |
| [Kiro-pop-plan.md](Kiro-pop-plan.md) | POP 平台迁移到联邦 GCP 的完整方案 |
| [gemini-pop-plan.md](gemini-pop-plan.md) | POP 迁移设计方案（另一版本） |
| [crossplane-gcp-family-best-practices.md](crossplane-gcp-family-best-practices.md) | Crossplane + GCP Family 最佳实践（v2 方向） |
| [argo-cd-release.md](argo-cd-release.md) | 基于 Argo CD 的 GCP Release 推送探索（v1 存档，已被 Crossplane 方案取代） |
| [argocd.md](argocd.md) | Argo CD / GitOps 核心理念笔记 |
| [migrate-gcp-redis.md](migrate-gcp-redis.md) | GCP Redis 实例跨项目迁移方案（VPC 对等 + 中转机） |
| [gar-container.md](gar-container.md) | 绕过 nexus 证书验证、以 GAR 中转镜像的方案 |
| [complex-deployment.yaml](complex-deployment.yaml) | 迁移演练用的复杂 Deployment 样例 |
| [get-ns-information.md](get-ns-information.md) · [get-ns-information.sh](get-ns-information.sh) | GKE namespace 信息采集（循环版，文档与脚本） |
| [get-ns-info-fast.md](get-ns-info-fast.md) · [get-ns-info-fast.sh](get-ns-info-fast.sh) | 基于 JSON 解析的加速版采集脚本 |
| [get-ns-stats.md](get-ns-stats.md) · [get-ns-stats.sh](get-ns-stats.sh) | namespace 资源统计（迁移视角） |
| [get-ns-stats-qwen.md](get-ns-stats-qwen.md) | 统计脚本的快速执行优化版说明 |
| [get-ns-stats-gemini.sh](get-ns-stats-gemini.sh) · [get-ns-stats-kiro-enhance.sh](get-ns-stats-kiro-enhance.sh) · [get-ns-stats-optimized.sh](get-ns-stats-optimized.sh) | 统计脚本的多个增强版本 |

## 重点内容

- [migrate-concepts.md](migrate-concepts.md) — 先看这张概念脑图，建立 POP 迁移的整体认知
- [Kiro-pop-plan.md](Kiro-pop-plan.md) — POP 平台迁移到联邦 GCP 的完整方案
- [crossplane-gcp-family-best-practices.md](crossplane-gcp-family-best-practices.md) — Release 交付方向的 v2 最佳实践
- [migrate-dns/README.md](migrate-dns/README.md) — DNS 迁移工具入口：零停机切换与 5 分钟回滚
- [migrate-dns/examples/migration-checklist.md](migrate-dns/examples/migration-checklist.md) — DNS 迁移检查清单
- [migrate-secret-manage/README.md](migrate-secret-manage/README.md) — Secret Manager 迁移工具入口
- [pop-migrate/README.md](pop-migrate/README.md) — namespace 迁移工具入口：导出 / 导入 / 校验 / 清理
- [pop-migrate/docs/USAGE.md](pop-migrate/docs/USAGE.md) — 使用指南
- [pop-migrate/COMPATIBILITY.md](pop-migrate/COMPATIBILITY.md) — 工具兼容性说明
- [migrate-gcp-redis.md](migrate-gcp-redis.md) — Redis 实例跨项目迁移（私有网络通道方案）

## 相关

- [GCP 知识库总览](../README.md)
- [可观测性（Observability）](../observability/README.md)
- [运维（Ops）](../ops/README.md)
- [架构决策记录（ADR）](../adr/README.md)
