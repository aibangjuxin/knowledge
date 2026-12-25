# 01 — OLM 是什么:Operator Lifecycle Manager

> **一句话结论**:OLM 是 **"集群里的包管理器"**,专门负责 **安装 / 升级 / 管理依赖** 那些"扩展 Kubernetes 能力"的 Operator。
> 它**不负责你的应用怎么滚动发布**——那属于渐进交付(Argo Rollouts / Flagger / Cloud Deploy)的范畴。

---

## 1. 它解决什么问题

裸用 Kubernetes 时,想在集群里装一个"扩展能力"(数据库 operator、监控 agent、证书管理、备份工具),你得自己:

1. 写一堆 YAML(CRD + Deployment + RBAC + Webhook 配置);
2. 自己保证 **CRD 版本兼容**(改字段可能破坏存量对象);
3. 自己处理 **升级顺序**(webhook 先还是 CRD 先?旧版本怎么回滚?);
4. 自己管 **依赖**(A operator 需要 B operator 的某个 CRD);
5. 自己写 **权限边界**(这个 operator 允许操作哪些资源?).

OLM 把这 5 件事做成了 Kubernetes 原生 API。官方定位:
**"OLM v1 是 OLM v0 的后续版本,为 Kubernetes 扩展提供打包、分发与生命周期管理能力"**,
设计目标是 **对齐 Kubernetes 的设计风格、以声明式 GitOps 为中心、给集群管理员最小必要控制权**。

一句话区分:

| | 管什么 | 不管什么 |
|---|---|---|
| **OLM** | Operator / 扩展的安装、升级、依赖、权限 | 你的业务应用怎么灰度 |
| **Operator** | 某类资源的 CRUD 与生命周期(数据库实例、证书、主题) | 别的 operator 的安装 |
| **Argo Rollouts / Flagger** | 一次发布怎么灰度、怎么分析、怎么自动回滚 | 集群里装了什么 |

---

## 2. OLM v0:两个 Operator、五个 CRD

OLM v0 由 **两个 Operator** 组成(这是理解一切的关键):

- **OLM Operator**:处理 **Subscription / OperatorGroup / ClusterServiceVersion**;
- **Catalog Operator**:处理 **CatalogSource / InstallPlan**,并负责 **拉取 catalog 内容、解析依赖、创建 CRD 与 CSV**。

它管理的 CRD:

| CRD | 归属 | 作用 |
|---|---|---|
| **ClusterServiceVersion**(CSV) | OLM | **包的本体**:元数据 + 安装策略(Deployment 模板)+ 权限 + 要创建的 CRD |
| **Subscription** | Catalog | 用户意图:"我要装这个 package,走这个 channel" |
| **InstallPlan** | Catalog | 一次具体安装的**计划**(要装哪些 CSV、依赖是什么),可被审批 |
| **CatalogSource** | Catalog | catalog 的来源(镜像 / ConfigMap / CSV 文件) |
| **OperatorGroup** | OLM | 决定"这次装的 operator 装到哪个 namespace、能看到哪些 API" |

### 2.1 CSV:像 rpm 一样的包描述

```
apiVersion: operators.coreos.com/v1alpha1
kind: ClusterServiceVersion
metadata:
  name: example-operator.v0.1.0
spec:
  displayName: Example Operator
  description: 管理 example-apiname1 这类资源
  version: 0.1.0
  minKubeVersion: 1.25.0
  keywords: [example, database]
  maintainers:
    - name: example-team
      email: example-team@example.com
  provider:
    name: Example Inc
  installModes:
    - type: OwnNamespace
      supported: true
    - type: SingleNamespace
      supported: true
    - type: MultiNamespace
      supported: false
    - type: AllNamespaces
      supported: false
  install:
    strategy: deployment
    spec:
      permissions:
        - serviceAccountName: example-operator
          rules: [ ... ]
      clusterPermissions:
        - serviceAccountName: example-operator
          rules: [ ... ]
      deployments:
        - name: example-operator
          spec:
            replicas: 1
            selector:
              matchLabels: { name: example-operator }
            template:
              spec:
                serviceAccountName: example-operator
                containers:
                  - name: example-operator
                    image: registry.example.com/example-operator:v0.1.0
```

要点:

- **CSV 同时是"包"和"部署模板"**——官方文档的原话类比是:它像 rpm/deb 一样收集安装元数据,**也像 Deployment 一样是 operator Deployment 的模板**;
- **installModes** 决定安装范围(仅本 namespace / 指定 namespace / 多 namespace / 全集群),这既是功能也是**安全边界**;
- **permissions / clusterPermissions** 就是安装时自动创建的 RBAC——OLM v1 的设计决策里明确把"**用户权限管理**"列为 OLM 相对通用包管理器的增量能力之一;
- **CRD Upgrade Safety Checks**:OLM 在升级时会检查 CRD 的破坏性变更(删字段、改类型),不安全的升级会被挡下。

