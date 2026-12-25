# Helm 接管迁移 —— 把 `kubectl apply` 创建的资源平滑交给 Helm 管理

> **一句话结论**：**能平滑迁移，而且有官方支持**。
> Helm 3.17 起（Helm 4 沿用）提供 `--take-ownership`：
> `helm upgrade --install --take-ownership` 会把集群里**已存在**的资源接管进 release，
> 同时补齐 Helm 的归属标记，让后续 `helm upgrade` / `helm rollback` / `helm uninstall` 正常工作。
> 真正的难点不在命令，而在于 **chart 必须"高保真"复刻现有资源**——
> 否则 Helm 的三方合并（Helm 3 客户端模式）或 SSA（Helm 4 `--server-side=true`）
> 会把 chart 里没写的字段**裁掉**，造成静默的配置漂移。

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

---

## 六条路径速览

| # | 路径 | 中断 | 适用条件 | 推荐度 |
|---|---|---|---|---|
| **A** | [`helm upgrade --install --take-ownership`](docs/02-take-ownership.md) | 无 | Helm ≥ 3.17；chart 已高保真 | ⭐⭐⭐⭐⭐ |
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

---

## 关联笔记

- [devops/helm-sidecar](../helm-sidecar/README.md) —— Helm 渲染该放在哪一层（本组关注"谁拥有资源"，那组关注"谁渲染资源"）
- [devops/helm-render-options](../helm-render-options/README.md) —— Helm 渲染的 6 条替代路径
- [devops/kubeops](../kubeops/README.md) —— Operator 驱动 vs GitOps 驱动的交付范式对比
- [devops/app-lifecycle](../app-lifecycle/README.md) —— 应用生命周期与发布编排
