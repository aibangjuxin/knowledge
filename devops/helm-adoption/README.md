# Helm 接管迁移 —— 把 `kubectl apply` 创建的资源平滑交给 Helm 管理

> **一句话结论**：**能平滑迁移，而且有官方支持**。
> Helm 3.17 起（Helm 4 沿用）提供 `--take-ownership`：
> `helm upgrade --install --take-ownership` 会把集群里**已存在**的资源接管进 release，
> 同时补齐 Helm 的归属标记，让后续 `helm upgrade` / `helm rollback` / `helm uninstall` 正常工作。
> 真正的难点不在命令，而在于 **chart 要与线上"高保真"对齐**：
> 接管时 **chart 里写了的字段会覆盖线上值**（chart 写 `replicas: 1`、线上是 2 → 接管后变 1）；
> **chart 没写的线上字段会保留**（接管不 prune —— 和普通 upgrade 行为不同）。
> **Helm 4 的坑**：`helm upgrade --install` 默认走服务端 SSA（`--server-side=auto` 在 install 路径被折算成 `true`），
> 线上值与 chart 不一致时会**硬报 conflict**；首次接管请显式加 `--server-side=false`。
> 以上结论均在真实 API server 上实测过（[08](docs/08-references.md) §3）。

---

## 场景

| 维度 | 事实 |
|---|---|
| 现状 | 某批资源用 `kubectl apply` 创建，集群里**没有**对应的 Helm release 记录 |
| 目标 | 改由 Helm 管理：之后能 `helm upgrade` / `helm rollback` / `helm uninstall` |
| 卡点 | `helm upgrade` 报 `release: not found`；`helm install` 报"资源已存在且无法导入" |
| 附加约束 | 已有服务不能中断；数据卷不能丢；回退路径必须可执行 |

---

## 为什么现在会报错：两类**正交**的错

| 现象 | 缺的是什么 | 解法 |
|---|---|---|
| `Error: release: not found` | **release 记录**：Secret `sh.helm.release.v1.<name>.v<rev>`（type `helm.sh/release.v1`） | 用 `--install` 走"首次安装"路径 |
| `Error: rendered manifests contain a resource that already exists. Unable to continue with install: Deployment "x" already exists and cannot be imported into the current release: invalid ownership metadata; ...` | **归属标记**：label `app.kubernetes.io/managed-by=Helm` + annotation `meta.helm.sh/release-name` / `meta.helm.sh/release-namespace` | `--take-ownership`（Helm 3.17+）或手工打标 |

> 第一类是"Helm 不知道有这批资源"，第二类是"Helm 看见了但不敢碰"。
> **接管 = 同时解决这两类问题**，缺一不可。
>
> 实测补充：`helm install` 失败时的错误前缀是 `Error: INSTALLATION FAILED: `，会逐个点名第一个撞上的对象；
> Helm 4 的文案是 `cannot reuse a name...`（Helm 3 是 `cannot re-use a name...`）；
> Helm 4 的 `helm list` **没有 `-a`**（默认就列出所有状态），Helm 3 才需要 `-a`。

---

## 六条路径速览

| # | 路径 | 中断 | 适用条件 | 推荐度 |
|---|---|---|---|---|
| **A** | [`helm upgrade --install --take-ownership`](docs/02-take-ownership.md) | 无 | Helm ≥ 3.17；chart 已高保真；**Helm 4 显式加 `--server-side=false`** | ⭐⭐⭐⭐⭐ |
| **B** | [手工打归属标记 + `helm upgrade --install`](docs/03-ownership-metadata-manual-adoption.md) | 无 | 老版本 Helm / 不允许加 flag | ⭐⭐⭐⭐ |
| **C** | [先删后装（干净安装）](docs/06-alternatives-and-tradeoffs.md) | 有 | 无状态资源，允许短暂中断 | ⭐⭐ |
| **D** | [GitOps 接管（Argo CD / Flux）](docs/06-alternatives-and-tradeoffs.md) | 无 | 目标形态本来就是 GitOps | ⭐⭐⭐⭐ |
| **E** | [手工伪造 release 记录](docs/06-alternatives-and-tradeoffs.md) | 无 | —— | ⭐（不推荐） |
| **F** | [混合所有权（部分资源留在 chart 外）](docs/06-alternatives-and-tradeoffs.md) | 无 | 短期过渡 | ⭐⭐（不推荐长期） |

---

## 推荐路径（决策树）

```
集群里已有资源，Helm 无 release 记录
        │
        ├─ Helm ≥ 3.17 ? ──是──► A：helm upgrade --install --take-ownership
        │        │                        │
        │        │                        └─► 先做「chart 高保真」对齐（04）
        │        │                                 │
        │        │                                 └─► 再跑迁移 runbook（05）
        │        │
        │        └─否──► B：手工打归属标记 + helm upgrade --install（03）
        │
        └─ 目标形态其实是 GitOps（Argo CD / Flux）？──是──► D
```

