# 企业内部构建镜像 —— 把 CNB / lifecycle 的逻辑搬进内部流水线

> **一句话结论**:把 buildpack 的逻辑引入企业,**得到的不是「另一种写 Dockerfile 的方式」,
> 而是一次**构建治理权的转移**——构建策略从「每个代码仓库里的 Dockerfile」,
> 搬到「一个团队统一维护、可版本化、可审计的 builder 镜像」上。
> 收益集中在五件事:**统一基线、批量修 CVE、供应链可信、构建提速、内网可控**。

配套阅读:[lifecycle.md](lifecycle.md)(规范与阶段机制) · [imgutil.md](imgutil.md)(镜像操作层)

---

## 0. 直接回答:引入 buildpack 逻辑,企业能实现什么

| # | 能力 | 靠的是 CNB 哪个机制 | 企业收益 |
|---|---|---|---|
| 1 | **统一构建基线** | builder 镜像 = build image + run image + buildpack 集合 | Java 版本、Node 版本、系统包、启动方式**集中在一处**;升级一次,全公司生效 |
| 2 | **基础镜像 CVE 批量修复** | `rebaser`:应用层 diffID 不变,只换 run image 的层 | 上游 OS 包出 CVE 时,**不用重建全部应用**,批量 rebase 即可 |
| 3 | **供应链可信** | per-layer SBOM + 可复现构建(`SOURCE_DATE_EPOCH`)+ Platform/Buildpack API 版本钉死 + 统一 launcher 入口 | SBOM 合规、构建可审计、版本漂移可检测 |
| 4 | **构建提速与成本** | cache image / cache volume、层复用、并行导出(`CNB_PARALLEL_EXPORT`) | CI 时长与构建机成本直接下降 |
| 5 | **内网 / 离线 / 跨区可控** | `run.toml` 的 mirrors、`CNB_INSECURE_REGISTRIES`、OCI layout 导出模式 | 依赖全部落在内网 registry,构建过程不出网 |
| 6 | **合规前置到构建期** | 自研 buildpack 就是「一个策略单元」 | 许可证检查、依赖源白名单、镜像扫描、内部 CA —— 做成 buildpack 后**绕不过去** |
| 7 | **启动行为统一** | launcher + process type + `exec.d` | 所有服务的启动/健康检查/配置注入方式统一,不用每家自己写 entrypoint |

> ⚠️ 一句话提醒:第 1、6 条是**治理收益**,第 2、4 条是**工程收益**。
> 如果企业只是想「少写点 Dockerfile」,那用 CNB 是**负收益**——见第 7 节决策矩阵。

---

## 1. 本质差异:构建逻辑从 repo 挪到了 builder

| | Dockerfile 模式 | CNB 模式 |
|---|---|---|
| 构建步骤写在哪 | **每个代码仓库**里 | **builder 镜像**里(团队集中维护) |
| 应用仓库里有什么 | `Dockerfile` + 源码 | **只有源码**(和可选的 `project.toml`) |
| 基础 OS / 运行时 | 写在 `FROM` 里,各仓库各自钉版本 | 随 **builder 版本**走,`FROM` 不出现在应用仓库 |
| 升级 JDK / Node 版本 | 改 N 个仓库,提 N 个 PR | 改 1 个 builder,重新构建 |
| 审计「这镜像怎么来的」 | 看 Dockerfile 历史 | 看 builder digest + lifecycle metadata label |
| 构建逻辑的可组合性 | 靠 `multi-stage` 串联 | 靠 **order.toml 分组检测** + **buildpack 依赖图(provides/requires)** |

**这就是为什么企业会需要它**:Dockerfile 模式下,「公司统一用什么 JDK」这个决定,
必须靠「所有仓库都改一遍 Dockerfile」来落实,现实中一定会漂移。
CNB 模式下,这个决定落在 **builder 镜像的 tag/digest** 上,漂移在供应链层面**物理上不可能**。

---

## 2. 参考架构:企业内部怎么搭

### 2.1 三层分工

