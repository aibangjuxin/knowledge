# 什么是 distroless —— 三个问题一次答完

> **一句话结论**：distroless 是一种**运行时底座的形态**——镜像里只保留「应用 + 它的运行时依赖」，
> 把发行版里其余的一切（shell、包管理器、busybox、各种后台服务）全部拿掉。
> 它换来的是**更小的攻击面、更干净的扫描结果、更窄的溯源范围**；
> 它付出的是**失去在运行期做任何交互式操作的能力**。

> **⚠️ 没接触过容器镜像？先读 [00-concepts-prerequisites.md](00-concepts-prerequisites.md)**——
> 本文默认你已经知道「镜像 = 层 + config」「tag vs digest」「构建期 vs 运行期」这三件事。

配套阅读：[00-concepts-prerequisites.md](00-concepts-prerequisites.md)（零基础前置）·
[02-internal-image-catalogue.md](02-internal-image-catalogue.md)（内部家族怎么维护）·
[03-upstream-build-and-release.md](03-upstream-build-and-release.md)（上游怎么造）·
[04-distroless-with-buildpacks.md](04-distroless-with-buildpacks.md)（和 CNB 怎么配合）

---

## 0. 直接回答三个问题

| 问题 | 答案 |
|---|---|
| **What is distroless image?** | 一个**运行时基础镜像**，内容 = libc（部分变体）+ CA 证书 + 时区数据 + 一个非 root 用户条目 + 你的应用。**没有 shell、没有 apt/apk、没有 busybox、没有 curl/wget**。上游是 Google 的 `gcr.io/distroless/*`，底座是 Debian 13 (trixie)。 |
| **How minimal is this container's base image?** | 最小的那一档 `static` ≈ **2 MiB**（约等于 alpine 的 40%、debian 的 1.6%）。往上依次是 `base-nossl`（+glibc）、`base`（+libssl）、`cc`（+libgcc1）、语言运行时（java/node/python 几十到上百 MiB）。**「极简」说的是底座，不是最终镜像**——你的应用多大，最终镜像就多大。 |
| **Why using distroless image?** | ① 扫描器信噪比大幅提升：没有 bash/systemd/cron 的历史 CVE 要报；② 供应链溯源范围缩小到「你真正带的东西」，provenance 负担骤减；③ 运行时攻击面收窄：拿到 shell 的人**没有 wget、没有 sh、无法二次投递**。 |
| **Why build this?** | 因为 Google 自己**先把这套约束在自己的生产环境里用到了极限**，再把它开源出来。distroless 不是「给小白用的 slim 版」，而是**一条把「运行期依赖」当成编译期契约来管理的纪律**——代价是构建流程必须纪律化，这正是它常被误解成「distroless = 难用」的原因。 |

> **⚠️ 一条重要的澄清**：distroless **不是**「删掉了东西的 Debian」。
> 它是**按 Debian 官方包重新组装的镜像**（层直接来自 Debian 的 `.deb`），
> 所以 glibc 版本、CA 证书、时区数据都和对应 Debian 版本**完全一致**——
> 这也是它和 Alpine 的本质区别（Alpine 用 musl libc，Python 的 C 扩展 wheel 经常要重编）。

---

## 1. 「distroless」这个名字到底是什么意思

它是个 **meme**，就像 "serverless" 不代表「没有服务器」：

> **distroless ≠ 没有操作系统。**
> 镜像里依然有：Linux 内核 ABI、glibc、CA 证书包、时区数据、`/etc/passwd`（含 `nonroot` 用户）、`/tmp`。
> 缺的只是「一个标准 Linux 发行版里你会习惯期待的那些程序」。

| 能力 | Debian | Alpine | distroless |
|---|:--:|:--:|:--:|
| 内核 ABI | ✅ | ✅ | ✅ |
| libc | glibc | **musl** | **glibc（与 Debian 同源）** |
| CA 证书 | ✅ | ✅ | ✅ |
| `/etc/passwd` | ✅ | ✅ | ✅（只有 `nonroot` 等少数条目） |
| 包管理器（apt/apk） | ✅ | ✅ | ❌ |
| shell（bash/sh/ash） | ✅ | ✅ | ❌（除非 `:debug` 变体） |
| busybox 工具 | ❌ | ✅ | ❌（除非 `:debug`） |
| curl / wget / ps / vi | slim 里没有 | ✅ | ❌ |

