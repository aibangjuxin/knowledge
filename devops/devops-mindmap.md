# DevOps 知识点分析

Analyze the `devops/` knowledge base. Categorize the buildpacks / kubeops / image-packaging / hermes documents by technical domain, summarize the key knowledge points, and present everything as a Markdown document with a Mermaid mindmap.

本文档覆盖 `devops/` 下的 **39 篇文档 / 7 个子域**。

> **一句话结论**
> ★ 这个目录只有 39 篇，但每篇都是**一个完整的范式**：
> `kubeops/`（6 篇）把 **Operator 范式**讲透，
> `buildpacks/`（4 篇）把 **CNB 生态**讲透，
> `docker/`（4 篇）讲**镜像怎么搬、怎么改、怎么瘦身**，
> `helm-render-options/` + `helm-sidecar/`（22 篇）讲**Helm 渲染该放在哪一层**。

---

## 文档体系分析

1. **`kubeops/`（6 篇）** — Operator 是什么、Reconcile Loop、GitHub push → K8s 交付、交付范式对比、动手实践
2. **`buildpacks/`（4 篇）** — CNB 生态、`lifecycle` 参考实现、**企业内部镜像构建治理**、`imgutil` 镜像操作库
3. **`docker/`（4 篇）** — 镜像离线打包与压缩（dexidp/dex 实测）+ **crane 镜像操作 CLI** + `FROM scratch` 与多阶段构建
4. **`helm-render-options/`（11 篇）** — Helm 渲染的 6 条替代路径（集群内 Job / 服务 API / Cloud Build+Webhook / GitOps / 准入期 / 回写 Git）
5. **`helm-sidecar/`（11 篇）** — Helm 渲染 + sidecar 注入的方案探索，含「不要把 helm 塞进 sidecar」的结论
6. **`hermes-bot-team/`、`hermes-perf/`（3 篇）** — 4-Bot 团队与性能/Token 消耗治理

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
    Hermes
      4Bot团队
      使用指南
      性能诊断
      Token消耗治理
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

### 4. Helm 渲染该放在哪一层（`helm-render-options/`、`helm-sidecar/`，22 篇）
`helm-render-options/`：**6 条渲染实现路径**的横向探索——
集群内 Job / 服务 API / Cloud Build+Webhook / 集群内 GitOps / 准入期渲染 / 回写 Git，
本质是在「**谁触发 / 谁执行 / 产物去哪**」三个轴上取不同值。

`helm-sidecar/`：**Helm 渲染 + sidecar 注入**的方案探索，
结论是「**不要把 helm 本身塞进 sidecar**」——
正确姿势是在 CI 期 `helm template` 渲染好，再把容器定义 patch 进 API 的 Deployment。

### 5. Hermes（`hermes-bot-team/`、`hermes-perf/`）
- `hermes-bot-team/`：**4-Bot 团队使用指南**（把一个 Agent 拆成 4 个角色协作）；
- `hermes-perf/hermes-slow-and-token-burn-solutions.md`：
  **Hermes 性能与 Token 消耗：诊断结论与解决方案**——
  与 `ucp/argocd-topics/session-token-usage.md` 属同一条线。

---

## 四条阅读路线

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
  → ../gcp/ucp/argocd-topics/session-token-usage.md
  → ../skills/skills-mindmap.md

路线 D · 想把镜像构建纳入统一治理（2 小时）
  buildpacks/README.md
  → buildpacks/lifecycle.md（六阶段 + 层模型 + rebase 机制）
  → buildpacks/enterprise-image-build.md（内部 builder / 内部 buildpack / 三种接入）
  → buildpacks/imgutil.md（镜像操作底层库）
  → ../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md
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

---

## 关联文档

- [../knowledge-mindmap.md](../knowledge-mindmap.md) ·
  [../gcp/ucp/argocd-mindmap.md](../gcp/ucp/argocd-mindmap.md) ·
  [../safe/safe-mindmap.md](../safe/safe-mindmap.md) ·
  [../skills/skills-mindmap.md](../skills/skills-mindmap.md)
- [kubeops/README.md](./kubeops/README.md) ·
  [kubeops/docs/01-what-is-kubeops.md](./kubeops/docs/01-what-is-kubeops.md) ·
  [kubeops/docs/02-how-it-works.md](./kubeops/docs/02-how-it-works.md) ·
  [docker/docs/01-offline-image-packaging.md](./docker/docs/01-offline-image-packaging.md) ·
  [docker/docs/02-crane-cli.md](./docker/docs/02-crane-cli.md) ·
  [helm-render-options/README.md](./helm-render-options/README.md) ·
  [helm-sidecar/README.md](./helm-sidecar/README.md)
- [buildpacks/README.md](./buildpacks/README.md) ·
  [buildpacks/lifecycle.md](./buildpacks/lifecycle.md) ·
  [buildpacks/enterprise-image-build.md](./buildpacks/enterprise-image-build.md) ·
  [buildpacks/imgutil.md](./buildpacks/imgutil.md)
