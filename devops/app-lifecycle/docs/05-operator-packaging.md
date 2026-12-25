# 05 — Operator 的打包与分发(CSV / Bundle / Catalog)

> [01](01-what-is-olm.md) 讲了 OLM 是什么。这一篇讲**如果你要做一个 Operator,
> 或者要消费别人的 Operator,怎么把它变成"可安装、可升级、可回滚"的东西**。

---

## 1. 分发链全景

```
源码(Go controller + CRD)
   │  operator-sdk generate bundle
   ▼
Bundle 镜像(registry.example.com/example-apiname1/bundle:v1.2.3)
   │  放进 File-based Catalog(FBC)
   ▼
Catalog 镜像(registry.example.com/example-catalog:v2026.12.01)
   │  集群里的 CatalogSource 拉取
   ▼
CatalogServer → 解析依赖 → 生成 InstallPlan
   │  人工批准(Manual)或自动(All)
   ▼
OLM 安装:CSV + CRD + RBAC + Operator Deployment
   │  后续:升级(新 CSV) / 回滚(旧 CSV) / 卸载(删 Subscription)
   ▼
集群里运行着你的 operator
```

**一句话**:Bundle 是"**一个 operator 版本**"的制品;Catalog 是"**一堆 operator 版本 + 版本之间的关系**"的索引。

---

## 2. CSV:既是清单,也是"安装单元"

CSV = **ClusterServiceVersion**,是 OLM 世界里的"包描述符",同时干两件事:

1. **描述这个 operator 提供什么**:提供哪些 API(CRD)、有哪些能力(alm-examples 里的 example CR);
2. **描述这个 operator 怎么装**:装哪个镜像、什么权限、装到哪个 namespace。

最小骨架:

```
apiVersion: operators.coreos.com/v1alpha1
kind: ClusterServiceVersion
metadata:
  name: example-apiname1.v1.2.3
  annotations:
    capabilities: Basic Install
    containerImage: registry.example.com/example-apiname1/operator:v1.2.3
spec:
  displayName: example-apiname1
  description: example-apiname1 的 operator
  version: 1.2.3
  maturity: alpha
  provider:
    name: example-team
  keywords:
  - example-apiname1
  links:
  - name: Documentation
    url: https://git.example.com/platform/example-apiname1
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
      - serviceAccountName: example-apiname1-operator
        rules:
        - apiGroups: [""]
          resources: ["pods"]
          verbs: ["get", "list", "watch"]
      clusterPermissions:
      - serviceAccountName: example-apiname1-operator
        rules:
        - apiGroups: ["example.example.com"]
          resources: ["*"]
          verbs: ["*"]
      deployments:
      - name: example-apiname1-operator
        spec:
          replicas: 1
          selector:
            matchLabels:
              name: example-apiname1
          template:
            metadata:
              labels:
                name: example-apiname1
            spec:
              serviceAccountName: example-apiname1-operator
              containers:
              - name: manager
                image: registry.example.com/example-apiname1/operator:v1.2.3
                args: ["--leader-elect"]
                env:
                - name: WATCH_NAMESPACE
                  value: ""
                - name: POD_NAME
                  valueFrom:
                    fieldRef:
                      fieldPath: metadata.name
                - name: OPERATOR_NAME
                  value: example-apiname1
                resources:
                  requests:
                    cpu: 100m
                    memory: 128Mi
                  limits:
                    memory: 256Mi
                securityContext:
                  allowPrivilegeEscalation: false
                  runAsNonRoot: true
                  capabilities:
                    drop: ["ALL"]
```

关键字段:

| 字段 | 作用 |
|---|---|
| `install.strategy: deployment` | 标准的"装一个 Deployment"策略 |
| `installModes` | **决定能装到哪些 scope**——安全边界,别乱开 `AllNamespaces` |
| `permissions / clusterPermissions` | 生成的 RBAC;权限最小化,别图省事写 `*` |
| `alm-examples` | 给 UI 用的示例 CR(纯注解,不参与逻辑) |
| `webhooks` | 如果 operator 需要 webhook(转换/校验) |
| `containerImage` 注解 | UI 显示用 |
| `minKubeVersion` | 最低 K8s 版本 |

> **OLM 特有的一层安全检查:Upgrade Safety Checks**。
> 新 CSV 装上之前,OLM 会检查升级是否安全(删了旧版本还在用的 API?改了 CRD 字段?),
> 不安全就**拒绝升级**。这是"Operator 能升级"这件事的底层保障,普通 Helm 没有。

---

## 3. Bundle:把 CSV + CRD 打成镜像

**Bundle = 一个目录约定 + 一个镜像**。目录结构:

```
bundle/
├── Dockerfile
├── manifests/
│   ├── example-apiname1.clusterserviceversion.yaml
│   ├── example-apiname1.crd.yaml
│   └── olm.bundle.object
└── metadata/
    └── annotations.yaml
```

