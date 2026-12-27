# 平台工程（Platform）

本分类收录 GCP **平台工程** 的建设笔记：以 GitOps（Argo CD / Flux）为核心的持续交付体系、IaC（Terraform）目录规范与资源集模板，以及 release 流水线的架构设计。

- 全部文件：**370**（其中 Markdown **113**）
- 覆盖主题：GitOps · Argo CD / ApplicationSet · Kustomize · Terraform · Release 架构

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---|
| [gitops/](gitops/) | GitOps 体系总览与脑图、Argo CD 管理/应用/Appset 专题、踩坑与 POC 记录，含 [argocd-topics/](gitops/argocd-topics/)、[examples/](gitops/examples/)、[diagrams/](gitops/diagrams/)、[eli5/](gitops/eli5/)、[scripts/](gitops/scripts/) | 312（97 md） |
| [release/](release/) | Release 流水线的架构文档与流程图，含 [architecture/](release/architecture/) 与 [example-infra-gcp-release/](release/example-infra-gcp-release/) | 19（7 md） |
| [terraform/](terraform/) | Terraform 目录结构、State 与 Backend 选型、资源集（resourceset）规范与模板，含 [references/](terraform/references/)、[templates/](terraform/templates/)、[examples/](terraform/examples/)、[scripts/](terraform/scripts/)、[resourceset/](terraform/resourceset/) | 39（9 md） |

## 重点内容

- [gitops/README.md](gitops/README.md)：GitOps 分类总览与阅读顺序。
- [gitops/SUMMARY.md](gitops/SUMMARY.md)：GitOps 文档脉络汇总（先看这个）。
- [gitops/argocd-mindmap.md](gitops/argocd-mindmap.md)：Argo CD 知识脑图（另有 [gitops/ucp-mindmap.md](gitops/ucp-mindmap.md) 覆盖统一控制平面）。
- [gitops/argocd-admin-guide.md](gitops/argocd-admin-guide.md)：Argo CD 管理员指南。
- [gitops/argocd-application-guide.md](gitops/argocd-application-guide.md)：Application 与 ApplicationSet 实践指南。
- [gitops/argocd-topics/README.md](gitops/argocd-topics/README.md)：Argo CD 深度专题索引（架构、高可用、SSO、RBAC、Appset、OPA、GitHub App、故障排查）。
- [gitops/examples/argocd-application/README.md](gitops/examples/argocd-application/README.md)：9 个渐进式 Argo CD Application 示例（含多源、跨集群、Hooks）。
- [release/architecture/README.md](release/architecture/README.md)：Release 架构文档入口（含 [release/architecture/00-architecture-overview.md](release/architecture/00-architecture-overview.md) 总览）。
- [terraform/README.md](terraform/README.md)：Terraform 目录导航与使用说明（另见 [terraform/references/state-and-backend.md](terraform/references/state-and-backend.md)）。
- [terraform/resourceset/SCHEMA.md](terraform/resourceset/SCHEMA.md)：资源集（resourceset）文件格式定义。

## 相关

- 上级：[GCP 知识库](../README.md)
- 兄弟分类：[计算资源](../compute/README.md) · [数据与存储](../data/README.md) · [架构决策记录](../adr/README.md)
- 关联主题：[GKE 集群](../compute/gke/docs/gke-upgrade.md) · [Cloud Build](../compute/cloud-build/README.md)
