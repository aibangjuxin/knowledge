# 11 —— 接管之后：清理、漂移、hook、回退与 uninstall 保护

> 接管命令返回 `STATUS: deployed` 只是开始。这一篇讲清 **接管完成后的 7 件事**：
> 清理旧痕迹、要不要切 SSA、被 `--no-hooks` 跳过的 hook 怎么补、回退到底怎么设计、
> uninstall 怎么不误删、怎么持续发现漂移、以及失败残留怎么收敛。
> 文中的行为均为实测（Helm 4.3.2 / 3.19.5 + kube-apiserver 1.38，见 [08](08-references.md) §3）。

---

## 1. 立刻要做的清理

### 1.1 `kubectl.kubernetes.io/last-applied-configuration` 还在

实测：接管后这个注解**仍然在对象上**（Helm 不删它）。它本身不致命，但它代表"旧的 `kubectl apply` 旁路还在"。

| 项 | 说明 |
|---|---|
| 风险 | 任何人再跑一次旧的 `kubectl apply -f old.yaml`，就会用旧的三方合并把字段改回去 → 和 Helm 拉锯（[07](07-risks-and-pitfalls.md) §3.3） |
| 清理 | `kubectl annotate <kind>/<name> -n <ns> kubectl.kubernetes.io/last-applied-configuration-`（对所有被接管对象做一遍） |
| 更重要的 | 删掉/禁用旧的 apply 入口（脚本、Jenkins job、Makefile target），收回"谁能写这批对象"的 RBAC（写权限只留给 CI 的 Helm 身份） |

> 清理注解只是"打扫卫生"；**堵住旁路**才是真正解决。两者都做。

### 1.2 看一遍 field manager（决定要不要 SSA、有没有第二方写者）

```bash
kubectl get deploy/app -n myapp-ns --show-managed-fields -o json \
  | yq -r '.metadata.managedFields[] | .manager + "  " + .operation'
```

- 出现 `argocd-*` / `flux` / `kustomize-controller` / 某个 Operator → **有第二方在写**：先解决"谁是唯一写者"（[06](06-alternatives-and-tradeoffs.md) §5、[07](07-risks-and-pitfalls.md) §3.3）。
- 只剩 `helm` + 历史的 `kubectl-*` → 正常（历史条目 harmless，会随下次写慢慢收敛）。

`scripts/helm-adopt-preflight.sh` 的 4b 步会自动汇总这些 manager。

---

## 2. 要不要从客户端模式切到 SSA（Helm 4）

**背景**：首次接管我们推荐显式 `--server-side=false`（[02](02-take-ownership.md) §6）。Helm 4 的 `--server-side` 默认 `auto` = **沿用上一次 release 记录的 apply 方式**，
所以接管之后如果不显式指定，日常 `helm upgrade` 会继续走客户端模式——这是稳定且可预期的。

| 想切 SSA 的理由 | 不想切的理由 |
|---|---|
| 字段归属清晰，和 `kubectl`（SSA）混用时不会互相覆盖 | 日常升级里"chart 删字段"的 prune 语义在两模式下都成立，切了不改变这一点 |
| 多人/多工具协作，需要字段级归属 | SSA 冲突会以硬错误出现，需要有人处理 `--force-conflicts` |
| 平台规范要求 SSA | 团队已经习惯客户端模式，风险更低 |

**切换步骤（Helm 4）**：

```bash
# 1) 先看 field manager 分布，确认没有第二个控制器（§1.2）
# 2) 先做一次字段级对比，DIFF 清零（docs/10 §2）
scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns
# 3) 显式切 SSA 升级一次（冲突时以 chart 为准）
helm upgrade myapp ./chart -n myapp-ns --server-side=true --force-conflicts
# 4) 之后可以继续显式写 --server-side=true，或依赖 auto 沿用上次方式
helm upgrade myapp ./chart -n myapp-ns
```

为什么第 3 步要 `--force-conflicts`：Helm 4 源码里从"客户端 apply"切到 SSA 时会调用
`upgradeClientSideFieldManager`（把旧的 client-side 字段归属迁到 SSA manager），过程中可能和别的 manager 撞同一字段。
实测：同一对象上 `helm`（Apply）与 `kubectl-client-side-apply`（Update）共存是正常的，值不同才会冲突。

