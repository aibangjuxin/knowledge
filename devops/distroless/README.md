# Distroless —— 极简运行时镜像体系与企业落地

> **一句话结论**：distroless 不是「一个更小的 Ubuntu」，而是**一条把「运行期需要什么」写死在构建期**的工程路线：
> 镜像里只留 libc、CA 证书、时区和你的应用，**没有 shell、没有包管理器、没有 busybox**。
> 它带来三件事：**扫描器信噪比大幅提升、供应链溯源范围大幅缩小、运行时攻击面大幅收窄**；
> 代价是**调试能力、动态打补丁能力、多阶段构建纪律**三项都要自己补回来。
>
> **如果你是第一次接触容器镜像**：先读 [00-concepts-prerequisites.md](00-concepts-prerequisites.md)，
> 再回来读本目录其余内容。
>
> 本目录回答的是**企业视角**的问题：这个东西能不能用、用在哪、怎么和 CNB/buildpacks 配合、
> 怎么让 GitHub 分支一提交就自动触发 GCP Cloud Build 完成重建、以及我们内部那一堆
> `distroless-nginx` / `distroless-squid` / `distroless-azul-jre*` / `distroless-dotnet-*`
> 到底是从哪来的、该怎么维护。

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [00-concepts-prerequisites.md](00-concepts-prerequisites.md) | **零基础概念地图** —— 3 个心智模型（镜像怎么叠 / tag 与 digest 的区别 / 构建期与运行期的分界）+ 8 个必认名词 + **3 个 5 分钟实测实验**（只用 crane，不需要 docker）+ 10 题自测 + 8 条常见误解 | **完全没接触过容器镜像的人从这里开始** |
| [01-what-is-distroless.md](01-what-is-distroless.md) | **直接回答三个问题**：What is distroless image? How minimal is this container's base image? Why using / Why build this? 含镜像家族全景、tag 矩阵、EOL 政策、最小化代价清单 | 第一次接触这个概念 / 要向别人解释「为什么我们的镜像这么小」 |
| [02-internal-image-catalogue.md](02-internal-image-catalogue.md) | **企业内部 `distroless-*` 家族目录学**：把内部看到的 12 类镜像名分成「上游直用 / 上游+自建 / 纯自建」三类，逐个给出真实来源；自建的三条技术路线（rules_distroless / deb 抽取 / vendor 二进制）与取舍；nginx / squid 这类基础设施镜像的具体造法与命名规范 | 平台团队要维护自己的镜像家族 / 要给内部目录做「哪些能删、哪些得留」的盘点 |
| [03-upstream-build-and-release.md](03-upstream-build-and-release.md) | **上游是怎么造与发布的**：bazel + rules_oci + deb 抽取 + container_structure_test；Cloud Build 里的 bazel-remote(GCS 远程缓存) + crane 推送 + cosign keyless 签名 + SPDX SBOM；tag 矩阵与 commit-sha tag；**`update-available-*` / `deprecated-public-image-*` 这套生命周期标记机制**；上游 GitHub Actions 那几条 workflow 各自干什么 | 要自己复刻一条上游级发布流水线 / 要看懂「镜像什么时候算废弃」 |
| [04-distroless-with-buildpacks.md](04-distroless-with-buildpacks.md) | **distroless × CNB/buildpacks**：distroless 在 CNB 里的角色是 **run image**；ABI 兼容性承诺到底承诺了什么；rebase 什么时候成立、什么时候必须重建；自建 builder 的拼装方式；内部 buildpack 与 distroless 的配合；何时用 Dockerfile、何时用 CNB | 要把「统一基础镜像」和「统一构建治理」两件事合成一件事的团队 |
| [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md) | **理想状态的落地**：GitHub 分支 → Cloud Build Trigger → 构建 → 扫描 → 签名 → 推 GAR → 晋级部署；控制面/构建面/制品面三层分工；触发器矩阵（push / PR / 定时 / 上游漂移）；Cloud Build 配置模板；镜像来源三选一；四阶段落地路线与排错手册 | 要把镜像家族纳入 CI 治理的平台团队 / 要做「定时重建」的人 |
| [06-operations-without-shell.md](06-operations-without-shell.md) | **没有 shell 怎么运维**：调试手段矩阵（debug tag / kubectl debug / ephemeral container / sidecar）、PID 1 与信号转发、探针怎么做（没有 wget/curl）、配置注入、nginx/squid 的具体运维要点、升级回滚 | 值班 SRE / 要把 distroless 镜像真正投到生产的团队 |
| [07-scratch-vs-distroless.md](07-scratch-vs-distroless.md) | **`scratch` 与 distroless 的概念对比与选型规则**：纠正「`scratch` 是 Build Image 的一部分」这个错位（它其实是 **runtime base**）；**漏洞面四维度模型**（OS 包 / 语言运行时 / 应用依赖 / 运行期能力）；两者是**同一条轴上的两个刻度**，真正的差异只有两条——**底座维护责任**与**CVE 修复单位**（一个 base digest vs 整个 rootfs）；给出**组合模型**（按角色分工，而不是把两套技术混在一个镜像里）、**8 条选型规则**、**CVE 认定词表**（FIXED / NOT_AFFECTED / MITIGATED / ACCEPTED_RISK）、以及**收益最大化的三个拐点** | 搞清楚「我们到底在选什么」 / 要写基础镜像规范 / 做 CVE 评审口径认定的人 |

