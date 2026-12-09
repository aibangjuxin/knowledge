# distroless × CNB / buildpacks —— 让「统一基础镜像」和「统一构建治理」合成一件事

> **一句话结论**：在 CNB 体系里，**distroless 的位置是 `run image`**（运行底座）。
> 它的价值不在于「省几 MB」，而在于**它把「ABI 兼容性」这件事变得可控**——
> 而 ABI 兼容性正是 `rebase`（不重建应用就换底座）成立的前提。
> **有了 distroless 底座 + 一次构建一次扫描，CVE 修复就能从「重建全部应用」降级为「批量 rebase」。**

配套阅读：[../buildpacks/lifecycle.md](../buildpacks/lifecycle.md)（规范细节）·
[../buildpacks/enterprise-image-build.md](../buildpacks/enterprise-image-build.md)（企业落地）·
[01-what-is-distroless.md](01-what-is-distroless.md)（概念）· [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md)（CI）

---

## 1. 在 CNB 里，三个角色的分工

```
┌──────────────────────────────────────────────────────────────────┐
│  build image（构建环境）                                          │
│    完整发行版 + 工具链：JDK / go / node-gyp / npm / pip …        │
│    ★ 不进最终镜像                                                 │
├──────────────────────────────────────────────────────────────────┤
│  run image（运行底座）  ← ★ distroless 在这里                     │
│    glibc / libssl / CA / tzdata / nonroot 用户                    │
│    ★ 进最终镜像，作为最底层                                        │
├──────────────────────────────────────────────────────────────────┤
│  app image（产物）                                                │
│    你的应用 + buildpack 提供的 launch 层 + launcher                │
└──────────────────────────────────────────────────────────────────┘
```

**「distroless + buildpacks」这个组合解决的是同一个问题的两半**：

| 问题 | distroless 解决的那一半 | buildpacks 解决的那一半 |
|---|---|---|
| **基础镜像不统一** | 提供一个**足够小、足够稳定、可长期维护**的底座 | 把「用哪个底座」这个决定**钉在一个 builder 镜像的 digest 上** |
| **CVE 修复要重建所有应用** | 底座小 → 换底座的影响面小 | `rebase` 机制 → **应用层 diffID 不变，不用重新构建** |
| **构建策略散落各仓库** | —— | 构建步骤从 repo 挪进 builder，版本化、可审计 |
| **合规规则靠人 review** | —— | 自研 buildpack 把规则变成**构建期硬门禁** |

---

## 2. distroless 作为 run image：规范要求 vs 实际满足情况

CNB 规范对 run image 有硬性要求。拿**实测的 `gcr.io/distroless/base-debian13:latest`（amd64）配置**逐条对照：

> 实测数据（2026-12 直接读 registry 的 config blob）：
> `User=0` · `Entrypoint=null`（空 vector）· `Cmd=null` · `WorkingDir=/` ·
> `Env=[PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin, SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt]` ·
> 无 labels · **17 层**（每个 Debian 包一层）

| 规范要求 | distroless 是否满足 | 说明 |
|---|---|---|
| `Env` 里 `PATH` 必须有效或显式置空 | ✅ | `PATH=/usr/local/sbin:...:/bin` 标准值 |
| `User` 应与 build image **不同 UID** | ⚠️ **需处理** | distroless `latest` 是 `User=0`（root）。要用 `:nonroot` 变体（UID 65532），或自建 run image 时改 `User` |
| 必须维护 **ABI 兼容性** | ✅ **天然满足** | 见 §3 |
| 建议打 `io.buildpacks.rebasable=true` | ❌ **上游没打** | **需要自建 run image 时自己加**（§5.2） |
| `Entrypoint` 约定 | ✅ 空 vector | 与上游 README 一致：static/base/cc 的 entrypoint 是空 vector |

> **⚠️ 关键结论**：**直接用 `gcr.io/distroless/*` 当 run image 是「八成可用」**——
> ABI 兼容天然满足、PATH 正常、entrypoint 干净；
> 但 `rebasable` label **上游没有**，意味着**直接用官方镜像做 run image，
> `pack rebase` 会因为缺少该 label 而失败或需要 `-force`**。
> 想拿到完整的 rebase 能力，**必须自建一层 run image**（§5.2）。

---

## 3. ABI 兼容性承诺：到底承诺了什么

规范原文：run image 作者**必须维护 ABI 兼容**——新版本 run image 不能破坏已有 app layer 的行为。

