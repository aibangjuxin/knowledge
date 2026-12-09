# 零基础概念地图 —— 开始读 distroless 之前必须先懂的 11 件事

> **一句话结论**：如果你从没接触过容器镜像，**不要从「什么是 distroless」开始**——
> 先建立三个心智模型（镜像怎么叠 / tag 与 digest 的区别 / 构建期与运行期的分界），
> 再认 8 个名词，最后用 3 个 5 分钟的实验把模型变成手感。
> **这套前置内容在别处没有，需要单独一篇。**

阅读顺序建议：**本文 → [01-what-is-distroless.md](01-what-is-distroless.md) → [02-internal-image-catalogue.md](02-internal-image-catalogue.md) → 按兴趣选 03–06**。

---

## 0. 一张全局图（先看全局，再看细节）

```
                         ┌─────────────────────────────────────────┐
                         │  Registry（镜像仓库）                   │
                         │    里面存的是「manifest + blob」         │
                         │                                         │
   ① 你写 Dockerfile     │   tag: static-debian13:nonroot          │
      ───────────────▶   │        │（指针，可以被改）              │
                         │        ▼                               │
                         │   digest: sha256:8ce6dd87...           │
                         │        │（内容身份，永不变）             │
                         │        ▼                               │
                         │   ┌──────────────────────────┐         │
                         │   │ image index（多架构清单） │         │
                         │   │  ├─ amd64 → manifest     │         │
                         │   │  ├─ arm64 → manifest     │         │
                         │   │  └─ s390x → manifest     │         │
                         │   └───────────┬──────────────┘         │
                         │               ▼                        │
                         │   ┌──────────────────────────┐         │
                         │   │ manifest                 │         │
                         │   │  ├─ config（Env/User/…） │         │
                         │   │  └─ layer1, layer2, …    │         │
                         │   └──────────────────────────┘         │
                         └─────────────────────────────────────────┘
                                          │
   ② 容器运行时把层叠起来  ◀────────────────┘
        第 0 层（最底）
        第 1 层  覆盖第 0 层
        …
        最上面一层

   ③ 最终效果 = 一个「只读根文件系统」+「一份配置」
```

**读这张图只需要理解三句话**：
1. **镜像 = 一摞只读的层（tar.gz）+ 一份配置**；
2. **tag 是可以改的指针，digest 是内容本身的身份**；
3. **容器运行时把层按顺序叠起来，得到一个可读写的根文件系统**。

---

## 1. 三个心智模型

### 模型一：镜像 = 一摞层 + 一份配置

| 概念 | 一句话 | 类比 |
|---|---|---|
| **layer（层）** | 一个 `tar.gz`，解开来是一棵**完整的**目录树 | 一张「全量照片」，不是「增量补丁」 |
| **config** | 一份 JSON：`User` / `Env` / `Entrypoint` / `Cmd` / `WorkingDir` / `Labels` | 影集的「播放设置」 |
| **manifest** | 列出「config 的 digest」+「每个层的 digest」的清单 | 目录页 |
| **image** | manifest + config + 那些层的内容 | 一本完整的书 |

> **初学者最容易错的一点**：层**不是** diff 补丁。
> 每一层解压后都是**一棵完整的目录树**；上层把同路径文件**盖住**下层，但**下层的文件还在镜像里**。
> 这直接决定了为什么「在 Dockerfile 里先删再删」没用（要同一条 `RUN`），
> 以及为什么「删掉的东西仍然算在体积里」。

### 模型二：tag 是名字，digest 是身份证

```
gcr.io/distroless/static-debian13:nonroot
└────────┬────────────┘ └──────┬─────┘
     仓库名（哪台服务器）      tag（可改的指针）

crane digest gcr.io/distroless/static-debian13:nonroot
→ sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5   ← index 的身份
```

| | tag | digest |
|---|---|---|
| 稳定性 | **可变**（可能被重新指向别处） | **不可变**（内容变了必然变） |
| 人类可读 | ✅ | ❌（一串 hash） |
| 适合做什么 | 「人看的指针」「latest」 | **部署引用、回滚判定、签名、准入** |
| 常见错误 | 部署时写 `image: repo:latest` | —— |

> **一句话记住**：**部署永远写 digest，tag 只用来给人看。**
> 这条纪律贯穿本目录 05、06 两篇。

### 模型三：构建期 vs 运行期

