# Kubernetes v1.38 Pod 级资源与原地扩缩容 —— 与 VPA 的关系

> **核对时间**：2026-12
> **核对来源**：kubernetes/kubernetes `v1.38.0` tag（`pkg/features/kube_features.go`、`CHANGELOG-1.38.md`）、kubernetes/autoscaler `master`（VPA）、kubernetes/enhancements（KEP-2837 / KEP-5419 / AEP-4016 / AEP-8818）、GKE 官方文档
>
> **适用范围**：GKE / 自建集群；本文只讨论「资源伸缩」维度，弹性伸缩的其他方向见 [k8s-mindmap.md](../k8s-mindmap.md)

---

## 0. 结论先行（TL;DR）

先给结论，因为这个主题里「互补」和「冲突」是**混在一起**的，容易踩坑：

| # | 结论 | 性质 |
|---|------|------|
| 1 | **原地扩缩容（In-Place Pod Resize）与 VPA 是强互补**：K8s 提供了「不重建 Pod 改资源」的能力，VPA 顺势新增了 `InPlaceOrRecreate` / `InPlace` 两种 updateMode，把「驱逐 Pod → 重建」变成「PATCH resize 子资源」 | ✅ 互补 |
| 2 | **Pod 级资源（`spec.resources`）与 VPA 目前是冲突，不是互补**：上游 VPA README 明确写明「VPA is not compatible with workloads that define pod-level `resources` stanzas」，补齐工作 AEP-7571 仍停留在 PR 阶段 | ❌ 冲突 |
| 3 | 容器级 in-place 的 feature gate `InPlacePodVerticalScaling` **已在 v1.38 被删除**（它早在 1.35 就 GA + LockToDefault），不是「v1.38 锁定为 true」 | ⚠️ 事实修正 |
| 4 | `PodLevelResources`（KEP-2837）与 `InPlacePodLevelResourcesVerticalScaling`（KEP-5419）**都在 v1.38 转 GA** | ✅ GA |

**一句话**：**想要「VPA 不驱逐 Pod」→ 用 in-place resize；想要「Pod 级共享资源池」→ 暂时不要和 VPA 同时用。**

---

## 1. 版本事实核对

### 1.1 v1.38.0 基本信息

| 项 | 值 | 来源 |
|---|---|---|
| 发布日期 | **2026-12-16** | kubernetes.io/releases |
| EOL | 2028-02-28 | kubernetes.io/releases |
| GKE 状态 | `1.38.0-gke.6318000+preview`（Alpha 通道） | GKE release notes |

### 1.2 三个核心 feature gate 的真实状态

以下直接取自 `v1.38.0` tag 的 `pkg/features/kube_features.go`：

| Feature Gate | KEP | 1.32 | 1.33 | 1.34 | 1.35 | 1.36 | 1.37 | 1.38 |
|---|---|---|---|---|---|---|---|---|
| `InPlacePodVerticalScaling`（容器级） | KEP-1287 | - | Beta | - | **GA + Lock** | - | GA + Lock | **已删除** |
| `PodLevelResources`（Pod 级资源声明） | KEP-2837 | Alpha | - | Beta | - | - | Beta | **GA + Lock** |
| `InPlacePodLevelResourcesVerticalScaling`（Pod 级原地扩缩容） | KEP-5419 | - | - | - | Alpha | Beta | Beta | **GA + Lock** |

> ⚠️ **注意**：`InPlacePodLevelResourcesVerticalScaling` 在 `CHANGELOG-1.38.md` 的 rc.0 段落里被写成「GA in 1.37」，但 `v1.38.0` tag 的源码里明确是 `{Version: "1.38", PreRelease: GA, LockToDefault: true}`。**以 tag 源码为准：1.38 GA。**

### 1.3 Feature Gate 清理的真实数字

用脚本对 `v1.37.0` 与 `v1.38.0` 的 `kube_features.go` 做差分，结果如下：

| 口径 | 数量 | 备注 |
|---|---|---|
| **v1.38 移除的 feature gate** | **27** | 不是 30 |
| **v1.38 新锁定为 true（GA + LockToDefault）** | **15** | 不是 16 |
| v1.38 新增的 feature gate | 24 | 其中 20 个 Alpha、4 个 Beta |
| v1.38 发生阶段跃迁的 gate | 33 | 15 个转 GA + 18 个转 Beta |

