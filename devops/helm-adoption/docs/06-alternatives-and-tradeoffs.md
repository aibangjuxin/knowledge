# 06 —— 备选方案与取舍

> 主方案是 **\`helm upgrade --install --take-ownership\`**（[02](02-take-ownership.md)）。
> 这一篇列出其它可行路径，以及什么时候它们比主方案更合适。

---

## 1. 方案总览

| # | 方案 | 一句话 | 适合场景 | 风险 |
|---|---|---|---|---|
| A | \`--take-ownership\` 接管 | 让 Helm 直接纳管既有资源 | 常规迁移，Helm ≥ 3.17 | 依赖 chart 保真 |
| B | 手工打归属标记 | 自己写 label/annotation，再普通 upgrade | Helm < 3.17、批量自动化 | 打错就错在集群里 |
| C | 删了重装 | 先删旧资源，再 \`helm install\` | 资源可重建、数据在外部 | **有中断**；PVC/数据没了 |
| D | GitOps 接管（Argo CD / Flux） | 让 GitOps 控制器纳管，Helm 只做模板渲染 | 已有 GitOps 体系 | 需改控制器配置 |
| E | 伪造 release 记录 | 手写 \`sh.helm.release.v1.*\` Secret | 需要"历史版本"语义 | ❌ 极脆，**不推荐** |
| F | 混合所有权 | 部分资源 Helm 管，部分保留 kubectl | 边界清晰的小场景 | 长期维护成本高 |

---

## 2. A —— take-ownership（推荐）

见 [02-take-ownership.md](02-take-ownership.md)。

**优点**：一步到位、幂等、失败可重试、Helm 从此有完整 release 记录。
**缺点**：要求 chart 高保真；Helm ≥ 3.17。

---

## 3. B —— 手工打标

见 [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)。

**优点**：全版本可用、可脚本化、批量。
**缺点**：需要自己维护三件套；批量选择器选错会误伤。

---

## 4. C —— 删了重装（fallback）

\`\`\`bash
# 1) 导出需要保留的东西（数据、配置）
kubectl get cm,secret -n <ns> -o yaml > keep.yaml

# 2) 删除旧资源
kubectl delete deploy/<name> svc/<name> ... -n <ns>

# 3) 全新安装
helm install <release> <chart-dir> -n <ns>

# 4) 恢复数据
kubectl apply -f keep.yaml   # ⚠️ 会把 Helm 管的 ConfigMap 抢回去 → 不推荐
\`\`\`

**适用**：资源完全可重建（无状态服务），且能接受一次短暂中断。
**不适用**：有状态服务、对外流量不能断。

> **更安全的变体**：只删"会冲突的部分"（比如只删 Deployment 让它重建），保留 Service / PVC。

---

## 5. D —— GitOps 接管

如果集群里已经在用 Argo CD 或 Flux，**让 GitOps 侧接管**通常比抢给 Helm 更合理：

\`\`\`
Argo CD: 让 Argo CD 管理该 Application（它会自己写归属标记），
         或把 tracking method 从 manual 改成 selfHeal

Flux:    把资源纳入 Flux 的 kustomization，
         Flux 用 server-side apply 接管（kustomize controller 的 field manager）
\`\`\`

| 维度 | Helm 接管 | GitOps 接管 |
|---|---|---|
| 谁是唯一写者 | Helm | Argo CD / Flux |
| Helm 还能用吗 | 能，但要和 GitOps 分工 | ❌ 不要同时用 |
| 与现有体系契合 | 需要新引入 Helm | 复用现有 |
| 谁做 diff 审核 | \`helm upgrade --dry-run\` | PR review + drift detection |

**关键**：GitOps 控制器通常**不检查** \`meta.helm.sh/release-name\`，
所以它接管 \`kubectl apply\` 创建的资源**通常不需要任何手工操作**——
这其实是"从 kubectl apply 迁移"最省事的路径（如果本来就有 GitOps）。

---

## 6. E —— 伪造 release 记录（不推荐）

有人会手工构造 \`sh.helm.release.v1.<name>.v1\` Secret，让 Helm "以为"自己管过。

\`\`\`bash
# ❌ 不要这样做
kubectl create secret generic sh.helm.release.v1.myapp.v1 \
  --type helm.sh/release.v1 --from-file=release=/path/to/protobuf
\`\`\`

**为什么不推荐**：

1. release 记录是 **protobuf**（gzip 压缩），手写极其容易出错。
2. 内容必须包含**完整的渲染后 manifest**，否则首次 upgrade 的 diff 基准是错的 → 掉字段。
3. Helm 4 的 storage 格式仍在演进，写出来的记录可能不被识别。
4. 出错时没有任何好排查的错误信息。

> **正确做法**：让 Helm 自己生成这条记录——即 \`helm upgrade --install\`（它会写 v1）。
> 不存在"手工造一条能用的记录"这种做法。

---

## 7. F —— 混合所有权

**可行但要明确边界**：

\`\`\`
Helm 管的：Deployment / Service / Ingress / HPA  （有版本、需要频繁改的）
kubectl 管的：一次性初始化 Job、临时调试资源、别的团队的资源
\`\`\`

**规则**：

- 同一个对象**只能有一个写者**，不存在"Helm 管一部分字段"。
- 混合的边界必须写进文档（"这些资源是 kubectl 管的，不要动"）。
- 长期看，混合会增加认知负担；新资源一律 Helm。

---

## 8. 反向迁移：Helm → kubectl apply

如果将来要退回：

\`\`\`bash
# 1) 导出 Helm 管理的 manifest（模板变量已展开）
helm get manifest <release> -n <ns> > all.yaml
helm get values <release> -n <ns> -a > values.yaml

# 2) 清理 Helm 归属标记，避免 kubectl apply 与 Helm 混淆
kubectl get deploy,svc,cm,secret -n <ns> -o name | xargs -n1 kubectl label --overwrite app.kubernetes.io/managed-by-

# 3) 卸载（⚠️ 会删除资源）
helm uninstall <release> -n <ns>
\`\`\`

**更安全的做法**：先给需要保留的对象加 \`helm.sh/resource-policy: keep\` 注解，
再 \`helm uninstall\`——它们会被保留。

> 这个注解应该**在接管前**就想到：
> 哪些资源在 \`helm uninstall\` 时必须保留？（典型：PVC、外部创建的 Secret）

---

## 9. 决策树

\`\`\`
开始
 │
 ├─ 集群里已有 Argo CD / Flux 在管这些资源？
 │    └─ 是 → 方案 D：让 GitOps 接管，Helm 只做渲染
 │
 ├─ 资源有状态 / 不能中断？
 │    └─ 是 → 方案 A/B（原地接管，零中断）
 │
 ├─ Helm 版本 >= 3.17？
 │    ├─ 是 → 方案 A（--take-ownership）
 │    └─ 否 → 方案 B（手工打标）
 │
 └─ 资源完全可重建且能接受中断？
      └─ 方案 C（删了重装，最干净）
\`\`\`

---

## 10. 相关文档

- [02-take-ownership.md](02-take-ownership.md)
- [03-ownership-metadata-manual-adoption.md](03-ownership-metadata-manual-adoption.md)
- [05-migration-runbook.md](05-migration-runbook.md)
- [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)
