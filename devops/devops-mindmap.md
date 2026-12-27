# DevOps 知识点分析

Analyze the `devops/` knowledge base. Categorize the buildpacks / kubeops / image-packaging / hermes documents by technical domain, summarize the key knowledge points, and present everything as a Markdown document with a Mermaid mindmap.

本文档覆盖 `devops/` 下的 **69 篇文档 / 11 个子域**。

> **一句话结论**
> ★ 这个目录只有 69 篇，但每篇都是**一个完整的范式**：
> `kubeops/`（6 篇）把 **Operator 范式**讲透，
> `buildpacks/`（4 篇）把 **CNB 生态**讲透，
> `distroless/`（9 篇）把 **极简运行时镜像 + 企业 CI 闭环**讲透，
> `docker/`（4 篇）讲**镜像怎么搬、怎么改、怎么瘦身**，
> `helm-render-options/` + `helm-sidecar/`（22 篇）讲**Helm 渲染该放在哪一层**，
> `helm-adoption/`（10 篇）讲**已被 kubectl 创建的资源怎么平滑交给 Helm 管**，
> `github-issue/`（3 篇）讲**Issue 怎么管、CVE 结论怎么被审计**，
> `app-lifecycle/`（8 篇）讲**应用的生命周期与发布编排**——
> **OLM 是什么、Argo Rollouts / Flagger 怎么做灰度、Operator 怎么打包发布、
> 以及「GKE 上的服务到底该选哪条路」的决策手册**。

---

## 文档体系分析

1. **`kubeops/`（6 篇）** — Operator 是什么、Reconcile Loop、GitHub push → K8s 交付、交付范式对比、动手实践
2. **`buildpacks/`（4 篇）** — CNB 生态、`lifecycle` 参考实现、**企业内部镜像构建治理**、`imgutil` 镜像操作库
3. **`docker/`（4 篇）** — 镜像离线打包与压缩（dexidp/dex 实测）+ **crane 镜像操作 CLI** + `FROM scratch` 与多阶段构建
4. **`distroless/`（9 篇）** — 零基础概念地图 + 极简运行时镜像的概念 / 内部 `distroless-*` 家族目录学 / 上游构建与发布机制 / **distroless × CNB** / **GitHub → Cloud Build 自动化闭环** / 无 shell 运维 / **`scratch` 与 distroless 的概念对比与选型规则**
5. **`helm-render-options/`（11 篇）** — Helm 渲染的 6 条替代路径（集群内 Job / 服务 API / Cloud Build+Webhook / GitOps / 准入期 / 回写 Git）
6. **`helm-sidecar/`（11 篇）** — Helm 渲染 + sidecar 注入的方案探索，含「不要把 helm 塞进 sidecar」的结论
7. **`hermes-bot-team/`、`hermes-perf/`（3 篇）** — 4-Bot 团队与性能/Token 消耗治理
8. **`github-issue/`（3 篇）** — GitHub Issue 管理最佳实践（元数据体系 / 状态机 / 回溯机制）+ **CVE 场景的 triage 判定与回溯**（"这个 CVE 不合理 / 修不了"怎么写、怎么被审计）
9. **`app-lifecycle/`（8 篇）** — **应用生命周期与发布编排**：OLM（Operator Lifecycle Manager）是什么 / **Argo Rollouts 与 Flagger 的渐进式交付** / Operator 的打包与分发（CSV / Bundle / Catalog）/ **决策手册**——GKE 与自研服务各走哪条路 / **业务层灰度与 API 迁移**——流量切分、版本晋级、CRD 版本与 conversion webhook
10. **`helm-adoption/`（10 篇）** — **从 kubectl 手工部署迁移到 Helm 接管**：报错模型（`release: not found` vs「资源已存在」）/ `--take-ownership` 接管主方案 / 手工打标兼容方案（Helm < 3.17）/ **chart 保真度对齐**（能不能平滑取决于 chart 而不是命令）/ 迁移 Runbook / 备选方案取舍 / 风险清单与静默失败 / 参考资料与本机验证记录 / **对象名被加前缀的排查**（ServiceAccount/KSA 名字断裂）

---

## 知识点 MindMap

