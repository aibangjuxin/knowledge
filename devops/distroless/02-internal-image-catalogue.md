# 企业内部 `distroless-*` 镜像家族目录学 —— 它们从哪来、怎么维护

> **一句话结论**：企业内部那套 `distroless-*` **不是** Google 上游那套 `gcr.io/distroless/*` 的镜像搬家，
> 而是**三类东西混在同一个命名空间里**：
> ① **上游直用**（static/base/cc/python3/node —— 内容和上游逐字一致）、
> ② **上游底座 + 自建内容**（nginx/squid —— 底座是 distroless，里面装的是自己的东西）、
> ③ **纯自建或第三方底座**（azul-jre / dotnet-* —— 上游 distroless 根本没有这些）。
> **把它们混在一起是最大的隐患**：名字长得一样，维护方式、升级节奏、漏洞来源完全不同。

配套阅读：[01-what-is-distroless.md](01-what-is-distroless.md)（概念）·
[03-upstream-build-and-release.md](03-upstream-build-and-release.md)（上游机制）·
[05-enterprise-ci-automation.md](05-enterprise-ci-automation.md)（自动化流水线）

---

## 0. 先做一件事：把清单变成「可核实的清单」

内部目录里看到的东西，只是一个**名字**。名字不承载信息，**digest 才承载信息**。
在讨论「怎么维护」之前，先把每个镜像的真实身份打出来：

```bash
# 1) 列出内网 registry 里 distroless 前缀的所有镜像与 tag
crane ls <internal-registry>/<repo> | grep -i distroless

# 2) 对每个候选镜像，拿到 digest + config（看它到底有没有 shell / dpkg 状态）
crane manifest <internal-registry>/<repo>/distroless-nginx:1.0 | jq '.config.digest'
crane config <internal-registry>/<repo>/distroless-nginx:1.0 \
  | jq '{user:.config.User, entrypoint:.config.Entrypoint, cmd:.config.Cmd,
         env:.config.Env, labels:.config.Labels}'

# 3) 看镜像里到底有什么文件（判断是不是 distroless 底座 / 是不是 scratch 路线）
crane export <internal-registry>/<repo>/distroless-nginx:1.0 - | tar -t | head -60

# 4) 有 dpkg 状态吗？有 shell 吗？
#    ★ Debian 13 是 status.d/ 目录形式，不是老式的单个 status 文件
crane export <internal-registry>/<repo>/distroless-nginx:1.0 - \
  | tar -t | grep -E 'var/lib/dpkg|bin/(sh|bash)$|usr/bin/apt' | head
```

**判据表**（照着这三问就能分类）：

| 观察到的现象 | 结论 |
|---|---|
| 有 `var/lib/dpkg/status.d/` + **没有** `usr/bin/dpkg` + **没有** `bin/sh` | **distroless 底座**（Debian 包组装而成） |
| 有 `var/lib/dpkg/status.d/` + **有** `bin/sh` | **debian-slim / debian 减配**（不是 distroless） |
| **没有** dpkg 状态、没有 shell、只有若干二进制 | `FROM scratch` 路线 |
| 有 dpkg 状态 + 有 shell + 有 `usr/bin/apt` | 完整发行版镜像 |

> ⚠️ **Debian 13 的 dpkg 状态是 `var/lib/dpkg/status.d/` 目录形式**（每个包一个文件 + .md5sums），
> 不是老式的单个 `var/lib/dpkg/status` 文件。判读时别找错地方。

> **这一步不能省**。名字叫 `distroless-nginx` 的镜像，
> 可能底层是 distroless，也可能是 debian-slim + 删了几十个包——**两者的升级节奏完全不同**。

---

## 1. 内部家族的三类来源

### 1.1 ① 上游直用（`static` / `base` / `cc` / `python3` / `node22` / `node24`）

| 特征 | 说明 |
|---|---|
| 内容 | 与 `gcr.io/distroless/<同名>-debian13:<变体>` **逐字一致**（同一个 manifest digest） |
| 为什么在内部 | ① 内网/离线环境拉不到 `gcr.io`；② 需要保证供应链签名可控；③ 需要固定 digest 防漂移 |
| 怎么来的 | **mirror**（`crane copy` 保 digest 搬运），不是自己 build |
| 维护方式 | **上游驱动**——上游发新 Debian 包快照 → 上游重建 → 内部同步。内部**不参与构建** |
| 风险 | 上游 tag 一旦 deprecated 就**永久冻结**（见 [01-what-is-distroless.md](01-what-is-distroless.md) §5.4） |