### 2.2 Subscription:用户的意图

```
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: example-subscription
  namespace: operators
spec:
  channel: stable
  source: example-catalog
  sourceNamespace: operators
  installPlanApproval: Manual
  startingCSV: example-operator.v0.1.0
```

- **channel** 指向 catalog 里的某条更新通道(catalog 里同一 package 可以有多个 channel);
- **installPlanApproval**:
  - 默认(Automatic)= 装;
  - **Manual** = **只生成 InstallPlan,不自动装**,等人批准。

### 2.3 InstallPlan:一次可审批的安装计划

人工批准的命令(官方文档示例):

```
kubectl -n operators patch installplan install-bfmxd \
  -p '{"spec":{"approved":true}}' --type merge
```

安装成功后的行为:新版本 CSV 成功进入 **Succeeded** 状态后,**旧的 CSV 会被删除**;
安装失败则**保留旧 CSV**,系统仍可继续工作。
(这正是 OLM 的"自动升级"能安全做滚动替换的关键机制。)

### 2.4 CatalogSource:catalog 从哪来

可以是 **镜像**(如 `quay.io/operatorhubio/catalog`)、**ConfigMap**(内网离线场景)或 CSV 文件目录。
Catalog 里的每个包由 **package + channel + CSV(含依赖声明)** 三层组成。

### 2.5 依赖解析

OLM 会根据 CSV 里声明的依赖做解析:

- 依赖可以声明为 **具体 operator + 版本**(`olm.package`),或
- **某个 GVK 存在**(`olm.gvk`)。

官方最佳实践(来自 OLM 架构文档的 dependency-resolution 章节):

> **优先依赖 API(即 `olm.gvk`)而不是具体 operator 版本**——因为 operator 增删 API 是常态,
> 绑死版本会让升级变得极其脆弱。

依赖也支持 **CEL 表达式**、**catalog 优先级**、**channel 排序**等维度;
跨 namespace 的依赖存在兼容性 caveat(这也是 OLM v1 重新设计多租户模型的原因之一)。

---

## 3. OLM v1:operator-controller + catalogd

