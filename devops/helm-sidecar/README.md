# Helm 渲染 + Sidecar 注入 —— 方案探索（GKE / SLIM 场景）

> **一句话结论**：完全可实现，但**不要把 `helm` 本身塞进 sidecar**。
> 正确姿势是：**在 CI 期用 `helm template` 把 SLIM chart 渲染成 YAML，再从中取出「容器定义 + 配置」，
> 以 sidecar 形式 patch 进 API 的 Deployment**——运行期 Pod 里既没有 helm 二进制，也不连 API Server。

---

## 场景回顾

| 项 | 事实 |
|---|---|
| 现有工作负载 | GKE 上的一个 Deployment（业务 API 服务） |
| 目标组件 | AGNTCY **SLIM**（Secure Low-latency Interactive Messaging，agent 间消息路由层） |
| 目标形态 | 希望把 SLIM 相关资源（Deployment / Service / ConfigMap）与 API 放在一起，"提供对应服务" |
| 原始设想 | 把 `helm` 或 `helm template` 做成 sidecar，注入到已有 Deployment 里 |

`helm/slim` 这个镜像/Chart 的真实身份（见 [05-slim-chart-anatomy.md](docs/05-slim-chart-anatomy.md)）：

- OCI Chart：`oci://ghcr.io/agntcy/slim/helm/slim`（chart 版本 `v2.9.2`，appVersion `3.4.6`）
- 运行镜像：`ghcr.io/agntcy/slim:3.4.6`，入口 `/slim --config /config.yaml`
- Chart 源码仓库：`agntcy/slim-staging`（`charts/slim`、`charts/slim-control-plane`、`charts/slim-channel-manager`、`charts/slim-spire`）

---

## 六条关键结论

1. **"渲染 Helm 资源" 和 "跑一个 sidecar" 是两件正交的事**，不要绑在一起。
   渲染是**构建期**的事（产出 YAML），sidecar 是**运行期**的事（多一个进程）。
2. **Sidecar 注入本身是成熟能力**，K8s 原生支持（native sidecar，1.29+ 默认开启，1.33 GA），
   再加上 Kyverno / Istio 这类注入器，可以做到"给某个 Deployment 批量注入"。
3. **`helm template` 渲染出来的是"完整工作负载"**（Deployment + Service + SA + Role + ConfigMap），
   它不能直接变成 sidecar——sidecar 只是一个 **container spec**，必须做"抽取 + 裁剪"。
4. **Chart 里的 Service 会选不中 sidecar**。SLIM Service 的 selector 是
   `app.kubernetes.io/name=slim` + `app.kubernetes.io/instance=<release>`；
   塞进 API Pod 后，API Pod 没有这两个标签，Service 就没有 endpoint。
5. **"sidecar 里跑 helm install" 是反模式**：需要给 Pod 授写权限（提权风险）、
   多副本会抢同一个 release、helm release 状态存在集群 Secret 里、失败后无人收敛。
   要做"集群内 Helm"，请用 Flux `helm-controller` / Argo CD，而不是把 helm 塞进业务 Pod。
6. **真正的收益点在"进程内/同 Pod 通信"**：SLIM 数据面作为 sidecar 时，API 通过 `localhost:46357`
   直连，省掉一次 Service 跳转到本机 Pod IP 的往返，也天然做到"一个 API 副本 = 一个 SLIM 节点"。

---

## 方案速览

| # | 方案 | 一句话 | 运行时跑 helm？ | 推荐度 |
|---|---|---|---|---|
| A | **CI 期渲染 + patch 注入**（推荐） | `helm template` 出 YAML → 抽 container → patch 进 Deployment | 否 | ⭐⭐⭐⭐⭐ |
| B | **SLIM 独立 Deployment + Service** | 不做 sidecar，标准 Helm 部署，API 走 ClusterIP | 否 | ⭐⭐⭐⭐⭐ |
| C | **Kyverno mutate 策略注入** | 集群准入时自动给匹配的 Deployment 注入 sidecar | 否 | ⭐⭐⭐⭐ |
| D | **运行时 sidecar 渲染 + HTTP 暴露** | sidecar 跑 `helm template` 并把结果当 API 暴露 | 是（只读渲染） | ⭐⭐ |
| E | **运行时 sidecar 跑 `helm install`** | 在 Pod 里把 chart 装进集群 | 是（写 API Server） | ⭐ |
| F | **渲染 API 服务** | 运行期按需渲染成 YAML，用 HTTP 提供给业务 | 是（只读渲染） | ⭐⭐⭐ |

> A 与 B 常常**组合使用**：SLIM Controller（控制面）独立部署（B），
> SLIM 数据面作为每个 API Pod 的 sidecar（A）。

---

## 目标架构（A + B 组合）