**翻译成具体的东西**，就是这几条不能变：

| 维度 | 含义 | distroless 的实际情况 |
|---|---|---|
| **glibc 主版本** | `libc.so.6` 的符号版本不能被删 | Debian 13 = glibc 2.38；**跨 Debian 大版本会破坏**（glibc 2.36 → 2.38 是兼容方向，反之不兼容） |
| **已导出符号集** | 新版 glibc 不能移除旧符号 | Debian 遵循符号版本策略，安全更新不删符号 |
| **库路径与 soname** | `/usr/lib/x86_64-linux-gnu/libssl.so.3` 这类路径不能挪 | Debian 包路径稳定（13 起是 UsrMerge，但 `/usr` 内路径一致） |
| **默认配置** | `/etc/ssl/certs/ca-certificates.crt` 必须在（很多程序硬编码这个路径） | ✅ distroless 保留了它，还设了 `SSL_CERT_FILE` 环境变量 |
| **时区数据** | `/usr/share/zoneinfo` 必须在 | ✅ distroless 带 tzdata |

> **⚠️ 最大的 ABI 风险不是 CVE 修复，而是「Debian 大版本升级」**：
> `-debian12` → `-debian13` 是 **glibc 升级**，
> 老的 app layer（编译于 glibc 2.36）**在新底座上能跑**（向前兼容），
> 但如果你的应用需要新 glibc 的符号而底座还是旧的，就会失败。
> 所以：**大版本迁移要么重建应用，要么确认新底座 ≥ 应用需求**。

---

## 4. rebase：什么时候成立、什么时候不成立

```
应用层（app + launch layers） ──┐
                                ├──▶ 新镜像 = 新 run image 的层 + 原应用层（diffID 不变）
新 run image 的层 ─────────────┘
```

### 4.1 rebase 成立的三个前提

| # | 前提 | 怎么保证 |
|---|---|---|
| 1 | app image 的 label `io.buildpacks.rebasable` = `true` | export 时没用 image extension 改过 run image。**上游 distroless 没打这个 label → 必须自建 run image** |
| 2 | 新旧 run image **ABI 兼容** | 同一 Debian 大版本内满足；跨大版本要验证 |
| 3 | 规范允许平台在 **rebase 会移除 OS 包**时直接让 rebase 失败 | 大版本跨越先在预发验证 |

### 4.2 工作流

```
① 上游 distroless 或 Debian 出了安全更新
        │  （或：我们的 base 底座重建了）
        ▼
② 重建 run image（新的 base digest）
        │
        ▼
③ 对每个 app image 执行 rebase：
     pack rebase <app-image> <app-image> --run-image <new-run-image>
        │
        ▼
④ 应用层的 diffID 完全不变
   → 不用重新构建、不用重新跑测试、不用重新下载依赖
```

### 4.3 收益量化

> 一次 run image 重建 + N 次 rebase，**替代 N 次完整构建**。
> N 越大、构建越慢（Java/Node 尤其慢），收益越明显。
> 对 Java 服务：一次完整构建可能 5–15 分钟 + 依赖下载；
> rebase 通常在**秒级**完成。

### 4.4 但 rebase 不是万能的

| 情况 | 能 rebase 吗 | 说明 |
|---|---|---|
| 只是 Debian 安全更新（glibc/libssl 补丁） | ✅ | 正是 rebase 的主场景 |
| run image 换大版本（debian12 → debian13） | ⚠️ | 规范允许平台**因移除包而拒绝**；必须先验证 |
| app layer 里编进了 `.so`（动态链接库） | ⚠️ | 如果新底座的 glibc 移除了旧符号 → 运行时才炸。**rebase 阶段检不出来** |
| app image 用 image extension 改过 run image | ❌ | `rebasable` 会是 `false` |
| app image 是 Dockerfile 建的 | ❌ | 没有 CNB 的 layer metadata，rebase 根本不适用 |

> **最后一条很重要**：**Dockerfile 产出的镜像享受不到 rebase**。
> 这也是「CNB + distroless」组合的价值所在——**两件事必须一起做才有乘数效应**。
> 详见 [../buildpacks/enterprise-image-build.md](../buildpacks/enterprise-image-build.md) §6「务实的中间路线」。

---

## 5. 自建 builder：怎么把 distroless 接进 CNB

### 5.1 builder 的三段拼装

