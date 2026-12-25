# 07 —— 风险清单与避坑指南

> 接管迁移的失败模式大多是**静默**的：命令返回 0，业务却已经不对了。
> 这一篇是"迁移前必须逐条确认"的清单。

---

## 1. 静默风险（最危险）

### 1.1 ConfigMap / Secret 内容被覆盖

| 项 | 说明 |
|---|---|
| 现象 | chart 里的配置覆盖了线上被改过的配置，**命令成功** |
| 原因 | Helm 对内容型资源做无条件覆盖，不做 diff 保护 |
| 后果 | 服务重启后读到旧配置；连接串、证书、白名单全被改回去 |
| 预防 | 迁移前导出线上 `data` 逐字节回填进 chart（见 [04](04-chart-fidelity.md) §2.3） |
| 检测 | 接管后对比 ConfigMap 内容哈希 |

```bash
kubectl get cm -n <ns> -o jsonpath="{range .items[*]}{.metadata.name}{"\t"}{.data}{"\n"}{end}" | md5
```

### 1.2 字段被 prune（客户端模式下掉字段）

| 项 | 说明 |
|---|---|
| 现象 | 线上对象上有、chart 里没有的字段消失（例如手工加的 `nodeSelector`、sidecar） |
| 原因 | 客户端 apply 以 live 为 base 做 strategic merge patch，chart 未声明的字段被删 |
| 后果 | sidecar 容器消失 → 服务行为改变 |
| 预防 | chart 完整描述线上现状；或用服务端模式（`--server-side=true`） |
| 检测 | `--dry-run=server --debug` 的 PATCH 段落 |

### 1.3 名字不一致导致重复资源

| 项 | 说明 |
|---|---|
| 现象 | 集群里同时存在 `myapp` 和 `myapp-myapp` 两套 Deployment |
| 原因 | chart 的 fullname helper 与线上命名规则不同 |
| 后果 | 两个 Deployment 抢同一个 Service 后端，流量随机打到两边 |
| 预防 | 接管前对比 `helm template` 输出的对象名与线上对象名（见 [04](04-chart-fidelity.md) §4） |

### 1.4 Pod 模板标签变化触发滚动更新

| 项 | 说明 |
|---|---|
| 现象 | 接管命令刚执行完，Pod 就开始重建 |
| 原因 | `app.kubernetes.io/managed-by` 被写进了 `spec.template.metadata.labels` |
| 后果 | 业务短暂中断（本以为接管是零影响的） |
| 预防 | `managed-by` 只打在**对象**的 `metadata.labels`，不进 Pod 模板 |

### 1.5 hook 被真的执行

| 项 | 说明 |
|---|---|
| 现象 | 接管时触发了数据迁移脚本 / 清理脚本 / 重启脚本 |
| 原因 | 没有历史 release → Helm 走 install 路径 → pre-install / post-install hook 会执行 |
| 后果 | 数据被处理、缓存被清、副本被重启 |
| 预防 | 第一次接管一律加 `--no-hooks`；接管成功后再单独跑一次带 hook 的 upgrade 验证 |

---

## 2. 显性失败（会报错，但处理方式容易搞错）

| 报错 | 根因 | 正确处理 | 错误处理（不要做） |
|---|---|---|---|
| `field is immutable` | 改了 selector / clusterIP / storageClassName | 把 chart 改成与线上一致 | 加 `--force` 删了重建 |
| `the server reported a conflict` | SSA 字段归属冲突 | 改客户端模式，或 `--force-conflicts` | 忽略冲突硬上 |
| `cannot re-use a name that is still in use` | 同名 release 残留 | `helm list -a` 查；残留就 `--replace` 或先 uninstall | 随便换个 release 名 |
| `timed out waiting for the condition` | 资源没就绪 | 先 `--wait=false` 接管，再排障 | 加长 timeout 硬等 |
| `pre-upgrade hooks failed` | hook 出错 | `--no-hooks` 先接管，单独修 hook | 反复重跑 |

