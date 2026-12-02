# 10 —— 参考资料

> 全部为官方文档或官方源码；本组文档中带具体版本号/字段名的结论均出自下列来源。

## Helm

| 主题 | 链接 |
|:---|:---|
| Helm 4 完整变更日志（当前 4.3.1） | https://helm.sh/docs/changelog |
| Helm 官方文档（首页） | https://helm.sh/docs/ |
| Helm SDK 示例（`action` 包用法、`helm.sh/helm/v4` import 路径） | https://helm.sh/docs/sdk/examples |
| Helm 版本支持策略（Helm 3 EOL 时间线） | https://helm.sh/docs/topics/version_skew/ |
| Helm 架构（Client / Library / Action / Storage 分层） | https://helm.sh/docs/topics/architecture/ |
| Helm 4.0.0 release notes（SDK v4、server-side apply、插件体系） | https://github.com/helm/helm/releases/tag/v4.0.0 |
| Helm GitHub 源码（pkg/action/install.go —— 字段以实际版本为准） | https://github.com/helm/helm |
| Chart 模板最佳实践 | https://helm.sh/docs/chart_best_practices/ |
| Helm 4 概览与迁移要点（社区整理，含 v3→v4 破坏性变更） | https://www.ajayk.sh/blog/helm-4-whats-new-2026 |

## Cloud Build

| 主题 | 链接 |
|:---|:---|
| Cloud Build 触发器总览（仓库事件 / Pub/Sub / Webhook / 手动） | https://cloud.google.com/build/docs/triggers |
| 从 GitHub 构建代码库（GitHub 触发器创建） | https://cloud.google.com/build/docs/automating-builds/run-builds-on-github |
| 用 Webhook 事件自动触发构建（webhook 触发器 + Secret 鉴权） | https://docs.cloud.google.com/build/docs/automating-builds/create-webhook-triggers |
| 创建与管理触发器（gcloud 命令、service account、审批要求） | https://docs.cloud.google.com/build/docs/running-builds/automate-builds |
| `gcloud builds triggers create webhook` 参考 | https://cloud.google.com/sdk/gcloud/reference/builds/triggers/create/webhook |
| 构建触发器的服务账号（BYOSA 推荐） | https://docs.cloud.google.com/build/docs/securing-builds/service-accounts |
| 触发器的安全影响（PR 可执行构建的提示） | https://docs.cloud.google.com/build/docs/running-builds/automate-builds#security_implications_of_build_triggers |

## GKE / Config Sync

| 主题 | 链接 |
|:---|:---|
| 从 Artifact Registry 同步 Helm chart（`sourceType: helm`、RootSync 字段、值文件引用） | https://cloud.google.com/anthos-config-management/docs/how-to/sync-helm-charts-from-artifact-registry |
| Config Sync 文档首页（RootSync / RepoSync、字段参考） | https://cloud.google.com/kubernetes-engine/config-sync/docs |
| Config Sync 捆绑的 Helm / Kustomize 版本 | https://cloud.google.com/kubernetes-engine/config-sync/docs/reference/bundled-versions |
| 将代码库与 Kustomize 配置和 Helm 图表结合使用 | https://cloud.google.com/kubernetes-engine/config-sync/docs/tutorials/using-kustomize-and-helm |
| GKE Autopilot 特权工作负载与许可清单 | https://docs.cloud.google.com/kubernetes-engine/docs/concepts/about-autopilot-privileged-workloads |
| GKE Workload Identity 联邦（GKE 1.30+ 推荐方式） | https://docs.cloud.google.com/kubernetes-engine/docs/concepts/workload-identity |

## GitOps 控制器

| 主题 | 链接 |
|:---|:---|
| Flux HelmRelease API 文档 | https://fluxcd.io/flux/components/source/helmreleases/ |
| Flux HelmRepository（OCI 支持） | https://fluxcd.io/flux/components/source/helmrepositories/ |
| Argo CD Application（Helm source、values、syncPolicy） | https://argo-cd.readthedocs.io/en/stable/user-guide/application-specification/ |
| Argo CD 自定义健康检查与资源自愈 | https://argo-cd.readthedocs.io/en/stable/user-guide/health.md |
| Helm Operator（社区） | https://github.com/helm/helm-operator |

## 准入控制 / 注入

| 主题 | 链接 |
|:---|:---|
| Kyverno Mutate 策略（mutate patchStrategicMerge 注入容器） | https://kyverno.io/policies/other/clone-mutate/ |
| Kyverno MutatingAdmissionPolicy（v1.13+ CEL 变体） | https://kyverno.io/policies/other/mutating-admission-policy/ |
| OPA Gatekeeper（仅校验，不能注入） | https://open-policy-agent.github.io/gatekeeper/ |
| Kubernetes 动态准入控制（Admission Webhook 机制与超时） | https://kubernetes.io/docs/reference/access-authn-authz/extensible-admission-controllers/ |

## 相关内部笔记

| 文档 | 关系 |
|:---|:---|
| [devops/helm-sidecar](../helm-sidecar/README.md) | 前置探索：sidecar 形态的能力边界 |
| [devops/helm-sidecar/docs/04-helm-render-pipeline.md](../helm-sidecar/docs/04-helm-render-pipeline.md) | 渲染命令与 `--dry-run=server` 的细节 |
| [devops/helm-sidecar/docs/05-slim-chart-anatomy.md](../helm-sidecar/docs/05-slim-chart-anatomy.md) | SLIM chart 的资源结构与 Service selector 陷阱 |
| [devops/kubeops](../kubeops/README.md) | Operator 驱动 vs GitOps 驱动 |
