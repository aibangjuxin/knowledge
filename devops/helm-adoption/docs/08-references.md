# 08 —— 参考资料与本机验证记录

> 本篇记录结论的出处：哪些是**官方文档**、哪些是**源码行为**、哪些是**本机实测**。

---

## 1. 官方文档

| 主题 | 位置 |
|---|---|
| Helm 官方文档 | https://helm.sh/docs/ |
| `helm install` 参考（含 `--take-ownership`） | https://helm.sh/docs/helm/helm_install/ |
| `helm upgrade` 参考 | https://helm.sh/docs/helm/helm_upgrade/ |
| Helm 4 迁移指南 | https://helm.sh/docs/topics/upgrade-helm-4/ |
| Helm 3.17 发布说明（`--take-ownership` 引入） | https://github.com/helm/helm/releases/tag/v3.17.0 |
| Helm 源码（kube client / ownership 校验） | https://github.com/helm/helm/tree/main/pkg/kube |
| Chart 模板内置对象（`.Release.Service` 等） | https://helm.sh/docs/chart_template_guide/ |
| 官方 best practices | https://helm.sh/docs/chart_best_practices/ |

---

## 2. 关键源码位置（Helm 4）

| 关注点 | 位置 |
|---|---|
| 归属校验逻辑 | `pkg/kube/client.go`（ownership validation） |
| release 存储（Secret driver） | `pkg/storage/driver/secrets.go` |
| release 记录格式（protobuf） | `pkg/release/v1/release.pb.go` |
| upgrade / install 主流程 | `pkg/action/upgrade.go`、`pkg/action/install.go` |
| `--take-ownership` 标志定义 | `pkg/cli/values/options.go`、`pkg/action/install.go` |

> 具体符号名可能随小版本变动，以 `helm version` 对应的 tag 为准。

---

## 3. 本机验证记录

### 3.1 环境

| 项 | 值 |
|---|---|
| 验证日期 | 2026-12-26 |
| 平台 | macOS（arm64） |
| Helm | **v4.3.2**（`/opt/homebrew/bin/helm`）+ **v3.19.5**（对照；另核对了 v3.16.4 / v3.17.1 / v3.22.2 的源码） |
| 集群 | 本地 `kube-apiserver` **v1.38.0** + etcd（envtest 二进制；无 kubelet，但 API 行为、SSA 字段归属、release 记录都是真的） |
| kubectl | v1.37.3 |

### 3.2 从 `helm --help`（v4.3.2）读到的

- `helm install --take-ownership` / `helm upgrade --take-ownership` 都有。
- `helm install --server-side`：**布尔，默认 `true`**；`helm upgrade --server-side`：**字符串 `true|false|auto`，默认 `auto`**（描述："auto 沿用上一次 release 的 apply 方式"）。
- `helm upgrade --dry-run`：字符串 `none|client|server`，默认 `none`。
- Helm 4 有 `--force-conflicts`、`--force-replace`（替代 `--force`）、`--rollback-on-failure`（替代 `--atomic`）；**没有 `--force`、没有 `--atomic`**。
- `--wait`：`WaitStrategy[=watcher]`，取值 `watcher|hookOnly|legacy`，**默认 `hookOnly`**；`--wait=false` 仍可用但会打 deprecation 警告（折算成 `hookOnly`）。
- `helm list` **没有 `-a`/`--all`**（默认列出所有状态）；`helm list -a` 在 Helm 4 会报 `Error: unknown shorthand flag: 'a' in -a`。
- `helm get values -a`、`helm template --include-crds / --show-only`、`helm history -o json`、`helm rollback` 等其余文档里用到的命令都照旧可用。

### 3.3 Helm 3 对照（v3.19.5 二进制 + 3.16.4 / 3.17.1 / 3.22.2 源码）

- `--take-ownership`：v3.17.1 起存在，v3.16.4 没有。
- **Helm 3 没有 `--server-side`、没有 `--force-conflicts`**（到 v3.22.2 都没有）——Helm 3 的接管永远是客户端三方合并。
- Helm 3 有 `--force`、`--atomic`、`--replace`；`--dry-run` 自 3.13 起就是字符串（`client`/`server`）。
- Helm 3 的 `helm list` 要 `-a` 才列出 failed/uninstalled。
- Helm 3 文案 `cannot re-use a name that is still in use`；Helm 4 改成 `cannot reuse a name that is still in use`。