#### v1.38 新锁定为 true 的 15 个（完整清单）

```text
AuthorizePodWebsocketUpgradeCreatePermission   DRADeviceBindingConditions
DRADeviceTaintRules                            DRADeviceTaints
DRAPartitionableDevices                        ExtendWebSocketsToKubelet
HPAGeneration                                  InPlacePodLevelResourcesVerticalScaling
PodCertificateRequest                          PodLevelResources
PodLevelResourcesFixDefaulting                 PodLevelResourcesFixKubeletQOSClass
PortForwardWebsockets                          StrictIPCIDRValidation
TranslateStreamCloseWebsocketRequests
```

#### v1.38 移除的 27 个（与资源伸缩直接相关的加粗）

```text
AllowOverwriteTerminationGracePeriodSeconds    DisableAllocatorDualWrite
DynamicResourceAllocation                      ExecProbeTimeout
InPlacePodVerticalScaling        <- 容器级 in-place 原地扩缩容
JobManagedBy                                   KubeletTracing
MatchLabelKeysInPodAffinity                    MultiCIDRServiceAllocator
NFTablesProxyMode                              NodeSwap
PodGroupPreemptionPolicy                       PodSchedulingReadiness
PreferSameTrafficDistribution                  RecoverVolumeExpansionFailure
RecursiveReadOnlyMounts                        RelaxedEnvironmentVariableValidation
SeparateTaintEvictionController                ServiceAccountTokenJTI
ServiceAccountTokenNodeBinding                 ServiceAccountTokenNodeBindingValidation
ServiceAccountTokenPodNodeInfo                 SupplementalGroupsPolicy
SystemdWatchdog                                WinDSR
WinOverlay                                     WindowsHostNetwork
```

**升级动作**：以上 27 个 gate 从 `--feature-gates` 里删掉，否则 kube-apiserver / kube-controller-manager / kubelet 可能直接启动失败。

---

## 2. 三种「资源」能力的关系（先把概念理清）

初学者最容易混淆的是这三个东西名字很像但层次不同：

| 能力 | API 位置 | 作用对象 | 生效方式 | v1.38 状态 |
|---|---|---|---|---|
| **容器级原地扩缩容**<br>(IPPR, KEP-1287) | `pod.spec.containers[i].resources` | 单个容器 | PATCH `/resize` 子资源，**不重建 Pod** | GA（gate 已删） |
| **Pod 级原地扩缩容**<br>(KEP-5419) | `pod.spec.resources` | 整个 Pod 的聚合值 | PATCH `/resize` 子资源 | **GA** |
| **Pod 级资源声明**<br>(KEP-2837) | `pod.spec.resources` | 整个 Pod 的**上限/共享池** | 创建时生效，可被原地改 | **GA** |

### 2.1 Pod 级资源（`spec.resources`）的语义

来自 KEP-2837 的设计原则：

1. **显式 Pod 级设置优先** —— 用户显式写了 `spec.resources`，就以它为准；
2. **未显式声明时由容器级推导** —— 容器级 request 齐全则从容器推导；
3. **对称语义** —— 容器缺 request 时回落到 limit，Pod 级同理；
4. **公平性** —— 容器不能独占 Pod 资源，除非显式声明容器级 request；
5. **灵活性** —— Pod 级与容器级可组合。

支持的资源类型：**CPU、Memory、Hugepages**（KEP-2837 原始范围）；
v1.38 新增 `spec.resources.limits.pids`（Alpha，`PerPodPIDLimit` gate，需要 cgroup v2 + `PodLevelResources`）。

> **cgroup 结构不变**：KEP-2837 明确「不改变 cgroup 结构」，Pod 级资源是通过既有的 Pod cgroup 生效的。

### 2.2 Pod 级原地扩缩容的运行时依赖

CRI 协议新增了 `UpdatePodSandboxResources`：

```protobuf
// UpdatePodSandboxResources synchronously updates the PodSandboxConfig with
// the pod-level resource configuration. This method is called _after_ the
// Kubelet reconfigures the pod-level cgroups.
// This request is treated as best effort, and failure will not block the
// Kubelet with proceeding with a resize.
rpc UpdatePodSandboxResources(UpdatePodSandboxResourcesRequest) returns (UpdatePodSandboxResourcesResponse) {}
```

