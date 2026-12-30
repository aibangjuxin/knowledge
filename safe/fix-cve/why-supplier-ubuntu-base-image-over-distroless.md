# 从「把 Ubuntu 换成 distroless」到「供应商维护的 Ubuntu base」—— Argo CD 底座选型复盘

> 编写日期：2026-12-30
> 关联文档：[why-argocd-repo-server-needs-ubuntu-base-image.md](./why-argocd-repo-server-needs-ubuntu-base-image.md)（repo-server 为什么走不了 distroless —— 依赖论证）、
> [how-to-rebuild-argocd-images.md](./how-to-rebuild-argocd-images.md)（Argo CD 镜像重建与 CVE 修复的总体路线）、
> [how-to-fix-cve-with-base-image-constraints.md](./how-to-fix-cve-with-base-image-constraints.md)（base 受限时的准入与精简路径）、
> [cve-cwe.md](./cve-cwe.md)（CVE / CWE 归因模型）、
> [../../devops/distroless/07-scratch-vs-distroless.md](../../devops/distroless/07-scratch-vs-distroless.md)（distroless 选型规则）、
> [../../devops/distroless/06-operations-without-shell.md](../../devops/distroless/06-operations-without-shell.md)（无 shell 下的运维模型）
>
> **外部素材**：argoproj/argo-cd issue #9029 —— *Provide scratch/distroless base image*
> （<https://github.com/argoproj/argo-cd/issues/9029>；alexec 于 2022-04-07 开题，标签 enhancement / security / component:api，
> 74 条评论，截至 2026-07-20 仍为 **open**，无结论性 PR）
>
> **命名说明**：本文用「**供应商 base**」指代公司采购、由供应商持续维护的 **Ubuntu 派生基础镜像**
> （即内部常按供应商名直呼的那类镜像）。本仓库对外可见，**不在此写入具体供应商名与采购信息**；
> 内部评审时用供应商实名即可，论证与结论不变。
>
> **占位符约定**：文中 `projectID` / `us-east4` / `<digest>` 等均为占位符，非真实值。

---

## 0. 一页结论

| 问题 | 结论 |
|---|---|
| **我们的起点是什么？** | 核心目的就是把 Argo CD 从 Ubuntu 换成 **scratch / distroless**，**减攻击面**。目标本身是对的，社区四年讨论的动机和我们一模一样。 |
| **为什么没做成？** | 不是我们能力不够，是**换底座只是把工程量往后推**：真正的成本在「repo-server 对外部原生可执行文件与 shell 的硬依赖」「plugins 架构依赖 shell 管道」「静态链接造成的扫描盲区」「无 shell 后的运维模型重建」「架构覆盖与许可」这五处，每一处要么改上游代码，要么重建整套流程。 |
| **社区 #9029 跟我们是不是同一个问题？** | **是同一个目标、同一组 blocker**。#9029 的开题动机（alexec：攻击者进容器就有 shell + K8s API 凭据）与我们的动机一字不差；四年后社区遇到的 `rm` / `git` / `tar` / `cp` 缺失、go-git 回归、SBOM 盲区、ppc64le 缺口 —— **就是我们踩到的坑的公开版**。 |
| **社区四年收敛到什么？** | 三件事：① **git 是 final boss**（库化 = 破坏性改动，Workflows 已经证明回归代价）；② **distroless 必须配「构建期 SBOM + 包数据库」才有可见性**；③ **没有任何人主张把 repo-server 也变成 distroless**。共识收敛到「**按组件分底座**」。 |
| **那我们最终为什么用供应商维护的 Ubuntu 派生 base？** | ① **可见性**：保留 dpkg 状态，CVE 才能落到具体包，走我们既有的五分类处置；② **责任归属**：有人 backport、有人定支持期、有人出 SBOM；③ **与上游对齐**：上游 Dockerfile 第一行至今仍是 `ARG BASE_IMAGE=docker.io/library/ubuntu:26.04@...`，跟随升级 diff 最小；④ **内网可达 + 可复现 + 可审计**；⑤ **代价明确可控**（许可、镜像体积、base CVE 面）。 |
| **distroless 就白做了吗？** | **没有。** 目标被拆成两半落地：不需要外部原生可执行文件的组件（server / application-controller / applicationset-controller / notifications-controller）**走 distroless-static**；只有 repo-server 用**供应商 Ubuntu base**，并对它单独做减法（§5）。 |
| **一句话** | **攻击面与漏洞可见性是两条独立的轴。distroless 拿前者，Ubuntu base（供应商维护）保后者。我们两个都要，所以按组件分配底座 —— 这不是妥协，是把两条轴分开治理。** |

---

## 1. 起点：目标是什么

### 1.1 为什么这个目标是对的

社区 issue #9029 的开题正文（alexec，2022-04-07）把我们内部立项时的论证写得一字不差：

> 「Currently, Argo CD uses `ubuntu:21.10` as a base image. Should an attacker gain access to the container they'll have a shell to use.
> They'll also have access to the Kubernetes API. ... they do have `git`. So they could clone a repository with the `kubectl` binary installed.
> At this point they would be able to make API requests.
> **For the API server, I'm not clear why it would need `git` installed (or any other binary)** ... Using a scratch or distroless image would improve security posture.」

我们内部的版本是同一句话：

- **攻击者拿到容器 = 拿到一把万能钥匙。** Argo CD 容器里躺着被它管理的所有集群的凭据，
  外加一个能连 K8s API 的 service account token。alexec 后来把这事定性为
  「after the Kubernetes master, it's going to be the most attacked component」。
- **Ubuntu 底座白送的东西全是弹药**：shell、coreutils、apt、一堆动态库，
  以及**一个攻击者可以直接用来做后渗透的工具链**（`git` 足够让他把 `kubectl` 拉下来）。
- **但 Argo CD 的 API server 根本不需要 git** —— 这一点在开题当天就被 crenshaw-dev 抓住了，
  他在评论里直接问：既然 API server 不需要 git，为什么 repo-server 和 API server 不能用不同的 base？
  （**这个问题问对了，也正是我们后来落到「按组件分底座」的起点。**）

### 1.2 攻击面到底由什么构成

