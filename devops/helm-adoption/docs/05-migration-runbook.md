# 05 —— 迁移 Runbook：从 kubectl apply 到 Helm

> **一条可执行的完整路径**。假设目标：把命名空间 `myapp-ns` 里由 `kubectl apply` 部署的应用，
> 迁移为由 Helm release `myapp` 管理。

---

## 阶段 0 —— 准备（不需要动集群）

| 步骤 | 动作 | 产出 |
|---|---|---|
| 0.1 | 确认 Helm 版本 | `helm version` ≥ 3.17 → 用 [02](02-take-ownership.md)；否则 [03](03-ownership-metadata-manual-adoption.md) |
| 0.2 | 确认命名空间归属 | 这个 ns 是不是只服务于这一个应用？有没有别的团队的东西混在里面？ |
| 0.3 | 确认没有第二个控制器 | Argo CD / Flux / kustomize / Jenkins 直 apply —— 有的话先决定谁接管 |
| 0.4 | 盘点清单 | 列出所有要纳管的对象（见阶段 1） |
| 0.5 | 写 chart | 从线上 YAML 反推 chart（见 [04](04-chart-fidelity.md) §3） |
| 0.6 | 走代码评审 | chart 进 Git，PR 评审——**这一步不能省** |

---

## 阶段 1 —— 盘点（只读）

```bash
NS=myapp-ns
RELEASE=myapp

# 1.1 命名空间里有什么（全量）
kubectl get all -n "$NS"
kubectl get cm,secret,ingress,pvc,sa,role,rolebinding,serviceaccount -n "$NS" -o name

# 1.2 有没有 Helm release 残留（Helm 4 默认列出所有状态、没有 -a；Helm 3 需要 -a）
helm list -n "$NS"

# 1.3 有没有别的 release 的对象混进来
kubectl get deploy,svc,cm -n "$NS" -o jsonpath='{range .items[*]}{.kind}{"/"}{.metadata.name}{"\t"}{.metadata.annotations.meta\.helm\.sh/release-name}{"\n"}{end}'

# 1.4 谁在管这些对象（SSA 字段归属）
kubectl get deploy -n "$NS" -o yaml | yq '.metadata.managedFields[] | {manager: .manager, operation: .operation}'
```

**产出**：一份明确的"纳管清单"（对象类型 + 名字）和"不纳管清单"。

---

## 阶段 2 —— 备份

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p "backup-$TS"

# 2.1 全量 YAML
kubectl get all -n "$NS" -o yaml > "backup-$TS/all.yaml"
kubectl get cm,secret,ingress,pvc,sa -n "$NS" -o yaml > "backup-$TS/misc.yaml"

# 2.2 CRD + CR
kubectl get crd -o yaml > "backup-$TS/crd.yaml"
kubectl get <crd-plural> -n "$NS" -o yaml > "backup-$TS/cr.yaml"

# 2.3 单独导出 ConfigMap / Secret 的真实内容（最重要）
for cm in $(kubectl get cm -n "$NS" -o name); do
  kubectl get "$cm" -n "$NS" -o jsonpath="{.data}" > "backup-$TS/$(echo "$cm" | tr / -).json"
done
for sec in $(kubectl get secret -n "$NS" -o name); do
  kubectl get "$sec" -n "$NS" -o jsonpath="{.data}" > "backup-$TS/$(echo "$sec" | tr / -).b64.json"
done

# 2.4 PVC 状态
kubectl get pvc -n "$NS" -o yaml > "backup-$TS/pvc.yaml"

echo "备份目录：backup-$TS"
```

> **2.3 是最关键的一步**：ConfigMap / Secret 的内容会被 chart 覆盖，
> 备份是唯一的"内容真相"来源。恢复时要靠它。

---

## 阶段 3 —— Chart 保真度核对（只读，可反复做）

```bash
# 字段级对比：DIFF（chart 会覆盖线上）/ ADD（chart 会新增）/ KEEP-LIVE（线上独有，保留）/ IMMUTABLE（不可变冲突）
scripts/helm-adopt-render-diff.sh -r "$RELEASE" -c ./chart -n "$NS" --out "./fidelity-$TS"

