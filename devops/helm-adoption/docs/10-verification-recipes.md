# 10 —— 验证配方：怎么真看到"接管会改什么"

> **一句话结论**：**别指望 Helm 的 `--dry-run` 告诉你字段级差异**——它不打印 patch，也不查 SSA 冲突 / 不可变字段。
> 字段级证据只能自己算：**接管前**比"chart 渲染 vs 线上"；**接管后**比"当前线上 vs 接管前备份"。
> 这套对比已经封装成 `scripts/helm-adopt-render-diff.sh` 与 `scripts/helm-adopt-verify.sh`，本文讲清它们背后的原理与手写配方。

---

## 1. 先把"每个手段到底能看出什么"说清楚

实测环境：Helm v4.3.2 / v3.19.5 + kube-apiserver v1.38.0（详见 [08](08-references.md) §3）。

| 手段 | 访问集群 | 能看到 | **看不到** |
|---|---|---|---|
| `helm template` | 否 | 渲染结果 | 线上现状；**不含** Helm 自动注入的归属标记 |
| `helm upgrade --dry-run=client` | 否 | 同 `helm template`（加 `COMPUTED VALUES`/`HOOKS` 包装） | 线上现状、归属校验结果 |
| `helm upgrade --dry-run=server --debug` | 是（只读） | ① 归属校验会不会过（对象已存在且没标记 → 报 ownership 错） ② `MANIFEST:` = 将要提交的完整对象（**已含** `managed-by` / `meta.helm.sh/*`） | ① **字段级 patch 明细（Helm 不打）** ② **SSA 冲突** ③ **`field is immutable`** |
| `kubectl diff -f rendered.yaml` | 是（只读，服务端 dry-run） | 逐字段统一 diff；**能抓 `field is immutable`**（exit 2） | Helm 自动注入的归属标记（除非你自己加进模板）；不模拟 Helm 的三方合并 |
| `scripts/helm-adopt-render-diff.sh` | 是（只读；或 `--live-dir` 离线） | `DIFF` / `ADD` / `KEEP-LIVE` / `IMMUTABLE` 四类分类清单 | 实际 apply 时的 SSA 冲突（那要看 field manager，见 §5） |
| 接管后：`scripts/helm-adopt-verify.sh --backup-dir` | 是（只读） | "当前线上 vs 接管前备份"的逐字段差异 + 归属三件套 + release 记录 | —— |
| `kubectl get ... --show-managed-fields -o json` | 是（只读） | 每个字段归哪个 field manager 管（判断"要不要 SSA / 会不会冲突"） | 直接的接管影响结论 |

> **为什么 `--dry-run=server` 什么都没校验就 exit 0**：源码里 install 路径的 dry-run 在
> "归属校验（`requireAdoption` / `existingResourceConflict`）"之后、真正 `KubeClient.Update`（算 patch / 做 SSA）之前就返回了
> （`pkg/action/install.go`：`if isDryRun(i.DryRunStrategy) { rel.Info.Description = "Dry run complete"; return rel, nil }`）。
> 实测：线上 `replicas: 2` 而 chart 写 1 → dry-run `exit 0`，真 apply 报 conflict；
> 用 selector 不一致的 chart → dry-run `exit 0`，真 apply 报 `field is immutable`。

---

## 2. 配方 A（主力）：接管前 · 字段级保真度对比

**要回答的问题**：接管时 chart 会覆盖线上哪些字段？会新增哪些？线上独有字段有哪些？有没有不可变字段冲突？

### 一键版

```bash
scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns --out ./fidelity-check
# 离线（用接管前备份当"线上"）：
scripts/helm-adopt-render-diff.sh -r myapp -c ./chart -n myapp-ns --live-dir ./backup-xxx/manifests
```

输出约定（判据就一句话：**`DIFF=0 ADD=0 IMMUTABLE=0`**）：

| 分类 | 含义 | 接管时会怎样 | 要做什么 |
|---|---|---|---|
| `DIFF` | chart 写了、线上是别的值 | **chart 值覆盖线上**（客户端模式静默；SSA 模式报 conflict，除非 `--force-conflicts`） | 逐条确认：改 chart 对齐线上（保真），或明确接受这次变更 |
| `ADD` | chart 写了、线上没有 | 被加上 | 同上 |
| `IMMUTABLE` | `selector` / `clusterIP` / PVC 规格 / STS `serviceName` … 不同 | `field is immutable`，**接管直接失败** | 必须修 chart（[04](04-chart-fidelity.md) §2.2） |
| `KEEP-LIVE` | 线上有、chart 没写 | **保留**（接管不 prune） | 一般不用管；清单里有你希望由 chart 管的字段 → 补进 chart |
| server-default | 集群默认值噪声（`strategy`、`terminationGracePeriodSeconds`、`protocol: TCP` …） | 无关 | 默认忽略；`--no-ignore-defaults` 可看全量 |

