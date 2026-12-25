# 04 — 场景 B:我们自己写的服务怎么管 rolling / lifecycle

> 上一篇 [03](03-gke-cloud-deploy.md) 讲的是 **GCP 原生托管**的路子。
> 这一篇讲**自研服务**:我们自己写的普通微服务(不是 operator),
> 部署在 GKE 上,怎么做到"可持续发布 + 可灰度 + 可回滚"。

---

## 1. 先做三个判断,再选工具

| 问题 | 答案决定 |
|---|---|
| **Q1:有几个环境?** 只有 1 个(就 prod) | 不需要流水线,CI 直接 apply 就够 |
| | ≥ 2 个(dev/staging/prod) | 需要"晋级"机制 → Cloud Deploy 或 Argo CD |
| **Q2:需要灰度吗?** 不需要,直接滚动更新即可 | 用原生 Deployment 的 RollingUpdate |
| | 需要按比例切流 | 需要 **Argo Rollouts**(或 Flagger) |
| **Q3:需要自动回滚吗?** 靠人盯着 | CI/CD 即可 |
| | 指标不达标自动回滚 | 需要 **Flagger**(或 Rollouts + 手动策略) |

> **核心结论**:**自研服务的绝大多数场景不需要写 Operator。**
> 只有当你需要"**定义新的 API + 自己实现状态机**"时,Operator 才是对的抽象(见第 7 节)。

---

## 2. 四个可选方案(按投入递增)

```
方案 A  CI + kubectl apply            投入 ★       能力:发布 + 回滚(手动)
方案 B  Argo CD(GitOps)              投入 ★★      能力:期望状态收敛 + 多集群 + 审计
方案 C  Argo CD + Argo Rollouts      投入 ★★★     能力:B + 渐进式灰度 + 分析 + 自动中止
方案 D  Argo CD + Flagger            投入 ★★★★    能力:C + 基于指标的自动回滚 + 一键回退
```

### 2.1 方案 A:CI 直推(小团队的合理起点)

```
# CI 里
kubectl -n example-apiname1 set image deploy/example-apiname1=registry.example.com/example-apiname1:v1.2.3
kubectl -n example-apiname1 rollout status deploy/example-apiname1 --timeout=5m
```

**优点**:零学习成本,和现在一样。
**缺点**:集群状态与 Git 漂移没人管;回滚要靠"再部署旧版本";多集群要写脚本。
**适用**:环境少、团队小、能接受手动。

### 2.2 方案 B:Argo CD(GitOps 收敛)

**核心思想**:Git 仓库是唯一真相源,Argo CD 持续把**集群实际状态**拉回 **Git 声明的状态**。

Argo CD 内置的关键概念:

| 概念 | 说明 |
|---|---|
| **Application** | 一个"应用"= 一组 K8s 资源 + 目标集群/namespace + 源 |
| **ApplicationSet** | 按模板批量生成 Application(多集群、多环境) |
| **sync policy** | 自动 / 手动;是否 prune、是否 self-heal |
| **health** | 应用健康状态 |
| **Project** | 权限边界:谁能改哪些资源 |
| **RBAC** | Argo CD 自己的权限模型 |
| **Notifications** | 变更通知(可选接 Slack/邮件) |
| **sync wave** | 多资源按 wave 顺序应用 |

一个最小的 Application:

```
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: example-apiname1-prod
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://git.example.com/platform/example-apiname1
    targetRevision: main
    path: envs/prod
    helm:
      valueFiles:
      - values-prod.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: example-apiname1
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
    - CreateNamespace=true
```

要点:

- `selfHeal: true` = 有人在集群里手改了,Argo CD 会**改回去**(这是 GitOps 的关键闭环);
- `prune: true` = Git 里删掉的文件,集群里也删掉;
- **不要**把密码写在仓库里:用 `argocd.argoproj.io/secret-type: repository` 或 SOPS/Sealed Secrets 管理。

> Argo CD 自带 UI(可视化 diff、健康状态、同步历史)、CLI(`argocd app list / diff / sync`)、API server,
> 以及 RBAC(Project + 命名空间级限制)。细节见 Argo CD 官方文档。