要减攻击面，先得知道减的是什么。把「Ubuntu 底座」拆开看：

| 组成 | 例子 | 被攻破后的价值 | 能不能在 Ubuntu base 上砍掉 |
|---|---|---|---|
| **交互式 shell** | `/bin/sh`、`bash` | 攻击者直接获得执行环境 | ✅ 能（不装） |
| **通用用户态工具** | `cp` `rm` `tar` `curl` `wget` | 组合利用、落地载荷 | ✅ 能（不装 / 换 Go 实现） |
| **包管理器** | `apt` `dpkg` | 提权、装包、横向 | ✅ 能（不装） |
| **外部原生可执行文件** | `git` `gpg` `gpg-agent` `openssh-client` `connect-proxy` `tini` | **业务功能本身** | ❌ **砍不掉**（下面 §2.1） |
| **shell 脚本胶水** | `entrypoint.sh` `gpg-wrapper.sh` `git-verify-wrapper.sh` | 执行入口 | ⚠️ 理论上可被 Go 替代，上游未做 |
| **动态库** | `libssl` `libcurl` `libc` | 提权与横向的通用素材 | ⚠️ 静态编译可减，但会付出可见性代价（§2.3） |
| **凭据** | K8s token、仓库凭据、gpg key | **最高价值** | ✅ 能（与 base 无关，靠 RBAC / 网络策略） |

> 🎯 **这张表就是本次复盘的骨架**：前四行是「换 distroless 能拿到的」，
> 第五行（外部原生可执行文件）是「换不掉」的，
> 最后一行提醒我们：**即使换成 scratch，凭据该收紧还是要收紧 —— 底座不是安全性的全部。**

### 1.3 我们当时给这个目标定的验收口径

（复盘用，回看当时的假设是否有偏差）

1. 镜像里不含 shell、不含包管理器；
2. 运行期不依赖任何外部原生可执行文件；
3. 扫描器对最终镜像的 CVE 结果**必须仍然可见、可归因**；
4. 集群里出问题时，排障手段不下降；
5. 多架构（amd64 / arm64 / 必要时 ppc64le）覆盖齐全。

> 第 3、4 条后来成了最贵的两条 —— **它们在立项时被当成「顺便满足」，实际是决定性的**。

---

## 2. 我们实际推进时踩到的五个坑

这一节是本文的主体：**为什么最后没走成 distroless**。
每一条都能在社区 issue 里找到对应的公开讨论（对照表见 §3.3）。

### 2.1 坑一：repo-server 对外部原生可执行文件是**硬依赖**

先看上游 Dockerfile（master，2026-12-30 抓取）到底往 base 里装了什么 —— 这是最硬的证据：

```dockerfile
# 上游 argoproj/argo-cd master
ARG BASE_IMAGE=docker.io/library/ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

FROM ${BASE_IMAGE} AS argocd-base
ARG GIT_APT_VERSION=1:2.53.0-1ubuntu1
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        git=${GIT_APT_VERSION} \
        tini \
        ca-certificates \
        gpg \
        gpg-agent \
        tzdata \
        connect-proxy \
        openssh-client && \
    rm -rf /var/lib/apt/lists/*

COPY hack/gpg-wrapper.sh hack/git-verify-wrapper.sh entrypoint.sh /usr/local/bin/
RUN git lfs install --skip-repo --system && \
    git config --system safe.bareRepository explicit
```

对照上游 release 镜像里实际存在的进程与文件：

| 依赖 | 谁在用 | 能不能换成库调用 |
|---|---|---|
| `git` | repo-server 的 fetch / clone / submodule / LFS | ⚠️ go-git 可替代，但**兼容性缺口大**，社区评为 3.0 级改动 |
| `gpg` + `gpg-agent` | commit 签名校验、签名 commit 的验证 | ⚠️ 可用 Go crypto 库，但签名格式/信任链行为差异多 |
| `openssh-client` | SSH 仓库认证 | ❌ 不在讨论范围（SSH 支持本身还在 beta） |
| `connect-proxy` | 企业 HTTP 代理 | ⚠️ 可换，但企业环境刚需，不能砍 |
| `tini` | PID 1 / 信号转发 / zombie 回收 | ⚠️ 可用 Go 实现替代（gczuczy 就是这么做的） |
| `/etc/ssl/certs` | TLS 信任链 | ✅ 可从别处拷 |
| `entrypoint.sh` + 两个 wrapper | 进程启动、git/gpg 的安全包装 | ⚠️ 上游至今未移除（amouat 建议直接 Go 调 git/gpg） |

结论：**这不是「偏好」，是「依赖」**。完整论证见
[why-argocd-repo-server-needs-ubuntu-base-image.md](./why-argocd-repo-server-needs-ubuntu-base-image.md) §1。

> ⚠️ 顺带记住一条容易忽略的事实：**上游 Dockerfile 里 builder 用的是 Debian trixie 的 Go 镜像，
> base 用的是 Ubuntu resolute** —— 上游自己就是混的，说明「go 生态镜像的底座选择」在上游也没有统一答案。

### 2.2 坑二：plugins 架构 = shell 管道

Argo CD 的 plugin 机制是**用 shell 把一个命令的 stdout 接到下一个命令的 stdin**。
没有 `/bin/sh` 就没有管道 —— 这不是配置问题，是**架构问题**。

- crenshaw-dev 早就知道这点，他的原话是：需要 shell 的地方只有两处 —— **`entrypoint.sh`** 和 **`plugins`**，
  而 plugins **计划挪到 sidecar**，那样理论上就不需要 shell 了；
- gczuczy 的反驳很直接：把 plugin 挪到 sidecar **只是把问题挪走，不是解决问题** ——
  「it only moves the issue, and doesn't solve it」（crenshaw-dev 承认：「你说得对，
  那些 distroless 在 repo-server 上**解决不了**的问题，依然要算进去」）。

**代价清单**：plugins sidecar 化 = 改 Application CRD 语义 + 改所有用户现有 plugin 配置 +
改 repo-server 的执行模型 = **破坏性变更**，不是镜像层面的改动。

### 2.3 坑三：静态链接 = **扫描盲区**（对我们最致命的一条）

