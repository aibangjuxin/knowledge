# ADR-004 · Secret Sync 的定位（过渡桥梁，不可作为关闭依据）

| 项 | 内容 |
|----|------|
| **状态** | `Draft` |
| **日期** | 2026-06 |
| **关联** | [ADR-001](ADR-001-secret-backend-and-injection-pattern.md)、[../06-security-compliance.md](../06-security-compliance.md) §6 |

---

## 1. Context

GKE 提供 `SecretSync`（`secret-sync.gke.io/v1`）功能：控制器把 Secret Manager 中的密钥**同步成原生 Kubernetes Secret 对象**，Pod 继续用传统方式（env / volume）消费。

它与托管 add-on 的关系，官方文档写得很明确：

- add-on **不支持** "Sync as Kubernetes Secret"；
- Secret Sync 是 add-on 的**替代方案**（add-on 不可用时的退路）；
- 官方推荐："能用 add-on 就用 add-on，因为它是更安全的访问方式"；
- 官方 best practice 明确要求：把密钥同步到另一个数据存储（如 K8s Secret）前，必须评估该存储的访问控制是否被放大、访问是否可审计、静态加密与区域化是否达标。

**结论**：Secret Sync 会让集群里**真实存在** `Secret` 对象。若违规口径是"集群中不允许存在承载敏感值的 Kubernetes Secret"，Secret Sync **不满足**该口径。

## 2. Decision Drivers

1. **合规正确性**：不能让"看起来迁移了"的东西掩盖真实残留。
2. **应用现实**：部分遗留应用只支持 env 注入，短期内无法改造。
3. **可度量**：必须能回答"还剩多少未迁移、什么时候归零"。
4. **不制造新债**：过渡方案不能成为长期默认方案。

## 3. Options Considered

| 方案 | 关闭 violation | 应用改造 | 长期可维护 | 结论 |
|------|--------------|---------|-----------|------|
| ① 完全不用 Secret Sync，env 应用一律排队改造 | ✅ | 全部需改造 | ✅ | 理想但工期长，短期内无过渡手段 |
| ② **Secret Sync 仅作过渡 + 强制退出计划**（推荐） | ⚠️ 过渡期内不满足，最终满足 | 无 | ⚠️ 需治理 | **采用** |
| ③ Secret Sync 作为长期方案 | ❌ | 无 | ❌ | 拒绝 |

## 4. Decision

### 4.1 定位

1. **Secret Sync 被定义为"过渡桥梁"（transition bridge），不是目标架构。**
2. **不计入 violation 关闭证据**：证据包 E8 中单独列出，关闭申请中必须显式说明"过渡项 N 个，退出计划与到期日"。
3. 允许使用的**唯一两类场景**：
   - ① 应用硬约束只能用 env（已在台账登记改造工作量与到期日）；
   - ② Operator / Controller **必须**通过 K8s Secret API 读取（这类通常由控制器自己创建 Secret，属于另一类问题，需与安全团队单独对齐口径）。

### 4.2 启用门槛（必须同时满足）

| 门槛 | 要求 |
|------|------|
| 版本 | 集群 GKE ≥ `1.33`；gcloud ≥ `378.0.0` |
| 开关 | `gcloud container clusters update CLUSTER --enable-secret-sync [--enable-secret-sync-rotation --secret-sync-rotation-interval=60s]` |
| 身份 | SecretSync 使用的 KSA 必须对 GSM 有 `secretAccessor` |
| 命名 | 生成的 K8s Secret 名必须带前缀标记（如 `gsm-sync-`），便于审计识别 |
| 台账 | 必须登记：应用、namespace、生成的 Secret 名、owner、**退出计划与到期日**、退出条件 |
| 数量上限 | 每个集群的 SecretSync 数量设上限（建议 ≤ 集群应用总数的 20%），超限需专项评审 |

### 4.3 退出机制

```mermaid
stateDiagram-v2
  [*] --> A: 应用纳管并登记台账
  A --> B: 启用 SecretSync 作为过渡
  B --> C: 改造为 CSI 文件挂载
  C --> D: 删除 SecretSync 资源
  D --> E: 删除生成的 K8s Secret
  E --> [*]
  B --> F: 到期未改造则升级评审
  F --> A
```

1. 退出路径固定为：改造为 CSI 文件挂载（方案 A）→ `kubectl delete secretsync <name>` → 删除生成的 K8s Secret。
2. 关闭 add-on 的 Secret Sync 功能时**不会自动删除**已同步的 K8s Secret，必须手工清理。
3. 到期未退出的应用 → 升级到安全团队评审，走"风险接受"或"强制排期"，不得默认续期。

### 4.4 审计要点

- SecretSync 生成的 K8s Secret 必须在盘点脚本里被识别为"过渡项"，与"未迁移项"分开统计（[../scripts/00-inventory-k8s-secrets.sh](../scripts/00-inventory-k8s-secrets.sh) 输出会标注 usage）。
- 定期用 `kubectl get secretsync -A` 统计过渡项数量，纳入月度看板。

## 5. Compliance Impact

| 项 | 影响 |
|----|------|
| 关闭范围 | 明确：SecretSync 生成的 Secret **不计入**关闭范围 |
| 证据要求 | E8 残留清单单列过渡项，含到期日与责任人 |
| 时间维度 | 过渡期属于"已知、有限期、有责任人的例外"，需合规书面接受 |
| 最终目标 | 过渡项数量随 Wave 3 推进单调下降，Wave 4 前归零 |

## 6. Consequences

**Positive**：env 型遗留应用不必停摆；改造排期可以并行推进；不制造"假完成"。
**Negative**：过渡期内集群仍存在 K8s Secret 对象；需要额外的台账与统计；Secret Sync 功能本身也增加集群组件。
**Risks**：被当成最终方案（→ 证据包强制单列 + 数量上限 + 到期机制）；同步的 Secret 被误删导致应用挂掉（→ SecretSync 控制器会在 Secret 被删除后自动重建，但仍需监控告警）。

## 7. Validation Plan

| 验证项 | 方法 | 通过标准 |
|--------|------|----------|
| 过渡项可识别 | `kubectl get secretsync -A` 与盘点结果比对 | 数量与台账一致 |
| 命名可识别 | 所有同步 Secret 带 `gsm-sync-` 前缀 | 100% |
| 自动重建 | 删除一个同步 Secret，观察是否被重建 | 是（并有告警） |
| 单调下降 | 周度统计过渡项数量 | 逐周下降 |
| 归零 | Wave 4 前统计 | = 0（或全部转为正式豁免） |

## 8. Revisit Triggers

1. 违规口径变化（允许 SecretSync 计入关闭范围）。
2. 遗留应用改造工作量评估显著低于预期（→ 可提前取消过渡期）。
3. Secret Sync 功能被 Google 废弃或语义变更。

## 9. 评审记录

| 角色 | 姓名 | 意见 | 日期 |
|------|------|------|------|
| 合规 | | | |
| 安全负责人 | | | |
| 平台架构负责人 | | | |
