# ADR-002 · 运行时身份模型（WI Federation principal vs GSA）

| 项 | 内容 |
|----|------|
| **状态** | `Draft` |
| **日期** | 2026-06 |
| **关联** | [ADR-001](ADR-001-secret-backend-and-injection-pattern.md)、[../05-runbook-commands.md](../05-runbook-commands.md) §2.4/§3 |

---

## 1. Context

CSI 挂载与 SDK 直读都需要"以谁的身份去读 Secret Manager"。GKE 上有三种可选身份形态：

| 形态 | 说明 |
|------|------|
| ① **WI Federation 的 KSA principal**（新模式） | KSA 直接映射为 GCP 主体，IAM 绑定 `principal://...`，**不需要 GSA、不需要 key 文件** |
| ② legacy Workload Identity（KSA → GSA） | KSA 加注解 `iam.gke.io/gcp-service-account=<gsa>`，Pod 换取 GSA 的短期 token |
| ③ 直接下发 GSA key | 把 JSON key 塞进 K8s Secret —— **本次迁移要消灭的对象**，禁止 |

现状问题：仓库既有规范（[../../sa-secret-manage.md](../../sa-secret-manage.md)）使用"每个 API 一个 RT GSA"的模型；随着迁移推进，同一批应用会同时存在②和①两种绑定方式，容易造成"一个 GSA 被多个应用共享"的权限放大。

## 2. Decision Drivers

1. 密钥权限能否**精确绑定到单个应用**（而不是一个被共享的 GSA）。
2. 是否彻底消除**长期存在的凭证文件**（key JSON）。
3. 审计日志里能否**直接看到 Kubernetes 身份**。
4. 与 Google 官方的 Secret Manager 授权示例一致（官方给出的就是 principal URI 形式）。
5. 存量 GSA 是否需要一次性清理。

## 3. Options Considered

| 维度 | ① WI Federation principal | ② legacy WI（KSA→GSA） | ③ GSA key 文件 |
|------|---------------------------|------------------------|------------------|
| 权限粒度 | KSA（namespace 级身份） | GSA（常被多应用共享） | GSA |
| 密钥文件 | 无 | 无 | **有** |
| 审计可读性 | 日志主体即 KSA principal | 主体是 GSA，需反查 KSA | 主体是 GSA |
| 官方推荐 | ✅ GSM 文档示例即 principal | 兼容但非首选 | ❌ 官方 best practice 明确不推荐 |
| 迁移改动 | 新增 principal 绑定；老应用若已有 GSA 注解可并存 | 保留现状 | 禁止 |

## 4. Decision

1. **新迁移一律使用 ① WI Federation 的 KSA principal** 作为 Secret Manager 的 IAM 主体。
2. **每个应用使用独立的 KSA**（per-app，不共用 namespace 级默认 SA）。
3. IAM 绑定粒度：**在单个 Secret 上**授予 `roles/secretmanager.secretAccessor`，不在项目/文件夹级授予。
4. 运行时身份**不得**持有 `roles/secretmanager.admin` / `editor` / `secretVersionManager`；"能改版本"与"能读值"分离（改版本用 `secretVersionAdder` 或 `secretVersionManager`）。
5. legacy 形态②**允许保留**给尚未改造的存量应用，但每个 GSA 必须登记其消费者清单；共享 GSA 必须拆分。
6. 形态③（key 文件）**禁止**；发现即列入 violation 残留项。

### 4.1 principal URI 规范（易错点）

```
principal://iam.googleapis.com/projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/<PROJECT_ID>.svc.id.goog/subject/ns/<NAMESPACE>/sa/<KSA_NAME>
```

- `<PROJECT_NUMBER>` 是**项目数字 ID**，不是项目 ID —— 这是最常见的授权失败原因。
- pool 属于**集群所在项目**；secret 可以位于另一个项目（跨项目时在 secret 所在项目上授权，principal 仍用集群项目的 pool）。
- 授权命令：

```bash
gcloud secrets add-iam-policy-binding $SECRET_NAME \
  --project=$GSM_PROJECT_ID \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/$PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"
```

### 4.2 身份与权限模型

```mermaid
graph LR
  KSA1["KSA app-a-ksa<br/>(独立)"]
  KSA2["KSA app-b-ksa<br/>(独立)"]
  S1["secret: app-a-password<br/>secretAccessor → KSA1"]
  S2["secret: app-b-api-key<br/>secretAccessor → KSA2"]
  S3["secret: shared-db-password<br/>secretAccessor → KSA1, KSA2"]
  KSA1 --> S1
  KSA2 --> S2
  KSA1 --> S3
  KSA2 --> S3
  ADD["运维/发布组<br/>secretVersionAdder<br/>(只加版本, 不读值)"]
  ADD -.-> S3
  AUD["Audit Log<br/>principal = KSA"]
  S1 -.-> AUD
  S2 -.-> AUD
  S3 -.-> AUD
```

## 5. Compliance Impact

- 密钥级审计：审计日志主体直接是 KSA principal，无需反查映射表。
- 最小权限：单 secret 粒度 + per-app KSA，namespace 级共享 SA 被禁止。
- 消除长期凭证：无 key 文件、无需要轮换的长期密钥。
- 残留 GSA 需有消费者清单与清理时间表（证据包 E4/E8）。

## 6. Consequences

**Positive**：权限不放大、审计直接、无需管理 key 文件、与官方文档一致。
**Negative**：每个应用要建 KSA 并做一次授权绑定（可用 [../scripts/01-create-sm-secrets.sh](../scripts/01-create-sm-secrets.sh) 批量幂等完成）；legacy GSA 的存量需要清理排期。
**Risks**：principal 写错（project id vs number）→ 用脚本统一生成 + probe Pod 验证；共享 KSA → 审计时检查 SA 复用。

## 7. Validation Plan

| 验证项 | 方法 | 通过标准 |
|--------|------|----------|
| 授权生效 | probe Pod 读文件 | 成功挂载 |
| 无过宽绑定 | `gcloud secrets get-iam-policy` 逐个检查 | 仅含预期主体，且在 secret 资源级 |
| 无残留 deleted 主体 | IAM policy 中搜索 `deleted:` | 为 0 |
| 运行时角色收敛 | 检查运行时 principal 的角色集合 | 无 admin/editor |
| 审计可归因 | 查 AccessSecretVersion 日志 | 含 KSA principal |

## 8. Revisit Triggers

1. Google 变更 principal URI 格式或 WI Federation 行为。
2. 组织政策要求使用 GSA 集中托管身份（如需要统一停用）。
3. 出现需要跨集群/跨 fleet 复用身份的 Fleet Workload Identity 正式方案。

## 9. 评审记录

| 角色 | 姓名 | 意见 | 日期 |
|------|------|------|------|
| IAM 管理员 | | | |
| 安全负责人 | | | |
| 平台架构负责人 | | | |