### 手写版（理解原理用）

思路：把两边都"归一化 → 扁平化成 `path = value` 行 → 按 key 做集合比较"。

```bash
# 1) 渲染
helm template myapp ./chart -n myapp-ns --include-crds > rendered.yaml
# 2) 取线上（按渲染出的对象逐个取，或一次性 kubectl get deploy,svc,cm,... -o yaml）
kubectl get deploy/app -n myapp-ns -o yaml > live-deploy.yaml

# 3) 归一化 + 扁平化（yq v4 的 props 输出：每个叶子一行 "path = value"）
NORM='del(.metadata.creationTimestamp, .metadata.uid, .metadata.resourceVersion, .metadata.generation, .metadata.managedFields, .status)
 | del(.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
 | del(.metadata.labels."app.kubernetes.io/managed-by")
 | del(.metadata.annotations."meta.helm.sh/release-name", .metadata.annotations."meta.helm.sh/release-namespace")
 | del(.spec.clusterIP, .spec.clusterIPs)
 | del(.spec.ports[].nodePort)'
yq -o=props "$NORM" rendered.yaml | grep -v '^#' | sort > chart.props
yq -o=props "$NORM" live-deploy.yaml | grep -v '^#' | sort > live.props

# 4) 比较：chart 有、live 没有 = ADD；两边都有但值不同 = DIFF（chart 赢）；live 有、chart 没有 = KEEP-LIVE
diff chart.props live.props
```

**为什么要删这些字段**：它们是集群生成的（`uid` / `resourceVersion` / `managedFields` / `creationTimestamp` / `status` / `clusterIP(s)` / 服务端分配的 `nodePort`），
或与"接管会改什么"无关的（`last-applied-configuration` 注解、Helm 自己的归属标记）。
Deployment 还有一批默认值（`strategy`、`revisionHistoryLimit`、`progressDeadlineSeconds`、`terminationGracePeriodSeconds`、`dnsPolicy` …）属于 `KEEP-LIVE` 噪声，脚本默认把它们归到"server-default 已忽略"。

> 注意 `helm template` 的输出**没有**归属标记（那是 install/upgrade 时才注入的），
> 所以做对比时两边都先剥掉 `managed-by` / `meta.helm.sh/*`，否则 chart 侧没标记、live 侧有标记（接管过的话）会造成误报。

---

## 3. 配方 B：服务端视角 · `kubectl diff`

**要回答的问题**：服务端看完以后，"如果现在 apply 这份渲染结果，会变成什么样？"以及"会不会被不可变字段卡住？"

```bash
helm template myapp ./chart -n myapp-ns | kubectl diff -f - --server-side=false
```

| 退出码 | 含义 | 怎么读 |
|---|---|---|
| 0 | 无差异 | 线上与渲染结果一致（**不太可能**：至少 Deployment 会有默认字段） |
| 1 | 有差异 | 输出统一 diff：`-` 线上、`+` 应用后；逐条看是不是你想要的 |
| ≥2 | 服务端报错 | 常见是 `field is immutable` / `is invalid` → **不能接管，先修 chart** |

实测抓不可变冲突的样子：

```
The Deployment "app" is invalid: spec.selector: Invalid value: {"matchLabels":{"app2":"app"}}: field is immutable
```

局限：`kubectl diff` 不知道 Helm 的三方合并规则，也**不注入** Helm 归属标记；它的 field manager 是 `kubectl-client-side-apply`，
所以它适合看"服务端语义层面的差异 + 不可变校验"，不替代配方 A。

---

## 4. 配方 C：接管后 · 与接管前备份对比

**要回答的问题**：接管后，"除了归属标记，还有没有别的改动？"（这是 [05](05-migration-runbook.md) 阶段 6.4 的自动化）

```bash
scripts/helm-adopt-verify.sh -r myapp -c ./chart -n myapp-ns --backup-dir ./helm-adopt-backup-myapp-ns-xxxx
```

它做五件事：

1. `helm list` / `helm history`：release 存在、状态 `deployed`、有 revision 1；
2. 逐个 chart 渲染对象：存在，且归属三件套（`app.kubernetes.io/managed-by=Helm`、`meta.helm.sh/release-name`、`meta.helm.sh/release-namespace`）正确；
3. `helm get manifest`（release 记录里的）vs `helm template`（当前渲染）：一致 → 没人偷改 chart；
4. 逐个备份对象 vs 当前线上（剥掉归属标记/集群字段后逐字段比较）：列出改动 / 被去掉 / 新增；
5. 幂等：`helm upgrade --dry-run=server` 仍能过（这只说明归属/渲染没问题，不是"没改动"的判据）。

