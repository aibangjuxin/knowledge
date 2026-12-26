# 02 —— 主方案：`--take-ownership` 接管既有资源

> **适用**：Helm **3.17+ / 4.x**，资源由 `kubectl apply` 或其他工具创建，
> chart 已经**高保真复刻**了线上现状（前提见 [04-chart-fidelity.md](04-chart-fidelity.md)）。

---

## 1. 它到底做了什么

`--take-ownership` 的官方语义是：**跳过归属校验，直接把已存在的资源纳入当前 release 的管辖**。

接管的那一瞬间，Helm 会做三件事：

```
1. 跳过 "ownership metadata" 校验     ← 不再要求 managed-by / release-name 注解
2. 把缺失的归属标记补写到对象上        ← managed-by=Helm, release-name, release-namespace
3. 走正常 upgrade 流程，把对象拉向 chart 渲染结果
```

第 3 步是重点：**它不只"打标签"，它还会改资源**。改哪些字段取决于 apply 模式：

| apply 模式 | 由谁决定 | 接管时发生什么（实测） |
|---|---|---|
| **客户端三方合并**（`--server-side=false`） | Helm 3 默认；**Helm 4 必须显式传** | chart 声明的字段**覆盖**线上值（chart 写 `replicas: 1`、线上 2 → 变 1）；**线上有、chart 没写的字段保留**（不删） |
| **服务端 SSA**（`--server-side=true` / `auto`） | **Helm 4 的 `helm upgrade --install` 默认** | chart 与线上**一致**的字段 → 接管成功；**不一致**的字段 → **硬报错**（`Apply failed with 1 conflict: conflict with "kubectl-patch" ...: .spec.replicas`），除非加 `--force-conflicts`（以 chart 为准）；chart 没写的字段保留 |

> **Helm 4 的两个默认值坑**（已在 v4.3.2 二进制 + 源码 + 真实 API server 上验证，见 [08](08-references.md) §3）：
> 1. `helm install` 的 `--server-side` 默认是 **true**；`helm upgrade --install` 走 install 路径时把 upgrade 的 `--server-side=auto` 折算成 **SSA 开启**（源码 `instClient.ServerSideApply = client.ServerSideApply != "false"`）。
>    所以 **Helm 4 上 `helm upgrade --install --take-ownership` 的默认行为是 SSA**，不是客户端合并。
> 2. `--wait=false` 在 Helm 4 已弃用（等价 `--wait=hookOnly`，而 `hookOnly` 本来就是默认值）；Helm 3 的 `--wait` 才是布尔开关。

细节见 [04-chart-fidelity.md](04-chart-fidelity.md) 与 [10-verification-recipes.md](10-verification-recipes.md)。

---

## 2. 完整命令序列

### 步骤 0：确认前置条件

```bash
# Helm 版本必须 >= 3.17
helm version

# 集群里到底有什么（Q1）
kubectl get deploy,sts,ds,svc,ingress,pvc,cm,secret -n <ns> -o wide

# Helm 现在的认知（Q2）——有没有同名 release 的残留记录
helm list -n <ns>                # Helm 4：默认列出所有状态（**没有 -a 标志**，加了会报 unknown shorthand flag: 'a'）
helm list -n <ns> -a             # Helm 3 才需要 -a
helm history <release> -n <ns>   # 若报 release: not found，说明第 1 层确实缺失

# 目标资源的归属标记现状（Q3）
kubectl get deploy <name> -n <ns> \
  -o jsonpath="{.metadata.labels}{"\n"}{.metadata.annotations}{"\n"}"
```

> **一定要看 release 列表**（Helm 4 直接 `helm list -n <ns>`，Helm 3 加 `-a`）：如果同名 release 残留
> （`uninstalled` / `failed` / `pending-*`），后续命令走的就不是"首次安装"路径了：
> - `uninstalled`：Helm 4 的 `helm upgrade --install` 会自动复用这个名字（等价 `--replace`）；Helm 3 需显式 `--replace`。
> - `failed` / `pending-*`：**重跑会走 upgrade 路径**（`helm history` 会看到那条失败的 revision）。
>   这正是"上一次接管半途失败"的典型残留，修好 chart 后带 `--take-ownership` 重跑即可收敛（实测：revision 2 → deployed）。

