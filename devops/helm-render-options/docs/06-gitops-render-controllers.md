# 06 —— 路径 D：集群内 GitOps 持续渲染

> **定位**：不是"跑一次渲染"，而是**声明式地、持续地把渲染结果收敛到集群**。
> 这是与"pipeline 内渲染"最本质的范式切换：
> pipeline 是**推**（push），GitOps 是**拉 + 收敛**（pull + reconcile）。

---

## 1. 三个候选控制器

| 控制器 | 渲染发生在哪里 | Helm 版本由谁决定 | 部署形态 | 适合谁 |
|:---|:---|:---|:---|:---|
| **Flux**（helm-controller） | 集群内 Controller | **Flux 内置的 Helm 二进制版本**（不是你的） | 集群内 Deployment | 想要轻量、可扩展、纯 CRD |
| **Argo CD** | 集群内 Controller | **Argo CD 内置的 Helm 版本** | 集群内 Deployment + UI | 想要 UI、RBAC、多集群视图 |
| **GKE Config Sync**（Anthos Config Management） | GKE 托管的 nomos 组件（**Google 侧托管**） | **Config Sync 版本捆绑的 Helm/Kustomize 版本** | GKE 托管（也支持自管） | 已在用 GKE Enterprise，想要 GCP 托管与多集群纳管 |

> **共同点**：三者都是**在集群内**用 `helm template` 语义渲染，然后 apply 并持续 reconcile。
> 这条路径**天然满足"渲染发生在 GKE 内"的约束**。

---

## 2. Flux：HelmRelease

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: slim
  namespace: flux-system
spec:
  type: oci
  url: oci://ghcr.io/agntcy/slim/helm/slim
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: slim
  namespace: appteam
spec:
  interval: 5m
  chart:
    spec:
      chart: slim
      version: "v2.9.2"          # 固定版本；配合 sourceRef 的 digest 可锁死
      sourceRef:
        kind: HelmRepository
        name: slim
  install:
    remediation:
      retries: 3
  upgrade:
    remediation:
      retries: 3
      strategy: recreate      # HelmRelease 不支持原地 upgrade 时会 recreate
  values:
    replicaCount: 2
    controller:
      endpoint: slim-control-plane.appteam.svc.cluster.local:46358
  # 渲染后校验：不通过就不 apply
  postRenderers:
    - kustomize:
        patches:
          - target: { kind: Deployment }
            patch: |
              - op: add
                path: /metadata/annotations
                value: { "appteam.example.com/render-id": "flux-slim-v2" }
```

**Flux 的取舍**：

- ✅ 纯 CRD、无 UI、装完就能用、资源占用小。
- ✅ `postRenderers` 支持 kustomize 后处理，等价于 Helm post-renderer。
- ⚠️ **Helm 版本不是你的**：Flux 镜像里捆绑的 helm 二进制版本固定。
  如果 chart 用了 Helm 4 独有的模板函数（如 `mustToToml`），旧版 helm 会渲染失败。
  → 上生产前务必确认 Flux 版本捆绑的 Helm 版本。
- ⚠️ `helm-controller` 需要集群**写**权限（这是它的职责所在），符合 §01 的"渲染/部署分离"——它属于部署侧。

---

## 3. Argo CD：Application

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: slim
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io    # 删 Application 时级联删资源
spec:
  destination:
    server: https://kubernetes.default.svc
    namespace: appteam
  source:
    repoURL: oci://ghcr.io/agntcy/slim/helm/slim
    chart: slim
    targetRevision: v2.9.2
    helm:
      releaseName: slim
      values: |
        replicaCount: 2
        controller:
          endpoint: slim-control-plane.appteam.svc.cluster.local:46358
  syncPolicy:
    automated:
      prune: true
      selfHeal: true          # 集群被手改后自动纠回
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```

**Argo CD 的取舍**：

- ✅ UI 直观看到"期望 vs 实际"的 diff；多集群纳管；RBAC 精细。
- ✅ `selfHeal` 提供持续收敛能力。
- ⚠️ 同样受制于**内置 Helm 版本**。
- ⚠️ `automated.sync` 默认会直接 apply——若企业要求"人工点确认才生效"，
  需去掉 `automated` 改用手动同步（或用 `syncOptions` 配合审批流）。

---

## 4. GKE Config Sync：RootSync + `sourceType: helm`

这是三者中**最贴近"GCP 官方托管"**的选项，也是本组最值得单独看的一个。

```yaml
apiVersion: configsync.gke.io/v1beta1
kind: RootSync
metadata:
  name: slim
  namespace: config-management-system
spec:
  sourceFormat: unstructured
  sourceType: helm
  helm:
    repo: oci://REGION-docker.pkg.dev/PROJECT_ID/AR_REPO_NAME
    chart: slim
    version: v2.9.2
    releaseName: slim
    namespace: appteam
    auth:
      k8sserviceaccount: {}          # 用集群内 SA 身份访问私有仓库
    # 可选：用 ConfigMap 提供 values
    valuesFileRefs:
      - name: slim-values
        dataKey: DATA_KEY
```

配套的 values ConfigMap：

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: slim-values
  namespace: config-management-system
immutable: true
data:
  DATA_KEY: |-
    replicaCount: 2
    controller:
      endpoint: slim-control-plane.appteam.svc.cluster.local:46358
