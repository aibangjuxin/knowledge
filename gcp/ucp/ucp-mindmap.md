---
title: ucp · 统一控制平面（GitOps 交付）· Mind Map
created: 2026-11-28
updated: 2026-11-28
type: concept
status: current
---

# ucp · 统一控制平面（GitOps 交付）· Mind Map

> **⚠️ 方案状态变更：Crossplane 已停用。**
> 当前有效方案是 **Kubernetes 原生 GitOps**（CRD + Operator + 资源清单），不依赖 Crossplane。
> 本目录里带 Crossplane 的历史文档（`poc.md`、`poc-minimax.md`、`next-steps-roadmap.md` 等）
> **仅作已废弃方案的背景记录**保留，不代表当前方向。

> **一句话结论**
> ★ 这一块回答的是"**集群怎么被声明式管起来、合并门禁怎么落**"：
> Argo CD 是运行时，AppProject / ApplicationSet 是权限与批量分发，GitHub App + Ruleset 是门禁入口。

---

## 目录结构

```
ucp/
├── README.md                      总入口（状态变更声明在这里）
├── argocd-topics/                ★ 当前有效方案：11 篇专题
│   ├── 00-architecture-no-crossplane.md   D1–D11 决策表
│   ├── 01-redis-persistence.md · 02-ha.md · 03-dex-ldap-sso.md
│   ├── 04-appproject-rbac.md · 05-appset.md · 06-opa-gatekeeper-impact.md
│   ├── 07-repository-githubapp.md · 08-implementation-playbook.md · 09-troubleshooting.md
│   ├── 10-argo-workflows-evaluation.md
│   ├── app-appset-any-namespace.md    App/AppSet 任意命名空间（v2.5/v2.8）
│                                 └─ GCP Project → 一个 Namespace 的隔离模型
│   ├── git-apps/                  自研 GitHub App（CR Check）11 篇
│   ├── gh-enterprise/             GitHub-first 无 Actions 方案 10 篇
│   └── examples/                  gitops-layout / rulesets / appset-helm
├── argocd-mindmap.md              Argo CD 子域导图（已有）
├── argocd-cli-guide.md · argocd-api.md · argocd-admin-guide.md · argocd-application-guide.md
├── kustomize-concept.md · flux.md · probot.md
├── requirement.md · next-steps-roadmap.md · Tekoncd.md · SUMMARY.md
└── poc*.md                        ★ Crossplane 历史背景（已废弃）
```

---

## 知识点 MindMap

```mermaid
mindmap
  root((ucp\n统一控制平面))
    架构决策
      Crossplane已停用
      D1_D11决策表
      K8s原生GitOps
      Flux对比
    运行时
      Argo_CD架构
      Redis持久化
      HA与多副本
      Dex_LDAP_SSO
      Session_Token
      AppProject_RBAC
      ApplicationSet批量
      App_of_Apps
      任意命名空间_App_AppSet
      原子性与幂等
      排障手册
      Argo_Workflows评估
    仓库接入
      GitHub_App凭据
      Webhook_vs_Push
      CR_Check_Go设计
      Rulesets安装
      Commit消息CR前缀
      Probot对比
    企业版GitHub_first
      整体框架
      无Actions替代矩阵
      Webhook与Notifications
      同步窗口与自动同步
      Resource_Hooks
      CD_Driver
      Project治理
      Environments与部署保护
      Makefile与GitOps
      GKE_Fleet与项目治理
    落地资产
      gitops_layout
      rulesets样例
      appset_helm渲染
      跨仓Helm
      Kustomize入门
      CLI与REST_API
```

---

## 主要知识领域详解

### 1. 架构决策：`argocd-topics/00-architecture-no-crossplane.md`

给出 **D1–D11 决策表**，每条都写了"为什么这么选、为什么不选另一条"。
这是全目录的**唯一入口**——先读它，再按需展开其他专题。

### 2. 运行时能力（00–10）

| 专题 | 关键问题 |
|---|---|
| [[ucp/argocd-topics/00-architecture-no-crossplane]] | 架构总决策（D1–D11） |
| [[ucp/argocd-topics/01-redis-persistence]] | Argo CD 状态持久化 |
| [[ucp/argocd-topics/02-ha]] | 高可用部署 |
| [[ucp/argocd-topics/03-dex-ldap-sso]] | 企业 SSO 接入 |
| [[ucp/argocd-topics/04-appproject-rbac]] | AppProject 权限模型（三层权限边界） |
| [[ucp/argocd-topics/05-appset]] | ApplicationSet 批量分发 |
| [[ucp/argocd-topics/06-opa-gatekeeper-impact]] | 策略变更对 GitOps 的影响面 |
| [[ucp/argocd-topics/07-repository-githubapp]] | 仓库凭据 |
| [[ucp/argocd-topics/08-implementation-playbook]] | 实施顺序 |
| [[ucp/argocd-topics/09-troubleshooting]] | 排障手册 |
| [[ucp/argocd-topics/10-argo-workflows-evaluation]] | 是否引入 Argo Workflows |

