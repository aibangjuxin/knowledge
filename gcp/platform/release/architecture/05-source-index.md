---
title: 05 · 已有资料索引
created: 2026-11-30
type: architecture
status: current
---

# 05 · 已有资料索引

> **这份文档的用途**
>
> 本套架构文档是**梳理与汇总**，不是**从零创作**。
> 绝大部分概念细节**已经有现成文档**，不必重复探索。
> 这份索引把「本套文档里的每个章节」映射到「已存在的原始资料」，
> 并标注**哪些地方有勘误 / 需要实测确认**。

---

## 1. 三个来源目录

| 目录 | 位置 | 性质 | 贡献 |
|---|---|---|---|
| **ucp** | [`gcp/platform/gitops/`](../../gitops/) | 概念库（84 篇 md） | Argo CD 控制面、五层模型、三个开关、GitHub-first × 无 Actions 方案、Ruleset 咬合 |
| **cr-check** | [`go/cr-check/`](../../gitops/argocd-topics/git-apps/cr-check/bin/cr-check) | **可运行的 Go 实现** | 自研 GitHub App、CR 门禁规则引擎、Actions→Webhook 迁移论证 |
| **citest-simulation** | [`go/citest-simulation/`](../../../go/citest-simulation/) | **可运行的 CI 演示** | Cloud Build 承载 CI 校验的施工图、6 Gate / W1–W9、webhook 投递原理 |

### 各自的"入口文档"

| 目录 | 入口 | 说明 |
|---|---|---|
| ucp | [`ucp/README.md`](../../gitops/README.md) → [`ucp/argocd-topics/README.md`](../../gitops/argocd-topics/README.md) | ★ 先读 `00-architecture-no-crossplane.md`（D1–D11 决策表） |
| cr-check | [`cr-check/README.md`](../../gitops/argocd-topics/git-apps/cr-check/README.md) · [`cr-check-mindmap.md`](../../../go/cr-check/cr-check-mindmap.md) | 30 秒能跑起来（`make run`） |
| citest-simulation | [`citest-simulation/README.md`](../../../go/citest-simulation/README.md) · [`ci-simulation-mindmap.md`](../../../go/citest-simulation/ci-simulation-mindmap.md) | `make demo` 看 report 长什么样 |

> ★ **重要事实（读旧文档前先知道）**：
> **Crossplane 已停用**。当前方案是 **Kubernetes 原生 GitOps**（CRD + Operator）。
> 带 Crossplane 的历史文档（`poc.md` / `poc-minimax.md` / `next-steps-roadmap.md`）
> **仅作已废弃方案的背景记录**。

---

## 2. 章节 → 原始资料映射

### 2.1 `00-architecture-overview.md`

