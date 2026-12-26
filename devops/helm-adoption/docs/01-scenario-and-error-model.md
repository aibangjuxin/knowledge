# 01 —— 场景拆解与 Helm 的状态模型

> **一句话结论**：`helm upgrade` 报 `release: not found` 和 `helm install` 报"资源已存在"
> 是**两个不同的问题**：前者缺的是 **release 记录**，后者缺的是 **归属标记**。
> 把这两层状态模型讲清楚，后面所有方案（接管 / 打标 / GitOps 接管）就都是它们的自然推论。

---

## 1. 场景拆成 4 个可独立回答的问题

| # | 问题 | 回答它的是什么 |
|---|---|---|
| Q1 | **集群里现在有什么？** | 资源清单（哪些是这次要接管的、哪些是别人管的） |
| Q2 | **Helm 现在知道什么？** | release 记录（有没有、有几个 revision、什么状态） |
| Q3 | **Helm 敢不敢改？** | 归属标记（managed-by label + release-name/namespace annotation） |
| Q4 | **改完之后怎么保证不漂移？** | chart 保真度 + diff 审核 + 回退路径 |

**Q2 与 Q3 正交**：Helm 完全可能"知道资源存在"（Q1 有）却"不敢改"（Q3 无），
也可能"敢改但不知道自己管过它"（Q3 有而 Q2 无，即 release 记录丢了）。
接管方案必须同时补齐 Q2 与 Q3。

---

## 2. Helm 的三层状态模型

```
┌─────────────────────────────────────────────────────────┐
│ 第 1 层：release 记录（Secret / SQL backend）             │
│   sh.helm.release.v1.<release>.v<rev>  (type helm.sh/release.v1)
│   内容：chart 元信息 + 渲染后的 manifest + values + hooks │
│   作用：Helm 知道"我上次干了什么"，才能做 三方合并 / 回滚  │
└─────────────────────────────────────────────────────────┘
              │  helm upgrade 读它做 diff；helm rollback 靠它回到旧版本
              ▼
┌─────────────────────────────────────────────────────────┐
│ 第 2 层：归属标记（写在每个被管对象上）                     │
│   label      app.kubernetes.io/managed-by = Helm          │
│   annotation meta.helm.sh/release-name    = <release>    │
│   annotation meta.helm.sh/release-namespace = <ns>       │
│   作用：决定 Helm 敢不敢覆盖一个已存在的对象              │
└─────────────────────────────────────────────────────────┘
              │
              ▼
┌─────────────────────────────────────────────────────────┐
│ 第 3 层：集群实际状态（Deployment / Service / PVC ...）    │
│   作用：真正干活的地方；Helm 只是"把它拉向 manifest"       │
└─────────────────────────────────────────────────────────┘
```

**核心认知**：**Helm 不拥有集群，它只是"带着一份 manifest 去 apply"**。
第 1 层决定它"打算改成什么样"，第 2 层决定它"敢不敢动手"，第 3 层是"动手的结果"。

---

## 3. 第 1 层：release 记录

| 项 | 事实 |
|---|---|
| 存储位置 | 默认 **Secret**，命名空间 = release 所在命名空间 |
| 命名规则 | `sh.helm.release.v1.<release-name>.v<revision>` |
| Secret type | `helm.sh/release.v1` |
| 内容 | release 的 protobuf：chart 元信息、**渲染后的 manifest**、values、hooks、状态 |
| revision 语义 | 每次 install/upgrade 产生一个新 revision；`helm history` 列出全部 |
| 备用驱动 | `HELM_DRIVER=configmap` / `sql`（Helm 3）/ Helm 4 的可插拔 storage |

> **为什么 `kubectl apply` 创建的东西没有这一层**：
> `kubectl apply` 只写第 3 层，它不认识 release 的概念，也不会生成 `sh.helm.release.v1.*` 这个 Secret。
> 所以 `helm upgrade <name> <chart>` 去查第 1 层时找不到记录 → `Error: release: not found`。

**这一层的实际影响（容易低估）**：

1. **没有 revision 1 的"迁移前"快照** → 迁移后 `helm rollback` 回不到迁移前的状态
   （第 1 层的 manifest 就是"迁移后 chart 渲染出来的东西"）。
2. **没有上一版 manifest → 没有三方合并的基准**：
   Helm 3 客户端模式下的三方合并需要"原始 manifest"才能算 diff；
   首次接管时基准退化为"线上对象"，效果是**线上有、chart 没有的字段会被删掉**（见 [04-chart-fidelity.md](04-chart-fidelity.md)）。
3. **release 记录里存着 values 和 Secret 渲染结果** → 接管后 `helm get manifest` / `helm get values` 才会正常工作，
   审计链路（谁在什么时候改了什么）才有起点。

---

## 4. 第 2 层：归属标记

