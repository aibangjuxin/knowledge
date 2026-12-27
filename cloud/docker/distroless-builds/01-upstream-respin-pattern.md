# 上游组件的"内部再分发"模式 —— 通用骨架、场景差异与 Go 专属机制

> **这份文档要回答的问题**
>
> 1. 我要接管的不只是 Gatekeeper（OPA），还有 Argo CD，甚至更多上游组件。
>    **是不是每个场景都要重新设计一套？**
> 2. **Git 仓库里的文件和目录到底该怎么定义？** 有没有可复制的模板？
> 3. 上游修得慢时，怎么在内部**快速修 CVE**？
> 4. **Go 到底特殊在哪？** `go.mod` / `go.sum` 怎么工作，怎么用来修 CVE？

> **TL;DR**
>
> ★ **不需要每个场景重新设计。** 有一副**通用骨架**（六段式流水线 + 四条正交轴），
> 场景差异被压缩进 **4 个变量**里（是不是 Go / 源码怎么取 / 产物形态 / 运行时需要什么）。
>
> ★ **Git 仓库结构是这套设计的直接投影**：一个仓库 = 一个组件，
> 里面固定 6 类文件（版本事实 / 工序单 / 构建脚本 / 补丁 / 镜像定义 / 证据）。
>
> ★ **Go 的特殊性集中在"依赖缝"**：
> MVS + `replace` 让"不改上游一行代码就能换依赖版本"成为可能，
> 这是**内部快速修 CVE 的最强杠杆**——但它有 5 个必须知道的陷阱。

---

## 1. 通用骨架：六段式流水线

不管上游是什么（Go / Java / Node / 静态二进制），
一条"上游 → 我方定制产物"的流水线都是这六段：

```mermaid
flowchart LR
    S0["S0 触发与编排<br/>谁在什么时候开始"] --> S1["S1 取源码<br/>把上游变成可写的工作副本"]
    S1 --> S2["S2 依赖治理<br/>改版本 / 换来源 / 打补丁"]
    S2 --> S3["S3 构建产物<br/>编译 / 打包 / 组装镜像"]
    S3 --> S4["S4 扫描与门禁<br/>不通过就停在这"]
    S4 --> S5["S5 证据与发布<br/>归档 + 打标签 + 交付"]
```

| 段 | 输入 | 核心动作 | 失败语义 | 典型产物 |
|---|---|---|---|---|
| **S0 触发与编排** | 仓库某个分支的 push / 定时器 | clone 到工作目录 | **静默不触发**（最难发现的一类失败） | 一次 build 记录 |
| **S1 取源码** | "上游坐标"（tag / commit / 校验和） | 按坐标取回**并验明正身** | 校验不符 → 立即失败 | 可写源码副本 |
| **S2 依赖治理** | 依赖覆盖表 / 补丁集 | 改依赖版本、应用源码补丁 | 覆盖未生效 → 失败（必须断言） | 改写后的依赖清单 |
| **S3 构建产物** | 源码 + 工具链 + 基础镜像 | 编译 → 打包 → 组装 → 冒烟 | 编译/冒烟失败 → 不推送 | 镜像（+ manifests） |
| **S4 扫描与门禁** | 候选产物 | 扫描 → 判定 | **不通过 → 只留候选，不发正式版** | 扫描报告 |
| **S5 证据与发布** | 全部事实 | 归档证据 → 打正式标签 → 交付 | 归档失败 → 视同发布失败 | 证据包 + 正式标签 |

> ★ **这六段对所有上游都是一样的**。
> 真正随场景变化的只有下面 4 个变量。

---

## 2. 决定一切差异的 4 个变量