```mermaid
mindmap
  root((DevOps\n范式集))
    KubeOps
      是什么
        同名项目消歧
        Operator范式
      工作原理
        Reconcile Loop
        事件管线
      交付链路
        GitHub push
        Worker follow流
        K8s部署
      范式对比
        交付范式选型
      动手实践
        最小Operator
        GitHub交付链路
    Buildpacks
      CNB生态
      lifecycle参考实现
        六阶段
        TOML数据契约
        层模型
      企业镜像构建治理
        统一基线
        批量修CVE
        内部buildpack
      imgutil镜像操作库
    Distroless
      是什么
        三个问题
        代价清单
      内部家族目录学
        三类来源
        nginx与squid
      上游构建发布
        bazel与rules_oci
        生命周期标记
      与CNB配合
        runimage角色
        ABI兼容与rebase
      企业CI闭环
        三层分离
        触发器矩阵
      无shell运维
        调试矩阵
        探针与PID1
      scratch对比选型
        runtimebase概念
        漏洞面四维度
        CVE修复单位
        认定词表
    镜像离线
      离线打包
      压缩
      dex实测
    crane 镜像操作
      查digest
      搬运保digest
      加层与改元数据
      多架构裁剪
    Helm 渲染位置
      集群内Job
      服务API
      CloudBuild+Webhook
      GitOps控制器
      准入期渲染
      回写Git
    Helm Sidecar
      方案探索
      注入机制
      不要塞helm本身
    Helm 接管迁移
      场景与报错
        release not found
        资源已存在
      接管方案
        take-ownership
        手工打标
      保真度
        chart逐字段对齐
        ConfigMap内容回填
      流程与风险
        备份与回退
        卸载语义变化
      命名与排查
        SA名前缀断裂
        两份SA并存
    Hermes
      4Bot团队
      使用指南
      性能诊断
      Token消耗治理
    GitHub Issue
      元数据体系
        issueType与label
        milestone与project
        子Issue与依赖
      状态机
        status与关闭原因
      回溯机制
        closingKeywords
        duplicate标记
      CVE判定
        存在性与可达性
        结论词表
        Dependabot dismiss映射
    AppLifecycle
      OLM是什么
        Operator Lifecycle Manager
        Catalog与Subscription
        安装计划与升级
      渐进式交付
        Argo Rollouts
        Flagger
        Cloud Deploy灰度
      Operator分发
        CSV与Bundle
        CatalogSource
        多租户OperatorGroup
      决策手册
        GKE自研服务
        四种方案对比
        反模式与检查清单
```

---

## 主要知识领域详解

### 1. KubeOps（`kubeops/`）—— 本目录的主线，5 篇按编号递进
- `01-what-is-kubeops.md`：**KubeOps 是什么**（含**同名项目消歧**——
  先说清楚"我们说的不是那个同名项目"，这是好文档的标志）；
- `02-how-it-works.md`：**工作原理——Reconcile Loop 与事件管线**；
- `03-github-push-to-k8s-flow.md`：**那个场景：GitHub push → Worker follow 流 → K8s 部署**；
- `04-delivery-paradigms.md`：**交付范式对比与选型决策**；
- `05-hands-on.md`：**动手实践——最小可运行 Operator 与 GitHub 交付链路**。

> 五篇连起来正好是"**概念 → 原理 → 场景 → 选型 → 动手**"，
> 是全库少见的完整教学序列。

### 2. Buildpacks / CNB（`buildpacks/`，4 篇）
- `README.md`：**Buildpacks / CNB 生态**概览；
- `lifecycle.md`：**`buildpacks/lifecycle`——CNB 规范的参考实现**。
  把「造镜像」拆成六个阶段（analyzer→detector→restorer→extender→builder→exporter），
  阶段之间靠 **TOML 文件流**串联；讲清 buildpack 的 detect/build/exec.d 三个接口、
  **launch/build/cache 三位一体的层模型**、rebase / 缓存 / 可复现构建 / SBOM 四个关键机制，
  以及**退出码分段**（11/12 = 版本不兼容，不是代码问题）。