---

## 速查卡

| 维度 | 事实 |
|---|---|
| 上游仓库 | [github.com/GoogleContainerTools/distroless](https://github.com/GoogleContainerTools/distroless) |
| 镜像仓库 | `gcr.io/distroless/*`（**底层服务已迁到 Artifact Registry**，域名保留是为了兼容，不需要改构建） |
| 发行版 | Debian 13（trixie），采用 **UsrMerge** 目录布局 |
| 官方家族 | `static` / `base` / `base-nossl` / `cc` / `java-base` / `java17` / `java21` / `java25` / `nodejs22` / `nodejs24` / `nodejs26` / `python3` |
| Tag 矩阵 | `latest` / `nonroot` / `debug` / `debug-nonroot`；架构后缀 `:latest-amd64` 等；另有一套 commit-sha tag |
| nonroot UID | **65532**（`nonroot` 用户）；`nobody` = 65534；`root` = 0 |
| 体积 | `static` ≈ 2 MiB；`alpine` ≈ 5 MiB；`debian` ≈ 124 MiB |
| 签名 | 全部 **cosign keyless** 签名，identity = `keyless@distroless.iam.gserviceaccount.com`，issuer = `https://accounts.google.com` |
| 构建方式 | 上游用 **bazel**（rules_oci + rules_distroless），产出层直接来自 Debian 的 `.deb` 包 |
| 发布方式 | **GitHub push → Cloud Build**（`.cloudbuild/cloudbuild.yaml` → bazel-remote 远程缓存 → `:sign_and_push` → crane push + cosign 签名） |
| EOL 政策 | `static/base/base-nossl/cc` = Debian 14 发布日 + 1 年；`java*/node*/python*` = Debian 14 发布日 + 3 个月 |
| 在 CNB 里的角色 | **run image**（运行底座），不是 build image |
| 入门路径 | **00（概念地图）→ 01（是什么）→ 02（内部家族）→ 07（scratch 对比与选型规则）→ 按需选 03–06**；三个心智模型先立住，其余都是细节 |
| 最大的坑 | **没有 shell** → `ENTRYPOINT` 必须用 vector 形式；**glibc 版本必须 ≥ 构建环境**；**探针里没有 wget/curl** |

---

## 30 秒版

```bash
# 直接用官方最小镜像 + 多阶段构建
docker build -t myapp .
#   FROM golang:1.22 AS build ... FROM gcr.io/distroless/static-debian13:nonroot

# 验证签名（企业 CI 里应该做成硬门禁）
cosign verify gcr.io/distroless/static-debian13:nonroot \
  --certificate-oidc-issuer https://accounts.google.com \
  --certificate-identity keyless@distroless.iam.gserviceaccount.com

# 看镜像里到底有什么（没有 shell 也能查）
crane export gcr.io/distroless/static-debian13:nonroot - | tar -t | head -40
```

---

## 与本仓库其它内容的关系

| 关联点 | 本仓库文档 |
|---|---|
| distroless 的英文基础篇（家族表 / 体积 / 多阶段写法 / 常见坑） | [../../cloud/docker/multistage-builds/distroless.md](../../cloud/docker/multistage-builds/distroless.md) |
| `FROM scratch` 与多阶段构建的底层原理 | [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md) |
| 镜像搬运 / 加层 / 改元数据 / 保 digest | [../docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md) |
| CNB 规范与生命周期（run image / rebase / 层模型） | [../buildpacks/lifecycle.md](../buildpacks/lifecycle.md) · [../buildpacks/enterprise-image-build.md](../buildpacks/enterprise-image-build.md) |
| GitHub → Cloud Build 的完整打通（Trigger / GitHub App / IAM） | [../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md](../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md) |
| 上游镜像的持续维护（控制面/制品面分层、状态机、一次构建一次扫描） | [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md) |
| base 镜像受限时的准入与精简 | [../../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md](../../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md) |
| 「为什么这个组件用不了 distroless」的论证范例（Argo CD repo-server） | [../../safe/fix-cve/why-argocd-repo-server-needs-ubuntu-base-image.md](../../safe/fix-cve/why-argocd-repo-server-needs-ubuntu-base-image.md) |

> **一句话**：distroless 解决的是「**镜像里放什么**」，buildpacks 解决的是「**镜像怎么被造出来**」，
> Cloud Build 解决的是「**什么时候造、谁来造、造完怎么验**」。
> 三者交汇在同一个点上：**run image 的 ABI 兼容性承诺**——
> 那个承诺做不好，rebase 不成立，CVE 修复就只能回到「全部重建应用」的老路。
