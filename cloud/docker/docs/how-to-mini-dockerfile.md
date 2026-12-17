# 如何构建最小 Docker 镜像 — 全面指南

> 文档版本: v1.1
> 更新日期: 2026-12-17
> 目标读者: 基础设施工程师 / Platform Team / DevOps
> 变更摘要: 新增「四个关键概念速览」；distroless 标签更新到 `-debian13`；修正 Java/Node 镜像体积与 `scratch` 的 DNS 说法；补齐 Buildx 缓存 / 证明 / SBOM 能力

---

## 目录

- [0. TL;DR](#0-tldr)
- [1. 核心目的：为什么一定要做最小镜像](#1-核心目的为什么一定要做最小镜像)
- [2. 四个关键概念速览（scratch / distroless / buildx / 多阶段）](#2-四个关键概念速览scratch--distroless--buildx--多阶段)
- [3. 构建最小镜像的核心手法](#3-构建最小镜像的核心手法)
- [4. 最小基础镜像对比](#4-最小基础镜像对比)
- [5. 各语言最优 Dockerfile 模板](#5-各语言最优-dockerfile-模板)
- [6. Docker Buildx — 进阶工具链](#6-docker-buildx--进阶工具链)
- [7. 供应链安全：签名、SBOM、Provenance](#7-供应链安全签名sbomprovenance)
- [8. 全面优化检查清单](#8-全面优化检查清单)
- [9. 技术选型决策树](#9-技术选型决策树)
- [10. 参考链接](#10-参考链接)

---

## 0. TL;DR

**一句话结论：** 构建阶段用「胖」镜像，运行时用「瘦」镜像；基础镜像尽量选 `scratch` / `distroless` / `alpine`；构建用 `docker buildx build` 而不是 `docker build`。

| 概念 | 一句话 | 你真正需要记住的 |
| --- | --- | --- |
| **核心目的** | 缩小攻击面 + 加速交付 + 控制成本 | 体积小只是**结果**，安全才是**动机** |
| `scratch` | 空镜像（0 KB），只有你 COPY 进去的东西 | 只能放**静态链接**的二进制；没有 shell、没有 CA 证书 |
| `distroless` | Google 出品的「只有 libc + CA + 时区」的运行镜像 | **无 shell、无包管理器**；生产默认选它，调试靠 `kubectl debug` |
| `buildx` | BuildKit 的命令行前端 | 多架构、远程缓存、cache mount、secret、SBOM/provenance 全部靠它 |
| **多阶段构建** | 一个 Dockerfile 写多个 `FROM`，只把产物拷到最后一阶段 | **一切最小化的地基**，其他技巧都建立在它之上 |

---

## 1. 核心目的：为什么一定要做最小镜像

很多人把「镜像做小」理解成省磁盘。实际上**最小化的第一目标是安全**，体积是副产品。

| 收益           | 说明                                      |
| ------------ | --------------------------------------- |
| **安全攻击面小**  | 更少的系统包 → 更少的 CVE 漏洞；**没有 shell** → RCE 后无 payload 可下载、无 shell 可提权 |
| **构建速度快**   | 镜像小 → 拉取（pull）快 → CI/CD 等待时间短           |
| **启动时间短**   | 容器启动时无需解压/加载大镜像层，冷启动更快              |
| **存储成本低**   | 大量容器节点时，节省的是成吨的磁盘和网络带宽             |
| **缓存效率高**   | 层数少 + 层内容干净 → Docker 缓存命中率更高            |
| **供应链更可控** | 依赖越少，"今天能编译、明天拉不到"的概率越低            |

一条经验法则：**每多 1MB 镜像体积，每一次 pull、push、deploy 都在付成本。**

> **常见误区：** 很多人第一反应是「先 `apt-get update && apt-get upgrade` 把 CVE 全打掉」。
> 但**升级 = 引入新包 = 引入新 CVE**，而且很多发行版的发行版级 CVE 根本修不掉。
> 正确做法是：**不要装就别扫**。基础镜像里没有的东西，扫描器就不会报。
> 这也是 distroless 存在的核心理由——它不是"把 OS 瘦身"，而是"把 OS 里你不需要的部分彻底删掉"。

---

## 2. 四个关键概念速览（scratch / distroless / buildx / 多阶段）

> 这一节是全文的概念地基，后面所有模板都是它们的组合。

### 2.1 核心目的：把「运行必需」和「构建必需」彻底分开

最小化不是"少装几个包"，而是**把两类东西物理隔开**：

```
构建期需要的东西（编译器、源码、node_modules、pip 缓存）
        │  这些永远不应该出现在生产镜像里
        ▼
   ┌─────────────┐   多阶段构建（COPY --from）
   │  runtime 阶段 │  ← 只有：二进制 + 运行时 + CA 证书 + 时区
   └─────────────┘
```

判断标准就一条：**"这个文件在容器启动后的整个生命周期里会被用到吗？"** 不会 → 不该进镜像。

### 2.2 `scratch` — 什么都没有的空镜像

| 项 | 说明 |
| --- | --- |
| **是什么** | Docker 内置的特殊基础镜像，字面意义上**一个字节都没有**（0 KB） |
| **里面有什么** | 没有 shell、没有 libc、没有 CA 证书、没有 `/etc/passwd`、没有时区数据 |
| **只能放什么** | **完全静态链接**的单个可执行文件（Go `CGO_ENABLED=0`、Rust musl target、C `-static`） |
| **什么时候用** | 追求极限体积，且应用只需要出站 HTTP/TCP、不读系统证书 |
| **什么时候别用** | 需要 glibc/musl 动态库、需要 CA 证书、需要 shell 调试 |
| **最大坑** | 忘了 COPY `ca-certificates.crt` → 所有 HTTPS 请求 `x509: certificate signed by unknown authority` |

```dockerfile
FROM scratch
COPY app /app                              # 唯一必须的东西
COPY ca-certificates.crt /etc/ssl/certs/   # 需要 HTTPS 就必须带
USER 65532:65532                           # 没有 /etc/passwd，只能用数字 uid
ENTRYPOINT ["/app"]
```

> **重要更正（v1.1）：** v1.0 里写的「Go 程序需要 DNS 时要显式 COPY `/etc/resolv.conf`」是**错的**。
> Docker / containerd 在**容器启动时**会自动把 `/etc/resolv.conf`、`/etc/hosts`、`/etc/hostname` 挂载进容器。
> 把宿主的 `resolv.conf` COPY 进镜像反而会写死 DNS、破坏动态解析。
> **不要 COPY 这三个文件。**

### 2.3 `distroless` — 只有运行时依赖的"无壳"发行版

| 项 | 说明 |
| --- | --- |
| **是什么** | Google 用 Bazel 构建的极简镜像：**只有 libc + CA 证书 + 时区数据**，外加语言运行时（可选） |
| **关键特征** | **无 shell、无包管理器、无 busybox**；但**有** `/etc/passwd`（含 `nonroot` 用户）和 glibc |
| **与 scratch 的区别** | scratch 连 libc 都没有 → 只能跑静态二进制；distroless 有 glibc → 能跑动态链接的程序、Node/Python/Java |
| **主要家族** | `static` / `base` / `base-nossl` / `cc` / `python3` / `java17|21` / `nodejs22|24|26`，后缀 `-debian13` |
| **Tag 后缀（生产必用）** | `:nonroot`（UID 65532）、`:debug`（带 busybox，**仅本地调试**） |
| **什么时候用** | **生产环境默认选择**：K8s 工作负载、微服务、任何"可以放弃 shell"的服务 |
| **什么时候别用** | 需要在生产容器里 `apt install`、需要 `kubectl exec` 进 shell 排查 |
| **最大坑** | 构建阶段与运行阶段 **glibc 版本不匹配** → 动态二进制启动即失败 |

```dockerfile
# syntax=docker/dockerfile:1.7
FROM golang:1.26 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
# CGO_ENABLED=0 → 纯静态 → 运行阶段连 libc 都不需要
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/app .

FROM gcr.io/distroless/static-debian13:nonroot
COPY --from=build /out/app /app
EXPOSE 8080
ENTRYPOINT ["/app"]
```

> 详细的 distroless 家族、EOL 时间表、cosign 验证、glibc 匹配问题见
> [multistage-builds/distroless.md](../multistage-builds/distroless.md)。

### 2.4 `buildx` — BuildKit 的命令行前端

| 项 | 说明 |
| --- | --- |
| **是什么** | Docker 的构建插件（Docker 19.03+ 内置），后端是 **BuildKit** 引擎 |
| **为什么普通 `docker build` 不够** | 老 builder 只能单架构、只有本地缓存、没有 cache mount / secret / SBOM |
| **核心能力** | 多架构构建 · 远程缓存（registry/gha/s3）· `--mount=type=cache` · `--mount=type=secret` · `COPY --link` · SBOM & provenance 证明 · `--output` |
| **最低版本要求** | cache mount / secret → BuildKit 0.11+（Docker 23+）；`COPY --link` → BuildKit 0.14+（Docker 25+） |
| **什么时候用** | **几乎总是用**：CI 里一律 `docker buildx build` |
| **最大坑** | 用默认 `docker` driver 构建多架构会失败，需要 `docker-container` driver |

```bash
# 创建多架构 builder（driver 必须是 docker-container 或 docker-containerd）
docker buildx create --name multi-builder --driver docker-container --use
docker buildx inspect multi-builder --bootstrap
```

### 2.5 多阶段构建 — 上面三个概念的组合方式

| 项 | 说明 |
| --- | --- |
| **是什么** | 一个 Dockerfile 里写多个 `FROM`，前几个阶段是"胖"的构建环境，最后一个阶段是"瘦"的运行环境 |
| **核心思想** | 构建依赖（编译器、构建工具、源码）**全部留在前面的阶段**，只把最终产物 `COPY --from=` 到最后一阶段 |
| **版本要求** | Docker 17.05+ |
| **收益** | 体积从 588 MB → 47.7 MB（实测，见 [multistage-build-analysis.md](../multistage-builds/multistage-build-analysis.md)） |
| **最大坑** | 构建阶段用 `debian:bookworm`（glibc 2.36）、运行阶段用 `-debian13`（glibc 2.38）→ 动态库不兼容 |

```
┌─────────────────────────────────┐
│ Stage 1: Builder                │  ← 包含编译器、Maven/Gradle、源码
│  (yum/apt/node/python/go... )   │
│  产出: app binary / jar         │
└──────────────┬──────────────────┘
               │ COPY --from=builder
               ▼
┌─────────────────────────────────┐
│ Stage 2: Runtime (最小镜像)       │  ← 只有一个 JRE/Python Runtime
│  产出: 最终推送的镜像             │    没有任何构建工具
└─────────────────────────────────┘
```

**效果实测（来自本仓库）：**

| 项目    | 优化前    | 优化后     | 缩减率   |
| ----- | ------- | -------- | ------ |
| Python | 588 MB | 47.7 MB | −91.9% |
| Next.js | ~800 MB | 130–160 MB | −80%  |

---

## 3. 构建最小镜像的核心手法

### 3.1 层优化（Layer Optimization）

Dockerfile 中每条指令产生一层。优化原则：

**① 合理排序——让变化频率最低的指令放在最前面**

```dockerfile
# ✅ 好：依赖层不变时不重新安装
COPY package.json pnpm-lock.yaml* ./
RUN pnpm install --frozen-lockfile --prod
COPY . .

# ❌ 差：任何代码改动都会导致依赖重新安装
COPY . .
RUN pnpm install --prod
```

**② 合并 RUN，减少层数**

```dockerfile
# ✅ 好：合并相关命令，用 && \ 减少层
RUN apt-get update && \
    apt-get install -y --no-install-recommends curl wget && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# ❌ 差：每个 RUN 都是一层
RUN apt-get update
RUN apt-get install -y curl wget
RUN apt-get clean
```

> **⚠️ 常见反模式：** 为了"干净"而在**最后**加一个 `RUN rm -rf /var/cache/apt/*` 层——
> 这**不会**让镜像变小，因为删除发生在新层里，前一层的文件依然在镜像中占空间。
> **正确做法：删除和安装放在同一条 RUN 里**（如上）。这叫 "**同一层内清理**"。

**③ 使用 BuildKit 并行构建（自动生效）**

Docker Buildx / BuildKit 会自动并行执行不相关的指令，无需额外配置。

**④ 用 heredoc 语法减少层数（需 `# syntax=docker/dockerfile:1.4+`）**

```dockerfile
# syntax=docker/dockerfile:1.7
RUN <<EOF
set -eux
apt-get update
apt-get install -y --no-install-recommends curl
rm -rf /var/lib/apt/lists/*
EOF
```

### 3.2 .dockerignore

在 Dockerfile 同级目录下创建 `.dockerignore`，排除一切非产物的文件：

```gitignore
# 版本控制
.git
.gitignore

# 开发依赖
node_modules
__pycache__
*.pyc
*.pyo
*.test
*.coverage

# 构建产物（不应该在 context 中）
dist
build
target/*.jar
*.log

# IDE
.idea/
.vscode/
*.swp

# 文档（生产镜像不需要）
*.md
LICENSE
README.md

# 其他
.env*
docker-compose*.yml
Dockerfile
```

> **作用：** 减少构建上下文（build context）大小，避免把 node_modules / target 目录传给 Docker daemon。context 传得越小，CI 构建越快。
>
> **注意：** `.dockerignore` 本身**不要**被 ignore 掉；`Dockerfile` 是否 ignore 取决于是否需要 `COPY Dockerfile` 进镜像（通常不需要，但有些构建脚本会读它，按需保留）。

---

## 4. 最小基础镜像对比

### 4.1 镜像家族总览

> 体积为 2026 年底的典型值（压缩后），随版本会有 ±20% 波动；精确值请用 `docker manifest inspect` 或 `docker history` 自测。

| 基础镜像                  | 典型体积    | 包含内容                        | 适用场景              |
| ---------------------- | -------- | --------------------------- | ----------------- |
| `scratch`              | **0 KB**  | **什么都没有** — 空镜像，只放二进制    | Go/Rust 等静态编译语言  |
| `gcr.io/distroless/static-debian13` | **~2 MiB** | libc + ca-certs + tzdata | 纯静态二进制（CGO_ENABLED=0） |
| `cgr.dev/chainguard/static` | **~1–2 MiB** | 同上，基于 Wolfi | 追求最小 + 快速 CVE 修复 |
| `alpine:3.21`          | **~5–8 MiB** | apk 包管理器 + musl libc      | 需 shell 和 apk 的场景  |
| `gcr.io/distroless/base-debian13` | ~12 MiB | base + libgcc_s + ld-linux | 动态链接 glibc 的程序 |
| `gcr.io/distroless/cc-debian13` | ~15 MiB | base + C++ 运行时 | C++ / cgo Go 应用 |
| `cgr.dev/chainguard/wolfi-base` | ~10 MiB | apk + shell | 需要 shell 的极简环境 |
| `gcr.io/distroless/python3-debian13` | ~50 MiB | Python 3（**无 pip**） | Python 生产运行 |
| `node:24-alpine`       | **~50 MB**  | Node.js + musl                 | Node.js 生产（需 shell）      |
| `cgr.dev/chainguard/node` | ~30–50 MB | Wolfi 版 Node | Node.js 生产（最小体积） |
| `gcr.io/distroless/java21-debian13` | **~180 MiB** | JRE 21 + Java base | Java 生产（安全优先） |
| `eclipse-temurin:21-jre-alpine` | ~180 MiB | JRE 21 + musl | 轻量 Java（带 shell）     |
| `cgr.dev/chainguard/java17-runtime` | ~50–90 MiB | 基于 Wolfi 的 JRE | Java 生产（最小体积 + 安全） |
| `python:3.13-slim`      | **~150 MB** | Python + 精简 Debian            | Python 需要 shell 时     |
| `debian:13-slim` / `ubuntu:24.04` | **~75–130 MB** | 完整 OS + apt                   | 不推荐用于生产镜像          |

> **v1.1 更正：** v1.0 写的 `distroless/java17-debian11 ~50–80 MB` **严重低估**——
> JRE 本身就占 ~150 MiB，distroless 省掉的是那 ~50 MiB 的 OS 冗余，不是 JVM。
> 另外 `eclipse-temurin:17-jre-focal`（Ubuntu 20.04）已过时，建议换 `21-jre-alpine` / `21-jre-jammy`。

### 4.2 scratch vs distroless vs alpine vs chainguard 深度对比

#### `FROM scratch` — 只适用于静态二进制

```dockerfile
# 编译阶段（在你的 CI 中）
# CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-w -s" -o app main.go

# 运行阶段
FROM scratch
COPY app /app
COPY certs /etc/ssl/certs/ca-certificates.crt   # 如果需要 TLS
EXPOSE 8080
ENTRYPOINT ["/app"]
```

**限制：**
- 无法运行 shell 脚本
- 无法 `docker exec` 进入调试
- 没有 `curl`、`wget`、`apk` 等任何工具
- 没有 `/etc/passwd` → `USER` 只能写数字 UID（`USER 65532:65532`）
- 没有时区数据 → Java/Node 拿不到本地时区（必要时自己 COPY tzdata）
- **DNS 不需要 COPY**（容器启动时自动挂载，见 §2.2）

#### Distroless — Google 出品，生产默认选择

Google 用 Bazel 构建，只包含运行时必要依赖，无 shell、无包管理器：

```dockerfile
# Java
FROM gcr.io/distroless/java21-debian13:nonroot
COPY app.jar /app/app.jar
ENTRYPOINT ["java", "-jar", "/app/app.jar"]

# Node
FROM gcr.io/distroless/nodejs24-debian13:nonroot
COPY app /app/app.js
CMD ["node", "/app/app.js"]
```

**限制与对策：**
- 无 shell → 调试困难。**对策：**
  1. 本地用 `:debug` / `:debug-nonroot` tag 复现；
  2. 生产用 `kubectl debug` 起临时容器：
     ```bash
     kubectl debug -it my-pod --image=nicolaka/netshoot --target=mycontainer
     ```
  3. 或者挂一个带 busybox 的 debug sidecar。
- `-debian11` / `-debian12` 标签已停止更新（**语言运行时类镜像 2026 年初已 EOL**），
  必须迁移到 `-debian13`；未加版本后缀的 `latest` 会在某天静默跳版本 → **生产永远显式写全 `-debian13:nonroot`**。

#### Alpine — 极小但保留 shell

| 特性       | Alpine       | Distroless    | Chainguard Wolfi |
| -------- | ------------ | ------------ | ----------------- |
| 包管理器    | apk          | ❌ 无          | apk（签名包）         |
| C 库       | musl         | glibc        | glibc              |
| CVE 修复速度 | 依赖社区       | Google 维护    | **最快**（自动化重建）    |
| 可调试性    | 可 shell      | `:debug` 可选  | 可 shell           |
| 体积       | ~5–8 MiB      | ~2 MiB（static） | ~1–2 MiB            |
| 坑        | musl 与 glibc ABI 不同 | 无 shell | 相比 Alpine 更新更快 |

> **Alpine 的 musl 坑：** musl 与 glibc 的 ABI 不兼容，
> 带 C 扩展的 Python wheel（`numpy`、`cryptography`、`grpcio`）经常跑不起来；
> 某些 JVM / DNS 解析在老版本 musl 上也有诡异行为。
> **如果你的应用依赖原生扩展，distroless（glibc）通常比 alpine 更稳。**

#### Chainguard（Wolfi）— 自动化重建的激进派

Wolfi 是 Chainguard 用 apk 构建的"类 Alpine"发行版，无遗留包（每晚重建，官方宣称 zero-CVE）：

```dockerfile
# 极简镜像（无 shell）
FROM cgr.dev/chainguard/static:latest
FROM cgr.dev/chainguard/node:latest
FROM cgr.dev/chainguard/python:latest
FROM cgr.dev/chainguard/java17-runtime:latest
FROM cgr.dev/chainguard/glibc:latest        # 需要 glibc 时

# 带 shell + apk 的基础环境
FROM cgr.dev/chainguard/wolfi-base:latest
```

**注意：**
- `cgr.dev/chainguard/*:latest` 是**滚动更新**的，**生产务必按 digest 锁定**：
  ```dockerfile
  FROM cgr.dev/chainguard/static@sha256:<digest>
  ```
- 公有镜像无需登录即可拉取；商业版（企业支持 / SLSA 证明 / 零 CVE 承诺）需订阅。

---

## 5. 各语言最优 Dockerfile 模板

> 通用建议：所有 Dockerfile 顶部都加 `# syntax=docker/dockerfile:1.7`，以启用 heredoc、`COPY --link`、`--mount` 等新特性。

### 5.1 Go（静态编译）— 极致最小

```dockerfile
# syntax=docker/dockerfile:1.7
# =============================================
# Stage 1: Build
# =============================================
FROM golang:1.26-alpine AS builder

WORKDIR /app

# 先复制 go.mod（利用缓存）
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked \
    go mod download

COPY . .
# CGO_ENABLED=0 静态编译，不依赖任何 C 库
# -trimpath 去掉构建机路径（可复现 + 不泄露内部路径）
# -w -s 去除调试信息和符号表，体积最小
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags="-w -s" -o app .

# =============================================
# Stage 2: Distroless static（无 shell，~2 MiB 基础）
# =============================================
FROM gcr.io/distroless/static-debian13:nonroot AS runtime

# distroless 自带 CA 证书与时区数据；
# 若改用 scratch，则必须手动 COPY ca-certificates.crt
COPY --from=builder /app/app /app/

EXPOSE 8080
ENTRYPOINT ["/app"]
```

**产物对比：**
- 普通镜像（`golang:1.26`）：800 MB+
- 优化后（distroless static）：**~10 MB**
- 极致（scratch）：**~5–8 MB**

> **多架构构建技巧：** 在 FROM 里用 `--platform=$BUILDPLATFORM`，让编译阶段跑在构建机原生架构上，
> 由 Go 交叉编译出目标架构产物——避免 QEMU 模拟带来的数倍性能损失。
> 详见 [multistage-builds/Dockerfile](../multistage-builds/Dockerfile)。

### 5.2 Java（基于 Maven + Distroless）

```dockerfile
# syntax=docker/dockerfile:1.7
# =============================================
# Stage 1: Builder
# =============================================
FROM maven:3.9-eclipse-temurin-21 AS builder

WORKDIR /build

# 先复制 pom.xml，利用 Docker 缓存
COPY pom.xml .
RUN --mount=type=cache,target=/root/.m2,sharing=locked \
    mvn -B dependency:go-offline

COPY src ./src
RUN mvn -B package -DskipTests

# =============================================
# Stage 2: Runtime（Distroless，无 shell）
# =============================================
FROM gcr.io/distroless/java21-debian13:nonroot AS runtime

COPY --from=builder /build/target/*.jar /app/app.jar

WORKDIR /app
USER 65532:65532

ENTRYPOINT ["java", "-jar", "app.jar"]
```

**坑：**
- distroless 的 java 镜像**没有 JDK 工具**（无 `jshell`、无 `jcmd`）→ 线上排查 JVM 只能靠 JFR / JMX / 日志。
- 用了 `-agentlib:*`（JFR、async-profiler）时，agent 的 `.so` 不在镜像里 → 必须手动 COPY 进去。

### 5.3 Java（Chainguard，滚动更新 + 自动 CVE 修复）

```dockerfile
# syntax=docker/dockerfile:1.7
FROM cgr.dev/chainguard/maven:latest AS builder

WORKDIR /build
COPY pom.xml .
RUN mvn -B dependency:go-offline
COPY src ./src
RUN mvn -B package -DskipTests

FROM cgr.dev/chainguard/java17-runtime:latest AS runtime
COPY --from=builder /build/target/*.jar /app/app.jar
WORKDIR /app
USER 65532:65532
ENTRYPOINT ["java", "-jar", "app.jar"]
```

### 5.4 Node.js / Next.js（pnpm + Alpine）

```dockerfile
# syntax=docker/dockerfile:1.7
# =============================================
# Stage 1: Base — 只拉一次
# =============================================
FROM node:24-alpine AS base
RUN apk add --no-cache libc6-compat
RUN corepack enable && corepack prepare pnpm@latest --activate

# =============================================
# Stage 2: Deps — 缓存依赖层
# =============================================
FROM base AS deps
WORKDIR /app
COPY package.json pnpm-lock.yaml* ./
RUN --mount=type=cache,target=/pnpm/store \
    pnpm install --frozen-lockfile

# =============================================
# Stage 3: Builder
# =============================================
FROM base AS builder
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY . .
RUN pnpm build

# =============================================
# Stage 4: Runner — 最终生产镜像
# =============================================
FROM base AS runner
WORKDIR /app

RUN addgroup -S -g 1001 nodejs && \
    adduser -S -u 1001 nextjs

# Next.js standalone 模式：只复制必要文件
COPY --from=builder /app/next.config.mjs .*
COPY --from=builder /app/package.json ./
COPY --from=builder /app/.next/standalone ./
COPY --from=builder /app/.next/static ./.next/static
COPY --from=builder /app/public ./public

USER nextjs
EXPOSE 3000
ENV PORT=3000 NODE_ENV=production

CMD ["node", "server.js"]
```

> **想更小：** 把 Stage 4 换成 `gcr.dev/chainguard/node:latest` 或
> `gcr.io/distroless/nodejs24-debian13:nonroot`（后者需把 standalone 产物放到
> 与构建阶段同 glibc 大版本的 Debian 上编译，否则 native module 会 SIGSEGV）。

### 5.5 Python（多阶段 + 极简 Runtime）

```dockerfile
# syntax=docker/dockerfile:1.7
# =============================================
# Stage 1: Builder
# =============================================
FROM python:3.13-slim AS builder

WORKDIR /app

# 利用缓存：先装依赖
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --no-cache-dir -r requirements.txt

COPY . .
RUN pip install --no-cache-dir --no-deps .

# =============================================
# Stage 2: Runtime（Debian slim，无编译工具）
# =============================================
FROM python:3.13-slim AS runtime

WORKDIR /app

# 只复制 Python 运行时和已安装的包
COPY --from=builder /usr/local/lib/python3.13/site-packages /usr/local/lib/python3.13/site-packages
COPY --from=builder /usr/local/bin /usr/local/bin
COPY . .

# 非 root 运行
USER 65534:65534

CMD ["python", "app.py"]
```

> **如果追求更小：** 用 `FROM cgr.dev/chainguard/python:latest` 替代 python:slim，
> 体积更小且 CVE 自动修复。
> 用 distroless 的 `python3-debian13` 时注意：**镜像里没有 pip**，必须在构建阶段
> 把 wheel 全部装好再把 site-packages 拷过去。

---

## 6. Docker Buildx — 进阶工具链

Docker Buildx 是 Docker 19.03+ 内置的构建插件，基于 BuildKit 引擎，**解锁了普通 `docker build` 没有的所有高级特性**。

### 6.1 Buildx 核心能力

| 能力           | 说明                                       | 最低版本 |
| ------------ | ---------------------------------------- | ------- |
| **多架构构建**   | 单次构建生成 amd64、arm64、ppc64le 等多平台镜像     | BuildKit 0.8+ |
| **并行构建**    | 自动并行执行不相关的构建阶段                      | BuildKit 0.8+ |
| **缓存挂载**    | `RUN --mount=type=cache` 加速依赖下载（apt/pip/maven） | BuildKit 0.11+（Docker 23+） |
| **远程缓存**    | `--cache-from` / `--cache-to` 复用上一次构建缓存   | BuildKit 0.10+ |
| **Secrets**   | `--mount=type=secret` 安全注入 npm token 等密钥   | BuildKit 0.10+ |
| **`COPY --link`** | 独立层 + 真正增量构建，跳过无用层重建            | BuildKit 0.14+（Docker 25+） |
| **SBOM / Provenance** | `--sbom` / `--provenance` 生成构建证明        | BuildKit 0.11+ |

### 6.2 创建多架构构建器

```bash
# 创建支持多架构的 builder 实例（默认 docker driver 无法真正多架构）
docker buildx create --name multi-builder --driver docker-container --use

# 初始化并验证
docker buildx inspect multi-builder --bootstrap
```

> **Driver 说明：**
> - `docker-container`：**默认推荐**。独立容器跑 BuildKit，支持多架构、缓存挂载、secret 等全部特性。
> - `docker`：直接用 daemon 内置的 BuildKit，**不支持真正的多架构构建**（除非 daemon 开了 containerd image store）。
> - `remote`：连远端/云端 builder，适合大规模 CI。

### 6.3 多架构构建 + 推送

```bash
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --tag your-registry.com/yourapp:latest \
  --push \
  .
```

这会在一次命令中同时为 x86 和 ARM 架构构建，并推送到镜像仓库。

### 6.4 利用远程缓存加速 CI

```bash
docker buildx build \
  --platform linux/amd64 \
  --cache-from type=registry,ref=your-registry.com/yourapp:build-cache \
  --cache-to type=registry,ref=your-registry.com/yourapp:build-cache,mode=max \
  --tag your-registry.com/yourapp:latest \
  --push \
  .
```

| 参数                        | 作用                         |
| ------------------------- | -------------------------- |
| `--cache-from`             | 从上次推送的缓存镜像拉取层            |
| `--cache-to=type=registry` | 构建完成后将新缓存推送回仓库           |
| `mode=max`                | 缓存所有层（默认只缓存"最后一次被使用"的层）  |
| `type=gha`                | 用 GitHub Actions 缓存（无需外部 registry） |

### 6.5 GitHub Actions 中使用 Buildx

```yaml
- name: Set up Docker Buildx
  uses: docker/setup-buildx-action@v3

- name: Login
  uses: docker/login-action@v3
  with:
    registry: your-registry.com
    username: ${{ secrets.REGISTRY_USER }}
    password: ${{ secrets.REGISTRY_TOKEN }}

- name: Build and push
  uses: docker/build-push-action@v6
  with:
    platforms: linux/amd64,linux/arm64
    cache-from: type=gha
    cache-to: type=gha,mode=max
    provenance: mode=max
    sbom: true
    push: true
    tags: your-registry.com/yourapp:latest
```

### 6.6 BuildKit 缓存挂载（Cache Mounts）— 加速依赖安装

BuildKit 支持在 RUN 指令中挂载持久缓存，避免每次构建都重新下载依赖：

```dockerfile
# Maven 缓存
RUN --mount=type=cache,target=/root/.m2,sharing=locked \
    mvn -B dependency:go-offline

# apt 缓存
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y curl && rm -rf /var/lib/apt/lists/*

# pip 缓存
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install -r requirements.txt

# Go 模块 + 编译缓存
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked \
    --mount=type=cache,target=/root/.cache/go-build,sharing=locked \
    go build -o /out/app .
```

> **注意：** 这些缓存**不进入镜像层**，只存在于构建时的临时存储中，镜像本身不会变大，且构建速度大幅提升。
> `sharing=locked` 保证并发构建不会互相写坏缓存。

### 6.7 Secret Mount — 不把密钥写进镜像层

```dockerfile
# syntax=docker/dockerfile:1.7
RUN --mount=type=secret,id=npmrc,target=/root/.npmrc \
    npm ci
```

```bash
docker buildx build --secret id=npmrc,src=$HOME/.npmrc -t app .
```

> 相比 `ARG NPM_TOKEN=` + `ENV`，secret mount **不会**留在镜像层里——
> 用 `docker history` 看不到，也不用担心推上去泄露。

### 6.8 `COPY --link`：真正的增量构建

普通构建中，即使只改了一行代码，依赖层也可能被连带重建。
`COPY --link` 让拷贝层变成**独立层**，只重建真正变化的部分：

```dockerfile
# syntax=docker/dockerfile:1.7
COPY --link --from=builder /out/app /app
```

配合 `.dockerignore` 使用效果最佳。

### 6.9 本地排查构建问题

```bash
# 看每个构建步骤耗时
docker buildx build --progress=plain .

# 看缓存占用
docker buildx du --verbose

# 只做校验，不真的构建（检查 Dockerfile 是否健康）
docker buildx build --call=check .
```

---

## 7. 供应链安全：签名、SBOM、Provenance

最小镜像的另一半是**可验证**。基础镜像被投毒 / 基础镜像 CVE 没修，是比体积更大的风险。

| 手段 | 做什么 | 怎么用 |
| --- | --- | --- |
| **Digest 锁定** | 镜像内容不可变，tag 可被重新指向 | `FROM img@sha256:...` |
| **cosign 验签** | 验证镜像签名与来源 | `cosign verify <img> --certificate-identity ...` |
| **SBOM** | 列出镜像里所有包与版本 | `--sbom=true` 或 `trivy image --format cyclonedx` |
| **Provenance** | 记录镜像**怎么构建**出来的（构建器、源码、参数） | `--provenance=mode=max` |
| **CVE 扫描** | 找已知漏洞 | `docker scout cves` / `trivy image` / `grype` |

```bash
# 生成 SBOM + provenance 并一起推上去
docker buildx build \
  --sbom=true --provenance=mode=max \
  --metadata-file build-metadata.json \
  -t your-registry.com/yourapp:v1 --push .

# 拉取后验证签名（distroless 使用 keyless 签名）
cosign verify gcr.io/distroless/static-debian13:nonroot \
  --certificate-oidc-issuer https://accounts.google.com \
  --certificate-identity keyless@distroless.iam.gserviceaccount.com
```

> **Base image 也要扫。** 用 `trivy image` / `docker scout cves` 在 CI 里卡住高危漏洞，
> 而不是靠"定期 rebuild"这种人工动作。

---

## 8. 全面优化检查清单

### 8.1 Dockerfile 自检

- [ ] 顶部有 `# syntax=docker/dockerfile:1.7`
- [ ] 多阶段构建？最后一个阶段没有编译器/构建工具
- [ ] 基础镜像是最小镜像（scratch / distroless / alpine / chainguard）而非 ubuntu/debian
- [ ] distroless / chainguard 标签**显式写全**（`-debian13:nonroot`），不用裸 `latest`
- [ ] 构建阶段与运行阶段的 **glibc 大版本一致**（`bookworm` ↔ `-debian12`，`trixie` ↔ `-debian13`）
- [ ] `.dockerignore` 已配置，排除 `node_modules`、`target`、`.git` 等
- [ ] 依赖层（`COPY package.json` / `COPY pom.xml`）在源码层之前
- [ ] `RUN` 指令已合并（减少层数），**删除操作和安装操作在同一条 RUN 里**
- [ ] 使用 `--no-install-recommends`（apt）避免安装不需要的推荐包
- [ ] `apt-get clean` 和 `rm -rf /var/lib/apt/lists/*` 已在同一 RUN 中
- [ ] 应用以非 root 用户运行（`USER`），scratch 用数字 UID（`65532:65532`）
- [ ] 使用 `EXPOSE` 声明端口
- [ ] `ENTRYPOINT` 使用 exec 格式 `["cmd", "arg"]` 而非 shell 格式
- [ ] 需要 HTTPS 时确认 CA 证书存在（distroless 自带；scratch 必须手动 COPY）
- [ ] 没有把密钥写进 `ARG`/`ENV`，改用 `--mount=type=secret`
- [ ] 生产镜像用 `HEALTHCHECK` 或依赖编排层探针

### 8.2 镜像体积自检

```bash
# 查看镜像各层大小
docker history your-image:tag

# 查看最终镜像大小
docker images your-image:tag

# 扫描 CVE
docker scout cves your-image:tag
trivy image your-image:tag

# 生成 SBOM
trivy image --format cyclonedx your-image:tag > sbom.json
```

### 8.3 CI/CD 自检

- [ ] Buildx builder 已配置（`--driver docker-container`）
- [ ] 已配置多架构（amd64 + arm64）
- [ ] 缓存策略（`--cache-from` / `--cache-to`）已启用（`mode=max`）
- [ ] 使用 `docker/build-push-action` v6+ 的 GitHub Actions
- [ ] 推送时带 `--sbom=true --provenance=mode=max`
- [ ] 生产镜像按 digest 部署，标签只用于开发

---

## 9. 技术选型决策树

```
你的语言 / 运行时？
│
├─ Go / Rust（可静态链接）
│   └─ ▶ FROM scratch（0 KB）
│        或 gcr.io/distroless/static-debian13:nonroot（推荐，自带 CA/tz）
│
├─ Java（需要 JRE）
│   ├─ 追求极致安全 + 无 shell
│   │   └─ ▶ gcr.io/distroless/java21-debian13:nonroot
│   │          或 cgr.dev/chainguard/java17-runtime（按 digest 锁定）
│   └─ 需要 shell / 调试
│       └─ ▶ eclipse-temurin:21-jre-alpine
│
├─ Node.js / Python（需要 Runtime）
│   ├─ 追求最小
│   │   └─ ▶ cgr.dev/chainguard/{python,node}:latest
│   │          或 gcr.io/distroless/{python3,nodejs24}-debian13:nonroot
│   └─ 需要 shell（调试 / 脚本）
│       └─ ▶ node:24-alpine / python:3.13-slim
│
└─ 需要完整 OS / apt
    └─ ▶ debian:13-slim（仅构建阶段 / 本地开发，不推荐生产）
```

**三条决策原则：**
1. **能静态链接就 scratch，能无 shell 就 distroless，需要 shell 才 alpine。**
2. **需要 glibc 兼容（原生扩展 / C++）就别用 alpine。**
3. **所有生产镜像：显式 tag + nonroot + digest 锁定 + 验签。**

---

## 10. 参考链接

| 资源                                | 说明             |
| --------------------------------- | -------------- |
| [Docker Buildx 官方文档](https://docs.docker.com/build/buildx/) | Buildx 完整指南    |
| [BuildKit 缓存文档](https://docs.docker.com/build/cache/) | 层缓存 + 远程缓存机制  |
| [Dockerfile 最佳实践](https://docs.docker.com/develop/develop-images/dockerfile_best-practices/) | 官方 Dockerfile 规范 |
| [Multi-stage Builds 官方文档](https://docs.docker.com/build/building/multi-stage/) | Docker 官方多阶段构建指南 |
| [Google Distroless](https://github.com/GoogleContainerTools/distroless) | 官方仓库 + 各语言镜像 |
| [Chainguard Images](https://github.com/chainguard-images) | Wolfi 系镜像，CVE 修复最快 |
| [Sigstore / cosign](https://docs.sigstore.dev/cosign/verify/) | 镜像验签 |

**本仓库相关文档：**

| 文档 | 内容 |
| --- | --- |
| [multistage-builds/distroless.md](../multistage-builds/distroless.md) | distroless 镜像家族、EOL 时间表、glibc 匹配、cosign 验证 |
| [multistage-builds/multi-stage.md](../multistage-builds/multi-stage.md) | 多阶段构建通用模式 |
| [multistage-builds/Dockerfile](../multistage-builds/Dockerfile) | 可直接使用的多阶段 Dockerfile 实例（Go + buildx 交叉编译） |
| [multistage-builds/multistage-build-analysis.md](../multistage-builds/multistage-build-analysis.md) | 实测：588 MB → 47.7 MB 的优化分析 |
| [multistage-builds/multi-stage-summary.md](../multistage-builds/multi-stage-summary.md) | 优化点速查表 |
| [docs/Docker-prune.md](Docker-prune.md) | 镜像 / 构建缓存清理 |