- `enterprise-image-build.md`：**企业内部镜像构建——把 buildpack 逻辑搬进内部流水线**。
  核心论点：引入 CNB 的收益**不是「另一种写 Dockerfile 的方式」**，
  而是**把构建策略从每个代码仓库搬到一个可版本化、可审计的 builder 镜像上**；
  给出六个可落地能力（统一基线 / 批量修 CVE / 供应链可信 / 构建提速 / 内网离线 / 合规前置）
  与 Cloud Build / Tekton / kpack 三种接入方式、四阶段落地路线。
- `imgutil.md`：**`buildpacks/imgutil`——CNB 生态的镜像操作库**，
  是"用标准方式操作镜像"（而非手搓 Dockerfile）的入口。

> 这四篇连起来正好是"**生态 → 规范实现 → 企业落地 → 底层库**"。

### 3. 镜像离线打包与 registry 层操作（`docker/`，4 篇）
`01-offline-image-packaging.md`：**Docker 镜像离线打包与压缩（dexidp/dex 实测）**——
在无外网环境里把镜像搬过去的完整方案。

`02-crane-cli.md`：**crane 镜像操作 CLI**——不依赖 docker daemon，
直接对着 registry 的 HTTP API 查 digest / 搬镜像（**保留 digest**）/ 多架构裁剪 / 给镜像加层 / 改元数据。
与 01 是互补关系：01 在**文件系统层**压小，02 在**registry 层**做搬运与改写。

`03-from-scratch-multi-stage-build.md`：**`FROM scratch` 与多阶段构建**——
零文件系统底座的原理，以及它与 CVE 修复的真实关系（**只消除 OS 包维度漏洞面，不修复漏洞**）。

### 4. Distroless 零基础概念地图与极简运行时镜像（`distroless/`，9 篇）

这一组是 **「底座形态 + 企业流水线」** 两条线的合流点。

- `README.md`：**Distroless 概览** —— 目录索引 + 速查卡（家族表 / tag 矩阵 / EOL / 签名身份）。
- `00-concepts-prerequisites.md`：**零基础概念地图** —— 面向「完全没接触过容器镜像」的人：3 个心智模型（镜像怎么叠 / tag vs digest / 构建期 vs 运行期）+ 8 个必认名词（image / layer / manifest / index / config / registry / tag / digest）+ **3 个 5 分钟实测实验**（只用 crane，不需要 docker daemon）+ 10 题自测 + 8 条常见误解。
- `01-what-is-distroless.md`：**直接回答三个问题** —— What is distroless image? How minimal is this container's base image? Why using / Why build this? 讲清「distroless ≠ 没有 OS」、四个变体的逐层叠加（static → base-nossl → base → cc）、**代价清单**（没有 shell / 没有 RUN / 探针没有 wget / glibc 版本必须 ≥ 构建环境）、以及**上游镜像家族全景与 EOL 政策**。
- `02-internal-image-catalogue.md`：**企业内部 `distroless-*` 家族目录学** —— 把内部的 12 类镜像名拆成**三类来源**：① 上游直用（static/base/cc/python3/nodejs）② **上游底座 + 自建内容**（nginx/squid）③ 纯自建或第三方（azul-jre / dotnet-*，**上游 distroless 根本没有这些**）；给出**三条自建路线**（rules_distroless / deb 抽取 / scratch）的取舍与命名规范。
- `03-upstream-build-and-release.md`：**上游是怎么造与发布的** —— Bazel + rules_oci + Debian `.deb` 解包的组装原理；Cloud Build 里的 bazel-remote(GCS 缓存) + crane 推送 + cosign keyless + SPDX SBOM；**`update-available-*` / `deprecated-public-image-*` 这套生命周期标记机制**（把「镜像漂移」变成可查询的）；以及 10 条 GitHub workflow 的分工。
- `04-distroless-with-buildpacks.md`：**distroless × CNB** —— distroless 在 CNB 里的角色是 **run image**；**实测**官方镜像 config（`User=0` / 空 entrypoint / 17 层）对照规范逐条核验；**ABI 兼容性到底承诺了什么**；rebase 成立与不成立的边界；**官方 distroless 没有 `io.buildpacks.rebasable` label → 必须自建 run image** 才能 rebase。
- `05-enterprise-ci-automation.md`：**GitHub 分支 → Cloud Build → 制品面的自动化闭环** —— 控制面/构建面/制品面/运行面**四层分离**；**触发器矩阵**（github / schedule / pubsub / manual）与「上游漂移 → Pub/Sub → 重建」的事件化链路；Cloud Build 配置模板（含 staging/prod 双仓库的必要性）；签名与 Binary Authorization 准入；P0–P3 落地路线与排错手册。
- `06-operations-without-shell.md`：**没有 shell 怎么运维** —— 调试手段矩阵（ephemeral container / 调试 Pod / `:debug` 变体 / crane 静态分析）；**PID 1 与 SIGTERM 转发**（squid 必须用静态编译 wrapper）；**探针别写 `command: ["wget"]`**；nginx / squid 的具体运维要点；digest 引用带来的精确回滚。
- `07-scratch-vs-distroless.md`：**`scratch` 与 distroless 的概念对比与选型规则** —— 纠正「`scratch` 是 Build Image 的一部分」这个概念错位（它其实是 **runtime base**，与 Build Image 同属一条多阶段流水线的两个角色）；提出**漏洞面四维度模型**（①OS 包 ②语言运行时 ③应用依赖 ④运行期能力），说明两者**只动 ①④**，真修永远在 builder；把 scratch 与 distroless 定位成**同一条轴（底座最小化程度）上的两个刻度**，差异只有两条——**底座维护责任**与**CVE 修复单位**（一个 base digest vs 整个 rootfs）；给出**组合模型**（按角色分工：基础设施镜像用 distroless 底座、应用镜像用 distroless、特殊镜像才 scratch）、**8 条选型规则**、**CVE 认定词表**（FIXED / NOT_AFFECTED / MITIGATED / ACCEPTED_RISK）与**收益最大化的三个拐点**（门禁 fail-closed / 出现 RCE 二次利用 / 拉取调度是瓶颈）。