**其他专题**：[[ucp/argocd-topics/app-of-apps]] · [[ucp/argocd-topics/appset-helm-Rendering]] ·
[[ucp/argocd-topics/app-appset-any-namespace]]（App/AppSet 任意命名空间）·
[[ucp/argocd-topics/argo-concept-sheet]] · [[ucp/argocd-topics/argo-event]] ·
[[ucp/argocd-topics/argocd-gke-cross-project-multicluster-wi]] · [[ucp/argocd-topics/helm-cross-repository]] ·
[[ucp/argocd-topics/how-to-atomic-idempotency]] · [[ucp/argocd-topics/pre-commit]] ·
[[ucp/argocd-topics/prow-pulls]] · [[ucp/argocd-topics/session-token-usage]] · [[ucp/argocd-topics/sigs]] ·
[[ucp/argocd-topics/how-to-using-git-apps]] · [[ucp/argocd-topics/install-git-apps]]。

### 3. 自研 GitHub App（`git-apps/`，11 篇）

CR Check 的 Go 实现、幂等性设计、Webhook 签名校验、Rulesets 安装 runbook、
Commit 消息 CR 前缀、Probot 方案对比：

[[ucp/argocd-topics/git-apps/11-github-app-concepts]] · [[ucp/argocd-topics/git-apps/12-webhook-push-vs-pull]] ·
[[ucp/argocd-topics/git-apps/13-cr-check-go-design]] · [[ucp/argocd-topics/git-apps/14-rulesets-and-gitapp-gate]] ·
[[ucp/argocd-topics/git-apps/15-commit-message-cr-prefix]] · [[ucp/argocd-topics/git-apps/16-ruleset-install-runbook]] ·
[[ucp/argocd-topics/git-apps/17-probot-apps]] · [[ucp/argocd-topics/git-apps/Develop-git-apps]] ·
[[ucp/argocd-topics/git-apps/webhook-and-backend-service]] · [[ucp/argocd-topics/git-apps/cr-check/README]] ·
[[ucp/argocd-topics/git-apps/README]]。

### 4. GitHub-first × 无 Actions（`gh-enterprise/`，10 篇）

整体框架、无 Actions 替代矩阵、Webhook 与 Notifications、同步窗口与自动/手动开关、
Resource Hooks、CD Driver、Project 治理、Environments 与部署保护、Makefile × GitOps、集群纳管模板：

[[ucp/argocd-topics/gh-enterprise/18-framework-github-first-gitops]] ·
[[ucp/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix]] ·
[[ucp/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications]] ·
[[ucp/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync]] ·
[[ucp/argocd-topics/gh-enterprise/22-resource-hooks-and-sync-phases]] ·
[[ucp/argocd-topics/gh-enterprise/23-cd-driver-and-argocd-api-sync]] ·
[[ucp/argocd-topics/gh-enterprise/24-gke-fleet-and-gcp-project-governance]] ·
[[ucp/argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection]] ·
[[ucp/argocd-topics/gh-enterprise/26-makefile-in-gitops]] ·
[[ucp/argocd-topics/gh-enterprise/27-cluster-onboarding-and-fleet-templates]] ·
[[ucp/argocd-topics/gh-enterprise/README]]。

---

## 结论

1. **先看 00 号专题的决策表**，再看别的；决策理由比操作步骤更值钱。
2. **"Crossplane 已停用"是硬事实**——读到带 Crossplane 的历史文档时记得它只是背景。
3. **门禁和 GitOps 是同一件事的两端**：GitHub 侧 Ruleset 决定"能不能合"，Argo CD 侧决定"合了之后成不成"。
4. **GitHub-first 不等于没有 CI**：替代矩阵（`19-no-actions-alternative-matrix`）说明了用什么补位。

---

### 5. 手边工具与历史文档

**工具手册**：[[ucp/argocd-cli-guide]] · [[ucp/argocd-api]] · [[ucp/argo-api-claude]] ·
[[ucp/argocd-admin-guide]] · [[ucp/argocd-application-guide]] · [[ucp/argocd-applicationset-vs-application]] ·
[[ucp/kustomize-concept]] · [[ucp/Kustomize]] · [[ucp/how-to-manual-build-argocd-windows]]。

**对比与决策**：[[ucp/flux]] · [[ucp/probot]] · [[ucp/requirement]] · [[ucp/Tekoncd]] · [[ucp/SUMMARY]]。

**历史背景（Crossplane 时代）**：[[ucp/poc]] · [[ucp/poc-minimax]] · [[ucp/poc-argocd-integration]] ·
[[ucp/poc-argocd-git-to-apply-trigger]] · [[ucp/next-steps-roadmap]]。

**可复制示例**：[[ucp/argocd-topics/examples/gitops-layout/README]] ·
[[ucp/argocd-topics/examples/gitops-layout/bootstrap-flow]] ·
[[ucp/argocd-topics/examples/rulesets/README]] · [[ucp/argocd-topics/examples/rulesets/08-main-ruleset]] ·
[[ucp/argocd-topics/examples/rulesets/06-dev-branch-guard-x-cr-prefix-action]] ·
[[ucp/argocd-topics/examples/rulesets/ruleset-action-sample]] ·
[[ucp/argocd-topics/examples/rulesets-enterprise/README]] ·
[[ucp/argocd-topics/examples/rulesets-enterprise/00-enterprise-capabilities]] ·
[[ucp/argocd-topics/examples/rulesets-enterprise/enterprise-rollout]] ·
[[ucp/argocd-topics/examples/rulesets-enterprise/personal-vs-enterprise]]。

---

## 关联文档

- 上级导航：[[gcp-mindmap]]
- 入口：[[ucp/README]] · [[ucp/argocd-topics/README]]
- 子域导图：[[ucp/argocd-mindmap]]
- 相关：[[gke/opa-gatekeeper/README]]（策略影响面）· [[CaaS/README]]（交付产品化）