### 步骤 1：备份（不可跳过）

```bash
# 全量 YAML 快照（用于逐字段对比与回退）
kubectl get deploy,sts,ds,svc,ingress,pvc,cm,secret -n <ns> -o yaml > backup-before.yaml

# StatefulSet 的 PVC 要单独备份（kubectl get 不会带出 volume 内容）
kubectl get pvc -n <ns> -o yaml > backup-pvc.yaml

# CRD 与 CR
kubectl get crd -o yaml > backup-crd.yaml
kubectl get <crd-plural> -n <ns> -o yaml > backup-cr.yaml
```

> **备份的目的不是回滚**（Helm 接管后不能靠它回滚，Helm 不知道迁移前的状态），
> 而是**逐字段比对**：接管后用 `kubectl diff` 或 `helm get manifest` 对比，
> 确认"除了归属标记，没有任何非预期改动"。

### 步骤 2：字段级对比 + dry-run 预览（最关键的一步）

**先说清楚一个实测结论**：`helm upgrade --install --dry-run=server --debug` 的输出只有
`COMPUTED VALUES:` / `HOOKS:` / `MANIFEST:` 三块（Helm 3.19.5 与 4.3.2 都一样，源码里 dry-run 在真正 apply 之前就返回了），
**不会打印 `PATCH:` 段落，也不会告诉你"接管会改哪些字段"**。
要看"接管会改什么"，得自己比（配方见 [10-verification-recipes.md](10-verification-recipes.md)）：

```bash
# A) 字段级保真度对比（离线，只读）—— 权威手段
scripts/helm-adopt-render-diff.sh -r <release> -c <chart-dir> -n <ns>

# B) 服务器 dry-run —— 只用来验"归属校验会不会过"（不查 SSA 冲突 / 不可变字段！）
helm upgrade <release> <chart-dir> \
  --install --take-ownership \
  --server-side=false \        # Helm 4 必加；Helm 3 没有这个标志
  --namespace <ns> --no-hooks \
  --dry-run=server --debug

# C) 想要"线上视角"的 diff：把渲染结果喂给 kubectl diff（会走服务端 dry-run，逐字段给差别）
helm template <release> <chart-dir> -n <ns> | kubectl diff -f - --server-side=false
```

| 手段 | 访问集群 | 能看到什么 | 看不到什么 |
|---|---|---|---|
| `helm template` | 否 | 渲染结果（**不含** Helm 自动注入的归属标记） | 线上现状 |
| `--dry-run=client` | 否 | 同上（加 `COMPUTED VALUES` / `HOOKS` 包装） | 线上现状、归属校验结果 |
| `--dry-run=server` | 是（只读） | 归属校验是否通过（对象已存在但标记不对会报错）；`MANIFEST` = 将要提交的完整对象 | **字段级 patch 明细**；**SSA 冲突与 `field is immutable` 也查不出来**（实测：这两个错误 dry-run 都 exit 0，真 apply 才失败） |
| `scripts/helm-adopt-render-diff.sh` | 是（只读） | 逐字段 DIFF / ADD / KEEP-LIVE / 不可变冲突 | —— |
| `kubectl diff -f rendered.yaml` | 是（只读） | 服务端算出来的 patch（统一 diff 格式） | Helm 自动注入的归属标记 / hook |

**不要带着"不确定会不会改"的 chart 直接接管**；把 `render-diff` 的 DIFF / ADD / 不可变冲突清零再往下走。

### 步骤 3：真正接管

**Helm 4（推荐写法：显式客户端三方合并）**