```dockerfile
FROM golang:1.22 AS build          ← ① 构建期：有完整工具链
RUN go build -o /out/app ./...
                                        构建期的东西：编译器、源码、依赖缓存
                                        ↑ 这些【不】进最终镜像

FROM gcr.io/distroless/static-debian13:nonroot   ← ② 运行期：只有你需要的
COPY --from=build /out/app /app       ← 只搬「成品」
ENTRYPOINT ["/app"]
```

| | 构建期（build stage） | 运行期（runtime stage） |
|---|---|---|
| 装了什么 | 编译器、源码、headers、缓存 | **只有成品 + 运行时依赖** |
| 有没有 shell | 有 | **distroless 里没有** |
| 有没有包管理器 | 有 | **没有** |
| 进不进最终镜像 | **不进** | 进 |

> **这是 distroless 的全部意义所在**：把「运行期需要的东西」在**构建期**就定死，
> 运行期就再也不能改。收益是攻击面小、扫描干净；代价是运行期啥也干不了。

---

## 2. 必须认识的 8 个名词

| # | 名词 | 一句话 | 在 distroless 里的样子 |
|---|---|---|---|
| 1 | **image** | 一个可运行的模板 | `gcr.io/distroless/static-debian13` |
| 2 | **layer** | 一个 tar.gz 目录树 | distroless 里 **13 层**（实测 static-debian13:nonroot-amd64） |
| 3 | **manifest** | 「config + 各层」的清单 | `application/vnd.oci.image.manifest.v1+json` |
| 4 | **image index** | 多架构清单（选平台的入口） | `application/vnd.oci.image.index.v1+json` |
| 5 | **config** | 镜像的「运行设置」 | `User=65532` · `Env=[PATH=…, SSL_CERT_FILE=…]` |
| 6 | **registry** | 存镜像的服务器 | `gcr.io` / Artifact Registry / 内网 registry |
| 7 | **tag** | 可改的指针 | `nonroot` / `debug` / `latest` |
| 8 | **digest** | 内容身份 | `sha256:8ce6dd87…` |

### 2.1 三个容易被绕晕的名词：manifest / index / config

```
crane manifest gcr.io/distroless/static-debian13:nonroot
```

实测输出（2026-12）：

```
mediaType = application/vnd.oci.image.index.v1+json
  linux amd64  sha256:89e00a7e78df216b...
  linux arm64 v8  sha256:1bc76f0b74a48a40...
  linux arm v7  sha256:ac284a84804c7216...
  linux s390x  sha256:28b14495190ac133...
```

→ 你拉 `:nonroot` 拿到的是 **index**；节点是 arm64 时，运行时自动挑 arm64 那条。
再往里一层，单架构的 manifest：

```
mediaType = application/vnd.oci.image.manifest.v1+json
config    = sha256:8f5251a103b7492d...
layers    = 13
   application/vnd.oci.image.layer.v1.tar+gzip 124560 sha256:47022ed985f7...
   application/vnd.oci.image.layer.v1.tar+gzip 12675  sha256:c172f21841df...
   ...
   application/vnd.oci.image.layer.v1.tar+gzip 142002 sha256:ec1b04bf2eb2...
```

> **三层结构**：`tag → index → manifest → (config + layers)`。
> **digest 有两种**：index 的 digest 和 manifest 的 digest，**别混**。

---

## 3. distroless 专属的 3 件事

读完上面 8 个名词，你已经能读懂任何镜像了。但要理解 distroless，还差 3 个**具体**的东西：

### 3.1 glibc —— 「C 程序靠什么跑」

你写的 Go/C/Python 程序最终要调用系统库。Linux 上绝大多数发行版用 **glibc**。
distroless 的 `static` 变体**不带 glibc**（给纯静态的 Go 程序用），
`base` 及以上**带 glibc**。

> **由此得出一条铁律**：**动态链接的程序，运行时镜像的 glibc 版本必须 ≥ 编译时的版本**。
> 在 `debian:12`（glibc 2.36）编译、跑在 `-debian13`（glibc 2.38）→ **能跑**（向前兼容）；
> 反过来 → `error while loading shared libraries: libc.so.6` → **起不来**。

### 3.2 CA 证书 —— 「HTTPS 为什么能成功」

任何 HTTPS/TLS 调用都要一个**信任根集合**（CA 证书）。
distroless 里它在 `etc/ssl/certs/ca-certificates.crt`，并且镜像的 `Env` 里专门设了
`SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt` 告诉程序去哪找。

> **少了它**：所有 HTTPS 请求报「证书验证失败」。
> **企业内部**：还要把**内部 CA** 加进去——这必须在**构建期**做（运行期没法改）。

### 3.3 PID 1 —— 「谁负责收信号」