**Helm 3 用户**：没有 SSA，这条跳过。

---

## 3. 被 `--no-hooks` 跳过的 hook 怎么办

### 3.1 为什么首次接管要 `--no-hooks`

首次接管走 install 路径 → 命中 **pre-install / post-install** hook；
这些脚本往往假设"这是第 N 次发布"，可能做数据迁移、清缓存、重启依赖——是接管里风险最高的部分（[07](07-risks-and-pitfalls.md) §1.5）。

### 3.2 接管后怎么知道自己漏了什么

```bash
# 列出 chart 里的 hook（名称 + 类型）
helm template myapp ./chart -n myapp-ns \
  | yq -r 'select(.metadata.annotations."helm.sh/hook" != null) | [.metadata.annotations."helm.sh/hook", .kind, .metadata.name] | @tsv'
```

`scripts/helm-adopt-preflight.sh` 第 5 步也会列出它们。

### 3.3 补跑的正确姿势

| hook 类型 | 接管时会不会跑 | 后续什么时候跑 | 建议 |
|---|---|---|---|
| `pre-install` / `post-install` | 会（所以 `--no-hooks` 跳过了） | 接管后再也不会自动跑（那是 install 生命周期） | 如果它是一次性初始化（建库、灌数据），**接管后手工执行一次并记录** |
| `pre-upgrade` / `post-upgrade` | 不会 | 下一次 `helm upgrade` 时 | 接管后的第一次正式 `helm upgrade` 就是它的验证窗口；确保它在"release 已存在"的上下文里是安全的 |
| `pre-delete` / `post-delete` | 不会 | `helm uninstall` 时 | 注意 `helm uninstall` 触发 hook 时会删 hook 资源；保险起见 `--no-hooks` 卸载 |
| `test`（`helm.sh/hook: test`） | 不会 | `helm test <release>` | 接管后可以跑一次 `helm test` 作为冒烟测试 |

> 实操建议：接管成功并 `verify` 通过后，做一次"带 hook 的正式 upgrade"（`helm upgrade myapp ./chart -n myapp-ns` 不带 `--no-hooks`），
> 观察 pre-upgrade / post-upgrade hook 是否正常——这也是 [05](05-migration-runbook.md) 阶段 7.1 的内容。

### 3.4 hook 资源的所有权

hook 资源（带 `helm.sh/hook` 注解的对象）**不在** release 的常规 manifest 里（`helm get manifest` 看不到它们），
它们的生命周期由 `helm.sh/hook-delete-policy`（`before-hook-creation` / `hook-succeeded` / `hook-failed`）控制；
不要指望 `helm uninstall` 一定会清掉它们，也不要要求它们带归属三件套。
`scripts/helm-adopt-verify.sh` 会把 hook 对象单独计数并跳过（输出里会看到 `跳过 hook 对象：...`）。

---

## 4. 回退设计：`helm rollback` 的边界与安全回退

### 4.1 `helm rollback` 能做什么、不能做什么

| 想回到 | `helm rollback` 行不行 | 说明 |
|---|---|---|
| 接管后的某个中间 revision | ✅ 行 | `helm rollback myapp <rev>` |
| **接管前**（kubectl 时代） | ❌ **不行** | revision 1 = 接管后的状态；接管前的状态从未进过 release 记录 |
| 接管失败、release 是 `failed` | 部分可以 | `helm rollback` 回到上一个 `deployed` 的 revision；若从没有过 deployed，只能修 chart 重跑或走安全回退 |

### 4.2 安全回退（推荐）：不删对象、不动 PVC、不中断 Pod

```bash
scripts/helm-adopt-rollback.sh -r myapp -n myapp-ns --backup-dir ./helm-adopt-backup-myapp-ns-xxxx        # 看计划
scripts/helm-adopt-rollback.sh -r myapp -n myapp-ns --backup-dir ./helm-adopt-backup-myapp-ns-xxxx --apply # 执行
```

它做三件事：

1. `kubectl apply -f <备份>/manifests` → 字段**原地**改回接管前（Deployment 只在模板变了时滚动，PVC 完全不动）；
2. 去掉这些对象上的归属三件套（`app.kubernetes.io/managed-by` label + `meta.helm.sh/release-name` / `release-namespace` annotation）；
3. 删除 release 记录 Secret（`kubectl delete secret -n <ns> -l owner=helm,name=<release>`）→ `helm list` 里不再有这个 release。