### 3.4 实测行为（同一 API server：先用 `kubectl apply` 造出"线上已有资源"，再用不同方式接管）

| # | 操作 | 实测结果 |
|---|---|---|
| 1 | `helm install`（不带 take-ownership） | `Error: INSTALLATION FAILED: unable to continue with install: ConfigMap "app-config" in namespace "adopt-ns" exists and cannot be imported into the current release: invalid ownership metadata; label validation error: missing key "app.kubernetes.io/managed-by": must be set to "Helm"; annotation validation error: missing key "meta.helm.sh/release-name": must be set to "myapp"; annotation validation error: missing key "meta.helm.sh/release-namespace": must be set to "adopt-ns"` |
| 2 | Helm 4：`helm upgrade --install --take-ownership --no-hooks`（**不加 `--server-side`**），线上 `replicas: 2`（owner=`kubectl-patch`）而 chart 写 1 | **失败**：`Error: conflict occurred while applying object adopt-ssa/app apps/v1, Kind=Deployment: Apply failed with 1 conflict: conflict with "kubectl-patch" using apps/v1: .spec.replicas`。release 记为 revision 1 `failed`；先处理的对象（ConfigMap / Service）**已经带上 Helm 归属标记**（部分接管是真实存在的中间态） |
| 3 | 承上，加 `--force-conflicts` 重跑同一条命令 | 成功，revision 2 `deployed`；`replicas` 变成 chart 的 1；线上独有字段（label `extra-label`、annotation `live-anno`、容器 env `LIVE_ONLY`）**全部保留** |
| 4 | 新命名空间，线上与 chart 声明字段一致（只多出线上独有字段），Helm 4 默认（SSA）接管 | 成功；线上独有字段保留 |
| 5 | Helm 4：`--take-ownership --server-side=false`（客户端三方合并）接管；线上 `replicas: 2`、chart 1 | 成功；`replicas` 被改成 1（**chart 覆盖线上**）；线上独有 label / annotation / env **保留（未 prune）** |
| 6 | Helm 3.19.5：同样的客户端合并接管 | 与 #5 完全一致：chart 值覆盖（2 → 1），线上独有字段保留 |
| 7 | Helm 3.19.5 与 4.3.2：`--dry-run=server --debug` | 输出只有 `COMPUTED VALUES:` / `HOOKS:` / `MANIFEST:`；**没有 `PATCH:` 段落**（dry-run 在算 patch 之前就返回了） |
| 8 | Helm 4：对象已属于 release `myapp`，换 release 名 `other` + `--take-ownership` 接管 | **不报错**，直接把归属注解改成 `other`（take-ownership 静默跳过归属校验） |
| 9 | 接管后看注解 | 多出 `meta.helm.sh/release-name` / `meta.helm.sh/release-namespace`；`kubectl.kubernetes.io/last-applied-configuration` **仍在**（Helm 不清理） |
| 10 | 接管后看字段归属 | `kubectl get -o yaml` **默认不返回 `managedFields`**，要加 `--show-managed-fields`；旧的 manager（`kubectl-client-side-apply`、`kubectl-patch`、`kubectl-label` …）都还在，Helm 是 `helm`（SSA 时 `operation=Apply`） |
| 11 | 安全回退（`kubectl apply` 备份 manifests → 去三件套 → 删 `owner=helm,name=<release>` Secret） | 成功：字段恢复（replicas 回到 2）、三件套消失、`helm list` 里 release 消失；**没有删任何对象** |

### 3.5 从二进制 / 源码里确认的字符串

```
release: not found
%s exists and cannot be imported into the current release: %w
invalid ownership metadata; %w
the server reported a conflict
```

字段管理相关符号（Helm 4 源码 `pkg/kube/client.go`）：

```
helm.sh/helm/v4/pkg/kube.upgradeClientSideFieldManager
```

Helm 4.3.2 源码里与接管相关的两处关键逻辑（核对于 GitHub tag v4.3.2）：

