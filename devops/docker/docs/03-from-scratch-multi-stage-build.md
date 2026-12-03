# `FROM scratch` 与多阶段构建：原理、Swift 编译链实战、与 CVE 修复的关系

> **一句话结论**：`FROM scratch` 不是「一个更小的 Ubuntu」，而是**一个完全没有文件系统的镜像底座**——
> 零文件、零 shell、零包管理器、零 libc。
> 它之所以能帮你修 CVE，是因为**最终镜像里根本不存在「带漏洞的包」这个对象**：
> CVE 载体（apt 包、systemd、glibc、编译工具链）全部留在 builder 阶段，只有**编译产物**被 `COPY` 进最终层。
>
> 但这条路有明确代价：**没有 shell 就没法在运行期做动态修补**，所以所有清理、裁剪、修补动作
> 必须提前在 builder 阶段的 `prepare-runtime.sh` 里做完——这就是你那段流水线真正的职责分工。

---

## 目录

- [1. 先把「镜像」这件事说清楚](#1-先把镜像这件事说清楚)
- [2. `FROM scratch` 到底是什么](#2-from-scratch-到底是什么)
- [3. 多阶段构建（multi-stage build）的原理](#3-多阶段构建multi-stage-build的原理)
- [4. 你的 Swift 流水线逐行解读](#4-你的-swift-流水线逐行解读)
- [5. `prepare-runtime.sh`：编译后的「清垃圾」脚本到底该干什么](#5-prepare-runtimesh编译后的清垃圾脚本到底该干什么)
- [6. 为什么这套路能压 CVE 数量](#6-为什么这套路能压-cve-数量)
- [7. `scratch` 的硬约束清单（踩坑地图）](#7-scratch-的硬约束清单踩坑地图)
- [8. 备选方案对比：不一定非要 scratch](#8-备选方案对比不一定非要-scratch)
- [9. 实操 Checklist](#9-实操-checklist)
- [10. 速查卡](#10-速查卡)

---

## 1. 先把「镜像」这件事说清楚

镜像不是「一个压缩包」，而是**一组不可变层 + 一份配置**，运行时由 containerd / overlayfs 叠起来。

```
manifest.json      → 指向某个 config + 一串 layer digest
config.json        → Env / Cmd / Entrypoint / User / WorkingDir / Labels / History
layer 0 (tar)      → 只读层
layer 1 (tar)      → 只读层，覆盖在 layer 0 上
layer N (tar)      → ...
```

关键点：

1. **层是 tarball，不是 diff 补丁**。每层解压后是一个完整目录树；用 overlayfs 叠起来看，
   看起来才像一个「文件系统」。上层同路径文件**覆盖**下层，但下层文件**仍然存在于镜像里**。
2. **`FROM ubuntu:24.04` 意味着**：第一层就是 Ubuntu 根文件系统的全部内容
   （`/usr`、`/lib`、`/etc/apt`、`/usr/bin/apt` …），后面每条 `RUN`/`COPY` 各自再加一层。
3. **镜像里没有任何「运行时魔法」**。你 `docker run` 时内核提供的 `/proc`、`/sys`、`/dev`
   是 **container runtime 挂上去的**，不属于镜像层；`/tmp` **不是**自动挂载的。

这三条决定了 `scratch` 的一切性质。

---

## 2. `FROM scratch` 到底是什么

`scratch` 是 Docker 内置的一个**保留标签**，指向一个**内容为空**的基础镜像：

```dockerfile
FROM scratch
# 等价于：这一层解压出来是个空目录，没有一个文件
```

因此以它为底的镜像：

| 特性 | 说明 |
|---|---|
| 文件系统 | 空（只有你 `COPY` 进来的东西） |
| shell | **没有** `/bin/sh`、没有 `/bin/bash` |
| 包管理器 | 没有 `apt`/`apk`/`yum` |
| libc | 没有 `glibc`/`musl` → 你的程序必须**静态链接**，否则 `no such file or directory` |
| 用户体系 | 没有 `/etc/passwd`、`/etc/group` |
| CA 证书 | 没有 `/etc/ssl/certs` → **任何 HTTPS/TLS 调用都会失败** |
| 时区 | 没有 `/usr/share/zoneinfo` → 时间戳落到 UTC |
| 可写层 | 仍由 runtime 提供，但镜像本身零启动开销 |

### 关于 `COPY --from` 与 `MAINTAINER`

```dockerfile
COPY --from=builder /rootfs/ /
```

- `--from=builder`：**不是**从宿主目录拷，而是从**另一个 stage 的最终文件系统**拷。
  语法上等价于「把 builder stage 的根目录原样搬过来」，`/rootfs/` 的**结尾斜杠有意义**：
  - `COPY --from=builder /rootfs/ /` → 把 `rootfs/` 目录**内容**铺到 `/`（你想要的）
  - `COPY --from=builder /rootfs /` → 在 `/` 下创建一个叫 `rootfs` 的目录（不是你要的）
- `MAINTAINER` 字段已被 **deprecated**（Docker 官方建议改用 `LABEL org.opencontainers.image.authors`）。
  它只是一段纯元数据，**不影响任何运行时行为**，`scratch` 一样能带。
- `ARG` / `LABEL` / `EXPOSE` / `ENV` / `WORKDIR` / `USER` / `CMD` 都是**纯元数据或配置**，
  在 `scratch` 上**全部可用**；唯一真正不可用的是 `RUN`（没有 shell 可执行）和 `ADD` 的远程 URL 之外的
  某些便利特性。实际上 `RUN` 在 `scratch` 上会直接失败：
  `exec /bin/sh: no such file or directory`。
- `EXPOSE 3128` 只是文档性声明，不开端口、不监听任何东西；映射端口靠 `docker run -p`。

---

## 3. 多阶段构建（multi-stage build）的原理

```dockerfile
FROM ubuntu:24.04 AS builder
# ... 装依赖、下载源码、编译、清理，最后把成品放进 /rootfs/

FROM scratch
COPY --from=builder /rootfs/ /
```

执行时 Docker 只有一个 **BuildKit 内部**的构建上下文，但会为每个 stage **分别**求解：

1. builder stage 完整跑完，产生一个**中间文件系统状态**（不一定 push 到 registry）。
2. runtime stage 的 `COPY --from=builder` 从那个中间状态**按路径取文件**，作为 runtime stage 的一层。
3. builder stage 的其他所有内容（apt 缓存、编译工具链、源码、中间产物）**不进最终镜像**。

### 为什么这样能省 CVE

这是**最容易被误解的一点**，先说清楚：

> 常见误解：「apt-get upgrade 之后把版本修好再打镜像，CVE 就没了。」
> **不对。** apt upgrade 只是把「已修复版本」换进来，**包里依赖的库、配置文件、systemd、
> dbus、polkit 等一堆东西还在**。漏洞面由**整棵依赖树**决定，不是由「你关心的那个包」决定。
>
> 真正的收益来自 `scratch`：**最终镜像里没有「包」这个概念了**。
> Trivy/Grype/Snyk 这类扫描器扫 OS 包漏洞时，会枚举镜像里所有 dpkg/apk 数据库条目；
> 你的最终镜像没有 dpkg 数据库、没有 apk 数据库、**没有任何一个 OS 包**，
> 所以「OS package CVEs」这一类直接归零——**不是因为修了，是因为没带**。

所以这条路的真实定位是：

- ✅ **适用**：漏洞载体是「发行版发行的一个包」（libssl、systemd、curl、glibc、log4j 之类），
  而你的产物只需要 **一个可执行文件 + 它的运行时依赖**。
- ❌ **不适用**：漏洞在**你自己代码链接进去的那个库**里（比如 Swift 运行时、C++ 静态库、
  你自己 vendor 进去的 libcurl）。`scratch` 救不了你——那部分内容照样被 `COPY` 进最终镜像，
  扫描器只是不再以「OS package」的名义报告它。

**关键结论**：`scratch` 是「**减少攻击面**」的工程手段，不是「**修复漏洞**」的技术手段。
两者的区别在合规审计时很致命，别混为一谈。

---

## 4. 你的 Swift 流水线逐行解读

按你给的片段重建完整流水线（结构还原，命令细节以你的仓库为准）：

```dockerfile
# ---------- Stage 1: Builder ----------
FROM ubuntu:24.04 AS builder

# 1) 系统依赖（含 Swift 编译所需）
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential clang git ca-certificates libcurl4 libxml2 libsqlite3-dev \
 && rm -rf /var/lib/apt/lists/*

# 2) 拉 Swift 源码
WORKDIR /src
COPY swift /src/swift
RUN cd /src/swift && git checkout <tag> && \
    ./build-script --release --static-swift-stdlib

# 3) 准备运行时脚本 + 配置
COPY prepare-runtime.sh squid.conf wrapper.sh /tmp/runtime/
RUN /bin/bash /tmp/runtime/prepare-runtime.sh

# 4) 把「要交付的东西」放进 /rootfs/
RUN mkdir -p /rootfs \
 && cp -a /src/swift/usr/local/swift/usr/bin/swift*  /rootfs/usr/bin/ \
 && cp -a /src/swift/usr/local/swift/usr/lib/swift/linux/*.so /rootfs/usr/lib/ \
 && cp -a /tmp/runtime/squid.conf /tmp/runtime/wrapper.sh /rootfs/opt/

# ---------- Stage 2: Runtime ----------
FROM scratch
MAINTAINER Platforminfra "lex"
ARG schema_version
ARG build_date
LABEL ... 
COPY --from=builder /rootfs/ /
EXPOSE 3128
USER squid
CMD ["/bin/bash", "-c", "/opt/wrapper.sh"]
```

### 逐点解释

**(a) `apt-get update` 为什么必须有，后面还要 `rm -rf /var/lib/apt/lists/*`**

`apt-get update` 会写 `/var/lib/apt/lists/*`（几 MB 到几十 MB 的索引）。
这些索引**只在 builder 阶段有用**，不进最终镜像——但它们会在 builder 阶段**长期留在层里**，
如果后续有 `COPY` 引用了 builder 的某些目录，或者你把 builder 中间结果导出成 tarball，
就会把这些垃圾一起带走。`rm -rf /var/lib/apt/lists/*` 放在**同一条 `RUN`** 里是必须的：
Dockerfile 每条 `RUN` / `COPY` / `ADD` 各生成一层，**只有同一层内删除的文件才真正消失**。
跨层删除（`RUN rm` 在前、`COPY` 在后）不会减小镜像体积，只是把文件标记为 whiteout。

**(b) `prepare-runtime.sh` 放在 `RUN /bin/bash` 里 —— 这是整段流水线的「收尾清理站」**

它的位置很讲究：
- 必须在 **builder**（有完整 OS）里跑，不能在 `scratch` 里跑（那里连 bash 都没有）。
- 必须在 `/rootfs` 目录**内容定稿之后、或者与之同时**跑，因为它要清理的东西
  （apt 缓存、构建中间产物、临时目录、日志）都在 builder 的文件系统里。
- `RUN` 单独调用脚本而不是把逻辑内联，是为了**脚本可单测、可在 CI 之外本地跑**，
  也就是你说的「把逻辑放进 shell 脚本，拷到临时运行环境里执行」这种做法。

**(c) `COPY --from=builder /rootfs/ /`**

只搬运 `/rootfs` 里**你明确挑选过**的东西。这就是「白名单式交付」：
默认不继承 builder 的任何东西，**必须显式列举**。
设计原则：**最终镜像里出现的每一个文件都应该是"运行必需"的**。

**(d) `USER squid`**

⚠️ **这里有一个真实的坑**：名字形式的 `USER` 在容器启动时由 runtime 去**容器内的
`/etc/passwd`** 解析用户名 → UID。`scratch` 里没有 `/etc/passwd`，
**`USER squid` 会导致容器起不来**（`unable to find user squid`）。

三个解法（选一）：
1. builder 阶段 `COPY` 一份精简 `/etc/passwd`（含 `squid:x:<uid>:<gid>:...`）到 `/rootfs/etc/passwd`；
2. 用数字 UID：`USER 3128`（squid 默认 uid）——最省事，推荐；
3. builder 里 `useradd` 后 `COPY --from=builder /etc/passwd /etc/passwd`。

同理 `WORKDIR` 指向的目录、`CMD` 里用到的路径，在 `scratch` 里**不会被自动创建**，
必须自己在 `/rootfs` 里 `mkdir` 好（`COPY` 会自动建目录，`RUN` 不会）。

**(e) `CMD ["/bin/bash", "-c", "/opt/wrapper.sh"]` —— 又一个 `scratch` 硬伤**

`scratch` 里**没有 `/bin/bash`**。这条 CMD 一定失败
（`exec /bin/bash: no such file or directory`）。

必须改成 **直接 exec 静态二进制的形式**：

```dockerfile
CMD ["/opt/wrapper"]
```

其中 `/opt/wrapper` 是你自己编译的**静态** wrapper（或用 Go/Rust 写的 shim），它负责：
读配置、启动 squid（squid 主程序若是动态链接，就必须把它的 `.so` 依赖也拷进 `/rootfs/lib`）、
做健康检查、转发信号（PID 1 语义）。

**这是 `scratch` 路线最大的隐性成本**：你必须自己处理
「没有 shell → 没有 `sh -c` → 没有环境变量展开 → 没有 PID 1 转发」这一整套。

---

## 5. `prepare-runtime.sh`：编译后的「清垃圾」脚本到底该干什么

它承担三类职责，**三类都是 CVE 相关的**：

### 职责 A：清构建期垃圾（降低体积 + 减少暴露面）

```bash
#!/usr/bin/env bash
set -euo pipefail

# A1. apt 缓存与索引
apt-get clean
rm -rf /var/lib/apt/lists/*
rm -rf /var/cache/apt/archives/*.deb

# A2. 编译期装的包整体卸载（build deps 不进交付物）
#     注意：要按「构建时装了什么」反向卸载，而不是无脑 purge
if [ -f /tmp/runtime/build-deps.list ]; then
  xargs -r apt-get purge -y < /tmp/runtime/build-deps.list
  apt-get autoremove -y
fi
rm -f /tmp/runtime/build-deps.list

# A3. 源码与构建中间产物
rm -rf /src /tmp/build /var/tmp/*

# A4. 日志、man、locale、文档（镜像里没人读 man page）
rm -rf /var/log/* /usr/share/man /usr/share/doc /usr/share/info
rm -rf /usr/share/locale/*            # 只保留 en_US.UTF-8 / C.UTF-8
find / -name '*.pyc' -delete
find / -name '__pycache__' -type d -prune -exec rm -rf {} +
```

### 职责 B：裁剪运行时依赖（**这一步才真正影响 CVE**）

```bash
# B1. 找出可执行文件真正依赖的 .so，只保留它们
mkdir -p /rootfs/usr/lib
for bin in /rootfs/usr/bin/* /rootfs/opt/*; do
  [ -x "$bin" ] || continue
  ldd "$bin" 2>/dev/null | awk '/=> \//{print $3}' | sort -u
done | while read -r lib; do
  mkdir -p "/rootfs$(dirname "$lib")"
  cp -aL "$lib" "/rootfs$lib"
done

# B2. Swift 运行时的动态库同样按需拷贝
cp -a /src/swift/usr/local/swift/usr/lib/swift/linux/*.so /rootfs/usr/lib/

# B3. 静态链接检查：scratch 里没有 loader，动态链接必然起不来
for bin in /rootfs/usr/bin/* /rootfs/opt/*; do
  if ldd "$bin" 2>&1 | grep -q '=>'; then
    echo "ERROR: $bin 仍为动态链接，scratch 镜像无法运行" >&2
    exit 1
  fi
done
```

**B1 的意义**：你在 builder 里 `apt-get install` 拉的 `libcurl4`、`libxml2`、
`libssl3`、`zlib1g`……**全都被拷进 builder 层了**。如果你 `COPY --from=builder /usr/lib/`，
等于把**整套系统共享库**（连带它们的历史 CVE）搬进最终镜像。
**只搬「被你的二进制真正引用到的那几个 `.so`**，才能把 CVE 数量真正压下去。

**B3 的意义**：这是 `scratch` 路线的**硬性前置条件**。
如果目标程序有动态依赖却没被拷进 `/rootfs`，容器启动时报
`error while loading shared libraries: libc.so.6`。**在 build 阶段就断言**，别等到运行期。

### 职责 C：构建期修补（把 CVE 修在**还没被拷贝**的那一刻）

这才是你说的「为了修 CVE，把脚本拷到临时运行环境里去解决」的真实价值：

- **打 vendor patch**：下载上游补丁 → `patch -p1 < xxx.patch` → 重新编译。
  补丁打在了**编译产物生成之前**，所以最终镜像里的二进制**天然带修复**，**不需要在最终镜像里再修补**。
- **升级依赖库**：在 builder 里把 `libcurl` 升到已修复版本再编译链接，
  运行时 `.so` 自然也是新版本。
- **裁掉有漏洞的可选特性**：比如把某个自带 TLS 栈的模块整个不编进去——
  **功能面变窄 = 攻击面变窄**，这是最彻底的「修复」。

> ⚠️ 前提是：**这些动作必须发生在 `COPY --from` 之前**。
> 在 `scratch` 阶段是无法修补的（没有 apt、没有编译器、没有 shell）。
> 这就是整个架构的设计意图：**修补能力集中在 builder，最终镜像只承载结果。**

### 职责 D：权限与元数据归一

```bash
# D1. 非 root 运行所需：uid/gid 文件
mkdir -p /rootfs/etc
cat > /rootfs/etc/passwd <<'EOF'
squid:x:3128:3128:squid:/nonexistent:/sbin/nologin
EOF
cat > /rootfs/etc/group <<'EOF'
squid:x:3128:
EOF

# D2. 目录权限 / 属主
chown -R 3128:3128 /rootfs/var/spool/squid /rootfs/var/log/squid

# D3. 不需要写权限的路径收紧
chmod 0755 /opt/wrapper /opt/squid.conf
```

---

## 6. 为什么这套路能压 CVE 数量

### 扫描器视角

| 扫描分类 | `scratch` 镜像的结果 |
|---|---|
| OS package CVEs（dpkg/apk 数据库枚举） | **0**（没有包数据库，没有包） |
| 运行时链接库 CVE（Trivy 的 `Library-Scanner` / Grype 语言与库匹配） | **仍会报**，取决于是否命中你 `COPY` 进来的 `.so` 和二进制里的库特征 |
| 应用自身 CVE（自己的代码、vendor 的源码） | **仍会报**，完全不受影响 |
| 镜像配置基线（Dockerfile lint、用户是否 root、是否含 shell） | **几乎全绿** |

所以真实收益是：
**「发行版 OS 层」这一整个维度的漏洞被整体消掉了**，同时镜像体积也从几百 MB 掉到几十 MB。
但**你自己引入的依赖的 CVE 一个都没少**——那些必须靠升级版本或打 patch 真正修掉。

### 必须诚实说明的局限

1. **不能用 `scratch` 掩盖一个不修的漏洞**。合规扫描时，评审会问：
   「这个 CVE 修了吗？」答「我们没带这个包」——在**确实不需要该功能**时这是合法答案；
   在**需要但绕开**时不是。
2. **`scratch` 镜像里没有 shell → 出问题无法进容器排查**。至少保留一个
   **静态编译的 busybox**（`FROM scratch` + `COPY busybox /bin/sh`）作为调试通道，
   代价是多几 MB。这个取舍要团队里明确决定。
3. **不适用复杂运行时**。需要 systemd、apt、动态加载大量库、或者依赖 glibc 特性
   （如 `NSS`、`getaddrinfo` 多行为）的程序，`scratch` 收益极小、痛苦极大。
4. **不要为了「扫描器变绿」而做**。正确顺序是：
   *先判断这个 CVE 的载体是否真的在你的交付物里* → 是则升级/打 patch；
   *不是则用 `scratch`/distroless 天然消除*。

---

## 7. `scratch` 的硬约束清单（踩坑地图）

| # | 坑 | 症状 | 解法 |
|---|---|---|---|
| 1 | 没有 shell | `RUN` 报 `exec /bin/sh: no such file`；`CMD ["/bin/bash",...]` 起不来 | 所有 `RUN` 放 builder；CMD 直接 exec 静态二进制 |
| 2 | 动态链接 | `error while loading shared libraries: libc.so.6` | 静态链接，或按 `ldd` 结果白名单拷 `.so` |
| 3 | `USER name` | `unable to find user squid` | 用数字 UID，或 `COPY` 精简 `/etc/passwd` |
| 4 | 没有 `/tmp` | 应用写临时文件失败 | 自己 `mkdir` 或改用 `/var/tmp`（同样要自己建） |
| 5 | 没有 CA 证书 | HTTPS 全部失败 | `COPY` builder 的 `/etc/ssl/certs/ca-certificates.crt` |
| 6 | 没有时区 | 时间戳 UTC、时区错乱 | `COPY` `/usr/share/zoneinfo/Asia/Singapore` |
| 7 | 没有 `/etc/nsswitch.conf`、`/etc/resolv.conf` | DNS 解析异常 | `resolv.conf` runtime 会挂载；`nsswitch` 视需要拷 |
| 8 | 目录不存在 | 启动即 `no such file or directory` | `RUN mkdir` 在 builder 里做进 `/rootfs` |
| 9 | PID 1 语义 | 不转发 SIGTERM → 优雅退出失败 | 你的 wrapper 必须自己 `exec`/`trap` 处理信号 |
| 10 | 镜像无法进容器排查 | 出事只能靠外部手段 | 预留 busybox 调试层 |
| 11 | `ARG` 作用域 | `ARG` 写在 `FROM` 后只在本 stage 有效 | 想全局用就写在第一个 `FROM` 之前 |
| 12 | `COPY` 结尾斜杠 | 拷出来多一层目录 | `COPY --from=x /rootfs/ /`（源带斜杠） |

---

## 8. 备选方案对比：不一定非要 scratch

| 方案 | CVE 面 | 体积 | 可调试性 | 适合 |
|---|---|---|---|---|
| `FROM scratch` | OS 包 CVE **= 0** | 最小 | 极差 | 单/少二进制 + 静态链接 |
| `gcr.io/distroless/static` | OS 包 CVE ≈ 0，且**自带 CA / tz / passwd** | 小 | 差（无 shell，有 busybox 版可选） | **多数情况的最佳平衡点** |
| `gcr.io/distroless/base` | 同上，含 glibc 运行时 | 小 | 差 | 需要 glibc 动态链接程序 |
| `ubuntu:24.04` + 删包 | 删得干净也有残留（libc/核心库难删） | 中 | 好 | 需要 apt/调试 |
| `debian:bookworm-slim` | 与 ubuntu 同量级 | 中 | 好 | 需要 glibc 的通用服务 |
| `alpine` | 包少但 musl ≠ glibc，**二进制要重编** | 最小 | 好 | Go/静态编译为主 |

**建议**：先试 `distroless/static` 或 `distroless/base`。
它已经把「CA 证书 / 时区 / passwd / 非 root 用户」这些 `scratch` 的坑都填好了，
同时保持 OS 包 CVE 极低、体积小。只有在**你确实需要极度精简**（比如镜像要塞进 initrd、
或者要在受限环境跑）时，才自己撸 `scratch`。

---

## 9. 实操 Checklist

构建前：

- [ ] 目标程序**全部静态链接**？`ldd` 检查通过？
- [ ] 需要哪些 `.so`？`ldd` 白名单清单已列出？
- [ ] CA 证书、时区、`/etc/passwd` 是否已准备？
- [ ] `CMD` 是 **exec 形式 + 静态二进制**，不依赖 `/bin/sh`？
- [ ] 需要的目录、属主、权限在 `/rootfs` 里已就位？
- [ ] PID 1 信号转发有处理？

构建后：

- [ ] `docker run --rm <image> <cmd>` 真的能起来？
- [ ] `docker run --rm --entrypoint <static-binary> <image> ...` 能查版本/健康检查？
- [ ] `docker history --no-trunc <image>` 确认层数合理、没有巨型层？
- [ ] Trivy / Grype 扫最终镜像：**OS package CVEs = 0**？
- [ ] **用 `trivy rootfs` 或解包 rootfs 单独扫**——把「藏在自拷贝 `.so` 里的库 CVE」也翻出来，
      别只依赖「最终镜像里没有包」这个事实。
- [ ] SBOM（Syft/CycloneDX）里没有意外带进来的东西？
- [ ] 体积符合预期？

---

## 10. 速查卡

| 维度 | 事实 |
|---|---|
| `scratch` 本质 | 空的基础镜像层，零文件 |
| 能做什么 | 只放静态二进制 + 白名单 `.so` + 必要元数据 |
| 不能做什么 | `RUN`、动态链接、`USER name`、apt、CA、时区、`/tmp` |
| 多阶段意义 | builder 承担全部「脏活」，最终镜像只取白名单产物 |
| 对 CVE 的真实作用 | **消除 OS 包这一维度的漏洞面**（因为没带包），不是「修复」漏洞 |
| 漏洞真修的位置 | builder 阶段：升级依赖 / vendor patch / 不编译有问题的模块 |
| `prepare-runtime.sh` | builder 阶段的收尾站：清垃圾、裁 `.so`、打补丁、做权限归一 |
| 关键断言 | `ldd` 静态性检查（构建期失败，别留到运行期） |
| 更好的替代 | `distroless/static` / `distroless/base`（自带 CA/tz/passwd） |
| 你的片段里要改的两处 | `USER squid` → 数字 UID（或补 `/etc/passwd`）；`CMD` 不能用 `/bin/bash` |

---

## 相关文档

- [01-offline-image-packaging.md](01-offline-image-packaging.md) —— 镜像层结构、gzip/zstd 重压、多平台裁剪
- [02-crane-cli.md](02-crane-cli.md) —— 不依赖 docker daemon 直接在 registry 层操作镜像
- 参考脚本：[`../scripts/prepare-runtime.sh`](../scripts/prepare-runtime.sh) —— 本文档第 5 节的完整可运行模板
