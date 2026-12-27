# ADR 索引（本目录）

> 本目录是《GKE Kubernetes Secret → Google Secret Manager 迁移》方案的**决策记录（ADR, Architecture Decision Record）**。
> 用途：提交安全 / 合规 / 架构评审时逐条过；评审通过后每条 ADR 状态改为 `Accepted` 并归档。
> 事实依据：所有涉及 Google 平台行为的结论均已对照官方文档核对，链接见 [../08-references.md](../08-references.md)。

---

## 1. ADR 清单

| ADR | 标题 | 决策一句话 | 状态 | 影响面 |
|-----|------|-----------|------|--------|
| [ADR-001](ADR-001-secret-backend-and-injection-pattern.md) | 密钥存储后端与注入模式 | 唯一后端 = Secret Manager；主注入模式 = GKE 托管 add-on（CSI 文件挂载） | Draft | 架构 / 全量 |
| [ADR-002](ADR-002-identity-model.md) | 运行时身份模型 | 用 WI Federation 的 **KSA principal** 做 IAM 主体，不用 GSA key | Draft | 安全 / IAM |
| [ADR-003](ADR-003-secret-granularity-and-versioning.md) | 密钥粒度、命名层级与版本策略 | 一语义一 Secret；命名 `<space>-<region>-<api>-<purpose>`、默认项目级；SPC 固定具体版本号；版本数上限 + 退役走 disable→观察→destroy | Draft | 架构 / 运维 |
| [ADR-004](ADR-004-secret-sync-transitional-bridge.md) | Secret Sync 的定位 | 仅过渡桥梁，且**不计入** violation 关闭证据 | Draft | 合规 / 平台 |
| [ADR-005](ADR-005-admission-control-and-prevention.md) | 防回流准入控制 | Policy Controller / Gatekeeper 禁建 Secret + CI 拦截 | Draft | 安全 / 平台 |
| [ADR-006](ADR-006-rotation-and-application-readiness.md) | 轮换模型与应用就绪度 | CSI 自动轮换（≥120s）+ 应用必须能重读文件 | Draft | 平台 / 应用团队 |

## 2. ADR 与其它文档的关系

| 文档 | 作用 |
|------|------|
| [../01-context-and-scope.md](../01-context-and-scope.md) | 背景、violation 定性、Exit Criteria、硬约束 |
| [../02-architecture-options.md](../02-architecture-options.md) | 架构选型的**技术展开**（本目录 ADR 的依据） |
| [../03-assessment-checklist.md](../03-assessment-checklist.md) | 落地前的 14 类评估事项 |
| [../04-implementation-plan.md](../04-implementation-plan.md) | Wave 0~5 实施计划与 Gate |
| [../05-runbook-commands.md](../05-runbook-commands.md) | 操作命令手册 |
| [../06-security-compliance.md](../06-security-compliance.md) | 合规控制设计与证据包 |
| [../07-risk-register.md](../07-risk-register.md) | 风险登记册（对应各 ADR 的 Consequences） |
| [../10-discovery-and-triage.md](../10-discovery-and-triage.md) | 盘点深化：类型分流、敏感度分级、Violation 命中定位 |
| [../11-cicd-and-secret-sync-pipeline.md](../11-cicd-and-secret-sync-pipeline.md) | CI/CD 集成：清单流水线 / 密钥写入流水线 / 运行时读取的分工 |
| [../13-cve-and-bulletin-mapping.md](../13-cve-and-bulletin-mapping.md) | **CVE 轴与 Violation 轴的双轴映射**（哪些 CVE 靠升级关闭、哪些被迁移消除）+ 双轴证据对照表 |

> 阅读顺序建议：评审人读 01 → 02 → ADR-001 → 其余 ADR；执行人读 03 → 04 → 05。

## 3. ADR 模板与状态流转

| 状态 | 含义 |
|------|------|
| `Draft` | 起草中，未评审 |
| `In Review` | 已提交评审，等待决策人签字 |
| `Accepted` | 通过，进入实施 |
| `Deprecated` | 已被后续 ADR 取代 |
| `Superseded by ADR-XXX` | 指明取代它的 ADR |

**决策人（Deciders）**：平台架构负责人 / 安全负责人 / 目标应用团队负责人
**必审人（Reviewers）**：合规、SRE、IAM 管理员
**复核周期**：每季度一次，或触发"Revisit Triggers"时立即复核