> **判断一个镜像是不是「上游直用」的最快方法**：比 digest。

```bash
crane digest gcr.io/distroless/static-debian13:nonroot
crane digest <internal-registry>/<repo>/distroless-static:nonroot
# 两个 digest 相同 → 就是上游直用
```

### 1.2 ② 上游底座 + 自建内容（`nginx` / `squid`）—— **基础设施团队真正关心的那一类**

这是**最需要自建、也最值得自建**的一类。理由：

| 为什么不能直接用上游 | 说明 |
|---|---|
| 上游 distroless **没有 nginx / squid 镜像** | 它只做「语言运行时 + glibc + CA」的通用底座 |
| nginx/squid 需要**特定版本的模块** | `nginx-module-*`、`squid` 的 `ssl_crtd`、`logformat` 等都要编译期决定 |
| 需要**内部 CA、配置模板、启动包装** | 这些是内部资产，不能等上游 |
| 需要**非 root 运行 + 固定 UID/GID** | squid 默认 uid 是 3128，nginx 常跑 101；要在镜像里写死 |

这类镜像的**正确造法**（详见 §4）：

```
distroless 底座（cc 或 base）
  + 目标服务的二进制与其 .so 依赖（从 build stage 搬）
  + 配置文件模板（ConfigMap 挂载或环境变量注入）
  + 一个静态编译的启动 wrapper（负责 PID 1 语义、信号转发、健康检查）
  + 非 root 用户条目（uid/gid 写死）
  + 内部 CA 证书
```

> **和 `FROM scratch` 路线的区别**：distroless 底座**保留 dpkg 状态**，
> 所以「OS package」这一维度的扫描结果**不为零**。
> 换来的是**可维护性**：CVE 来了可以只换底座、只升级某个 Debian 包，
> 而不是重新手工拼一遍整个 rootfs。
> 什么时候选 scratch、什么时候选 distroless 底座，见 §5。

### 1.3 ③ 纯自建 / 第三方底座（`azul-jre1X` / `azul-jre2*` / `dotnet-runtime*` / `dotnet-aspnet*`）

**先说清楚一件事：Google 上游 distroless 没有这些镜像。**

| 名字 | 上游有没有 | 说明 |
|---|---|---|
| `azul-jre11` / `azul-jre21` | ❌ | **Azul Zulu** 是第三方 JVM 发行版；上游 distroless 只提供 **Debian 打包的 OpenJDK**（`java17`/`java21`/`java25`） |
| `dotnet-runtime` / `dotnet-aspnet` | ❌ | .NET 运行时来自 **Microsoft**（`mcr.microsoft.com/dotnet/*`），上游 distroless 不提供 |
| `node22` / `node24` | ✅ 有，但**同名不同源** | 上游是 `nodejs22`/`nodejs24`（**注意没有 `nodejs` 这个词**）；如果内部叫 `node22`，那多半是自建或来自别的供应商 |

> **这条很关键**：`distroless-azul-jre21` 和 `gcr.io/distroless/java21-debian13` **不是一回事**。
> 前者是「Azul Zulu JRE 21 装在一个自制的极简镜像里」，后者是「Debian 13 的 OpenJDK 21 装在 distroless 底座里」。
> 两者在**JVM 厂商、GC 实现（ZGC/Shenandoah）、证书信任库、许可**上都不同。

**「非 Debian 运行时」的通用造法**（routes A/B/C，见 §3）：

```
自有 distroless 底座（static 或 base-nossl）
  + 从供应商下载的运行时 tarball（Azul Zulu / Microsoft .NET）
  + 该运行时自己的依赖闭包（.so / .dll / native lib）
  + 运行时自带的 CA / 信任库
  + 启动 wrapper
```

---

## 2. 命名对照总表

