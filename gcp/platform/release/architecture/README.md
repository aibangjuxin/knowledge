---
title: Release · 架构文档集 · GitHub-first GitOps 控制面
created: 2026-11-30
type: architecture
status: current
---

# Release · 架构文档集

> **这套文档回答一个问题**
>
> 「用 Argo CD 做控制面、用 GitHub (GHES) 做唯一输入源的企业交付链路，
> **完整长什么样、涉及哪些概念、架构上还欠哪些东西**」。

## 一句话结论

> ★ **GitHub 是唯一的总线，Argo CD 是执行器，CR Check 是裁判。**
>
> 层与层之间**只通过 GitHub 上的状态交互**（check run / commit status /
> environment / deployment / commit），**不直接调用**。
> 这是"所有 trigger 都走 GitHub"的实现方式。

## 文档清单

| # | 文档 | 回答什么问题 | 篇幅定位 |
|---|---|---|---|
| **00** | [`00-architecture-overview.md`](./00-architecture-overview.md) | ★ **主文档**：整条链路长什么样、身份怎么分、状态怎么流动、关键决策与理由 | 架构总纲 |
| **01** | [`01-core-concepts.md`](./01-core-concepts.md) | 链路上**每一个概念**是什么、在哪一环、为什么需要它、与谁容易混 | 概念词典 |
| **02** | [`02-flow-detail.md`](./02-flow-detail.md) | **逐环节**展开：输入 / 处理 / 输出 / 失败语义 / 幂等 / 超时 / 观测 | 链路细节 |
| **03** | [`03-architecture-review.md`](./03-architecture-review.md) | ★ 架构上还**应该考虑哪些东西**：缺口清单、风险、待拍板问题、扩展位 | 评审视角 |
| **04** | [`04-explaining-to-novices.md`](./04-explaining-to-novices.md) | 如何**向一个完全不懂的人**介绍这套东西：三段式讲法 + 常见误区 | 教学材料 |
| **05** | [`05-source-index.md`](./05-source-index.md) | 每个概念**已有哪些现成文档**可以引用（不重复探索） | 索引 |

## ★ 已定决策（2026-11-30）

| # | 决策 | 影响 |
|---|---|---|
| **Q1** | ★ **GitHub Actions 完全禁用**。CI 校验由自研逻辑调用 **GCP Cloud Build** 执行 | 触发与回写都自己实现 → **架构 B（薄层触发器 + 回写器）已选定**；<br>★ **三个能力彻底消失**：`required_workflows`、`merge_group` 触发的 CI、**跑真实单测**；<br>详见 [`03` §1.1](./03-architecture-review.md) |

其余待拍板项（CR 平台的 `targetEnv` 字面量、审批权威来源、维护窗口时区、driver 降级策略等）
见 [`03` §1](./03-architecture-review.md)。

## 三条阅读路线

| 你是谁 | 建议顺序 | 目标 |
|---|---|---|
| **架构评审者 / 决策者** | 00 → 03 → 01 | 判断方案是否成立、还欠什么 |
| **要动手实现的人** | 00 → 02 → 01 → 05 | 知道每一步怎么做、边界在哪 |
| **要给别人讲这套东西的人** | 04 → 01 → 00 | 能对非专业听众讲明白 |
| **新人上手** | 01 → 00 → 02 | 建立概念坐标系 |

## 范围与边界

**在范围内**（本套文档覆盖）：

- GitHub Enterprise Server 作为**唯一输入源**与**唯一状态总线**
- Argo CD 作为**控制面 / 控制面板**（Application、ApplicationSet、AppProject、Sync Policy）
- 自研 **GitHub App** 承载的**门禁判定**（CR Check）
- **Webhook → Cloud Build → CI 校验 → 回写 Check → Ruleset 门禁** 的完整链路
- 企业特有的 **CR（变更单）** 门禁：批准状态 + 维护窗口

**不在范围内**（另有出处，不在这里重复）：

- 集群内的业务应用架构 → 见 [`ucp/argocd-topics/`](../../gitops/argocd-topics/)
- Crossplane 相关历史方案（**已停用**）→ 见 [`ucp/README.md`](../../gitops/README.md)
- 具体的 GitOps 仓库骨架与 Ruleset 样例 JSON
  → 见 [`ucp/argocd-topics/examples/`](../../gitops/argocd-topics/examples/)

## 术语速查（第一次读请先扫一眼）

| 术语 | 在本套文档里的含义 |
|---|---|
| **CR** | ★ **Change Request（变更单）**，企业内部变更管理系统里的单据。**不是** Certificate Authority、**不是** Code Review |
| **PRD** | 准生产 / 预发布环境（`prd`），是受 CR 门禁管控的环境之一 |
| **prod** | 生产环境 |
| **GHES** | GitHub Enterprise Server，自托管的 GitHub |
| **check run / check** | GitHub 上挂在某个 commit 上的一条"检查结论"（PR 页面 Checks 标签里看到的那一条） |
| **门禁 / gate** | 拦住"不合规的 PR 被合并"的那一层判定 |
| **fail-closed** | 不确定时**判不通过**（安全方向），而不是判通过（开门方向） |

## 来源

本套文档基于三个既有代码库的概念沉淀整理而成，**不重复造轮子**：

| 来源目录 | 贡献了什么 |
|---|---|
| [`gcp/platform/gitops/`](../../gitops/) | Argo CD 控制面、五层模型、三个开关、GitHub-first × 无 Actions 方案、Ruleset 咬合 |
| [`go/cr-check/`](../../gitops/argocd-topics/git-apps/cr-check/bin/cr-check) | 自研 GitHub App 的 Go 实现、CR 门禁规则引擎、Actions→Webhook 迁移论证 |
| [`go/citest-simulation/`](../../../go/citest-simulation/) | Cloud Build 承载 CI 校验的施工图、6 个 Gate / W1–W9、webhook 投递原理 |

详细映射见 [`05-source-index.md`](./05-source-index.md)。

---

## 关联文档

- 本套文档：[[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/01-core-concepts]] · [[Release/architecture/02-flow-detail]] ·
  [[Release/architecture/03-architecture-review]] · [[Release/architecture/04-explaining-to-novices]] ·
  [[Release/architecture/05-source-index]]
- 上游原始资料：[[ucp/ucp-mindmap]] · [[ucp/argocd-mindmap]] · [[ucp/argocd-topics/README]] ·
  [[ucp/argocd-topics/git-apps/README]] · [[ucp/argocd-topics/gh-enterprise/README]]
- 仓库导航：[[gcp-mindmap]]