### 5. Helm 渲染该放在哪一层（`helm-render-options/`、`helm-sidecar/`，22 篇）
`helm-render-options/`：**6 条渲染实现路径**的横向探索——
集群内 Job / 服务 API / Cloud Build+Webhook / 集群内 GitOps / 准入期渲染 / 回写 Git，
本质是在「**谁触发 / 谁执行 / 产物去哪**」三个轴上取不同值。

`helm-sidecar/`：**Helm 渲染 + sidecar 注入**的方案探索，
结论是「**不要把 helm 本身塞进 sidecar**」——
正确姿势是在 CI 期 `helm template` 渲染好，再把容器定义 patch 进 API 的 Deployment。

### 6. Hermes（`hermes-bot-team/`、`hermes-perf/`）
- `hermes-bot-team/`：**4-Bot 团队使用指南**（把一个 Agent 拆成 4 个角色协作）；
- `hermes-perf/hermes-slow-and-token-burn-solutions.md`：
  **Hermes 性能与 Token 消耗：诊断结论与解决方案**——
  与 `ucp/argocd-topics/session-token-usage.md` 属同一条线。

### 7. GitHub Issue 管理与 CVE 判定回溯（`github-issue/`，3 篇）

这一组是**「治理工具怎么用」+「治理结论怎么被审计」**两条线的交点。

- `README.md`：**目录索引 + 速查卡**（issue type ≤25 / 默认 10 个 label / sub-issue ≤100 与 8 层嵌套 /
  status 七态 / 关闭原因三种 / PR↔issue 关联上限各 10 / Dependabot dismiss 口径）。
- `00-issue-management-best-practice.md`：**Issue 管理最佳实践（通用）**——
  能力边界与"不擅长什么" → 元数据体系（issue type / label / milestone / project / sub-issue / 依赖）→
  生命周期与状态机（**"用 `completed` 关掉一个决定不做的事 = 报表口径失真"**）→
  模板与分诊（issue forms、`.github/ISSUE_TEMPLATE/`、saved replies）→
  **关联与回溯机制**（closing keywords 只对默认分支生效、duplicate 三种官方标记方式）→
  自动化与 gh CLI → 12 条反模式 → 仓库落地清单。