**Bundle Dockerfile**(标准写法):

```
FROM scratch

# Core bundle labels.
LABEL operators.operatorframework.io.bundle.mediatype.v1=registry+v1
LABEL operators.operatorframework.io.bundle.manifests.v1=manifests/
LABEL operators.operatorframework.io.bundle.metadata.v1=metadata/
LABEL operators.operatorframework.io.bundle.package.v1=example-apiname1
LABEL operators.operatorframework.io.bundle.channels.v1=stable
LABEL operators.operatorframework.io.bundle.channel.default.v1=stable

# Labels for testing.
LABEL operators.operatorframework.io.test.mediatype.v1=registry+v1
LABEL operators.operatorframework.io.test.manifests.v1=manifests/

# Copy files to locations specified by labels.
COPY manifests /manifests/
COPY metadata /metadata/
```

这些 **label 就是 Bundle 的"格式说明"**:OLM 靠它们知道去哪儿找 CSV、去哪儿找 CRD、包名叫什么、属于哪些 channel。

生成与校验(operator-sdk):

```
# 生成 bundle 目录
operator-sdk generate bundle --version 1.2.3 --package example-apiname1

# 构建并推送 bundle 镜像
operator-sdk bundle build
operator-sdk bundle push --bundle-image registry.example.com/example-apiname1/bundle:v1.2.3

# 本地校验
operator-sdk bundle validate ./bundle

# 本地跑起来试装(会起一个 Kind 集群)
operator-sdk run bundle
```

---

## 4. Catalog(FBC):把 Bundle 组织成"版本关系图"

### 4.1 目录结构

```
catalog/
├── catalog.json
└── example-apiname1/
    ├── 1.2.0/
    │   ├── example-apiname1.clusterserviceversion.yaml
    │   ├── example-apiname1.crd.yaml
    │   └── olm.bundle.object
    └── 1.2.3/
        ├── example-apiname1.clusterserviceversion.yaml
        ├── example-apiname1.crd.yaml
        └── olm.bundle.object
```

### 4.2 `catalog.json`:三张"表"

```
{
  "schema": "olm.channel",
  "package": "example-apiname1",
  "name": "stable",
  "entries": [
    { "name": "example-apiname1.v1.2.0", "replaces": "example-apiname1.v1.1.0" },
    { "name": "example-apiname1.v1.2.3", "replaces": "example-apiname1.v1.2.0" }
  ]
}
```

三种 schema:

| schema | 作用 | 关键字段 |
|---|---|---|
| `olm.channel` | 一条版本链 | `entries[].name / replaces / skips / skipRange` |
| `olm.bundle` | 一个包在某个 channel 里的入口 | `name / package / bundlePath / properties` |
| `olm.package` | 一个包的元信息 | `name / defaultChannel / channels[]` |

**版本链的语义**:

- `replaces: X` —— 本版本直接替换 X(线性升级);
- `skips: [X, Y]` —— 升级时会**跳过** X、Y(说明它们被废弃了);
- `skipRange: ">=1.0.0 <1.2.0"` —— 跳过这个区间的版本。

这就是 OLM 做**增量升级**的方式:catalog 告诉 resolver "从 1.1.0 到 1.2.3,中间 1.2.0 可以直接替换掉"。

> **注意**:catalog 是"**声明**",不是"**运行状态**"。
> catalog 里写了新版本,不代表集群会立刻升级——还得有 Subscription 指向它(见第 5 节)。

### 4.3 `olm.bundle.object`:每个版本目录里的元数据

```
{
  "schema": "olm.bundle",
  "name": "example-apiname1.v1.2.3",
  "package": "example-apiname1",
  "image": "registry.example.com/example-apiname1/bundle:v1.2.3",
  "properties": [
    { "type": "olm.package.required", "value": "example-dependency" },
    { "type": "olm.maxOpenShiftVersion", "value": "4.16" }
  ],
  "relatedImages": [
    { "name": "operator", "image": "registry.example.com/example-apiname1/operator:v1.2.3" }
  ]
}
```

`properties` 里的 `olm.package.required` 就是**依赖声明**(OLM v0 的 `olm.package` 依赖)。

### 4.4 用 opm 校验 catalog

```
# 本地起一个 registry 目录服务
opm registry serve ./catalog --port 5000

# 用 opm 检查 catalog 的完整性
opm validate ./catalog
```

> **opm**(operator package manager)是官方的 catalog 工具:既能 serve,也能 validate,还能做索引。

---

## 5. 集群侧:Subscription → InstallPlan → 安装

[01](01-what-is-olm.md) 已经给过 Subscription 的 YAML,这里补"**版本与审批**"的细节。

```
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: example-apiname1
  namespace: example-apiname1
spec:
  channel: stable
  installPlanApproval: Manual        # Manual | Automatic
  name: example-apiname1
  source: example-catalog
  sourceNamespace: olm
  startingCSV: example-apiname1.v1.2.0
```

