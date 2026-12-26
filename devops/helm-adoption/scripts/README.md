# scripts —— helm-adoption 配套脚本

把 [docs/](../docs/) 里的命令提炼成可执行的脚本。**共同约定**：

- 每个脚本都有 `--help`（`-h`）。
- **默认只读**：会写集群的脚本（`take-ownership`、`label`、`rollback`）不加 `--apply` 时只打印计划/做 dry-run；加 `--apply` 还会二次确认（`--yes` 可跳过）。
- 版本自适应：自动识别 Helm 3 / Helm 4 的标志差异（`--server-side`、`--wait`、`helm list -a` …）。
- 依赖：`helm`、`kubectl`、`yq`（[mikefarah/yq v4](https://github.com/mikefarah/yq)）、`awk`/`sed`。兼容 macOS 自带 bash 3.2。
- 兼容性：在 Helm v4.3.2 与 v3.19.5 + kube-apiserver v1.38.0（本地 envtest）上实测过。

---

## 脚本一览

| 脚本 | 干什么 | 写集群？ | 对应文档 |
|---|---|---|---|
| [`helm-adopt-preflight.sh`](helm-adopt-preflight.sh) | 接管前置检查：helm 能力/版本差异、release 残留、归属三件套、第二方 field manager、chart 对象集合 / hook / keep / CRD、生成建议命令 | 否 | [02](../docs/02-take-ownership.md) §4、[05](../docs/05-migration-runbook.md) 阶段 0/1、[07](../docs/07-risks-and-pitfalls.md) §4 |
| [`helm-adopt-backup.sh`](helm-adopt-backup.sh) | 接管前备份：干净 `manifests/`、原样 `raw/`、ConfigMap/Secret 内容、归属 `inventory.tsv` | 否（写本地目录） | [05](../docs/05-migration-runbook.md) 阶段 2 |
| [`helm-adopt-render-diff.sh`](helm-adopt-render-diff.sh) | **Chart 保真度对比**：chart 渲染 vs 线上，分类为 `DIFF` / `ADD` / `KEEP-LIVE` / `IMMUTABLE`，过滤 server-default 噪声 | 否 | [04](../docs/04-chart-fidelity.md)、[10](../docs/10-verification-recipes.md) §2 |
| [`helm-adopt-take-ownership.sh`](helm-adopt-take-ownership.sh) | 方案 A 接管：`helm upgrade --install --take-ownership`（版本自适应标志；Helm 4 默认加 `--server-side=false`）；默认 dry-run + `kubectl diff` 校验 | 仅 `--apply` | [02](../docs/02-take-ownership.md) |
| [`helm-adopt-label.sh`](helm-adopt-label.sh) | 方案 B：手工给对象打归属三件套（`--apply` / `--undo` / `--verify`） | 仅 `--apply` | [03](../docs/03-ownership-metadata-manual-adoption.md) |
| [`helm-adopt-verify.sh`](helm-adopt-verify.sh) | 接管后验收：release 记录、归属三件套、release manifest vs 当前渲染、与接管前备份逐字段对比、幂等 dry-run | 否 | [05](../docs/05-migration-runbook.md) 阶段 6、[10](../docs/10-verification-recipes.md) §4 |
| [`helm-adopt-rollback.sh`](helm-adopt-rollback.sh) | **安全回退**：`kubectl apply` 备份 + 去归属标记 + 删 release 记录 Secret（不删对象、不动 PVC）；`--hard` 为旧式删对象重建 | 仅 `--apply` | [11](../docs/11-post-adoption-operations.md) §4 |
| [`helm-sa-debug.sh`](helm-sa-debug.sh) | ServiceAccount 名字被加前缀的分层排查（渲染层 → 模板层 → 记录层 → 集群层） | 否 | [09](../docs/09-object-name-prefix-troubleshooting.md) |

`lib/common.sh` 是共用函数库（helm 版本能力探测、日志、归一化 yq 表达式、`classify_props`），`lib/classify.awk` 是字段分类的 awk 实现。

---

## 推荐流程（照抄即可）

```bash
NS=myapp-ns; REL=myapp; CHART=./chart

# 0) 前置检查（只读）
scripts/helm-adopt-preflight.sh -r "$REL" -n "$NS" -c "$CHART"

# 1) 备份（只读集群，写本地目录）
scripts/helm-adopt-backup.sh -n "$NS" -r "$REL" --out ./backups
BK=$(ls -d ./backups/helm-adopt-backup-${NS}-* | tail -1)

# 2) 字段级保真度对比 —— 判据：DIFF=0 ADD=0 IMMUTABLE=0
scripts/helm-adopt-render-diff.sh -r "$REL" -c "$CHART" -n "$NS"

# 3) 接管（默认只 dry-run + kubectl diff；加 --apply 才写）
scripts/helm-adopt-take-ownership.sh -r "$REL" -c "$CHART" -n "$NS" --backup-dir "$BK"
scripts/helm-adopt-take-ownership.sh -r "$REL" -c "$CHART" -n "$NS" --backup-dir "$BK" --apply

# 4) 验收
scripts/helm-adopt-verify.sh -r "$REL" -c "$CHART" -n "$NS" --backup-dir "$BK"

# 5) 需要回退时（安全回退，不删对象）
scripts/helm-adopt-rollback.sh -r "$REL" -n "$NS" --backup-dir "$BK"           # 看计划
scripts/helm-adopt-rollback.sh -r "$REL" -n "$NS" --backup-dir "$BK" --apply   # 执行
```

Helm < 3.17（没有 `--take-ownership`）：把第 3 步换成

```bash
# 先看选择器命中谁（只读）
scripts/helm-adopt-label.sh -r "$REL" -n "$NS" -l app.kubernetes.io/name=myapp
# 打标（三件套）
scripts/helm-adopt-label.sh -r "$REL" -n "$NS" -l app.kubernetes.io/name=myapp --apply
# 再跑普通 install/upgrade（不带 --take-ownership）
helm upgrade "$REL" "$CHART" -n "$NS" --install --no-hooks
```

---

## 各脚本要点

### helm-adopt-preflight.sh

```text
scripts/helm-adopt-preflight.sh -r RELEASE -n NS [-c CHART] [-l SELECTOR] [--kinds LIST] [--offline]
```
- 第 1 步会打印**当前 helm 的默认 apply 模式**（Helm 4：`helm upgrade --install` 走 SSA；Helm 3：客户端三方合并）以及 `helm list` 要不要 `-a`。
- 第 4b 步汇总 `managedFields` 的 manager，命中 `argocd*` / `flux` / `kustomize-controller` 会报错（不要和 GitOps 抢）。
- 第 5 步检测 hook / `helm.sh/resource-policy: keep` / `crds/` / 对象集合差异。
- 退出码：0 可继续（可能有警告）；1 有阻断错误。

### helm-adopt-backup.sh

```text
scripts/helm-adopt-backup.sh -n NS [-r RELEASE] [-o DIR] [--kinds LIST] [-l SELECTOR] [--no-secrets] [--with-cluster]
```
产出目录 `helm-adopt-backup-<ns>-<timestamp>/`：

| 文件 | 用途 |
|---|---|
| `manifests/` | 清理过 `resourceVersion/uid/managedFields/status` 的清单，可直接 `kubectl apply`（回退用） |
| `raw/` | `kubectl get -o yaml` 原样输出（留证） |
| `content/` | ConfigMap `.data` / Secret `.data`（base64）原始 json —— 内容型资源的"真相来源" |
| `inventory.tsv` | Kind / Name / managed-by / release-name / release-namespace |
| `meta.env` | ns、release、时间、helm 版本、context、server 版本 |

### helm-adopt-render-diff.sh

```text
scripts/helm-adopt-render-diff.sh -r RELEASE -c CHART -n NS [--live-dir DIR] [--out DIR] [-l SEL] [-f values.yaml] [--set K=V]
                                  [--no-ignore-defaults] [--show-keep] [--keep-nodeport] [--report-only]
```
- 输出四类：`DIFF`（chart 会覆盖线上）/ `ADD`（chart 会新增）/ `KEEP-LIVE`（线上独有，接管时保留）/ `IMMUTABLE`（不可变字段冲突 → 接管必失败）。
- 默认把集群默认值噪声（`strategy`、`terminationGracePeriodSeconds`、`protocol: TCP` …）记为"server-default 已忽略"。
- `--out DIR` 会把 `rendered/`、`live/`、`report.txt` 留在磁盘上便于复查。
- `--live-dir`：不连集群，用备份的 `manifests/` 当"线上"（离线对比）。
- 退出码：0 达标；1 有 DIFF/ADD/IMMUTABLE；2 执行出错。

### helm-adopt-take-ownership.sh

```text
scripts/helm-adopt-take-ownership.sh -r RELEASE -c CHART -n NS
      [--apply] [--yes] [--backup-dir DIR] [--skip-backup-check]
      [--server-side client|server|auto] [--force-conflicts] [--allow-hooks] [--wait watcher|hookOnly|legacy|none]
      [--timeout 10m] [--history-max 20] [--skip-crds] [-f FILE] [--set K=V] [--no-dry-run]
```
- 它替你拼的命令（Helm 4 默认）：`helm upgrade R C --install --take-ownership -n NS --history-max 20 --timeout 10m --no-hooks --server-side=false`
- 固定流程：chart 渲染检查 → hook 提示 → 备份检查 → release 现状 → 组装命令 → `--dry-run=server`（只验归属/渲染）→ `kubectl diff`（能抓 `field is immutable`）→ `--apply` 才执行。
- `--apply` 且没有 `--backup-dir` 时会**拒绝执行**（除非 `--skip-backup-check`）。
- 失败后直接重跑同一条命令即可（幂等；`failed` 残留会走 upgrade 路径）。

### helm-adopt-label.sh

```text
scripts/helm-adopt-label.sh -r RELEASE -n NS (-l SELECTOR | --all-in-ns) [--kinds LIST] [--apply] [--yes] [--undo] [--verify]
```
- 必须指定选择器（或显式 `--all-in-ns`）；先打印命中的对象与当前归属状态，再要求 `--apply`。
- `--undo`：去掉 `managed-by` label 与两个 `meta.helm.sh/*` annotation。
- `--verify`：只核对三件套。

### helm-adopt-verify.sh

```text
scripts/helm-adopt-verify.sh -r RELEASE -c CHART -n NS [--backup-dir DIR] [--skip-idempotency] [--skip-manifest-check] [--strict]
```
1. release 状态 `deployed` + revision 1；
2. 每个渲染对象：存在 + 归属三件套正确（hook 对象自动跳过并计数）；
3. `helm get manifest` vs `helm template`：release 记录与当前渲染一致；
4. 与备份逐字段对比：列出 `改动` / `被去掉` / `新增`（期望只有归属标记变化）；
5. `helm upgrade --dry-run=server` 仍能过（只说明归属/渲染 OK）。

### helm-adopt-rollback.sh

```text
scripts/helm-adopt-rollback.sh -r RELEASE -n NS --backup-dir DIR [--apply] [--yes] [--hard] [--keep-release]
```
- 默认**安全模式**：`kubectl apply 备份 manifests` → 去三件套 → 删 `owner=helm,name=<release>` Secret。**不删任何对象**。
- 会先列出"Helm 记录里有、备份里没有"的对象（回退后会成孤儿，需要你决定）。
- `--hard`：旧式"删对象 → 重建"，只在无状态资源上用。

### helm-sa-debug.sh

```text
scripts/helm-sa-debug.sh -r RELEASE -c CHART -n NS [--deploy NAME] [--offline]
```
渲染层（SA 名 / 引用名 / 引用是否一致）→ 换 release 名再渲染（是否随 `.Release.Name` 变）→ 模板 grep → 记录层（`helm get manifest`）→ 集群层（SA 列表、Deployment 引用、身份属性、FailedCreate 事件、两份 SA 判定）。

---

## 故障排查

| 症状 | 原因 | 处理 |
|---|---|---|
| `helm list -a` 报 `unknown shorthand flag: 'a'` | Helm 4 没有 `-a` | 去掉 `-a`（脚本已自动处理） |
| `--wait=false` 有 deprecation 警告 | Helm 4 的 `--wait` 是策略字符串 | 不写 `--wait`（默认 `hookOnly`），或 `--wait=hookOnly` |
| `helm upgrade --install --take-ownership` 报 `conflict occurred while applying object ...` | Helm 4 默认 SSA，线上值与 chart 不同 | 加 `--force-conflicts`，或 `--server-side=false` |
| 报 `field is immutable`（dry-run 没报） | dry-run 不查不可变字段 | 用 `helm-adopt-render-diff.sh` 的 `IMMUTABLE` 项 / `kubectl diff` 提前发现；修 chart 对齐线上 |
| `helm-adopt-render-diff.sh` 一堆 `KEEP-LIVE` | 线上有、chart 没写的字段（含默认值） | 看 `--show-keep` 判断；server-default 已默认忽略 |
| `helm-adopt-verify.sh` 说与备份有差异 | 接管时 chart 覆盖了线上（DIFF） | 对应 `render-diff` 里看过的 DIFF；若没看过 → 走回退 |
| yq 报错 / 输出为空 | 装的是 kislyuk/yq（Python 版）或版本太老 | 装 mikefarah/yq v4：`brew install yq` |
