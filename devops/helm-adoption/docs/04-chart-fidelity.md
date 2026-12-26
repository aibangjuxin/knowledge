# 04 —— Chart 保真度：接管能否"平滑"的真正决定因素

> **这是整套方案里最重要的一篇。**
> `--take-ownership` 只是"允许接管"；**接管时会不会改动线上对象，取决于 chart 与线上的差异有多小**。
> chart 不保真 → 接管会静默改配置、删字段、甚至撞不可变字段而失败。

---

## 1. 为什么"接管"必然带来一次 diff

Helm 普通 upgrade 的三方合并是：

```
旧 release 里的 manifest（base）  +  新 manifest（chart 渲染）  +  线上 live 对象
                 └────────── 三方合并 / SSA ──────────┘
```

**接管（首次接管走的是 install 路径）没有"旧 release manifest"**。此时 Helm 的做法是：
把 **chart 渲染结果本身**同时当作 original 与 target，拿 **live** 当 current 去算 patch
（源码 `pkg/action/install.go`：`requireAdoption` 返回的是渲染结果的副本 `toBeAdopted`，随后
`KubeClient.Update(toBeAdopted, resources, ...)`；客户端模式下 `createPatch(original=渲染, target=渲染, current=live)`）。

由此得到**实测结论**（Helm 3.19.5 与 4.3.2 一致，验证方法见 [08](08-references.md) §3）：

| | 客户端三方合并（`--server-side=false`） | 服务端 SSA（`--server-side=true`） |
|---|---|---|
| chart 写了、线上也是这个值 | 不变 | 不变 |
| **chart 写了、线上是别的值** | **静默改成 chart 的值**（例：chart `replicas: 1`、线上 2 → 接管后变 1） | **硬报错** `Apply failed with 1 conflict: conflict with "kubectl-patch" ...: .spec.replicas`；加 `--force-conflicts` 后以 chart 为准 |
| **线上有、chart 没写** | **保留**（不删） | **保留** |
| chart 写了、线上没有 | 加上 | 加上 |
| 不可变字段不同（selector / clusterIP / PVC 规格…） | 升级失败（`field is immutable`） | 升级失败（同左） |

**所以**：

1. **接管不会"掉字段"**。网上流传的"chart 不完整就会把线上字段 prune 掉"在接管路径上**不成立**（那是普通 upgrade 的行为：把 chart 里某个字段**删掉**之后，下一次 upgrade 才会删线上的对应字段）。
2. **真正的风险是"chart 写了不同的值"**：客户端模式下静默覆盖；SSA 模式下报 conflict（显性失败，跑一次就知道）。
3. **首次接管推荐**：Helm 4 显式 `--server-side=false`（行为可预测、不会被 conflict 卡住）；想用 SSA（`--server-side=true`）就先准备好 `--force-conflicts`。
   注意 **Helm 4 的 `helm upgrade --install` 默认是 SSA**（`auto` 在 install 路径被折算成 `true`）——不显式传 `--server-side=false` 就会走 SSA。

---

## 2. 保真度检查清单

### 2.1 资源集合

| # | 检查项 | 怎么查 | 不满足的后果 |
|---|---|---|---|
| 1 | chart 渲染出的对象集合 == 线上被管对象集合 | `helm template` 与 `kubectl get` 对比 | 多余对象 → Helm 创建新资源；缺失对象 → 变成"孤儿"，不受管 |
| 2 | 每个对象的 `apiVersion` / `kind` / `metadata.name` 一致 | 逐个比对 | 名字不一致 → **创建重复资源**，最危险的失败模式 |
| 3 | `metadata.namespace` 一致 | 渲染值 vs 实际所在 ns | 跨 ns → 在另一个 ns 里新建 |
| 4 | 对象被 chart **完整覆盖**，没有"半接管" | 列出 chart 渲染出的所有 GVK | 部分对象漏掉 → 后续 `helm uninstall` 不会删它们，但也没人管 |

### 2.2 不可变字段（改了就失败）