### 2.3 方案 C:Argo Rollouts(渐进式交付)

**它解决原生 Deployment RollingUpdate 的 5 个硬伤**:

1. **慢**:原生滚动更新是串行、等每个 pod ready 再下一个,10 个副本就是 10 倍启动时间;
2. **不能按比例切流量**:只能按 pod 数量,没法做 5% → 20% → 50%;
3. **readinessProbe 太浅**:只能问"进程活着吗",没法问"业务对不对";
4. **不能看外部指标**:没有内置的 Prometheus/SLO 判断;
5. **只能暂停,不能自动回滚**:`maxSurge/maxUnavailable` 调参仍是猜测。

**Argo Rollouts 的能力**:

| 策略 | 说明 |
|---|---|
| **canary** | 分批替换 + 按 **traffic routing** 切真实流量比例 |
| **blueGreen** | 蓝绿双套,流量整体切过去 |
| **traffic routing** | 借助 Istio / NGINX / Gateway API / Traefik 等切流量 |
| **Experiment** | 蓝绿 A/B 测试(按 header/cookie 分流) |
| **AnalysisTemplate** | 声明式分析:金丝雀期间跑 Prometheus 查询判断健康 |
| **自动中止** | 分析失败 → 自动把金丝雀缩回 0%(≈自动回滚) |
| **WorkloadRef** | 复用已有 Deployment |

> Argo Rollouts 会**自动创建并管理**一个同名的 ReplicaSet(名为 `<rollout>-<hash>`),
> 所以它接管 Deployment 的角色;Git 里应当放 Rollout 对象,**不要**再放一个同名 Deployment。

一个完整示例(canary + 分析):

```
apiVersion: argoproj.io/v1alpha1
kind: Rollout
metadata:
  name: example-apiname1
spec:
  replicas: 5
  revisionHistoryLimit: 3
  strategy:
    canary:
      canaryService: example-apiname1-canary
      stableService: example-apiname1-stable
      maxSurge: 1
      maxUnavailable: 0
      steps:
      - setWeight: 5
      - pause: {duration: 2m}
      - setWeight: 20
      - pause: {duration: 5m}
      - setWeight: 50
      - pause: {duration: 5m}
      - setWeight: 80
      - pause: {}
      analysis:
        templates:
        - templateName: example-apiname1-health
        args:
        - name: service-name
          value: example-apiname1-canary
      - setWeight: 100
---
apiVersion: argoproj.io/v1alpha1
kind: AnalysisTemplate
metadata:
  name: example-apiname1-health
spec:
  metrics:
  - name: error-rate
    interval: 1m
    count: 5
    successCondition: result[0] < 0.01
    failureLimit: 2
    provider:
      prometheus:
        address: http://prometheus.monitoring.svc:9090
        query: |
          sum(rate(http_requests_total{job="{{args.service-name}}",code=~"5.."}[5m]))
          /
          sum(rate(http_requests_total{job="{{args.service-name}}"}[5m]))
  - name: latency-p99
    interval: 1m
    count: 5
    successCondition: result[0] < 0.5
    failureLimit: 2
    provider:
      prometheus:
        address: http://prometheus.monitoring.svc:9090
        query: |
          histogram_quantile(0.99, sum(rate(http_request_duration_seconds_bucket[5m])) by (le))
```

关键点:

- `setWeight` 是**真实流量比例**(需要 traffic router,否则退化为按副本数比例);
- `pause: {}`(不带 duration)= **等分析结果**(人工点继续也行);
- AnalysisTemplate 的 `successCondition` 拿 Prometheus 返回的 `result` 数组判断;
- `failureLimit` 连续失败几次就中止金丝雀并回退;
- 没有 traffic router 也能跑(权重按副本数近似),但精确切流需要 Istio/NGINX/Gateway API。

### 2.4 方案 D:Flagger(自动金丝雀 + 自动回滚)

**Flagger 的定位**:不是渐进式交付引擎,而是**"金丝雀自动化控制器"**——
它监听你的 Deployment(ConfigMap/Secret 变化),然后驱动一个 **Canary CRD**,
按 **provider**(Istio/NGINX/AppMesh/Linkerd/Gateway API/SMCP)切流量、跑指标、判定、回退。