# 也可以拿阶段 2 的备份离线跑（不连集群）
scripts/helm-adopt-render-diff.sh -r "$RELEASE" -c ./chart -n "$NS" --live-dir "backup-$TS/manifests"
```

**判据：`DIFF=0 ADD=0 不可变冲突=0`**（`KEEP-LIVE`、server-default 噪声不算问题）——
不达标就回去改 chart / values（[04](04-chart-fidelity.md) §3），直到清零才进阶段 4。

> 为什么不用 `helm upgrade --dry-run=server` 做这一步：Helm 的 dry-run **不打印字段级 patch**，
> 它只校验归属 / 冲突、并打印 `COMPUTED VALUES` / `HOOKS` / `MANIFEST`（见 [10](10-verification-recipes.md)）。

---

## 阶段 4 —— Dry-run（只读，可访问集群）

```bash
helm upgrade "$RELEASE" ./chart \
  --install \
  --take-ownership \
  -n "$NS" \
  --server-side=false \     # ← Helm 4 必加（默认 SSA 会因线上值不同而报 conflict）；Helm 3 没有这个标志，删掉本行
  --dry-run=server \
  --no-hooks \
  --debug 2>&1 | tee dryrun-server.log
```

**dry-run 只验"校验过不过"**（它不打印 patch 明细）：

| 看什么 | 期望 |
|---|---|
| 退出码 / 报错 | 无 ownership 报错（⚠️ dry-run **不查** SSA 冲突与 `field is immutable`——实测这两类错误 dry-run 都 exit 0；它们靠阶段 3 的 `render-diff` 的 `IMMUTABLE` 项和真 apply 暴露） |
| `COMPUTED VALUES` | values 正确（尤其 ConfigMap 内容） |
| `HOOKS:` | 为空（用了 `--no-hooks`） |
| `MANIFEST:` | 对象集合与阶段 3 一致（这份 MANIFEST 已含 Helm 注入的归属标记） |

> 想用服务端校验抓不可变字段冲突：`helm template "$RELEASE" ./chart -n "$NS" | kubectl diff -f -`（实测会报 `field is immutable` 并 exit 2）。

字段级差异在阶段 3 的 `render-diff` 里已经看过；想再用"线上视角"复核一遍：

```bash
helm template "$RELEASE" ./chart -n "$NS" | kubectl diff -f - --server-side=false
```

---

## 阶段 5 —— 接管（唯一一次写操作）

```bash
scripts/helm-adopt-take-ownership.sh \
  -r "$RELEASE" -c ./chart -n "$NS" \
  --backup-dir "backup-$TS" --apply

# 等价的手工命令（Helm 4）：
helm upgrade "$RELEASE" ./chart \
  --install \
  --take-ownership \
  -n "$NS" \
  --history-max 20 \
  --timeout 10m \
  --no-hooks \
  --server-side=false        # ← Helm 4 必加；Helm 3 没有这个标志，删掉本行（Helm 3 也不需要写 --wait=false）
```

- **Helm 4**：`--wait` 默认 `hookOnly`（不等资源就绪），不用写 `--wait=false`（已弃用，等价 hookOnly）。
  想"接管后等资源 Ready"再加 `--wait`（= `watcher`）。
- **Helm 3**：`--wait` 默认就是关的。
- 若报 conflict（Helm 4 默认 SSA 且 chart 值与线上不同）：加 `--force-conflicts`，或加 `--server-side=false` 重跑。

**接管窗口内不要做别的事**（不要同时跑 kubectl apply、不要让 Argo CD reconcile）。

---

## 阶段 6 —— 验证

```bash
# 6.1 release 记录建立
helm list -n "$NS"
helm history "$RELEASE" -n "$NS"     # revision 1 = deployed

# 6.2 归属标记写入
kubectl get deploy -n "$NS" -o jsonpath='{range .items[*]}{.metadata.name}{" -> "}{.metadata.labels.app\.kubernetes\.io/managed-by}{"\n"}{end}'

# 6.3 业务无影响
kubectl rollout status deploy/<name> -n "$NS"
kubectl get pods -n "$NS"

# 6.4 除标记外无改动（与阶段 2 备份对比）
kubectl get all -n "$NS" -o yaml > after.yaml
diff <(grep -vE "meta\.helm\.sh|managed-by|last-applied-configuration|resourceVersion|uid|creationTimestamp|generation|managedFields" "backup-$TS/all.yaml") \
     <(grep -vE "meta\.helm\.sh|managed-by|last-applied-configuration|resourceVersion|uid|creationTimestamp|generation|managedFields" after.yaml)