```
┌─────────────────────────────────────────────────────────────────┐
│ ① 平台接入层(谁来执行构建)                                     │
│    Cloud Build / Tekton / GKE 上的 kpack / 自研 CI Agent        │
└───────────────────────────┬─────────────────────────────────────┘
                            │ 调 lifecycle 的 creator(或分阶段)
┌───────────────────────────▼─────────────────────────────────────┐
│ ② builder 层(构建策略,团队集中维护,版本化)                      │
│    builder 镜像 = build image + run image + buildpack 集合      │
│    内网 registry:<internal-registry>/platform/builder:<version> │
└───────────────────────────┬─────────────────────────────────────┘
                            │ 按 order.toml 逐组检测
┌───────────────────────────▼─────────────────────────────────────┐
│ ③ buildpack 层(可复用能力:官方语言栈 + 内部自研策略包)          │
│    paketo/java · google/java · <internal>/policy-license-check  │
└─────────────────────────────────────────────────────────────────┘
```

### 2.2 需要建的东西(按落地顺序)

| # | 交付物 | 放在哪 | 关键点 |
|---|---|---|---|
| 1 | **run image** | 内网 registry | 最小化运行时(distroless 或 slim);**必须**维护 ABI 兼容性;打 `io.buildpacks.rebasable=true` |
| 2 | **build image** | 内网 registry | 完整工具链;非 root 用户 `cnb`;带上 `CNB_USER_ID` / `CNB_GROUP_ID` |
| 3 | **builder 镜像** | 内网 registry | 由前两者 + buildpack 集合 + `order.toml` 组装;**用 digest 钉死** |
| 4 | **内部 buildpack** | 独立仓库 | 每条内部策略一个 buildpack(见第 4 节) |
| 5 | **cache 存储** | 内网 registry 或 PVC | cache image / cache volume,决定 CI 速度 |
| 6 | **流水线接入** | CI 配置 | Cloud Build / Tekton / kpack 三选一或多选 |

### 2.3 三种平台接入方式对比

| 维度 | Cloud Build(`gcloud builds submit --pack`) | Tekton task `buildpacks/0.6` | kpack(GKE 内) |
|---|---|---|---|
| 形态 | GCP 托管 CI | K8s 原生 task,嵌进 Pipeline | K8s CRD,声明式 |
| 执行方式 | `pack build` 镜像(`gcr.io/k8s-skaffold/pack`) | task 内部跑 **creator** | kpack controller 跑 lifecycle |
| 触发 | `gcloud builds submit` / 仓库触发器 | PipelineRun | **源码变更或 builder 变更自动重建** |
| 缓存 | `--cache-image` | `CACHE_IMAGE` 参数或 cache workspace | `cache.registry.tag` 或 `cache.volume` |
| 签名 | 需另配 | 需另配 | **内置 cosign 签名**(`cosign:` 字段) |
| 适合 | 已在 GCP、团队小 | 已有 Tekton、需要精细编排 | GKE 上多团队、需要「源码一变就重建」 |

**kpack 的杀手锏**:`Image` 资源会**监视源码变化**以及 **builder 的 buildpack / stack 变化**,
自动触发重建。这意味着「基础镜像升级 → 所有应用自动重编」是**声明式的**,不需要写 CI 脚本。

---

## 3. 六个机制的落地要点

### 3.1 统一基线:builder 就是策略版本

自建 builder 的两种路子:

**路子 A:从官方 builder 继承**(改动小,推荐先走这条)

```dockerfile
# builder.Dockerfile
FROM gcr.io/buildpacks/builder
USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
      subversion ca-certificates \
    && apt-get clean && rm -rf /var/lib/apt/lists/*
USER cnb
```

```bash
docker build -t <internal-registry>/platform/builder:v1 -f builder.Dockerfile .
```

**路子 B:完全自建**(需要自己保证规范要求:非 root 用户、可写 home、
`CNB_USER_ID`/`CNB_GROUP_ID`、有效 `PATH`、build image 与 run image 的
`os`/`architecture`/`variant`/distro 一致)。