这条不是「不便」，是**直接破坏我们 CVE 治理流水线的输入**。

我们的处置流水线（[how-to-rebuild-argocd-images.md](./how-to-rebuild-argocd-images.md) §5.2）
依赖扫描结果里的 `Target` 能落到**具体包名 + 版本**（`os-package` 类归因），
才谈得上「升包 / 卸包 / 换 base / 写 VEX」。

| 底座形态 | 扫描器怎么认出 CVE | 对我们流水线的后果 |
|---|---|---|
| **Ubuntu 系（供应商 base）** | 读 **dpkg 状态库** → 逐包比对版本 | ✅ finding 直接落到 `os-package: git 1:2.53.0-1ubuntu1` → 走既有五分类 |
| Wolfi 系 | 有 **apk 数据库**（无包管理器） | ⚠️ 多数扫描器可识别，但要确认我们的扫描服务对 apk DB 的支持 |
| **scratch / distroless + 静态链接二进制** | **没有包数据库** → 只能靠全 FS 哈希比对，或根本没有元数据 | ❌ 静态链接进来的 `libopenssl` `libcurl` **完全不出现在 finding 里** |

**jannfis 在 issue 里的原话（社区里最关键的一条反对意见）：**

> 「IMHO, distroless + statically compiled binaries may be worse from a security perspective.
> 通常，判断镜像有没有问题的工具，依赖的是镜像里可获取的某种信息 —— 比如扫描器怎么知道你镜像里
> 某个工具的版本？我猜大多数人是去翻那个镜像用的包管理器数据库（apt / rpm / apk）。
> ... distroless 并不必然降低安全风险，它降低的是**攻击向量**（把 bloat 去掉）。
> 但一旦你从别处拉进静态链接的东西，你就得到一种**虚假的安全感**：
> **没有扫描器会告警，但漏洞还在镜像里 —— 它们只是躲到了雷达下。**」

**对我们的直接后果**：

> 🎯 **「换 distroless」不是「消灭 CVE」，而是「让一部分 CVE 从扫描报告里消失」。**
> 我们对消失的 finding **没有任何归因能力、没有升级路径、没有 SLA**。
> 供应链团队会看到「这个镜像扫出来 0 漏洞」，然后**永远不会知道**那把静态链接的 openssl 是哪个版本。
>
> 这就是「看不见」和「不存在」的区别 —— 而 CVE 治理的全部工作量都在「看得见」这一侧。

补充：上游用 `bom` 对**最终镜像**生成 SBOM（crenshaw-dev 原话：「我怀疑它对所有构建层没有感知」），
所以静态链接二进制的传递依赖同样不在 SBOM 里。
**「构建期生成 SBOM + 填准包管理器清单」是唯一解** —— 这正是 Wolfi 路线的主张（§4.6）。

### 2.4 坑四：没有 shell，运维模型要重建

distroless 删掉的不是「一个包」，是「**进容器看一眼**」这件事本身。
我们原有的排障习惯（`kubectl exec -it pod -- bash`）直接失效。

必须提前设计好的三件事（详见
[../../devops/distroless/06-operations-without-shell.md](../../devops/distroless/06-operations-without-shell.md)）：

| 维度 | 传统镜像 | distroless |
|---|---|---|
| 排障入口 | `kubectl exec -it pod -- bash` | **进不去**（无 `/bin/sh`） |
| 临时诊断 | 在容器里跑命令 | **从外面跑**：`kubectl debug -it <pod> --image=busybox --target=<container>` |
| 改配置 | 进容器改文件 | 改 ConfigMap → 重启 Pod |
| 打补丁 | 进容器 `apt upgrade` | **重新构建 + 重新部署**（唯一的路） |
| 读版本 | `cat /etc/os-release` | 读镜像 label / digest，或另起容器看 |
| 看进程 | `ps aux` | 另起调试容器（共享 PID namespace） |

> **原则**：不要把「排障需要」当成「把 shell 烤进生产镜像」的理由 ——
> 生产镜像保持无 shell，排障靠**独立的调试容器**。

**这条坑的本质**：distroless 把「随手改一下」的运维能力换成了「**每次改动都要走发布流程**」的工程约束。
对 controller（配置少、行为确定）这笔交易划算；对 repo-server（要处理任意用户仓库、
要现场调试 git / 证书 / 代理问题）代价极高。

### 2.5 坑五：三笔额外账（架构 / 许可 / 可见性）

| 额外账 | 具体内容 | 对我们的影响 |
|---|---|---|
| **架构覆盖** | Chainguard 绝大多数镜像只有 aarch64 / x86_64；`chainguard/static` 有 ppc64le；**Wolfi 至今没有 ppc64le**（2024-12 官方回复确认） | 有 IBM 架构节点的话，distroless / Wolfi 路线**直接断掉** |
| **许可合规** | Ubuntu 的 `libdb`（Oracle BerkeleyDB）与企业许可策略冲突（issue #11305）；企业用户只能**自己后处理 base 把 libdb 剥掉** | 用 Ubuntu base 也要认这笔账，**必须显式决策，不能默认** |
| **可见性** | 没有包数据库 → 扫描器 / SBOM 失明 | 见 §2.3，**这是决定性的一条** |

### 2.6 五个坑的性质分类

| 坑 | 谁能解 | 解决代价 | 我们的结论 |
|---|---|---|---|
| ① 外部原生可执行文件 | **上游**（改代码） | 3.0 级破坏性改动 | 不追 |
| ② plugins shell 管道 | **上游**（改 CRD 语义） | 破坏性变更 + 全量用户迁移 | 不追 |
| ③ 扫描盲区 | **我们**（构建期 SBOM + 选有包数据库的底座） | 可控，但需要构建流水线改造 | 换底座解决 |
| ④ 无 shell 运维 | **我们**（重建运维模型） | 可控，但改变值班习惯 | 换底座解决 |
| ⑤ 架构 / 许可 / 可见性 | 供应商 / 社区 | 取决于底座选择 | 选型解决 |