```bash
helm upgrade <release> <chart-dir> \
  --install \
  --take-ownership \
  --namespace <ns> \
  --history-max 20 \
  --timeout 10m \
  --no-hooks \              # ← 第一次接管务必带上（见下）
  --server-side=false        # ← Helm 4 必加：否则默认 SSA，线上值与 chart 不一致会硬报错

  # 若已存在同名 release 残留：不用特殊处理（uninstalled 会自动 --replace；
  # failed 残留会走 upgrade 路径，带 --take-ownership 重跑即可）
  # 想用 SSA 接管（冲突处以 chart 为准）：--server-side=true --force-conflicts
```

**Helm 3.17 – 3.22（没有 `--server-side` / `--force-conflicts`，接管就是客户端三方合并）**

```bash
helm upgrade <release> <chart-dir> \
  --install --take-ownership --namespace <ns> \
  --history-max 20 --timeout 10m --no-hooks
```

**`--wait` 的版本差异**（第一次接管建议"不等资源就绪"）：

| | 默认 | 想"不等资源、只等 hook" |
|---|---|---|
| Helm 4 | `hookOnly`（本来就不等资源） | 什么都不用加；`--wait=false` 已弃用（等价 hookOnly，会有 deprecation 提示） |
| Helm 3 | 不 wait（布尔默认 false） | 不用加；`--wait=false` 可省略 |

想要"接管后确认资源 Ready"：Helm 4 加 `--wait`（= `watcher`），Helm 3 加 `--wait`。

**为什么第一次要 `--no-hooks` + `--wait=false`**：

- Helm 走的是 **install 路径**（因为没有历史版本）→ pre-install / post-install hook 会被**真正执行**。
  迁移场景里 hook 的脚本往往假设"这是第 N 次发布"，可能做数据迁移、重启、清理——**风险最高的部分**。
- `--wait=false`：避免因为某个资源迟迟不 Ready 而半途失败，留下"接管了一半"的中间态。
  接管成功后再单独跑 `helm upgrade --wait` 验证幂等性。

### 步骤 4：验证

```bash
# 4.1 release 记录已建立（Q2 已补齐）
helm list -n <ns>
helm history <release> -n <ns>        # 应该看到 revision 1 = deployed

# 4.2 归属标记已写入（Q3 已补齐）
kubectl get deploy <name> -n <ns> -o jsonpath="{.metadata.labels}"
#   应含 app.kubernetes.io/managed-by=Helm
kubectl get deploy <name> -n <ns> -o jsonpath="{.metadata.annotations}"
#   应含 meta.helm.sh/release-name=<release>
#       meta.helm.sh/release-namespace=<ns>

# 4.3 业务没受影响
kubectl rollout status deploy/<name> -n <ns>
kubectl get pods -n <ns>

# 4.4 除了标记，没有非预期改动 —— 用脚本做逐字段对比（推荐）
scripts/helm-adopt-verify.sh -r <release> -c <chart-dir> -n <ns> --backup-dir <备份目录>

# 4.5 幂等性：再渲染一次，与线上对比应无 DIFF/ADD
scripts/helm-adopt-render-diff.sh -r <release> -c <chart-dir> -n <ns>
```

> **`helm upgrade --dry-run=server` 不能当"字段级幂等检查"用**：它不打印 patch（见步骤 2）。
> 幂等的判据是：`render-diff` 没有 DIFF/ADD，或 `helm-adopt-verify.sh` 的"备份对比"只剩归属标记。

---

## 3. 接管后，集群里到底发生了什么

```
接管前:
  集群:  Deployment/app  (managed-by: kubectl-client, 无 Helm 注解)
  Helm:  无 release 记录

接管后（helm upgrade --install --take-ownership 成功后）:
  集群:  Deployment/app  (managed-by: Helm, release-name: myapp, release-namespace: ns)
        ↑ 注解是 Helm 自己写的；spec 按 chart 渲染结果被拉齐
  Helm:  Secret/sh.helm.release.v1.myapp.v1  (status: deployed)
        ↑ 里面存着这次渲染的完整 manifest + values

后续:
  helm upgrade myapp ./chart -n ns      → 正常工作，有 diff 基准了
  helm rollback myapp 1 -n ns           → 回滚到"接管后的第 1 版"，不是接管前
  helm uninstall myapp -n ns           → ⚠ 会删除所有被管对象（见 07 文档）
```

