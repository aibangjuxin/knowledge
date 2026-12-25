# 04 —— Chart 保真度：接管能否"平滑"的真正决定因素

> **这是整套方案里最重要的一篇。**
> `--take-ownership` 只是"允许接管"；**接管时会不会改动线上对象，取决于 chart 与线上的差异有多小**。
> chart 不保真 → 接管会静默改配置、删字段、甚至撞不可变字段而失败。

---

## 1. 为什么"接管"必然带来一次 diff

Helm 的 upgrade 流程本质是：

```
原始 manifest (旧)  +  新 manifest (chart 渲染)  +  线上 live 对象
        └────── 三方合并 (three-way merge) ──────┘
```

**接管场景下，"原始 manifest"是不存在的**。此时 Helm 的基准退化成两种可能：

| 场景 | 基准 | 后果 |
|---|---|---|
| 客户端模式（默认，`--server-side=false`） | 用 live 对象做 base，做 **strategic merge patch** | live 有、chart 没有的字段**会被删除**（prune） |
| 服务端模式（`--server-side=true`） | 走 **Server-Side Apply** | SSA 按字段归属算 diff，不认识的字段**保留**（前提是没有字段冲突） |

**结论**：

1. **客户端模式下，chart 必须是"线上现状的完整描述"**，否则会掉字段。
2. **服务端模式下，chart 可以只是"最小描述"**，但会撞上 SSA 字段归属冲突（见 §6）。
3. **第一次接管建议客户端模式**（Helm 4 的 `--server-side=auto` 在没有历史 release 时默认就是它），
   因为它的 diff 最透明：patch 里出现什么，就改什么。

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

**目标：这个 diff 为空。**

> **`helm template` 默认不会渲染 CRD**，也不会带 `hooks`（除非 `--include-crds`）。
> 对比时要一并处理：`helm template --include-crds`。

### 步骤 4：用 server dry-run 看真实 patch

```bash
helm upgrade <release> <chart-dir> --install --take-ownership \
  -n <ns> --dry-run=server --debug 2>&1 | grep -A200 "PATCH"
```

**看到 patch 里只有归属标记的变化 = 保真度达标。**
看到 patch 里出现业务字段 = 回到步骤 3 修 chart。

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
| CRD 装在哪 | `crds/` 目录（Helm 4）→ **只在 install 时创建，upgrade 不更新** |
| upgrade 想更新 CRD | `--skip-crds`（默认跳过已有 CRD）→ 需要手工 `kubectl apply` 或 `kubectl replace` CRD |
| CR 会不会被接管 | 会被，CR 属于普通对象，Helm 会按 chart 渲染的 CR 更新 |
| CRD 版本升级 | `spec.versions` 变更是允许的，但 `storage: true` 的版本一旦被使用就不能删 |

```bash
# 接管后单独更新 CRD（不走 helm）
kubectl apply -f crds/<crd>.yaml
```

---

## 6. 服务端模式（SSA） vs 客户端模式

| 维度 | 客户端模式 `--server-side=false` | 服务端模式 `--server-side=true` |
|---|---|---|
| diff 语义 | 三方合并（strategic merge patch），会 **prune** 掉 chart 里没有的字段 | SSA 按**字段归属**算 diff，未知字段保留 |
| 首次接管友好度 | ⚠️ chart 必须完整，否则掉字段 | ✅ chart 可以最小化 |
| 冲突 | 无冲突概念（直接覆盖） | 有字段归属冲突，报 `the server reported a conflict` |
| 解决冲突 | —— | `--force-conflicts`（Helm 4）/ 换客户端模式 |
| 跨工具共存 | 与 kubectl apply 混用容易互相删字段 | 更安全（有归属管理） |
| 推荐用于首次接管 | ✅ **是** | ⚠️ 需先清冲突 |

**关于 SSA 冲突**：如果线上对象之前被 `kubectl apply`（客户端）管理过，
它的字段归属于 `kubectl-client` 这个 field manager；
Helm 用 SSA 时会声称同名字段的所有权 → 冲突。

```bash
# 查看字段归属
kubectl get deploy/<name> -n <ns> -o yaml | yq '.metadata.managedFields[] | {manager: .manager, operation: .operation}'
```

**处理顺序**：

1. 先试客户端模式接管（`--server-side=false`），最稳。
2. 若必须用 SSA：接管前先清掉客户端标记，或直接用 `--force-conflicts`。
3. 接管完成后再切换到 SSA 模式。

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
- [ ] `helm template` 与线上 YAML 的 diff（过滤集群生成字段后）**为空**
- [ ] `helm upgrade --dry-run=server --debug` 的 patch **只含归属标记**
- [ ] CRD 单独处理（`--skip-crds` 或手工 apply）
- [ ] 线上 `kubectl.kubernetes.io/last-applied-configuration` 的处理策略已确定

---

## 8. 下一步

- 完整流程 → [05-migration-runbook.md](05-migration-runbook.md)
- 方案对比 → [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
