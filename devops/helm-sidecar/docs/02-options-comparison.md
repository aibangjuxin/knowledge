# 02 · 方案对比与选型

## 2.1 五个方案的完整描述

### 方案 A —— CI 期渲染 + patch 注入（推荐）

```
git push
  │
  ├─ CI: helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2
  │        └─> slim-rendered.yaml
  │        └─> yq 抽取 container spec + configmap
  │        └─> helm template <api-chart> --post-renderer ./inject-sidecar.sh
  │             └─> final-manifests.yaml (Deployment 已含 slim sidecar)
  │
  └─> kubectl apply / Argo CD sync / Flux apply   ← 集群里没有 helm，只有 YAML
```

**要点**：渲染结果进入版本库（或进入 Argo CD/Flux 的期望状态），集群只负责 apply。
"helm 是渲染器，不是运行时组件"。

### 方案 B —— SLIM 独立 Deployment + Service

```bash
helm upgrade --install slim-control-plane \
  oci://ghcr.io/agntcy/slim/helm/slim-control-plane --version v2.9.2 -n appteam
```

API 通过 `slim-control-plane.appteam.svc.cluster.local:46358` 或数据面 Service 访问。
**这是 SLIM 官方文档的默认路径**，也是运维成本最低的路径。

### 方案 C —— Kyverno mutate 策略注入

准入时给匹配的 Deployment 注入 sidecar：

- 策略内容是**静态 YAML**（Kyverno 不会在准入时执行 helm）。
- 可以匹配 `namespace + label`。
- Kyverno 还支持 `mutate existing resources`，能给**已经存在的** Deployment 补注入。
- 好处：业务 chart 一行不用改，所有带标签的 Deployment 自动带上 sidecar。

### 方案 D —— 运行时 sidecar 渲染 + HTTP 暴露

sidecar 里跑 `helm template`，把渲染结果通过 HTTP（如 `GET /manifests`）暴露给 API 消费。

- 优点：chart 变更无需重新发版业务镜像（chart 打进 sidecar 镜像或挂 ConfigMap）。
- 缺点：引入"渲染失败"这个新的运行时故障点；每次启动都要拉/解 chart；安全上还要防 SSRF/路径穿越。
- 适用：确实需要"运行期动态渲染"的场景（例如按租户渲染不同 chart），否则杀鸡用牛刀。

### 方案 E —— 运行时 sidecar 执行 `helm install`（反模式）

在 Pod 里把 chart 装进集群。**问题清单见 [08-pitfalls.md](08-pitfalls.md)**，核心是：

1. 提权：Pod 要有创建 Deployment/Service/Secret 的权限。
2. 冲突：N 个副本同时 `helm install` 同一个 release 名 → `another operation` / `already exists`。
3. 状态漂移：helm release 状态存在集群 Secret（`sh.helm.release.v1.*`），Pod 重启后状态与实际可能不一致。
4. 无收敛：没有任何控制器保证"期望状态 → 实际状态"。
5. 失败即孤儿：Pod 被驱逐后，它创建的集群资源不会自动清理。

> 要做"集群内 Helm"，用 **Flux `helm-controller`** 或 **Argo CD**，而不是业务 Pod。
> 范式对比见 [../../kubeops/docs/04-delivery-paradigms.md](../../kubeops/docs/04-delivery-paradigms.md)。

---

## 2.2 对比矩阵

| 维度 | A：CI 渲染+patch | B：独立 Deployment | C：Kyverno 注入 | D：运行时渲染 | E：运行时 install |
|---|---|---|---|---|---|
| 运行时 Pod 内有 helm | 否 | 否 | 否 | 是 | 是 |
| 需要 API Server 写权限 | 否 | 否（由 CI/Flux 写） | 否 | 否 | **是（高危）** |
| 业务 chart 需要改 | 需要（加 sidecar 字段/patch） | 不需要 | 不需要 | 需要 | 需要 |
| chart 升级触发业务发版 | 是（除非用 C/D 解耦） | 否 | 否 | 否 | 否 |
| 状态收敛能力 | GitOps/Argo CD 负责 | 同左 | 同左 | 无 | 无 |
| 排障难度 | 低（YAML 可 diff） | 低 | 中（admission 日志） | 中高 | 高 |
| 多副本安全 | 天然安全 | 天然安全 | 天然安全 | 天然安全 | **不安全** |
| 可回滚 | Git revert / helm rollback | helm rollback | 删策略 | 删 sidecar | **难（孤儿资源）** |
| 满足"提供对应 Service" | 需手工处理 selector | **原生满足** | 同 B | 否 | 是但脏 |

---

## 2.3 选型决策树

```
Q1. 真的需要每副本独立的 SLIM 节点（独立身份/本地低延迟）吗？
 ├─ 否 ──► 方案 B（独立 Deployment + Service）。完事。
 └─ 是
     │
     Q2. 能接受改业务 chart / 加 CI 渲染步骤吗？
      ├─ 能 ──► 方案 A（CI 期渲染 + patch 注入）    ← 推荐
      └─ 不能（业务 chart 不归你管 / 很多个 Deployment 都要注入）
           │
           Q3. 集群里有 Kyverno（或愿意装）吗？
            ├─ 有 ──► 方案 C（Kyverno mutate）
            └─ 没有 ──► 方案 A（用 Kustomize patch 在部署链路上统一注入）
```

---

## 2.4 推荐组合

**A + B 组合**：

| 组件 | 部署方式 | 理由 |
|---|---|---|
| SLIM Controller（控制面） | 独立 Deployment（方案 B） | 全局单例，多个 API 共享；升级/扩缩容独立 |
| SLIM Data Plane（数据面） | 每个 API Pod 的 sidecar（方案 A） | Pod 级身份 + 本地低延迟 |

---

## 2.5 PoC 验证清单（先验证这些，再决定投入）

| # | 验证项 | 命令 / 方法 | 通过标准 |
|---|---|---|---|
| 1 | chart 能正常渲染 | `helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 -n appteam` | 输出 Deployment/Service/ConfigMap/SA/Role，无报错 |
| 2 | 渲染结果能在真集群 apply | `helm template ... | kubectl apply --dry-run=server -` | 无 schema / RBAC / admission 报错 |
| 3 | SLIM 数据面能单独跑起来 | 独立 Deployment 起 `ghcr.io/agntcy/slim:3.4.6` | 日志出现 data plane listening 46357 |
| 4 | API 能用 SDK 连上 | SDK 先连独立 Deployment 的 ClusterIP | publish/subscribe 成功 |
| 5 | Controller 能下发路由 | `slimctl controller node list` | 能看到注册的节点 |
| 6 | sidecar 形态下能跑 | 把容器塞进 API Pod | API 仍能收发消息，Pod 滚动更新不丢配置 |
| 7 | 优雅退出 | `kubectl delete pod` | SLIM 先于 API 退出（native sidecar 顺序） |
| 8 | 权限最小化 | `kubectl auth can-i --list` | sidecar 容器不需要任何 API 权限 |