---

## 4. 前置条件清单（逐条核对）

| # | 条件 | 不满足的后果 |
|---|---|---|
| 1 | Helm >= 3.17 | 没有 `--take-ownership` → 走 [03 文档](03-ownership-metadata-manual-adoption.md) |
| 2 | chart 渲染结果与线上**字段级一致** | 接管时会把线上字段改掉（静默） |
| 3 | chart 里包含**线上全部**被管对象 | 线上有的、chart 没有的对象 → Helm 不会接管它，但会留下"孤儿" |
| 4 | 资源名与 Helm 模板生成的名字**完全一致** | 名字对不上 → Helm 会新建一份，出现重复资源 |
| 5 | ConfigMap / Secret 的**实际内容**已回填进 chart | 内容被覆盖回旧版本（见 [01 文档 §6](01-scenario-and-error-model.md)） |
| 6 | PVC 的 `storageClassName` / `volumeMode` / `accessModes` 与线上一致 | `field is immutable` → 升级失败 |
| 7 | Service 的 `clusterIP`（若 chart 里指定）/ `type` 与线上一致 | 升级失败或 Service 被重建 |
| 8 | Deployment 的 `selector` 与线上**完全一致**（含标签键名） | `field is immutable` → 升级失败 |
| 9 | 没有别的工具（Argo CD / Flux / kustomize）同时管这些对象 | 互相覆盖 → 无限循环 reconcile |
| 10 | hook 脚本已审阅，确认接管时执行是安全的 | hook 误执行 → 数据/服务事故 |

> 第 2、3 条是"chart 保真度"，展开见 [04-chart-fidelity.md](04-chart-fidelity.md)。

---

## 5. 失败与回退

### 5.1 接管失败（`helm upgrade` 报错退出）

| 失败点 | 集群状态 | 处理 |
|---|---|---|
| 归属校验失败 | **完全没动** | 加 `--take-ownership` 重试 |
| 某个资源 apply 失败（前面几个已成功） | **部分接管**：部分对象已有 Helm 标记，release 记录是 `failed`（实测：下一次重跑会走 upgrade 路径，并产生 revision 2） | `helm list -n <ns>`（Helm 4；Helm 3 加 `-a`）看状态；修正 chart 后同一条命令重跑（幂等，可反复重试；SSA conflict 就加 `--force-conflicts` 或改 `--server-side=false`） |
| `--wait` 超时 | 资源已创建但不 Ready | 先 `--wait=false` 接管，再单独排障 |
| hook 失败 | 资源可能已创建，hook 状态 `failed` | `--no-hooks` 重跑；修 hook 后 `helm upgrade` |

> **好消息**：`--take-ownership` 接管是**幂等**的。
> 失败后修好问题直接重跑同一条命令即可，不需要先清理。

### 5.2 接管成功但结果不对（回退）

**接管后不能靠 Helm 回退到迁移前**——因为迁移前的状态从未进入过 release 记录（revision 1 = 接管后的状态）。
唯一可靠的回退手段是**步骤 1 的备份**。优先用**不删对象**的安全回退：

```bash
scripts/helm-adopt-rollback.sh -r <release> -n <ns> --backup-dir <备份目录>          # 先看计划
scripts/helm-adopt-rollback.sh -r <release> -n <ns> --backup-dir <备份目录> --apply  # 执行
```

安全回退做三件事，**不删任何业务对象（PVC 数据、Pod 都不动）**：

1. `kubectl apply` 备份里的 `manifests/` → 字段原地改回接管前（Deployment 仅在模板变了时才滚动）；
2. 去掉这些对象上的归属三件套（`managed-by` label + 两个 `meta.helm.sh/*` annotation）；
3. 删掉 release 记录 Secret（`kubectl delete secret -n <ns> -l owner=helm,name=<release>`）→ `helm list` 里不再有这个 release。