> 🎯 **这张表就是全部结论的骨架**：
> 前两个坑**不是我们能解的**，只能由上游解；上游四年没解。
> 后三个坑**是我们能解的**，但解法不是「硬上 distroless」，而是「**选一个底座 + 补上它缺的元数据**」。
> → 于是落到 §4：**用供应商维护的 Ubuntu 派生 base 拿可见性与责任，再按 §5 单独把攻击面砍回来。**

---

## 3. 社区 issue #9029：同一条路的外部印证

### 3.1 issue 是什么

| 项 | 内容 |
|---|---|
| 标题 | Provide scratch/distroless base image |
| 开题人 | **alexec**（Argo CD 维护者之一） |
| 时间 | **2022-04-07** |
| 标签 | `enhancement` `security` `component:api` |
| 状态 | **open**（最后一条评论 2026-07-20："any updates on this?"） |
| 评论数 | **74** |

### 3.2 四年时间线（74 条评论压缩成 25 行）

| 时间 | 发言人 | 增量结论 |
|---|---|---|
| 2022-04-07 | **alexec（开题）** | Ubuntu 底座 = 攻击者进容器即得 shell + K8s API 访问能力；**API server 根本不需要 git**；建议 scratch / distroless |
| 2022-04-07 | **crenshaw-dev** | 第一时间抓住关键问题：「除了复杂度之外，repo-server 和 API server 用不同的 base 有什么障碍？」 |
| 2022-05-05 | **alexec** | 定性：「一旦 Argo CD 容器被拿下，攻击者能搞垮的不只是这个集群，而是**所有**被 Argo CD 连接的集群」；「after the Kubernetes master, it's going to be the most attacked component」 |
| 2022-05-05 | crenshaw-dev | 「强烈同意」，列入安全会议议程 |
| 2022-06-13 | crenshaw-dev | 列为 GHC 候选：**先给 application-controller 做无 distro 镜像** |
| 2022-08-11 | 34fathombelow | 认领任务；**当时已经在跑 distroless 的 application-controller 与 applicationset-controller**；问是否每个 controller 一个镜像 |
| 2022-08-11 | crenshaw-dev | 「我觉得**一个 distroless 镜像** probably best」（所有 controller 编进同一二进制） |
| 2022-10-11 | 34fathombelow | 「希望赶在 Argo CD v2.6 之前有 PR」→ **此后两年没有下文** |
| 2023-01-09 | amouat（Chainguard） | 主动提供 `cgr.dev/chainguard/static`，并追问 **s390x / ppc64le 架构支持** |
| 2023-01-19 | 34fathombelow | 仍在研究，「还需要几个额外的二进制」 |
| 2023-02-03 | fengshunli | 提议用 alpine 减高危漏洞 |
| 2023-02-06 | **gczuczy** | **第一份实测 blocker 清单**：`cp` + shell（`entrypoint.sh` 有 bashism，其实 POSIX sh 就够）、plugins 的 shell 管道、`/etc/ssl/certs`、helm / kustomize / argocd 必须静态链接 |
| 2023-02-09 | crenshaw-dev | 需要 shell 的只有 `entrypoint.sh` 与 plugins；plugins 计划挪 sidecar → 理论上不需要 shell |
| 2023-02-09 | **gczuczy** | 又加一个 blocker：`tar`（appserver 镜像缺 tar 报错） |
| 2023-02-10 | crenshaw-dev | 新变量：**用户在容器里塞二进制**（如 Azure 的 kubelogin）——「看起来大家还在往容器里加载二进制」 |
| 2023-02-14 | **gczuczy** | 实测报错贴出：`exec: "rm": executable file not found in $PATH`、`exec: "git": executable file not found in $PATH` |
| 2023-02-14 | crenshaw-dev | `rm` 可以换成 `os.RemoveAll`；但补刀：「**短期内我们没法完全摆脱 execve(2)**」 |
| 2023-03-03 | tuananh | **PoC**：apko 方案提案 #12708（<https://github.com/tuananh/distroless-argocd>） |
| 2023-06-16 | crenshaw-dev | 「`cp` `rm` `tar` 大多能换成 Go 实现」；倾向**并行发布 `-distroless` 与 `-wolfi` 两个实验性 tag** |
| 2023-06-16 | **jannfis** | **「final boss 将会是 git」**：CD 大量以二进制方式调 git，「或许该重新评估能不能全用 go-git」；顺带指出 `kustomize` 仍需 git 二进制 |
| 2023-06-16 | **jannfis（关键反对）** | 「distroless + 静态链接**在安全角度可能更糟**」→ 扫描盲区（全文见 §2.3） |
| 2023-06-16 | dlorenc | Wolfi 路线：**构建期生成 SBOM + 填准包管理器清单**，「这样扫描器能找到一切」 |
| 2023-06-16 | tuananh | 「这就是 distroless 与 wolfi 的主要差别：前者一切从源码构建因而自带 SBOM，后者是事后从产物抽取」 |
| 2023-06-16 | **crenshaw-dev（回应）** | 「有道理。但 Argo CD、尤其 repo-server，会基于**大量用户输入**跑很多代码。我更担心有人用镜像里的东西搞破坏，**而不是**担心某个二进制过时（尤其当那份清单很短、直观、可见：git、kustomize、helm，而且相对容易加进我们的 SBOM）」 |
| 2023-06-16 | **gczuczy（内部实践）** | 「我们内部正在迁 distroless：静态重编 `git` `tini` `kustomize` `helm`，其余从 busybox 取。**注意 tini 是重编的，因为我们的内部扫描显示公共静态构建里带的库有漏洞** —— 用更新的系统重编就解决了」 |
| 2023-06-16 | alexec | Argo Workflows 迁 go-git「**成本高且引入了大量 bug**」；更便宜更安全的方案是**静态编译的二进制**（如 `jq`） |
| 2023-06-16 | amouat | 只有「naive 扫描器」才只看包管理器；更聪明的会扫全文件系统；**Wolfi 有 apk 数据库（虽无包管理器）→ 兼容大多数扫描器** |
| 2023-10-20 | pre | 现实约束：企业场景要去掉 **BerkeleyDB（libdb）**，需要一个去掉 libdb 依赖的 argocd base |
| 2023-11-29 | amouat | **#16481（wolfi-base 中间态）**：「不是 distroless 构建，但比现在的构建小得多，可以是个不错的起点」；「用 Dockerfile 做 distroless **很难**（apko 提案已被否）。helm / kustomize 好办（本来就静态编译），**git 和 gpg 更难**，还有两个 wrapper 脚本要调查」 |
| 2024-05-29 | **agilgur5（Workflows 维护者）** | 确认 go-git 迁移「**回归最多**」（PR #8806 / #8292）；从 Argo fork 切回上游（#12515）**又引入回归**；建议**按角色拆镜像**；关键论断：**Workflows 对 git 的依赖远小于 CD**（Workflows 只在部分 artifact 场景用 git） |
| 2024-10-19 | pre | 「**提供 distroless base 没那么简单**」；企业环境还在**后处理剥掉 Ubuntu 带来的 Oracle BerkeleyDB** |
| 2024-12-05 | sahu-apoorva / amouat | **Wolfi 至今只有 amd64 / arm64**，**无法构建 ppc64le** |
| 2025-06-18 | **nitishfy** | 「我来接手这件事」 |
| 2026-07-20 | florianmutter | 最后一条评论：「any updates on this?」→ **至今没有结论性 PR，issue 仍 open** |