| 字段 | 所属对象 | 备注 |
|---|---|---|
| `spec.selector` | Deployment / StatefulSet / ReplicaSet | **必须完全一致**，label 键名不同也不行 |
| `spec.clusterIP` / `spec.clusterIPs` | Service | 通常不需要在 chart 里指定；写了就必须一致 |
| `spec.volumeName` | PVC | |
| `spec.storageClassName` | PVC | 改了就无法绑定 |
| `spec.accessModes` / `spec.volumeMode` | PVC | |
| `spec.claimRef` | PVC（部分场景） | |
| `webhooks[*].clientConfig.caBundle` / `ca` | CRD / MutatingWebhookConfiguration | 证书轮转时冲突 |
| `spec.conversion.webhook.clientConfig` | CRD | 同上 |
| `spec.persistentVolumeClaimRetentionPolicy` | StatefulSet | 部分版本不可变 |

> **规则**：**chart 里不要写线上"由集群自动生成"的字段**
> （`clusterIP`、`nodePort`（NodePort 类型）、PVC 的 `volumeName`）。
> 让 Helm 每次渲染都不带这些字段，就不会产生冲突。

### 2.3 内容型资源（最高危）

| 资源 | 行为 | 处理原则 |
|---|---|---|
| **ConfigMap** | Helm **无条件用 chart 内容覆盖**线上内容 | 迁移前把线上**实际内容**导出并回填进 chart |
| **Secret** | 同上 | 同上；含 `stringData` / `data` 两种形态，注意 base64 |
| **PVC** | 只改 metadata，**不改数据** | 无需回填数据；但 spec 必须一致 |
| **ServiceAccount** | 会被覆盖（imagePullSecrets 等） | 核对 |

ConfigMap 内容回填的做法：

```bash
# 导出线上真实内容
kubectl get cm <name> -n <ns> -o jsonpath="{.data}" > cm-content.json

# 转成 YAML 挂进 chart
kubectl get cm <name> -n <ns> -o yaml > cm-live.yaml
# 然后手工把 data 段整理进 values.yaml，或用 helm-secrets / SOPS 管理
```

> **判断标准**：把 chart 渲染出的 ConfigMap 和线上 ConfigMap 做 `diff`，
> **必须为空**。有任何差异都会被覆盖。

### 2.4 标签与选择器

| 检查项 | 风险 |
|---|---|
| `spec.selector.matchLabels` 与线上一致 | 不一致 → `field is immutable` |
| `spec.template.metadata.labels` 是否包含 selector 要求的全部 label | 缺 → Pod 不匹配 selector → **新 Pod 起不来** |
| `app.kubernetes.io/managed-by` 打在**对象**还是 **Pod 模板**上 | 打在 Pod 模板上 → 每次 upgrade 都触发**滚动更新** |
| 线上原有的 `kubectl.kubernetes.io/last-applied-configuration` 注解 | 与 SSA 无关，但会污染 diff 输出，需要过滤 |

---

## 3. 做法：让 chart 从"线上现状"长出来

### 步骤 1：先导出线上对象

```bash
kubectl get deploy/<name> -n <ns> -o yaml > live-deployment.yaml
kubectl get svc/<name> -n <ns> -o yaml > live-service.yaml
kubectl get cm/<name> -n <ns> -o yaml > live-configmap.yaml
```

### 步骤 2：把 live YAML 塞进 chart 的 `templates/` 当模板

推荐用 **`helmify` 之类的逆向工具**（把 live YAML 反向生成 chart），
或者手工：把 live YAML 复制到 `templates/`，把字面量抽成 `{{ .Values.xxx }}`，
把集群生成的字段（`clusterIP`、`nodePort`、`creationTimestamp`、`uid`、`resourceVersion`）删掉。

### 步骤 3：逐字段 diff，直到为空

```bash
# 渲染 chart
helm template <release> <chart-dir> -n <ns> > rendered.yaml

# 与线上对比（忽略集群自动生成字段）
yq 'del(.metadata.creationTimestamp, .metadata.uid, .metadata.resourceVersion,
      .metadata.generation, .metadata.managedFields, .status,
      .spec.clusterIP, .spec.clusterIPs, .spec.nodePort)' live.yaml > live-clean.yaml
yq 'del(.metadata.creationTimestamp, .metadata.uid, .metadata.resourceVersion,
      .metadata.generation, .metadata.managedFields, .status,
      .spec.clusterIP, .spec.clusterIPs, .spec.nodePort)' rendered.yaml > rendered-clean.yaml
diff live-clean.yaml rendered-clean.yaml
```

**目标：没有 DIFF / ADD（KEEP-LIVE 不算问题）。** 线上独有的字段接管后会保留，所以原始 YAML diff 一般不会为空（Deployment 的 `strategy`、`terminationGracePeriodSeconds` 之类默认字段就会刷屏）。

