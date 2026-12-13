# 评审包（提交安全 / 合规 / 架构评审用）

> 用途：把 6 条 ADR 打包成一次可开会的评审材料。
> 评审方式：先读本文件（30 分钟），再逐条过 ADR（每条 15 分钟），最后形成决议。

---

## 1. 评审会信息

| 项 | 内容 |
|----|------|
| 会议主题 | GKE Kubernetes Secret → Google Secret Manager 迁移架构决策评审（ADR-001 ~ ADR-006） |
| 建议时长 | 2 小时（30' 材料预读 + 90' 逐条过 + 20' 决议） |
| 决策人 | 平台架构负责人、安全负责人、目标应用团队负责人 |
| 必审人 | 合规、SRE、IAM 管理员、CI owner |
| 产出 | ①每条 ADR 的状态（Accepted / 需要修改）②开放问题的决议 ③签字 |
| 前置材料 | 本文件 §2 清单，需提前 3 个工作日发出 |

---

## 2. 评审材料清单

| # | 材料 | 用途 | 链接 |
|---|------|------|------|
| M1 | 背景与边界（violation 定性、Exit Criteria、硬约束） | 建立共识：我们要解决什么 | [../01-context-and-scope.md](../01-context-and-scope.md) |
| M2 | 架构选项技术展开 | ADR-001 的论据 | [../02-architecture-options.md](../02-architecture-options.md) |
| M3 | 评估清单（14 类） | 说明"要评估什么"已覆盖 | [../03-assessment-checklist.md](../03-assessment-checklist.md) |
| M4 | 实施计划（Wave 0~5 + Gate） | 说明落地节奏与门禁 | [../04-implementation-plan.md](../04-implementation-plan.md) |
| M5 | Runbook 命令手册 | 落地可执行性 | [../05-runbook-commands.md](../05-runbook-commands.md) |
| M6 | 合规控制与证据包 | 说明"如何证明合规" | [../06-security-compliance.md](../06-security-compliance.md) |
| M7 | 风险登记册（R1~R20） | 风险是否被接受 | [../07-risk-register.md](../07-risk-register.md) |
| M8 | 官方文档链接与核对记录 | 事实依据 | [../08-references.md](../08-references.md) |
| M9 | **ADR-001** 存储后端与注入模式 | 核心决策 | [ADR-001](ADR-001-secret-backend-and-injection-pattern.md) |
| M10 | **ADR-002** 运行时身份模型 | IAM 主体 | [ADR-002](ADR-002-identity-model.md) |
| M11 | **ADR-003** 密钥粒度与版本引用 | 命名/版本/退役 | [ADR-003](ADR-003-secret-granularity-and-versioning.md) |
| M12 | **ADR-004** Secret Sync 定位 | 过渡期治理 | [ADR-004](ADR-004-secret-sync-transitional-bridge.md) |
| M13 | **ADR-005** 防回流准入控制 | 长期治理 | [ADR-005](ADR-005-admission-control-and-prevention.md) |
| M14 | **ADR-006** 轮换模型与应用就绪度 | 轮换可落地 | [ADR-006](ADR-006-rotation-and-application-readiness.md) |
| M15 | 示例清单（CSV 模板 + YAML 片段） | 落地模板 | [../assets/sample-manifests.md](../assets/sample-manifests.md) |

---

## 3. 评审议程（90 分钟）

| 时段 | 议题 | 期望产出 |
|------|------|----------|
| 0-10' | 背景与 Exit Criteria（M1） | 确认"合规口径"表述无歧义 |
| 10-25' | ADR-001 存储后端与注入模式 | 决议：方案 A 为主路径、方案 C 为强合规路径、方案 B 仅过渡 |
| 25-40' | ADR-002 运行时身份模型 | 决议：KSA principal + 单 secret 粒度 + 禁 GSA key |
| 40-52' | ADR-003 密钥粒度与版本引用 | 决议：一语义一 Secret、具体版本号、退役流程 |
| 52-62' | ADR-004 Secret Sync 定位 | 决议：过渡桥梁、不计入关闭证据、到期机制 |
| 62-72' | ADR-005 防回流准入控制 | 决议：双层防护、豁免机制、imagePullSecrets 口径 |
| 72-80' | ADR-006 轮换与应用就绪度 | 决议：自动轮换 + R1~R4 分级 + 轮换 SOP |
| 80-90' | 开放问题（§4）逐条决议 | 形成决议清单与责任人 |

---

## 4. 需要评审会当场决议的开放问题