第 4 步的输出对应关系：

| 输出 | 含义 | 期望 |
|---|---|---|
| `改动  spec.replicas : 备份=2  现在=1` | 接管时被 chart 覆盖了 | 必须是你预期的（对应配方 A 里看过的 DIFF） |
| `被去掉 <key>` | 线上字段没了 | ⚠️ 不该出现（接管不删字段）—— 出现了要查是不是别的东西删的 |
| `新增  <key> = <v>` | 接管新增的字段（chart 里写的） | 对应配方 A 里看过的 ADD |
| 与备份一致 | 只有归属标记变了 | ✅ |

---

## 5. 配方 D：看 field manager（判断 SSA 会不会冲突）

**要回答的问题**：线上字段都是谁在管？用 SSA 接管会不会 conflict？

```bash
# kubectl get -o yaml 默认不返回 managedFields！要加 --show-managed-fields
kubectl get deploy/app -n myapp-ns --show-managed-fields -o json \
  | yq -r '.metadata.managedFields[] | [.manager, .operation, (.fieldsV1 | keys | join(","))] | @tsv'
```

实测看到的典型 manager：

| manager | 来源 | 接管时的影响 |
|---|---|---|
| `kubectl-client-side-apply` | `kubectl apply` | 它持有的字段若与 chart 值不同 → SSA 接管会 conflict |
| `kubectl-patch` / `kubectl-label` / `kubectl-annotate` / `kubectl-scale` | 手工 `kubectl patch/label/annotate/scale` | 同上（实测报错里点名的就是 `kubectl-patch`） |
| `helm` | Helm 4 的 SSA apply | 接管后立刻出现 |
| `Helm` | Helm 3/4 客户端模式下产生的条目 | 接管后出现 |

> 结论：**值相同不冲突，值不同才冲突**（实测：线上 replicas=1 与 chart 一致时，SSA 接管不报错；改成 2 后报 conflict）。
> 所以配方 A 的 `DIFF` 清零之后，SSA 接管通常也不会冲突。

---

## 6. 常见的"假警报"与"漏报"

| 现象 | 是问题吗 | 原因 |
|---|---|---|
| live 侧多出 `spec.strategy`、`spec.revisionHistoryLimit`、`terminationGracePeriodSeconds`、`dnsPolicy`、`protocol: TCP` … | 否 | 集群默认值，`KEEP-LIVE` / server-default |
| live 侧有 `kubectl.kubernetes.io/last-applied-configuration` | 否（但建议清理） | kubectl apply 留下的；Helm 不管它（见 [11](11-post-adoption-operations.md) §1） |
| `helm template` 的输出里没有 `app.kubernetes.io/managed-by` | 否 | 归属标记是 install/upgrade 时才注入的；不要拿 `helm template` 当"接管后的清单" |
| `helm upgrade --dry-run=server` exit 0，但真 apply 报 conflict / immutable | **是** | dry-run 不查这两类（本文 §1） |
| `helm list -a` 报 `unknown shorthand flag: 'a'` | 不是 bug | Helm 4 没有 `-a`，默认就列所有状态（Helm 3 才要 `-a`） |
| `--wait=false` 打 deprecation 警告 | 否 | Helm 4 的 `--wait` 是策略字符串；`hookOnly` 本来就是默认，直接不写 |

---

## 7. 推荐执行顺序（把配方串起来）

```
backup（helm-adopt-backup.sh）
   │
   ▼
render-diff（配方 A）── DIFF/ADD/IMMUTABLE 清零？──否──► 改 chart / values，回到 A
   │ 是
   ▼
kubectl diff（配方 B）── exit ≥2（immutable）？──是──► 修 chart，回到 A
   │ 否（exit 0/1）
   ▼
dry-run=server（只验归属）── 失败？──► 按报错处理（归属 / release 名）
   │ 通过
   ▼
接管 --apply（Helm 4 加 --server-side=false）
   │
   ▼
verify --backup-dir（配方 C）── 备份对比只剩归属标记？──否──► 回退（rollback.sh）或修 chart
   │ 是
   ▼
看 field manager（配方 D）→ 决定后续是否切 SSA / 清理 last-applied / 收口 kubectl
```

---

## 8. 相关文档

- [04-chart-fidelity.md](04-chart-fidelity.md)（保真度是什么、怎么修 chart）
- [05-migration-runbook.md](05-migration-runbook.md)（把本配方放进端到端流程）
- [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)（漏报的后果清单）
- [11-post-adoption-operations.md](11-post-adoption-operations.md)（接管之后）
- [scripts/README.md](../scripts/README.md)（配方 A/C 的脚本实现）