回退后：对象回到"无主"状态（和接管前一模一样地由 kubectl 管），可以重新走接管流程。

### 4.3 与"删对象 → uninstall → 重建"的老办法对比

| 维度 | 安全回退 | 老办法（`kubectl delete` → `helm uninstall` → `kubectl apply` 备份） |
|---|---|---|
| 数据卷（PVC） | **保留** | 被删 → 是否丢数据取决于 PV 的 `persistentVolumeClaimReuse`/reclaimPolicy，常见是 **Delete** |
| 业务中断 | 无（Pod 不动） | 有（对象被删再建） |
| Pod / ReplicaSet 历史 | 保留 | 重建 |
| 风险点 | 字段恢复不全（备份要完整） | 不可逆的数据丢失 |
| 何时用 | **默认** | 仅无状态、可重建资源（`--hard`，脚本会二次确认） |

> README 的约束写着"**数据卷不能丢；回退路径必须可执行**"——只有安全回退同时满足这两条。
> 老办法（之前版本 05 文档里的 R1–R3）会直接删 PVC，**与约束冲突**，已从 runbook 里替换掉。

### 4.4 回退前还要想到的

- 备份里没有、但 Helm 接管时**新建**的对象（chart 渲染了、线上原来没有）：`helm-adopt-rollback.sh` 会把它们列出来（步骤 2），回退后它们会变成孤儿——按需删除。
- `helm.sh/resource-policy: keep` 的对象：`helm uninstall` 也不会删它们；在安全回退里它们同样被保留（我们本来就不删对象）。

---

## 5. `helm uninstall` 的保护

接管之后，`helm uninstall myapp -n myapp-ns` = **删掉整套被管对象**（包括 PVC，除非有 keep 注解）。

### 5.1 先"演练"再真删

```bash
helm uninstall myapp -n myapp-ns --dry-run          # Helm 4 支持（Helm 3 也支持 --dry-run）
helm uninstall myapp -n myapp-ns --dry-run | grep -E 'Pvc|pvc|PersistentVolumeClaim'   # 看会不会删 PVC
```

### 5.2 该加 `helm.sh/resource-policy: keep` 的对象

| 资源 | 建议 | 理由 |
|---|---|---|
| PVC（StatefulSet 的 volumeClaimTemplates 生成的、或单独建的） | ✅ 写进模板加 keep 注解 | 数据是唯一真相；uninstall 误删不可逆 |
| 外部注入/外部创建的 Secret | ✅ keep，或不纳入 chart | 重建需要外部系统配合 |
| 外部 DNS / Ingress 外部资源 | 不纳入 chart，或 keep | 超出集群范围的副作用 |
| 普通 Deployment / Service / ConfigMap | 不需要 keep | 可重建 |

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data
  annotations:
    helm.sh/resource-policy: keep
```

> 关键点：**这个注解要在接管前/接管时就存在于 chart 模板里**（或至少在被管对象上）；
> 否则 `helm uninstall` 早于你想起它。`helm-adopt-preflight.sh` 第 5 步会列出哪些对象带 keep、并提醒"没有对象带 keep"。

### 5.3 其它 uninstall 细节

- `helm uninstall --keep-history`：删资源但保留 release 历史（保留取证能力）。
- Helm 4 的 `helm uninstall --cascade background|orphan|foreground`：`orphan` 只删最上层对象、留下 dependents（不等于"什么都不删"，别把它当保护开关）。
- `helm uninstall --no-hooks`：不执行 pre-delete / post-delete hook（卸载时更可控）。

---

## 6. 漂移检测与日常升级

### 6.1 一次性的：接管后立刻确认"线上 == 渲染结果"

```bash
scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns
#   DIFF=0 ADD=0  → ✅ 幂等（此时 live 已有归属标记，脚本会自动剥掉再比）
#   出现 DIFF     → 有人直改了线上（漂移）或 chart 变了
```

### 6.2 周期性的（放进 CI / 定时任务）

| 检查 | 命令 | 异常信号 |
|---|---|---|
| 漂移（render vs live） | `scripts/helm-adopt-render-diff.sh ... --report-only` | 出现 `DIFF` 或 `ADD` |
| release 健康 | `helm list -n <ns>`（Helm 4）/ `helm list -n <ns> -a`（Helm 3） | `failed` / `pending-*` |
| 归属被破坏 | `scripts/helm-adopt-verify.sh ... --skip-idempotency` | 三件套不全 / 对象消失 |
| 有人还在 kubectl 直改 | `kubectl get ... --show-managed-fields -o json` | 出现新的 manager |

### 6.3 日常改 chart 的流程

```
改 chart / values → scripts/helm-adopt-render-diff.sh（此时它是"线上 vs 新渲染"的差异报告）
  → 差异是你想要的 → helm upgrade myapp ./chart -n myapp-ns（Helm 4 可显式 --server-side=false 保持客户端模式）
  → 不想要的差异（比如 chart 删了字段 → 线上会被 prune）→ 修 chart
