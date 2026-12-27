# 09 · 参考链接

## 9.1 SLIM（AGNTCY）

| 内容 | 链接 |
|---|---|
| 主仓库 | https://github.com/agntcy/slim |
| Chart 仓库（`charts/slim` 等） | https://github.com/agntcy/slim-staging |
| Chart 源码（slim） | https://github.com/agntcy/slim-staging/blob/main/charts/slim/values.yaml |
| Chart 源码（control plane） | https://github.com/agntcy/slim-staging/blob/main/charts/slim-control-plane/Chart.yaml |
| 文档站 | https://slim.agntcy.org |
| 数据面安装（含 Docker/Helm 用法） | https://slim.agntcy.org/slim/components/data-plane/install/ |
| 数据面配置参考 | https://slim.agntcy.org/slim/components/data-plane/config/ |
| 路由与域（domains/links/segments） | https://slim.agntcy.org/slim/architecture/routing/ |
| CLI（`slimctl`） | https://slim.agntcy.org/slim/components/cli/ |
| Go SDK | https://github.com/agntcy/slim-bindings-go |
| 其它语言 SDK | https://github.com/agntcy/slim-a2a-go · https://github.com/agntcy/slim-mcp-python |
| 协议规范 | https://github.com/agntcy/slim-spec |
| OCI Chart | `oci://ghcr.io/agntcy/slim/helm/slim`（`v2.9.2`） |

## 9.2 Kubernetes / Helm

| 内容 | 链接 |
|---|---|
| Sidecar Containers（native sidecar） | https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/ |
| Mutating Admission Webhook | https://kubernetes.io/docs/reference/access-authn-authz/extensible-admission-controllers/ |
| Kustomize `helmCharts` | https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/helmcharts/ |
| Helm post-renderer | https://helm.sh/docs/topics/advanced/#post-renderer |
| Helm `template` 命令 | https://helm.sh/docs/helm/helm_template/ |
| Helm SDK（Go） | https://pkg.go.dev/helm.sh/helm/v3 |
| Flux HelmRelease postRenderers | https://fluxcd.io/flux/components/helm/helmreleases/#post-renderers |
| Flux helm-controller | https://fluxcd.io/flux/components/helm/helm-controller/ |
| Kyverno mutate 策略 | https://kyverno.io/docs/writing-policies/mutate/ |
| Kyverno Policy Library | https://kyverno.io/policies/ |
| OPA Gatekeeper（仅校验） | https://open-policy-agent.github.io/gatekeeper/ |

## 9.3 GCP / GKE

| 内容 | 链接 |
|---|---|
| GKE Workload Identity | https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity |
| GKE 集群版本说明 | https://cloud.google.com/kubernetes-engine/docs/concepts/release-notes |
| GKE Autopilot 安全限制 | https://cloud.google.com/kubernetes-engine/docs/concepts/autopilot-security |
| Pod Security Standards | https://kubernetes.io/docs/concepts/security/pod-security-standards/ |
| NetworkPolicy | https://kubernetes.io/docs/concepts/services-networking/network-policies/ |

## 9.4 本仓库内关联笔记

| 内容 | 路径 |
|---|---|
| KubeOps（Operator 驱动交付范式） | [../../kubeops/README.md](../../kubeops/README.md) |
| 交付范式对比（CI 推 / GitOps 拉 / Operator 驱动） | [../../kubeops/docs/04-delivery-paradigms.md](../../kubeops/docs/04-delivery-paradigms.md) |
| OPA Gatekeeper（准入校验） | [../../../OPA-Gatekeeper/README.md](../../../OPA-Gatekeeper/README.md) |
| GKE 专项笔记 | [../../../gcp/compute/gke/README.md](../../../gcp/compute/gke/README.md) |
| Docker 最佳实践 | [../../docker/README.md](../../docker/README.md) |

---

## 9.5 术语速查

| 术语 | 含义 |
|---|---|
| Chart | Helm 包（模板 + values） |
| Release | 一次 chart 安装的实例 |
| Render | 把模板 + values 渲染成 Kubernetes YAML（`helm template`） |
| Post-renderer | 渲染后处理钩子（`helm --post-renderer`） |
| Native sidecar | `initContainers` + `restartPolicy: Always`，K8s 1.28+ |
| Mutating webhook | 准入时修改对象（注入 sidecar 的机制） |
| Workload Identity | GKE 上 KSA ↔ GSA 的免密身份映射 |
| Data Plane / Control Plane | SLIM 的数据面（节点）/ 控制面（Controller） |