---

## 2. 每个变体里到底有什么（这决定了你能用哪种语言）

上游的层级是**逐层叠加**的，后一级包含前一级：

```
static            ← ca-certificates + /etc/passwd(root) + /tmp + tzdata
  └ base-nossl    ← + glibc
      └ base      ← + libssl（Debian 13 起连带 zlib、libzstd）
          └ cc    ← + libgcc1 及其依赖
```

语言运行时那一档是在 `base` / `cc` 之上再加：

| 镜像 | 增量内容 | 典型用途 |
|---|---|---|
| `static` | ca-certs / passwd / tmp / tzdata | **Go（`CGO_ENABLED=0`）**、Rust 静态二进制、任何真正的静态 ELF |
| `base-nossl` | + glibc | 需要 libc 但不需要 TLS 的应用 |
| `base` | + libssl | **绝大多数**应用：Go + cgo、Python、裸 C/C++ |
| `cc` | + libgcc1 | Rust / D / C++（需要 libstdc++ 体系） |
| `java-base` | cc + java 可执行文件（**不含 JDK 工具**） | Java 应用的中性底座 |
| `java17` / `java21` / `java25` | + 对应 JRE | Java 应用 |
| `nodejs22` / `nodejs24` / `nodejs26` | + 对应 node 运行时（**无 npm**） | Node 应用 |
| `python3` | + 对应 python 运行时（**无 pip**） | Python 应用 |

> **Debian 13 的两个细节**：
> ① 目录采用 Debian 的 **UsrMerge** 布局（`/usr` 合并），用 `rules_distroless` 加包时要设 `mergedusr = True`；
> ② **不含 OpenSSL legacy 算法**（MD5、SHA1 等老算法）——需要的话要自己加 `openssl-legacy-provider`。

---

## 3. 为什么值得（三个真实收益 + 一个容易被忽略的收益）

### 3.1 扫描器信噪比

Trivy / Grype / Snyk 这类扫描器扫 OS 包漏洞时，会枚举镜像里**所有** dpkg 数据库条目。
一个装了完整 Debian 的镜像会报出几百条与你的应用毫无关系的 CVE（bash、systemd、cron、logrotate…），
其中真正影响你的可能只有两条。

> distroless 把这件事从**降噪**做成了**归零**：最终镜像里**没有 dpkg 数据库**，也就没有「OS package」这个维度。
> 这与 `FROM scratch` 的逻辑完全一致，见 [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md)。

### 3.2 供应链溯源范围

「这个镜像里有什么」的答案从「一整个发行版」缩小到「几个明确的文件」。
SBOM 变小、可审计范围变小、**建立 provenance 的工作量骤减**——
Google 造它的原始动机就是这一条。

### 3.3 运行时攻击面

拿到一个 shell 逃逸 RCE 的攻击者，在 distroless 镜像里：
**没有 `sh` 可以起子进程、没有 `wget`/`curl` 可以拉 payload、没有 `python` 可以写脚本**。
这是**纵深防御**的一层，不是绝对防护，但它把「一个 RCE」变成「一个很难继续扩大的 RCE」。

### 3.4 镜像体积 → 拉取速度 → 冷启动

`static` 2 MiB vs `debian` 124 MiB，在节点拉镜像、Pod 调度、滚动更新这些场景里是**秒级差异**。
节点池越紧张、滚动越频繁，这个收益越明显。

---

## 4. 代价清单（选型前必须知道）