> GCP 官方文档明确提示:**builder tag 与 build/run image tag 必须配套**
> (例如 `:v1` 底座不支持 `:google-22` builder)。内部同理——
> **builder 的版本号应该同时表达「lifecycle 版本 + build image 版本 + run image 版本 + buildpack 版本集」**。

### 3.2 批量修 CVE:rebase 的正确用法

```
① run image 出 CVE(比如 libsystemd0)
        │
        ▼
② 重新构建 run image,打同样的 tag 或新 tag
        │
        ▼
③ 对每个 app image 执行 rebase:
     pack rebase <app-image> <app-image> --run-image <new-run-image>
        │
        ▼
④ 应用层的 diffID 完全不变 → 不用重新构建、不用重新跑测试
```

**前置条件(缺一不可)**:

1. app image 的 label `io.buildpacks.rebasable` 必须是 `true`
   —— 意味着导出时**没有**用 image extension 改过 run image;
2. 新 run image 必须与旧 run image **ABI 兼容**
   —— 规范要求 run image 作者自己承诺,这是整个机制的地基;
3. 规范允许平台在检测到 **rebase 会移除 OS 包**时**直接让 rebase 失败**——
   大版本跨越时要在预发验证。

**收益量化思路**:一次 run image 重建 + N 次 rebase,替代 N 次完整构建。
N 越大、构建越慢,收益越明显。

### 3.3 供应链可信

| 手段 | CNB 里的落点 | 说明 |
|---|---|---|
| SBOM | buildpack 写 `<layer>.sbom.<ext>`;launch 层 SBOM **进镜像**,build 层留在 `<layers>/sbom/build/` | 格式支持 CycloneDX / SPDX / Syft |
| 可复现构建 | `SOURCE_DATE_EPOCH` + 层内 mtime 常量化 | 相同输入 → 相同 imageID / 相同 digest |
| 版本钉死 | `CNB_PLATFORM_API` 不匹配直接失败(退出码 11) | buildpack 的 `api` 同理(退出码 12) |
| 构建溯源 | 镜像 label `io.buildpacks.build.metadata` / `io.buildpacks.lifecycle.metadata` / `io.buildpacks.project.metadata` | 记录用了哪些 buildpack、什么版本、源码来自哪里 |
| 镜像签名 | kpack 的 `cosign:` 字段;或 CI 里用 cosign CLI | kpack 会把 buildNumber / buildTimestamp 写进签名 annotation |
| 入口统一 | 所有 app image 的 `ENTRYPOINT` 都是 `/cnb/process/<type>` → launcher | 进程启动路径统一,可做统一的运行时管控 |

> **可复现的边界**:lifecycle 只能保证**自己产出的那部分**可复现。
> 如果自研 buildpack 内部用 `tar` 打包时没固定时间戳和文件顺序,
> 整条链路就不可复现。**自研 buildpack 时必须自己处理这件事**。

### 3.4 构建提速:缓存怎么配

```bash
# pack: 用 registry 里的 cache image
pack build <app> --builder <builder> \
  --cache-image <internal-registry>/cache/<app>:latest \
  --cache-ttl 7d
```

- cache image 存在**内网 registry**,不需要额外的存储卷;
- 也可用 cache 目录(`--cache-dir`),适合本地开发;
- **层内容只从 cache 恢复**,不从上一版镜像恢复 —— 所以不配 cache 就没有加速效果;
- exporter 支持 `-parallel` / `CNB_PARALLEL_EXPORT=true`,app image 与 cache 并行导出。

**kpack 侧**两种缓存形态:

```yaml
cache:
  registry:
    tag: <internal-registry>/cache/sample-app:latest   # 跨节点共享
  # 或
  volume:
    size: 1.5Gi                                        # PVC,节点本地
```

### 3.5 内网 / 离线 / 跨区