| 内部名字（示意） | 类别 | 真实来源 | 建议的内部规范名 | 升级节奏 |
|---|---|---|---|---|
| `distroless-static` | ① | `gcr.io/distroless/static-debian13` | `base/static` 或 `upstream/static` | 跟上游（Debian 安全更新） |
| `distroless-base` | ① | `gcr.io/distroless/base-debian13` | 同上 | 同上 |
| `distroless-base-nossl` | ① | `gcr.io/distroless/base-nossl-debian13` | 同上 | 同上 |
| `distroless-cc` | ① | `gcr.io/distroless/cc-debian13` | 同上 | 同上 |
| `distroless-python3.XX` | ① | `gcr.io/distroless/python3-debian13` | `runtime/python3` | 跟上游（语言版本受 Debian 约束） |
| `distroless-node22` / `node24` | ①但**命名有偏差** | 上游叫 `nodejs22`/`nodejs24` | `runtime/nodejs22` | 跟上游 |
| `distroless-azul-jre11` / `azul-jre2*` | ③ | **Azul Zulu**（第三方） | `runtime/azul-zulu-jre21` | **跟 Azul 的发布节奏** |
| `distroless-dotnet-runtime*` | ③ | **Microsoft .NET** | `runtime/dotnet-runtime` | **跟 .NET 的支持节奏** |
| `distroless-dotnet-aspnet*` | ③ | Microsoft .NET | `runtime/dotnet-aspnet` | 同上 |
| `distroless-nginx` | ② | **自建**（底座 distroless + nginx 编译产物） | `infra/nginx` | **自己定**（建议跟 nginx 官方补丁节奏） |
| `distroless-squid` | ② | **自建** | `infra/squid` | 同上 |

> **规范建议**：把「上游镜像」和「自建镜像」**分到两个 registry 仓库**（或至少两个路径前缀），
> 例如 `<registry>/upstream/distroless/*` 与 `<registry>/infra/*`。
> 这一条改动成本极低、收益极高：**一眼能看出哪些镜像的升级责任在外部**。

---

## 3. 自建的三条技术路线

### 3.1 路线 A：`rules_distroless`（Bazel）—— **最贴近上游的做法**

```python
# distroless/BUILD.bazel
load("@rules_distroless//:defs.bzl", "distroless_image")
load("@rules_distroless//:apt.bzl", "apt_install")

distroless_image(
    name = "base",
    base = "@distroless_base//:base",
    packages = [
        "netbase",
        "openssl",
        "ca-certificates",
    ],
)

distroless_image(
    name = "nginx",
    base = ":base",
    packages = ["nginx-core"],       # Debian 13 起的 UsrMerge 需要 mergedusr = True
    extra_packages = ["nginx-module-xslt"],
)
```

| 优点 | 缺点 |
|---|---|
| 层直接来自 Debian 官方 `.deb`，**与上游 distroless 同源** | 引入 bazel 学习成本；CI 里要装 bazelisk |
| 可以声明式地叠加任意 Debian 包 | 内网环境要配 bazel 远程缓存/依赖镜像，否则拉不动 |
| 上游同款：可复现、可用 SBOM、可批量 rebase | 团队不熟 bazel 时，调试成本高 |

> **什么时候选 A**：团队已经有 bazel（很多用 `rules_oci` 的团队有）；或者镜像家族较大、需要声明式管理包集合。

### 3.2 路线 B：`debootstrap`/deb 抽取 + 多阶段 Dockerfile —— **最易落地**

```dockerfile
# ---------- Stage 1: 抽取 Debian 包 ----------
FROM debian:13 AS deps
RUN apt-get update && apt-get install -y --no-install-recommends \
      nginx-core libssl3 ca-certificates \
 && rm -rf /var/lib/apt/lists/* /var/cache/apt/*

# ---------- Stage 2: 组装 distroless 底座 ----------
FROM gcr.io/distroless/base-debian13:nonroot AS runtime
COPY --from=deps /usr/sbin/nginx /usr/sbin/nginx
COPY --from=deps /usr/lib/nginx/ /usr/lib/nginx/
COPY --from=deps /etc/nginx/ /etc/nginx/
COPY --from=deps /var/lib/dpkg/ /var/lib/dpkg/   # ← 保住 dpkg 状态
USER nonroot
ENTRYPOINT ["/usr/sbin/nginx"]
```

| 优点 | 缺点 |
|---|---|
| 只依赖 Docker/BuildKit，团队零学习成本 | 「哪些文件属于这个包」要人工判断，容易漏 `.so` |
| 和现有多阶段流水线完全兼容 | dpkg 状态如果手工维护，会与实际内容不一致 → 扫描器误判 |
| 可以接现成的 Cloud Build / CI | 每次升级都要重新推导依赖闭包 |

> **关键细节**：**dpkg 状态要么完整保留、要么干脆不要**。
> 半真半假的 dpkg 状态会让扫描器报出「文件缺失」类的假告警，比没有 dpkg 状态更糟。
> 稳妥做法是用 `dpkg-deb --info` / `dpkg -L` 导出**完整的**包元数据。

### 3.3 路线 C：`FROM scratch` + 手工搬运（现有 squid 流水线的路子）

见本仓库 [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md)。