OLM v1 的实现落在 [operator-framework/operator-controller](https://github.com/operator-framework/operator-controller),
官方 README 对它的定位是 **"central component of Operator Lifecycle Manager (OLM) v1"**。

### 3.1 组件

| 组件 | 职责 |
|---|---|
| **operator-controller** | 集群内控制器:解析 bundle / catalog、装卸扩展、跑 upgrade job、健康监控 |
| **catalogd** | catalog 侧控制器 + 内容缓存 + HTTP server(给 operator-controller 拉 catalog) |
| **object-controller**(实验性) | reconcile 可变的 **ClusterObjectDeployment** 模板 与 不可变的 **ClusterObjectSet** revision;**BoxcutterRuntime** 靠它做 extension 的滚动发布 |

设计文档里的 **OLM v1 决策要点**(标题级):

- 多租户是最大的挑战,v1 把多租户责任**下放给 operator 自身**,而不是让 OLM 集中管控;
- **单租户控制面**(每个集群自己的控制面);
- **"简单"的 operator 作者可以直接发布 workload,不必先写 operator**;
- 相对通用包管理器的增量能力:**升级控制、on-cluster 组件的自动升级与健康监控、CRD Upgrade Safety Checks、用户权限管理、API 可发现性**;
- 原则:**Do not fight Kubernetes**;通过 **API 访问的 RBAC + ValidatingAdmissionPolicy** 保护 `ClusterExtension`;
  install / upgrade / delete 语义要**简单可预测**;约束可以检查,但**不在集群内自动托管**。

### 3.2 安装(官方 getting started)

```
curl -L -s https://github.com/operator-framework/operator-controller/releases/latest/download/install.sh | bash -s
```

(依赖 cert-manager;Helm chart 在仓库的 `helm/olmv1/`,实验特性开关在 `helm/experimental.yaml`。)

### 3.3 核心 CRD:ClusterCatalog 与 ClusterExtension

```
apiVersion: olm.operatorframework.io/v1
kind: ClusterCatalog
metadata:
  name: operatorhubio
spec:
  source:
    type: Image
    image:
      ref: quay.io/operatorhubio/catalog:latest
  pollIntervalMinutes: 10
```

等待 catalog 就绪:

```
kubectl wait --for=condition=Serving=True clustercatalog/operatorhubio --timeout=60s
```

声明要装的扩展:

```
apiVersion: olm.operatorframework.io/v1
kind: ClusterExtension
metadata:
  name: argocd
spec:
  namespace: argocd
  source:
    sourceType: Catalog
    catalog:
      packageName: argocd-operator
  version: 0.6.0
```

升级到新版本(改 version 即可):

```
kubectl patch clusterextension argocd --type='merge' \
  -p '{"spec": {"source": {"catalog": {"version": "0.11.0"}}}}'
```

卸载(会清理该 extension 创建的资源):

```
kubectl delete clusterextension/argocd
```

**v1 的心智模型变化**:v0 是"订阅 + 审批 + 计划"三件套,v1 是 **"声明一个 ClusterExtension(catalog + package + version),控制器负责把它收敛"**——
更像 GitOps(声明期望),更少像 apt(执行计划)。

---

## 4. v0 与 v1 对照

| 维度 | OLM v0 | OLM v1 |
|---|---|---|
| 实现 | olm-operator + catalog-operator | operator-controller + catalogd |
| 用户模型 | Subscription + InstallPlan(可能需审批) | ClusterExtension(声明式,自动收敛) |
| catalog 形态 | CatalogSource(镜像/ConfigMap) | ClusterCatalog(FBC 目录) |
| 多租户 | 集中在 OLM 里处理(watched namespace 等) | 责任下放给 operator;单租户控制面 |
| 状态 | v0 阶段 | 演进中,v1 是后续方向 |

> **实践建议**:新项目优先看 **v1 的 API 形态**(声明式),但**现网绝大多数 catalog 与 operator 仍是 v0 生态**,
> 短期内两者共存,OLM v1 在兼容层上还有历史包袱。

---

## 5. 八条常见误解

1. ❌"OLM 是 helm 的替代品" → ✅ OLM 管的是 **operator 这种带 API 的扩展**,普通 YAML/Helm 应用用 Helm/Config Sync 更合适。
2. ❌"OLM 管应用发布" → ✅ 它管 **operator 的版本**,应用自己的滚动是另一回事。
3. ❌"装了 OLM 就有多集群管理" → ✅ OLM 是**单集群内**的;多集群是 Argo CD / Config Sync / Cloud Deploy 的活。
4. ❌"Subscription 一提交就装上了" → ✅ `installPlanApproval: Manual` 时**只生成 InstallPlan**,还要人工批准。
5. ❌"升级失败会自动回滚" → ✅ 失败时**保留旧 CSV**(旧版本继续工作),而不是自动回滚。
6. ❌"CSV 就是 CRD" → ✅ CSV 是**包的元数据 + 安装模板**,CRD 是它携带的 API 定义之一。
7. ❌"依赖写版本号更安全" → ✅ 官方建议优先依赖 **API(olm.gvk)**,绑版本很脆。
8. ❌"有 OLM 就不需要 GitOps 了" → ✅ OLM v1 明确**以声明式 GitOps 为中心**;它俩是同一条思路的两端。

---

## 6. 你到底需不需要 OLM

**需要**(满足任一):

- 你要装/分发**带自己 CRD 的扩展**(数据库 operator、备份、证书、主题、备份策略);
- 同一套能力要装到**很多个集群**(内部平台、客户集群、on-prem);
- 扩展之间有**依赖关系**;
- 需要**CRD 升级安全检查**、自动升级 + 健康监控、权限边界管理。

**不需要**:

- 只是部署自己的普通应用 → **Helm + Argo CD / Config Sync + Cloud Deploy**(见 [02](02-lifecycle-landscape.md)、[03](03-gke-cloud-deploy.md)、[04](04-own-services.md));
- 只是想把一个服务灰度发布 → **Argo Rollouts / Flagger**;
- 集群数量少、扩展少 → 手工 YAML + `kubectl apply` 完全够用。

---

## 参考

- OLM v0 架构:<https://olm.operatorframework.io/docs/concepts/olm-architecture/>
- 依赖解析:<https://olm.operatorframework.io/docs/concepts/olm-architecture/dependency-resolution/>
- CSV:<https://olm.operatorframework.io/docs/concepts/crds/clusterserviceversion/>
- Subscription:<https://olm.operatorframework.io/docs/concepts/crds/subscription/>
- OLM v1:<https://github.com/operator-framework/operator-controller>
- v1 架构与设计决策:仓库内 `docs/project/olmv1_architecture.md`、`docs/project/olmv1_design_decisions.md`