| 手段 | 用法 |
|---|---|
| **run image mirrors** | `run.toml` 里配 `[[images]] image=... mirrors=[...]`,规范要求 **mirrors 的 target ID 与 image 完全一致**,且各自指向**不同 registry** |
| **跳过 TLS 校验** | `CNB_INSECURE_REGISTRIES` / `-insecure-registry`,仅限内网测试环境 |
| **离线导出** | `-layout` + `-layout-dir`,把镜像写成磁盘上的 OCI layout(**不碰 daemon、不碰 registry**),再搬运入库 |
| **镜像搬运** | 用 [../docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md) 里的 crane,保 digest 搬运 |

**`run.toml` 的 mirrors 是离线环境的关键**:一份 `run.toml` 同时写「公网源」和「内网镜像」,
规范要求 lifecycle **优先解析 mirrors**,构建机不用访问公网。

### 3.6 合规前置:自研 buildpack 就是策略单元

把「公司规定」做成 buildpack 之后,规则**写在一个地方、版本化、强制生效**,
而不是散落在几十个仓库的 Dockerfile 里、靠 code review 抓。

典型形态:

```
<internal>/policy-license-check
  detect: 总是通过(退出码 0)
  build:  扫描依赖清单,命中黑名单就 exit 1 → 整个构建失败
```

**要点**:`build` 阶段失败 = 整个构建失败,且**在镜像产出之前**失败。
这比「构建完再扫描然后卡住发布」要靠前得多,也便宜得多。

---

## 4. 内部 buildpack 清单建议

| buildpack ID | 作用 | detect | build 行为 | 产出 |
|---|---|---|---|---|
| `<internal>/policy-license-check` | 依赖许可证白名单 | 恒通过 | 扫描 `package.json` / `pom.xml` / `go.mod`,命中禁用许可证 → 退出码 1 | 失败即拦截 |
| `<internal>/policy-dependency-source` | 依赖只允许来自内网源 | 恒通过 | 校验 lock 文件里的 registry 域名白名单 | 失败即拦截 |
| `<internal>/policy-vulnerability-gate` | 高危 CVE 拦截 | 恒通过 | 对依赖清单跑漏洞扫描,命中高危 → 退出码 1 | 失败即拦截 |
| `<internal>/runtime-ca-certificates` | 注入内部 CA | 恒通过 | 写 `<layer>/cert/` | `launch = true` 的 CA 层 |
| `<internal>/runtime-entrypoint` | 统一启动包装 | 恒通过 | 写 `<layer>/exec.d/` 脚本 | 启动期注入环境变量 |
| `<internal>/platform-java` | 内部 Java 运行时 | 检测 `pom.xml` / `build.gradle` | 安装内部批准的 JRE 版本 | `launch = true`(进镜像) |
| `<internal>/platform-distroless` | 精简运行时基线 | 恒通过 | 只提供静态链接依赖 | `launch = true` |

> **设计原则**:**凡是需要「所有服务都遵守」的规则,都应该做成 buildpack**,而不是写进文档。
> 文档会被忽略,buildpack 不会。

**编写 buildpack 时的几个硬性约定**(来自规范,写错了不会报错但行为会怪):

- `detect` 返回 `100` = 「不归我管」(继续试下一组);**其它非零码 = 出错**;
- 层名不能叫 `app` / `config` / `generated` / `sbom`;
- `<layer>.toml` 的 `[types]` 里 `launch`/`build`/`cache` 三个布尔决定层的生命周期;
- `launch = true` 但**没有**留 `<layer>/` 目录时,lifecycle 会**复用上一版的层**——
  这是「只改元数据不重装依赖」的官方机制;
- 要复现上一版的层内容,**必须**配 cache(层内容不从上一版镜像恢复)。

---

## 5. 一个具体例子:Java 服务的内部构建策略

### 5.1 order.toml:用分组表达「按项目类型选栈」