# 6.5 幂等性（不要用 dry-run 的 PATCH —— Helm 不打印）
scripts/helm-adopt-render-diff.sh -r "$RELEASE" -c ./chart -n "$NS"     # 期望：DIFF=0 ADD=0

# 6.6 一次性验收（含与接管前备份的逐字段对比 + 归属三件套 + release 记录）
scripts/helm-adopt-verify.sh -r "$RELEASE" -c ./chart -n "$NS" --backup-dir "backup-$TS"
```

---

## 阶段 7 —— 收尾

| 步骤 | 动作 |
|---|---|
| 7.1 | 跑一次带 hook 的正式 upgrade（`helm upgrade "$RELEASE" ./chart -n "$NS"`），确认 hook 在正常上下文里工作 |
| 7.2 | 把 chart 接入 CI / Argo CD / Flux，从此**只有** Helm 能改这些资源 |
| 7.3 | 删除旧的 apply 脚本 / Jenkins job / Makefile target，堵住旁路 |
| 7.4 | 更新 runbook / 值班手册：现在这些资源的唯一入口是 Helm |
| 7.5 | 观察一个业务周期（日志、指标、告警） |
| 7.6 | 归档阶段 2 的备份（**保留至少一个业务周期**） |

---

## 回退预案

任一阶段出问题，用**安全回退**（不删业务对象、不动 PVC、不中断 Pod）：

```bash
# 先看计划（只读）
scripts/helm-adopt-rollback.sh -r "$RELEASE" -n "$NS" --backup-dir "backup-$TS"

# 执行：
#   1) kubectl apply 备份 manifests/        → 字段原地改回接管前
#   2) 去掉对象上的 Helm 归属三件套
#   3) 删除 release 记录 Secret（owner=helm,name=$RELEASE）
scripts/helm-adopt-rollback.sh -r "$RELEASE" -n "$NS" --backup-dir "backup-$TS" --apply
```

手工等价操作：

```bash
kubectl apply -f "backup-$TS/manifests/"
for obj in $(kubectl get deploy,svc,cm,secret,sa,pvc -n "$NS" -o name); do
  kubectl label "$obj" -n "$NS" app.kubernetes.io/managed-by- --overwrite
  kubectl annotate "$obj" -n "$NS" meta.helm.sh/release-name- meta.helm.sh/release-namespace- --overwrite
done
kubectl delete secret -n "$NS" -l "owner=helm,name=$RELEASE"
```

> ⚠️ **不要用"`kubectl delete` 对象 → `helm uninstall` → `kubectl apply` 备份"的老顺序**：
> 那会删掉 PVC / StatefulSet（**数据丢失 + 业务中断**）。它只在"无状态、可重建"的资源上作为最后手段
> （`scripts/helm-adopt-rollback.sh --hard`，会二次确认）。原因与对比见 [11](11-post-adoption-operations.md) §4。

---

## 验收清单

- [ ] `helm list` 里能看到 release，状态 `deployed`
- [ ] `helm history` 有 revision 1
- [ ] 所有纳管对象带 `app.kubernetes.io/managed-by: Helm`
- [ ] 所有纳管对象带 `meta.helm.sh/release-name` / `release-namespace`
- [ ] 旧的 `kubectl.kubernetes.io/last-applied-configuration` 注解已清理（或已确认无影响，见 11 §1）
- [ ] `scripts/helm-adopt-render-diff.sh`：DIFF=0 ADD=0（KEEP-LIVE 不算问题）
- [ ] `scripts/helm-adopt-verify.sh --backup-dir`：通过（除归属标记外无改动）
- [ ] 业务健康检查通过（HTTP 200 / Pod Ready / 指标正常）
- [ ] 二次渲染无实质变更（幂等：re-render 后无 DIFF/ADD）
- [ ] 旧的 apply 旁路已删除
- [ ] chart 已进 Git 并有 review 记录
- [ ] 回退预案已评审、备份已归档

---

## 相关文档

- 原理与报错 → [01-scenario-and-error-model.md](01-scenario-and-error-model.md)
- 主方案命令 → [02-take-ownership.md](02-take-ownership.md)
- 老版本方案 → [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)
- Chart 保真度 → [04-chart-fidelity.md](04-chart-fidelity.md)
- 验证配方 → [10-verification-recipes.md](10-verification-recipes.md)
- 方案对比 → [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
- 接管之后 → [11-post-adoption-operations.md](11-post-adoption-operations.md)
- 配套脚本 → [scripts/README.md](../scripts/README.md)