> **`helm template` 默认不会渲染 CRD**，也不会带 `hooks`（除非 `--include-crds`）。
> 对比时要一并处理：`helm template --include-crds`。
>
> **省事做法**：上面这套"过滤集群字段 + 逐对象 diff + 分类"已封装成
> `scripts/helm-adopt-render-diff.sh -r <release> -c <chart> -n <ns>`：
> 它区分 `DIFF`（chart 会覆盖）/ `ADD`（chart 会新增）/ `KEEP-LIVE`（线上独有，保留）/ `IMMUTABLE`（不可变冲突），
> 并把 server-default 噪声自动归到"已忽略"。

### 步骤 4：用 server dry-run 校验 + 需要时用 kubectl diff 看"线上视角"

**Helm 的 dry-run 不打印 patch 明细**（Helm 3.19.5 / 4.3.2 实测，输出只有 `COMPUTED VALUES` / `HOOKS` / `MANIFEST`），
**也不做 SSA 冲突校验、不做不可变字段校验**（实测：dry-run exit 0，真 apply 才报 conflict / `field is immutable`）。
它唯一的校验价值是"归属校验 + 模板渲染 / schema 校验"：

```bash
# 好习惯：在 helm-adopt-render-diff 之后跑一次
scripts/helm-adopt-take-ownership.sh -r <release> -c <chart-dir> -n <ns>    # 默认只做 dry-run

# 或者手工：
helm upgrade <release> <chart-dir> --install --take-ownership \
  -n <ns> --no-hooks --server-side=false --dry-run=server --debug

# 想看"服务端算出来的字段级 patch"：把渲染结果交给 kubectl diff（它做服务端 dry-run，输出统一 diff）
helm template <release> <chart-dir> -n <ns> | kubectl diff -f - --server-side=false
```

判据：`render-diff` 的 DIFF / ADD / IMMUTABLE 为 0；dry-run exit 0（只证明归属校验过了）。
想用服务端校验抓 `field is immutable`：`helm template ... | kubectl diff -f -`（实测会以 exit 2 报 `The Deployment "app" is invalid: spec.selector: Invalid value: ...: field is immutable`）。
更多配方（含"接管后怎么确认没改坏"）见 [10-verification-recipes.md](10-verification-recipes.md)。

---

## 4. 命名一致性

Helm 生成的对象名 = `{{ .Release.Name }}-{{ .Chart.Name }}`（或模板自定义的全名 helper）。
线上对象名如果是别的规则（比如 `app-prod-v1`），就必须：

| 做法 | 评价 |
|---|---|
| 改 chart 的 fullname helper，让输出 == 线上名字 | ✅ **推荐**：零改动接管 |
| 改线上对象名字 | ❌ 高危：Deployment 改名 = 删除重建 = 服务中断 |
| 在 chart 里显式写 `metadata.name` | ⚠️ 可行但丢失模板灵活性，不推荐 |

标签同理：`app.kubernetes.io/name` / `instance` 等**选择器类标签**必须与线上一致，
因为 Deployment 的 `spec.selector` 一旦不同就不可变。

---

## 5. CRD 的特殊处理

| 事项 | 说明 |
|---|---|
| CRD 装在哪 | `crds/` 目录（Helm 3 / 4 行为一致）→ **只在 install 时创建；集群里已存在则跳过（不报错、也不打归属标记）；upgrade 不更新；uninstall 不删除** |
| upgrade 想更新 CRD | `--skip-crds` 是"整个不装 `crds/`"（不是"跳过已有"）；要更新已有 CRD 只能手工 `kubectl apply -f crds/<crd>.yaml`（Helm 不把它当 release 资源跟踪） |
| CR 会不会被接管 | 会被，CR 属于普通对象，Helm 会按 chart 渲染的 CR 更新 |
| CRD 版本升级 | `spec.versions` 变更是允许的，但 `storage: true` 的版本一旦被使用就不能删 |

```bash
# 接管后单独更新 CRD（不走 helm）
kubectl apply -f crds/<crd>.yaml
```

---

## 6. 服务端模式（SSA） vs 客户端模式

> **版本前提**：`--server-side` 与 `--force-conflicts` 是 **Helm 4** 的标志；Helm 3（含 3.22）两者都没有，接管永远是客户端三方合并。