```
builder 镜像
 ├── build image    ← 完整发行版 + 工具链（不出现在最终镜像）
 ├── run image      ← ★ distroless（或以它为底的自建 run image）
 ├── /cnb/buildpacks/  ← 官方语言栈 + 内部自研策略包
 └── /cnb/order.toml   ← 检测顺序（按项目类型选栈）
```

### 5.2 ★ 自建 run image：给 distroless 补上 CNB 需要的那几样

```dockerfile
# run.Dockerfile
FROM gcr.io/distroless/base-debian13@sha256:<pin-digest>
USER root
# ① 内部 CA（CNB 规范要求 run image 的信任链由自己负责）
COPY cacerts.crt /etc/ssl/certs/ca-certificates.crt
# ② 补一个非 root 用户（规范要求 run image 的 User 与 build image 不同 UID）
#    distroless :nonroot 变体已自带 65532
USER 65532
# ③ ★ 关键：打上 rebasable label，否则 pack rebase 不成立
LABEL io.buildpacks.rebasable=true
```

> **三条 CNB 规范硬要求**（run image）：
> ① `Env` 里 `PATH` 有效或显式置空 → distroless 天然满足；
> ② `User` 建议与 build image **不同 UID** → 用 `:nonroot` 或显式写 `USER 65532`；
> ③ **必须维护 ABI 兼容性** → 同一 Debian 大版本内维护；**大版本升级要评审**。
>
> 额外：建议打 `io.buildpacks.rebasable=true`（**上游 distroless 没打，必须自己加**）。

### 5.3 order.toml：按项目类型选栈

```toml
# builder 镜像里的 /cnb/order.toml
[[order]]
[[order.group]]
id = "<internal>/platform-java"          # 先装内部 JRE
[[order.group]]
id = "paketo-buildpacks/java"            # 再由官方 buildpack 编译打包
[[order.group]]
id = "<internal>/policy-license-check"   # 恒通过，做合规拦截
optional = true

[[order]]
[[order.group]]
id = "<internal>/platform-distroless"    # 精简运行时基线
```

### 5.4 与 kpack 的联动（自动重建）

```yaml
apiVersion: kpack.io/v1alpha2
kind: Image
metadata: {name: service-a, namespace: build}
spec:
  tag: <internal-registry>/<repo>/service-a
  builder:
    name: internal-builder
    kind: ClusterBuilder
  source:
    git: {url: https://git.internal.example.com/appteam/service-a.git, revision: main}
  cache:
    registry: {tag: <internal-registry>/cache/service-a:latest}
  cosign:
    annotations: [{name: buildNumber, value: "1"}]
```

**kpack 的杀手锏**：`Image` 资源会**监视源码变化**，也**监视 builder 里的 buildpack / stack 变化**，
自动触发重建。

> **这意味着**：**我们自建 run image（distroless 底座）一升级，所有应用自动重编**——
> 整个过程是**声明式**的，不需要写 CI 脚本。
> 这是「distroless + CNB + kpack」三者组合的最大价值：
> **底座升级 → 全量应用自动重建**，而这正是 CVE 批量修复的落地形态。

---

## 6. 内部 buildpack 与 distroless 的配合

自研 buildpack 是「**把公司规定变成构建期硬门禁**」的载体（详见 [../buildpacks/enterprise-image-build.md](../buildpacks/enterprise-image-build.md) §4）：

| buildpack ID | 作用 | 与 distroless 的关系 |
|---|---|---|
| `<internal>/policy-license-check` | 依赖许可证白名单 | 失败即拦截构建（在镜像产出**之前**） |
| `<internal>/policy-dependency-source` | 依赖只允许来自内网源 | 同上 |
| `<internal>/policy-vulnerability-gate` | 高危 CVE 拦截 | 同上 |
| `<internal>/runtime-ca-certificates` | 注入内部 CA | 产出 `launch=true` 的 CA 层（因为 distroless 镜像里 CA 是构建期决定的） |
| `<internal>/runtime-entrypoint` | 统一启动包装 | 产出 `exec.d` 脚本 / launcher 层 |
| `<internal>/platform-distroless` | 精简运行时基线 | 提供静态链接依赖；`launch=true` |

> **一条关键推论**：**distroless 镜像里没有 shell，意味着「在运行期临时修一下」这条路彻底堵死**。
> 所以内部 buildpack 的价值被**放大**了——
> **凡是需要「所有服务都遵守」的规则，都必须做成 buildpack**，否则在 distroless 镜像里根本无处执行。