最简示例:

```
apiVersion: flagger.app/v1beta1
kind: Canary
metadata:
  name: example-apiname1
spec:
  provider: istio
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: example-apiname1
  analysis:
    interval: 1m
    threshold: 5
    maxWeight: 50
    stepWeight: 10
    steps:
    - setWeight: 10
    - setWeight: 20
    - setWeight: 50
    - pause: {duration: 10m}
  webhooks:
    load-test:
      type: load-test
      url: http://flagger-loadtester.flagger/
    metric-check:
      type: metric
      url: http://flagger-loadtester.flagger/metrics
      metadata:
        msg: "error rate {{ .Value }} exceeds threshold"
    rollout:
      type: rollout
      url: http://flagger-loadtester.flagger/rollout
      metadata:
        skipAnalysis: true
  metricInterval: 1m
  iterationTimeout: 5m
```

Flagger 的取舍:

- **优点**:自动回滚、provider 兼容矩阵广、内置 webhook 生态(负载测试/监控告警);
- **代价**:多一个控制器要运维;**会改写目标 Deployment**(接管它的 rollout 过程);
- **注意**:Flagger 与 Argo Rollouts **不要同时管同一个 Deployment**。

> 选型建议:**要"渐进式发布能力"选 Argo Rollouts;要"指标驱动全自动回滚"选 Flagger。**
> 多数团队其实只需要前者 + 一个 `AnalysisTemplate`。

---

## 3. Argo CD 与 Rollouts 怎么配合

标准组合:**Argo CD 管"发布什么"(Git 里的 manifest),Argo Rollouts 管"怎么放量"。**

```
Git commit
   → Argo CD 检测到变更 → sync
   → Rollout CR 变化 → Argo Rollouts 开始金丝雀
   → 按 steps 放量 + 跑 AnalysisTemplate
   → 成功:把 stableService 指向新 ReplicaSet
   → 失败:自动回退权重到 0
```

注意点:

1. Git 里写的是 **Rollout**(不是 Deployment);Argo CD 默认支持 Rollout CRD,可用 `resource.customizations` 配 health 状态;
2. 暂停点(`pause: {}`)在 Argo CD 的 UI 上**不会自动同步**,需要人工 resume;若想全自动,去掉 pause 用 analysis 判定;
3. **一个 Deployment 只能有一个 owner**:Argo CD 同步出来的 Rollout 与 Flagger 不能共存。

---

## 4. 与 Cloud Deploy 同时用时的冲突(重点)

场景:[03](03-gke-cloud-deploy.md) 用 Cloud Deploy 做多环境晋级,
本节方案 B 用 Argo CD 收敛集群。**两者都想写同一批资源 → 打架**。

典型症状:Cloud Deploy 把镜像推到 v2,Argo CD 立刻把它改回 Git 里的 v1(`selfHeal` 生效),
或者 Cloud Deploy 的 rollout 一直显示"配置漂移"。

**三种正确姿势(选一种)**:

| 姿势 | 谁写资源 | 适合 |
|---|---|---|
| **A. 单一写者** | 只有 Cloud Deploy 写(Argo CD 停用同名 Application) | 已经有 GCP 托管流水线,不需要 Argo CD |
| **B. 单一写者** | 只有 Argo CD 写(Cloud Deploy 只当"发布事件源",不 apply 集群) | 想保留审批/审计,但部署走 GitOps |
| **C. 职责分离** | Cloud Deploy 只管**晋级与审批**,Argo CD 管**实际 apply**;镜像版本通过"更新 Git"传递 | 想要"审批后才进集群"的 GitOps |

> **姿势 C 是推荐的融合方式**:
> CI 构建镜像 → Cloud Deploy 在 staging/prod 前做**审批** → 审批通过后
> CI/脚本更新 Git 里的镜像 digest → Argo CD 收敛 → Rollouts 放量。
> 这样**只有 Git 写资源**,不冲突,又保留了审批与审计。

---

## 5. 自研服务的"最小可用"版本(务实建议)