```toml
# builder 镜像里的 /cnb/order.toml
[[order]]
[[order.group]]
id = "<internal>/platform-java"       # 先装内部 JRE
[[order.group]]
id = "paketo-buildpacks/java"         # 再由官方 buildpack 编译打包
[[order.group]]
id = "<internal>/policy-license-check" # 恒通过,做合规拦截
optional = true

[[order]]
[[order.group]]
id = "<internal>/platform-distroless"

[[order]]
[[order.group]]
id = "<internal>/platform-go"
[[order.group]]
id = "paketo-buildpacks/go"
```

规范展开后是**逐组尝试**:第一组全通过就用第一组,否则试下一组;
组内 `optional = true` 的 buildpack 若失败会被剔除而不影响整组。

> 这意味着**一份 builder 可以同时服务 Java、Go、Node 服务**——
> 检测逻辑帮你在正确的组上停下来。这就是「构建逻辑从 repo 移出去」的落点。

### 5.2 run image:最小化 + 可 rebase

```dockerfile
# run.Dockerfile
FROM gcr.io/distroless/java17-debian12
USER root
RUN cp /etc/ssl/certs/ca-certificates.crt /tmp/ca.crt \
    && chown 33:33 /tmp/ca.crt
USER 33:33
```

**硬要求**(规范 MUST):

- `Env` 里的 `PATH` 必须有效或显式置空;
- `User` 建议与 build image **不同 UID**;
- 必须维护 **ABI 兼容性**(rebase 成立的前提);
- 建议打 `io.buildpacks.rebasable=true` label。

### 5.3 Cloud Build 接入(最省事的一条)

```bash
gcloud builds submit --pack \
  image=<region>-docker.pkg.dev/<example-project>/<repo>/<app-image> \
  --pack-env <BUILDER_IMAGE>=<internal-registry>/platform/builder:v1
```

或走 `cloudbuild.yaml`,把 builder 换成内部的:

```yaml
steps:
- name: gcr.io/k8s-skaffold/pack
  entrypoint: pack
  args:
  - build
  - <region>-docker.pkg.dev/<example-project>/<repo>/<app-image>
  - --builder
  - <internal-registry>/platform/builder:v1
  - --network
  - cloudbuild
  - --publish
```

### 5.4 Tekton 接入

```yaml
apiVersion: tekton.dev/v1
kind: TaskRun
spec:
  taskRef:
    name: buildpacks          # catalog task buildpacks/0.6
  params:
  - name: APP_IMAGE
    value: <internal-registry>/<repo>/<app-image>
  - name: BUILDER_IMAGE
    value: <internal-registry>/platform/builder:v1
  - name: CACHE_IMAGE
    value: <internal-registry>/cache/<app>:latest
  - name: SOURCE_SUBPATH
    value: "backend/service-a"
  workspaces:
  - name: source
  - name: dockerconfig
```

Tekton task 直接用 **creator**,参数面包括 `APP_IMAGE` / `BUILDER_IMAGE` / `RUN_IMAGE` /
`CACHE_IMAGE` / `PROCESS_TYPE` / `SKIP_RESTORE` / `ENV_VARS` 等。
另有一个 `buildpacks-phases` task,是**把各阶段拆开单独跑**的版本,适合做精细编排或排障。

### 5.5 kpack 接入(声明式 + 自动重建)

```yaml
apiVersion: kpack.io/v1alpha2
kind: Image
metadata:
  name: service-a
  namespace: build
spec:
  tag: <internal-registry>/<repo>/service-a
  serviceAccountName: builder-sa
  builder:
    name: internal-builder
    kind: ClusterBuilder
  cache:
    registry:
      tag: <internal-registry>/cache/service-a:latest
  source:
    git:
      url: https://git.internal.example.com/appteam/service-a.git
      revision: main
  build:
    env:
    - name: BP_JAVA_VERSION
      value: "21.*"
    resources:
      requests: {cpu: 500m, memory: 1Gi}
      limits:   {cpu: "2",  memory: 4Gi}
  cosign:
    annotations:
    - name: buildNumber
      value: "1"
```

`ClusterBuilder` 里声明 buildpack 顺序(与 `order.toml` 同构,但用 K8s 资源表达):

