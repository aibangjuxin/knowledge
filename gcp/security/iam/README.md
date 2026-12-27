# IAM 治理（Project 级权限收敛）

## 文档

| 文件 | 内容 |
|:--|:--|
| [project-iam-tighten-design.md](project-iam-tighten-design.md) | **Tighten IAM Control 总体设计**：四个控制面（IAM / Org Policy / PAB / VPC-SC）、四象限评估框架（主体·角色·作用域·机制）、GKE 与 GCE 重点收敛项、其他产品全景表、15 条收敛杠杆、Phase 0–3 路线图、防回退机制、度量看板与反模式清单 |
| [project-iam-tighten-design-deepseek.md](project-iam-tighten-design-deepseek.md) | **第二视角（DeepSeek）**：同一命题的独立重算 —— 三张图（身份图/作用域树/凭据面）+ 时间轴、三个北极星指标、原有文档未覆盖的六个面、**实测核对过的 6 条 errata**（含 IAM Deny Policy / 不存在的角色名 / get-ancestors-iam-policy / simulator） |

## 脚本

只读 IAM 盘点 / 验证脚本（不修改任何权限），需要 `gcloud`（已认证）+ `python3`。

| 文件 | 用途 |
|:--|:--|
| [scripts/iam-audit.sh](scripts/iam-audit.sh) | **主脚本**：采集项目 IAM 快照（policy / 祖先链 / SA / keys / org policy / deny policy）→ 本地分析出 A·B·C·D 四象限报告 + 爆炸半径评分 + 14 条 Finding（P0/P1/P2）→ 写 `summary.json`（可作为基线归档）。支持 `--from-dir` 离线复算、`--selftest` 内置 fixture 自测 |
| [scripts/iam-bindings.sh](scripts/iam-bindings.sh) | **绑定查询 / 验证**：`--member` 看某主体有哪些角色；`--role` 看某角色给了谁；`--ancestors` 带祖先链；`--verify` 断言匹配非空（exit 1 可做 CI 门禁） |
| [scripts/iam-identity-graph.sh](scripts/iam-identity-graph.sh) | **身份图 + 提权路径 N1**：把 actAs / tokenCreator / workloadIdentityUser 的绑定画成边（项目级通配委派 → 项目内所有 SA；SA 级 policy → 该 SA），BFS 算「任意非特权主体到 owner-等效角色的最短边数」→ `edges.csv` / `graph.json` |
| [scripts/iam-keys-audit.sh](scripts/iam-keys-audit.sh) | **凭据面（D 象限）**：逐 SA 盘点 user-managed key，算年龄、标超 `--warn-days` 的旧 key，`--fail-on-keys` 可直接当"Key 已清零"的验收断言 |
| [scripts/iam-who-can.sh](scripts/iam-who-can.sh) | **有效权限反查**：`--who-can PERM` 谁拥有某权限；`--what-can IDENTITY` 某主体能做什么；`--effective` 取资源有效 IAM policy（基于 Cloud Asset `analyze-iam-policy` / `get-effective-iam-policy`） |

### 典型用法

```bash
# 0) 先跑内置自测（不访问 GCP，验证分析逻辑）
gcp/security/iam/scripts/iam-audit.sh --selftest

# 1) 项目级总览（强烈建议带 --with-ancestors，否则看不到 org/folder 继承）
gcp/security/iam/scripts/iam-audit.sh --project example-project --with-ancestors --out ./iam-snap

# 2) 之后任何时候离线复算同一份快照（不需要重新访问 GCP）
gcp/security/iam/scripts/iam-audit.sh --from-dir ./iam-snap

# 3) 绑定查询：某主体 / 某角色（带祖先链）
gcp/security/iam/scripts/iam-bindings.sh --project example-project --member alice@example.com --ancestors
gcp/security/iam/scripts/iam-bindings.sh --project example-project --role roles/iam.serviceAccountUser

# 4) 门禁断言：确认某角色已不存在（匹配到即 exit 0，匹配不到 exit 1）
gcp/security/iam/scripts/iam-bindings.sh --project example-project --role roles/owner --verify

# 5) 身份图：看有没有「一步就能借用高权 SA」的路径
gcp/security/iam/scripts/iam-identity-graph.sh --project example-project --out ./iam-graph

# 6) 凭据面：key 盘点 + 验收断言
gcp/security/iam/scripts/iam-keys-audit.sh --project example-project --out ./iam-keys --warn-days 90
gcp/security/iam/scripts/iam-keys-audit.sh --project example-project --fail-on-keys   # 有 key 就 exit 1

# 7) 有效权限反查
gcp/security/iam/scripts/iam-who-can.sh --project example-project --who-can iam.serviceAccounts.actAs
gcp/security/iam/scripts/iam-who-can.sh --project example-project --what-can user:alice@example.com
```

### 与文档的对应关系

| 文档章节 | 对应脚本 |
|:--|:--|
| 四象限 A 主体 / B 角色 / C 作用域 / D 机制 | `iam-audit.sh` 的 A~D 段 |
| §4 风险分级（爆炸半径评分） | `iam-audit.sh` 的 E 段（TOP 10）+ Findings |
| 第二视角 §2.1 身份图 / N1 提权路径 | `iam-identity-graph.sh` |
| 第二视角 §2.3 凭据面 | `iam-keys-audit.sh` + `iam-audit.sh` D 段 |
| 第二视角 §1.2 "读 policy ≠ 有效权限" | `iam-who-can.sh`（effective / analyze） |

## 相关文档（其它目录）

| 文件 | 内容 |
|:--|:--|
| [../sa/SA-Control-and-Compliance.md](../service-account/SA-Control-and-Compliance.md) | SA 收敛的现状评估（Common SA 风险、Dedicated SA、治理阶段） |
| [../sa/gke-ksa-iam-authentication-flow.md](../service-account/gke-ksa-iam-authentication-flow.md) | KSA ↔ GSA 映射、Workload Identity 绑定与验证矩阵 |
| [../sa/gcp-sa-housekeep.md](../service-account/gcp-sa-housekeep.md) | SA Key 治理：Workload Identity / 模拟 / 挂载替代 |
| [../sa/service-agent.md](../service-account/service-agent.md) | Service Agent 的角色与作用域风险 |
| [../sa/serviceaccountuser-securityreviewer.md](../service-account/serviceaccountuser-securityreviewer.md) | serviceAccountUser / securityReviewer 语义与用法 |
| [../sa/verify-another-proj-sa.md](../service-account/verify-another-proj-sa.md) | 跨项目 SA 授权核查脚本 |