```

### 6.4 HPA / 自动扩缩与 chart 的 `replicas`

- chart 里写了 `replicas: N` 而线上有 HPA 在调副本数 → 接管时 `DIFF spec.replicas` 会把线上的值改回 N；之后每次 `helm upgrade` 也可能把 HPA 的结果打回去。
- 处理方式：二选一（chart 不写 `replicas`，或不用 HPA）；`render-diff` 会把这一条列出来，别忽略 `DIFF`。

---

## 7. 失败残留与"重新接管"

### 7.1 `failed` 的 release 不可怕

实测（Helm 4，默认 SSA 撞 conflict）：

```
revision 1  failed     conflict occurred while applying object adopt-ssa/app ...: Apply failed with 1 conflict ... .spec.replicas
revision 2  deployed   （加 --force-conflicts 重跑同一命令之后）
```

规律：

1. 失败时**已经处理过的对象已带 Helm 归属标记**（部分接管是真实存在的中间态），release 记录为 `failed`；
2. 之后 `helm upgrade --install` 不再走 install 路径，而是走 **upgrade 路径**（`helm history` 能看到那条 failed）；
3. **修好问题（chart / 加 `--force-conflicts` / `--server-side=false`）后，同一条命令重跑即可收敛**（幂等）。

### 7.2 想彻底重来

```bash
# 回到"无主"状态 → 再重新接管（不删对象）
scripts/helm-adopt-rollback.sh -r myapp -n myapp-ns --backup-dir ./helm-adopt-backup-xxx --apply
scripts/helm-adopt-take-ownership.sh -r myapp -c ./chart -n myapp-ns --backup-dir ./helm-adopt-backup-xxx --apply
```

### 7.3 接管后对象又被删了

`helm upgrade` 会把它建回来（chart 仍是模板来源）；但数据型资源（PVC）若被删且 PV reclaimPolicy=Delete，**数据回不来**——这就是 §5.2 要加 keep 的原因。

---

## 8. 一页检查表（接管后）

- [ ] `helm list -n <ns>`：release `deployed`，`helm history` 有 revision 1
- [ ] `scripts/helm-adopt-verify.sh --backup-dir`：通过；与备份的差异就只有归属标记
- [ ] `scripts/helm-adopt-render-diff.sh`：`DIFF=0 ADD=0`
- [ ] `kubectl.kubernetes.io/last-applied-configuration` 已清理；旧的 apply 入口已删
- [ ] field manager 里没有第二个控制器（Argo CD / Flux / 其它）
- [ ] PVC 等不可重建对象已带 `helm.sh/resource-policy: keep`
- [ ] `helm uninstall --dry-run` 的输出已审阅（不会误删数据）
- [ ] chart 里的 hook 已分类（哪些要手工补跑一次、哪些靠下次 upgrade 验）
- [ ] 回退预案（`helm-adopt-rollback.sh` + 备份目录）已归档、演练过
- [ ] 决定是否切 SSA（Helm 4）并记录（§2）

---

## 9. 相关文档

- [02-take-ownership.md](02-take-ownership.md)（主方案与版本差异）
- [04-chart-fidelity.md](04-chart-fidelity.md)（保真度）
- [05-migration-runbook.md](05-migration-runbook.md)（端到端流程）
- [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)（风险清单）
- [10-verification-recipes.md](10-verification-recipes.md)（验证配方）
- [scripts/README.md](../scripts/README.md)（`verify.sh` / `rollback.sh` / `render-diff.sh` …）