```yaml
apiVersion: kpack.io/v1alpha2
kind: ClusterBuilder
metadata:
  name: internal-builder
spec:
  tag: <internal-registry>/platform/builder:v1
  serviceAccountRef: {name: builder-sa, namespace: build}
  stack:
    name: internal-stack
    kind: ClusterStack
  order:
  - group:
    - id: <internal>/platform-java
  - group:
    - id: paketo-buildpacks/java
```

---

## 6. 什么时候**不该**用 CNB

| 场景 | 建议 | 原因 |
|---|---|---|
| 需要装任意系统包 / 精细控制多阶段 | **继续用 Dockerfile** | CNB 的 buildpack 抽象不适合表达任意构建步骤 |
| 追求最短构建时长、构建逻辑很轻 | **Dockerfile** | 引入 lifecycle 的固定开销不值得 |
| 团队只有 1-2 人、镜像种类少 | **Dockerfile** | 建 builder + 自研 buildpack 的维护成本远超收益 |
| 应用需要非标准启动方式(复杂 entrypoint、init 容器编排) | **Dockerfile 或混合** | CNB 的 launcher 模型是「单一入口 + process type」,复杂编排不顺手 |
| 已经在用 Dockerfile 且治理良好 | **别急着换** | 迁移成本高;可以只在「基础镜像统一 + CVE 批量化」这个点上引入 |

**务实的中间路线**(推荐):

> **保留应用仓库里的 Dockerfile,但把「基础镜像」换成自建的、可 rebase 的 run image。**
> 这样能先吃到 CVE 批量修复的红利,不用一次性改掉所有仓库的构建方式。

不过要清楚:这条路线里 **rebase 的能力用不上**(Dockerfile 镜像没有
`io.buildpacks.rebasable` label 和 layer metadata)。
所以它只是「换底座」的收益,**不是**「不重建应用」的收益。

---

## 7. 落地路线(建议分四阶段)

| 阶段 | 目标 | 交付物 | 验收标准 |
|---|---|---|---|
| **P0 · 试点** | 1 个非核心服务跑通 | 自建 build image + run image + builder;CI 用 `pack build` | 产出的镜像能跑;体积比 Dockerfile 版小;构建时长可接受 |
| **P1 · 内部 buildpack** | 把 2-3 条硬规则做成 buildpack | 许可证检查、依赖源白名单、内部 CA | 故意提交违规依赖 → 构建**失败**;合规项目正常通过 |
| **P2 · 规模化接入** | 多团队接入 | CI 模板化;cache image 落地;builder 用 digest 钉死 | 新服务接入只需填镜像名;构建时长相比 P0 明显下降 |
| **P3 · 治理闭环** | CVE 修复批量化 + 供应链合规 | run image 定期重建流程 + rebase 流水线 + SBOM 归档 + cosign 签名 | 上游 OS 出 CVE 时,**不重建应用**即可修复并批量推送 |

**P3 的价值最大**,但它依赖 P0-P2 的 run image 已经有稳定的 ABI 兼容性承诺。
**ABI 兼容不是技术问题,是治理承诺**——要在 P0 阶段就定下规矩。

---

## 8. 风险与坑

