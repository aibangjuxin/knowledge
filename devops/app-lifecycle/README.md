# App Lifecycle — 应用的交付、发布与生命周期管理

> **一句话结论**:你缺的这层**不是 OLM 本身**,而是把交付链拆成三段的能力:
> **① 期望状态放在哪(Git / CR) → ② 谁把它落到集群(GitOps 控制器 / Operator) → ③ 怎么放量(渐进交付 / 多集群晋级)**。
> OLM 只解决其中一小段:**"集群里的 Operator / 扩展本身怎么被安装、升级、管依赖"**。
> 你的应用自己的 rolling,要么交给 **Cloud Deploy**(GKE、多集群、带审批与金丝雀),
> 要么交给 **Argo Rollouts / Flagger**(单集群渐进放量 + 自动回滚),
> 要么老实写 `Deployment.strategy.rollingUpdate`。

> ⚠️ **消歧必读**:三个常被混为一谈的东西——
> **OLM**(Operator Lifecycle Manager)= 装 operator 的包管理器;
> **Operator**= 用 CRD + reconcile loop 管某类资源的长驻控制器;
> **Argo Rollouts / Flagger**= 把"滚动发布"升级成"金丝雀 + 指标分析 + 自动回滚"的控制器。
> 它们可以叠加,但**各管一段,不能互相替代**。详见 [docs/01-what-is-olm.md](docs/01-what-is-olm.md)。

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [01-what-is-olm.md](docs/01-what-is-olm.md) | OLM 是什么:v0 架构与 5 个 CRD、CSV/Subscription/InstallPlan、依赖解析、v1 的 operator-controller + catalogd、8 条常见误解 | 想搞清"OLM 到底管什么" |
| [02-lifecycle-landscape.md](docs/02-lifecycle-landscape.md) | 全景地图:**期望状态载体 × 执行者 × 放量策略** 三轴模型 + 工具横评 + 选型决策树 | 做选型、要写 ADR |
| [03-gke-cloud-deploy.md](docs/03-gke-cloud-deploy.md) | **GCP 场景**:Cloud Deploy 的 DeliveryPipeline/Target/Approval/Job/DeployPolicy 全套 + GKE 集群型 target + 与 Config Sync / OLM 的分工 | 在 GCP project 里做 GKE 交付 |
| [04-own-services.md](docs/04-own-services.md) | **自研服务场景**:Argo CD + Argo Rollouts / Flagger 落地步骤 + 什么时候该写 Operator | 交付自己的服务 |
| [05-operator-packaging.md](docs/05-operator-packaging.md) | 把自研服务包成 Operator 并用 OLM 分发:CSV/Bundle/FBC catalog/OLM v1 ClusterExtension | 要把能力"装进别人的集群" |
| [06-decision-playbook.md](docs/06-decision-playbook.md) | 一页决策树 + 反模式清单 + 常见坑 + 落地检查清单 | 落地前最后过一遍 |
| [07-business-rollout-and-api-migration.md](docs/07-business-rollout-and-api-migration.md) | **业务层灰度**:k8s 原生滚动 ≠ 业务灰度、三种"晋级"的分工(Cloud Deploy / Rollouts / Argo CD)、流量切流与指标分析、多版本共存的兼容要求;以及 **infra 侧**:CRD 的 served/storage/storedVersions、conversion webhook 与 API 迁移的七步流程 | 要给服务做金丝雀、或要给 CRD 升版本 |

---

## 速查卡:三轴模型

| 轴 | 问题 | 典型取值 |
|---|---|---|
| **期望状态载体** | "想要的样子"存在哪儿 | Git 仓库 / Helm values / CRD 实例 / OLM ClusterExtension |
| **执行者** | 谁 watch 谁并把状态推到实际 | Argo CD / Flux / Config Sync / 自己的 Operator / CI 直推 |
| **放量策略** | 一次变更怎么灰度 | Deployment rollingUpdate / Argo Rollouts canary / Flagger / Cloud Deploy promotion |

选型 = 先定这三轴,再选工具。**同一条链上通常只有一层需要 OLM**,而且往往不是应用本身。

---

## 我们的两个场景,一句话路线

### 场景 A:GCP project 里的 GKE 交付

```
git push → Cloud Build(构建 + 推送 Artifact Registry)
        → Cloud Deploy:Release → Target:dev → 审批 → Target:staging → Target:prod
        → 每个 target 是 GKE 集群 / GKE 集群组
        → 应用内滚动由 K8s Deployment 负责;金丝雀由 Cloud Deploy canary target 负责
```

- 集群里的 **operator / 扩展**(如 Argo CD、Cert Manager、数据库 operator)→ **OLM**(或 Config Sync 铺 YAML)。
- 详见 [03-gke-cloud-deploy.md](docs/03-gke-cloud-deploy.md)。

### 场景 B:我们自己的服务

```
git push → CI 构建镜像 → 更新 Git 里的 values(image digest)
        → Argo CD 拉取并 apply(期望状态层)
        → Argo Rollouts / Flagger 做金丝雀 + 指标分析 + 自动回滚(放量层)
        → 只有当服务需要"自己的 API 抽象 + 长驻控制器"时才写成 Operator
```

- 详见 [04-own-services.md](docs/04-own-services.md) 与 [05-operator-packaging.md](docs/05-operator-packaging.md)。

---

## 与仓库其他目录的关系

| 相关目录 | 关系 |
|---|---|
| [../kubeops/](../kubeops/) | Operator SDK(KubeOps = .NET 版);本目录讲的是**用什么把 Operator 装起来** |
| [../helm-render-options/](../helm-render-options/) | Helm 渲染放在哪一层——本目录"期望状态载体"轴上的一节 |
| [../distroless/](../distroless/) | 镜像底座与生命周期标记;本目录"制品"上游 |
| [../github-issue/](../github-issue/) | 发布记录与 CVE 回溯;本目录"审计"下游 |

---

## 参考

- OLM v0 文档:<https://olm.operatorframework.io/docs/concepts/olm-architecture/>
- OLM v1 / operator-controller:<https://github.com/operator-framework/operator-controller>
- Argo Rollouts:<https://argo-rollouts.readthedocs.io/>
- Flagger:<https://github.com/flaggerapp/flagger>
- Cloud Deploy:<https://cloud.google.com/deploy/docs/overview>
- GKE Config Sync:<https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/overview>