| # | 变量 | 影响什么 | 取值 |
|---|---|---|---|
| **V1** | **上游是不是 Go** | 有没有"依赖缝"；能不能不 fork 就换依赖 | ✅ Go / ❌ 非 Go |
| **V2** | **上游源码怎么取得** | "上游坐标"长什么样；能不能拿到内容校验和 | Go module proxy / git tag / tarball / 包管理器 / 源码镜像 |
| **V3** | **产物形态** | 流水线是 1 条还是多条；S3/S4 怎么做 | 单镜像 / 多镜像 / 镜像+manifests / CLI 单文件 / 二进制 |
| **V4** | **运行时需要什么** | 基础镜像能不能 distroless；OS 层 CVE 面多大 | 纯静态 / 需要 CA 证书 / 需要 git / 需要 helm / 需要 shell |

### 4.1 两个真实场景填进去这张表

| | **Gatekeeper（OPA）** | **Argo CD** |
|---|---|---|
| **V1** 上游语言 | ✅ Go（模块 `github.com/open-policy-agent/gatekeeper/v3`） | ✅ Go（模块 `github.com/argoproj/argo-cd/v2`） |
| **V2** 源码取得 | Go module proxy，取模块 zip + `h1:` 校验和 | 同左（同一套机制） |
| **V3** 产物形态 | **单镜像**（+ 可选 CRD 镜像）+ `gator` CLI | **单镜像**（内含 helm/kustomize）+ **manifests**（install.yaml/CRDs）+ **CLI 单文件** |
| **V4** 运行时需要 | 纯静态 Go → **可以用 distroless** | 需要 git / helm / kustomize / gpg → **必须完整发行版（Ubuntu 24.04）** |
| 角色切分 | 一个二进制 `manager` + `--operation` flag | 一个二进制 `argocd` + 9 个 symlink（argv[0]） |
| **OS 层 CVE 面** | ≈ 0 | **大** |
| **依赖缝权重** | 高（OPA 是核心） | 中（依赖树更大，但 helm/kustomize 不是 Go 依赖，go.mod 管不到） |
| 特殊产物 | CRD 镜像 | **manifests**（要决策是否一并产出） |

> ★ **看这张表就能明白**：
> 两个场景**共用同一副骨架**，只是 4 个变量的取值不同。
> **新增一个上游组件 = 填这张表，不是重新设计流水线。**

---

## 3. ★ 四条正交的轴（决定 Git 仓库结构的根本原因）

流水线能做成"加一个组件就多一份配置"而不是"多一套脚本"，
靠的是把**四类东西彻底分开**：

| 轴 | 回答的问题 | 载体 | 变更频率 |
|---|---|---|---|
| **版本轴** | "这个产物里**是什么**？" | `versions.conf` | 每次 CVE 修复 / 升级 |
| **执行轴** | "**怎么**做出来？" | `scripts/*.sh` | 极少变 |
| **证据轴** | "**凭什么**相信它？" | `evidence/` + 对象存储 | 每次构建产出 |
| **发布轴** | "**谁**被批准对外用？" | 标签（候选 / 正式） | 每次发布 |

> ★ **这张表就是 Git 目录结构的来源**：
> 四条轴各对应仓库里的一类目录/文件，**互不干扰**。
>
> - 改版本轴 → 只动一个文件 → **一个 PR，秒级**
> - 改执行轴 → 动脚本 → 要完整回归
> - 改证据轴 → 动归档配置
> - 改发布轴 → 动 tag 逻辑
>
> **这就是"每天自动重建"能被安全做到的底层原因**：
> 重建只产生新的**候选**，正式标签的推进仍由**门禁**说了算。

---

## 4. Git 仓库的标准结构（可复制模板）

### 4.1 单组件仓库（推荐：一个上游组件 = 一个仓库）