> **不要用"`kubectl delete` 对象 → `helm uninstall`/删记录 → `kubectl apply` 备份"的老顺序**：
> 那会删掉 PVC / StatefulSet → **数据丢失 + 业务中断**（与 README 的约束"数据卷不能丢、服务不能中断"直接冲突）。
> 老办法只在"无状态、可重建"的资源上作为最后手段（脚本的 `--hard` 模式，会二次确认）。
> 详细对比见 [11-post-adoption-operations.md](11-post-adoption-operations.md) §4。

---
---

## 6. 版本差异

| 特性 | Helm 3.0–3.16 | Helm 3.17 – 3.22 | Helm 4.x（实测 4.3.2） |
|---|---|---|---|
| `--take-ownership` | ❌ | ✅（3.17.1 起） | ✅ |
| `--server-side` | ❌（不存在） | ❌（**整个 Helm 3 系都没有这个标志**） | ✅ `helm upgrade`：字符串 `true`/`false`/`auto`（默认 `auto`）；`helm install`：布尔，**默认 `true`** |
| `--force-conflicts` | ❌ | ❌ | ✅ |
| `--dry-run` | 字符串（3.13 起 `client`/`server`） | 字符串 | 字符串（`none`/`client`/`server`，默认 `none`） |
| `--force` 强制删了重建 | ✅ | ✅ | ⚠️ 改名 `--force-replace` |
| `--atomic` | ✅ | ✅ | ⚠️ 改名 `--rollback-on-failure` |
| `--wait` | bool（默认 false） | bool（默认 false） | 策略值 `watcher`/`hookOnly`/`legacy`，**默认 `hookOnly`**；`--wait=false` 弃用但可用 |
| `helm list` 列所有状态 | 需要 `-a` | 需要 `-a` | **默认就是所有状态，且没有 `-a` 标志** |

**在 Helm 3.17–3.22 上**：`--take-ownership` 可用；Helm 3 **没有 SSA**，接管永远是客户端三方合并（所以不存在"SSA 冲突"这回事）。
Helm 3 里也没有 `--server-side` / `--force-conflicts`，**不要把它们写进 Helm 3 的命令行**。

**在 Helm 4 上（重要修正）**：

- `helm upgrade` 的 `--server-side` 默认 `auto`（沿用上一次 release 的 apply 方式）；
- 但 `helm upgrade --install` 在没有 release 记录时走 **install 路径**，源码里 install 侧拿到的是
  `ServerSideApply = (client.ServerSideApply != "false")` → **`auto` 被折算成 `true`**；`helm install` 自身默认也是 `true`。
- 也就是说：**Helm 4 上 `helm upgrade --install --take-ownership` 的默认模式是 SSA**，
  线上字段与 chart 不一致（且由别的 field manager 持有）时会直接报 conflict。
- 所以：**Helm 4 首次接管请显式加 `--server-side=false`**（客户端三方合并）；想用 SSA 就 `--server-side=true`（必要时再加 `--force-conflicts`）。

---

## 7. 方案对比速览

| 维度 | `--take-ownership` | 手工打标（[03](03-ownership-metadata-manual-adoption.md)） |
|---|---|---|
| 操作成本 | 一条命令 | 每类资源 3 条命令 |
| 幂等 | ✅ | ✅ |
| 需要 Helm 3.17+ | 是 | 否 |
| 可审计性 | 命令在 shell history / CI 日志里 | 脚本化后可审计 |
| 适合场景 | 常规接管 | 老版本 Helm、批量自动化 |

---

## 8. 下一步

- Helm < 3.17 → [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)
- chart 保真度核查 → [04-chart-fidelity.md](04-chart-fidelity.md)
- 怎么真正看"接管会改什么" → [10-verification-recipes.md](10-verification-recipes.md)
- 完整流程（含验收） → [05-migration-runbook.md](05-migration-runbook.md)
- 接管之后 / 回退设计 / uninstall 保护 → [11-post-adoption-operations.md](11-post-adoption-operations.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
- 配套脚本 → [scripts/README.md](../scripts/README.md)（`helm-adopt-preflight.sh` / `render-diff.sh` / `take-ownership.sh` / `verify.sh` / `rollback.sh`）