关键点：

- **kubelet 先改 pod cgroup，再调 CRI 通知 runtime**（顺序由 CRI 定义固定）；
- 该调用是 **best effort**，失败不阻塞 resize（kubelet 仍会继续）；
- 因此「运行时不支持」不会让 Pod 卡死，但 sandbox 侧的记录可能不同步。

---

## 3. VPA 侧：原生支持原地扩缩容

### 3.1 UpdateMode 全量取值

VPA `autoscaling.k8s.io/v1` 的 `updatePolicy.updateMode` 枚举（来自 `pkg/apis/autoscaling.k8s.io/v1/types.go`）：

```go
// +kubebuilder:validation:Enum=Off;Initial;Recreate;InPlaceOrRecreate;InPlace;Auto
```

| 取值 | 行为 | 是否驱逐 Pod | 需求 |
|---|---|---|---|
| `Off` | 只算推荐，不改任何东西 | 否 | — |
| `Initial` | 只在 Pod 创建时应用推荐 | 否 | — |
| `Recreate` | 创建时应用；运行期驱逐 Pod 重建 | ✅ 会 | — |
| `InPlaceOrRecreate` | **先尝试原地改；失败/超时则回退驱逐重建** | ⚠️ 尽量不 | **不需要** VPA feature gate；集群需支持 `/resize` 子资源（K8s ≥ 1.33） |
| `InPlace` | **只做原地改，绝不驱逐**；失败靠 kubelet 重试 | ❌ 永不 | **必须**开启 VPA 自身 gate `InPlace`（Alpha，VPA v1.7.0 起），否则 admission controller 直接 `Forbidden` |
| `Auto` | **已废弃**，等价于 `Recreate` | ✅ 会 | — |

> ⚠️ `Auto` 在上游 types.go 里已标注 *Deprecated: This value is deprecated and will be removed in a future API version*（见 autoscaler#8424）。
> 你现有的 [vpa-concept.md](vpa-concept.md) / [vpa-config.md](vpa-config.md) 里用的 `updateMode: "Auto"` **建议逐步改成显式的 `Recreate` 或 `InPlaceOrRecreate`**。
> （admission controller 现在对 `Auto` 会打 warning，但仍接受该取值。）

> 🔍 **VPA 并不程序化检查集群的 `InPlacePodVerticalScaling` gate** —— 源码里对它的引用只出现在注释中。实际机制是：
>
> ```go
> // pkg/updater/logic/updater.go:351
> if (updateMode == vpa_types.UpdateModeInPlaceOrRecreate) || (updateMode == vpa_types.UpdateModeInPlace && inPlaceFeatureEnabled) {
>     // 走原地更新路径
> }
> ```
>
> 也就是说：**只有 `InPlace` 模式受 VPA 自身 gate 约束**；`InPlaceOrRecreate` 无条件走原地路径，集群不支持 `/resize` 时 PATCH 失败 → 自动回退驱逐。

### 3.2 `InPlaceOrRecreate` 的触发条件（AEP-4016）

满足以下**任一**条件即尝试原地更新：

- 快速 OOM（容器启动后短时间内 OOM，默认阈值 10 分钟内）
- 超出推荐区间（request 低于 `lowerBound` 或高于 `upperBound`）
- 长期运行 + 显著变化（Pod 已运行 ≥ 12h 且 request 与推荐偏差 > 10%）

与 `Recreate` 的关键差异：

| | `Recreate` | `InPlaceOrRecreate` |
|---|---|---|
| 检查 `CanEvict` | ✅ 检查 | ❌ **不检查** |
| 检查 `EvictionRequirements` | ✅ 检查 | ❌ **不检查** |
| `minReplicas` / PDB | 生效 | 不作为前置门槛 |

**这是 `InPlaceOrRecreate` 最大的价值**：VPA 不再因为「副本数不够 / PDB 卡住」而无法调整资源 —— 原地更新不影响可用副本数。

### 3.3 原地更新失败的判定

VPA updater 依据 Pod condition 判断失败：

| Pod 状态 | 判定 |
|---|---|
| `PodResizePending` / reason=`Infeasible` | 立即失败 → 回退驱逐 |
| `PodResizePending` / reason=`Deferred` | 超时后失败（AEP 初版：5 分钟） |
| `PodResizeInProgress` | 超时后失败（AEP 初版：1 小时） |
| PATCH 返回 error | 立即失败 |

