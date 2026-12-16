# IAM 治理（Project 级权限收敛）

## 文档

| 文件 | 内容 |
|:--|:--|
| [project-iam-tighten-design.md](project-iam-tighten-design.md) | **Tighten IAM Control 总体设计**：四个控制面（IAM / Org Policy / PAB / VPC-SC）、四象限评估框架（主体·角色·作用域·机制）、GKE 与 GCE 重点收敛项、其他产品全景表、15 条收敛杠杆、Phase 0–3 路线图、防回退机制、度量看板与反模式清单 |

## 相关文档（其它目录）

| 文件 | 内容 |
|:--|:--|
| [../sa/SA-Control-and-Compliance.md](../sa/SA-Control-and-Compliance.md) | SA 收敛的现状评估（Common SA 风险、Dedicated SA、治理阶段） |
| [../sa/gke-ksa-iam-authentication-flow.md](../sa/gke-ksa-iam-authentication-flow.md) | KSA ↔ GSA 映射、Workload Identity 绑定与验证矩阵 |
| [../sa/gcp-sa-housekeep.md](../sa/gcp-sa-housekeep.md) | SA Key 治理：Workload Identity / 模拟 / 挂载替代 |
| [../sa/service-agent.md](../sa/service-agent.md) | Service Agent 的角色与作用域风险 |
| [../sa/serviceaccountuser-securityreviewer.md](../sa/serviceaccountuser-securityreviewer.md) | serviceAccountUser / securityReviewer 语义与用法 |
| [../sa/verify-another-proj-sa.md](../sa/verify-another-proj-sa.md) | 跨项目 SA 授权核查脚本 |
