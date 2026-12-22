# GitHub Issue —— 管理最佳实践与 CVE 场景落地

> **一句话结论**：GitHub Issue 不是一个"提 bug 的工单系统"，而是**团队的决策与回溯载体**——
> 它同时承担三件事：**问题登记**（Issue）、**状态机**（status + 关闭原因）、
> **证据链**（issue → PR → 提交 → 发布物）。用好它的前提是先把**元数据规范**定下来
> （issue type / label / milestone / project），再把**提交—分诊—修复—回溯**的链路串起来。
>
> 本目录回答的是：**Issue 到底能做什么、怎么管、怎么自动化**，
> 以及**把它接到你们内部 Distroless 镜像仓库的 CVE 治理上**——
> 包括那个最难写清楚的问题：**"我认为这个 CVE 不合理 / 修不了"该怎么记录、怎么论证、怎么被审计。**

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [00-issue-management-best-practice.md](00-issue-management-best-practice.md) | **Issue 管理最佳实践（通用）**：能力边界 → 元数据体系（issue type / label / milestone / project / sub-issue / 依赖）→ 生命周期与状态机（status 与关闭原因）→ 模板与分诊 → **关联与回溯机制**（closing keywords / duplicate / autolink）→ 自动化与 gh CLI → 反模式清单 → 仓库落地清单 | 任何要用 Issue 当"工单系统 + 决策记录"的团队 |
| [01-cve-triage-with-github-issues.md](01-cve-triage-with-github-issues.md) | **CVE 场景落地**：Issue ↔ CVE 的映射模型 → **Triage 判定树** → 「CVE 不合理 / 无法修复」四类场景的判定标准、必需证据、批准人、复议触发条件 → 标签体系 → Issue 树 → **Dependabot alert dismiss 的映射** → GHSA / CVE 发布 → 审计回溯 | 平台工程 / 安全工程 / 维护内部 Distroless 镜像家族的人 |

---

## 速查卡

| 维度 | 事实（官方文档口径） |
|:---|:---|
| Issue type | 组织级定义，**最多 25 个**；默认三个：**task / bug / feature**；可改名、改色、停用、删除 |
| Label | 每个新仓库自带 10 个默认标签：`bug` / `documentation` / `duplicate` / `enhancement` / `good first issue` / `help wanted` / `invalid` / `question` / `wontfix` / `accessibility` |
| Milestone | 仓库内分组进度；一个 milestone 超过 **500 个未关闭 issue** 就不能拖拽排序 |
| Sub-issue | 每个父 issue 最多 **100 个**子 issue，最多 **8 层**嵌套 |
| Issue 依赖 | `blocked by` / `blocking`，被阻塞项在看板上有 "Blocked" 标记 |
| 状态机 | open/closed × status：**Backlog / Todo / In progress / In review / Done / Not planned / Duplicate** |
| 关闭原因 | `state_reason` ∈ **completed / not_planned / duplicate**；`gh issue close --reason` 同款 |
| PR ↔ Issue | 同仓 `Closes #10`；跨仓 `Fixes owner/repo#100`；**只在 PR 指向默认分支时生效**；合并即自动关闭 |
| 手动关联上限 | 一个 PR 最多关联 **10 个 issue**；一个 issue 最多关联 **10 个 PR** |
| Saved reply | 个人级，最多 **100 条**；内置 "Duplicate issue" / "Duplicate pull request" |
| Dependabot dismiss | **只能 dismiss open 的 alert**；已修的不能 reopen，未修被 dismiss 的可以 reopen；dismissal 请求 **1 年**过期 |
| 审计凭证 | dismiss 时的 **dismissal comment** 会进 alert timeline，官方明确说可用于 **auditing and reporting** |

---

## 与本仓库既有实践的衔接

| 既有文档 | 与本目录的关系 |
|:---|:---|
| [../safe/fix-cve/how-to-design-vulnerability-remediation-platform.md](../../safe/fix-cve/how-to-design-vulnerability-remediation-platform.md) | **本文的来源范本**：那篇平台级方案本身就是"GitHub Issue 正文整理入库"的产物 → 说明"Issue 当方案载体"这条路径你们已经走通了，缺的只是**规范** |
| [../safe/fix-cve/how-to-use-dependabot.md](../../safe/fix-cve/how-to-use-dependabot.md) | Dependabot 能力边界与 PR 自动化；本目录补上"**告警 → Issue → triage 结论 → dismissal**"这一段 |
| [../safe/fix-cve/cve-cwe.md](../../safe/fix-cve/cve-cwe.md) | CVE（台账主键）与 CWE（根因治理）的分工 → 决定"一条 Issue 对应什么" |
| [../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md](../../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md) | "换不了 base 镜像"（内部准入）时的处置 → 正是 [01 文档](01-cve-triage-with-github-issues.md) 里"无法修复"类别的现实来源 |
| [../devops/distroless/07-scratch-vs-distroless.md](../distroless/07-scratch-vs-distroless.md) | **CVE 认定词表**（FIXED / NOT_AFFECTED / MITIGATED / ACCEPTED_RISK）→ 本目录的 triage 结论直接沿用，不另造词 |
| [../devops/distroless/05-enterprise-ci-automation.md](../distroless/05-enterprise-ci-automation.md) | 镜像重建 / 扫描 / 签名闭环 → Issue 的"修复完成"定义来自这条链路 |

---

> 本文所有资源名均为示意（`example-*`），未包含任何真实环境标识符。