| # | 问题 | 选项 | 建议 | 决策人 |
|---|------|------|------|--------|
| Q1 | violation 的判定口径是"存在 K8s Secret 对象"还是"密钥可被非授权读取"？ | A 严格对象口径 / B 能力口径 | **需明确**：A 则 SecretSync 必须单列；B 则过渡项可按风险接受 | 合规 + 安全 |
| Q2 | 过渡期（SecretSync / 未改造 env 应用）是否被允许存在？允许多久？ | 允许 N 个月 / 不允许 | 建议允许，但必须带到期日与责任人 | 合规 |
| Q3 | `kubernetes.io/dockerconfigjson`（imagePullSecrets）是否纳入本次范围？ | 纳入 / 排除 / 单独排期 | **需明确**：不纳入则无法完全禁止 `Secret` 类型 | 安全 |
| Q4 | Operator / Controller 自建的 K8s Secret（Cert-Manager、ESO 等）算不算违规？ | 算 / 不算 / 单独白名单 | 建议单独白名单 + 登记 | 安全 + 平台 |
| Q5 | 是否允许用 CSI 文件挂载（即密钥落文件）？还是硬性要求"仅内存"？ | 允许 / 不允许 | 建议允许，仅对高敏密钥要求方案 C | 安全 |
| Q6 | 是否强制 CMEK？范围是全部 secret 还是仅生产？ | 全部 / 仅生产 / 按敏感度 | 建议：生产全部 + 高敏按 secret | 安全 + 合规 |
| Q7 | 密钥轮换周期基线（30/60/90 天）是否接受？ | 接受 / 调整 | 建议按敏感度分级，合规确认 | 安全 + 合规 |
| Q8 | 是否允许 legacy GSA 形态长期保留？ | 允许（带清单）/ 限期清理 | 建议限期清理，共享 GSA 必须拆 | IAM + 安全 |
| Q9 | 审计日志（Data Access）由谁开启、开在哪个层级、费用归属？ | org / folder / project | 建议 org 或 folder 统一开，费用归平台 | 安全 + 财务 |
| Q10 | 旧 K8s Secret 的保留期（回滚窗口）多长？ | 2 周 / 4 周 / 6 周 | 建议 4 周（与 ADR-003 退役观察期一致） | 平台 + SRE |

---

## 5. 评审前需要补齐的数据（材料发出前完成）

| 数据 | 来源 | 用途 |
|------|------|------|
| 目标集群清单 + GKE 版本 | `gcloud container clusters list` | 判断 add-on / 自动轮换可行性（ADR-001、ADR-006） |
| 各集群 K8s Secret 数量基线 | `scripts/00-inventory-k8s-secrets.sh` | 量化工作量与关闭范围 |
| env 注入占比 | 同上（usage 列） | 判断关键路径与过渡项规模 |
| 应用数量 / 命名空间分布 | 同上 | 分批推广计划 |
| 私有集群出网与 VPC-SC 现状 | 网络团队 | ADR-001 的可行性前提 |
| Data Access 日志当前状态 | `gcloud logging`/组织策略 | ADR-002 的可审计前提 |
| 现有 GSA 与消费者清单 | IAM 导出 | ADR-002 的清理计划 |

---

## 6. 决议记录

### 6.1 ADR 逐条状态

| ADR | 标题 | 评审结论 | 状态 | 备注 |
|-----|------|----------|------|------|
| ADR-001 | 密钥存储后端与注入模式 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |
| ADR-002 | 运行时身份模型 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |
| ADR-003 | 密钥粒度与版本引用策略 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |
| ADR-004 | Secret Sync 定位 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |
| ADR-005 | 防回流准入控制 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |
| ADR-006 | 轮换模型与应用就绪度 | | ☐ Accepted ☐ 修改后接受 ☐ 拒绝 | |

### 6.2 开放问题决议

| # | 决议 | 责任人 | 截止 |
|---|------|--------|------|
| Q1 | | | |
| Q2 | | | |
| Q3 | | | |
| Q4 | | | |
| Q5 | | | |
| Q6 | | | |
| Q7 | | | |
| Q8 | | | |
| Q9 | | | |
| Q10 | | | |

### 6.3 签字

| 角色 | 姓名 | 签字 | 日期 |
|------|------|------|------|
| 平台架构负责人 | | | |
| 安全负责人 | | | |
| 合规 | | | |
| SRE | | | |
| IAM 管理员 | | | |
| 应用团队代表 | | | |

---

## 7. 评审后的动作

1. 把各 ADR 的"状态"改为 `Accepted`（或按结论修订），并在本文件 §6 记录决议。
2. 按 Q1~Q10 的决议，回写对应文档：
   - Q1/Q2 → [ADR-004](ADR-004-secret-sync-transitional-bridge.md) §4、[../06-security-compliance.md](../06-security-compliance.md) §6
   - Q3/Q4 → [ADR-005](ADR-005-admission-control-and-prevention.md) §4
   - Q5 → [ADR-001](ADR-001-secret-backend-and-injection-pattern.md) §4.2
   - Q6 → [../06-security-compliance.md](../06-security-compliance.md) §4
   - Q7 → [ADR-006](ADR-006-rotation-and-application-readiness.md) §4.4
   - Q8 → [ADR-002](ADR-002-identity-model.md) §4
   - Q10 → [ADR-003](ADR-003-secret-granularity-and-versioning.md) §4.4
3. 进入 [../04-implementation-plan.md](../04-implementation-plan.md) 的 Wave 0（盘点与设计）。