容器里的第一个进程是 **PID 1**，它有特殊待遇也有一堆坑：
**默认不会把 SIGTERM 转给子进程**，也**不会执行默认的信号处理**（比如忽略 SIGTERM）。

K8s 停容器时发的就是 **SIGTERM**，等超时后 SIGKILL。
所以：**如果你的主进程不处理 SIGTERM，Pod 每次滚动更新都会被强杀 → 数据可能没落盘**。

> nginx master 自己会处理 SIGTERM（可以直接当 PID 1）；
> squid 不会 → **必须用一个静态编译的 wrapper 来转发信号**（见 [06-operations-without-shell.md](06-operations-without-shell.md) §3）。

---

## 4. 三个 5 分钟实验（只靠 `crane`，**不需要 docker daemon**）

> 前置：装一个 `crane`（`brew install crane`）。
> 它直接对着 registry 的 HTTP API 干活，不碰本地 docker、不需要登录凭据就能读公开镜像。

### 实验 1：亲眼看看 distroless 里到底有什么（**最重要**）

```bash
crane export gcr.io/distroless/static-debian13:nonroot-amd64 - | tar -tzf - | sed 's|^\./||' > /tmp/files.txt
wc -l < /tmp/files.txt
```

实测输出：

```
1395
```

按顶层目录统计：

```
1331 usr      ← 其中 1322 个是 usr/share/zoneinfo（时区数据）
  25 var
  25 etc
   2 home      ← home/nonroot
   1 tmp
```

**「除了时区数据，什么都没有」**——这就是 distroless 的全部内容。
再看关键路径：

```bash
grep -E 'etc/ssl|etc/passwd|zoneinfo|^tmp' /tmp/files.txt
```

实测：

```
etc/ssl/certs/ca-certificates.crt     ← CA 证书在
etc/passwd                             ← 用户表在
etc/group
etc/nsswitch.conf
etc/debian_version
etc/dpkg/origins/debian
etc/services  etc/protocols  etc/host.conf  etc/issue
usr/lib/os-release                    ← 「我是 Debian 13」
usr/share/zoneinfo/Asia/Shanghai      ← 时区数据
tmp                                    ← 可写的临时目录
home/nonroot
var/lib/dpkg/status.d/ca-certificates ← ★ dpkg 状态（Debian 13 是 status.d/ 目录形式）
var/lib/dpkg/status.d/media-types
var/lib/dpkg/status.d/netbase
var/lib/dpkg/status.d/tzdata
```

再确认「真的没有 shell」：

```bash
grep -E '/(sh|bash|dash|busybox|apt)([./]|$)' /tmp/files.txt
```

**输出为空** —— 没有任何 shell、包管理器、甚至没有 `dpkg` 这个程序本身。
**但 `var/lib/dpkg/status.d/` 还在** —— 这是**元数据**，让扫描器知道「这个镜像装了哪些 Debian 包」。

> **对比一下**（同样是实测）：
> `debian:12-slim` 有 **4226** 个文件，distroless static 只有 **1395** 个。

### 实验 2：读懂 config 和 manifest

```bash
crane config gcr.io/distroless/static-debian13:nonroot | jq '.config | {User, Entrypoint, Env, WorkingDir}'
```

实测：

```json
{
  "User": "65532",
  "Entrypoint": null,
  "Env": [
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"
  ],
  "WorkingDir": "/home/nonroot"
}
```

逐条读懂：

| 字段 | 含义 | 初学者要注意 |
|---|---|---|
| `User=65532` | 默认以 nonroot 身份运行 | K8s 里配 `runAsNonRoot: true` 就不会因为这个报错 |
| `Entrypoint=null` | **没有默认启动命令** | 所以你的应用**必须**自己指定 `ENTRYPOINT`/`CMD` |
| `Env[0] PATH` | 可执行文件搜索路径 | distroless 里**没有 `/bin/sh`**，所以 PATH 里有没有 sh 都一样 |
| `Env[1] SSL_CERT_FILE` | 告诉程序 CA 证书在哪 | 这是很多「HTTPS 报证书错」问题的答案 |
| `WorkingDir=/home/nonroot` | 默认工作目录 | 这个目录存在 |

### 实验 3：亲手感受「tag 会漂、digest 不会」

```bash
# 同一个 tag，多拉几次，看 digest 稳不稳
crane digest gcr.io/distroless/static-debian13:nonroot
# → sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5

# 单架构的 digest 是另一个值，别混
crane digest gcr.io/distroless/static-debian13:nonroot-amd64
# → sha256:89e00a7e78df216bcbf495e7f43135f03ddbd3e98024a4104731872d6c8cf3c6
```