| 风险 | 说明 | 应对 |
|---|---|---|
| **ABI 兼容性失守** | run image 升级时动了共享库,导致已有 app layer 行为变化 | run image 变更走评审;升级前跑 rebase 验证;必要时用 image extension |
| **rebase 悄悄移除包** | 规范允许平台在包减少时拒绝 rebase | 大版本跨越先在预发验证;把 rebase 纳入 CI 流水线 |
| **不可复现的 buildpack** | 自研 buildpack 打包顺序/时间戳不固定 | 自研 buildpack 内固定 mtime 与文件顺序;用相同输入比对 digest 验证 |
| **builder 漂移** | builder 用 tag 而非 digest,内容被悄悄改 | **builder 一律用 digest**;tag 只用于人工可读 |
| **平台接入层误配** | 平台传了不兼容的 `CNB_PLATFORM_API` → 退出码 11 | CI 里显式设置版本;把 11/12 退出码单独告警 |
| **启动方式踩坑** | 当前 `CNB_EXEC_ENV` 下没有匹配的 process → 容器启动失败 | process 的 `exec-env` 声明要覆盖实际运行环境;`production` / `test` 两套分别验证 |
| **层内容没复用** | 只配了 cache image 但 buildpack 没声明 `cache = true` | 自研 buildpack 明确标注 `[types]` 三个布尔 |
| **launcher 被误删** | 二次加工镜像时删掉 `/cnb` 目录 | 二次加工用 rebase,不要手工改镜像 |
| **内网 registry 凭证** | platform 需要对 `<image>` / `<cache-image>` 有写权限 | 用 Workload Identity / kpack 的 serviceAccountName 管理,别用长期密钥 |
| **自研 buildpack 变成新负担** | 每个 buildpack 都要维护、升级、测 | 内部 buildpack 数量控制在个位数;能用官方的不自研 |

---

## 9. 与本仓库其它内容的关系

CNB 不是孤立技术,它是「**镜像构建 → 供应链 → 运行时**」这条链上的一个环节:

| 关联点 | 本仓库文档 |
|---|---|
| 镜像离线搬运 / registry 层改写 | [../docker/docs/01-offline-image-packaging.md](../docker/docs/01-offline-image-packaging.md) · [../docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md) |
| scratch / distroless 精简镜像 | [../../cloud/docker/multistage-builds/](../../cloud/docker/multistage-builds/) · [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md) |
| base image 约束与 CVE 修复 | [../../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md](../../safe/fix-cve/how-to-fix-cve-with-base-image-constraints.md) |
| 上游镜像自建与维护 | [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md) |
| Cloud Build 流水线 | [../../gcp/compute/cloud-build/](../../gcp/compute/cloud-build/) |
| Artifact Registry 仓库与清理策略 | [../../gcp/compute/artifact-registry/](../../gcp/compute/artifact-registry/) |
| GKE 上跑构建控制器 | [../../gcp/compute/gke/](../../gcp/compute/gke/) |
| 镜像操作底层库 | [imgutil.md](imgutil.md) |
| lifecycle 规范与阶段机制 | [lifecycle.md](lifecycle.md) |

> **一句话**:CNB 解决的是「**镜像怎么被造出来**」,
> 而 [safe/fix-cve/](../../safe/fix-cve/) 解决的是「**造出来之后怎么一直保持安全**」。
> 两件事在「**run image 的 ABI 兼容性承诺**」这一个点上交汇——
> 那个承诺做不好,rebase 就不成立,CVE 修复就只能回到「全部重建」的老路。

---

## 10. 参考

- 规范:[buildpacks/spec](https://github.com/buildpacks/spec) ·
  [buildpacks.io 文档](https://buildpacks.io/docs/) ·
  [Pack 文档](https://buildpacks.io/docs/tools/pack/)
- 平台实现:[buildpacks/pack](https://github.com/buildpacks/pack) ·
  [buildpacks-community/kpack](https://github.com/buildpacks-community/kpack)(含 [Image](https://github.com/buildpacks-community/kpack/blob/main/docs/image.md) / [Builder](https://github.com/buildpacks-community/kpack/blob/main/docs/builders.md) 文档) ·
  [tektoncd/catalog task buildpacks](https://github.com/tektoncd/catalog/tree/main/task/buildpacks) ·
  [GoogleCloudPlatform/buildpacks](https://github.com/GoogleCloudPlatform/buildpacks)
- GCP 官方文档:[Buildpacks 总览](https://docs.cloud.google.com/docs/buildpacks/overview) ·
  [配置 build/run image](https://docs.cloud.google.com/docs/buildpacks/build-run-image) ·
  [用 buildpacks 构建应用](https://docs.cloud.google.com/docs/buildpacks/build-application) ·
  [cache image 加速](https://docs.cloud.google.com/docs/buildpacks/cache-images)
