# Artifact Path（制品路径）概念澄清

> **一句话结论**
>
> - `artifact path` **不是文件系统路径**，而是 **CI 与 CD 之间的交付契约字段**——一个指向「构建产物在哪里」的**定位符（locator）**。
> - 它回答的是「**部署哪一个东西**」，而不是「**部署到哪里**」（后者由 namespace / cluster / env 等字段负责）。
> - 默认取值域是 **Nexus 仓库 URL**；走 **Jenkins CD 的云部署方案**时，取值域额外允许 **GitHub URL**。
> - 换句话说：**同一个字段，在不同部署后端（deployment backend）下被解释成不同的取数动作**——这是它最容易踩坑的地方。

---

## 目录

- [1. 先把那句话逐句拆开](#1-先把那句话逐句拆开)
- [2. 概念边界：artifact path 与它的近亲](#2-概念边界artifact-path-与它的近亲)
- [3. artifact path 在 CI/CD 里到底干什么用](#3-artifact-path-在-cd-里到底干什么用)
- [4. 两种取值域：Nexus URL vs GitHub URL](#4-两种取值域nexus-url-vs-github-url)
- [5. 落在部署控制（Deployment Control）流程的哪个位置](#5-落在部署控制deployment-control流程的哪个位置)
- [6. 消费侧：artifact path 怎么被解析与取用](#6-消费侧artifact-path-怎么被解析与取用)
- [7. 建议：把裸字符串升级为结构化描述符](#7-建议把裸字符串升级为结构化描述符)
- [8. 坑点清单](#8-坑点清单)
- [9. 与本仓库现有内容的交叉引用](#9-与本仓库现有内容的交叉引用)
- [10. 速查卡](#10-速查卡)

---

## 1. 先把那句话逐句拆开

原始表述（英文）与逐句释义：

| 原文 | 中文直译 | 真正在说什么 |
|:--|:--|:--|
| `by default "artifact path" is expected as nexus url` | 默认情况下，`artifact path` 被期望是 Nexus URL | 这个字段的**默认取值域**是内部制品库（Nexus）的仓库地址 |
| `for cloud deployment through jenkins cd pipeline solution` | 对于通过 Jenkins CD pipeline 方案做云部署 | 存在一个**特定的部署后端**叫「Jenkins CD pipeline 方案」，用于云上部署 |
| `artifact path value also accepts github url` | `artifact path` 的取值**也接受** GitHub URL | 该后端额外支持 GitHub URL 作为同义输入（等价于「Nexus URL」的替代写法） |

三个关键词，各自对应一个流水线概念：

| 词 | 流水线概念 | 说明 |
|:--|:--|:--|
| **artifact** | 构建产物 / 工件 | CI 阶段产出的、有实际内容、可交付的东西：jar / war / 容器镜像 / helm chart / 配置包 / 部署清单包 |
| **path** | 定位路径（历史命名） | 名字叫 path，**值其实是 URL**。这是一个**命名遗留**：早期字段只能填仓库内相对路径，后来改成全 URL 后名字没改 |
| **nexus url / github url** | 两种**可接受的 URI 形态** | 同一个语义槽位（指向产物）下的**两种取值域**，由部署后端决定怎么解释 |

> **一句话拆解**
>
> 「artifact path」= **产物定位符**；「默认 nexus url」= **默认从内部制品库取**；「也接受 github url」= **某些部署后端允许从 GitHub（Release / raw / 仓库归档）取**。

**因此这个字段的本质是：CI 与 CD 之间的「交付契约」。**
CI 负责「把产物放到某处，并把这个『某处』记下来」；CD 负责「拿着这个『某处』把产物取回来，部署上去」。
`artifact path` 就是那个被记下来的「某处」。

---

## 2. 概念边界：artifact path 与它的近亲

流水线上「指向某个东西」的字段很多，最容易混的是下面几个：

| 字段 | 指向什么 | 典型值 | 谁消费 |
|:--|:--|:--|:--|
| **artifact path** | **构建产物本体**（要部署的那个包） | `https://nexus.internal.example.com/repository/maven-releases/com/example/svc/1.2.3/svc-1.2.3.jar` | CD 取数阶段 |
| image reference | 容器镜像引用 | `asia-east1-docker.pkg.dev/example-project/svc:v1.2.3` | K8s / GAR / 镜像同步任务 |
| chart reference | Helm chart 引用 | `oci://.../chart`、`repo/chart-1.2.3.tgz` | `helm upgrade` |
| config repo / git repo | **配置或清单的源码仓库** | `https://github.com/org/example-deployments` | CD 渲染阶段（不是产物） |
| source repo | 应用源码仓库 | `https://github.com/org/example-service` | CI 拉源码阶段 |
| release tag / version | 一次发布的标识 | `v1.2.3` | 全流程做记录与关联 |
| target / env / namespace | **部署到哪里** | `prod`、`team-a`、`us-central1-cluster` | CD 部署阶段 |

**三条必须记住的边界：**

1. **artifact path ≠ 部署目标。** 「部署到 prod 的 team-a 命名空间」不是 artifact path 的职责。
2. **artifact path ⊃ 版本。** 版本号是 artifact path 的一部分（URL 尾部或 `@version` 段），不要拆成两个各自可漂移的字段——拆开就会出现「路径指向 1.2.3、版本却是 1.2.4」的经典不一致。
3. **artifact path ≠ image reference。** 镜像只是**一种** artifact；当流水线走「构建 jar → 打进镜像 → 推 Nexus → 同步 GAR → 改写 Deployment 里的 image → `kubectl apply`」这条链路时，artifact path 指向的是**镜像**（或承载镜像的包），而 image reference 是**渲染产物**。参见本仓库 [sync-image.sh](../../../develop/pipeline/cd-pipeline/scripts/sync-image.sh) 与 [render-and-apply.sh](../../../develop/pipeline/cd-pipeline/scripts/render-and-apply.sh)。

> **仓库事实澄清**：本知识库中**没有**任何文档字面使用过名为 `artifact path` / `artifactPath` 的参数（唯一命中是 GCP Cloud Run 里的 `artifact_path: gs://...`，语义是「Cloud Run 源 zip 的 GCS 路径」）。
> 本文因此是**通用概念澄清 + 与本仓库既有链路（Nexus→GAR→GKE、Jenkins CD 参数体系）的对齐**，而非对某个现成字段的抄录。

---

## 3. artifact path 在 CI/CD 里到底干什么用

它有 **4 个**实际用途，每一个都对应一个真实的工程痛点：

### 3.1 交接契约：解耦「构建」与「部署」

CI 阶段的产出不只是一个包，还包括**「这个包在哪」的答案**。CD 阶段不重新构建、不猜版本，只消费这个答案。

> 对应本仓库的原则：**Build Once / Promote Not Rebuild** —— 见 [04-nexus-dev-to-prd-promotion.md](../../../devops/docker/docs/04-nexus-dev-to-prd-promotion.md)。

### 3.2 环境晋级：同一个产物换条路径

Dev 验过的产物要上 PRD，**产物本身不能变**（否则 Dev 验证失效），变的只是它的存放位置：

```
Dev  Nexus : https://nexus-dev.internal.example.com/repository/docker-hosted/svc@sha256:aaaa...
PRD Nexus : https://nexus-prd.internal.example.com/repository/docker-hosted/svc@sha256:aaaa...   # digest 相同
GAR       : asia-east1-docker.pkg.dev/example-project/svc@sha256:aaaa...                        # digest 相同
```

此时 artifact path 是**可重定向的**：不同环境给不同的 path 值，但指向**同一份内容**。

### 3.3 可复现与可回滚：把「回滚」降级为「改一个参数」

回滚不需要「重新构建 + 重新发布」，只需要把 artifact path 指回上一个值。这是 CD 阶段**最省事**的回滚方式，也是「artifact path 必须带不可变标识（digest / 版本号 / commit SHA）」的根本原因。

### 3.4 审计与合规：把证据绑在产物上

扫描报告、SBOM、签名、审批单，最终都要能回答「**这份证据对应的是哪个产物**」。artifact path（尤其是其中的 digest）就是那把钥匙。合规链路的四层门禁（扫描 / 签名 / 审批 / 复制）见 [04-nexus-dev-to-prd-promotion.md](../../../devops/docker/docs/04-nexus-dev-to-prd-promotion.md)。

---

## 4. 两种取值域：Nexus URL vs GitHub URL

同一个字段槽位，两种取值，**差异全在「谁来取、怎么鉴权、生命周期多长」**：

| 维度 | **Nexus URL**（默认） | **GitHub URL** |
|:--|:--|:--|
| 指向的典型内容 | jar / war / tgz / helm chart / **容器镜像**（docker-hosted）/ maven、npm 包 | Release asset（构建好的包）、`raw` 单文件、**仓库归档（tag/commit）**、清单源码目录 |
| 典型形态 | `https://nexus.internal.example.com/repository/<repo>/<groupPath>/<artifact>/<version>/<file>` | `https://github.com/<org>/<repo>/releases/download/<tag>/<file>`、`https://raw.githubusercontent.com/<org>/<repo>/<sha>/<file>`、`https://github.com/<org>/<repo>/archive/<sha>.tar.gz` |
| 鉴权 | 内部凭据（Nexus token / `settings.xml` / `docker login`） | GitHub token，或公开仓库免鉴权 |
| 网络可达性 | **仅内网可达**（CD agent 必须在能解析该域名的网络里） | 公网可达（但出网可能受限，见 egress 策略） |
| 生命周期 | 受 **retention policy** 约束，老产物可能被清掉 → **path 变悬空** | tag 可变、Release 可删、force-push 会改 SHA → **指向漂移** |
| 不可变性 | 仓库 + 版本路径通常稳定，镜像可按 digest 钉死 | 只有 **commit SHA / release tag + 校验和** 才稳定 |
| 典型场景 | 正式交付物、内部制品、镜像晋级链路 | 配置文件 / 清单 / chart 源码、开源依赖、临时或外部来源 |
| 主要风险 | 凭据泄露、产物被清理、镜像 tag 浮动 | 仓库被删 / tag 被改、GitHub 限流、token 权限过大、把「源码」误当「产物」 |

### 4.1 为什么「也接受 GitHub URL」这件事本身带着设计缺陷的味道

一个字段同时接受两个**语义完全不同的来源**，会带来三件事：

1. **同一个字段，下载动作不同**：Nexus 模式要 `curl -u` / `mvn dependency:get` / `docker pull`；GitHub 模式要 `gh release download` / `curl -L` / `git clone --depth 1`。
2. **凭据模型不同**：一套 Nexus 凭据、一套 GitHub token，两套都要在 Jenkins 里配置。
3. **不可变性保障不同**：Nexus 可以靠「仓库策略 + digest」，GitHub 只能靠「SHA + 校验和」。

**所以正确的做法不是「让一个字符串适配两种后端」，而是把「产物描述」从「字符串」升级为「结构化描述符」**（见第 7 节）。

### 4.2 「GitHub URL」到底指什么——三种可能的含义

在落地前**必须先定义清楚**，否则同一字段在不同人手里含义不同：

| 变体 | 语义 | 取数动作 | 是不是「产物」 |
|:--|:--|:--|:--|
| **A. Release asset** | CI 构建后发布到 GitHub Release 的资产文件 | `gh release download` / `curl -L` | ✅ 是真产物 |
| **B. raw 文件 / 仓库归档** | 指向源码树里的一个文件或某个 commit 的快照 | `curl` / `git archive` | ⚠️ 是**源码 / 配置**，不是构建产物 |
| **C. 清单 / chart 源码** | 指向部署清单仓库（GitOps 形态） | `git clone` + 渲染 | ⚠️ 是**部署输入**，不是构建产物 |

> **判断标准**：如果走 B / C 却没有先构建，那么「部署的东西」实际上**没有经过 CI 构建**，合规链路的 `Build Once` 与「扫描报告绑定 digest」就断了。
> 这种情况要么补构建，要么明确把该字段**改名为 config path**，不要继续叫 artifact path。

---

## 5. 落在部署控制（Deployment Control）流程的哪个位置

### 5.1 数据流全景

```mermaid
flowchart TB
    subgraph CI["CI 构建侧"]
      A["开发者提交代码"] --> B["CI 构建<br/>jar / 镜像 / chart"]
      B --> C["发布到 Nexus<br/>（或 GitHub Release）"]
      C --> D["记录产物定位符<br/>= ARTIFACT_PATH"]
    end

    subgraph DC["部署控制 Deployment Control"]
      E["接收部署请求 / Jenkins Job 参数<br/>ARTIFACT_PATH + ENV + TARGET"]
      D -.->|"交接契约"| E
      E --> F{"按 scheme / host 分派"}
      F -->|"nexus host"| G["Nexus 取数"]
      F -->|"github.com"| H["GitHub 取数"]
      G --> I["校验 checksum / 签名"]
      H --> I
      I --> J["同步到运行期仓库<br/>（Nexus 到 GAR）"]
      J --> K["渲染 / 改写<br/>（image replace / helm template）"]
      K --> L["校验 kubeconform"]
      L --> M["apply / upgrade<br/>kubectl apply -n target"]
      M --> N["等待 rollout + 记录<br/>digest / 审批单 / 扫描 ID"]
    end
    N --> O["运行期集群（GKE 等）"]
```

### 5.2 字段落位表

「artifact path」不是孤立字段，它总跟着一组参数一起出现（命名参照本仓库 [pipeline-cd-claude.md](../../../develop/pipeline/cd-pipeline/pipeline-cd-claude.md) 的参数表）：

| 参数 | 示例值 | 职责 |
|:--|:--|:--|
| `ARTIFACT_PATH` | `https://nexus.internal.example.com/repository/docker-hosted/svc@sha256:aaaa...` | **本次要部署的产物**（本文主角） |
| `DEPLOY_ENV` / `ENV` | `dev` / `prod` | 目标环境 |
| `TARGET_NAMESPACE` / `USER` | `team-a` | 目标命名空间 |
| `K8S_CONTEXT` / `CLUSTER` | `example-cluster` | 目标集群 |
| `VERSION` | `v1.2.3` | 人类可读版本（**与 path 内版本保持一致**） |
| `IMAGE_REPO` / `GAR_REPO` | `asia-east1-docker.pkg.dev/example-project/svc` | 运行期镜像仓库（产物落地位置） |
| `GIT_REPO` | `https://github.com/org/example-deployments` | 部署清单 / 模板仓库（**不是** artifact path） |

> **参数纪律**：`ARTIFACT_PATH` 里已经带了版本，就不要再单独传一个可能漂移的 `VERSION`；
> 一定要分开传，就让 CD 阶段**校验二者一致**，不一致直接 fail fast。

### 5.3 两种后端的消费差异（同一字段、两种解释）

| 阶段 | Nexus 模式 | GitHub 模式 |
|:--|:--|:--|
| 取数 | `docker pull` / `mvn dependency:get` / `curl -u <cred>` | `gh release download` / `curl -L` / `git clone --branch <sha>` |
| 凭据 | Jenkins *Username/Password* 或 *Secret text*（Nexus token） | Jenkins *Secret text*（GitHub token）或免鉴权 |
| 幂等 / 可复现 | 按 digest 钉死最稳 | 按 commit SHA + sha256 校验和 |
| 失败模式 | 404（retention 清掉）/ 401（凭据错） | 404（release 删了）/ 403（token 权限或限流）/ 内容漂移（tag 被改） |

---

## 6. 消费侧：artifact path 怎么被解析与取用

下面是可直接嵌入 Jenkins shared library 的**最小可用骨架**（示意，host 均为占位符）：

```bash
#!/bin/bash
set -euo pipefail

: "${ARTIFACT_PATH:?ARTIFACT_PATH is required}"
: "${DEPLOY_ENV:?DEPLOY_ENV is required}"
: "${TARGET_NAMESPACE:?TARGET_NAMESPACE is required}"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# ---- 1. 按 host 分派：这就是「也接受 github url」的实现处 ----
case "${ARTIFACT_PATH}" in
  https://nexus.*.example.com/*|https://nexus.*/*)
      echo ">> mode = nexus"
      # Nexus 上的二进制产物
      curl -fsSL -u "${NEXUS_USER}:${NEXUS_PASSWORD}" \
           -o "$WORKDIR/artifact.bin" "${ARTIFACT_PATH}"
      # Nexus 上的容器镜像走另一条路（不是 curl）：
      #   docker pull "${ARTIFACT_PATH}"
      #   docker push  "${IMAGE_REPO}:${VERSION}"
      ;;
  https://github.com/*|https://raw.githubusercontent.com/*)
      echo ">> mode = github"
      gh release download --repo "${GITHUB_REPO}" --pattern '*.tar.gz' -D "$WORKDIR" \
        || curl -fsSL -o "$WORKDIR/artifact.bin" "${ARTIFACT_PATH}"
      ;;
  *)
      echo ">> unsupported artifact path scheme: ${ARTIFACT_PATH}" >&2
      exit 64
      ;;
esac

# ---- 2. 校验：不可变标识 + 校验和 ----
if [[ -n "${ARTIFACT_SHA256:-}" ]]; then
  echo "${ARTIFACT_SHA256}  $WORKDIR/artifact.bin" | sha256sum -c -
else
  echo "WARN: no checksum pinned, artifact is not verifiable" >&2
fi

# ---- 3. 渲染 / 改写 / 校验 / 部署 ----
#   envsubst < templates/*.yaml > rendered.yaml
#   kubeconform -strict -summary rendered.yaml
#   kubectl apply -f rendered.yaml -n "${TARGET_NAMESPACE}"
```

**这段代码里最值钱的不是下载，而是两点：**

1. **分派发生在「一个字段 → 多种解释」的接缝处**：scheme / host 判断是唯一需要为 GitHub 模式付出的额外代价；
2. **缺 checksum 就 warn 而不是默认信任**：裸 URL 本身不提供任何不可变性保证。

---

## 7. 建议：把裸字符串升级为结构化描述符

「artifact path 是一个字符串」这件事本身是**历史包袱**。字符串能表达的只有「在哪」，表达不了「是什么、谁产出、是否可信」。建议分两步走：

### 7.1 中期：约定字符串格式（成本最低，立刻可做）

```
<scheme>://<host>/<repo>/<path>[@<version>|<digest>]
```

并强制约定：

- 必带不可变标识（digest `@sha256:...`、GitHub commit SHA、或版本号）；
- 禁止浮动引用（`latest`、`main`、`master`）；
- **路径里不出现凭据**（不要 `https://user:pass@host/...`）；
- 附带独立的 `ARTIFACT_SHA256` / `ARTIFACT_DIGEST` 字段用于校验。

### 7.2 长期：结构化描述符（推荐）

```json
{
  "type": "oci-image",
  "artifactPath": "https://nexus.internal.example.com/repository/docker-hosted/svc@sha256:aaaa...",
  "version": "v1.2.3",
  "digest": "sha256:aaaa...",
  "checksum": "sha256:bbbb...",
  "source": "ci-pipeline#1234",
  "provenance": {
    "sbom": "...",
    "signature": "...",
    "scanReport": "...",
    "approvalId": "..."
  }
}
```

好处一览：

| 能力 | 裸字符串 | 结构化描述符 |
|:--|:--|:--|
| 按 host 分派 | 靠字符串猜 | `type` + `scheme` 显式声明 |
| 校验产物一致 | 做不到 | `digest` / `checksum` 字段 |
| 合规证据绑定 | 靠外部系统对账 | `provenance` 内聚在产物描述里 |
| 多后端扩展 | 加一种 URL 就改解析器 | 加一种 `type` 即可 |
| 回滚 | 人工回忆旧路径 | 历史描述符天然可枚举 |

> **与 pURL 的关系**：`pkg:oci/svc@1.2.3` 是**唯一标识**（回答「它是哪个包」），
> artifact path 是**定位**（回答「它在哪」）。两者互补，不要互相替代。
> 详见 [purl-and-artifact.md](../../../safe/docs/purl-and-artifact.md)。

---

## 8. 坑点清单

| # | 坑 | 症状 | 对策 |
|:--|:--|:--|:--|
| 1 | **把字段名当语义** | 以为 artifact path 是相对路径，填了 `target/app.jar` | 明确它是 URL；schema 校验 scheme |
| 2 | **tag 浮动** | `...:latest`、`...:main`，昨天验的今天变了 | 一律用 digest / commit SHA |
| 3 | **Nexus 产物被清理** | dev 验过的包在 prod 找不到（retention 生效） | 晋级前先 promote 复制；部署前 HEAD 探活 |
| 4 | **GitHub tag 可变** | 同一路径两次拿到不同内容 | 钉 commit SHA + sha256 校验和 |
| 5 | **凭据写进参数** | Jenkins 构建日志里出现明文密码 | 用 *Secret text* + `withCredentials`；artifact path 内禁止携带凭据 |
| 6 | **指向源码而非产物** | 部署了没构建过的代码，合规断链 | 用 `type` 区分 artifact / config；config 改名 `config path` |
| 7 | **artifact path 与 image 不一致** | 渲染出的 Deployment 指向另一份镜像 | 渲染后核对 Deployment 里的 image digest |
| 8 | **环境串了** | dev 的 path 打到 prod | 部署前用 `ENV` 与 path 中的仓库 / 命名空间做交叉校验 |
| 9 | **GitHub 限流 / token 权限过大** | 403、匿名 API 429 | 用专用只读 token；缓存；或改走 Nexus 统一入口 |
| 10 | **同名字段多套语义** | 三条流水线三个 `artifact path` 含义不同 | 统一命名 + 统一 schema + 统一校验脚本 |

---

## 9. 与本仓库现有内容的交叉引用

| 相关文档 | 关联点 |
|:--|:--|
| [04-nexus-dev-to-prd-promotion.md](../../../devops/docker/docs/04-nexus-dev-to-prd-promotion.md) | Nexus 作为制品 / 镜像仓库；**Build Once / Promote Not Rebuild / Copy By Digest**；四层门禁（扫描·签名·审批·复制）；Nexus PRD 到 GAR 到 GKE 的衔接 |
| [sync-image.sh](../../../develop/pipeline/cd-pipeline/scripts/sync-image.sh) | `NEXUS_IMAGE -> GAR_REPO:VERSION` 的取数与转存（artifact path 指向镜像时的落地实现） |
| [render-and-apply.sh](../../../develop/pipeline/cd-pipeline/scripts/render-and-apply.sh) | `USER / API / IMAGE_NAME / ENV` 参数体系 + `envsubst` 渲染 + `kubeconform` 校验 + `kubectl apply` |
| [pipeline-cd-claude.md](../../../develop/pipeline/cd-pipeline/pipeline-cd-claude.md) | Jenkins CD 参数表（`GIT_REPO` 等）——**注意 GIT_REPO 是配置仓库，不是 artifact path** |
| [pipeline-flow.md](pipeline-flow.md) | 用户自管代码 + 平台托管构建与运行的责任边界 |
| [purl-and-artifact.md](../../../safe/docs/purl-and-artifact.md) | pURL（唯一标识）与 Artifact（产物本体）——与 artifact path（定位）互补 |
| [08-render-artifact-commit-back.md](../../../devops/helm-render-options/docs/08-render-artifact-commit-back.md) | 渲染产物（artifact）与 GitOps 回写 |
| [02-crane-cli.md](../../../devops/docker/docs/02-crane-cli.md) | 不依赖 docker daemon 的镜像搬运 / 保 digest 操作 |

---

## 10. 速查卡（30 秒版）

| 维度 | 事实 |
|:--|:--|
| 是什么 | 指向**构建产物**的定位符；名字叫 path，**值是 URL** |
| 不是 | 部署目标（env / namespace / cluster）、不是 image reference、不是源码仓库 |
| 谁产生 | **CI**（发布产物后记录） |
| 谁消费 | **CD / Deployment Control**（取数 → 校验 → 渲染 → 部署 → 记录） |
| 默认取值域 | **Nexus 仓库 URL**（内网、需凭据、受 retention 影响） |
| 扩展取值域 | **GitHub URL**（Release asset / raw / 仓库归档；token 或公开；tag 可变） |
| 核心价值 | ① CI 到 CD 交接契约 ② 环境晋级换路径不改产物 ③ 回滚 = 改一个参数 ④ 合规证据绑定 |
| 必须带 | 不可变标识：`@sha256:...` / commit SHA / 版本号（**禁止 `latest`、`main`**） |
| 建议带 | 独立的 `ARTIFACT_SHA256` 用于校验；结构化描述符（type / version / digest / provenance） |
| 头号坑 | 裸字符串承载不了「是什么 + 可不可信」，导致「加了 GitHub 支持」变成两套语义并行 |

```bash
# 最小正确形态
ARTIFACT_PATH="https://nexus.internal.example.com/repository/docker-hosted/svc@sha256:<64hex>"
ARTIFACT_SHA256="<64hex>"
VERSION="v1.2.3"      # 必须与 path 内版本一致，不一致就 fail fast
```