| 代价 | 表现 | 应对 |
|---|---|---|
| **没有 shell** | `ENTRYPOINT myapp`（shell 形式）会失败——runtime 会去找 `/bin/sh` | **必须用 vector 形式** `ENTRYPOINT ["myapp"]` |
| **没有 `RUN` 能力** | `RUN apt install`、`RUN echo > file` 全都不行 | 所有事在 build stage 做，`COPY` 过来 |
| **没有 `wget`/`curl`** | K8s httpGet 探针直接失败 | 探针改 `exec`（探自己的端口）或让应用自带 `/healthz` |
| **glibc 版本必须 ≥ 构建环境** | 在 `debian:12`（glibc 2.36）编译、跑在 `-debian13`（glibc 2.38）→ 正常；反过来 → `error while loading shared libraries` | build stage 和 runtime stage **同一个 Debian 大版本** |
| **调试能力下降** | `kubectl exec` 拿不到 shell | `:debug` 变体 / `kubectl debug` ephemeral container（见 [06-operations-without-shell.md](06-operations-without-shell.md)） |
| **不能运行期打补丁** | CVE 来了不能 `apt upgrade` | CVE 修复必须走「**重新构建 + 重新部署**」的流水线（见 [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md)） |
| **pip / npm 不在镜像里** | Python 镜像没有 pip，Node 镜像没有 npm | 依赖全部在 build stage 装好再搬 |
| **上游语言版本受限于 Debian** | Debian 13 的 Java 版本有限；Node 只支持偶数版本 | 要别的版本就用 `rules_distroless` 叠自己的运行时 |

> **一句话概括代价**：distroless 把「**运行期的一切变更**」都消灭了，
> 于是「**变更**」这件事被整体推到了**构建期**。
> 如果你的团队没有自动化构建流水线，用 distroless 的收益会被「改一行配置也要重新走一遍发布」的成本吃掉。

---

## 5. 官方镜像家族全景（2026-12 核对上游 README）

### 5.1 Debian 13 家族

| 镜像 | Tag | 架构后缀 |
|---|---|---|
| `static-debian13` | `latest, nonroot, debug, debug-nonroot` | amd64, arm64, arm, s390x, ppc64le, riscv64 |
| `base-debian13` | 同上 | 同上 |
| `base-nossl-debian13` | 同上 | 同上 |
| `cc-debian13` | 同上 | 同上 |
| `java-base-debian13` | 同上 | 同上 |
| `java17-debian13` / `java21-debian13` / `java25-debian13` | 同上 | 同上 |
| `nodejs22-debian13` / `nodejs24-debian13` / `nodejs26-debian13` | 同上 | amd64, arm64, arm, s390x, ppc64le |
| `python3-debian13` | 同上 | amd64, arm64, arm, s390x, ppc64le, riscv64 |

> 省略 `-debian13` 后缀目前会解析到 Debian 13，**但未来会指向新版本**。
> 生产环境**永远显式写 Debian 版本**，否则一次上游动作就能悄悄换掉你的 glibc。

### 5.2 Tag 矩阵的四条轴

```
镜像名:   static | base | base-nossl | cc | java-base | java17 | java21 | java25 | nodejs22 | nodejs24 | nodejs26 | python3
            └──────────────┬──────────────┘
变体:  latest(root) │ nonroot(65532) │ debug(root+busybox) │ debug-nonroot
架构:  (index) 或 latest-amd64 / latest-arm64 / latest-s390x / ...
```

| 变体 | 含义 | 建议 |
|---|---|---|
| `latest` | root 用户 | **生产别用**，用 `nonroot` |
| `nonroot` | UID **65532** | **生产默认**；配 `runAsNonRoot: true` 开箱即用 |
| `debug` | 额外带 busybox shell | 只给非生产环境 / 排障用 |
| `debug-nonroot` | 两者兼有 | 同上 |

### 5.3 EOL 政策（`SUPPORT_POLICY.md`）

| 家族 | Debian 13 镜像的 EOL |
|---|---|
| `static` / `base` / `base-nossl` / `cc` | **Debian 14 发布日 + 1 年** |
| `java*` / `node*` / `python*` | **Debian 14 发布日 + 3 个月** |

> 语言运行时那一档短得多，是因为它跟着 **Debian 打包的运行时版本**走：
> Java 只跟 Debian 的 LTS、Node 只跟偶数版本、Python 跟 Debian 的选择。
> 这意味着 **你的 Java 版本基线不由你决定，而由 Debian 决定**——
> 想固定 Java 21，就得自己在 `rules_distroless` 里叠 JRE。

### 5.4 「deprecated」到底是什么意思

上游 README 原话：*"Any other tags are considered deprecated and are no longer updated."*