---

## 7. 决策表：什么时候用哪种组合

| 场景 | 建议 | 理由 |
|---|---|---|
| 已有大量 Dockerfile 应用，只想统一底座 | **Dockerfile + distroless**（run image 只做底座） | 迁移成本最低；但**享受不到 rebase** |
| 想统一构建治理 + 统一底座 + 想要批量修 CVE | **CNB + 自建 run image（distroless 底座）** | 三个收益叠加；成本是需要建 builder 与内部 buildpack |
| 团队 1–2 人、镜像种类少 | **Dockerfile** | 建 builder 的维护成本远超收益 |
| 需要在运行期交互式排障 | **不要 distroless**（或用 `:debug` 变体） | 没有 shell |
| 服务需要频繁改配置 | **Dockerfile + distroless + ConfigMap 挂载** | 配置不入镜像，改配置不用重建 |
| Java 服务多、构建慢 | **CNB + rebase** | rebase 把「重建 N 个应用」降级为「重建 1 个底座 + N 次 rebase」 |

---

## 8. 坑与注意事项

| 坑 | 说明 | 应对 |
|---|---|---|
| **官方 distroless 没有 `rebasable` label** | 直接当 run image → `pack rebase` 失败 | **自建 run image** 并打 label（§5.2） |
| **官方 distroless `latest` 是 root（User=0）** | 规范建议 run image 用非 root UID | 用 `:nonroot` 变体或自建时改 `User` |
| **Debian 大版本升级 = glibc 升级** | 跨大版本可能移除包 → 规范允许 rebase 失败 | 预发验证；大版本单独一条流水线 |
| **动态链接的 app layer** | 新底座移除旧符号 → 运行时才炸 | rebase 后跑一次启动冒烟测试 |
| **build image 的 glibc 必须 ≥ run image** | 反了会起不来 | build image 与 distroless 同 Debian 大版本 |
| **distroless 没有 shell → buildpack 的 `exec.d` 脚本不能靠 shell** | `exec.d` 脚本会被执行 | 脚本用 `#!/bin/sh`？**不行**——要么用静态编译的二进制，要么用 shebang 指向存在的解释器。**这是自研 buildpack 最容易踩的坑** |
| **CNB 版本三轴** | lifecycle / Platform API / Buildpack API 各自独立升级 | 见 [../buildpacks/lifecycle.md](../buildpacks/lifecycle.md) §9 |
| **只配了 cache image 但 buildpack 没声明 `cache=true`** | 层内容不会被复用 | 自研 buildpack 明确标注 `[types]` 三个布尔 |

---

## 9. 速查卡

| 维度 | 事实 |
|---|---|
| distroless 在 CNB 里的角色 | **run image**（运行底座），不是 build image |
| 实测 run image 配置 | `User=0` / `Entrypoint=null` / `PATH` 标准 / `SSL_CERT_FILE` 已设 / 17 层 |
| 规范硬要求 | PATH 有效 · User 与 build image 不同 UID · **ABI 兼容** · 建议 `rebasable=true` |
| 上游 distroless 有 `rebasable` label 吗 | **没有** → 必须自建 run image 才能 rebase |
| ABI 兼容的实质 | glibc 主版本 / 已导出符号 / 库路径 / CA 路径 / tzdata |
| rebase 的收益 | 应用层 diffID 不变 → 不用重建、不用重测；秒级 vs 分钟级 |
| rebase 的限制 | 跨 Debian 大版本要验证；动态链接 app 可能运行时才炸；Dockerfile 镜像不适用 |
| 自建 run image 三件事 | ① 内部 CA ② 非 root User ③ **打 `io.buildpacks.rebasable=true`** |
| 与 kpack 的联动 | builder 变化 → 应用**自动重建**（声明式，无需 CI 脚本） |
| 最大的坑 | **distroless 里没有 shell → buildpack 的 `exec.d` 脚本必须静态编译** |

---

## 延伸

- [../buildpacks/lifecycle.md](../buildpacks/lifecycle.md)（六阶段 / 层模型 / rebase 机制 / 退出码）
- [../buildpacks/enterprise-image-build.md](../buildpacks/enterprise-image-build.md)（内部 builder 与 buildpack 落地）
- [../buildpacks/imgutil.md](../buildpacks/imgutil.md)（镜像读写底层库）
- [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md)（Cloud Build 侧怎么跑）
