# 01 · 场景与需求拆解

> 原始描述（口语化）：
> "GKE 的 deployment 上有一个服务就是一个 API，现在的需求是想要渲染 helm 对应的资源，比如提供对应的服务，
> 所以想搞把 helm 或者对应的命令做成一个 sidecar 来注入到这个 deployment。"

这段话里其实塞了 **4 个诉求**，它们可以（也应该）被拆开单独决策。

---

## 1.1 拆解表

| # | 诉求 | 本质问题 | 答案在哪 |
|---|---|---|---|
| R1 | "渲染 helm 对应的资源" | 想把 Helm Chart 变成集群里的对象，用什么方式渲染？ | [04-helm-render-pipeline.md](04-helm-render-pipeline.md) |
| R2 | "比如提供对应的服务" | 想让 API 能通过 Service 访问 SLIM（还是想直接 localhost 访问？） | [02-options-comparison.md](02-options-comparison.md) |
| R3 | "做成一个 sidecar 注入到这个 deployment" | 怎么给一个**已经存在**的 Deployment 加容器？ | [03-sidecar-injection.md](03-sidecar-injection.md) |
| R4 | "我们使用 helm/slim 这个镜像" | `helm/slim` 到底是什么、它渲染出什么？ | [05-slim-chart-anatomy.md](05-slim-chart-anatomy.md) |

**为什么必须拆开**：把 R1 和 R3 绑在一起（"渲染"必须发生在"sidecar 里"）是最大的认知偏差，
它直接导致方案 E（运行期 `helm install`）这种反模式。渲染是**构建期**动作，注入是**运行期**结构，
两者中间只需要一份 YAML。

---

## 1.2 三个必须先回答的问题

在动手之前，先把这三个问题问清楚（或者自己拍板）：

### Q1：SLIM 是要"每个 API 副本一个"，还是"全局共享一个"？

| 模式 | 形态 | 适合 |
|---|---|---|
| **每 Pod 一份（sidecar）** | API 副本 N 个 → SLIM 节点 N 个，共享一个 Controller | 强隔离、低延迟、Pod 级身份；Controller 仍需独立部署 |
| **全局一份（独立 Deployment）** | SLIM Deployment 1 个（多副本）→ 所有 API 通过 ClusterIP 访问 | 运维简单、连接复用、扩缩容独立 |

> SLIM 官方推荐的部署形态本身就是 **控制面（Controller）+ 数据面（Data Plane）分离**：
> 数据面节点向 Controller 注册（southbound gRPC），Controller 下发路由。
> **sidecar 化的是"数据面"，Controller 无论如何都要单独部署。**

### Q2：API 侧用什么 SDK 连 SLIM？

| SDK | 仓库 | 备注 |
|---|---|---|
| Go | `agntcy/slim-bindings-go` / `agntcy/slim-a2a-go` | 本仓库主力语言 |
| Python | `agntcy/slim-bindings`(py) / `agntcy/slim-a2a-python` | |
| Java / Kotlin / .NET / Node / React-Native | `agntcy/slim-a2a-*` | |
| Rust 原生绑定 | `agntcy/slim-bindings` | 可**进程内嵌入**，连 sidecar 都不需要 |

> **进程内嵌入（in-process）是第三种形态**：如果 API 是 Rust/Go 且愿意加依赖，
> 直接链接 SLIM bindings，**Pod 里连 sidecar 进程都不需要**。这条路的延迟最低，但要评估 ABI/依赖耦合。

### Q3：为什么必须是 sidecar？换成独立 Deployment 的代价是什么？

sidecar 的真实收益：

1. **网络路径短**：API → `localhost:46357`，不经过 Service / kube-proxy / CNI。
2. **生命周期绑定**：API Pod 重启，SLIM 节点一起重启，路由状态由 Controller 收敛（节点掉线 → Controller 感知 → 路由清理）。
3. **Pod 级身份**：`SLIM_NODE_ID=metadata.name`，天然唯一，便于审计与策略。
4. **零额外 Service 成本**（但要付出：见下方代价）

sidecar 的代价：

1. **每个 API 副本都多一个 SLIM 进程**（内存/CPU 翻倍，SLIM 是 Rust 写的，还算轻）。
2. **配置分发**：SLIM 的 `config.yaml` 要跟着每个业务 chart 走（ConfigMap 模板化）。
3. **升级耦合**：SLIM 版本升级 = 业务 chart 升级 = 业务发版。
4. **Service 失效**：Chart 自带的 Service 选不中 sidecar Pod（见 [05](05-slim-chart-anatomy.md) 的 selector 陷阱）。

> **结论**：如果只是"API 要能用 SLIM 发消息"，独立 Deployment（方案 B）就够了，运维成本最低。
> 只有当"每个 API 副本需要独立身份 / 需要低延迟本地连接 / 不能接受跨 Pod 流量"时，sidecar 才值。

---

## 1.3 目标形态（本文采用的基线）

```
namespace: appteam
├── Deployment/api-server          ← 业务 API
│   └── Pod
│       ├── container: api         (main)
│       └── container: slim        (sidecar, ghcr.io/agntcy/slim:3.4.6)
│            └── 连 localhost:46357
├── Deployment/slim-control-plane  ← 独立部署（chart: slim-control-plane）
└── Service/slim-control-plane     ← :46358（Controller southbound API）
```

渲染产物的来源：

| 对象 | 来源 |
|---|---|
| `slim` sidecar container spec | `helm template oci://ghcr.io/agntcy/slim/helm/slim` 渲染结果的 `Deployment.spec.template.spec.containers[0]` |
| `slim-config` ConfigMap | 同一次渲染的 `ConfigMap` 模板（去掉 Helm release 命名后处理） |
| `slim-control-plane` Deployment/Service | `helm template oci://ghcr.io/agntcy/slim/helm/slim-control-plane`（或独立 release） |

---

## 1.4 非目标（本方案不做）

- 不在业务 Pod 里维护 Kubernetes 资源（不做 in-cluster operator）。
- 不让业务 Pod 拥有写 API Server 的权限。
- 不在运行期从公网拉 Chart / 拉镜像（构建期全部固化）。
- 不替换 Argo CD / Flux 等既有交付链路（只用它们的 `postRenderer` 钩子）。

