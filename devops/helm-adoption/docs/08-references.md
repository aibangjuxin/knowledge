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

| 项 | 结果 |
|---|---|
| 验证日期 | 2026-12-25 |
| 平台 | macOS（arm64） |
| Helm | **v4.3.2**，`/opt/homebrew/bin/helm` |
| kubectl | 已安装，但本机**无可达集群**（`kubectl cluster-info` 超时） |

### 3.1 从 `helm install --help` 读到的事实

```
--take-ownership    if set, install/upgrade will ignore the check
                    for helm annotations and take ownership of the existing resources
```

`helm upgrade --help` 中同样存在该标志。

### 3.2 Helm 4 专有 / 改名的标志

| 新用法 | 旧用法（Helm 3） | 说明 |
|---|---|---|
| `--server-side=auto` / `true` / `false` | `--server-side`（bool） | 默认 `auto`：沿用上一版 release 的 apply 方式 |
| `--force-conflicts` | 无 | SSA 冲突时强制覆盖 |
| `--force-replace` | `--force` | 强制删除重建资源 |
| `--rollback-on-failure` | `--atomic` | 失败自动回滚 |
| `--dry-run=none` / `client` / `server` | `--dry-run`（bool） | `server` 才会访问集群 |
| `--skip-crds` | `--skip-crds` | 跳过已存在的 CRD |
| `--replace` | 无 | 复用处于 uninstalled 状态的 release 名 |
| `--no-hooks` | `--no-hooks` | 不执行 hooks |

### 3.3 从二进制里确认的错误串

```
release: not found
%s exists and cannot be imported into the current release: %w
invalid ownership metadata; %w
the server reported a conflict
```

以及字段管理相关符号：

```
helm.sh/helm/v4/pkg/kube.upgradeClientSideFieldManager
```

---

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
