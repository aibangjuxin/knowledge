# 计算资源（Compute）

本分类收录 GCP **计算资源** 的构建、部署与运维笔记：从镜像仓库、CI 构建、Serverless，到虚拟机与 Kubernetes 集群的日常实操。

- 全部文件：**223**（其中 Markdown **171**）
- 覆盖产品：Artifact Registry · Cloud Build · Cloud Run · Compute Engine · GKE · Vertex AI

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---|
| [artifact-registry/](artifact-registry/) | 镜像仓库清理策略的评估与设计文档，以及只读盘点脚本 | 4（3 md） |
| [cloud-build/](cloud-build/) | Cloud Build 基础概念、流水线写法与 [examples/](cloud-build/examples/) YAML 示例（Docker 到 Cloud Run、PR 检查、CVE 自动修复等） | 19（8 md） |
| [cloud-run/](cloud-run/) | Cloud Run 服务与 Job 的部署、调试、自动化与合规校验，含 [container-validation/](cloud-run/container-validation/)、[cloud-run-violation/](cloud-run/cloud-run-violation/)、[cloud-run-debug/](cloud-run/cloud-run-debug/)、[cloud-run-automation/](cloud-run/cloud-run-automation/)、[onboarding/](cloud-run/onboarding/)、[verify/](cloud-run/verify/) | 74（54 md） |
| [gce/](gce/) | GCE 实例排障、机型与高可用术语、防火墙命中与流量日志，含 [rolling/](gce/rolling/) 滚动更新脚本 | 67（54 md） |
| [gke/](gke/) | GKE 集群接入、节点池与自动伸缩、版本升级与多租户设计，含 [docs/](gke/docs/) 与 [script/](gke/script/) | 55（48 md） |
| [vertex-ai/](vertex-ai/) | Vertex AI 的 BYOC 训练、预测与 CI/CD 接入 | 4（4 md） |

## 重点内容

- [gke/what-gke.md](gke/what-gke.md)：GKE 是什么，一句话建立整体认知。
- [gke/docs/gke-upgrade.md](gke/docs/gke-upgrade.md)：GKE 版本升级 runbook（含 Static Pod 合规预检）。
- [gke/docs/multi-tenant-cluster.md](gke/docs/multi-tenant-cluster.md)：多租户集群设计。
- [gke/gke-mindmap.md](gke/gke-mindmap.md)：GKE 知识点脑图。
- [cloud-run/gcp-cloud-run-deploy.md](cloud-run/gcp-cloud-run-deploy.md)：Cloud Run 部署实操。
- [cloud-run/container-validation/README.md](cloud-run/container-validation/README.md)：容器启动校验工具箱（校验器、配置与 Dockerfile）。
- [cloud-build/README.md](cloud-build/README.md)：Cloud Build 目录导航与用法说明。
- [cloud-build/how-to-autofix-cve-with-cloud-build.md](cloud-build/how-to-autofix-cve-with-cloud-build.md)：用 Cloud Build 自动修复 CVE。
- [gce/instance-groups.md](gce/instance-groups.md)：实例组（MIG）核心概念与用法。
- [artifact-registry/README.md](artifact-registry/README.md)：镜像仓库清理策略设计入口。

## 相关

- 上级：[GCP 知识库](../README.md)
- 兄弟分类：[数据与存储](../data/README.md) · [平台工程](../platform/README.md) · [架构决策记录](../adr/README.md)
- 常用脚本入口：[gke/script/upgrade-gke-cluster.sh](gke/script/upgrade-gke-cluster.sh) · [gke/script/audit-static-pod-refs.sh](gke/script/audit-static-pod-refs.sh)