两种审批模式:

| 模式 | 行为 | 适合 |
|---|---|---|
| `Automatic` | catalog 里有新版本就**自动升级** | 跟随上游、无所谓版本 |
| `Manual` | 生成 InstallPlan 等人批准 | 生产、需要控制升级节奏 |

批准 InstallPlan:

```
kubectl -n example-apiname1 patch installplan <install-plan-name> \
  -p '{"spec":{"approved":true}}' --type merge
```

### 5.1 OLM v1 的等价物

[01](01-what-is-olm.md) 提过 v1 组件。用 v1 装同一个 operator:

```
apiVersion: olm.operatorframework.io/v1
kind: ClusterCatalog
metadata:
  name: example-catalog
spec:
  source:
    type: ConfigMap
    configMap:
      name: example-catalog
---
apiVersion: olm.operatorframework.io/v1
kind: ClusterExtension
metadata:
  name: example-apiname1
spec:
  namespace: example-apiname1
  source:
    sourceType: Catalog
    catalog:
      packageName: example-apiname1
      version: 1.2.3
```

**版本选择在这里是显式的**(`spec.source.catalog.version`),
不像 v0 那样"订阅 channel,resolver 帮你算该装哪个"。

---

## 6. 一条完整的 CI/CD 链(Operator 作者视角)

```
# .github/workflows/operator-release.yml(示意)
stages:
  - build:     go build → operator 镜像 → push registry
  - bundle:    operator-sdk generate bundle → bundle build → bundle push
  - catalog:   更新 catalog/<version>/ + catalog.json → catalog 镜像 → push
  - publish:   提交 catalog PR / 打 tag
```

要点:

1. **operator 镜像 tag 必须不可变**(别用 latest):CSV 里写的就是这个 tag;
2. **catalog 更新 = 版本图更新**:要么追加一个新版本并 `replaces` 上一版,要么改 channel;
3. **catalog 镜像本身也要版本化**(比如按日期打 tag):它是"可回滚的索引";
4. **回滚 = 让 Subscription 指回旧 CSV**(v0)或把 ClusterExtension 的 version 改回旧版(v1);
5. **升级测试**:至少跑一遍 `operator-sdk bundle validate` + 在 Kind 里 `run bundle` 装一次。

### 6.1 谁能装、装到哪:Namespace 与 OperatorGroup

- Operator 默认装在**目标 namespace**(OwnNamespace / SingleNamespace);
- 需要**跨 namespace 监听**时,建一个 `OperatorGroup`,CSV 里声明 `targetNamespaces`;
- `AllNamespaces` 权限最大,除非确实需要,否则别开。

---

## 7. 消费别人的 Operator:OLM 还是 Helm?

这是个高频决策,先想清楚:

| 维度 | **OLM** | **Helm** |
|---|---|---|
| 定位 | **集群扩展的生命周期管理**(安装/升级/回滚/依赖) | **打包 + 模板渲染 + 一次安装** |
| 依赖解析 | 有(API 级 + 包级) | 有(charts 层级) |
| 版本升级安全检查 | 有(Upgrade Safety Checks) | 无 |
| 跨 namespace 多租户 | 有(OperatorGroup) | 无 |
| 回滚 | 有(切回旧 CSV) | 有(helm rollback) |
| 学习成本 | 高(catalog/CSV/InstallPlan) | 低 |
| 一次性安装一个工具 | 偏重 | **合适** |

**结论**:

- 只是想装一个工具(cert-manager、prometheus、argocd)→ **Helm 更省事**;
- 想让一堆 operator **统一版本化、统一升级策略、带依赖** → **OLM**;
- 集群里既要 Helm 又要 OLM → **常见且可行**,但要约定"谁装什么"别重复装。

> ⚠️ **不要用两个工具同时管同一个 operator**:Helm 装的会被 OLM 认为"不在管理中",
> 反之亦然。选一个 owner。

---

## 8. 打包工具速查

| 工具 | 用途 |
|---|---|
| **operator-sdk** | 生成脚手架、CRD、controller、bundle;validate / run bundle |
| **opm** | catalog 的 serve / validate / 索引 |
| **operator-registry** | 起一个 catalog registry 服务(给测试用) |
| **Scorecard** | 给 operator 打分(安装、升级、兼容性等测试) |
| **ko / kustomize / helm** | operator 镜像与清单的常规打包 |

---

## 参考

- Operator SDK 文档:<https://sdk.operatorframework.io/>
- OLM 文档:<https://olm.operatorframework.io/>
- Bundle 规范与 catalog:<https://github.com/operator-framework/operator-registry>
- File-based catalog:<https://olm.operatorframework.io/docs/concepts/catalog/>
- operator-sdk bundle 指南:<https://sdk.operatorframework.io/docs/olm-integration/>