| 优点 | 缺点 |
|---|---|
| **OS package 维度的 CVE 直接归零**（没有 dpkg 状态） | 没有任何「包」的概念 → CVE 来了只能整体重建 |
| 体积最小 | **没有 shell → 没有 PID 1、没有 `sh -c`、没有环境变量展开** |
| 完全掌控镜像内容 | 静态链接检查、手工 `.so` 闭包都要自己保证 |
| | 升级 nginx/squid 小版本要重做一遍 rootfs |

### 3.4 三条路线对比

| 维度 | A · rules_distroless | B · deb 抽取 + Dockerfile | C · scratch |
|---|---|---|---|
| OS 包 CVE 维度 | 存在（但很少） | 存在（但很少） | **归零** |
| CVE 修复成本 | 换 base → rebase | 换 base → rebase | **全部重建** |
| 与上游同源性 | **最高** | 高 | 无 |
| 上手成本 | 高（bazel） | **低** | 中 |
| 供应链可追溯 | 最好（bazel + SBOM） | 好（可加 SBOM 工具） | 需自己补 SBOM |
| 适合 | 大型家族、已有 bazel | **绝大多数团队的起点** | 极致诉求、单一静态程序 |

> **务实的推荐路径**：**先 B，后 A**。
> B 路线足够解决「扫描器信噪比」和「攻击面收窄」这两个主要收益；
> 等镜像家族超过 10 个、或者开始需要「批量 rebase 修 CVE」时，再考虑上 A。
> C 路线只在**单一静态程序 + 极度追求体积**时才值得。

---

## 4. nginx / squid 这类基础设施镜像怎么造（infra 视角）

### 4.1 通用骨架

```
┌─────────────────────────────────────────────────────────┐
│ ① distroless 底座（cc 或 base）                          │
│    + 内部 CA 证书                                        │
├─────────────────────────────────────────────────────────┤
│ ② 目标服务二进制 + 其 .so 依赖闭包                       │
│    + 配置文件模板（不是真配置）                          │
├─────────────────────────────────────────────────────────┤
│ ③ 启动 wrapper（静态编译，负责 PID 1 / 信号 / 健康检查）    │
├─────────────────────────────────────────────────────────┤
│ ④ 非 root 用户条目（uid/gid 写死，写进 /etc/passwd）       │
└─────────────────────────────────────────────────────────┘
```

### 4.2 五个必须处理的点

| # | 问题 | 处理 |
|---|---|---|
| 1 | **PID 1 与信号转发** | nginx / squid 收到 `SIGTERM` 要优雅退出。K8s 发的就是 `SIGTERM`。要么让服务自己处理（nginx master 进程会），要么用静态编译的 wrapper 做转发。**wrapper 必须静态链接**（见 [06-operations-without-shell.md](06-operations-without-shell.md)） |
| 2 | **非 root 运行** | distroless 的 `nonroot` 是 65532；nginx 常需要 101、squid 默认 3128。要在 `/etc/passwd` 里补对应条目，或统一用 65532 并改服务配置 |
| 3 | **可写目录** | nginx 缓存目录、squid 的 `/var/spool/squid`、日志目录——配 `emptyDir` 或 `readOnlyRootFilesystem: false` |
| 4 | **配置注入** | 建议 **ConfigMap 挂载 + 环境变量占位符**，而不是把配置烤进镜像。配置变更不需要重建镜像 |
| 5 | **健康检查** | 镜像里**没有 wget/curl**。要么让服务暴露 `/healthz`（nginx 需要额外配置），要么用 `exec` 探针跑服务自带的检查命令 |

### 4.3 squid 的特别之处（按现有流水线经验）

squid 需要：
- **缓存目录存在且属主正确**（否则启动即失败）；
- `ssl_crtd` 生成过程需要工具链 → **必须在 build stage 完成，runtime 只带产物**；
- 日志输出到 **stderr**（容器里没有 `/var/log` 的写入惯例）；
- 配置里 `cache_dir` 的路径必须和挂载点一致。

---

## 5. 命名与 tag 规范（内部）

### 5.1 仓库（repository）分层

```
<internal-registry>/upstream/distroless/...   ← 镜像搬运，不自建
<internal-registry>/platform/runtime/...       ← 语言运行时底座（static/base/cc + java/node/python）
<internal-registry>/infra/...                  ← 基础设施服务镜像（nginx/squid/...）
```

### 5.2 tag 语义（**每个 tag 必须有唯一语义，不允许同义 tag 并存**）

