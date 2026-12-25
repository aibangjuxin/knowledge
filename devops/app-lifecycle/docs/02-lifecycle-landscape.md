# 02 — 全景地图:期望状态 × 执行者 × 放量策略

> **一句话结论**:所有交付工具都能被塞进 **三个轴**里。
> 分清轴,就不会再把 OLM 当成滚动发布工具、把 Argo CD 当成 CI。

---

## 1. 三轴模型

| 轴 | 提问 | 取值示例 |
|---|---|---|
| **A. 期望状态载体**(Desired State) | "想要的样子"存在哪里? | Git 仓库(YAML/Helm/Kustomize)、CRD 实例、OLM 的 ClusterExtension、CI 里的变量 |
| **B. 执行者**(Reconciler) | 谁 watch 谁,把实际状态推向期望? | Argo CD、Flux、Config Sync、Operator、Cloud Deploy 的 deployer、kubectl |
| **C. 放量策略**(Rollout Policy) | 一次变更如何灰度、如何回滚? | Deployment.rollingUpdate、Argo Rollouts canary/blue-green、Flagger、Cloud Deploy promotion + approval |

**关键认知**:一个工具通常**只占一到两轴**。
OLM = A(部分)+ B(装 operator 的控制循环);Argo CD = A+B;Argo Rollouts = C(它自己不 sync,它只改 Deployment/Service)。

---

## 2. 工具横评

| 工具 | A 期望状态 | B 执行者 | C 放量 | 一句话定位 |
|---|---|---|---|---|
| **kubectl apply** | YAML(本地) | 人 / CI | ❌ | 最朴素的"推" |
| **Helm** | values + chart | 渲染器(CI 或集群内) | ❌ | 模板层,不负责收敛 |
| **Kustomize** | overlay 目录 | 渲染器 | ❌ | 无模板的 patch 层 |
| **Argo CD** | ✅ Git 仓库 | ✅ | ❌(可交给 Rollouts) | GitOps 的事实标准 |
| **Flux** | ✅ Git 仓库 | ✅ | ❌ | Argo CD 的另一派,CD 工具链更全 |
| **GKE Config Sync** | ✅ Git/OCI/Helm chart | ✅ | ❌ | Google 自带的 GitOps 服务,深度集成 GKE |
| **Argo Rollouts** | ❌ | ✅(改 Deployment/Service) | ✅ | 渐进交付控制器(canary/blue-green/analysis) |
| **Flagger** | ❌ | ✅(监听 Deployment) | ✅ | 更自动的金丝雀:分析 + 自动 promote/rollback |
| **Operator** | ✅(自己的 CRD) | ✅ | 部分(可自己实现) | 用 API 抽象管理某类资源的长期控制器 |
| **OLM** | ✅(CSV/Bundle/catalog) | ✅(装/升级 operator) | ❌ | **集群里的包管理器**,管 operator 不管应用 |
| **Crossplane** | ✅(自己 XRD) | ✅ | ❌ | 跨集群管理"云资源 + 平台能力" |
| **Tekton / Argo Workflows** | ❌ | CI 层 | ❌ | 流水线编排(不是收敛器) |
| **Cloud Deploy** | ✅(Skaffold + pipeline YAML) | ✅ | ✅(promotion/approval/canary) | **GCP 托管的多集群交付服务** |
| **Argo Events / Pub/Sub** | ❌ | 触发器 | ❌ | 事件驱动触发流水线 |

---

## 3. 几个工具的关键取舍

### Argo Rollouts(README 要点)

提供 blue-green、canary、canary analysis、experimentation 与 progressive delivery;
通过 ingress / service mesh 切分流量;查指标后自动 promote 或 rollback。

它同时点明了 **原生 Deployment RollingUpdate 的局限**(这解释了为什么需要 C 轴):

- 速度控制少;
- **无法控制流量**到新版本(滚动期间新旧并存,用户随机命中);
- readiness probe 不适合做深层或一次性检查;
- 无法基于外部指标判断;
- 只能**暂停**,不能**自动中止并回滚**。

### Flagger(README 要点)

实现 canary release / A-B testing / blue-green mirroring;
由 **Canary CRD** 驱动 canary analysis 与 promotion;
监听 Deployment 引用的 **ConfigMap / Secret 变化**触发分析;
支持 `provider: istio` 等 service mesh provider,并有 Gateway API 兼容矩阵。

**Rollouts vs Flagger**:Rollouts 偏"我自己在 Rollout CR 里写清步骤";Flagger 偏"你继续用普通 Deployment,我来帮你灰度"。

### Operator vs GitOps