```text
<component>-image-build/              # 例：gatekeeper-image-build
├── versions.conf                    # ★ 版本事实（V1/V2/V4 的全部取值）
├── ci/
│   ├── <component>.trigger.yaml      # ① 触发器定义（给 gcloud 看）
│   ├── <component>.cloudbuild.yaml   # ② 构建配置（给 Cloud Build 看）
│   └── <component>.scheduled.yaml    # ③ 定时触发器（每日重建）
├── scripts/
│   ├── lib.sh                        # 公共工具
│   ├── 10-fetch-source.sh            # S1
│   ├── 20-apply-overrides.sh         # S2
│   ├── 30-build-artifact.sh          # S3
│   ├── 40-publish-and-gate.sh        # S4
│   └── 50-collect-evidence.sh        # S5
├── docker/
│   └── Dockerfile.<runtime>          # 镜像定义（缝 3）
├── patches/                          # 源码缝（可选）
│   ├── 0001-<what>.patch
│   └── README.md                     # ★ 怎么写 patch + 技术债说明
├── evidence/                         # 证据落地（或只上传对象存储）
└── README.md                         # 这个组件的定制说明 + 已知限制
```

### 4.2 每类文件放什么 / 不放什么

| 文件 | **放** | **不放** |
|---|---|---|
| `versions.conf` | 上游坐标 + 校验和 + 依赖覆盖表 + 工具链版本 + 基础镜像 digest | 任何命令、任何逻辑（它是**声明**不是脚本） |
| `*.trigger.yaml` | 触发条件 + 默认 substitutions | 构建步骤 |
| `*.cloudbuild.yaml` | 步骤顺序 + 镜像 + 环境变量 | 版本号、依赖列表 |
| `scripts/*.sh` | **怎么做** | **做的是什么版本**（版本一律从 versions.conf 读） |
| `Dockerfile` | 怎么组装运行时 | 版本号（用 build-arg 注入） |
| `patches/*.patch` | 对上游源码的差异 | 依赖版本（那是 versions.conf 的事） |
| `evidence/` | 本次构建的事实 | 跨构建的状态 |

### 4.3 三条硬性规范

| 规范 | 理由 |
|---|---|
| **版本号只允许出现在 `versions.conf` 一处** | 否则"这个镜像是什么版本"无法回答，追溯链断裂 |
| **`versions.conf` 必须 `CODEOWNERS` 强制评审** | 它如果是 bash 片段就能执行任意命令 → 它是**代码**不是配置 |
| **脚本里不许硬编码上游版本 / 基础镜像 tag** | 定时重建会产出无法复现的产物 |

### 4.4 多组件怎么组织？

| 方案 | 适用 | 代价 |
|---|---|---|
| **每个组件一个仓库**（推荐） | 组件的版本节奏/责任人不同 | 仓库多 |
| 一个仓库多个组件目录 | 组件少、强相关、改动同步 | `versions.conf` 要分层；构建配置容易互相污染 |
| 一个 monorepo | 需要原子地升级多个组件 | 上游升级节奏不同就会互相阻塞 |

> ★ **判断标准**：**组件的版本节奏是否一致**。
> Gatekeeper（准入侧）和 Argo CD（交付侧）节奏完全不同 → **分两个仓库**。

---

## 5. ★ Go 专属机制（本章是重点）

> 这一章回答：**Go 项目里，`go.mod` 到底怎么工作，以及怎么用它修 CVE。**
> 非 Go 上游没有这一层——这是"上游是不是 Go"（V1）带来的**最大差异**。

### 5.1 两个文件分别是什么

| 文件 | 内容 | 谁生成 | 谁读 |
|---|---|---|---|
| **`go.mod`** | **声明**：模块路径、Go 版本、**依赖清单**（最低版本约束）、replace/exclude 等指令 | 人写 + `go mod tidy` 维护 | Go 工具链 |
| **`go.sum`** | **校验和清单**：每个模块 zip 的 `h1:` 和每个 `go.mod` 的 `h1:` | `go mod download` / `go mod tidy` | Go 工具链（校验用） |

```bash
# 一个真实的 go.mod（gatekeeper v3.24.0 的开头）
module github.com/open-policy-agent/gatekeeper/v3

go 1.26.0

require (
    github.com/open-policy-agent/opa v1.23.0     # ← 声明"我需要 ≥ v1.23.0"
    github.com/spf13/cobra v1.10.2
    ...
)

require (
    golang.org/x/net v0.63.0 // indirect          # ← 间接依赖（被别的依赖拉进来的）
    ...
)
```