**这两个值不一样** —— 因为一个是 index 的身份，一个是其中 amd64 那份 manifest 的身份。
**这是初学者最常踩的「digest 对不上」的原因**。

> **再进一步**：过几天上游重建了镜像，`crane digest <同一个 tag>` **可能就变了**，
> 而你之前记下来的那个 digest **永远指向那个具体的内容**。
> 这就是为什么部署要写 digest。

---

## 5. 自测：答得出这 10 题，就可以去读 01 了

| # | 问题 | 答案要点 |
|---|---|---|
| 1 | 镜像到底是什么？ | 一摞只读的层（tar.gz）+ 一份 config（User/Env/Entrypoint） |
| 2 | 层是 diff 补丁吗？ | **不是**，每层都是完整目录树；上层覆盖下层 |
| 3 | `tag` 和 `digest` 的区别？ | tag 可改的指针；digest 内容身份，不可变 |
| 4 | 部署该用哪个？ | **digest** |
| 5 | 什么是 image index？ | 多架构清单；一个 tag 指向它，里面每条对应一个平台 |
| 6 | 为什么拉同一个 tag，不同节点拿到不同字节？ | 因为 index 里按平台选了不同的 manifest |
| 7 | 构建期装的东西会进最终镜像吗？ | **不会**（多阶段构建的意义） |
| 8 | distroless 里最少了什么？ | shell、包管理器（apt/apk）、busybox、`dpkg` 程序本体、curl/wget |
| 9 | 为什么「没有 dpkg 数据库」是好事？ | 扫描器没有「OS package」这个维度可报 → CVE 噪声归零 |
| 10 | 为什么 build image 的 glibc 不能比 runtime 旧？ | 动态链接程序要用的符号可能不存在 → 起不来 |

---

## 6. 常见误解 Top 8

| # | 误解 | 真相 |
|---|---|---|
| 1 | 「distroless = 没有操作系统」 | ❌ 有内核 ABI、libc、CA、时区。缺的只是**发行版里那些程序** |
| 2 | 「distroless = alpine」 | ❌ alpine 用 **musl** libc；distroless 用 **glibc**（与 Debian 同源）。Python 的 C 扩展 wheel 在 alpine 上经常要重编 |
| 3 | 「distroless = Debian 删掉一些包」 | ❌ 它是**按 Debian 官方 `.deb` 重新组装**的，内容与 Debian 对应版本**逐字一致** |
| 4 | 「越小越好，都用 static」 | ❌ `static` **不带 glibc**，普通 C/C++/Python 程序跑不了；绝大多数场景用 `base` |
| 5 | 「用 distroless 就不用管 CVE 了」 | ❌ 你的**应用依赖**的 CVE 还在。distroless 只消掉「发行版包」这一维度的噪声 |
| 6 | 「镜像小就安全了」 | ❌ 小是**结果**不是**保证**。真正的保证是「里面只有你明确列出来的东西」 |
| 7 | 「没有 shell 就没法运维」 | ❌ 有 `kubectl debug`（ephemeral container）、独立调试 Pod、crane 静态分析 |
| 8 | 「`FROM scratch` 比 distroless 更极致」 | ⚠️ scratch 的 CVE 维度**确实归零**，但你得自己解决 PID 1、信号转发、CA、时区、`/etc/passwd`……**distroless 是这些麻烦的现成解** |

---

## 7. 学完之后，去哪

| 你的目标 | 接着读 |
|---|---|
| 想搞懂「为什么用 distroless」 | [01-what-is-distroless.md](01-what-is-distroless.md) |
| 想盘清内部那堆 `distroless-*` 到底是什么 | [02-internal-image-catalogue.md](02-internal-image-catalogue.md) |
| 想自己复刻一条上游级发布流水线 | [03-upstream-build-and-release.md](03-upstream-build-and-release.md) |
| 想把 distroless 接进 CNB / buildpacks | [04-distroless-with-buildpacks.md](04-distroless-with-buildpacks.md) |
| 想让 GitHub 分支一提交就自动重建镜像 | [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md) |
| 要把 distroless 镜像真的投到生产 | [06-operations-without-shell.md](06-operations-without-shell.md) |

> **再往后**：本仓库的英文基础篇 [../../cloud/docker/multistage-builds/distroless.md](../../cloud/docker/multistage-builds/distroless.md)
> 讲得更细（体积对比、每种语言的 Dockerfile 写法、常见坑）；本目录讲的是**企业视角**。
