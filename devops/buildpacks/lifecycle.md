# buildpacks/lifecycle —— CNB 规范的参考实现

> **一句话结论**：`buildpacks/lifecycle` 是 **Cloud Native Buildpacks(CNB)平台规范的参考实现**,
> 它不是 CLI、不是库、也不是框架——它是**一组以独立二进制形式交付的「构建阶段执行器」**:
> 把你的源码目录变成一个 OCI 镜像,全程**不需要 Dockerfile**。
> `pack` / `kpack` / `tekton` / `gcloud builds --pack` 都只是它的**平台实现(platform)**,
> 真正干活的永远是这个仓库里的 `analyzer` / `detector` / `restorer` / `builder` / `exporter`。

| 维度 | 事实 |
|---|---|
| 仓库 | [github.com/buildpacks/lifecycle](https://github.com/buildpacks/lifecycle) |
| 定位 | **参考实现**(reference implementation),规范由 [buildpacks/spec](https://github.com/buildpacks/spec) 定义 |
| 语言 / 许可 | Go / Apache-2.0 |
| 交付形态 | 独立二进制 + 官方 OCI 镜像 `buildpacksio/lifecycle:<version>` |
| 最新版本(2026-12-09 核对) | `v0.21.31`(发布于 2026-12-07) |
| 支持 Platform API | 0.21.x 覆盖 **0.7 ~ 0.15**(当前规范 main 即 0.15) |
| 支持 Buildpack API | 0.21.x 覆盖 **0.7 ~ 0.12**(当前规范 main 即 0.12) |
| 上游规范发布 | `buildpack/0.12`(2025-12-11) |
| 生态位置 | CNCF 托管项目:2018-10 加入 CNCF,**2026 年从孵化毕业(Graduated)** |
| 配套工具 | `pack` v0.40.11(CLI) · `kpack` v0.18.0(K8s 控制器) · Tekton task `buildpacks/0.6` |

---

## 1. 它在生态里的位置

CNB 规范把「造镜像」拆成三层,每层都有多个实现:

```
        ┌─────────────────────────────────────────────┐
        │  Platform 实现(谁来调 lifecycle)             │
        │  pack CLI / kpack / Tekton / gcloud builds   │
        └───────────────────┬─────────────────────────┘
                            │ 按顺序调 6 个阶段
        ┌───────────────────▼─────────────────────────┐
        │  lifecycle(本仓库)—— 规范参考实现            │
        │  analyzer → detector → restorer → (extender) │
        │            → builder → exporter             │
        │  另有 creator(串跑)/ rebaser / launcher      │
        └───────────────────┬─────────────────────────┘
                            │ 调 /bin/detect、/bin/build
        ┌───────────────────▼─────────────────────────┐
        │  Buildpack(真正干活的脚本/二进制)            │
        │  paketo-buildpacks / GoogleCloudPlatform/…   │
        └─────────────────────────────────────────────┘
```

| 层 | 干什么 | 谁来实现 |
|---|---|---|
| **Buildpack** | 「看懂你的源码,决定怎么装依赖、怎么启动」 | 语言栈厂商或平台方 |
| **Lifecycle** | 「按规范执行 buildpack,并把结果装配成镜像」 | **本仓库(唯一参考实现)** |
| **Platform** | 「准备容器、挂载目录、配好凭证、拉起 lifecycle」 | pack / kpack / Tekton / Cloud Build |

**一句话**:buildpack 是「插件」,lifecycle 是「运行时」,platform 是「调度器」。
lifecycle 本身**不内置任何语言支持**——它只是忠实地执行 buildpack 约定的接口。

---

## 2. 三个必须先分清的概念

### 2.1 Build Image vs Run Image

这是 CNB 与 Dockerfile 最本质的差异:**构建环境与运行环境是两个独立镜像**。

| | Build Image | Run Image |
|---|---|---|
| 作用 | 构建环境(装 JDK、npm、编译器……) | 运行环境(最终镜像的底座) |
| 进入产物吗 | **不进入** | **进入**(作为 app image 的基础层) |
| 典型内容 | 完整发行版 + 构建工具链 | 精简发行版 / distroless |
| 用户 | `cnb` 用户(非 root) | 与 build image **不同的 UID** |
| 关键 label | `io.buildpacks.base.*` | `io.buildpacks.base.*` + `io.buildpacks.rebasable` |

规范硬性要求:

- build image 的 `User` **必须**是非 root 且家目录可写,且 `Env` 必须带
  `CNB_USER_ID` / `CNB_GROUP_ID`,`PATH` 必须有效(或显式置空);
- run image 的 `User` **应该**与 build image **不同 UID**;
- run image **必须**维护 **ABI 兼容**(新版本 run image 不能破坏已有 app layer 的行为),
  这正是 `rebase` 能成立的前提。

### 2.2 Builder

builder **就是一个镜像**,里面打包了三样东西:

```
builder 镜像
 ├── build image(工具链)
 ├── run image(运行时)
 ├── /cnb/buildpacks/    ← 若干 buildpack
 └── /cnb/order.toml     ← 检测顺序(detection order)
```

所以「换一套构建策略」= **换一个 builder 镜像**,而不是改 Dockerfile。

### 2.3 App Image 的层模型

规范把最终镜像的层严格分成三类:

| 层类型 | 来自 | 作用 |
|---|---|---|
| **run image layers** | run image | 基础 OS / 运行时 |
| **app layers** | `<app>` 目录(源码处理后的产物) | 你的应用代码 |
| **launch layers** | `<layers>/<layer>/` 且 `launch = true` | buildpack 提供的运行时(JRE、node、nginx……) |
| **launcher layers** | lifecycle 的 `launcher` 本体 + `/cnb/process/<type>` 符号链接 | 启动器 |

> **这意味着**:构建工具链(JDK、编译器)留在 build image 里,**不进最终镜像**。
> 想要「小体积 + 完整工具链」,CNB 是天然契合的。

---

## 3. 六个阶段(核心)

规范定义的一次构建 = 6 个阶段:

```
Analysis ──▶ Detection ──▶ Cache Restoration ──▶ [Base Image Extension] ──▶ Build ──▶ Export
  analyzer      detector         restorer              extender              builder    exporter
```

对应二进制固定放在 `/cnb/lifecycle/` 下:

| 阶段 | 二进制 | 干什么 | 产出 |
|---|---|---|---|
| **Analysis** | `analyzer` | 读上一版镜像的元数据;确认 registry 可读写;解析 run image | `analyzed.toml` |
| **Detection** | `detector` | 按 `order.toml` 逐组跑各 buildpack 的 `/bin/detect`,选出**第一个全部通过**的组 | `group.toml`、`plan.toml` |
| **Restoration** | `restorer` | 从上一版镜像和 cache 里恢复层元数据与缓存层 | `<layers>/<bp-id>/<layer>.toml`、`store.toml` |
| **Extension**(可选) | `extender` | image extension 机制:生成 Dockerfile 扩展 build/run image | `<generated>/**/Dockerfile` |
| **Build** | `builder` | 按 group 顺序跑各 buildpack 的 `/bin/build` | `<layers>/**`、`<layers>/config/metadata.toml` |
| **Export** | `exporter` | 把 run image 层 + app layer + launch layer + launcher 装配成镜像并推送 | 目标镜像 + `report.toml` |

另有三个不在主流程里的角色:

| 角色 | 二进制 | 用途 |
|---|---|---|
| `creator` | `/cnb/lifecycle/creator` | **等价于按顺序跑上面 5 个阶段**(analyzer→detector→restorer→builder→exporter)。Tekton task 用的就是它 |
| `rebaser` | `/cnb/lifecycle/rebaser` | 把已有 app image 换到新的 run image 上(**不重新构建应用**) |
| `launcher` | `/cnb/lifecycle/launcher` | **运行时**启动器,被写进 app image 的 `ENTRYPOINT` |

### 3.1 阶段之间的数据契约(TOML 文件流)

阶段之间**不通过内存传递**,而是靠磁盘上的 TOML 文件串联——这让每个阶段都能被独立编排、独立缓存。

```
analyzer  ──▶ analyzed.toml ──┐
                               ├──▶ detector ──▶ group.toml  ──┐
                               │                 plan.toml     │
                               ├──▶ restorer  ──────────────────┤
                                                             ├──▶ builder ──▶ metadata.toml
                                                             │                 <layers>/**
                                                             └──▶ exporter ──▶ report.toml
```

| 文件 | 谁写谁读 | 关键内容 |
|---|---|---|
| `analyzed.toml` | analyzer → 后续 | 上一版镜像引用、run image 引用与 **target 数据**(os/arch/variant/distro) |
| `group.toml` | detector → builder/exporter | **最终选中的 buildpack 列表**及版本 |
| `plan.toml` | detector → builder | **Build Plan**:每个 buildpack 声明的 `requires`/`provides` 依赖 |
| `order.toml` | 平台提供 → detector | **检测顺序**:分组(group),逐组尝试 |
| `metadata.toml` | builder → exporter | 全部 buildpack 汇总的 `processes`(启动命令)、`slices`、默认 process type |
| `report.toml` | exporter/rebaser → 平台 | 导出的 tag、**digest**、imageID、manifest 大小 |
| `run.toml` | 平台提供 → analyzer/rebaser | run image 及其 **mirrors**(内网/离线场景的关键) |
| `system.toml` | 平台提供 → detector | 平台级 pre/post buildpack(强制注入的 buildpack) |
| `project-metadata.toml` | 平台提供 → exporter | 源码来源信息(`source.type` = git/s3 等) |

### 3.2 检测顺序是怎么解析的

`order.toml` 支持**嵌套分组**,展开规则是「深度优先、从左到右」:

```toml
[[order]]
[[order.group]]
id = "example/java"          # 第 1 组:Java 应用
[[order.group]]
id = "example/java-native"   # 同组内第 2 个 buildpack
[[order.group]]
id = "example/optional"      # optional = true
```

规范给出的展开矩阵(`O` = order,`P` = 另一个 order):

```
O = [ [A, B], [C, D] ]
P = [ [E, F], [G, H] ]

[E, O, F]  =  [ [E,A,B,F], [E,C,D,F] ]
[O, P]     =  [ [A,B,E,F], [A,B,G,H], [C,D,E,F], [C,D,G,H] ]
```

**检测逻辑**:按展开后的顺序**一组一组**试,每组内每个 buildpack 的 `/bin/detect` 都返回 0 才选中这组;
选中后,组内 `optional` 且 detect 失败的 buildpack 会被剔除。

> 实践含义:**顺序表就是策略**。把「Java 应用」「Go 服务」「Node 服务」写成三组,
> 就能实现「按项目类型自动选技术栈」——这在企业内部是把构建逻辑从代码仓库里**移出去**的关键机制。

---

## 4. Buildpack 接口:buildpack 到底要做什么

一个 buildpack 就是一个目录,里面至少要有 `bin/detect` 和 `bin/build`,以及描述文件 `buildpack.toml`。

```
my-buildpack/
 ├── buildpack.toml     ← 描述符
 ├── bin/
 │   ├── detect        ← 能不能处理这个应用?
 │   └── build         ← 处理
 └── (可选)lib/ 等
```

### 4.1 `buildpack.toml`(描述符)

```toml
api = "0.12"                    # 实现的 Buildpack API 版本

[buildpack]
id = "example.java"             # 全局唯一,只能含数字/字母/./-/
name = "Example Java"
version = "1.2.3"               # 严格 X.Y.Z,无前导零
homepage = "https://example.com"
clear-env = false
description = "..."
keywords = ["java"]
sbom-formats = ["application/vnd.cyclonedx+json"]

[[buildpack.licenses]]
type = "Apache-2.0"

[[buildpack.exec-env]]          # 声明支持的执行环境
name = "production"

[[order]]                      # 该 buildpack 内嵌的子 buildpack 顺序
[[order.group]]
id = "example.java"
version = "1.2.3"

[[targets]]                    # 声明兼容的 os/arch/distro
os = "linux"
arch = "amd64"
[[targets.distros]]
name = "ubuntu"
version = "22.04"

[metadata]
# buildpack 自定义数据
```

规则要点:

- `id` **不能**是 `app` / `config` / `generated` / `sbom`(这几个是保留层名);
- `targets` 留空时,按有无 `bin/build` 推断 `os = linux` / `windows`;
- buildpack 的 `targets` 会**同时对 build image 和 run image 做校验**,
  不匹配则该组检测直接失败。

### 4.2 `/bin/detect`——「我能不能处理这个应用」

| 项 | 说明 |
|---|---|
| 工作目录 | `<app>`(默认 `/workspace`) |
| 输入 | `$CNB_BUILD_PLAN_PATH`、`$CNB_BUILDPACK_DIR`、`$CNB_EXEC_ENV`、`$CNB_PLATFORM_DIR` |
| 输出 | 退出码 + 往 `<plan>` 里写 TOML(`requires` / `provides`) |
| 退出码 | `0` = 通过 · `100` = 不支持 · `1-99 / 101+` = 错误 |

**退出码 100 与错误的区别很关键**:100 表示「这不归我管」,lifecycle 会继续试下一组;
其它非零码表示「出错了」,会被区别对待(退出码 20/21 专门区分「全部失败」和「至少一个报错」)。

### 4.3 `/bin/build`——「把应用处理好」

| 项 | 说明 |
|---|---|
| 工作目录 | `<app>` |
| 输入 | `$CNB_LAYERS_DIR`、`$CNB_BP_PLAN_PATH`、`$CNB_BUILDPACK_DIR`、`$CNB_EXEC_ENV`、`$CNB_PLATFORM_DIR` |
| 产出 | `<layers>/<layer>/` + `<layers>/<layer>.toml`、`launch.toml`、`build.toml`、`store.toml`、SBOM 文件 |

`/bin/build` 通过**在 `<layers>` 下建目录**来向 lifecycle 交付东西,不需要认识 Docker 也不需要认识 registry。

### 4.4 `exec.d`——运行时的最后一公里

`<layers>/<layer>/exec.d/<脚本>` 是**在容器启动时**执行的脚本,
它通过 FD 3 输出 `KEY=VALUE`,注入到进程环境。

执行顺序固定为:

1. 先按 `/bin/build` 的**执行顺序**(layer 目录)分组;
2. 组内按 layer 目录名字母序;
3. 再按脚本文件名字母序。

这给了 buildpack 一个「运行时注入配置/生成证书/读取 Secret」的正规通道——
**不需要在镜像里烤进密钥**,也不需要改 `ENTRYPOINT`。

---

## 5. 层模型:launch / build / cache

这是 CNB 里最容易被忽略、但对企业最有价值的一组语义。
buildpack 通过 `<layers>/<layer>.toml` 的 `[types]` 声明一个层的三个布尔属性:

```toml
[types]
launch = true    # 进最终镜像
build  = true    # 给后续 buildpack 用
cache  = true    # 持久化,下次构建可复用
```

完整行为矩阵(规范原表):

| `build` | `cache` | `launch` | 元数据/SBOM 恢复 | 层内容恢复 |
|:--:|:--:|:--:|:--:|:--:|
| true | true | true | 是 | 是 |
| true | true | false | 是 | 是 |
| true | false | true | 否 | 否 |
| true | false | false | 否 | 否 |
| false | true | true | 是 | 是*(仅 SBOM) |
| false | true | false | 是 | 是 |
| false | false | true | 是 | 否 |
| false | false | false | 否 | 否 |

> **规范原文的一条硬约束**:lifecycle **只从 cache 恢复层,从不从上一版镜像恢复层内容**。
> 上一版镜像只用来恢复**层元数据**(`<layer>.toml` 去掉 `[types]` 后)和 SBOM。
> 层的**内容**要复用,必须显式写进 cache。

三个典型组合:

- `build=true, cache=true, launch=true` —— Ruby buildpack 装了 Ruby,既给后续 buildpack 用,也进最终镜像;
- `build=true, cache=true, launch=false` —— Java buildpack 的 JDK 只给编译器用,**不进镜像**(这就是 JDK 不出现在最终镜像里的机制);
- `build=false, cache=false, launch=true` —— Python buildpack 装的 Python 进镜像,但每次构建都要重装。

`launch/build/cache` 全 false 的层被 lifecycle 在该 buildpack 构建结束后**重命名为 `<layer>.ignore/`**,
防止后续 buildpack 误依赖它。

---

## 6. 四个关键机制

### 6.1 Rebase:不重建应用就换底座

```
应用层(app + launch layers) ──┐
                              ├──> 新镜像 = 新 run image 的层 + 原应用层
新 run image 的层 ────────────┘
```

- `rebaser` 读取 app image 上的 `io.buildpacks.lifecycle.metadata` label,
  找到 `run-image.top-layer`,**把该层及之前的层**替换成新 run image 的层;
- 应用层的 diffID **完全不变**,所以**不需要重新构建、不需要重新跑 CI**;
- 前提:app image 的 label `io.buildpacks.rebasable` 为 `true`
  (export 时如果用了 image extension 扩展 run image,这个值会变成 `false`);
- `-force` / `CNB_FORCE_REBASE=true` 可以强制 rebase,但会**跳过 ABI 兼容性检查**;
- 规范还要求:若 rebase 会**移除** OS 包,平台**可以**直接让 rebase 失败;
  若有 SBOM,平台**可以**在 rebase 会**新增** OS 包时告警。

> **企业价值**:这是把「基础镜像 CVE 修复」从「重新构建全部应用」降级为「批量 rebase」的关键。
> 注意前提是**跑镜像层的 ABI 兼容性**——所以 run image 必须自己维护兼容性承诺。

### 6.2 缓存:三层缓存

| 缓存 | 载体 | 恢复者 |
|---|---|---|
| **应用层缓存** | cache 镜像(`CNB_CACHE_IMAGE`)/ cache 目录 | `restorer` |
| **层元数据** | 上一版镜像的 `io.buildpacks.lifecycle.metadata` label | `analyzer` → `restorer` |
| **buildpack 私有状态** | `<layers>/<bp-id>/store.toml` | `restorer`(即使 `SKIP_RESTORE=true` 也**保留** `store.toml`) |

平台**必须**对 `<image>` / `<cache-image>` / `<tag>` 有写权限,对
`<previous-image>` / `<cache-image>` / `<run-image>` 有读权限。

### 6.3 可复现构建

规范要求 lifecycle:

- 新建层里所有文件的 mtime 设为**常量**;
- image config 的 `created` 时间设为 `SOURCE_DATE_EPOCH`(未提供则用常量);
- 相同输入 SHOULD 产出**相同 imageID**;直推 registry 时 SHOULD 产出**相同 manifest digest**;
- label 里的值 SHOULD 只包含可复现的内容。

> ⚠️ 一个已知边界:导到 docker daemon 再 push 的镜像,digest **可能**与直接导到 registry 的不同
> (压缩算法与 manifest 空白差异)。另外,**如果 buildpack 自己生成的层内容不可复现,整个镜像就不可复现**——
> lifecycle 管不了 buildpack 内部的产物。

### 6.4 SBOM

buildpack 可以按层写 SBOM,lifecycle 负责归集:

| 路径 | 内容 |
|---|---|
| `<layers>/<layer>.sbom.<ext>` | 单个层的 SBOM |
| `<layers>/launch.sbom.<ext>` | 不属于任何层的应用依赖 |
| `<layers>/build.sbom.<ext>` | 不属于任何层的构建期依赖 |

支持的格式(扩展名对应 IANA media type):

| Media Type | 扩展名 |
|---|---|
| `application/vnd.cyclonedx+json` | `cdx.json` |
| `application/spdx+json` | `spdx.json` |
| `application/vnd.syft+json` | `syft.json` |

export 时,launch 层的 SBOM 会被打进镜像的一个专门层;build 层的 SBOM 留在 `<layers>/sbom/build/` 供审计。

---

## 7. launcher:运行时怎么起来的

export 阶段会把 launcher 写进镜像,并对每个 process type 建一个符号链接:

```
/cnb/lifecycle/launcher          ← launcher 本体
/cnb/process/web   → /cnb/lifecycle/launcher
/cnb/process/worker → /cnb/lifecycle/launcher
```

镜像的 `ENTRYPOINT` 取值规则:

1. `-process-type` 指定的类型**存在** → `ENTRYPOINT=/cnb/process/<type>`;
2. `-process-type` 指定了但**不存在** → **构建失败**;
3. 否则用 buildpack 声明的**默认 process type** → `ENTRYPOINT=/cnb/process/<default>`;
4. 再否则 → `ENTRYPOINT=/cnb/lifecycle/launcher`。

镜像里还会写入这些 `Env`:

```
CNB_LAYERS_DIR=<layers>
CNB_APP_DIR=<app>
PATH=/cnb/process:$PATH      ← 注意:run image 的 PATH 前面插了 /cnb/process
```

**运行时的 process 选择逻辑**:

- `docker run img` → 走 `$0` 最后一段匹配 process type;匹配到就用 buildpack 定义的
  command/args/working-dir/`direct` 策略;
- `docker run img -- mycmd arg1` → 直接执行 `mycmd`,`direct = true`;
- `docker run img mycmd arg1` → 走 shell 策略执行。

**执行环境(`CNB_EXEC_ENV`)** 参与 process 筛选:process 可以用 `exec-env` 限定只在
`production` / `test` / `development` 下可用,或用 `["*"]` 表示全兼容。
**当前环境的 process 不存在就启动失败**——这点在做「生产/测试用不同启动命令」时很容易踩。

---

## 8. 源码结构(读源码的入口)

顶层目录(2026-12 核对 main 分支):

```
buildpacks/lifecycle/
├── cmd/
│   ├── lifecycle/       analyzer.go detector.go restorer.go extender.go
│   │                    builder.go exporter.go creator.go rebaser.go
│   ├── launcher/        启动器
│   ├── apis.go          Platform/Buildpack API 版本协商
│   ├── exit.go          退出码定义
│   └── version.go
├── phase/               ← ★ 真正的实现层
│   ├── analyzer.go detector.go restorer.go builder.go exporter.go
│   ├── extender.go generator.go rebaser.go
│   ├── cache.go         缓存层读写
│   ├── save.go          保存到 daemon/registry/layout
│   ├── retry.go         重试
│   └── handlers.go / connected_factory.go / hermetic_factory.go
├── api/                 Platform API / Buildpack API 的类型定义
├── platform/            平台侧职责(平台 env 目录、进程定义等)
├── buildpack/           buildpack 侧的职责(descriptor、layer 类型等)
├── layers/ cache/ image/ launch/ env/ log/ auth/
└── acceptance/          端到端验收测试
```

**读源码建议**:想理解「为什么这样装配镜像」,读 `phase/exporter.go`;
想理解「层怎么被复用」,读 `phase/cache.go` + `phase/restorer.go`;
想理解「检测怎么选组」,读 `phase/detector.go`;
想理解「平台与 lifecycle 的契约」,读 `api/` + `platform/`。

镜像操作层的封装见同目录的 [imgutil.md](imgutil.md) —— lifecycle 的 `exporter` / `rebaser`
正是建立在它之上。

---

## 9. 版本与兼容性

lifecycle 启动时**第一件事**就是检查 `CNB_PLATFORM_API` 环境变量:

- 设置了:必须**要么**符合该版本规范,**要么直接失败**(退出码 11);
- 未设置:按 lifecycle 自带的默认版本走。

同样地,buildpack 的 `buildpack.toml` 里 `api` 字段声明它实现的 Buildpack API 版本,
不兼容时退出码 12。

> **企业含义**:lifecycle 版本、Platform API 版本、Buildpack API 版本是**三个独立的升级轴**。
> 升级 lifecycle 不必然要求升级 buildpack(只要 Platform API 还兼容),
> 反之亦然。做内部 builder 升级规划时,这三条轴要分开排。

---

## 10. 退出码分段(排障必备)

| 区间 | 含义 |
|---|---|
| `0` | 成功 |
| `1-10`, `13-19` | 通用 lifecycle 错误 |
| `11` | Platform API 不兼容 |
| `12` | Buildpack API 不兼容 |
| `20-29` | 检测阶段(含 20 = 全部 detect 失败无报错,21 = 失败且至少一个 buildpack 报错) |
| `30-39` | 分析阶段 |
| `40-49` | 恢复阶段 |
| `50-59` | 构建阶段 |
| `60-69` | 导出阶段 |
| `70-79` | rebase 阶段 |
| `80-89` | 启动阶段 |
| `91-99` | extension / generation 阶段 |

**实用判据**:CI 里只要看到 `11` 或 `12`,就不是你的代码问题,是**版本对不上**——
优先检查 builder 里的 lifecycle 版本与 `CNB_PLATFORM_API` 是否匹配。

---

## 11. 坑与注意事项

| 坑 | 说明 | 应对 |
|---|---|---|
| **需要 Docker daemon 或 registry** | lifecycle 自身不产出镜像文件,要么连 daemon,要么推 registry | CI 里准备内网 registry;或用 `-layout` 导出 OCI layout 落盘 |
| **launcher 必须进镜像** | 镜像没 launcher 就起不来;规范要求 `/cnb/lifecycle/launcher` 或其符号链接作 `ENTRYPOINT` | 别手工删 `/cnb` 目录;改镜像要用 rebase 而非重建 |
| **rebase 会失败** | `io.buildpacks.rebasable=false` 时 `rebaser` 直接失败 | 确认 run image 的 ABI 兼容性承诺;必要时 `-force` 但要人工评审 |
| **rebase 可能移除 OS 包** | 规范允许平台在检测到包减少时拒绝 rebase | 跨大版本换 run image 前先在预发验证 |
| **`detect` 退出码 100 vs 其它** | 100 = 不支持(继续试下一组),其它非零 = 错误 | 自研 buildpack 时严格用 100 表示「不归我管」 |
| **`optional` 的语义** | `optional=true` 的 buildpack detect 失败会被剔除,不是整体失败 | 用它做「可选增强」,别用它做「必需依赖」 |
| **层内容不从上版镜像恢复** | 只从 cache 恢复 | 想加速必须配 `CNB_CACHE_IMAGE` 或 cache 目录 |
| **digest 可能不一致** | 经 daemon 中转会改变 digest | 流水线直接推 registry,不要 `docker save` 再 `push` |
| **不可复现的 buildpack** | lifecycle 管不了 buildpack 内部产物 | 自研 buildpack 时自己固定时间戳与排序 |
| **`process` 与 `exec-env` 不匹配** | 当前执行环境没有可用 process → 启动失败 | 起容器前确认 `CNB_EXEC_ENV` 与 process 的 `exec-env` 声明一致 |

---

## 12. 延伸阅读

- 规范:[buildpacks/spec](https://github.com/buildpacks/spec)
  - [platform.md](https://github.com/buildpacks/spec/blob/main/platform.md)(当前 Platform API 0.15)
  - [buildpack.md](https://github.com/buildpacks/spec/blob/main/buildpack.md)(当前 Buildpack API 0.12)
  - [image_extension.md](https://github.com/buildpacks/spec/blob/main/image_extension.md)(extension 机制)
- 源码:[buildpacks/lifecycle](https://github.com/buildpacks/lifecycle) ·
  release 镜像 `buildpacksio/lifecycle:0.21.31` ·
  [pkg.go.dev](https://pkg.go.dev/github.com/buildpacks/lifecycle)
- 平台实现:[buildpacks/pack](https://github.com/buildpacks/pack)(CLI) ·
  [buildpacks-community/kpack](https://github.com/buildpacks-community/kpack)(K8s 控制器) ·
  [tektoncd/catalog task buildpacks](https://github.com/tektoncd/catalog/tree/main/task/buildpacks) ·
  [GoogleCloudPlatform/buildpacks](https://github.com/GoogleCloudPlatform/buildpacks)(GCP 自家 builder)
- 镜像层操作库:[imgutil.md](imgutil.md)
- 企业落地:[enterprise-image-build.md](enterprise-image-build.md) —— 把 CNB 逻辑搬进企业内部构建流水线