> 这些超时目前**还不是 CLI flag**（`--in-place-resize-timeout` / `--in-place-deferred-resize-timeout` 在 AEP 里写的是「Eventually in the alpha stage」）。vpa-updater 当前实际暴露的相关 flag 只有：
>
> ```text
> --in-place-skip-disruption-budget   (BETA) 原地更新时跳过 PDB 检查
>   前提：所有容器的 cpu/memory 都是 NotRequired resize policy；
>   只要任一容器对任一资源是 RestartContainer，仍然尊重 PDB
> --evict-after-oom-threshold          快速 OOM 的驱逐/原地调整阈值
> ```

> 💡 **另一个容易忽略的「Deferred」来源**（`pkg/updater/restriction/pods_inplace_restriction.go` 的 `CanInPlaceUpdate`）：
> 当 VPA **无法把 Pod 映射到 replica group** 时会返回 `InPlaceDeferred`，而不是立即失败。典型场景：
>
> - Pod 由裸 Pod / 无 `ownerReferences` 的方式创建（VPA 不知道它属于谁）；
> - 副本组规模低于配置的 min size；
> - Pod 处于 `Pending` 阶段。
>
> 这种情况下原地更新会被**持续推迟**，而不是立刻回退驱逐 —— 排查时容易误判为「VPA 没工作」。

### 3.4 `resizePolicy` 决定「能不能真的不重启」

容器级 `spec.containers[i].resizePolicy`（KEP-1287）：

```yaml
containers:
- name: app
  resources:
    requests: { cpu: 500m, memory: 512Mi }
  resizePolicy:
    - resourceName: cpu
      restartPolicy: NotRequired      # 默认值
    - resourceName: memory
      restartPolicy: RestartContainer  # 改了必须重启容器
```

| `restartPolicy` | 含义 |
|---|---|
| `NotRequired`（默认） | K8s 尝试原地调整，不保证一定不重启 |
| `RestartContainer` | 任何该资源的变更都必须重启容器（Java `-Xmx` 这类场景必需） |

> VPA **不关心** `resizePolicy`，它只是发 `/resize` 请求，由底层机制按用户声明的策略执行。

### 3.5 内存 limit 下调是一个硬约束

AEP-4016 明确：

> *Note that in the initial version of In-Place updates, memory limit downscaling will always fail the patch operation.*

**这直接影响 VPA 的实际收益**：VPA 的核心动作是「按比例缩放 limit」（详见你的 [vpa-config.md](vpa-config.md) 里的 limits 按比例缩放逻辑）。**只要 VPA 想把 memory limit 调小，原地更新就会失败 → 回退到驱逐重建。**

👉 **推论**：想让 VPA 真正享受「零驱逐」，需要配合：

- `resourcePolicy.controlledValues: RequestsOnly`（只让 VPA 管 request，不动 limit），**并且**
- 业务允许 memory request 单独下调。

否则 VPA 缩减资源时仍会驱逐 Pod。

---

## 4. ⚠️ 关键冲突：VPA 目前不兼容 Pod 级 `resources`

这是本文最重要的一节，也是最容易被「Pod 级资源 GA 了 → 那 VPA 也能用了吧」误解的地方。

### 4.1 上游原文

```text
kubernetes/autoscaler/vertical-pod-autoscaler/README.md

> [!IMPORTANT]
> At the moment, VPA is not compatible with workloads that define pod-level
> `resources` stanzas. Work has started to add pod-level resources support
> for VPA, for more details see AEP-7571 (autoscaler#8586).
> Users of VPA may encounter the following issues if they enable VPA for a
> workload with a pod-level resources stanza defined:
>   * When the admission-controller tries to set a container-level limit higher
>     than the pod-level limit, the operation is prohibited, and the pod will
>     not be created.
>   * When the admission-controller tries to set the newly recommended
>     container-level requests, their total value cannot exceed the pod-level
>     request or limit. For example, if the pod-level memory request is 100Mi,
>     but the newly recommended total of container-level requests is 250Mi,
>     the pod will fail to be created.
```

### 4.2 两种具体的失败模式

