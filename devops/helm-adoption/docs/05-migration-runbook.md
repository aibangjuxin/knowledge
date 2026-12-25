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

# 1.2 有没有 Helm release 残留
helm list -n "$NS" -a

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

## 阶段 3 —— Chart 保真度核对（离线，可反复做）

```bash
# 3.1 渲染
helm template "$RELEASE" ./chart -n "$NS" > rendered.yaml

# 3.2 与线上逐字段对比（用 [04](04-chart-fidelity.md) §3 的 yq 过滤脚本）
#     目标：diff 为空

# 3.3 对象集合对比
diff <(kubectl get all -n "$NS" -o jsonpath='{range .items[*]}{.kind}{"/"}{.metadata.name}{"\n"}{end}' | sort) \
     <(yq 'select(.kind != null) | .kind + "/" + .metadata.name' rendered.yaml | sort)
```

**必须为空才能进入阶段 4。**

---

## 阶段 4 —— Dry-run（只读，可访问集群）

```bash
helm upgrade "$RELEASE" ./chart \
  --install \
  --take-ownership \
  -n "$NS" \
  --dry-run=server \
  --no-hooks \
  --debug 2>&1 | tee dryrun-server.log
```

**逐行审阅 dryrun-server.log**：

| 看什么 | 期望 |
|---|---|
| `COMPUTED VALUES` | values 正确（尤其 ConfigMap 内容） |
| `HOOKS:` | 为空（用了 `--no-hooks`） |
| `MANIFEST:` | 对象集合与阶段 3 一致 |
| `PATCH:` 段落 | **只应包含归属标记**（managed-by / release-name / release-namespace） |
| 错误 | 无 ownership / immutable 报错 |

---

## 阶段 5 —— 接管（唯一一次写操作）

```bash
helm upgrade "$RELEASE" ./chart \
  --install \
  --take-ownership \
  -n "$NS" \
  --history-max 20 \
  --timeout 10m \
  --no-hooks \
  --wait=false \
  --server-side=false
```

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

# 6.5 幂等性
helm upgrade "$RELEASE" ./chart -n "$NS" --dry-run=server --debug | grep -c "PATCH"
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

任一阶段出问题，按下面的顺序退：

```bash
# R1 删掉刚纳管的对象（按阶段 1 的清单逐个删）
kubectl delete deploy/<name> svc/<name> cm/<name> ... -n "$NS"

# R2 清掉 release 记录
helm uninstall "$RELEASE" -n "$NS" --no-hooks

# R3 用备份恢复
kubectl apply -f "backup-$TS/all.yaml"
kubectl apply -f "backup-$TS/misc.yaml"

# R4 恢复 ConfigMap / Secret 的真实内容（apply 会用备份里的，但要核对）
kubectl apply -f "backup-$TS/misc.yaml"
```

> **顺序不能颠倒**：先删对象 → 再删 release 记录 → 再恢复。
> 反过来做，`helm uninstall` 会删掉对象，然后 apply 重建，
> 看起来恢复了，实际 `resourceVersion`、PVC 绑定、Pod 缓存都变了。

---

## 验收清单

- [ ] `helm list` 里能看到 release，状态 `deployed`
- [ ] `helm history` 有 revision 1
- [ ] 所有纳管对象带 `app.kubernetes.io/managed-by: Helm`
- [ ] 所有纳管对象带 `meta.helm.sh/release-name` / `release-namespace`
- [ ] 无对象带 `kubectl.kubernetes.io/last-applied-configuration`（或已确认无影响）
- [ ] `helm template` 与线上 diff 为空
- [ ] 业务健康检查通过（HTTP 200 / Pod Ready / 指标正常）
- [ ] `helm upgrade` 二次执行无实质变更（幂等）
- [ ] 旧的 apply 旁路已删除
- [ ] chart 已进 Git 并有 review 记录
- [ ] 回退预案已评审、备份已归档

---

## 相关文档

- 原理与报错 → [01-scenario-and-error-model.md](01-scenario-and-error-model.md)
- 主方案命令 → [02-take-ownership.md](02-take-ownership.md)
- 老版本方案 → [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)
- Chart 保真度 → [04-chart-fidelity.md](04-chart-fidelity.md)
- 方案对比 → [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