### 3.3 我们的坑 ↔ 社区的坑（对照表，本文最有价值的一页）

| 我们的坑（§2） | 社区的对应讨论 | 结论是否一致 | 差别 |
|---|---|---|---|
| ① repo-server 需要外部原生可执行文件 | gczuczy 实测 `rm` / `git` 缺失报错；jannfis「final boss 是 git」；amouat「git 和 gpg 更难」 | ✅ 完全一致 | 社区多了 **go-git 的回归史**（Workflows）作为「不要试图用库替代二进制」的证据 |
| ② plugins = shell 管道 | crenshaw-dev「shell 需求只有 entrypoint.sh 和 plugins」；gczuczy「挪 sidecar 只是挪问题」 | ✅ 完全一致 | 社区四年**始终没有把 plugins 真的挪走** |
| ③ 静态链接 → 扫描盲区 | **jannfis 的整段反对意见**；dlorenc / tuananh「构建期 SBOM + 包数据库」 | ✅ 完全一致 | 社区额外指出**上游 `bom` 只扫最终镜像**，SBOM 也漏 |
| ④ 无 shell 运维模型 | 社区未展开（社区视角是上游维护者，不是值班 SRE） | ➖ 社区没覆盖 | **这条是我们自己踩到的**，也是「换 distroless」在我们环境里的隐性成本 |
| ⑤ 架构覆盖 / 许可 | amouat / sahu-apoorva 的 ppc64le 结论；pre 的 BerkeleyDB 后处理 | ✅ 完全一致 | 社区额外提供了「企业必须后处理 libdb」的实操样本 |

> 🎯 **对照表说明的事**：
> 我们踩的坑，**社区全都踩了一遍**，而且是在 2022–2023 年；
> 社区多出来的部分（go-git 回归、SBOM 生成时机、libdb 后处理），
> **恰好是我们后面不得不自己重新发现一遍的部分**。
>
> **结论**：#9029 不是「另一个话题」，而是**我们这条路线的公开版时间线**。
> 它的存在本身就是最有力的证据 —— **一个由 Argo CD 核心维护者发起、
> 有 Chainguard / dlorenc / Workflows 维护者参与、试了四年、到 2026 年仍然 open 的 issue，
> 说明这条路不是「我们能力不够」，而是**成本与收益不成正比**。

### 3.4 社区四年到底收敛到了什么

把 74 条评论压缩，剩下三句话：

1. **git 是 final boss。**
   「And the final boss will be git, which we call quite a bit as a binary instead of a library.」
   go-git 不是不能做 —— Workflows 做了，代价是**回归最多的一类改动**，
   而 CD 对 git 的依赖比 Workflows 根本得多。jannfis 自己也承认
   「`kustomize` 仍需要一个 git 二进制来 clone 远端资源」。
2. **distroless 必须配「构建期 SBOM + 包管理器清单」才有意义。**
   纯 distroless + 静态链接 = **虚假的安全感**；只有 Wolfi 那种
   「构建期生成 SBOM **并且**把包管理器清单填准」的做法，才能既小又可见。
3. **没有人主张把 repo-server 也变成 distroless。**
   从 2022 的「一个 distroless 镜像装下所有 controller」，
   到 2024 的「按角色拆镜像」，共识一直是**按组件分配底座**，而不是一镜像打天下。

---

## 4. 决策：为什么最终落在「供应商维护的 Ubuntu 派生 base」

### 4.1 候选底座横向对比

| 维度 | scratch | distroless（Debian base） | Wolfi | Ubuntu 官方 | **供应商 Ubuntu 派生 base** |
|---|---|---|---|---|---|
| 攻击面 | 最小 | 小 | 小 | 大（带 shell/包管理器） | 中（可裁剪，见 §5.2） |
| 漏洞可见性 | ❌ 无包数据库 | ❌ 无包数据库 | ⚠️ 有 apk DB | ✅ dpkg 状态 | ✅ **dpkg 状态 + 供应商 SBOM** |
| CVE 归因到具体包 | ❌ | ❌ | ✅ | ✅ | ✅ |
| repo-server 功能完整 | ❌ | ❌ | ❌ | ✅ | ✅ |
| 上游升级跟随成本 | 极高（要改上游 Dockerfile） | 高 | 中（需自己重建 git/gpg） | 低 | **低（跟随 `BASE_IMAGE` 参数 + 定期刷新）** |
| 架构覆盖 | 取决于自己构建 | 有限 | ❌ 无 ppc64le | 全 | 视供应商 |
| 供应链责任归属 | 自负 | 自负 | Wolfi 社区 | Canonical + 自行修复 | **供应商（backport / 支持期 / SBOM）** |
| 内网可达性 | 需自建 | 需自建 | 需自建 | 视政策 | ✅ **内网仓库同步** |
| 许可风险 | 无 | 无 | 无 | ⚠️ libdb（Oracle） | ⚠️ 同 Ubuntu（须显式决策） |
| 与我们现有流水线契合度 | ❌ | ❌ | ⚠️ | ✅ | ✅ **最高** |