| # | 场景 | 后果 |
|---|---|---|
| **F1** | VPA admission webhook 想把某个容器的 **limit** 设得比 **pod-level limit** 大 | API 拒绝 → **Pod 创建失败** |
| **F2** | VPA 推荐的所有容器 **request 之和** 超过 **pod-level request / limit** | API 拒绝 → **Pod 创建失败** |

F2 特别隐蔽：Pod 平时跑得好好的，某天 VPA 统计窗口内内存用量上升，推荐总和冲破 Pod 级上限 → **新 Pod 起不来**。RollingUpdate 卡住、发布失败。

### 4.3 AEP-7571 的进展

| 项 | 状态（截至 2026-12） |
|---|---|
| AEP 目录 | ❌ `enhancements/` 下**没有** `7571-*` 目录 |
| Go 代码 | ❌ VPA `pkg/` 下**没有任何** `PodLevelResources` 引用 |
| PR | 🔶 autoscaler#8586（open，AEP 提案阶段） |
| README | ⚠️ 仍标注「不支持」 |

**结论：截至 v1.38 发布，VPA 对 Pod 级 `resources` 的支持尚未落地。**

### 4.4 为什么会冲突（原理）

```text
Pod 级 resources = 一个「共享池 + 硬上限」
  ├─ 容器 request 之和 必须 <= pod-level request
  └─ 单容器 limit     必须 <= pod-level limit

VPA 的工作方式 = 不断上调容器 request / limit（去满足推荐值）
  └─ 上调幅度不受 pod-level 上限约束（VPA 不知道 pod-level 存在）
     -> 冲突
```

而且这是**双向**的：

- VPA 不知道 pod-level 上限 → 不会自我收敛；
- Pod 级资源是「共享池」语义 → 本来就不希望被某个自动伸缩器按容器粒度分配。

### 4.5 KEP-2837 对 VPA 的定位

KEP-2837 的 Goals 里写着：

> 2. Make this feature compatible with existing usage of container level requests/limits, and other features like topology manager, memory manager, **VPA** etc.

但 KEP 自己的「Alternatives → VPA」一节却把 VPA 列为**替代方案**而非依赖：

> VPA could be used as an alternative as it requires setting initial values for requests and limits, and then dynamically adjusts the values based on the actual usage. However, setting the initial values at container level is still required.

**即**：KEP-2837 设计时**没有把 VPA 当成一等公民**，这正是冲突的根源。AEP-7571 是后补的对齐工作。

---

## 5. 「互补」与「冲突」全景图

```mermaid
graph TD
    A["Kubernetes v1.38"] --> B["容器级原地扩缩容<br/>KEP-1287 GA gate已删"]
    A --> C["Pod 级资源 spec.resources<br/>KEP-2837 GA"]
    A --> D["Pod 级原地扩缩容<br/>KEP-5419 GA"]

    B --> E["VPA updateMode:<br/>InPlaceOrRecreate / InPlace"]
    E --> F["✅ 互补：VPA 不再驱逐 Pod<br/>减少业务中断"]

    C --> G["Pod 级共享池 / 硬上限"]
    G --> H["❌ 冲突：VPA 不认识 pod-level 上限<br/>可能 Pod 创建失败 F1/F2"]

    D --> I["VPA 尚未使用：<br/>VPA 只 patch 容器级 resize 子资源"]

    style F fill:#d4edda,stroke:#28a745
    style H fill:#f8d7da,stroke:#dc3545
    style I fill:#fff3cd,stroke:#ffc107
```

### 5.1 互补矩阵

| 维度 | K8s 1.38 能力 | VPA 对应支持 | 关系 |
|---|---|---|---|
| 容器级原地改资源 | ✅ GA | ✅ `InPlaceOrRecreate` / `InPlace` | **强互补** |
| 避免驱逐带来的可用性风险 | ✅ GA | ✅ `InPlaceOrRecreate` 不检查 CanEvict/PDB | **强互补** |
| Pod 级资源声明 | ✅ GA | ❌ 无（AEP-7571 未落地） | **冲突** |
| Pod 级原地改资源 | ✅ GA | ❌ 无（VPA 只 patch 容器级） | **未使用** |
| Hugepages 原地调整 | ✅ GA | ⚠️ VPA 不管理 hugepages | 无交集 |

### 5.2 VPA 的原地更新到底改了什么（代码级）