---

## 3. 接管之后的风险

### 3.1 `helm uninstall` 会删掉所有被管对象

接管后，`helm uninstall <release>` = **删除整个应用**。
在 kubectl 时代，"删掉一个资源"只是删一个资源；现在一次命令删一整套。

**必须在接管前决定**：

| 资源 | 建议 |
|---|---|
| PVC | 加注解 `helm.sh/resource-policy: keep` |
| 数据型 Secret（外部注入的） | 加注解 `helm.sh/resource-policy: keep` |
| 外部创建的 Ingress / DNS 记录 | 明确不纳入 chart，或 keep |

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  annotations:
    helm.sh/resource-policy: keep
```

### 3.2 `helm rollback` 回不到迁移前

接管后的 revision 1 = **接管后的状态**，不是迁移前的状态。
想回到迁移前，只能用阶段 2 的备份手工恢复。

### 3.3 有人还在用 kubectl 直改

接管后如果还有人跑 `kubectl apply` 改这些资源：

- 客户端模式下，kubectl apply 会把 Helm 的字段改回去，Helm 下次 upgrade 又改回来 → **来回拉锯**。
- GitOps 控制器（Argo CD / Flux）同理，会和 Helm 争夺所有权。

**对策**：

1. 迁移后删掉所有旧的 apply 入口（脚本 / Jenkins job / Makefile target）。
2. 用 RBAC 限制能改这些资源的账号（把写权限收敛到 CI 身份）。
3. 加检测：定期检查这些对象的 `managed-by` 是否仍为 Helm、是否发生漂移。

---

## 4. 迁移前必答的 10 个问题

| # | 问题 | 不满足怎么办 |
|---|---|---|
| 1 | chart 渲染结果与线上**逐字段**一致了吗？ | 不一致就不要接管，先修 chart |
| 2 | ConfigMap / Secret 的真实内容已回填进 chart 了吗？ | 没有就先回填 |
| 3 | 对象名字和线上完全一致吗？ | 改 fullname helper |
| 4 | 有第二个控制器在管这些资源吗？ | 先决定谁接管 |
| 5 | hook 在 install 路径下执行安全吗？ | 不安全就 `--no-hooks` |
| 6 | 哪些对象在 uninstall 时必须保留？ | 加 `helm.sh/resource-policy: keep` |
| 7 | 接管失败能重试吗（幂等）？ | 用 `--take-ownership`（幂等） |
| 8 | 回退方案是什么，备份在哪？ | 没备份就不要开始 |
| 9 | 接管窗口有多长？会不会超过业务敏感期？ | 挑窗口 |
| 10 | 谁来做接管后第一次正式 upgrade？ | 明确责任人 |

---

## 5. 接管后监控

```bash
# 5.1 漂移检测：Helm 记录与线上不一致
helm get manifest <release> -n <ns> > /tmp/helm-manifest.yaml
kubectl diff -f /tmp/helm-manifest.yaml || echo "有漂移"

# 5.2 归属标记是否还在
kubectl get deploy -n <ns> -o jsonpath="{range .items[*]}{.metadata.name}{" -> "}{.metadata.labels.app\.kubernetes\.io/managed-by}{"\n"}{end}"

# 5.3 release 健康
helm status <release> -n <ns>
```

---

## 6. 一页速查

```
静默风险：ConfigMap 覆盖 / 字段 prune / 重复资源 / 滚动更新 / hook 执行
显性失败：immutable / SSA 冲突 / release 名占用 / wait 超时 / hook 失败
接管之后：uninstall 删全套 / rollback 回不到迁移前 / 旁路 kubectl 拉锯
```

---

## 7. 相关文档

- [04-chart-fidelity.md](04-chart-fidelity.md)（保真度检查）
- [05-migration-runbook.md](05-migration-runbook.md)（流程）
- [06-alternatives-and-tradeoffs.md](06-alternatives-and-tradeoffs.md)（方案取舍）