### 4.2 五个决定性理由

**① 可见性优先于体积 —— 这是我们与社区最大的分歧点**

社区（包括 Chainguard 的视角）默认「distroless = 更安全」。
但**对我们而言，一个扫不出东西的镜像不是安全的镜像，而是一个无法治理的镜像**（§2.3）。
我们的交付物不只是镜像，还包括「这个镜像里每个 CVE 的处置结论」——
没有 dpkg 状态，这套结论无从做起。
**供应商 Ubuntu base 保留 dpkg 状态 → CVE 仍然落到具体包 → 既有五分类流水线原样可用。**

**② 责任归属：漏洞修复不是我们的专业**

base 层的 CVE 修复是**无限期连续**的工作：Ubuntu LTS 每年大版本、
每月安全更新、CVE 爆发时还有 out-of-band 补丁。
自建 distroless 意味着**我们自己变成 distro 维护者**——
社区 2023 年那位尝试者两年没交出成果（34fathombelow 2022-10 承诺 → 2023-01 仍在研究 → 此后无下文）。
供应商 base 把这件事变成「**按周期刷新 digest + 验证回归**」，是**可持续的节奏**；
自建 distroless 是「**长期不定期的苦役**」，不可持续。

**③ 与上游对齐，跟随成本最低**

上游 Dockerfile 第一行就是：

```dockerfile
ARG BASE_IMAGE=docker.io/library/ubuntu:26.04@sha256:...
```

**这是一个公开参数**。跟随上游升级时，我们只需要把 `BASE_IMAGE` 换成
「供应商 base 的对应版本 digest」，其余构建步骤一字不改。
走 distroless 路线则要维护一份**持续落后于上游**的私有 Dockerfile，
每次上游改 Dockerfile 都要人工 merge —— 这是长期漂移成本。

**④ 内网可达 + 可复现 + 可审计**

供应商 base 走内网镜像仓库同步，**不出网**（避免上游仓库不可达、也满足出网管控）；
digest 固定 = 可复现；供应商提供 SBOM + 变更记录 = 可审计。
这三条是 distroless 路线**默认不具备**、需要额外建设的。

**⑤ 代价明确、可进决策文档**

供应商 base 的代价是**明确的三笔账**：许可（libdb）、体积（比 distroless 大）、base 自身的 CVE 面。
**明确的代价可以写进评审结论**；「看不见的代价」（静态链接二进制的漏洞、SBOM 缺失、
构建期依赖漂移）才是真正不可控的部分。

### 4.3 那 distroless 是不是白想了？—— 分层底座

**目标被拆成两半落地**：

| 组件 | 是否需要外部原生可执行文件 | 底座 |
|---|---|---|
| `argocd-server`（API server） | 否 | **distroless-static** |
| `argocd-application-controller` | 否 | **distroless-static** |
| `argocd-applicationset-controller` | 否 | **distroless-static** |
| `argocd-notifications-controller` | 否 | **distroless-static** |
| `argocd-repo-server` | **是**（git / gpg / openssh-client / connect-proxy） | **供应商 Ubuntu base（精简）** |

> 🎯 **这是 #9029 里 crenshaw-dev 最早的那个问题的直接落地**：
> 「repo-server 和 API server 用不同的 base 有何障碍？」——**没有障碍，社区四年验证过了。**
> 我们的方案，本质上就是把社区「理论上该这么做」的东西，在自己环境里真正做出来。

### 4.4 相比官方 ubuntu，供应商 base 多给了什么

| 能力 | 说明 |
|---|---|
| **CVE backport** | 供应商在自家发行版上回合漏洞，版本号可能不变但补丁已进 → 我们升 digest 即修复 |
| **支持期承诺** | 明确的支持窗口，规避「上游某个 LTS 突然 EOL」 |
| **SBOM 产出** | 供应商随镜像提供 SBOM，与我们生成的不冲突，可交叉校验 |
| **安全加固默认值** | 部分 CIS 加固默认开启（如权限位、部分内核参数） |
| **内网同步与 SLA** | 内网仓库镜像、可用性承诺 |
| **可定制裁剪** | 可要求供应商提供「最小集」（去掉 curl / wget / nc 等），进一步缩攻击面 |

> 注意最后一条：它让「供应商 base」和「distroless」不再是互斥选项 ——
> **我们可以要求供应商交付一个「带 dpkg 状态但没有 shell / 包管理器的最小 base」**，
> 这正是 §5.2 的方向，也是本文对「减攻击面」原始目标的正面回答。

### 4.5 诚实列出的代价（不粉饰）

1. **镜像比 distroless 大**：base 的 coreutils / apt 等仍然占体积（除非供应商裁剪）。
2. **base 自身的 CVE 面**：Ubuntu 系 LTS 的 CVE 数量客观上高于 distroless —— 这是我们**接受**的，
   因为处置成本（可见 + 可修）比「看不见」低得多。
3. **libdb 许可**：需显式决策（与官方 Ubuntu 同源问题）。
4. **供应链信任**：多引入一个外部主体（供应商）—— 用「内网同步 + digest 固定 + SBOM 交叉校验 + 定期刷新」来对冲。
5. **不能声称「我们做到了 scratch」**：对外汇报要诚实表述为「**按组件分层底座**」。

### 4.6 什么条件下值得重新评估 distroless

写下来是为了**将来有人重提这个话题时，有一把尺子**：

- ☐ 上游把 repo-server 的 git/gpg 依赖库化，且**经过一个 LTS 的生产验证**；
- ☐ 上游 plugins 完成 sidecar 化，且**不再依赖 shell 管道**；
- ☐ 我们的扫描平台支持 **无包数据库镜像的二进制级 CVE 归因**（能告诉我们静态链接 openssl 的版本）；
- ☐ 我们的构建流水线能**在构建期生成并校验 SBOM**（覆盖传递依赖）；
- ☐ 供应商提供**带包数据库但无 shell 的最小 base**（那就直接用它，不用自己造 distroless）；
- ☐ 需要 ppc64le 的话，Wolfi 路线**当前不可用**（2024-12 官方确认）。