```go
// kubernetes/autoscaler/vertical-pod-autoscaler/pkg/updater/inplace/resource_updates.go
// PatchResourceTarget returns the resize subresource to apply calculator patches.
func (*resourcesInplaceUpdatesPatchCalculator) PatchResourceTarget() patch.PatchResourceTarget {
    ...
}

// getContainerPatch: 对每个容器分别生成 requests / limits 的 JSON Patch
patches = appendPatches(patches, pod.Spec.Containers[i].Resources.Requests, i, containerResources.Requests, "requests")
patches = appendPatches(patches, pod.Spec.Containers[i].Resources.Limits,   i, containerResources.Limits,   "limits")
```

👉 **VPA 的原地更新是「逐容器 PATCH `/resize`」，只操作 `spec.containers[i].resources`，完全不涉及 `spec.resources`（Pod 级）。**

这带来一个有意思的推论：

> 如果你同时用了 Pod 级 `spec.resources`，VPA 的容器级原地更新**不会同步更新 Pod 级上限** → Pod 级上限会「卡住」在旧值，进一步加剧 F2 冲突。

---

## 6. 落地建议

### 6.1 决策树

```mermaid
graph TD
    S["开始"] --> Q1{"目标是不驱逐 Pod<br/>应用资源调整？"}
    Q1 -->|是| Q2{"该 workload 用了<br/>Pod 级 spec.resources？"}
    Q2 -->|否| R1["✅ VPA updateMode InPlaceOrRecreate<br/>GKE >= 1.34.0-gke.2201000"]
    Q2 -->|是| R2["⚠️ 二选一：<br/>A) 去掉 Pod 级 resources<br/>B) 等 AEP-7571 落地"]

    Q1 -->|否| Q3{"目标是 Pod 级共享资源池？"}
    Q3 -->|是| Q4{"该 workload 用 VPA 吗？"}
    Q4 -->|是| R3["❌ 冲突：<br/>VPA 关闭 Off 或<br/>限制 maxAllowed 到 Pod 级上限内"]
    Q4 -->|否| R4["✅ 直接用 Pod 级 resources<br/>注意 LimitRanger/ResourceQuota 语义变更"]

    style R1 fill:#d4edda,stroke:#28a745
    style R2 fill:#fff3cd,stroke:#ffc107
    style R3 fill:#f8d7da,stroke:#dc3545
    style R4 fill:#d4edda,stroke:#28a745
```

### 6.2 场景 A：只想让 VPA 不驱逐 Pod（推荐先做这个）

```yaml
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: example-app-vpa
spec:
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: example-app
  updatePolicy:
    updateMode: InPlaceOrRecreate     # 关键：先试原地，失败才驱逐
  resourcePolicy:
    containerPolicies:
      - containerName: "*"
        # 关键：只让 VPA 管 request，不动 limit
        # 否则 memory limit 下调会触发原地失败 -> 回退驱逐
        controlledValues: RequestsOnly
        controlledResources: ["cpu", "memory"]
        minAllowed:
          cpu: 100m
          memory: 256Mi
        maxAllowed:
          cpu: "2"
          memory: 4Gi
```

配套要点：

1. **业务容器显式声明 `resizePolicy`**：

   ```yaml
   resizePolicy:
     - resourceName: cpu
       restartPolicy: NotRequired
     - resourceName: memory
       restartPolicy: NotRequired   # 或 RestartContainer（会重启）
   ```

2. **Java / Go 堆固定的应用** → `memory` 用 `RestartContainer`（这种场景本来就要重启，享受不到零中断，属正常）。

3. **vpa-updater 打开 PDB 跳过**（可选，BETA）：

   ```bash
   --in-place-skip-disruption-budget=true
   ```

   ⚠️ 仅在所有容器的 cpu/memory 都是 `NotRequired` 时才跳过 PDB。
   ⚠️ `InPlaceOrRecreate` **不需要** `--feature-gates=InPlace=true`（那个 gate 只约束 `InPlace` 模式）。

4. **不要用 `InPlace` 模式除非你真的永不驱逐**：它需要 VPA 自身 Alpha gate `InPlace`（v1.7.0 起），且节点资源不足时 Pod 会**长期停留在旧资源**上（靠 kubelet 重试），需要自己配告警。

### 6.3 场景 B：要用 Pod 级资源 + VPA

当前**没有干净解**。可选缓解：