- **Operator**:适合 **"资源本身有生命周期和状态机"**(创建实例、扩缩容、备份、轮转、证书签发)。
  判据是:**你需要一个新的 API 抽象**,而不只是"多几个 YAML"。
- **GitOps**:适合 **"工作负载是静态拓扑"**(Deployment + Service + ConfigMap + Ingress)。
  判据是:**期望状态能被穷举成 YAML**。

### Crossplane

当你要管理的是 **"集群外的资源 + 集群内的平台能力"**(数据库实例、桶、K8s 集群本身),
Crossplane 提供自己的 XRD 并把 provider 当成可组合的依赖图——
它与 OLM 的区别:**OLM 管"扩展包",Crossplane 管"被管理的云资源"**。

---

## 4. 三种最常见的组合

### 组合 A:GCP 原生(推荐给 GCP project 的 GKE 交付)

```
Cloud Build(构建制品) → Cloud Deploy(Release/Promotion/Approval)
   → GKE 集群(target) → 集群内 Deployment 自己滚动
```

- 优点:**审批、审计、多集群晋级、canary target 全托管**,权限走 GCP IAM。
- 缺点:能力被 Cloud Deploy 的抽象限制(自定义逻辑要走它支持的 hook/analysis)。

### 组合 B:开源全栈(推荐给自研服务 + 复杂灰度)

```
Git → CI 构建镜像 → 更新 Git(values 写 digest)
   → Argo CD sync(期望状态层)
   → Argo Rollouts / Flagger(放量层)
```

- 优点:灰度策略表达力最强(任意 step、任意指标分析、自动回滚)。
- 缺点:自己运维两个控制器;流量切分依赖 ingress / mesh。

### 组合 C:GCP 托管 GitOps + 开源灰度

```
Git → Cloud Build → Config Sync(期望状态层)
   → Argo Rollouts(放量层)
```

- 优点:GitOps 部分不用自己运维控制器,灰度部分保留表达力。
- 缺点:两套体系的心智模型要对齐(Config Sync 的 RootSync/RepoSync + Rollout CR)。

---

## 5. 选型决策树

```
Q1 你的"想要的样子"能穷举成 YAML 吗?
├─ 能 ──► 期望状态层:Helm/Kustomize + (Argo CD | Flux | Config Sync | Cloud Deploy)
│          Q2 需要金丝雀/自动回滚吗?
│          ├─ 需要 ──► C 轴:Argo Rollouts | Flagger | Cloud Deploy canary target
│          └─ 不需要 ► Deployment.rollingUpdate 就够
└─ 不能(资源有状态机、需要新 API)
   └─► 写 Operator(kubebuilder / Operator SDK / KubeOps)
        Q3 要把这套能力装到很多集群 / 分发给外部吗?
        ├─ 是 ──► 打包成 CSV/Bundle + catalog,用 OLM 分发(OLM v1: ClusterExtension)
        └─ 否 ──► 直接 Helm 装 operator,Argo CD 管版本即可
```

补充判断:

| 症状 | 正确动作 |
|---|---|
| "不知道装哪些 operator / 版本太乱" | 上 **OLM**(catalog + channel + 依赖解析) |
| "同一个服务在 10 个集群版本不一致" | 上 **Argo CD / Config Sync**(收敛) 或 **Cloud Deploy**(晋级) |
| "发布后要手动盯着,炸了还得手动回滚" | 上 **Argo Rollouts / Flagger**(自动分析 + 回滚) |
| "每次发布都要领导点确认" | **Cloud Deploy approval** 或 GitOps 的 sync window + PR 审批 |
| "资源有生命周期(数据库、证书、主题、备份)" | 写 **Operator** |
| "只是想给 Helm 加个 hook" | 别上 Operator,用 Helm hook / Argo CD hook |

---

## 6. 术语速查

| 术语 | 含义 |
|---|---|
| **Reconcile** | 读实际状态 → 与期望比对 → 执行修正,循环往复 |
| **Promotion** | 把一个 release 从一个环境晋级到下一个(Cloud Deploy 术语) |
| **Golden signals** | 延迟 / 流量 / 错误 / 饱和度,渐进交付的指标来源 |
| **Analysis** | 对比 canary 与 baseline 指标并给出 pass/fail(Rollouts/Flagger 术语) |
| **Bundle** | 打包好的 operator 制品目录(manifests + metadata + CRDs) |
| **FBC** | File-Based Catalog,OLM v1 用的声明式 catalog 格式 |

---

## 参考

- Argo Rollouts:<https://argo-rollouts.readthedocs.io/>
- Flagger:<https://github.com/fluxcd/flagger>
- Cloud Deploy:<https://cloud.google.com/deploy/docs/overview>
- Config Sync:<https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/overview>
- Crossplane:<https://crossplane.io/>