| 键 | 类型 | 值 | 校验规则 |
|---|---|---|---|
| `app.kubernetes.io/managed-by` | label | `Helm` | 必须等于 `Helm`，否则拒绝导入 |
| `meta.helm.sh/release-name` | annotation | release 名 | 若存在且不等于当前 release → 拒绝 |
| `meta.helm.sh/release-namespace` | annotation | 命名空间 | 若存在且不等于当前命名空间 → 拒绝 |

**Helm 4 chart 模板里的默认写法**（`templates/_helpers.tpl`）：

```yaml
{{- define "chart.fullname" -}}
{{- .Release.Name }}-{{ .Chart.Name }}
{{- end }}

{{- define "chart.labels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
```

> `{{ .Release.Service }}` 在 CLI 下渲染为 `Helm`。
> **注意**：这个 label 是打在**对象本身**（Deployment / Service ...）上，不是 Pod 模板上；
> 打在 Pod 模板上只会触发滚动更新（见 [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)）。

**归属标记的两种来源**：

| 来源 | 谁写的 | 何时出现 |
|---|---|---|
| Helm 自动写 | Helm 自己 | 资源由 Helm 创建/更新后 |
| 手工打 | 人 / 脚本 | 接管既有资源、或 Helm 3.17 之前 |

---

## 5. 全部典型报错 → 根因 → 解法

| 你看到的报错 | 真实原因 | 解法 |
|---|---|---|
| `Error: release: not found` | 第 1 层缺失：没有 release 记录 | `helm upgrade --install`（走首次安装路径） |
| `Error: cannot re-use a name that is still in use`（Helm 3 文案）/ `Error: cannot reuse a name that is still in use`（Helm 4 去掉了连字符） | 同名 release 记录还在（可能是别的环境的残留） | 列 release 确认归属（Helm 4 直接 `helm list -n <ns>`；Helm 3 要加 `-a`）；确属残留则先 `helm uninstall` |
| `Error: rendered manifests contain a resource that already exists. Unable to continue with install: <Kind> "<name>" already exists and cannot be imported into the current release: invalid ownership metadata; ...` | 第 2 层缺失：资源没有 Helm 归属标记 | `--take-ownership`（Helm 3.17+）；或手工打标 |
| `invalid ownership metadata; label validation error: key "app.kubernetes.io/managed-by" must equal "Helm": current value is "kubectl-client"` | 资源被别的工具打过 managed-by | `--take-ownership`；或把 label 改成 `Helm` |
| `invalid ownership metadata; annotation validation error: key "meta.helm.sh/release-name" must equal "<release>": current value is "<other-release>"` | 资源名义上属于**另一个** release | `--take-ownership`（先确认那个 release 是真的不存在 / 是残留） |
| `Error: UPGRADE FAILED: ... `field is immutable`` | chart 改了不可变字段（selector / clusterIP / PVC spec ...） | chart 对齐线上原值，见 [04-chart-fidelity.md](04-chart-fidelity.md) |
| `Error: conflict occurred while applying object <ns>/<name> apps/v1, Kind=Deployment: Apply failed with 1 conflict: conflict with "kubectl-patch" using apps/v1: .spec.replicas`（Helm 4 实测原文） | **Helm 4 默认用 SSA 接管**；线上该字段由别的 field manager（kubectl apply / kubectl patch / 手工 scale …）以**不同值**持有 | 加 `--force-conflicts`（chart 值赢），或首次接管改用客户端模式 `--server-side=false`（docs/02 §6） |
| `Error: pre-upgrade hooks failed` | 迁移时 hook 会被**执行**（它以为在升级） | 首次接管加 `--no-hooks`，之后再放开 |
| `Error: timed out waiting for the condition` | `--wait` 下有资源没就绪 | 先不 wait 地接管（Helm 4 默认 `hookOnly` 本来就不等资源；Helm 3 不加 `--wait`），再单独排障；别用超时掩盖问题 |

---

## 6. 一个必须分清的区别：接管 ≠ 迁移数据

| 动作 | 接管做了什么 | 没做什么 |
|---|---|---|
| `--take-ownership` | 把对象的归属标记改成 Helm；把对象"拉向" chart 渲染结果 | **不迁移数据**：PVC 内容、ConfigMap 内容、Secret 内容都不会被"搬运" |
| 后果 | chart 里 ConfigMap 写错 → 会被覆盖成 chart 的值 | 线上手工改过的 ConfigMap 内容会被**冲掉** |

> **这是接管最大的静默风险**：ConfigMap / Secret 是**内容型**资源，
> chart 里写的是"期望内容"，Helm 会**无条件覆盖**线上内容。
> 迁移前必须把线上 ConfigMap / Secret 的**实际内容**回填进 chart（values 或 `literal` 引用），
> 否则一次接管就会把配置改回旧版本——而且看起来"一切正常"。

---

## 7. 承接本文的下一步

- 想直接动手 → [02-take-ownership.md](02-take-ownership.md)（主方案，完整命令序列）
- Helm 版本太老 → [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)
- 不确定 chart 写得对不对 → [04-chart-fidelity.md](04-chart-fidelity.md)（**建议先看这个**）
- 要完整流程 → [05-migration-runbook.md](05-migration-runbook.md)