> 一旦某个 tag 掉出「当前发布」表，它就**永久冻结**：
> 不再有 Debian 安全更新、不再有 glibc 修复、不再有 OpenSSL 更新。
> 镜像还能拉、还能跑，只是**会随时间越来越不安全**。
> 唯一的信号是上游 README 的表格把它划掉了——
> **这正是「上游镜像维护」这件事的核心难点**，也是我们要自己做一套生命周期标记的原因，
> 见 [03-upstream-build-and-release.md](03-upstream-build-and-release.md) §5。

---

## 6. 和「企业内部看到的那套 `distroless-*`」是什么关系

企业内部目录里常见的这些名字：

```
distroless-static   distroless-base      distroless-cc
distroless-python3.XX   distroless-azul-jre1X   distroless-azul-jre2*
distroless-node22   distroless-node24
distroless-dotnet-runtime11.X   distroless-dotnet-aspnet10.0   distroless-dotnet-aspnet11.0
distroless-nginx    distroless-squid
```

**它们不是同一个东西**。可以分成三类：

| 类别 | 成员 | 关系 |
|---|---|---|
| **① 上游直用** | `static` / `base` / `cc` / `python3` / `node22` / `node24` | 和 `gcr.io/distroless/*` **同名同源**，只是搬到了内网 registry（或加了一层内部 tag） |
| **② 上游底座 + 自建内容** | `nginx` / `squid` | **基于 distroless 底座自己造**的：底座是 distroless，但里面装的是 nginx / squid 的二进制与配置 |
| **③ 纯自建/第三方底座** | `azul-jre*` / `dotnet-*` | 上游 distroless **没有这些**（它不提供 Azul JRE、也不提供 .NET 运行时）。它们要么来自别的供应商，要么是自己拼的 |

> **判断口诀**：先看**镜像里有没有 dpkg 数据库**、**有没有 shell**、**有没有对应的上游 tag**。
> 有 dpkg 数据库但没 shell → 是 distroless 底座自建的；
> 连 dpkg 都没有 → 是 `FROM scratch` 路线（见 [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md)）。

逐个来源、怎么维护、命名怎么规范，见 [02-internal-image-catalogue.md](02-internal-image-catalogue.md)。

---

## 7. 速查卡

| 维度 | 事实 |
|---|---|
| 定义 | 只含「应用 + 运行时依赖」的镜像；无 shell / 无包管理器 / 无 busybox |
| 上游 | GoogleContainerTools/distroless，发布在 `gcr.io/distroless/*` |
| 底座 | Debian 13 (trixie)，UsrMerge 布局，glibc 与 Debian 同源 |
| 最小体积 | `static` ≈ 2 MiB |
| 家族 | static / base-nossl / base / cc / java-base / java17 / java21 / java25 / nodejs22 / nodejs24 / nodejs26 / python3 |
| 变体 | latest / nonroot(65532) / debug / debug-nonroot |
| 签名 | cosign keyless，identity `keyless@distroless.iam.gserviceaccount.com` |
| EOL | 基础族 = Debian 14 + 1 年；语言族 = Debian 14 + 3 个月 |
| 必守规则 | ① `ENTRYPOINT` 用 vector 形式；② build/runtime 同 Debian 大版本；③ 探针别用 httpGet-with-wget；④ 生产用 `nonroot` |
| 别用它的场景 | 需要运行期交互式排障 / 需要在容器里临时装东西 / 构建流程还没自动化 |

---

## 延伸

- 上游：[github.com/GoogleContainerTools/distroless](https://github.com/GoogleContainerTools/distroless) ·
  [SUPPORT_POLICY.md](https://github.com/GoogleContainerTools/distroless/blob/main/SUPPORT_POLICY.md) ·
  [RELEASES.md](https://github.com/GoogleContainerTools/distroless/blob/main/RELEASES.md)
- 自定义组合：[GoogleContainerTools/rules_distroless](https://github.com/GoogleContainerTools/rules_distroless) ·
  [bazel-contrib/rules_oci](https://github.com/bazel-contrib/rules_oci)
- 本仓库：[../../cloud/docker/multistage-builds/distroless.md](../../cloud/docker/multistage-builds/distroless.md)（英文基础篇，细节更全）