```

**Config Sync 的关键特性（官方文档原话要点）**：

| 特性 | 说明 |
|:---|:---|
| **渲染方式** | 官方明确：**Config Sync 使用 `helm template` 渲染**，因此**不支持完整的 Helm 生命周期管理** |
| 后果 1 | 没有 release 概念，**没有 `helm rollback`**——回滚靠改版本号（Git revert）再 sync |
| 后果 2 | 没有 `helm upgrade` 的原地 diff/three-way merge 语义，变更以"声明式期望态"覆盖 |
| 后果 3 | release secret 不落在集群里（这其实是好事：没有 `sh.helm.release.v1` 残留） |
| **私有仓库** | 支持 Artifact Registry（Google 推荐存放 Helm chart 的位置）+ `auth: k8sserviceaccount` |
| **values 变更触发重渲染** | 通过 `valuesFileRefs` 引用 ConfigMap；**改 values 要用新名字的 ConfigMap**（immutable 语义），引用更新即触发重新渲染 |
| **版本捆绑** | 每个 Config Sync 版本捆绑固定的 Helm / Kustomize 版本（见官方 "Bundled Helm and Kustomize versions"） |
| **前置条件** | 需要启用 **RootSync API** 和 **RepoSync API** |

> ⚠️ **"不支持完整 Helm 生命周期管理"是一个真实的能力边界**：
> 如果你的运维流程依赖 `helm history` / `helm rollback` / release 审计，
> Config Sync 不是直接替代品。SLIM 这类"声明式、无状态"的组件通常没问题；
> 但要清楚它的取舍。

---

## 5. 三者对比（渲染视角）

| 维度 | Flux | Argo CD | Config Sync |
|:---|:---|:---|:---|
| 渲染位置 | 集群内 | 集群内 | **GCP 托管**（nomos） |
| Helm 版本 | Flux 捆绑 | Argo 捆绑 | Config Sync 捆绑 |
| 支持 OCI chart | ✅ | ✅ | ✅（推荐 Artifact Registry） |
| UI / 可视化 diff | Flux UI（可选） | ✅ 内置强 | `nomos status` / `nomos vet`（CLI） |
| Helm release secret | 有（`sh.helm.release.v1`） | 有 | **无** |
| `helm rollback` 语义 | 有 | 有 | **无**（靠 Git revert） |
| 人工审批门禁 | 需自建 | ✅ 内置（同步窗口 + 手动确认） | 需自建 |
| 多集群纳管 | Flux（每个集群一套） | Argo CD（一个控制面管多集群） | ✅ **原生多集群** |
| 部署与运维负担 | 自管 | 自管 | GCP 托管（也支持自管） |
| 企业合规叙事 | 自建组件 | 自建组件 | **GCP 托管服务** ✅ |

---

## 6. 什么时候选 D

- ✅ **渲染产物要直接变成集群里的对象**——D 是唯一天然闭环的路径。
- ✅ 想摆脱"推式"交付，改成"声明式持续收敛"（这是新约束背后大概率想要的范式）。
- ✅ 多集群、多个 SLIM 实例，要统一纳管。
- ❌ 只想"要一份 YAML 看看" → 用 [A](03-in-cluster-render-job.md) 或 [B](04-render-service-api.md)。
- ❌ 需要 release 级回滚/审计 → Flux / Argo CD 比 Config Sync 更贴近传统 Helm 语义。

---

## 7. 与其他路径的组合

```
D（声明式收敛）  ← 主力，负责"渲染并落地"
B（渲染服务 API） ← 辅助，负责"按需参数化出一份 YAML 给人看/给别的系统"
C（Cloud Build）  ← 辅助，负责"构建期校验 / 制品归档 / 签名"（不直接管集群）
A（GKE Job）      ← 辅助，负责"临时排障跑一次"
```

**最常见的落地组合是 D + B**：
D 保证集群状态持续正确，B 保证"任何人任何时候能拿到一份当前配置下的渲染结果"。

---

## 8. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| 渲染报"未知函数" | 控制器捆绑的 Helm 版本比 chart 要求的旧 | 确认控制器捆绑版本；用 chart 兼容的模板语法；或升级控制器 |
| `helm template` 结果与本地不一致 | 控制器注入的 values / kubeVersion 不同 | Argo CD 里看 "Helm Parameters"；Flux 里看 `HelmRelease` status；统一 kubeVersion 覆盖 |
| Config Sync 改了 values 不生效 | ConfigMap 是 immutable，改同名不生效 | **新建一个不同名的 ConfigMap** 并更新引用 |
| Config Sync 无法访问私有 chart | 缺 `auth` 配置 | 配 `auth: k8sserviceaccount` + 授 Artifact Registry 读取权限 |
| release secret 堆积 | Helm 语义下每个 release 存一份 history | 加 secret 清理；或用 Config Sync（无 release secret） |
| 手动改集群被回滚 | 控制器持续 reconcile | 这是特性不是 bug；要临时改就改 Git |
| Argo CD 同步了但资源没变 | `automated` 未开 / 需手工 sync | 检查 `syncPolicy`；确认 finalizer 与权限 |
| 渲染用了 `lookup` 拿不到值 | 目标资源还没创建 / SA 无读权限 | 首次创建顺序依赖 → 拆成两个 Application，或改用非 lookup 写法 |
