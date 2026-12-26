# 03 —— 兼容方案：手工写入归属元数据（Helm < 3.17）

> **适用**：Helm 3.0 – 3.16（没有 `--take-ownership`），或需要**批量/脚本化**接管。
> 原理与 [02](02-take-ownership.md) 完全相同，只是把"Helm 帮你打标"换成"你自己打标"。

---

## 1. 原理

Helm 在安装资源时，会先检查目标对象是否已存在、且归属是否正确：

```
对象不存在                              → 直接创建 ✅
对象存在 且 归属标记完全匹配当前 release  → 允许接管（正常路径）
对象存在 但 归属标记缺失/不匹配            → 拒绝，报 "cannot be imported into the current release"
```

**归属校验只看 3 个键**（这是 Helm 的官方契约，不是实现细节）：

| 键 | 类型 | 期望值 |
|---|---|---|
| `app.kubernetes.io/managed-by` | label | `Helm` |
| `meta.helm.sh/release-name` | annotation | release 名 |
| `meta.helm.sh/release-namespace` | annotation | release 所在命名空间 |

> **注意**：`meta.helm.sh/release-namespace` 是 **Helm 3.2+** 才引入的。
> 更老的版本只校验前两个键。如果你的 Helm < 3.2，多打一个注解也无害。

所以手工方案 = **先把这 3 个键打到线上对象上，再跑普通的 `helm upgrade --install`**。

---

## 2. 手工打标命令

### 2.1 逐个对象

```bash
NS=<ns>
RELEASE=<release>

kubectl label deploy/<name> -n "$NS" app.kubernetes.io/managed-by=Helm --overwrite
kubectl annotate deploy/<name> -n "$NS" \
  meta.helm.sh/release-name="$RELEASE" \
  meta.helm.sh/release-namespace="$NS" \
  --overwrite
```

### 2.2 批量：按 label 选择器一次搞定


```bash
NS=<ns>
RELEASE=<release>

# 先看会命中哪些对象（dry-run 必做）
kubectl get deploy,sts,ds,svc,ingress,pvc,cm,secret -n "$NS" \
  -l app.kubernetes.io/name=myapp \
  --show-labels

# 批量打标签
kubectl label deploy,sts,ds,svc,ingress,pvc,cm,secret -n "$NS" \
  -l app.kubernetes.io/name=myapp \
  app.kubernetes.io/managed-by=Helm --overwrite

# 批量打注解
kubectl annotate deploy,sts,ds,svc,ingress,pvc,cm,secret -n "$NS" \
  -l app.kubernetes.io/name=myapp \
  meta.helm.sh/release-name="$RELEASE" \
  meta.helm.sh/release-namespace="$NS" \
  --overwrite
```

> **批量打标的最大风险**：label 选择器如果选中了**不属于这个 release** 的对象
> （比如同一个 `app.kubernetes.io/name` 被多个 release 共用），
> 就把它们都抢过来了。
> **打标前一定先用同样的选择器 `kubectl get ... --show-labels` 核对清单。**

### 2.3 用脚本遍历（推荐，可审计）

```bash
#!/usr/bin/env bash
set -euo pipefail

NS="${1:?usage: adopt.sh <namespace> <release> <label-selector> <kind>...}"
RELEASE="${2:?}"
SELECTOR="${3:?}"
shift 3

for KIND in "$@"; do
  echo "==> $KIND"
  kubectl get "$KIND" -n "$NS" -l "$SELECTOR" -o name | while read -r OBJ; do
    kubectl label "$OBJ" -n "$NS" app.kubernetes.io/managed-by=Helm --overwrite
    kubectl annotate "$OBJ" -n "$NS" \
      meta.helm.sh/release-name="$RELEASE" \
      meta.helm.sh/release-namespace="$NS" \
      --overwrite
  done
done
```

用法：

```bash
./adopt.sh mynamespace myapp app.kubernetes.io/name=myapp deployment service configmap
```

---

## 3. 完整流程