**推荐组合**：**A（接管）+ 04（chart 高保真）+ 05（runbook）**。
三件事的顺序不能颠倒——**chart 不保真就接管，等于用 Helm 把线上配置改坏**。

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [01-scenario-and-error-model.md](docs/01-scenario-and-error-model.md) | Helm 的状态模型（release 记录 / 归属标记 / manifest）+ 全部典型报错的根因表 | 先把"为什么会报错"搞清楚 |
| [02-take-ownership.md](docs/02-take-ownership.md) | **主方案**：`--take-ownership` 原理、完整命令序列、接管后集群发生了什么 | 要动手接管 |
| [03-ownership-metadata-manual-adoption.md](docs/03-ownership-metadata-manual-adoption.md) | 归属标记三件套的规则 + 手工打标命令（老版本兼容） | Helm < 3.17 或禁止加 flag |
| [04-chart-fidelity.md](docs/04-chart-fidelity.md) | **前置工程**：chart 为什么必须高保真、怎么从线上资源反推模板、不可变字段清单 | 写 chart / 踩坑排查 |
| [05-migration-runbook.md](docs/05-migration-runbook.md) | 端到端迁移 runbook：盘点 → 备份 → diff → dry-run → 接管 → 验证 → 回退 | 按步骤执行迁移 |
| [06-alternatives-and-tradeoffs.md](docs/06-alternatives-and-tradeoffs.md) | A~F 六条路径的完整对比矩阵 + 反向迁移（Helm → kubectl） | 做选型 |
| [07-risks-and-pitfalls.md](docs/07-risks-and-pitfalls.md) | 风险清单（数据丢失 / 回滚失效 / hook 重跑 / SSA 冲突 / uninstall 误删…）+ 迁移前必答 10 问 | 评审与排雷 |
| [08-references.md](docs/08-references.md) | 官方文档、源码位置、配套工具、本机验证记录 | 查原文 / 复核结论 |
| [09-object-name-prefix-troubleshooting.md](docs/09-object-name-prefix-troubleshooting.md) | **实战排查**：ServiceAccount（KSA）名字被加了前缀 —— 根因（fullname helper）、分层 debug、两份 SA 并存、名字固定与身份迁移 | 名字对不上 / Pod 起不来 / 拉不到镜像 |
| [10-verification-recipes.md](docs/10-verification-recipes.md) | **验证配方**：为什么 `--dry-run` 看不到 patch / 不查 conflict 与 immutable；怎么真看到"接管会改什么"（render-diff、kubectl diff、备份对比、field manager） | 想拿证据、别靠感觉 |
| [11-post-adoption-operations.md](docs/11-post-adoption-operations.md) | **接管之后**：清 last-applied、切 SSA、补跑 hook、`helm rollback` 的边界与安全回退、`uninstall` 保护（keep）、漂移检测、failed 残留收敛 | 接管完成但不放心 |
| [12-release-and-release-name.md](docs/12-release-and-release-name.md) | **概念澄清**：Release 对象是什么、`Release.Name` 作为发布"主键"的三个用途、与资源名的区别 | 刚开始理解 Helm 状态模型 |

---

## 配套脚本

`scripts/` 里是这套文档的自动化版本（每个都有 `--help`；**默认只读**，写操作要 `--apply`）：

| 脚本 | 作用 |
|---|---|
| [`scripts/helm-adopt-preflight.sh`](scripts/helm-adopt-preflight.sh) | 接管前置检查（helm 能力/版本差异、release 残留、归属三件套、第二方 field manager、chart 对象集合/hook/keep/CRD） |
| [`scripts/helm-adopt-backup.sh`](scripts/helm-adopt-backup.sh) | 接管前备份（干净 manifests / raw / ConfigMap·Secret 内容 / 归属 inventory） |
| [`scripts/helm-adopt-render-diff.sh`](scripts/helm-adopt-render-diff.sh) | **保真度对比**：chart 渲染 vs 线上 → `DIFF` / `ADD` / `KEEP-LIVE` / `IMMUTABLE` |
| [`scripts/helm-adopt-take-ownership.sh`](scripts/helm-adopt-take-ownership.sh) | 方案 A 接管（版本自适应标志；默认 dry-run + kubectl diff，`--apply` 才写） |
| [`scripts/helm-adopt-label.sh`](scripts/helm-adopt-label.sh) | 方案 B 手工打归属三件套（`--undo` / `--verify`） |
| [`scripts/helm-adopt-verify.sh`](scripts/helm-adopt-verify.sh) | 接管后验收（release 记录 / 三件套 / manifest 一致性 / 与备份逐字段对比） |
| [`scripts/helm-adopt-rollback.sh`](scripts/helm-adopt-rollback.sh) | 安全回退（不删对象、不动 PVC） |
| [`scripts/helm-sa-debug.sh`](scripts/helm-sa-debug.sh) | ServiceAccount 名字分层排查（09 的脚本版） |

用法与约定见 [scripts/README.md](scripts/README.md)。

---

## 关联笔记

- [devops/helm-sidecar](../helm-sidecar/README.md) —— Helm 渲染该放在哪一层（本组关注"谁拥有资源"，那组关注"谁渲染资源"）
- [devops/helm-render-options](../helm-render-options/README.md) —— Helm 渲染的 6 条替代路径
- [devops/kubeops](../kubeops/README.md) —— Operator 驱动 vs GitOps 驱动的交付范式对比
- [devops/app-lifecycle](../app-lifecycle/README.md) —— 应用生命周期与发布编排
- [scripts/README.md](scripts/README.md) —— 本文档配套脚本（preflight / backup / render-diff / take-ownership / label / verify / rollback / sa-debug）