★ **关键认知**：
`go.mod` 里的版本是**"最低要求"，不是"实际用的"**。
实际用的是**依赖图里所有要求的最大值**——这就是 MVS。

### 5.2 MVS（最小版本选择）：整件事的核心

```mermaid
flowchart LR
    A["主模块<br/>require OPA v1.23.3"] --> M["MVS 计算"]
    B["依赖 X<br/>require OPA v1.23.0"] --> M
    C["依赖 Y<br/>require OPA v1.22.1"] --> M
    M --> R["选中 OPA v1.23.3<br/>(所有要求里的最大值)"]
```

**规则只有一句**：*每个模块，最终选取依赖图中所有"最低版本要求"的**最大值***。

> ★ **这条规则是 Go 生态最重要的性质之一**：
>
> - **上游不配合也能换版本** → 只要在**主模块**里把 `require` 抬到更高，
>   MVS 就会选它，**不需要上游发版、不需要改上游一行代码**。
> - 这就是"**不 fork 也能做定制**"的技术基础，也是内部快速修 Go CVE 的最强杠杆。

### 5.3 四个指令的区别（最容易搞混）

| 指令 | 语义 | 力度 | 什么时候用 |
|---|---|---|---|
| `require mod vX` | "我需要 ≥ vX" | **协商**（MVS 可能选得更高） | ★ **首选**：上游已发版，我们只是没升 |
| `replace mod => mod vX` | "**强制**用 vX，不看 MVS" | **强制** | MVS 把你的 `require` 顶掉了；或要指向内部 fork |
| `exclude mod vX` | "这个版本别用" | 排除 | 某个版本有严重 bug，MVS 会选中它 |
| `retract` | "这些版本别用了"（给**下游**看） | 声明 | 你是上游时 |

> ★ **一句话区分**：
> **`require` 是协商，`replace` 是强制。**
> 优先用 `require`；被 MVS 顶掉时再用 `replace`。

### 5.4 三个常用命令各干什么

| 命令 | 干什么 | 用在哪一段 |
|---|---|---|
| `go mod download -json mod@ver` | 下载并**打印** `Sum` / `GoModSum` / `Origin.Hash` | **S1 取源码**（拿校验和） |
| `go mod tidy` | 依据实际 import **增删**依赖、重写 `go.sum` | **S2 依赖治理** |
| `go mod verify` | 校验模块缓存与 `go.sum` 一致 | **S2 末尾**（防缓存被污染） |

> ★ **`go mod tidy` 是"清理"而不是"升级"**：
> 它会**删掉**没有被真实 import 的 `require`。
> → 所以"我 `-require` 了一个模块，结果 tidy 后它不见了"=
> **那个模块根本不在依赖链里，你的覆盖是无效的**（这是最常见的"改了没用"原因）。

### 5.5 ★ 修一个 Go CVE 的完整命令序列

场景：扫描器报 `golang.org/x/net` 有 CVE。

```bash
# ── 1) 定位：这个 CVE 影响谁？────────────────────────────
# 源码级扫描（Go 原生工具，需要源码而不是二进制）
govulncheck ./...
# 产物里其实装了哪些版本，用这个确认
go version -m /path/to/binary | grep 'golang.org/x/net'

# ── 2) 查修复版本 ────────────────────────────────────────
go list -m -versions golang.org/x/net
# → golang.org/x/net v0.61.0 v0.62.0 v0.63.0 v0.64.0 ...

# ── 3) 在【主模块】里抬版本（不改上游任何一行代码）──────
go mod edit -require=golang.org/x/net@v0.64.0

# ── 4) 重新解析依赖图 ────────────────────────────────────
go mod tidy

# ── 5) ★ 断言覆盖真的生效（MVS 可能顶掉你！）────────────
go list -m -f '{{.Version}}' golang.org/x/net
#   期望 v0.64.0
#   若得到更高版本 → 说明有别的依赖要求更高（可能是好事，要人工判断）
#   若得到 <missing>  → 覆盖无效（该模块不在依赖链里）

# ── 6) 校验模块缓存与 go.sum 一致 ────────────────────────
go mod verify

# ── 7) 编译 + 冒烟（跨架构 + 静态链接）──────────────────
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -o /tmp/out .
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -o /tmp/out-arm64 .

# ── 8) ★ 把【最终】的依赖清单归档（不是上游那份！）──────
cp go.mod evidence/go.mod.resolved
cp go.sum evidence/go.sum.resolved
```