| 本套章节 | 原始资料 | 备注 |
|---|---|---|
| §1 把诉求翻译成硬事实（C1–C6） | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §1 | 该文的 C1–C6 表述与本套一致 |
| §2 五层模型 | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §2 | ★ **核心出处**，含"为什么必须是五层而不是两层" |
| §2.2 三条结构性缺陷 | 同上 §2.2 | |
| §3 三个身份 / 四个 App | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §6 · [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §4.5 | ★ "写 check 的和执行部署的必须不是同一个 App" 这条铁律的出处 |
| §4 身份与鉴权 | [`citest-simulation/github-bot-principles.md`](../../../go/citest-simulation/github-bot-principles.md) §1 §3 §4.3 | 三种 bot 的对比表、三步握手 |
| §5 全景图 | 综合 | 本套新画，把 CI/CR 两条判定线合到一张图 |
| §6.1 决策表 D1–D13 | [`00-architecture-no-crossplane.md`](../../gitops/argocd-topics/00-architecture-no-crossplane.md) §1（D1–D11）+ [`gh-enterprise/19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md)（D8–D11）+ [`citest-simulation/ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §0.3（D10） | ★ D12/D13 是本套新增（"待拍板"） |
| §6.2 三个正交开关 | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §3 + [`gh-enterprise/21`](../../gitops/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync.md) §1–§2 | ★ S1 是 AppProject 级、S2 是 Application 级（v3.5.6 事实） |
| §7 状态怎么流动 | 本套新写（综合 [`14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §6.4–6.5 的"规则单一来源"原则） | |
| §8 三道闸 | [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §6.1 | ★ "不要在 Ruleset 里表达部署侧的事" |
| §9 时序 | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §2.2 · [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §6 | |

---

### 2.2 `01-core-concepts.md`

| 概念 | 原始资料 |
|---|---|
| A1 GitHub App | [`git-apps/11`](../../gitops/argocd-topics/git-apps/11-github-app-concepts.md) §1 §2（四个 URL 对照表） |
| A2 Bot User | [`github-bot-principles.md`](../../../go/citest-simulation/github-bot-principles.md) §1 §3 |
| A3–A4 Installation / Token | [`github-bot-principles.md`](../../../go/citest-simulation/github-bot-principles.md) §4.3 + [`git-apps/11`](../../gitops/argocd-topics/git-apps/11-github-app-concepts.md) §1 |
| A5 PAT | [`github-bot-principles.md`](../../../go/citest-simulation/github-bot-principles.md) §0 |
| A6 Probot | [`git-apps/17-probot-apps.md`](../../gitops/argocd-topics/git-apps/17-probot-apps.md) §6 |
| B1 四种 Webhook | [`github-webhook-deep-dive.md`](../../../go/citest-simulation/github-webhook-deep-dive.md) §0 §1 |
| B2 投递生命周期 | 同上 §3 |
| B3 六个契约 | [`git-apps/12`](../../gitops/argocd-topics/git-apps/12-webhook-push-vs-pull.md) §6.1–6.6 |
| B4 窗口过期漏洞 | 同上 §8.2 + [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §7.1 |
| C1 Check Run | [`github-ci-test-concepts.md`](../../../go/cr-check/github-ci-test-concepts.md) |
| C2 Commit Status | [`actions-to-webhook-migration.md`](../../../go/cr-check/actions-to-webhook-migration.md) §4 |
| C3 Ruleset | [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §2 |
| C4 唯一耦合点 | 同上 §4.1–4.2（★ C1/C2/C3 三条契约） |
| C5 四种静默失效 | 同上 §4.5 ★ |
| C6 bypass_actors | 同上 §2.5 |
| C7 CODEOWNERS / 递归防护 | 同上 §4.6 |
| C8 Merge Queue | 同上 §7 + [`gh-enterprise/19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) §5.2 |
| D1 Environment | [`gh-enterprise/25`](../../gitops/argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection.md) §1–2 |
| D2 Deployment | 同上 §3 |
| D3 三个 environment | 同上 §1 |
| E1 Application | [`07-repository-githubapp.md`](../../gitops/argocd-topics/07-repository-githubapp.md) §1–2 |
| E2 ApplicationSet | [`05-appset.md`](../../gitops/argocd-topics/05-appset.md) · [`app-of-apps.md`](../../gitops/argocd-topics/app-of-apps.md) |
| E3 三层权限 | [`04-appproject-rbac.md`](../../gitops/argocd-topics/04-appproject-rbac.md) §1 |
| E4 Sync Policy | [`gh-enterprise/21`](../../gitops/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync.md) §2–3 |
| E5 Sync Window | 同上 §4–5 |
| E6 Resource Hooks | [`gh-enterprise/22`](../../gitops/argocd-topics/gh-enterprise/22-resource-hooks-and-sync-phases.md) |
| E7 Webhook + Notifications | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §1–5 |
| E8 CD Driver | [`gh-enterprise/23`](../../gitops/argocd-topics/gh-enterprise/23-cd-driver-and-argocd-api-sync.md) |
| E9 Gatekeeper | [`06-opa-gatekeeper-impact.md`](../../gitops/argocd-topics/06-opa-gatekeeper-impact.md) |
| F1 Cloud Build Trigger | [`cloud-build-trigger-guide.md`](../../../go/citest-simulation/cloud-build-trigger-guide.md) |
| F2 一条 build = 一条 check | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §3 W2 |
| F3 薄层触发器 | 同上 §0.3（架构 B） |
| F4 四个容器坑 | [`ci-simulation-mindmap.md`](../../../go/citest-simulation/ci-simulation-mindmap.md) §2 |
| F5 增量语义 | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §3 W5 |
| F6 Makefile 解耦 | [`gh-enterprise/26`](../../gitops/argocd-topics/gh-enterprise/26-makefile-in-gitops.md) |
| G1 CR 与 R1–R7 | [`cr-check-mindmap.md`](../../../go/cr-check/cr-check-mindmap.md) §1 · [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §6.1 · 代码：[`engine.go`](../../gitops/argocd-topics/git-apps/cr-check/internal/rules/engine.go) |
| G2 fail-closed | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §0 第 8 条 |
| G3 策略与逻辑分层 | 同上 §6.3 |
| G4 熔断开关 | [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §4.4 §8 |

---

### 2.3 `02-flow-detail.md`

| 环节 | 原始资料 |
|---|---|
| ① 提交变更 | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §1.1（环境口径）· [`config/policy.yaml`](../../gitops/argocd-topics/git-apps/cr-check/config/policy.yaml)（`managedBranches` / `branchEnvMap`） |
| ② 事件投递 | 代码：[`handler.go`](../../gitops/argocd-topics/git-apps/cr-check/internal/webhook/handler.go)（★ 处理顺序 ①–⑥ 逐步对应）· [`signature.go`](../../gitops/argocd-topics/git-apps/cr-check/internal/webhook/signature.go) · 概念：[`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §7.1 |
| ③-A CI Test | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §0.3 §3 W1/W5 · [`trigger/README.md`](../../../go/citest-simulation/trigger/README.md) §2（★ "先出报告，再判红绿"） |
| ③-B CR Check | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §2.2 §4 §6 · 代码：[`engine.go`](../../gitops/argocd-topics/git-apps/cr-check/internal/rules/engine.go) |
| ④ 回写 Check | [`check/writer.go`](../../gitops/argocd-topics/git-apps/cr-check/internal/check/writer.go) · [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §4.4 |
| ⑤ 门禁生效 | [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §2.4 §8 · [`16-ruleset-install-runbook.md`](../../gitops/argocd-topics/git-apps/16-ruleset-install-runbook.md) |
| ⑥ 批准 | [`gh-enterprise/25`](../../gitops/argocd-topics/gh-enterprise/25-github-environments-and-deployment-protection.md) §2 §7 |
| ⑦ 合并 | [`git-apps/15`](../../gitops/argocd-topics/git-apps/15-commit-message-cr-prefix.md) §5.2（★ squash merge 校验谁） |
| ⑧ 交付执行 | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §2 · [`21`](../../gitops/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync.md) · [`23`](../../gitops/argocd-topics/gh-enterprise/23-cd-driver-and-argocd-api-sync.md) |
| ⑨ 结果回写 | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §5 |
| ⑩ 集群准入 | [`06-opa-gatekeeper-impact.md`](../../gitops/argocd-topics/06-opa-gatekeeper-impact.md) |
| 附录 A 可靠性汇总 | 本套新写（汇总三处出处） |
| 附录 B 六个 Gate | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §2 ★ 原文 |
| 附录 C 巡检清单 | 综合 [`13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §12（指标）+ [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §3 W4/W7 |

---

### 2.4 `03-architecture-review.md`

| 章节 | 原始资料 |
|---|---|
| §1 八个待拍板 | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §9（Q1–Q8）+ [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §15.3 / [`Develop-git-apps.md`](../../gitops/argocd-topics/git-apps/Develop-git-apps.md) §13（Q1/Q3/Q21） |
| §2 三个"时间" | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §6.2 ★ 原文 |
| §2.3 窗口过期漏洞 | [`git-apps/12`](../../gitops/argocd-topics/git-apps/12-webhook-push-vs-pull.md) §8.2 |
| §3 六个待验事实 | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §1（F1–F6）★ 原文 |
| §4 能力缺口 | 综合：P0 来自 [`19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) §6 的 P0–P5 迁移路线；P1/P2 来自 [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §3 W1–W9 |
| §5 十个隐性假设 | 本套新写（把三处出处的"假"集中起来） |
| §6 身份纪律 | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §6 · [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §6.3 |
| §7 安全 | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §6 · [`github-webhook-deep-dive.md`](../../../go/citest-simulation/github-webhook-deep-dive.md) §7 |
| §8 四种坏法 | 本套新写（汇总 [`14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §4.5 + W4 + 巡检） |
| §9 已知边界 B1–B10 | B1: [`00`](../../gitops/argocd-topics/00-architecture-no-crossplane.md) §3；B2/B3: [`19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) §5；B5: [`11`](../../gitops/argocd-topics/git-apps/11-github-app-concepts.md) §2.3；B6: [`20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §5.1；B7/B8: [`github-webhook-deep-dive.md`](../../../go/citest-simulation/github-webhook-deep-dive.md) §3；B9: [`21`](../../gitops/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync.md) §3 |
| §10 扩展位 | §10.1 本套新写；§10.2 综合 [`24`](../../gitops/argocd-topics/gh-enterprise/24-gke-fleet-and-gcp-project-governance.md) · [`10-argo-workflows-evaluation.md`](../../gitops/argocd-topics/10-argo-workflows-evaluation.md) · [`argo-event.md`](../../gitops/argocd-topics/argo-event.md) |
| §11 落地顺序 | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) §8（M0–M6）★ 原文 |
| §12 灰度与熔断 | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) §3 W9 + [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §8 |
| §13 上线检查表 | 本套新写（汇总） |

---

### 2.5 `04-explaining-to-novices.md`

| 章节 | 原始资料 |
|---|---|
| §1 三段式讲法 | 本套新写（教学化改写） |
| §2 完整流程 | 综合 |
| §3 六个误解 | ★ 每一节都有出处：误解1 → [`github-bot-principles.md`](../../../go/citest-simulation/github-bot-principles.md) §1；误解2 → [`github-webhook-deep-dive.md`](../../../go/citest-simulation/github-webhook-deep-dive.md) §0；误解3 → [`git-apps/12`](../../gitops/argocd-topics/git-apps/12-webhook-push-vs-pull.md) §8.2；误解4 → 同上 §6.4；误解5 → [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) §0；误解6 → [`gh-enterprise/19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) §5.2 |
| §4 三个"为什么" | 为什么不用 Actions → [`actions-to-webhook-migration.md`](../../../go/cr-check/actions-to-webhook-migration.md) §1.1 ★ 原文；为什么用 Ruleset → [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) §2.5；为什么校验器不直接改 → 本套新增（呼应 §10.1） |
| §5 速查卡 | 本套新写 |
| §6–8 | 本套新写 |

---

## 3. ★ 勘误与事实勘误（引用前必读）

| # | 勘误 | 影响 | 出处 |
|---|---|---|---|
| **E1** | ★ Argo CD webhook 路径在 v3.x 是 **`/api/webhook`**，不是 `/api/webhook/github` | 用旧路径 → **静默不生效**，表现为"延迟没降下来" | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §1 |
| **E2** | `syncWindows` **只在 AppProject 上**（v3.5.6 无 Application 级） | 需要不同时间窗 → 必须拆 AppProject | [`gh-enterprise/21`](../../gitops/argocd-topics/gh-enterprise/21-sync-windows-and-auto-sync.md) §1 |
| **E3** | `automated.enabled: null` **等同 enabled** | 不显式写 `enabled: false` = 关不掉自动同步 | 同上 §2 |
| **E4** | GitHub App **只有一个 Webhook URL**（官方保证） | 需要多端点 → 选一个 + 另一条链路兜底 | [`git-apps/11`](../../gitops/argocd-topics/git-apps/11-github-app-concepts.md) §2.3 |
| **E5** | GHES 的 `enterpriseBaseURL` **必须带 `/api/v3`** | 不带 → Notifications 回写失败 | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §5 |
| **E6** | ★ **Crossplane 已停用** | 带 Crossplane 的历史文档只是背景 | [`ucp/README.md`](../../gitops/README.md) |
| **E7** | commit status API 对同一 SHA+context 最多 **1000 次** | 超了返回 422 且被忽略 → 不要把 context 设成随时间变化的值 | [`gh-enterprise/20`](../../gitops/argocd-topics/gh-enterprise/20-argocd-webhook-and-notifications.md) §5.1 |

### 3.1 ★ 源文档之间的口径冲突（**以实测为准**）

| # | 冲突点 | 一方说法 | 另一方说法 | 处理 |
|---|---|---|---|---|
| **X1** | **GHES 到底有没有 Actions** | `ci-simulation-enterprise.md` §1.5：GHES **有** Actions 功能，但不提供托管 runner | `openshift-ci-prow-enterprise.md` §0.7：**GHES 不含** Actions | ✅ **已定（2026-11-30）：Actions 完全禁用**，与这个冲突无关——本套文档全部按"无可用 runner / 无 workflow 引擎"展开 |
| **X2** | **`commentControl` 三档的措辞** | `trigger/README.md`：`COMMENTS_DISABLED` = 不需要 `/gcbrun` | `trigger/trigger-github-pr.yaml` 注释：`NONE` = 不需要 `/gcbrun` | ★ **保守做法**：一律显式写 `--comment-control=COMMENTS_DISABLED`，不依赖默认值 |

---

## 4. ★ 必须实测确认的（不要照抄文档）

| # | 待验证项 | 怎么验 |
|---|---|---|
| **V1** | Cloud Build 写出来的 check 到底叫什么名字 | `gh api .../commits/<SHA>/check-runs` 和 `.../statuses` **两个都查** |
| **V2** | App 能否订阅 `merge_group`、check 能否报到合并组的 ref | 提 PR → 进队列 → 看 App 有没有收到事件 |
| **V3** | fork PR 会不会触发 CI | 开一个 fork PR 观察 |
| **V4** | PR trigger 下能否拿到 PR 号 / base SHA | `gcloud builds describe <BUILD_ID> --format='value(build.substitutions)'` |
| **V5** | `Statuses: Write` 权限在你们版本的 UI 里能否把 App 选为 expected source | 建 ruleset 时看 App 是否出现在下拉里 |
| **V6** | `metadata` 类 ruleset 规则是否需要 Enterprise 计划 | 看你们的环境 |
| **V7** | GHES 的规则分层 / 叠加语义 | 官方保证是"与"关系，但值得实测一次 |
| **V8** | ~~你们 GHES 的 Actions 到底禁到什么程度（Q1）~~ | ✅ **已定：完全禁用**。但仍建议确认**组织策略是否已落地**（策略没配 = 有人能偷偷开 Actions）→ `gh api /orgs/<ORG>/actions/permissions` |
| **V9** | ★ **GHES 版本是否支持 ruleset** | `gh api /repos/<O>/<R>/rulesets`（需 3.13+） |
| **V10** | ★ **PR trigger 下能拿到哪些 substitution** | `gcloud builds describe <ID> --format='value(build.substitutions)'`（看有没有 `$_PR_NUMBER` / `$_BASE_BRANCH`） |
| **V11** | ★ **build 里是不是浅克隆** | build 里执行 `git log --oneline` 看条数 —— 若只有 1 条，增量逻辑必须走 API 路线 |
| **V12** | **`[skip ci]` 在你们环境的行为** | 提一个带 `[skip ci]` 的 PR 观察 |

---

## 5. 代码资产（可直接跑）

| 路径 | 内容 | 怎么跑 |
|---|---|---|
| [`go/cr-check/`](../../gitops/argocd-topics/git-apps/cr-check/bin/cr-check) | ★ CR Check 服务完整实现（`cmd/server` + 9 个 `internal` 包） | `cd cr-check && make run` → 另开终端 `./scripts/send-test-event.sh` |
| [`go/cr-check/config/policy.yaml`](../../gitops/argocd-topics/git-apps/cr-check/config/policy.yaml) | ★ 策略配置（阈值/名单/窗口/CR 号载体） | 直接读 |
| [`go/cr-check/deploy/`](../../../go/cr-check/deploy/) | K8s 清单（Deployment/Service/Ingress/ConfigMap/PDB） | |
| [`go/citest-simulation/trigger/`](../../../go/citest-simulation/trigger/) | ★ CI 校验 + report 回填闭环模板 | `cd trigger && make demo` |
| [`ucp/argocd-topics/examples/rulesets/`](../../gitops/argocd-topics/examples/rulesets/) | ★ 8 份 ruleset JSON + `apply-rulesets.sh` + **`validate-rulesets.py`（P0-1 契约校验）** + commit 前缀模拟器 | |
| [`ucp/argocd-topics/examples/gitops-layout/`](../../gitops/argocd-topics/examples/gitops-layout/) | GitOps 仓库骨架（bootstrap / clusters / components） | |
| [`ucp/argocd-topics/examples/rulesets-enterprise/`](../../gitops/argocd-topics/examples/rulesets-enterprise/) | 企业版 ruleset 能力矩阵 + rollout 指南 | |

> ★ **`validate-rulesets.py` 就是 `03-architecture-review.md` §4 的 P0-1**——
> 它断言的正是 C1/C2/C3 三条契约。**接进 CI 就完成了一项 P0。**

---

## 6. 想深挖某个主题，从哪进

| 想了解 | 去读 |
|---|---|
| Argo CD 全部能力面（Redis/HA/SSO/排障/Workflows 评估） | [`ucp/argocd-topics/README.md`](../../gitops/argocd-topics/README.md) |
| GitHub App 全套（安装、webhook、权限、源码在哪） | [`git-apps/11`](../../gitops/argocd-topics/git-apps/11-github-app-concepts.md) |
| Rulesets 从零到精通 | [`git-apps/14`](../../gitops/argocd-topics/git-apps/14-rulesets-and-gitapp-gate.md) |
| CR Check 服务的完整设计（含接口定义、测试策略、工作量估算） | [`git-apps/13`](../../gitops/argocd-topics/git-apps/13-cr-check-go-design.md) |
| 自研 App 的可行性评估、24 条工程坑、M0–M7 路线图 | [`git-apps/Develop-git-apps.md`](../../gitops/argocd-topics/git-apps/Develop-git-apps.md) |
| 无 Actions 的完整替代矩阵（逐条） | [`gh-enterprise/19`](../../gitops/argocd-topics/gh-enterprise/19-no-actions-alternative-matrix.md) |
| 五层模型 / 触发矩阵 / 权限边界 / 落地顺序 / 8 个待拍板 | [`gh-enterprise/18`](../../gitops/argocd-topics/gh-enterprise/18-framework-github-first-gitops.md) |
| GHES × Cloud Build 施工图（6 Gate / W1–W9 / 三个 build config 样例） | [`ci-simulation-enterprise-cloud-build.md`](../../../go/citest-simulation/ci-simulation-enterprise-cloud-build.md) |
| 企业版 CI 路线 A/B/C 选型 | [`ci-simulation-enterprise.md`](../../../go/citest-simulation/ci-simulation-enterprise.md) |
| Actions → Webhook 迁移的完整论证与清单 | [`actions-to-webhook-migration.md`](../../../go/cr-check/actions-to-webhook-migration.md) |
| GitHub CI / Check 的概念全谱（Check vs Status、重跑、限流、竞态） | [`github-ci-test-concepts.md`](../../../go/cr-check/github-ci-test-concepts.md) |
| OpenShift CI / Prow 企业模型（可借鉴到 GHES + 自建 CI） | [`openshift-ci-prow-enterprise.md`](../../../go/citest-simulation/openshift-ci-prow-enterprise.md) |
| 跨集群 / GKE Fleet / GCP Project 治理 | [`gh-enterprise/24`](../../gitops/argocd-topics/gh-enterprise/24-gke-fleet-and-gcp-project-governance.md) · [`27`](../../gitops/argocd-topics/gh-enterprise/27-cluster-onboarding-and-fleet-templates.md) |
| 集群纳管的 GitOps 治理边界（哪类资源 Argo CD 管不了） | [`00-architecture-no-crossplane.md`](../../gitops/argocd-topics/00-architecture-no-crossplane.md) §3 |

---

## 关联文档

- 本套文档：[[Release/architecture/README]] · [[Release/architecture/00-architecture-overview]] ·
  [[Release/architecture/01-core-concepts]] · [[Release/architecture/02-flow-detail]] ·
  [[Release/architecture/03-architecture-review]] · [[Release/architecture/04-explaining-to-novices]]
- 上游原始资料：[[ucp/ucp-mindmap]] · [[ucp/argocd-mindmap]] · [[ucp/argocd-topics/README]] ·
  [[ucp/argocd-topics/git-apps/README]] · [[ucp/argocd-topics/gh-enterprise/README]]
- 仓库导航：[[gcp-mindmap]]