- `01-cve-triage-with-github-issues.md`：**CVE 场景落地**——
  Issue ↔ CVE 映射模型（**CVE ID 是台账主键，Issue 是决策载体**）→
  **Triage 判定树**（存在性 → 可达性 → 可修复性 → 风险接受，缺一维就不成立）→
  **「CVE 不合理 / 无法修复」四类场景**（误报 / 无补丁 / 风险可接受 / 重复）各自的
  判定标准、必需证据、批准人、**复议触发条件** → 结论词表（沿用 07 文档的
  FIXED / NOT_AFFECTED / MITIGATED / ACCEPTED_RISK，补 WONTFIX / DUPLICATE / INVALID）→
  标签与看板字段 → **Dependabot dismiss 映射**（**先有 Issue 结论，再 dismiss alert**）→
  GHSA / CVE 发布规范 → 证据链与四条审计要求。

### 8. 应用生命周期与发布编排（`app-lifecycle/`，8 篇）

这一组回答的是「**一个应用从提交到上线，谁来决定它怎么发布、怎么灰度、怎么回滚**」。

- `README.md`:**目录索引 + 一句话结论 + 消歧**——把交付链拆成三段
  （期望状态放在哪 → 谁把它落到集群 → 怎么放量），
  并明确 **OLM 只解决其中「Operator 本身怎么被安装升级」这一小段**。
- `docs/01-what-is-olm.md`:**OLM 是什么**——OLM v0 的 5 个 CRD
  （**CSV / Subscription / InstallPlan / CatalogSource / OperatorGroup**）、
  依赖解析与升级链、**OLM v1 的 operator-controller + catalogd**、
  以及 8 条常见误解（**"OLM 能管我的应用发布"是最贵的一条**）。
- `docs/02-lifecycle-landscape.md`:**全景地图**——
  **「期望状态载体 × 执行者 × 放量策略」三轴模型**、
  工具横评（Argo CD / Flux / Helm / Rollouts / Flagger / OLM / Crossplane / Config Sync）、
  选型决策树。
- `docs/03-gke-cloud-deploy.md`:**GCP / GKE 场景**——
  **Cloud Deploy** 的 DeliveryPipeline / Target / Approval / Job / DeployPolicy 全套、
  **GKE 集群型 target**、多集群晋级、与 Config Sync / OLM 的分工边界。
- `docs/04-own-services.md`:**自研服务场景**——
  CI+kubectl / Argo CD / Argo CD+Rollouts / Flagger 四种方案对比、
  **单一写者原则**（GitOps 与 Cloud Deploy 不可同时写同一 Deployment）、
  什么时候该写 Operator（判据 + 真实成本）。
- `docs/05-operator-packaging.md`:**Operator 怎么打包与分发**——
  **CSV → Bundle → Catalog → CatalogSource → Subscription** 的完整链路、
  **Bundle Dockerfile 的 LABEL 契约**、FBC 目录结构与 `opm` 工具链、
  **Upgrade Safety Checks**、多租户 OperatorGroup。
- `docs/06-decision-playbook.md`:**决策手册**——30 秒决策树、
  三个剧本（GCP 原生 / 开源 GitOps / 扩展分发）、
  13 条反模式与四组落地检查清单。
- `docs/07-business-rollout-and-api-migration.md`:**业务层灰度与 API 迁移**——
  **k8s 原生滚动 ≠ 业务灰度**（原生按 pod 数分流，不是受控切流）、
  **三种「晋级」的分工**（Cloud Deploy 晋级环境 / Rollouts 切流量 / Argo CD 同步期望状态）、
  流量切流两种模式与**指标分析**、**多版本共存**的 API / 数据 / 事件兼容要求与 expand-contract 迁移；
  infra 侧则是 **CRD 的 served / storage / storedVersions**、
  **conversion webhook** 与官方七步版本升级流程。

> 这八篇连起来是「**OLM 是什么 → 全景与选型 → GKE 上怎么做 → 自研服务怎么管 →
> Operator 怎么发 → 怎么决策 → 业务层灰度与 API 迁移怎么落地**」，正好补上 `kubeops/` 只讲 Operator 原理、
> 却没讲「**谁来编排发布**」的那一段。

---