| 维度 | 客户端模式 `--server-side=false` | 服务端模式 SSA `--server-side=true` |
|---|---|---|
| 接管时"值与 chart 不同" | **静默覆盖** 为 chart 值 | **硬报错**（conflict），除非 `--force-conflicts` |
| 接管时"线上有、chart 没写" | 保留 | 保留 |
| 接管时"chart 有、线上没有" | 加上 | 加上 |
| 不可变字段不同 | `field is immutable` 失败 | 失败（同左） |
| 冲突报错长什么样（实测） | 不存在 | `Error: conflict occurred while applying object <ns>/<name> apps/v1, Kind=Deployment: Apply failed with 1 conflict: conflict with "kubectl-patch" using apps/v1: .spec.replicas` |
| 失败后的集群状态（实测） | 命令失败前可能已改了一部分字段 | 已经处理的对象已带上 Helm 归属标记；release 记为 `failed`（revision 1）。**修好后重跑同一命令即可收敛**（实测：加 `--force-conflicts` 重跑 → revision 2 `deployed`） |
| 后续日常 upgrade（release 已建立） | 三方合并：chart 删字段会 prune | SSA 按字段归属；Helm 是字段的 owner 之后更稳 |
| 跨工具共存 | 容易和 `kubectl apply` 互相改 | 有归属管理，更安全（但前提是你不再 kubectl 直改） |
| 推荐用于首次接管 | ✅ **是**（Helm 4 显式加 `--server-side=false`） | ⚠️ 需要准备好 `--force-conflicts` |

**关于 SSA 冲突**：线上对象若被 `kubectl apply` / `kubectl patch` / `kubectl scale` 改过，
那些字段归属于对应的 field manager（`kubectl-client-side-apply`、`kubectl-patch`、…）。
Helm 用 SSA 声称同名字段的所有权且**值不同** → 冲突；值相同则不冲突。

```bash
# 查看字段归属（kubectl 默认不返回 managedFields，要加 --show-managed-fields）
kubectl get deploy/<name> -n <ns> --show-managed-fields -o json \
  | yq -r '.metadata.managedFields[] | .manager + "  " + .operation'
```

**处理顺序**：

1. 首次接管先用客户端模式（Helm 4：`--server-side=false`），行为最可预测。
2. 确实想用 SSA：先 `scripts/helm-adopt-render-diff.sh` 把 DIFF 清零（DIFF 清了，SSA 通常就不会冲突），
   再 `--server-side=true`；冲突时加 `--force-conflicts`（以 chart 为准）或回退到客户端模式重跑。
3. 接管完成、日常升级时再考虑切 SSA（见 [11-post-adoption-operations.md](11-post-adoption-operations.md) §2）。

---

## 7. 保真度自检清单（可勾选）

- [ ] chart 渲染的对象集合 == 线上对象集合（无多、无少）
- [ ] 每个对象的 name / namespace / kind / apiVersion 一致
- [ ] `spec.selector` 与线上完全一致
- [ ] chart 未硬编码 `clusterIP` / `nodePort` / PVC `volumeName`
- [ ] PVC 的 `storageClassName` / `accessModes` / `volumeMode` 一致
- [ ] 所有 ConfigMap 的 `data` 与线上**逐字节**一致
- [ ] 所有 Secret 的 `data` 与线上**逐字节**一致
- [ ] `managed-by` 标签打在对象上，**不是** Pod 模板上
- [ ] `scripts/helm-adopt-render-diff.sh` 输出：`DIFF=0 ADD=0 不可变冲突=0`（`KEEP-LIVE` / server-default 不算问题）
- [ ] `scripts/helm-adopt-take-ownership.sh` 的 server dry-run 通过（只代表归属校验过了）——**别拿 `--dry-run` 当字段级检查：它不打印 patch，也不查 SSA 冲突 / immutable**
- [ ] CRD 单独处理（`--skip-crds` 或手工 apply）
- [ ] 线上 `kubectl.kubernetes.io/last-applied-configuration` 的处理策略已确定

---

## 8. 下一步

- 完整流程 → [05-migration-runbook.md](05-migration-runbook.md)
- 验证配方（"怎么真看到接管会改什么"）→ [10-verification-recipes.md](10-verification-recipes.md)
- 方案对比 → [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
- 接管之后 → [11-post-adoption-operations.md](11-post-adoption-operations.md)