> ★ **第 5 步是最容易被跳过、也最致命的一步**：
> 少了它，你会以为"改了版本"，但产物里其实还是旧版。

### 5.6 ★ 上游还没修怎么办？（内部快速修复的两条路）

这是"开源修复慢，我们要先修"的正解。**按优先级**：

| 路线 | 做法 | 适用 | 代价 |
|---|---|---|---|
| **① 抬版本（首选）** | 上游**已发版**，我们没升 → `go mod edit -require` | CVE 已在某个已发布版本里修好 | 零代码改动，最快 |
| **② 内部 fork + replace** | 上游**还没修** → 内部维护一个补丁版模块，`replace` 指过去 | 上游未发版 / 修复有争议 | ★ 要维护 fork；`replace` 是强制手段，要盯 MVS 冲突 |
| **③ 源码 patch** | 直接给上游源码打补丁 | 改动小、且不涉及依赖 | patch 会随上游演进而腐化 |

**路线 ② 的完整写法**：

```bash
# 内部 fork 放在私有模块仓库里（例如 internal.example.com/team/x-net）
go mod edit -replace=golang.org/x/net=internal.example.com/team/x-net@v0.64.0-internal.1

# 私有模块必须能被解析：走私有代理、跳过公共 checksum database
export GOPRIVATE='internal.example.com/*'
export GONOPROXY='internal.example.com/*'
export GONOSUMDB='internal.example.com/*'
export GOPROXY='https://internal-athens.example.com/goproxy,direct'

go mod tidy
go list -m -f '{{.Path}} {{.Version}} => {{with .Replace}}{{.Path}} {{.Version}}{{end}}' golang.org/x/net
```

> ⚠️ **私有模块的校验和从哪来？**
> 公共模块靠 `sum.golang.org`（透明日志、不可变），**私有模块没有这层保护**。
> → 内部必须自己钉：把私有模块的 `h1:` 也写进 `versions.conf`，构建时比对。
> **否则"私有依赖"就是整条供应链最薄弱的一环。**

### 5.7 Go 环境变量速查

| 变量 | 作用 | 忘了设会怎样 |
|---|---|---|
| `GOPROXY` | 模块代理链 | 内网拉不到公网依赖 |
| `GONOPROXY` | 这些前缀不走 `GOPROXY` | 私有模块被发到公共代理 |
| `GOSUMDB` | 校验和数据库（默认 `sum.golang.org`） | —— |
| `GONOSUMDB` | 这些前缀不查 checksum database | 私有模块 `checksum mismatch` |
| `GOPRIVATE` | 同时作用于上面两个的通配前缀 | —— |
| `GOFLAGS` | 例如 `-mod=mod` / `-mod=vendor` | 默认 `-mod=readonly`：需要改 go.mod 时**构建直接失败** |
| `GOMODCACHE` | 模块缓存目录 | 缓存被污染时 `go mod verify` 会报出来 |

> ★ **`GONOSUMDB` 和 `GOPRIVATE` 是两个仓库各自独立的一套**，
> 但**规则表（哪些代号可留、哪些必须换）两个仓库共用**——
> 定制镜像的仓库里如果出现内部域名/代号，一样会被脱敏闸门拦下。