| tag 形式 | 语义 | 是否可部署 |
|---|---|---|
| `<版本>`（如 `1.24.0`） | 某个确定的构建 | ✅ |
| `<版本>-<变体>`（如 `1.24.0-nonroot`） | 同上 + 用户变体 | ✅ |
| `latest` | 指向最新构建（**可变**） | ⚠️ 仅开发环境 |
| `sha-<40hex>` | 精确到一次提交（不可变、可复现） | ✅ |
| `<上游digest短>` | 直接指向上游镜像 digest | ✅ |

> **硬规则**：**部署一律用 digest，不用 tag**。
> tag 只用于人读和「指针晋级」——
> 这条与 [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md) 的「digest 绑定一切」一致。

### 5.3 label 里要带的元数据

```yaml
labels:
  org.opencontainers.image.source: <internal-git-url>
  org.opencontainers.image.revision: <commit-sha>
  org.opencontainers.image.base.name: gcr.io/distroless/base-debian13
  org.opencontainers.image.base.digest: sha256:...
  com.example.distroless.family: infra/nginx
  com.example.distroless.source: self-built            # 或 upstream-mirror / third-party
  com.example.distroless.eol: 2027-09-14
  com.example.distroless.lifecycle: tracked              # TRACKED/VULNERABLE/FIXING/VERIFYING/BLOCKED/VERIFIED/EOL/RETIRED
```

---

## 6. 责任归属（谁负责什么）

| 镜像类别 | 责任方 | 触发时机 | 交付物 |
|---|---|---|---|
| ① 上游直用 | 平台团队**同步** | 上游有新 digest / 上游 tag 变 deprecated | 新 digest + 同步记录 |
| ② nginx / squid 等自建 | 平台团队**构建** | 上游 nginx 出补丁 / Debian 出安全更新 / 内部需求变更 | 新镜像 + SBOM + 签名 + 扫描报告 |
| ③ azul-jre / dotnet | 平台团队**跟随供应商** | 供应商发新版本 / 出安全公告 | 同上 |

> **一句话**：这三类的**升级触发源完全不同**（上游 Debian / 上游 nginx / 供应商），
> 所以**不能放进同一个 CI 流水线用同一套规则**——否则要么过度触发，要么漏触发。

---

## 7. 反模式清单

| 反模式 | 为什么坏 | 该怎么做 |
|---|---|---|
| 自建镜像**不带版本号**（只有 `latest`） | 无法回滚、无法复现、无法追责 | 至少 `<版本>-<变体>` + `sha-*` |
| 自建镜像**名字与上游同名** | 让人以为「它就是上游那个」 | 仓库分层（§5.1），或名字里标明 `self-built` |
| **半真半假的 dpkg 状态** | 扫描器报「文件缺失」类假告警 | 要么完整、要么没有（§3.2） |
| 自建镜像**烤死配置** | 改配置要重建镜像，走完整发布流程 | ConfigMap 挂载 / 环境变量注入 |
| 把**语言运行时**混进基础设施镜像 | 每次 nginx 升级都要连带换 JRE，爆炸半径失控 | 一个镜像一个职责 |
| **没有 base digest 记录** | 半年后没人说得清它是基于哪个底座 | label 里记 base name + digest |
| 依赖 **`latest` 上游镜像**构建 | 上游一次动作就换掉你的 glibc | 构建时钉 **digest** |
| 内部镜像**不签名** | 供应链信任链断点 | cosign 签名，准入按 digest 验签 |

---

## 8. 速查卡

| 维度 | 事实 |
|---|---|
| 内部 `distroless-*` | **三类混装**：上游直用 / 上游底座+自建 / 纯自建或第三方 |
| 判断方法 | 比 digest（上游直用）／看 dpkg 状态 + 有无 shell（自建） |
| 上游**没有**的 | `azul-jre*`（Azul）、`dotnet-*`（Microsoft）、`nginx`、`squid` |
| 上游**有但名字不同** | 上游叫 `nodejs22`/`nodejs24`，不是 `node22` |
| 自建三条路 | rules_distroless（bazel）／deb 抽取 + Dockerfile／scratch |
| 推荐起步 | **B（deb 抽取 + Dockerfile）**，家族变大再上 A |
| 部署引用 | 一律 **digest**，tag 只做指针 |
| label 必带 | source / revision / base.name / base.digest / lifecycle |

---

## 延伸

- 上游机制：[03-upstream-build-and-release.md](03-upstream-build-and-release.md)
- 自定义组合：`rules_distroless` · `rules_oci`
- 镜像搬运与保 digest：[../docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md)
- 上游镜像维护范式：[../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md)
- 无 shell 运维：[06-operations-without-shell.md](06-operations-without-shell.md)