如果不想一次上全套,按这个顺序加:

1. **第一周**:CI 构建 → 推 Artifact Registry → kubectl set image + rollout status;同时把 manifest 收进 Git;
2. **第二周**:引入 Argo CD(只接管一个非核心服务),开 `selfHeal`;
3. **之后**:需要灰度时,把该服务的 Deployment 换成 Rollout(带 2 步 setWeight + 一个 Prometheus 分析);
4. **成熟期**:prod 晋级加人工审批(Cloud Deploy approve 或 Argo CD 手动同步 + PR 审批)。

> **别一上来就写 Operator。** Operator 的成本在第 7 节讲得很直白。

---

## 6. 常见坑清单

| 坑 | 症状 | 解法 |
|---|---|---|
| Argo CD + 手动 kubectl 混用 | 资源被 Argo CD 改回去 | 认准单一写者;临时改动用 Argo CD 的 sync 或改 Git |
| Rollouts 与 Flagger 同时存在 | 状态混乱 | 二选一 |
| Git 里同时有 Deployment 和 Rollout | 两套控制器抢 | 只保留 Rollout |
| 健康检查只看进程活着 | 灰度"看起来成功"其实在报错 | AnalysisTemplate 查业务指标 |
| 没有 traffic router 却期望精确流量 | 权重不准 | 上 Istio / Gateway API,或接受近似 |
| Argo CD 无 RBAC 边界 | 一个人能改所有集群 | 用 Project + RBAC 限制 |
| 镜像用 latest | 回滚不可控 | 永远用 digest 或不可变 tag |
| Argo CD 凭据写在仓库 | 泄露 | SOPS / Sealed Secrets / External Secrets |

---

## 7. 什么时候才应该写 Operator?

**判据(满足 2 条以上)**:

- 你需要**定义新 API**(CRD)让别人用声明式方式描述意图;
- 你要实现一个**有意义的状态机**(多步、有前置依赖、可能长时间运行);
- 你要管理**一组资源**(多个 Deployment/CR/PVC/Service)的联动;
- 你要处理**故障恢复**(备份、还原、故障转移、版本升级的复杂度超出 Deployment 的能力);
- 你要**跨集群编排**(cluster-as-a-node);
- 升级过程需要**领域知识**(如数据库 schema 迁移、协议版本兼容)。

**典型例子**:etcd Operator、Prometheus Operator、PostgreSQL Operator、Kafka Operator、Cert Manager(这个偏简单)。

**不适用**的情况:

- 只是想把一个 Deployment 部署到多环境 → **Argo CD / Cloud Deploy**;
- 只是想要灰度 → **Argo Rollouts / Flagger**;
- 只是想管一堆 YAML 的收敛 → **Config Sync**;
- 只是想管理云资源 → **Crossplane**。

### 7.1 写 Operator 的真实成本(心里有数再动手)

一个能用的 Operator 至少需要:

```
1. CRD 定义(OpenAPI schema、版本、转换 webhook 可选)
2. Controller(reconcile 循环、finalizer、幂等)
3. Status Conditions(Ready / Progressing / Degraded)——这是给上层控制器看的接口
4. RBAC + 准入控制(谁能改这些 CR)
5. 版本兼容策略(CRD 版本升级、operator 升级时旧 CR 怎么办)
6. 分发方式(打包成 CSV/Bundle 装进 catalog,见 [05](05-operator-packaging.md))
```

对比之下,GitOps 路线的成本是**一份 YAML + 一个 Git 提交**。

> **务实建议**:先把应用用 Argo CD + Rollouts 跑起来;
> 只有当"用 YAML 描述这件事"本身变得别扭(条件逻辑太多、需要跨资源编排)时,再写 Operator。

---

## 参考

- Argo Rollouts:<https://argo-rollouts.readthedocs.io/>
- Flagger:<https://flagger.app/docs/usage/how-it-works/>
- Argo CD:<https://argo-cd.readthedocs.io/>
- Argo CD 用户指南(概念 / Project 与 RBAC / 多集群):<https://argo-cd.readthedocs.io/en/stable/user-guide/>