```bash
# 1) 盘点 + 备份
kubectl get deploy,sts,ds,svc,ingress,pvc,cm,secret -n <ns> -o yaml > backup-before.yaml

# 2) 打归属标记（先 --dry-run 核对清单）
kubectl label ... --overwrite --dry-run=server
kubectl annotate ... --overwrite --dry-run=server

# 3) 确认没有 release 记录残留（Helm 4 默认列出所有状态、没有 -a 标志；Helm 3 需要 -a）
helm list -n <ns>

# 4) 接管（此时 Helm 的归属校验会通过）
helm upgrade <release> <chart-dir> --install -n <ns> --no-hooks      # Helm 4 默认 --wait=hookOnly（不等资源）；Helm 3 默认不 wait

# 5) 验证
helm history <release> -n <ns>
kubectl get deploy/<name> -n <ns> -o jsonpath="{.metadata.annotations}"
```

> **第 4 步与 [02](02-take-ownership.md) 的唯一区别**：没有 `--take-ownership`。
> 其余（`--no-hooks`、不 wait、验证方式、回退顺序）完全一致。

---

## 4. 与 `--take-ownership` 的行为差异

| 维度 | 手工打标 | `--take-ownership` |
|---|---|---|
| 谁写归属标记 | 你 | Helm |
| 校验时机 | 打标**之前**就要想清楚 | 升级时才接管 |
| 能否接管"属于别的 release"的对象 | 能（你说了算） | 能：**直接跳过归属校验**，把注解静默改成当前 release（实测：不会先报错——所以抢之前一定先确认那个 release 是不是真的残留） |
| 误操作影响面 | 打错了就**已经错了**（改回去也难） | 影响局限在 Helm 的 upgrade 流程内 |
| 幂等 | ✅ 重复打标结果相同 | ✅ |
| 批量效率 | 需要脚本 | 一条命令 |
| 可审计性 | 脚本进 CI 才有 | 命令在日志里 |
| 适用 Helm 版本 | 全部 | >= 3.17 |

> **安全倾向**：能用 `--take-ownership` 就用 `--take-ownership`——
> 它把"打标"和"接管"合成一步，中间没有"打了标但还没接管"的窗口期。

---

## 5. 特殊场景

### 5.1 对象属于**另一个** release

报错形如：

```
invalid ownership metadata; annotation validation error:
key "meta.helm.sh/release-name" must equal "new-release": current value is "old-release"
```

先判断那个 `old-release` 是不是真的存在：

```bash
helm list -n <ns> | grep old-release      # Helm 4 默认列出所有状态；Helm 3 要加 -a
helm history old-release -n <ns>
```

| 情况 | 处理 |
|---|---|
| `old-release` 确实存在且在管别的对象 | **不要抢**。这些对象不该属于新 release，回去修 chart 清单 |
| `old-release` 是 `uninstalled` 残留 | 可以改注解指向新 release，或先 `helm uninstall old-release` 清记录 |
| `old-release` 完全不存在（记录被删了） | 记录已丢 → 手工改注解指向新 release |

### 5.2 资源由 Argo CD / Flux 管理

**不要**用本方案把这些资源抢给 Helm——两个控制器会互相覆盖，进入无限 reconcile 循环。
正确做法见 [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)（让 GitOps 侧接管）。

### 5.3 `helm-adopt` 插件

社区曾有 `helm-adopt` 插件做类似的事，但**已长期不维护**，
且依赖的 Go module 在新版本 Helm 上编译不过。**不要引入**，用上面的原生做法即可。

---

## 6. 校验通过与否的判定

打标后先做一次**只读**验证，确认 Helm 会接受：

```bash
helm upgrade <release> <chart-dir> --install -n <ns> \
  --no-hooks --dry-run=server --debug 2>&1 | tee dryrun.log

# 检查日志里是否还有 ownership 报错
grep -i "ownership\|cannot be imported" dryrun.log && echo "❌ 归属标记还没对" || echo "✅ 归属校验通过"
```

> **dry-run 只告诉你"归属校验 / 冲突校验过不过"，不告诉你"接管会改哪些字段"**（Helm 的 dry-run 输出只有
> `COMPUTED VALUES` / `HOOKS` / `MANIFEST`，没有 patch 明细）。字段级对比用
> `scripts/helm-adopt-render-diff.sh`，配方见 [10-verification-recipes.md](10-verification-recipes.md)。

---

## 7. 下一步

- chart 保真度核查 → [04-chart-fidelity.md](04-chart-fidelity.md)
- 完整流程 → [05-migration-runbook.md](05-migration-runbook.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)