## 七条阅读路线

```
路线 A · 想理解 Operator 范式（2 小时）
  kubeops/docs/01-what-is-kubeops.md → 02-how-it-works.md
  → 04-delivery-paradigms.md → 05-hands-on.md

路线 B · 离线环境搬镜像（1 小时）
  docker/docs/01-offline-image-packaging.md
  → docker/docs/02-crane-cli.md
  → ../cloud/docker/multistage-builds/distroless.md
  → ../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md

路线 C · 治理 Agent 的 Token 消耗（1 小时）
  hermes-perf/hermes-slow-and-token-burn-solutions.md
  → ../gcp/platform/gitops/argocd-topics/session-token-usage.md
  → ../skills/skills-mindmap.md

路线 D · 想把镜像构建纳入统一治理（2 小时）
  buildpacks/README.md
  → buildpacks/lifecycle.md（六阶段 + 层模型 + rebase 机制）
  → buildpacks/enterprise-image-build.md（内部 builder / 内部 buildpack / 三种接入）
  → buildpacks/imgutil.md（镜像操作底层库）
  → ../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md

路线 E · 想统一基础镜像并纳入 CI 治理（2 小时）
  distroless/00-concepts-prerequisites.md（零基础概念地图）
  → distroless/README.md
  → distroless/01-what-is-distroless.md（概念与代价清单）
  → distroless/02-internal-image-catalogue.md（内部家族来源与自建路线）
  → distroless/07-scratch-vs-distroless.md（scratch 对比与选型规则）
  → distroless/04-distroless-with-buildpacks.md（run image / ABI / rebase）
  → distroless/05-enterprise-ci-automation.md（触发器与门禁闭环）
  → ../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md

路线 F · 想把 CVE 结论管成可审计的流程（1.5 小时）
  github-issue/README.md（速查卡 + 判定词表）
  → github-issue/00-issue-management-best-practice.md（元数据 / 状态机 / 回溯机制）
  → github-issue/01-cve-triage-with-github-issues.md（triage 判定树 + dismiss 映射）
  → distroless/07-scratch-vs-distroless.md（CVE 认定词表来源）
  → ../safe/fix-cve/how-to-use-dependabot.md（告警侧能力边界）

路线 G · 想搞清「应用的生命周期与发布编排」（1.5 小时）
  app-lifecycle/README.md（三段拆解 + 消歧）
  → app-lifecycle/docs/01-what-is-olm.md（OLM 到底管什么）
  → app-lifecycle/docs/02-lifecycle-landscape.md（三轴模型 + 选型决策树）
  → app-lifecycle/docs/03-gke-cloud-deploy.md（GKE / Cloud Deploy 剧本）
  → app-lifecycle/docs/04-own-services.md（自研服务四种方案）
  → app-lifecycle/docs/05-operator-packaging.md（Operator 打包与分发）
  → app-lifecycle/docs/06-decision-playbook.md（决策树 + 反模式 + 检查清单）
  → app-lifecycle/docs/07-business-rollout-and-api-migration.md（业务灰度 + CRD 版本迁移）
  → kubeops/docs/04-delivery-paradigms.md（同一问题的另一种切法）
```

---

## 结论

1. **`kubeops/` 的五篇递进是全库最好的"教学序列"范例**：
   概念（含消歧）→ 原理 → 场景 → 选型 → 动手，可以直接当模板抄。
2. **Operator 范式的核心是 Reconcile Loop**：
   声明"期望状态"而不是"执行步骤"——这一条理解了，
   Argo CD / Flux / KubeOps 就不再是三个东西。
3. **离线打包与 base image 修复是同一个约束的两面**：
   内网环境拉不到上游镜像，就必须自建并长期维护——这正是 `safe/fix-cve/` 的主题。
4. **CNB 的真正价值是「构建治理权的转移」**：
   把「公司统一用什么 JDK / 基础镜像怎么修 CVE」这类决定，
   从「所有仓库改一遍 Dockerfile」变成「改一个 builder 镜像的 tag/digest」——
   后者在供应链层面物理上不会漂移。