### 5.8 Go 专属陷阱清单

| # | 陷阱 | 现象 | 对策 |
|---|---|---|---|
| **1** | `go mod tidy` 删掉无效覆盖 | 改完版本，产物里还是旧版 | **断言**（`5.5 第 5 步） |
| **2** | **MVS 反向抬升** | 你要 v0.64.0，实际用了 v0.70.0 | 人工判断；必要时改用 `replace` 强制 |
| **3** | `tidy` 需要网络 | 内网构建卡死 | 内部 Athens 代理；或 vendoring |
| **4** | `-mod=readonly`（默认） | 构建报 "missing go.sum entry" | 设 `GOFLAGS=-mod=mod`，或先跑 `tidy` |
| **5** | **内嵌二进制不是 Go 依赖** | Argo CD 里的 helm/kustomize 有 CVE，但 `go.mod` 管不到 | 单独管（换二进制/换基础镜像），别指望 `go mod tidy` |
| **6** | `go` 指令决定最低工具链 | 本地 Go 太旧直接报错 | `versions.conf` 里钉工具链版本；上游要求 `go 1.26.0` 就不能低于它 |
| **7** | 私有模块无 checksum database | 校验和缺失/不一致 | 自己钉 `h1:` |
| **8** | 交叉编译产物不能本机冒烟 | 冒烟测试"失败"其实是架构/OS 不匹配 | 按 OS+架构双重判断跳过 |
| **9** | 路径泄漏进二进制 | 二进制里带构建机路径 | `-trimpath`（顺带提升可复现性） |

### 5.9 什么时候需要 vendoring？

| 场景 | 建议 |
|---|---|
| 内网离线构建 | ✅ `go mod vendor` + `go build -mod=vendor` |
| 供应链审计要求"依赖全在仓库里" | ✅ vendor 目录进仓库，`go.sum` 变成 `vendor/modules.txt` |
| 日常 CI | ❌ 不用——vendor 目录巨大、上游升级要重新生成，徒增维护成本 |

> ★ **vendor 目录进仓库 = 把依赖快照也纳入版本控制**。
> 这让"这份二进制到底用了什么依赖"**完全可离线核对**——
> 是 `evidence` 轴最彻底的一种做法，代价是仓库体积和升级摩擦。

---

## 6. 决策树：接一个新的上游组件，按什么顺序设计

```mermaid
flowchart TD
    A["新上游组件"] --> B{"是 Go 吗？"}
    B -->|是| C["S1 用 go mod download -json 取源码<br/>坐标 = module path + tag + h1"]
    B -->|否| D["S1 用 git tag / tarball / 包管理器<br/>坐标 = tag + commit（校验和另想办法）"]
    C --> E{"产物形态？"}
    D --> E
    E -->|单镜像| F["S3: 编译 → 组装 → 冒烟"]
    E -->|镜像+manifests| F2["S3 + 额外产出 manifests"]
    E -->|CLI 单文件| F3["S3: 只产出二进制 + 分发脚本"]
    F --> G{"运行时需要外部工具吗？"}
    F2 --> G
    F3 --> G
    G -->|"不需要（纯静态）"| H["基础镜像 = distroless/static<br/>OS 层 CVE ≈ 0"]
    G -->|"需要 git/helm/CA/证书"| I["基础镜像 = 完整发行版<br/>OS 层 CVE 是主战场"]
    H --> J["写 versions.conf → 写脚本 → 跑通 S1-S3"]
    I --> J
    J --> K["接 S4 扫描门禁 → S5 证据与发布"]