> 只要这六条没有全部满足，**重开 distroless 讨论的投入产出比就不成立**。

---

## 5. 落地形态

### 5.1 分层底座矩阵（我们实际要维护的东西）

```
Argo CD 镜像族
├── argocd-server ....................... distroless-static（无外部依赖）
├── argocd-application-controller ...... distroless-static
├── argocd-applicationset-controller ... distroless-static
├── argocd-notifications-controller ..... distroless-static
└── argocd-repo-server ................. 供应商 Ubuntu base（精简版）
    ├── 必须有：git、gpg(+gpg-agent)、openssh-client、connect-proxy、ca-certificates、tzdata
    ├── 必须有：/bin/sh（entrypoint.sh + plugins 管道）、tini
    ├── 必须有：dpkg 状态库（可见性前提，不可裁）
    └── 不要有：curl、wget、nc、python、编辑器、编译工具链、apt 索引（rm -rf /var/lib/apt/lists）
```

### 5.2 repo-server base 的「减法」清单（对着 §1.2 逐行砍）

| §1.2 的组成 | 对 repo-server 的处置 | 备注 |
|---|---|---|
| 交互式 shell | **保留 `/bin/sh`**（最小 POSIX shell），但**不保留 `bash`** | entrypoint.sh 的 bashism 改成 POSIX sh（社区已指出可行） |
| 通用用户态工具 | **裁掉** curl / wget / nc / python / 编辑器 | 保留 coreutils 最小集（`cp` `rm` `tar` 被上游间接依赖，社区实测缺 `rm` 会报错） |
| 包管理器 | **保留 `dpkg` 状态库，但不装 `apt`**（或装但移除索引） | **状态库是可见性底线** |
| 外部原生可执行文件 | **全部保留** | 这是 repo-server 的业务本体 |
| shell 脚本胶水 | 保留 entrypoint.sh / gpg-wrapper.sh / git-verify-wrapper.sh | 与上游保持一致，便于跟随升级 |
| 动态库 | 保留（动态链接反而**有利于** CVE 归因到具体 so 包） | 静态化在这里是负收益 |
| 凭据 | **与 base 无关**：token 用 projected volume + 最小 RBAC + 网络策略 | 底座换了攻击面收益有限，**这条投入产出比最高** |

> 🎯 **§5.2 最后一行值得单独强调**：把 Argo CD 容器攻破之后能拿到什么，
> 决定权**主要在 RBAC 与网络策略**，不在 base 镜像。
> 换成 scratch 只解决了「攻击者没有 shell」这一小段；
> **把 token 的爆炸半径收窄，才是真正的大头。**
> （这与 alexec 在 #9029 里的定性一致：被攻破的不是容器，是**所有被连接的集群**。）

### 5.3 构建期必须产出的元数据（补上 distroless 路线的短板）

| 产物 | 用途 | 强制性 |
|---|---|---|
| **镜像 SBOM（SPDX / CycloneDX）** | 版本级溯源 | ✅ 必须 |
| **dpkg 状态清单（`dpkg-query -W`）** | 让扫描器能落到包版本 | ✅ 必须 |
| **镜像 digest 锁定** | 可复现 | ✅ 必须 |
| **构建产物溯源（provenance / SLSA）** | 防篡改 | ✅ 必须 |
| **二进制的动态库依赖清单（`ldd`）** | 补 distroless 路线的盲区（我们用动态链接，天然有） | ✅ 必须 |
| **base 版本 ↔ CVE 处置记录** | 回答「这个 digest 的 base 有哪些已知 CVE、怎么处理的」 | ⚠️ 建议 |

### 5.4 跟随上游的策略

1. **不改上游 Dockerfile 逻辑**，只替换 `BASE_IMAGE` 参数指向供应商 base；
2. 上游 release tag 到达 → 内部出**一次构建 + 一轮回归**（§5.5）→ 出我们的 tag；
3. **定期刷新供应商 base digest**（跟随其安全更新节奏）→ 回归 → 发布；
4. 每次刷新都要**重新生成 SBOM + 重新扫描**，diff 结论进变更记录。

### 5.5 验收与回归清单

| 类别 | 检查项 |
|---|---|
| **功能** | HTTPS / SSH 仓库拉取（含 submodule、LFS）、GPG 签名 commit 校验、Helm / Kustomize 渲染、ApplicationSet 生成、代理场景、多集群同步 |
| **依赖完整性** | `git` `gpg` `gpg-agent` `openssh-client` `connect-proxy` `tini` `ca-certificates` 全部在位；`ldd` 无 not found |
| **可见性** | 扫描结果能落到 `os-package` 级；SBOM 覆盖 base + 应用二进制 |
| **安全** | 镜像内无 shell（server/controller 侧）；repo-server 无 curl/wget/nc；非 root 运行；只读根文件系统可行 |
| **运维** | 排障路径（§2.4）在每个组件上都演练过一次 |

---

## 6. 与社区 #9029 的关系：我们在同一条路上，但走的不是最后一段

### 6.1 一致 / 不一致

| | 一致 | 不一致（我们的取舍） |
|---|---|---|
| 目标 | ✅ 减攻击面、消除 shell | — |
| 风险认知 | ✅ 容器被攻破 ≈ 所有被管集群沦陷 | — |
| 障碍 | ✅ git / gpg / plugins / shell | — |
| **可见性权重** | 社区多数人把 distroless 当安全提升 | ❌ **我们把「漏洞可见性」排在「体积」之前** |
| **底座分配** | ✅ 2024 年共识已是「按角色拆镜像」 | — |
| **谁来维护 base** | 社区倾向自建（Wolfi / apko） | ❌ **我们倾向采购（供应商维护）** |
| **运维模型** | 社区基本没讨论（维护者视角） | ⚠️ **我们必须自己解决无 shell 的排障** |

### 6.2 我们能反馈给上游的三条

1. **把「无 shell / 无外部二进制」列进官方镜像矩阵**，而不是让每个企业自己造 base ——
   社区已经在提 `-distroless` / `-wolfi` 实验性 tag，但四年没落地。
