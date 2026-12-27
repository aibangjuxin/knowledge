# ADR-005 · 防回流准入控制

| 项 | 内容 |
|----|------|
| **状态** | `Draft` |
| **日期** | 2026-06 |
| **关联** | [ADR-001](ADR-001-secret-backend-and-injection-pattern.md)、[../04-implementation-plan.md](../04-implementation-plan.md) Wave 4 |

---

## 1. Context

迁移完成后，最大的长期风险是 **回流（regression）**：新应用或新同事继续创建原生 Kubernetes Secret，violation 半年后原样复活。

仅靠"规范 + 培训 + 评审"无法长期保证；必须由**集群侧强制**阻断。

## 2. Decision Drivers

1. **强制性**：必须在 API 层面拒绝，而不是靠自觉。
2. **平滑上线**：先观察再拦截，避免误伤存量（尤其是系统控制器生成的 Secret）。
3. **可豁免但不可永久**：豁免必须有 owner、理由、到期日。
4. **左移**：在 CI 阶段就拦住提交，而不是等到部署失败。
5. **多集群一致**：同一套规则在所有目标集群生效。

## 3. Options Considered

| 方案 | 强制力 | 运维成本 | 误伤风险 | 结论 |
|------|-------|---------|---------|------|
| ① **GKE Policy Controller / OPA Gatekeeper 准入规则**（推荐） | ✅ API 拒绝 | 低（托管） | 可控（先 dryrun） | **采用** |
| ② 仅 CI 校验（渲染结果里出现 `kind: Secret` 就失败） | ⚠️ 可被绕过 | 低 | 无 | **作为补充**，不能单独使用 |
| ③ 仅靠规范/评审/培训 | ❌ | 低 | 高 | 拒绝 |
| ④ RBAC 收紧到"不能创建 Secret" | ⚠️ 粒度粗，控制器易受影响 | 中 | 中 | 作为辅助手段 |

## 4. Decision

1. **双层防护**：
   - **集群侧（强制）**：Policy Controller / OPA Gatekeeper 规则拒绝创建承载敏感值的 `Secret` 对象；
   - **流水线侧（左移）**：CI 静态检查，渲染/模板中出现 `kind: Secret` 即失败。
2. **上线顺序**：`audit`（或 Gatekeeper 的 `dryrun`）运行 ≥ 1 周，产出违规清单并清零 → 再切 `deny`/`enforce`。
3. **豁免机制**：任何豁免必须记录 `owner`、`理由`、`到期日`、`复核人`；每月复核，到期自动失效。
4. **规则范围**：
   - 拒绝 `kind: Secret` 中承载业务敏感值的对象；
   - **豁免**：Kubernetes 控制器自动生成的类型（如 `kubernetes.io/service-account-token`）、Helm release 存储、CI 临时对象（需带到期标签）。
   - `kubernetes.io/dockerconfigjson`（imagePullSecrets）单独决策：镜像仓库凭据是否纳入本次范围，需安全团队定口径（通常需要一并迁移，否则无法完全禁止 `Secret`）。

### 4.1 规则示例（Gatekeeper Constraint）

```yaml
apiVersion: constraints.gatekeeper.sh/v1beta1
kind: K8sDenySecret
metadata:
  name: deny-kubernetes-secret
spec:
  enforcementAction: deny        # 观察期用 dryrun
  match:
    kinds:
    - apiGroups: [""]
      kinds: ["Secret"]
  excludedNamespaces:
  - kube-system
  - kube-public
  - kube-node-lease
  parameters:
    allowedTypes: []             # 按需放行的类型
```

### 4.2 流程

```mermaid
flowchart LR
  A["CI: 渲染清单<br/>命中 kind: Secret → 失败"] --> B["Argo CD / Helm<br/>提交集群"]
  B --> C{"准入策略"}
  C -->|"audit 期"| D["记录违规<br/>生成清单"]
  D --> E["逐项清理或补豁免"]
  E --> F["切 enforce"]
  C -->|"enforce 后"| G["拒绝创建<br/>返回策略错误"]
  G --> H["修正清单<br/>或申请临时豁免"]
  H --> A
```

## 5. Compliance Impact

- 满足 Exit Criteria #5"可防回流"。
- 证据：E6（准入策略配置 + dryrun 报告 + enforce 后的拒绝记录）。
- 豁免清单并入 E8，随 violation 关闭一并提交。

## 6. Consequences

**Positive**：违规无法静默回归；CI 左移减少返工；规则可集中管理。
**Negative**：可能误伤存量与第三方控制器；需要维护豁免清单；CI 规则需要推广到所有 chart 仓库。
**Risks**：策略上线误伤生产（→ 先 audit 一周、分批切 enforce）；豁免变成永久漏洞（→ 到期日 + 月度复核）；CI 规则漏配仓库（→ 清单化治理）。

## 7. Validation Plan

| 验证项 | 方法 | 通过标准 |
|--------|------|----------|
| audit 干净 | audit 期跑满一周 | 新增违规数 = 0 |
| enforce 生效 | 尝试创建 Secret | 被拒绝，错误信息指向策略 |
| 豁免可控 | 抽查豁免项 | 每项有 owner 与未过期到期日 |
| CI 生效 | 提交一个含 `kind: Secret` 的 PR | 流水线失败 |
| 不误伤 | 观察系统控制器创建 | 正常（已豁免类型） |

## 8. Revisit Triggers

1. 出现必须创建 K8s Secret 的官方组件且无法豁免。
2. 违规口径扩展到其它资源类型（如 ConfigMap 中的敏感值）。
3. 多集群引入统一策略分发（如 GitOps 策略仓库）。

## 9. 评审记录

| 角色 | 姓名 | 意见 | 日期 |
|------|------|------|------|
| 安全负责人 | | | |
| 合规 | | | |
| 平台架构负责人 | | | |
| CI owner | | | |