```

**六个必须回答的问题**（= 4 个变量 + 2 个决策）：

1. 上游是什么语言？（→ 有没有依赖缝）
2. 上游坐标怎么表达？（→ `versions.conf` 的前几行）
3. 产物有几种形态？（→ 流水线是 1 条还是多条）
4. 运行时需要什么？（→ 基础镜像能不能 distroless）
5. **我们要改上游吗？改在哪一层？**（→ 依赖缝 / 源码缝 / 镜像缝）
6. **谁来批准发布？**（→ 门禁在哪个系统里）

---

## 7. 反模式清单

| # | 反模式 | 为什么错 | 正确做法 |
|---|---|---|---|
| 1 | **把上游源码 vendored 进内部仓库再改** | 变成 fork；升级要 merge；审计看不出哪些是上游的 | 取模块 + 校验和 + 覆盖/patch |
| 2 | **每次都手工改 Dockerfile 里的版本号** | 无法回答"这个镜像是什么版本"；追溯链断裂 | 版本只在 `versions.conf` 一处 |
| 3 | **用可变 tag 当发布标签** | 今天构建的和集群里跑的可能不是一个 | 集群侧引用 **digest**；正式标签只当指针 |
| 4 | **跳过"覆盖是否生效"的断言** | 改了版本但产物没变（tidy 删掉了） | 每次 tidy 后断言 |
| 5 | **把 `versions.conf` 当配置随便改** | 它是 bash 片段 = 可执行代码 | CODEOWNERS + 代码级 review |
| 6 | **扫描不通过还留着正式标签** | 坏镜像已经能被引用 | 候选/正式两段式，门禁不过只留候选 |
| 7 | **证据只留在 Cloud Logging** | 会过期，审计时没了 | 落对象存储，保留期可配 |
| 8 | **每个上游组件各写一套脚本** | N 个组件 = N 套要维护的流水线 | 一副骨架，差异只体现在 `versions.conf` |
| 9 | **每日重建自动推正式标签** | 无人值守地推坏镜像 | 定时器只产候选，正式标签由门禁推进 |
| 10 | **以为 `go mod tidy` 能升版本** | tidy 只增删，不升 | 升版本要显式 `-require` |

---

## 8. 相关文档

### 本仓库（knowledge）

| 文档 | 关系 |
|---|---|
| [../multistage-builds/distroless.md](../multistage-builds/distroless.md) | ★ distroless 镜像家族、EOL、迁移 playbook（本篇 V4 的基础） |
| [../multistage-builds/multistage-build-concepts.md](../multistage-builds/multistage-build-concepts.md) | 多阶段构建与 distroless 的概念澄清 |
| [../byoc/dockerfile-templates.md](../byoc/dockerfile-templates.md) | Go / Python / Node 的 Dockerfile 模板（`3 的镜像定义部分） |
| [../../develop/go/Dockerfile](../../../develop/go/Dockerfile) | ★ 一个真实的 Go 多阶段 Dockerfile：`go mod download` 单独分层做缓存 |
| [../../develop/go/go.mod](../../../develop/go/go.mod) | 一个真实的 `go.mod`：主依赖 + 一堆 `// indirect` |

### 另一个仓库（gcp）—— 两个已完成的真实案例

| 文档 | 关系 |
|---|---|
| `gcp/compute/gke/opa-gatekeeper/build/README.md` | ★ **案例 A（Gatekeeper/OPA）**：通用骨架的完整落地 + POC |
| `gcp/compute/gke/opa-gatekeeper/build/06-gatekeeper-manager.md` | 上游的"主二进制"概念（`V3 产物形态的判断依据） |
| `gcp/compute/gke/opa-gatekeeper/build/04-source-intake-and-internal-code-entry.md` | ★ **三道缝**（依赖缝 / 源码缝 / 镜像缝） |
| `gcp/compute/gke/opa-gatekeeper/build/05-cve-violation-fastfix-playbook.md` | ★ **CVE 分诊表 + 每日重建** |
| `gcp/platform/gitops/argocd-topics/build/01-argocd-main-binary.md` | ★ **案例 B（Argo CD）**：同一个骨架下的另一个组件 |

> ★ **两个案例的完整流水线文档在另一个仓库**（`gcp`）。
> 本篇是**把它们抽象成可复用方法论**的那一层。