- `pkg/cmd/upgrade.go`：`instClient.ServerSideApply = client.ServerSideApply != "false"` —— 即 `--install` 路径上 `auto` 被折算成 **SSA 开启**。
- `pkg/action/install.go`：`updateThreeWayMergeForUnstructured := i.TakeOwnership && !i.ServerSideApply`，随后 `cfg.KubeClient.Update(toBeAdopted, resources, ...)`；`requireAdoption` 返回的是**渲染结果的副本**（`toBeAdopted`）——所以客户端模式下 `original == target`（渲染结果），没有"删除线上独有字段"的来源。

## 4. 配套工具

| 工具 | 用途 | 备注 |
|---|---|---|
| `helm template` | 离线渲染 chart，与线上对比 | 接管前必做 |
| `helm diff`（helm-diff 插件） | 渲染结果与集群实际状态的差异 | 比 `--dry-run=server` 更直观 |
| `helmify` | 把线上 YAML 反向生成 chart | 生成后必须人工整理 |
| `yq` | 过滤集群自动生成字段后做 diff | 关键工具 |
| `kubectl diff -f` | 与集群实际状态对比 | 需要集群连通 |
| `helm-secrets` / SOPS | 管理 Secret values | 接管后内容型 Secret 必须有正经来源 |
| `helm-unittest` | chart 模板单元测试 | 保真度回归测试 |
| **`scripts/helm-adopt-*.sh`** | 本套文档的配套脚本（preflight / backup / render-diff / take-ownership / label / verify / rollback / sa-debug） | 用法见 [scripts/README.md](../scripts/README.md)；每个都有 `--help` |

> `helm-diff` 与 `helm-unittest` 均为社区插件，需单独安装；
> 接管前若要用它们，先确认版本与 Helm 主版本兼容。

---

## 5. 与仓库内其它笔记的关系

| 笔记 | 关系 |
|---|---|
| [helm-sidecar](../helm-sidecar/) | sidecar 注入写法会影响 chart 保真度（Pod 模板变化 → 滚动更新） |
| [helm-render-options](../helm-render-options/) | 渲染选项（`--dry-run`、`--show-only` 等）对核对渲染结果有用 |

---

## 6. 本套文档的结论摘要

1. `helm upgrade` 报 `release: not found` 与 `helm install` 报“资源已存在”是两个问题，
   前者缺 release 记录，后者缺归属标记。
2. Helm 3.17+ / 4.x 用 `helm upgrade --install --take-ownership` 一步完成接管。
3. 更老的版本用三件套归属元数据（managed-by label + release-name / release-namespace 注解）手工打标。
4. **能否“平滑”取决于 chart 保真度**，而不取决于命令。
5. 接管前必须：备份（尤其 ConfigMap / Secret 内容）、server dry-run 审 patch、确认 hook 安全。
6. 接管后：`helm uninstall` 会删整套资源；`helm rollback` 回不到迁移前；
   必须清除所有 kubectl 直改旁路。

---

## 7. 文档索引

| # | 文档 | 什么时候看 |
|---|---|---|
| 01 | [场景拆解与状态模型](01-scenario-and-error-model.md) | 理解报错为什么发生 |
| 02 | [take-ownership 主方案](02-take-ownership.md) | 动手接管 |
| 03 | [手工打标兼容方案](03-ownership-metadata-manual-adoption.md) | Helm < 3.17 |
| 04 | [Chart 保真度](04-chart-fidelity.md) | **动手前必读** |
| 05 | [迁移 Runbook](05-migration-runbook.md) | 照着做 |
| 06 | [备选方案与取舍](06-alternatives-and-tradeoffs.md) | 选方案 |
| 07 | [风险清单](07-risks-and-pitfalls.md) | 上线前自查 |
| 08 | [参考资料](08-references.md) | 查出处 |
| 09 | [ServiceAccount 名字被加前缀](09-object-name-prefix-troubleshooting.md) | SA 名对不上 / Pod 起不来 |
| 10 | [验证配方](10-verification-recipes.md) | 想真看到"接管会改什么" |
| 11 | [接管之后](11-post-adoption-operations.md) | 漂移 / hook / SSA 切换 / 回退 / uninstall 保护 |
