# 发布流水线（Release）

Release 交付方向的架构与实践：流水线架构图、示例基础设施仓库，以及若干历史方案的存档。

> ⚠️ 本目录包含**已废弃方案**（Crossplane / Argo CD Release），仅作历史参考。
> 现役方向是 Kubernetes 原生 GitOps，见 [gitops/](../gitops/)。

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---:|
| [architecture/](architecture/) | 发布流水线架构说明与交互式架构图（HTML） | 70（7 md） |
| [example-infra-gcp-release/](example-infra-gcp-release/) | 示例基础设施仓库（Release 落地样例） | 2 |

## 根目录文件

| 文件 | 状态 | 说明 |
|:---|:---|:---|
| [release-workflow-architecture.html](release-workflow-architecture.html) | 现役 | 发布流水线交互式架构图 |
| [argo-cd-release.md](argo-cd-release.md) | ⚠️ 已废弃 | 基于 Argo CD 的 GCP Release 推送探索（v1 存档） |
| [crossplane-gcp-family-best-practices.md](crossplane-gcp-family-best-practices.md) | ⚠️ 已废弃 | Crossplane + GCP Family 最佳实践（Crossplane 已停用） |

## 相关

- [平台工程（Platform）](../README.md)
- [GitOps（Argo CD / Flux）](../gitops/README.md)
- [基础设施即代码（Terraform）](../terraform/README.md)
