# 上游是怎么造与发布的 —— `GoogleContainerTools/distroless` 的构建与发布机制

> **一句话结论**：上游 distroless **不是一个 Dockerfile 集合，而是一座「用 Bazel 组装出来的镜像工厂」**：
> 镜像的每一层都是**从 Debian 官方 `.deb` 包里解出来的**，组装规则写在 `base/base.bzl`、
> `cc/cc.bzl` 这类 Starlark 文件里；发布走的是 **「GitHub push → Cloud Build → bazel 构建 → crane 推送 + cosign 签名」**。
> 理解这套机制的价值在于：**它是「一条企业级基础镜像发布流水线」的现成参考实现**。

配套阅读：[02-internal-image-catalogue.md](02-internal-image-catalogue.md)（内部家族）·
[05-enterprise-ci-automation.md](05-enterprise-ci-automation.md)（我们要怎么抄）

---

## 1. 仓库定位

| 维度 | 事实 |
|---|---|
| 仓库 | [github.com/GoogleContainerTools/distroless](https://github.com/GoogleContainerTools/distroless) |
| 产物 | 发布在 `gcr.io/distroless/*`（底层服务已迁到 Artifact Registry，域名保留兼容） |
| 构建系统 | **Bazel**（`MODULE.bazel` / `MODULE.bazel.lock`，`bazelisk` 驱动） |
| 关键外部依赖 | `rules_oci`（OCI 镜像原语）、`rules_distroless`（Debian 包组装）、`container_structure_test`（结构断言）、`crane`（推送）、`cosign`（签名） |
| 发布通道 | **Cloud Build**（`.cloudbuild/cloudbuild.yaml`） |
| 签名方式 | **cosign keyless**，identity `keyless@distroless.iam.gserviceaccount.com` |
| 许可 | Apache-2.0 |

---

## 2. 源码结构（读源码的入口）

```
GoogleContainerTools/distroless/
├── BUILD                       ← ★ 总装图：定义镜像名 ↔ bazel target 的映射
├── MODULE.bazel / .lock       ← 依赖锁定（CI 会校验 lockfile 是否最新）
├── common/variables.bzl       ← USERS = [root, nonroot]；DEBUG_MODE = ["", "_debug"]；UID 常量
├── base/  base.bzl config.bzl ← base / base-nossl 的组装规则 + 结构测试
├── cc/    cc.bzl              ← cc = base + libgcc1
├── static/                     ← static（ca-certs / passwd / tmp / tzdata）
├── java/  nodejs/  python3/   ← 语言运行时镜像
├── private/
│   ├── oci/defs.bzl           ← sign_and_push_all：签名 + 推送规则
│   ├── pkg/deb.bzl             ← ★ Debian 包下载与解包
│   └── tools/lifecycle/tag.bzl ← ★ 生命周期标记规则
├── examples/                   ← 各语言的 Dockerfile / BUILD 样例
├── .cloudbuild/
│   ├── cloudbuild.yaml         ← 发布流水线（release）
│   ├── release.sh              ← ★ 真正干活的那个脚本
│   ├── lifecycle_tag.yaml      ← 生命周期标记流水线
│   └── lifecycle_tag.sh
└── .github/workflows/          ← CI / 镜像差异 / Debian 包快照更新
```

> **注意**：上游**不用 Dockerfile** 构建（`examples/` 里的 Dockerfile 只是给用户参考的用法样例）。
> 这是它和「自己写 Dockerfile 造镜像」最本质的差别。

---

## 3. 构建原理：三层叠加 + Debian 包解包

### 3.1 叠加关系在代码里长什么样

```python
# base/base.bzl（简化）
def base_image(distro, arch, packages):
    [
        oci_image(
            name = "base" + mode + "_" + user + "_" + arch + "_" + distro,
            base = "//static:static" + mode + "_" + user + "_" + arch + "_" + distro,  # ← 以 static 为底
            tars = [
                deb.package(arch, distro, pkg)      # ← 每个 Debian 包解成一个 tar 层
                for pkg in packages
            ],
            annotations = {"org.opencontainers.image.source": OS_RELEASE["HOME_URL"]},
        )
        for user in USERS
        for mode in DEBUG_MODE
    ]
```

**三个要点**：

1. **`base = "//static:..."`** —— 叠加是通过 `rules_oci` 的 `oci_image(base=...)` 实现的，
   所以 `base` 镜像的层序是「static 的层 + base 自己的层」，与 `FROM static` + `COPY` 的效果一致但更精确。
2. **每个 Debian 包 = 一个 tar 层**（`deb.package(arch, distro, pkg)`）——
   `private/pkg/deb.bzl` 负责**按架构下载 `.deb`、解出 data.tar、剥掉控制文件**，
   得到一个纯文件树 tar。**这就是 distroless 与 Debian「同源」的物理保证**：
   里面每一个字节都来自 Debian 官方包，没有一个是「手工删出来的」。
3. **变体靠循环生成** —— `USERS = ["root", "nonroot"]` × `DEBUG_MODE = ["", "_debug"]`
   直接生成 4 个变体 × 每个架构 × 每个 distro 的 target。

### 3.2 结构测试：把「镜像里应该有什么」写成断言

```python
container_structure_test(
    name = "base_" + arch + "_" + distro + "_test",
    configs = ["testdata/base.yaml"],
    image = ":base_root_" + arch + "_" + distro,
    tags = ["manual", arch],
)
```

`testdata/base.yaml` 里是「必须存在 / 必须不存在」的文件清单。
**这是 distroless 质量保证的核心机制**：不是靠人肉 review，而是靠**测试断言镜像内容**。

> **企业借鉴点**：自建镜像家族时，同样应该有一份 `structure test` 清单
> （哪怕只是几条 shell 断言），否则「这个镜像里到底有什么」永远靠猜。

---

## 4. 发布流水线：Cloud Build 里到底跑了什么

### 4.1 入口：`.cloudbuild/cloudbuild.yaml`

```yaml
timeout: 10800s  # 3 hours
options:
  machineType: E2_HIGHCPU_32
  logging: CLOUD_LOGGING_ONLY
artifacts:
  objects:
    location: 'gs://${_ARTIFACTS_GCS_}/logs'
    paths: ['.logs/*.log']
steps:
  - name: mirror.gcr.io/library/buildpack-deps:trixie@sha256:8db3a3d1...
    env:
      - PROJECT_ID=${PROJECT_ID}
      - COMMIT_SHA=${COMMIT_SHA}
      - REGISTRY=gcr.io
      - REMOTE_CACHE_GCS=${_REMOTE_CACHE_GCS_}
      - KEYLESS=keyless@${PROJECT_ID}.iam.gserviceaccount.com
    entrypoint: bash
    args: [".cloudbuild/release.sh"]
```

**四个值得抄的点**：

| 点 | 做法 | 为什么 |
|---|---|---|
| **构建镜像钉 digest** | `buildpack-deps:trixie@sha256:...` | 构建环境本身不能漂移，否则构建不可复现 |
| **高 CPU 大机器** | `E2_HIGHCPU_32` | 镜像矩阵大（多架构 × 多变体 × 多 distro），构建是 CPU 密集型 |
| **日志落 GCS** | `artifacts.objects` + `CLOUD_LOGGING_ONLY` | 大规模构建的日志量大，需要可检索的归档 |
| **超时 3 小时** | `timeout: 10800s` | 冷缓存全量构建确实要这么久 |

### 4.2 `.cloudbuild/release.sh`：真正干活的那个脚本

```bash
# 1) 装 bazel-remote（远程缓存 + 远程资产下载），用 GCS 当后端
curl -fsSL ".../bazel-remote-2.6.1-linux-amd64" -o bazel-remote
echo "${BAZEL_REMOTE_SHA256} bazel-remote" | sha256sum --check   # ← 校验下载物
./bazel-remote --max_size 8 --dir ~/.cache/bazel-remote \
  --experimental_remote_asset_api \
  --grpc_address 0.0.0.0:4700 \
  --gcs_proxy.bucket $REMOTE_CACHE_GCS \
  --gcs_proxy.use_default_credentials &

# 2) 装 bazelisk（同样校验 sha256）
curl -fsSL ".../bazelisk-linux-amd64" -o bazelisk
echo "${BAZELISK_VERSION} bazelisk" | sha256sum --check
chmod a+x bazelisk

# 3) 把远程缓存与远程资产下载接进 bazelrc
echo "common --remote_cache=grpc://0.0.0.0:4700" >> ~/.bazelrc
echo "common --experimental_remote_downloader=grpc://0.0.0.0:4700" >> ~/.bazelrc
echo "common --google_default_credentials" >> ~/.bazelrc

# 4) 拉取构建目标（最多重试 5 次，每次间隔 20s —— 抗网络抖动）
for i in $(seq 5); do
  ./bazelisk fetch :sign_and_push --config=release && break || sleep 20;
done

# 5) 构建 + 签名 + 推送
./bazelisk run :sign_and_push --config=release -- --keyless $KEYLESS
```

> **「fetch」与「build」分成两步**是 Bazel 的标准做法：
> `fetch` 只做依赖下载（可以被远程资产缓存加速），`build` 只做编译。
> 分开之后，依赖下载失败可以廉价重试，不会浪费编译时间。

### 4.3 `:sign_and_push` 做了什么

```python
# private/oci/sign_and_push.bzl（简化）
sign_and_push(
    name = "sign_and_push",
    images = ALL,          # ← 来自 BUILD 文件里那张 {镜像名: bazel target} 大表
    refs = ALL,
    more_tags = ALL,
    _crane = "@oci_crane_toolchains//:current_toolchain",
    _cosign = "@oci_cosign_toolchains//:current_toolchain",
)
```

执行时它生成一个 `manifest.json`：

```json
{
  "version_file": "...",
  "crane": "...", "cosign": "...",
  "targets": [
    { "image": "bazel-bin/static/...", "sbom": "...spdx.json",
      "repository": "gcr.io/distroless/static-debian13",
      "tags": ["latest", "nonroot", "debug", "debug-nonroot", "<commit-sha>"] }
  ]
}
```

然后由 runner 脚本用 **crane** 推送到 registry、用 **cosign** 做 keyless 签名，
并把 **SPDX SBOM** 一并挂上去。

> **三条链路**：`crane`（推）· `cosign`（签）· `SBOM`（附）。
> 三者都由**同一次构建**产出，所以「推送的 digest」「签名的 digest」「SBOM 描述的 digest」**天然是同一个**——
> 这正是 [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md)
> 强调的「一次构建、一次推送、一次扫描（Verify-then-Promote）」。

---

## 5. Tag 策略与**生命周期标记机制**（最值得抄的部分）

### 5.1 四条 tag 轴

```
镜像名:   static | base | base-nossl | cc | java-base | java17 | java21 | java25 | nodejs22 | nodejs24 | nodejs26 | python3
变体:     latest(root) │ nonroot(65532) │ debug(root+busybox) │ debug-nonroot
架构:     (image index) 或 :latest-amd64 / :latest-arm64 / ...
提交:     <commit-sha>          ← 见下
```

### 5.2 commit-sha tag

```python
# BUILD 文件末尾
COMMIT_SUFFIXED_TAGS = {
    (image_ref.replace("latest", "") + "-{COMMIT_SHA}").replace(":-", ":"): build_target
    for image_ref, build_target in ALL.items()
}
ALL |= COMMIT_SUFFIXED_TAGS
```

即：每次构建除了更新 `latest` 等可变 tag，还会打一个**带 commit SHA 的不可变 tag**。
**效果**：任何一次历史构建都能被精确引用和回滚。

### 5.3 ★ 生命周期标记：`update-available-*` 与 `deprecated-public-image-*`

上游有一整套**给已发布镜像打状态标记**的机制，实现在 `private/tools/lifecycle/tag.sh`：

```bash
# 模式一：update —— 标记「这个 digest 有更新可用」
tag_prefix = "update-available-"
# 筛选条件：
#   ① 该 manifest **没有任何 tag**，或只有 commit-sha 形式的 tag
#   ② 上传时间 **超过 24 小时**（避免误伤正在进行的构建）
# ③ 然后 gcrane tag <image>@sha256:<digest> "update-available-<sha256>"

# 模式二：deprecate —— 标记「这个镜像整体已废弃」
tag_prefix = "deprecated-public-image-"
# 筛选条件：
#   ① 还没有被标成 deprecated 的
#   ② 没有被标成 update-available 的（避免同时挂两个矛盾状态）
#   ③ 执行前会交互式要求人工确认
```

**这个机制解决的是 distroless 最大的运维痛点**：
上游 README 里那句 *"Any other tags are considered deprecated and are no longer updated"*
只告诉你「哪些 tag 不再更新」，但**不会告诉你「你正在跑的那个 digest 已经有新版了」**。

| 标记 | 语义 | 谁来查 |
|---|---|---|
| `update-available-<sha256>` | 这个 digest 已经被更新版本取代 | 消费者（定期跑一次 `crane ls --json` 比对） |
| `deprecated-public-image-<sha256>` | 这批镜像整体停止维护 | 消费者 + 治理方 |

> **企业借鉴点（强烈建议抄）**：
> 内部镜像仓库也应该有**同样两套标记**。否则「CVE 修复了但没人升级」这件事永远只能靠人肉巡检发现。
> 这套机制的实现成本极低（一次 `crane ls --json` + `jq` + `gcrane tag`），
> 但它把「镜像漂移」从**不可见**变成**可查询**。

---

## 6. GitHub Actions 那几条 workflow 各干什么

| workflow | 触发 | 作用 |
|---|---|---|
| `ci.yaml` | push / PR 到 main / 手动 | ① 校验 lockfile 是否最新；② 构建所有镜像（`bazel build //:sign_and_push`）；③ 单元测试；④ 镜像结构测试；⑤ 构建 examples |
| `image-check.yaml` | PR / 手动 | 用 **diffoci** 对比 PR 分支与 base 分支的**镜像内容差异**，把「这个 PR 改了哪些镜像」以机器人评论形式贴到 PR 上 |
| `update-deb-package-snapshots.yml` | 定时 / 手动 | Debian 出新包 → **自动开一个 PR** 更新包快照 |
| `update-deb-package-non-snapshots.yml` | 同上 | 同上（非快照类包） |
| `update-node-archives.yml` / `update-node-keys.yml` | 同上 | Node 归档与签名密钥更新 |
| `examples.yaml` | PR | 构建并验证 examples |
| `config-diff.yaml` | PR | 配置差异检查 |
| `buildifier.yaml` | PR | Starlark 文件格式检查（`buildifier`） |
| `check-ldconfig.yaml` | PR | 检查动态库链接配置 |
| `scorecards-analysis.yml` | 定时 | OpenSSF Scorecard 安全评分 |

> **最值得抄的是 `update-deb-package-snapshots.yml`**：
> **「上游一有安全更新，就自动开 PR」**——这就是 distroless 能一直保持「有 CVE 就重建」的机制。
> 对我们而言，对应的形态是：**Debian 安全公告 → 自动 PR 更新 lock 文件 → Cloud Build 构建 → 扫描 → 人工审批 → 晋级**。
> 这条链路在 [05-enterprise-ci-automation.md](05-enterprise-ci-automation.md) 里展开。

### 6.1 CI 里用的 runner 也值得注意

```yaml
jobs:
  ci-build-test:
    runs-on: distroless-ci-large-ubuntu-24.04     # ← 自建的、带 distroless 前缀的专用 runner
```

上游把 CI 也做成 distroless 镜像，**自己给自己用**——这是最好的 dogfooding。

---

## 7. 对我们自建流水线的启发：抄什么、不抄什么

| 上游做法 | 该抄吗 | 理由 / 我们的替代方案 |
|---|---|---|
| **每次构建打 commit-sha tag** | ✅ **必抄** | 成本为零，收益是「任何历史构建可精确回滚」 |
| **cosign keyless 签名** | ✅ **必抄** | 内部也用 keyless（用我们自己的 SA 身份），准入按 digest 验签 |
| **SBOM 与镜像同源产出** | ✅ **必抄** | 保证 SBOM 描述的就是被部署的那个 digest |
| **生命周期标记（update-available / deprecated）** | ✅ **强烈建议抄** | 把「镜像漂移」变成可查询的（§5.3） |
| **上游安全更新 → 自动 PR** | ✅ **必抄** | 我们对应的是「Debian 安全公告 → 自动 PR」 |
| **结构测试（内容断言）** | ✅ **建议抄** | 每个自建镜像配一份「必须存在/禁止存在」清单 |
| **Bazel 构建** | ⚠️ 看规模 | 家族 < 10 个时用 Dockerfile 更快；大了再上 bazel |
| **bazel-remote + GCS 远程缓存** | ⚠️ 看规模 | 小规模用 Cloud Build 自带的缓存；大规模再引入 |
| **多架构全矩阵** | ⚠️ 按需 | 只在真的要跑 arm64 的服务上做 |
| **gcr.io 域名** | ❌ 不抄 | 内部一律用 Artifact Registry |
| **上游的 tag 命名（latest/nonroot/debug）** | ✅ 建议统一 | 内部 tag 语义要唯一，见 [02-internal-image-catalogue.md](02-internal-image-catalogue.md) §5.2 |

---

## 8. 坑与注意事项

| 坑 | 说明 | 应对 |
|---|---|---|
| **bazel 远程缓存要能出网** | `bazel-remote` 的 GCS 后端需要访问 `storage.googleapis.com` | 内网环境把 `_REMOTE_CACHE_GCS_` 指向内网桶，或用自建 bazel-remote + PVC |
| **构建镜像必须钉 digest** | 上游钉了 `buildpack-deps:trixie@sha256:...` | 自建时同理，否则「可复现构建」是假的 |
| **fetch 与 build 分开** | 合并成一步会让网络抖动直接导致编译时间浪费 | 沿用上游的两段式 + 重试 |
| **多架构构建很贵** | 每个架构 × 每个变体 × 每个 distro 都是独立 target | 按需构建，别全矩阵 |
| **cosign keyless 需要 GCP 身份** | 上游用 `keyless@${PROJECT_ID}.iam.gserviceaccount.com` | 自建时换成我们自己的 SA 身份，并在验签参数里用同样的 identity |
| **SBOM 格式** | 上游产 **SPDX**（`.spdx` 输出组） | 内部扫描器若吃 CycloneDX，需转换或改用 CycloneDX |
| **deb 包版本会变** | `deb.package(arch, distro, pkg)` 取的是**当时快照** | 必须把版本锁进 lock 文件，否则「同一天不同时间构建出的镜像不一致」 |
| **Debian 13 的 UsrMerge** | 加包时要 `mergedusr = True` | 与上游保持一致，否则路径不对 |
| **Java 只跟 Debian 的 LTS** | 想用别的 Java 版本要自己叠 | 用 `rules_distroless` 或改用 scratch + vendor JRE |

---

## 9. 速查卡

| 维度 | 事实 |
|---|---|
| 上游构建系统 | Bazel（rules_oci + rules_distroless + container_structure_test） |
| 层的来源 | Debian 官方 `.deb` 解包（`private/pkg/deb.bzl`） |
| 叠加方式 | `oci_image(base = "//static:...")` |
| 发布通道 | Cloud Build（`.cloudbuild/cloudbuild.yaml` → `release.sh`） |
| 缓存 | bazel-remote + GCS 后端（`--gcs_proxy.bucket`） |
| 推送 / 签名 | crane / cosign（keyless，identity = `keyless@<project>.iam.gserviceaccount.com`） |
| SBOM | SPDX，与镜像同一次构建产出 |
| tag | 变体 × 架构 × **commit-sha** 三条轴 |
| 生命周期标记 | `update-available-<sha256>` / `deprecated-public-image-<sha256>` |
| 自动化触发 | Debian 包快照更新 → **自动开 PR**（`update-deb-package-snapshots.yml`） |
| 最值得抄 | commit-sha tag、签名、SBOM 同源、生命周期标记、安全更新自动 PR |

---

## 延伸

- 上游仓库：源码 · [SUPPORT_POLICY.md](https://github.com/GoogleContainerTools/distroless/blob/main/SUPPORT_POLICY.md) ·
  [RELEASES.md](https://github.com/GoogleContainerTools/distroless/blob/main/RELEASES.md) ·
  [rules_distroless](https://github.com/GoogleContainerTools/rules_distroless)
- 本仓库：镜像操作库 [../buildpacks/imgutil.md](../buildpacks/imgutil.md) ·
  Cloud Build 打通 [../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md](../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md)