| 缓解手段 | 做法 | 局限 |
|---|---|---|
| 收紧 `maxAllowed` | 把 VPA 的 `maxAllowed` 设成 <= Pod 级上限 | 失去 VPA 的弹性；且**多容器之和**仍可能超，需人工算 |
| VPA 只给推荐 | `updateMode: Off` | 无自动调整 |
| 去掉 Pod 级 resources | 回到纯容器级 | 失去共享池语义 |
| 等 AEP-7571 | 跟踪 autoscaler#8586 | 时间不确定 |

### 6.4 GKE 支持情况

| 能力 | GKE 支持 |
|---|---|
| VPA `InPlaceOrRecreate` | ✅ **Kubernetes 1.34.0-gke.2201000 及以后** |
| VPA `InPlace`（永不驱逐） | ❌ GKE 文档未列出（需 VPA Alpha gate） |
| VPA `Auto` | ✅（但上游已废弃） |
| K8s 1.38 | ⚠️ 仅 Alpha 通道（`1.38.0-gke.*+preview`） |

GKE 文档列出的 `InPlaceOrRecreate` **回退到重建**的触发场景：

1. **节点容量不足** —— 更新后的 request 超过节点 allocatable，且长时间处于 infeasible/deferred；
2. **QoS 等级变化** —— 例如 Burstable → Guaranteed；
3. **`RestartContainer` 策略** —— 该资源的 `resizePolicy` 是 `RestartContainer`；
4. **超时** —— 原地更新长时间 pending。

---

## 7. 验证清单

### 7.1 集群侧

```bash
# 版本
kubectl version

# 自建集群：确认这些 gate 已从 --feature-gates 中移除（残留会导致启动失败）
ps -ef | grep -oE -- '--feature-gates=[^ ]*' | tr ',' '\n' | sort
```

### 7.2 Pod 侧

```bash
# 看 Pod 级资源是否已下发
kubectl get pod example-app -o jsonpath='{.spec.resources}'; echo

# 看容器级 resize 状态（in-place 调整的结果）
kubectl get pod example-app -o jsonpath='{.status.resize}'; echo

# 看 resize 条件
kubectl get pod example-app -o jsonpath='{.status.conditions[?(@.type=="PodResizePending")]}'
kubectl get pod example-app -o jsonpath='{.status.conditions[?(@.type=="PodResizeInProgress")]}'
```

### 7.3 VPA 侧

```bash
# 推荐值
kubectl describe vpa example-app-vpa | sed -n '/Recommendation/,/Conditions/p'

# updater 日志里的原地更新 / 回退
kubectl logs -n kube-system deploy/vpa-updater | grep -iE 'in-place|resize|evict'

# admission controller 是否拒绝了 Pod（对应 F1/F2）
kubectl logs -n kube-system deploy/vpa-admission-controller | grep -iE 'error|reject|exceed'
```

### 7.4 kubelet 侧（Alpha 指标）

v1.38 新增/扩展的 kubelet 指标：

```text
kubelet_pod_requested_resizes_total            (Alpha, 新增)
kubelet_pod_resize_duration_milliseconds       (Alpha, 新增 container_resources / pod_resources 标签)
kubelet_pod_infeasible_resizes_total           (Alpha, 新增 container_resources / pod_resources 标签)
```

---

## 8. 升级到 v1.38 的检查清单（与本文相关部分）

| # | 检查项 | 说明 |
|---|---|---|
| 1 | 清理 27 个已移除的 feature gate | 见 §1.3，残留会导致组件启动失败 |
| 2 | 确认 `PodLevelResources` 的 GA 语义影响 | LimitRanger 对 hugepages 改为按 pod 级校验；ResourceQuota 语义变化；HPA 不再重复计算 pod overhead |
| 3 | 确认 `InPlacePodVerticalScaling` gate 已从 flag 中删除 | 它在 1.35 就 GA 了，1.38 直接删 gate |
| 4 | VPA 从 `Auto` 迁移到显式 `Recreate` / `InPlaceOrRecreate` | `Auto` 上游已标废弃 |
| 5 | 检查是否有 workload 同时用了 **Pod 级 resources + VPA** | 这是 F1/F2 冲突的高发区，升级前先 grep |
| 6 | 检查 `resizePolicy` 声明 | 决定原地更新是否会真正免重启 |
| 7 | kubelet 的 env 文件解析收紧 | `KEY='value'#suffix` 这类写法会导致容器起不来 |
| 8 | Windows 节点内存指标口径变化 | `node_memory_working_set_bytes` 等改为 reported committed memory |

