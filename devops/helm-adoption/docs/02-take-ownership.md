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

第 3 步是重点：**它不只"打标签"，它还会改资源**。
改哪些字段取决于 apply 模式（见 [04-chart-fidelity.md](04-chart-fidelity.md) 的三方合并分析）。

---

## 2. 完整命令序列

### 步骤 0：确认前置条件

```bash
# Helm 版本必须 >= 3.17
helm version

# 集群里到底有什么（Q1）
kubectl get deploy,sts,ds,svc,ingress,pvc,cm,secret -n <ns> -o wide

# Helm 现在的认知（Q2）——有没有同名 release 的残留记录
helm list -n <ns> -a
helm history <release> -n <ns>   # 若报 release: not found，说明第 1 层确实缺失

# 目标资源的归属标记现状（Q3）
kubectl get deploy <name> -n <ns> \
  -o jsonpath="{.metadata.labels}{"\n"}{.metadata.annotations}{"\n"}"
```

> **`helm list -a` 必须看**：如果同名 release 以 `uninstalled` 状态残留，
> `helm upgrade` 会报 `cannot re-use a name that is still in use`；
> 此时可以用 `helm upgrade <release> <chart> --replace` 复用这个名字，
> 或者确认是残留后 `helm uninstall <release> -n <ns>` 清掉再接管。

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

### 步骤 2：dry-run 预览（server 模式，最关键的一步）

```bash
helm upgrade <release> <chart-dir> \
  --install \
  --take-ownership \
  --dry-run=server \
  --namespace <ns> \
  --debug
```

**必须用 `--dry-run=server`，不能用 `client`**：

| 模式 | 会不会访问集群 | 能看出什么 |
|---|---|---|
| `--dry-run=client` | 否 | 只渲染 chart，**看不到集群里的实际对象**，也看不到 patch 结果 |
| `--dry-run=server` | 是（只读） | 服务端做一次 dry-run apply，返回**真实的 patch 内容** |

`--debug` 会把服务端返回的 patch 打到 stdout，**逐行看**：
凡是出现在 patch 里、但你**没打算改**的字段，都是 chart 不保真的证据 → 回 [04-chart-fidelity.md](04-chart-fidelity.md) 修 chart。
**不要带着"不确定会不会改"的 chart 直接接管。**

### 步骤 3：真正接管

```bash
helm upgrade <release> <chart-dir> \
  --install \
  --take-ownership \
  --namespace <ns> \
  --history-max 20 \
  --timeout 10m \
  --no-hooks \          # ← 第一次接管务必带上
  --wait=false          # ← 第一次接管建议先不 wait

  # 若已存在同名 release 残留：
  # --replace

  # 仅在确认无 SSA 字段冲突时使用：
  # --force-conflicts
```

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

# 4.4 除了标记，没有非预期改动
kubectl get deploy,svc,cm,secret -n <ns> -o yaml > backup-after.yaml
diff <(grep -v "meta.helm.sh\|managed-by\|kubectl.kubernetes.io/last-applied" backup-before.yaml) \
     <(grep -v "meta.helm.sh\|managed-by\|kubectl.kubernetes.io/last-applied" backup-after.yaml)

# 4.5 幂等性：再 upgrade 一次，应该没有任何实质变更
helm upgrade <release> <chart-dir> -n <ns> --dry-run=server --debug
```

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
| 某个资源 apply 失败（前面几个已成功） | **部分接管**：部分对象已有 Helm 标记，release 记录可能是 `failed` | `helm list -a` 看状态；修正 chart 后 `helm upgrade --install --take-ownership` 重跑（幂等，可反复重试） |
| `--wait` 超时 | 资源已创建但不 Ready | 先 `--wait=false` 接管，再单独排障 |
| hook 失败 | 资源可能已创建，hook 状态 `failed` | `--no-hooks` 重跑；修 hook 后 `helm upgrade` |

> **好消息**：`--take-ownership` 接管是**幂等**的。
> 失败后修好问题直接重跑同一条命令即可，不需要先清理。

### 5.2 接管成功但结果不对（回退）

**接管后不能靠 Helm 回退到迁移前**——因为迁移前的状态从未进入过 release 记录。
唯一可靠的回退手段是**步骤 1 的备份**：

```bash
# 1) 删掉 Helm 刚纳管的对象（按备份里的清单逐个删，别整目录删）
kubectl delete deploy/<name> svc/<name> ... -n <ns>

# 2) 清掉 release 记录（否则下次接管会撞 "cannot re-use a name"）
helm uninstall <release> -n <ns> --no-hooks

# 3) 用备份恢复原始对象
kubectl apply -f backup-before.yaml
```

> **顺序很重要**：先删对象、再删 release 记录。
> 反过来做的话，`helm uninstall` 会把对象删掉，然后 `kubectl apply` 又建回来——
> 看似恢复了，其实 Deployment 的 `resourceVersion`、PVC 的绑定关系已经变了。

---
---

## 6. 版本差异

| 特性 | Helm 3.0–3.16 | Helm 3.17 | Helm 4.x |
| |---|---|---|---|
| `--take-ownership` | ❌ | ✅ | ✅ |
| `--force-conflicts` | ❌ | ❌ | ✅ |
| `--server-side` | ❌（只有 bool） | ❌（只有 bool） | ✅（tri-state: auto） |
| `--force` 强制替换 | ✅ | ✅ | ⚠️ 改名 `--force-replace` |
| `--atomic` | ✅ | ✅ | ⚠️ 改名 `--rollback-on-failure` |
| `--dry-run` | bool | bool | ✅ 可选 `none`/`client`/`server` |

**在 Helm 3.17 上**：`--take-ownership` 已可用，但 `--force-conflicts` 还没有，
遇到 SSA 冲突只能改用客户端模式（`--server-side=false`）。

**在 Helm 4 上**：`--server-side` 默认 `auto`，即**沿用上一次 release 的 apply 方式**；
第一次接管没有"上一次"，默认走客户端模式（patch 语义），
这正是最保守、diff 最清晰的行为。若要显式指定：`--server-side=false`。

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
- 完整流程（含验收） → [05-migration-runbook.md](05-migration-runbook.md)
- 风险清单 → [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)