5. **`github-issue/` 补的是「结论怎么被审计」这一段**：
   CVE 治理真正难的不是修，是**判定"这个 CVE 不合理 / 修不了"并让它经得起复核**——
   判定树（存在性→可达性→可修复性→风险接受）+ 证据分级 + 复议日期 + dismiss 映射，
   正好接在 `distroless/07` 的 CVE 认定词表和 `safe/fix-cve/` 的修复闭环之间。
6. **`app-lifecycle/` 补的是「谁来编排发布」这一段**：
   把交付链拆成「期望状态载体 / 执行者 / 放量策略」三轴后，
   OLM 只是其中「Operator 自身怎么被装与升级」的一小段——
   **应用自己的 rolling 要么交给 Cloud Deploy（多集群晋级），
   要么交给 Argo Rollouts / Flagger（单集群灰度与自动回滚），要么老实写 RollingUpdate**。
   选型错了的代价是**两套控制器互相改同一个 Deployment**，
   所以「单一写者原则」是这一组最重要的结论。

### 9. Helm 接管迁移（`helm-adoption/`，10 篇）
`helm-adoption/`：**已有 kubectl 创建的资源，如何平滑交给 Helm 管**——
先厘清一个最容易混淆的点：`helm upgrade` 报 `release: not found`（**缺 release 记录**）
与 `helm install` 报「资源已存在」（**缺归属标记**）是两个不同的问题，解法不同。

**主方案**是 Helm 3.17+ / 4.x 的 `--take-ownership`：
它同时跳过归属校验、补写归属标记、把对象拉齐到 release 状态，
一条 `helm upgrade --install --take-ownership` 完成接管（**第一次必须带 `--no-hooks`**，
因为没有历史 release 时走的是 install 路径，hook 会被真的执行）。
更老的版本用「三件套归属元数据」手工打标：
`app.kubernetes.io/managed-by=Helm` label + `meta.helm.sh/release-name` +
`meta.helm.sh/release-namespace` 注解。

**但能不能平滑，取决于 chart 保真度，不取决于命令**：
chart 与线上不一致时，Helm 会把线上改过的 ConfigMap 内容覆盖回去、
把 chart 没声明的字段 prune 掉、把 `managed-by` 写进 Pod 模板触发滚动更新——
这些**都不报错**。所以流程是「先对齐 chart → 再备份 → 再 dry-run 审 PATCH → 再接管 → 再逐字段 diff 验证」。

**接管的第二个高频事故是「名字被加了前缀」**：chart 里定义的 ServiceAccount（KSA）
实际名字变成 `<release>-<chart>-<suffix>`（因为 `fullname` helper 默认拼了 `.Release.Name`）。
SA 是被引用的身份——Deployment 的 `spec.template.spec.serviceAccountName`、
SA 上的 `imagePullSecrets`、云身份注解、RBAC 绑定全指着它，
名字一断就是 `serviceaccount not found` / `ErrImagePull` / 403。
关键是记住：**Helm 从不改名**，名字在渲染那一步就有了；
先 `helm template` 离线渲染看名字，再去集群里确认是不是「两份 SA 并存」，
解法是把名字收敛到**一个 values 变量**（同时驱动 SA 名与引用名），而不是想办法「忽略前缀」——
Kubernetes 没有别名机制，忽略前缀是做不到的。

接管之后还有三个语义变化必须提前知道：
`helm uninstall` 会删掉整套资源（不是删一个资源）、
`helm rollback` 回不到迁移前（revision 1 就是接管后的状态）、
以及必须清除所有 kubectl 直改旁路，否则 Helm 与 kubectl 会来回拉锯。

---

## 关联文档

- [../knowledge-mindmap.md](../knowledge-mindmap.md) ·
  [../gcp/platform/gitops/argocd-mindmap.md](../gcp/platform/gitops/argocd-mindmap.md) ·
  [../safe/safe-mindmap.md](../safe/safe-mindmap.md) ·
  [../skills/skills-mindmap.md](../skills/skills-mindmap.md)