2. **SBOM 覆盖全部构建层**：现在 `bom` 只扫最终镜像，静态链接二进制的传递依赖不在 SBOM 里
   （crenshaw-dev 本人也承认「我怀疑它对所有构建层没有感知」）。
3. **plugins 尽早 sidecar 化**：它是 shell 依赖里唯一一个**纯架构性**的 blocker，
   去掉它，repo-server 的 distroless 化难度会下降一个量级。

### 6.3 我们内部应该记住的三条

1. **不要重复发明 distro**：社区四年没做成，我们没有义务做第 5 年。
2. **不要把「扫不出漏洞」当成「没有漏洞」**：这是本次复盘最重要的一条教训。
3. **不要用 base 选型代替凭据治理**：token 的爆炸半径是主要风险，不是 shell。

---

## 7. 结论

1. **我们的原始目标（Ubuntu → distroless，缩攻击面）是正确的**，动机与 Argo CD 社区 #9029 完全一致。
2. **它没做成，不是因为技术能力，而是因为收益结构不划算**：
   - 减掉的 shell / coreutils 只占攻击面的一小部分；
   - 真正的大头（凭据、token、网络可达性）**与 base 无关**；
   - 而代价是：上游破坏性改动 + 插件架构迁移 + 扫描盲区 + 运维模型重建 + 架构缺口 + 许可问题。
3. **社区 #9029 四年 74 条评论证明我们没走错路**：同一个目标、同一组 blocker、
   最终收敛到「按组件分底座」—— 与我们现在的方案一致。
4. **最终方案**：
   - **server / application-controller / applicationset-controller / notifications-controller → distroless-static**；
   - **repo-server → 供应商维护的 Ubuntu 派生 base（精简 + 保留 dpkg 状态）**；
   - 配合 §5.2 的减法、§5.3 的元数据、§5.4 的跟随节奏。
5. **供应商 base 的核心价值不是「安全」，是「可治理」**：
   有 dpkg 状态 → CVE 可归因；有人 backport → 修复可持续；有人定支持期 → 风险可预期；
   内网可达 → 可复现可审计。
6. **未来重议条件**见 §4.6 的六条清单；不满足就不重开。

---

## 8. 参考资料

- **argoproj/argo-cd issue #9029** —— Provide scratch/distroless base image
  <https://github.com/argoproj/argo-cd/issues/9029>（alexec，2022-04-07 开，74 评论，open）
  - 关键参与者的原话已在 §2 / §3 逐条引用：
    alexec（开题动机、Workflows 迁 go-git 的代价）、
    crenshaw-dev（shell 需求边界、SBOM 只扫最终镜像、"short list" 回应）、
    gczuczy（第一份 blocker 清单、实测 `rm`/`git` 缺失报错、内部迁 distroless 的 tini 重编）、
    jannfis（"final boss will be git"、静态链接的扫描盲区）、
    dlorenc / tuananh（Wolfi：构建期 SBOM + 包管理器清单）、
    amouat（Wolfi apk 数据库、naive 扫描器、ppc64le、#16481）、
    agilgur5（go-git 回归史、按角色拆镜像）、
    pre（企业去 libdb 的现实约束）。
- 上游 Dockerfile（master）：<https://github.com/argoproj/argo-cd/blob/master/Dockerfile>
- 本仓库：
  - [why-argocd-repo-server-needs-ubuntu-base-image.md](./why-argocd-repo-server-needs-ubuntu-base-image.md) —— repo-server 的依赖论证（本文 §2.1 的展开）
  - [how-to-rebuild-argocd-images.md](./how-to-rebuild-argocd-images.md) —— 重建流程与 CVE 处置流水线
  - [how-to-fix-cve-with-base-image-constraints.md](./how-to-fix-cve-with-base-image-constraints.md) —— base 受限时的准入路径
  - [cve-cwe.md](./cve-cwe.md) —— CVE / CWE 归因模型
  - [../../devops/distroless/06-operations-without-shell.md](../../devops/distroless/06-operations-without-shell.md) —— 无 shell 的运维模型
  - [../../devops/distroless/07-scratch-vs-distroless.md](../../devops/distroless/07-scratch-vs-distroless.md) —— scratch / distroless / wolfi 选型规则

---

## 附录 A：术语与缩写

| 术语 | 含义 |
|---|---|
| **base image** | 镜像的底座层（本文语境：`ARG BASE_IMAGE` 指向的那层） |
| **供应商 base** | 公司采购、由供应商持续维护的 Ubuntu 派生基础镜像（本文统一代称） |
| **dpkg 状态库** | `/var/lib/dpkg/status`，记录已安装包与版本，**CVE 可见性的物理基础** |
| **apk 数据库** | Wolfi/Alpine 的包数据库（无包管理器但有 DB） |
| **SBOM** | 软件物料清单（SPDX / CycloneDX） |
| **VEX** | 漏洞利用评估（声明「这个 finding 可不修」） |
| **`os-package` 归因** | 扫描 finding 落到「操作系统包 + 版本」这一层，而非「二进制哈希」层 |
| **假安全感（false sense of security）** | 静态链接二进制让扫描器失明 → 漏洞仍在但不在报告里 |
| **GHC** | GitHub Copilot —— 社区用这个词指代「下一个大特性」，此处按原文语义理解为社区里程碑 |

## 附录 B：下次再谈「换底座」之前，先答这 8 个问题

1. 这次要解决的是**攻击面**还是**漏洞可见性**？两者需要的底座完全不同。
2. 目标组件**运行期是否真的不依赖任何外部原生可执行文件**？还是只是「看起来不需要」？
3. 换成静态链接后，**扫描器还能告诉我们里面的 openssl 是哪个版本吗**？
4. 我们的 SBOM 能否覆盖**构建期引入的传递依赖**？
5. 出问题后，**没有 shell 我们怎么在 5 分钟内看清现场**？
6. 这个底座的 **CVE 谁来修、谁来定支持期、谁来出 SBOM**？
7. **架构覆盖**够吗（amd64 / arm64 / ppc64le）？自建要多久？
8. **上游 Dockerfile 变更时，我们要人工 merge 多少**？