> `PodLevelResources` 相关的重要修复（v1.38）：`LimitRanger` 按 pod 级校验 hugepages；`ResourceQuota` 修复「设置了任意 pod 级资源就跳过所有容器级校验」的 bug；kubelet 驱逐排序不再把 pod 级未设置的资源当成 0；HPA 不再重复计入 pod overhead。

---

## 9. 参考链接

### Kubernetes

- v1.38.0 CHANGELOG：<https://github.com/kubernetes/kubernetes/blob/master/CHANGELOG/CHANGELOG-1.38.md>
- feature gate 定义（v1.38.0 tag）：`pkg/features/kube_features.go`
- KEP-2837 Pod Level Resource Spec：<https://kep.k8s.io/2837>
- KEP-5419 Pod-level resources in-place resize：<https://kep.k8s.io/5419>
- KEP-1287 In-Place Update of Pod Resources：<https://kep.k8s.io/1287>
- KEP-5526 Pod-level Resource Managers：<https://kep.k8s.io/5526>
- CRI `UpdatePodSandboxResources`：<https://github.com/kubernetes/cri-api/blob/master/pkg/apis/runtime/v1/api.proto>
- Release 页面：<https://kubernetes.io/releases/>

### VPA

- VPA README（含 pod-level resources 不兼容声明）：<https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler>
- VPA API（UpdateMode 枚举）：`vertical-pod-autoscaler/pkg/apis/autoscaling.k8s.io/v1/types.go`
- AEP-4016 In-place updates support：<https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler/enhancements/4016-in-place-updates-support>
- AEP-8818 Eviction-Free In-Place Updates（`InPlace` 模式）：<https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler/enhancements/8818-in-place-only>
- AEP-7571 Pod-level resources support（**PR 阶段，未合并**）：<https://github.com/kubernetes/autoscaler/pull/8586>
- VPA Known Limitations：<https://github.com/kubernetes/autoscaler/blob/master/vertical-pod-autoscaler/docs/known-limitations.md>

### GKE

- Vertical Pod Autoscaling 概念：<https://cloud.google.com/kubernetes-engine/docs/concepts/verticalpodautoscaler>
- GKE Release Notes：<https://cloud.google.com/kubernetes-engine/docs/release-notes>

---

## 10. 本仓库内相关文档

- [vpa-concept.md](vpa-concept.md) —— VPA / HPA 基础概念对比
- [vpa-config.md](vpa-config.md) —— VPA 与 Deployment 内存配置的字段级对应
- [how-to-setting-vpa-value.md](how-to-setting-vpa-value.md) —— 如何设置 VPA 推荐值
- [../k8s-mindmap.md](../k8s-mindmap.md) —— K8s 知识地图

---

## 附录 A：本文事实的核对方法

本文所有「v1.38 做了什么」的结论都可复现验证：

```bash
# 1) 取 v1.37 与 v1.38 的 feature gate 定义
curl -sSL -o feat137.go https://raw.githubusercontent.com/kubernetes/kubernetes/v1.37.0/pkg/features/kube_features.go
curl -sSL -o feat138.go https://raw.githubusercontent.com/kubernetes/kubernetes/v1.38.0/pkg/features/kube_features.go

# 2) 取 CHANGELOG
curl -sSL -o CHANGELOG-1.38.md https://raw.githubusercontent.com/kubernetes/kubernetes/master/CHANGELOG/CHANGELOG-1.38.md

# 3) 取 VPA 源码（看 UpdateMode / feature gate / pod-level 支持状态）
curl -sSL https://codeload.github.com/kubernetes/autoscaler/tar.gz/refs/heads/master | tar xz

# 4) 关键 grep
grep -n "PodLevelResources:" feat138.go
grep -n "InPlacePodVerticalScaling:" feat137.go   # 在 1.38 里已不存在
grep -rn "pod-level" vertical-pod-autoscaler/README.md
```

**维护提示**：本仓库是 public 且已执行历史清理，**只增量维护、不回溯改写历史**；本文不含任何内部资源标识符。