```
                    ┌──────────────────────── namespace: appteam ────────────────────────┐
                    │                                                                     │
  外部请求 ────────► │  Deployment/api-server (GKE)                                      │
                    │  ┌──────────────────────────────────────────────────────────┐      │
                    │  │ Pod                                                     │      │
                    │  │  ┌────────────┐        ┌────────────────────────────┐  │      │
                    │  │  │ api (main) │◄──────►│ slim (sidecar)             │  │      │
                    │  │  │  :8080     │ gRPC/WS│  ghcr.io/agntcy/slim:3.4.6 │  │      │
                    │  │  │            │ 127.0. │  localhost:46357          │  │      │
                    │  │  └────────────┘        └────────────────────────────┘  │      │
                    │  └──────────────────────────────────────────────────────────┘      │
                    │                                                                     │
                    │  Deployment/slim-control-plane  (chart: slim-control-plane)      │
                    │  Service/slim-control-plane      :46358  ◄──── 注册/路由下发       │
                    └─────────────────────────────────────────────────────────────────────┘
```

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [01-scenario-and-goals.md](docs/01-scenario-and-goals.md) | 需求拆解：把"渲染 helm 资源 + 提供服务 + 做 sidecar"拆成三个可独立回答的问题 | 先对齐需求 |
| [02-options-comparison.md](docs/02-options-comparison.md) | 5 个方案的完整对比矩阵、选型决策树、PoC 验证清单 | 做技术选型 |
| [03-sidecar-injection.md](docs/03-sidecar-injection.md) | 5 种把 sidecar 注入已有 Deployment 的方式（patch / Helm values / Kustomize / Kyverno / Istio 式注入器）+ 可复制 YAML | 要动手注入 |
| [04-helm-render-pipeline.md](docs/04-helm-render-pipeline.md) | `helm template` / `helm template --dry-run=server` / Kustomize `helmCharts` / Helm post-renderer / Flux postRenderers / Go SDK | 要做渲染管线 |
| [05-slim-chart-anatomy.md](docs/05-slim-chart-anatomy.md) | SLIM 四个 chart 的资源解剖、端口、配置项、Service selector 陷阱 | 要理解 slim 本身 |
| [06-blueprint.md](docs/06-blueprint.md) | **推荐实现**：完整 YAML + CI 脚本 + 校验命令 + 备选落地路径 | 要照着做 |
| [07-gke-security-ops.md](docs/07-gke-security-ops.md) | GKE 专项：Workload Identity、Autopilot 限制、NetworkPolicy、PSS、探针与启动顺序、优雅退出 | 上生产前过一遍 |
| [08-pitfalls.md](docs/08-pitfalls.md) | 反模式与踩坑清单（每条都带"你会看到什么现象"） | 排障 |
| [09-references.md](docs/09-references.md) | 官方文档与源码链接 | 查原文 |
| [10-render-as-api-service.md](docs/10-render-as-api-service.md) | **进阶**：把 Helm 渲染做成 HTTP API（sidecar / 独立服务 / +GitOps），含 API 设计、安全模型、镜像构建 | 想做`渲染即服务` |

---

## 30 秒速查卡

| 维度 | 事实 |
|---|---|
| 渲染命令 | `helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 -n appteam` |
| 想看"真实集群状态"参与渲染 | `helm template ... --dry-run=server`（否则 `lookup` 返回空） |
| SLIM 数据面端口 | `46357`（data plane）、`46358`（controller southbound，chart 默认） |
| SLIM 节点身份 | `SLIM_NODE_ID` 取 `metadata.name`（每 Pod 唯一） |
| Sidecar 定义放哪 | `/etc/slim/config.yaml`（ConfigMap → `subPath` 只读挂载） |
| Native sidecar 最低版本 | K8s 1.29+ 默认开启（1.28 alpha / 1.33 GA），GKE 建议 1.29+ |
| 注入策略 | 业务 chart 加 `sidecars:` values 最省事；批量注入用 Kyverno |
| 不要做 | 给 sidecar 授 `create/deploy` 权限；多副本 Pod 里各自 `helm install` |
| 渲染 API 实现 | Go SDK：`action.Install{DryRun, ClientOnly, DryRunOption}`（Helm v3）/ `DryRunStrategy`（Helm v4） |
| 渲染服务安全底线 | chart 白名单 + 绝不暴露 post-renderer + 只读 SA + 超时/并发/体积上限 |

---

## 关联笔记

- [devops/kubeops](../kubeops/README.md) —— Operator 驱动 vs GitOps 驱动的交付范式对比（本方案的"运行期 helm"一节引它）
- [gcp/compute/gke/docs](../../gcp/compute/gke/docs/) —— GKE 侧的具体操作（Workload Identity、蓝绿、命名空间排查）
- [OPA-Gatekeeper](../../OPA-Gatekeeper/README.md) —— 准入控制：Gatekeeper 只做校验（validate），**做不了注入（mutate）**