- [kubeops/README.md](./kubeops/README.md) ·
  [kubeops/docs/01-what-is-kubeops.md](./kubeops/docs/01-what-is-kubeops.md) ·
  [kubeops/docs/02-how-it-works.md](./kubeops/docs/02-how-it-works.md) ·
  [docker/docs/01-offline-image-packaging.md](./docker/docs/01-offline-image-packaging.md) ·
  [docker/docs/02-crane-cli.md](./docker/docs/02-crane-cli.md) ·
  [helm-render-options/README.md](./helm-render-options/README.md) ·
  [helm-sidecar/README.md](./helm-sidecar/README.md)
- [helm-adoption/README.md](./helm-adoption/README.md) ·
  [helm-adoption/docs/01-scenario-and-error-model.md](./helm-adoption/docs/01-scenario-and-error-model.md) ·
  [helm-adoption/docs/02-take-ownership.md](./helm-adoption/docs/02-take-ownership.md) ·
  [helm-adoption/docs/03-ownership-metadata-manual-adoption.md](./helm-adoption/docs/03-ownership-metadata-manual-adoption.md) ·
  [helm-adoption/docs/04-chart-fidelity.md](./helm-adoption/docs/04-chart-fidelity.md) ·
  [helm-adoption/docs/05-migration-runbook.md](./helm-adoption/docs/05-migration-runbook.md) ·
  [helm-adoption/docs/06-alternatives-and-tradeoffs.md](./helm-adoption/docs/06-alternatives-and-tradeoffs.md) ·
  [helm-adoption/docs/07-risks-and-pitfalls.md](./helm-adoption/docs/07-risks-and-pitfalls.md) ·
  [helm-adoption/docs/08-references.md](./helm-adoption/docs/08-references.md) ·
  [helm-adoption/docs/09-object-name-prefix-troubleshooting.md](./helm-adoption/docs/09-object-name-prefix-troubleshooting.md)
- [distroless/README.md](./distroless/README.md) ·
  [distroless/00-concepts-prerequisites.md](./distroless/00-concepts-prerequisites.md) ·
  [distroless/01-what-is-distroless.md](./distroless/01-what-is-distroless.md) ·
  [distroless/02-internal-image-catalogue.md](./distroless/02-internal-image-catalogue.md) ·
  [distroless/03-upstream-build-and-release.md](./distroless/03-upstream-build-and-release.md) ·
  [distroless/04-distroless-with-buildpacks.md](./distroless/04-distroless-with-buildpacks.md) ·
  [distroless/05-enterprise-ci-automation.md](./distroless/05-enterprise-ci-automation.md) ·
  [distroless/06-operations-without-shell.md](./distroless/06-operations-without-shell.md) ·
  [distroless/07-scratch-vs-distroless.md](./distroless/07-scratch-vs-distroless.md)
- [github-issue/README.md](./github-issue/README.md) ·
  [github-issue/00-issue-management-best-practice.md](./github-issue/00-issue-management-best-practice.md) ·
  [github-issue/01-cve-triage-with-github-issues.md](./github-issue/01-cve-triage-with-github-issues.md)
- [app-lifecycle/README.md](./app-lifecycle/README.md) ·
  [app-lifecycle/docs/01-what-is-olm.md](./app-lifecycle/docs/01-what-is-olm.md) ·
  [app-lifecycle/docs/02-lifecycle-landscape.md](./app-lifecycle/docs/02-lifecycle-landscape.md) ·
  [app-lifecycle/docs/03-gke-cloud-deploy.md](./app-lifecycle/docs/03-gke-cloud-deploy.md) ·
  [app-lifecycle/docs/04-own-services.md](./app-lifecycle/docs/04-own-services.md) ·
  [app-lifecycle/docs/05-operator-packaging.md](./app-lifecycle/docs/05-operator-packaging.md) ·
  [app-lifecycle/docs/06-decision-playbook.md](./app-lifecycle/docs/06-decision-playbook.md) ·
  [app-lifecycle/docs/07-business-rollout-and-api-migration.md](./app-lifecycle/docs/07-business-rollout-and-api-migration.md)
- [buildpacks/README.md](./buildpacks/README.md) ·
  [buildpacks/lifecycle.md](./buildpacks/lifecycle.md) ·
  [buildpacks/enterprise-image-build.md](./buildpacks/enterprise-image-build.md) ·
  [buildpacks/imgutil.md](./buildpacks/imgutil.md)
