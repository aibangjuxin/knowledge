# 企业落地：GitHub 分支 → Cloud Build → 镜像家族自动化闭环

> **一句话结论**：这件事的骨架不是「CI 配置」，而是**三层分离**——
> **控制面**（Git 分支里放配方与状态）· **构建面**（Cloud Build 拉起临时 VM 执行构建）· **制品面**（Artifact Registry 存 digest、SBOM、扫描报告）。
> 分支一提交只是**触发器**；真正决定安全的是「**一次构建、一次推送、一次扫描**」这条不变量，
> 以及「**部署永远用 digest**」这条纪律。

配套阅读：[../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md](../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md)（GitHub App / Trigger / IAM 的完整打通）·
[03-upstream-build-and-release.md](03-upstream-build-and-release.md)（上游怎么做的）·
[../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md)（控制面/制品面范式）

---

## 0. 先把「理想状态」翻译成技术语言

你描述的理想状态是：

> 「在 GitHub 里对对应的 Branch 设置配置，去 Trigger GCP Project 里的 Cloud Build，来完成对应的自动化构建，
> 也就是 CI。做成定时任务或者实时运行的任务，让它去执行对应的运行工作。」

拆成可实施的条目：

| # | 需求 | 技术形态 |
|---|---|---|
| ① | GitHub 分支变更 → 自动构建 | **Cloud Build Trigger**（`github` 类型）+ GitHub App / Developer Connect |
| ② | 定时任务 | **Cloud Build Schedule Trigger**，或 **Cloud Scheduler → Pub/Sub → Cloud Build**（需要自定义判断时用后者） |
| ③ | 实时运行 | Trigger 本身即是实时；也可 **Pub/Sub trigger** 让「上游镜像 digest 变化」这类外部事件驱动重建 |
| ④ | 产物落地 | **Artifact Registry**（docker 格式仓库），按 **digest** 引用 |
| ⑤ | 质量门禁 | 构建 → **推 staging 仓库** → Artifact Analysis 扫描 → 差分 → 审批 → 晋级到 prod 仓库 |
| ⑥ | 供应链可信 | **cosign keyless 签名** + Binary Authorization 按 digest 准入 |
| ⑦ | 可审计 | 证据（扫描报告、SBOM、审批记录）归档到 GCS / 仓库 `evidence/` |

> **第 ⑤ 条最关键**：**不要在同一个仓库里既放「构建产物」又放「可部署产物」**。
> 「构建完直接进生产仓库」等于**跳过扫描**——
> 详见 [../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md](../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md)。

---

## 1. 三层架构（再加一层运行面）

```
┌──────────────────────────────────────────────────────────────────────┐
│ ① 控制面：内部 Git 仓库（branch: images/production）                  │
│    assets/      每个镜像一份资产定义（唯一真相源）                    │
│    recipes/     构建配方（Dockerfile / bazel / buildpack 配置）        │
│    lock/        精确锁定（上游 digest、Debian 包版本、依赖版本）       │
│    state.yaml   状态机 + finding 台账 + 豁免记录                       │
│    evidence/    扫描报告、差分结果、审批记录（脱敏后）                  │
│    ci/          Cloud Build 配置与脚本                                │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ 构建配方 + 锁定版本
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ ② 构建面：Cloud Build（临时 Compute Engine VM，逐步跑容器）           │
│    拉源码 → 构建 → 签名 → 推 staging 仓库 → 触发扫描 → 差分 → 审批    │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ digest
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ ③ 制品面：Artifact Registry                                        │
│    <repo>-staging/   刚构建出来、还没过门禁的                        │
│    <repo>/           通过门禁、可部署的                                │
│    附带：SBOM · 签名 · 扫描报告                                      │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ image: repo@sha256:...
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ ④ 运行面：GKE（Deployment / StatefulSet）+ Binary Authorization 准入   │
└──────────────────────────────────────────────────────────────────────┘
```

> **为什么要分 staging / prod 两个仓库**：
> 因为**「推送」和「可部署」必须是两个不同的动作**。
> 同一仓库里用 tag 区分（`latest` vs `1.2.3`）做不到这一点——
> 因为 tag 是**指针**，可以被重新指向，而**digest 是内容**。
> 「扫过的 digest 必须就是被部署的 digest」这条不变量，只有分仓库才能机械保证。

---

## 2. 控制面：Git 分支里到底放什么

| 目录 | 内容 | 备注 |
|---|---|---|
| `assets/<family>.yaml` | 镜像定义：来源、版本锁定、生命周期状态、扫描与豁免记录 | **唯一真相源** |
| `recipes/<family>/Dockerfile` | 构建配方 | 多阶段构建，base 钉 digest |
| `lock/` | 上游镜像 digest、Debian 包版本、依赖版本 | **可复现的关键** |
| `state.yaml` | 资产状态机（`TRACKED`/`VULNERABLE`/`FIXING`/`VERIFYING`/`BLOCKED`/`VERIFIED`/`EOL`/`RETIRED`） | CI 与部署从中读取 |
| `evidence/` | 扫描报告、差分结果、审批记录 | 脱敏后归档 |
| `ci/` | `cloudbuild.yaml` + 脚本 | 供 Trigger 引用 |

> **不要把 OCI 二进制放进 Git**。Git 里放**配方**，配方产出的二进制放 GAR。
> 完整论证见 [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md) §1.2。

一个资产定义的最小形态：

```yaml
# assets/nginx.yaml
apiVersion: platform.internal/v1
kind: ImageAsset
metadata:
  name: infra-nginx
spec:
  family: infra/nginx
  source: self-built              # upstream-mirror | third-party | self-built
  base:
    name: gcr.io/distroless/base-debian13
    digest: sha256:...            # ★ 钉死，不写 tag
  recipe: recipes/nginx/Dockerfile
  version: "1.24.0"
  variants: [nonroot]
  lifecycle_state: VERIFIED
  eol: 2027-09-14
  owned_by: appteam
  findings: []                    # CVE 台账，主键是 CVE ID
  exemptions: []
```

---

## 3. 触发器矩阵

| 触发源 | Cloud Build Trigger 类型 | 用途 | 频率 |
|---|---|---|---|
| **GitHub push 到 main** | `github` | 配方变更 → 重建 | 实时 |
| **GitHub PR** | `github-pull-request` | 构建 + 结构测试 + 差异评论，**不推 prod** | 实时 |
| **定时（固定节奏）** | `schedule`（cron）或 Scheduler→Pub/Sub | 周期性重建（例：每周一次重建全家族） | 定时 |
| **上游漂移（推荐）** | `pubsub`（Scheduler→Pub/Sub→触发构建） | 「上游 distroless 有新 digest 了」→ 重建内部镜像 | 每日探测 + 事件驱动 |
| **人工** | `manual` | 补构建、强制重跑 | 按需 |

### 3.1 上游漂移怎么变成事件（最值得做的一条）

```
Cloud Scheduler（每天一次）
      │  调用一个探测脚本
      ▼
脚本：对比「内部 lock 里的上游 digest」与「上游当前 digest」
      │  有差异 → 发消息
      ▼
Pub/Sub topic: image-rebuild-requested
      │  Cloud Build pubsub trigger 订阅
      ▼
Cloud Build：拉最新上游 digest → 重建 → 签名 → 推 staging → 扫描 → 审批
```

> 这条链路把「CVE 修复了但没人升级」从**人肉巡检**变成**自动事件**。
> 上游 distroless 用的就是同一思路（`update-deb-package-snapshots.yml` → 自动开 PR），
> 见 [03-upstream-build-and-release.md](03-upstream-build-and-release.md) §6。

### 3.2 探测脚本长什么样

```bash
#!/usr/bin/env bash
set -euo pipefail
REGISTRY="<internal-registry>"
UPSTREAM="gcr.io/distroless/base-debian13"
KEYLESS_ID="keyless@<example-project>.iam.gserviceaccount.com"

# 内部 lock 里记录的上游 digest
LOCKED=$(jq -r '.spec.base.digest' assets/nginx.yaml)

# 上游当前 digest（多架构 index，取 amd64 子 manifest 或 index digest）
CURRENT=$(crane digest "${UPSTREAM}:latest")

if [ "$LOCKED" != "$CURRENT" ]; then
  echo "上游漂移: $LOCKED → $CURRENT"
  gcloud pubsub topics publish image-rebuild-requested \
    --message "{\"family\":\"infra/nginx\",\"upstream\":\"$UPSTREAM\",\"new_digest\":\"$CURRENT\"}"
fi
```

---

## 4. Cloud Build 配置模板

```yaml
# ci/cloudbuild.yaml
substitutions:
  _REGION: asia-northeast1
  _PROJECT: <example-project>
  _REPO_STAGING: ${_REGION}-docker.pkg.dev/${_PROJECT}/images-staging
  _REPO_PROD: ${_REGION}-docker.pkg.dev/${_PROJECT}/images
  _IMAGE: infra/nginx
  _VERSION: "1.24.0"

options:
  logging: CLOUD_LOGGING_ONLY
  machineType: E2_MEDIUM
  env: [DOCKER_BUILDKIT=1]

steps:
  # ① 拉取上游 base（钉 digest，保证可复现）
  - name: gcr.io/go-containerregistry/crane
    entrypoint: crane
    args: ["pull", "gcr.io/distroless/base-debian13@sha256:${_BASE_DIGEST}", "-o", "base.tar"]
    env: [DEST=${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build]

  # ② 构建（多阶段，产出 sha-<commit> 与版本号两个 tag）
  - name: gcr.io/cloud-builders/docker
    entrypoint: bash
    args:
      - -c
      - |
        set -euo pipefail
        docker build \
          --build-arg BASE_IMAGE=${_BASE_DIGEST} \
          --label "org.opencontainers.image.revision=${COMMIT_SHA}" \
          --label "com.example.distroless.family=infra/nginx" \
          -t ${DEST} \
          -t ${_REPO_STAGING}/${_IMAGE}:sha-${COMMIT_SHA} \
          .
    env: [DEST=${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build]

  # ③ 推送（先推 staging，不进 prod 仓库）
  - name: gcr.io/cloud-builders/docker
    entrypoint: bash
    args: ["-c", "crane push ${DEST} ${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build"]

  # ④ 签名（keyless，identity 用我们自己的 SA）
  - name: gcr.io/projectsigstore/cosign
    entrypoint: cosign
    args:
      - "sign"
      - "${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build"
      - "--yes=true"
      - "--certificate-oidc-issuer=https://accounts.google.com"
      - "--certificate-identity=keyless@${_PROJECT}.iam.gserviceaccount.com"

  # ⑤ 触发扫描（Artifact Analysis）
  - name: gcr.io/google-cloudsdk
    entrypoint: gcloud
    args:
      - "artifacts","docker","images","scan","${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build",
      - "--remote","--format=value(format('vulnStatus'))"

images:
  - "${_REPO_STAGING}/${_IMAGE}:sha-${COMMIT_SHA}"
```

> ⚠️ **注意 `images:` 字段**：Cloud Build 只有把产物写进 `images:` 才会自动推送。
> 这里我们**故意不在 `images:` 里放 prod 地址**——推送由第 ③ 步显式完成，
> 这样「构建」和「晋级」在物理上就是两个动作。

### 4.1 晋级（staging → prod）单独一条流水线

```bash
# 人工审批通过后执行（也可以做成 Cloud Build 的 manual trigger）
crane copy ${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build ${_REPO_PROD}/${_IMAGE}:${_VERSION}
crane copy ${_REPO_STAGING}/${_IMAGE}:${_VERSION}-build ${_REPO_PROD}/${_IMAGE}:sha-${COMMIT_SHA}
```

> `crane copy` **保留 digest**——两边的 digest 完全一致，
> 所以「被扫描的那个 digest」= 「被部署的那个 digest」，不变量成立。

---

## 5. 镜像来源三选一

| 方案 | 做法 | 适用 | 代价 |
|---|---|---|---|
| **A · 直接用上游** | Dockerfile 里 `FROM gcr.io/distroless/base-debian13@sha256:...` | 能连公网、或有稳定的出网通道 | 依赖上游可用性；上游 tag deprecated 后冻结 |
| **B · mirror 到内网** | `crane copy gcr.io/distroless/... <internal>` | 内网/离线、需要控制供应链 | 需要同步机制；**签名要重新签**（原签名对新仓库无效） |
| **C · 自建** | 以 distroless 为底，加自己的内容 | nginx / squid / 自定义运行时 | 需要自己维护 ABI 与安全更新 |

> **B 的一个必须注意的点**：`crane copy` **不会搬运 cosign 签名**
> （签名是绑定在原仓库引用上的）。镜像内容保住了，但**签名要重新做**。
> 这不是坏事——反而是好事：内部可以统一用自己的 SA 身份签发。

```bash
# mirror（保 digest）
crane copy gcr.io/distroless/base-debian13:nonroot \
  <internal-registry>/upstream/distroless/base-debian13:nonroot

# 验证 digest 未变
crane digest gcr.io/distroless/base-debian13:nonroot
crane digest <internal-registry>/upstream/distroless/base-debian13:nonroot
```

---

## 6. 签名与准入

| 环节 | 做法 |
|---|---|
| **构建时签名** | `cosign sign --keyless --certificate-oidc-issuer=https://accounts.google.com --certificate-identity=keyless@<example-project>.iam.gserviceaccount.com` |
| **准入时验签** | Binary Authorization policy：只允许满足 `imagesVerified` 策略的镜像进集群 |
| **验签身份要一致** | 签的时候用什么 identity，验的时候就必须用什么 identity —— **identity 写错会导致准入全拒** |
| **部署引用 digest** | `image: <internal-registry>/<repo>/<img>@sha256:...`；tag 只用于人读 |

### 6.1 Binary Authorization 策略片段

```yaml
# 示意：只允许通过签名验证的镜像，且必须来自指定仓库
attestations:
  - projects/<example-project>/attestors/container-image-attestor
    mode: REQUIRE
    repos:
      - ${_REPO_PROD}/${_IMAGE}
```

---

## 7. 扫描门禁（fail-closed）

| 规则 | 说明 |
|---|---|
| **扫描器降级 = 失败** | 扫描器不可用时**不允许**放行 |
| **baseline 与 candidate 必须同扫描器、同数据库批次** | 否则差分结果不可比（`--location` 是**分析多区域**，不是仓库位置） |
| **只对新引入的 finding 阻断** | 已存在的 finding 由豁免记录处理；新增的 high/critical 必须阻断 |
| **豁免必须有到期日** | 永久豁免 = 永久漏洞 |

> 完整规则与差分判定（D1–D4）见
> [../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md](../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md)。

---

## 8. IAM 清单（最小集）

| 身份 | 角色 | 说明 |
|---|---|---|
| **build SA**（专用） | `roles/logging.logWriter` · `roles/storage.objectUser` · `roles/storage.bucketViewer` · `roles/artifactregistry.writer` | **别用默认 SA** |
| build SA | `roles/artifactregistry.reader` | 读上游/内部镜像 |
| build SA | `roles/containeranalysis.admin`（或更小的 `containeranalysis.analysisViewer` + 触发权限） | 触发与读取扫描 |
| build SA | `roles/iam.serviceAccountTokenCreator`（keyless 签名需要） | cosign 换取 OIDC token |
| **Cloud Build 服务代理** | `service-<PROJECT_NUMBER>@gcp-sa-cloudbuild.iam.gserviceaccount.com` | 系统身份，不用管；生成 provenance attestation |
| **操作者** | `roles/iam.serviceAccountUser`（在 build SA 上） | 才能在 trigger 里指定该 SA |

> **keyless 签名的额外要求**：cosign 需要用 GCP 身份换 OIDC token，
> 所以 build SA 必须能 `iam.serviceAccounts.getOpenIdToken`——否则签名这一步会失败。

---

## 9. 落地路线

| 阶段 | 目标 | 交付物 | 验收标准 |
|---|---|---|---|
| **P0 · 单镜像跑通** | 1 个镜像（建议 nginx 或 squid）全链路 | 资产定义 + Dockerfile + `cloudbuild.yaml` + Trigger | push 能触发构建；产物进 staging；digest 可复现 |
| **P1 · 门禁闭环** | 加扫描 + 签名 + 晋级 | staging/prod 双仓库 · 扫描门禁 · cosign 签名 | 故意引入高危依赖 → **构建/晋级被拦**；干净项目正常通过 |
| **P2 · 家族化** | 全家族纳管 | 资产清单 · 统一 tag 规范 · 统一 Dockerfile 模板 · 上游漂移探测 | 新镜像接入只需加一份资产定义；漂移能被自动发现 |
| **P3 · 自动修复闭环** | CVE 来了自动出 PR | 安全公告 → 自动 PR → 构建 → 扫描 → 差分 → 审批 | 上游 OS 出 CVE 时，**从发现到候选镜像产出 < 1 天** |

> **P3 依赖 P2**：没有资产清单，「自动发现哪些镜像受影响」就无从谈起。
> 另外，P3 的前提是**一次构建一次扫描**这条不变量从 P1 就守住了。

---

## 10. 排错手册

| 现象 | 根因 | 处理 |
|---|---|---|
| push 不触发 | connection 状态非 ACTIVE / App 被卸载 / branch-pattern 不匹配 | `gcloud builds connections describe`；查 App 安装状态 |
| 触发了但拉不到源码 | App 权限只有 Metadata，没有 Contents: read | 重装 App 时勾选 Contents |
| build 报 IAM 权限错 | build SA 缺角色 | 按 §8 补 |
| 签名步骤失败 | build SA 无 `serviceAccountTokenCreator` | 补角色；或改用 KMS key 签名 |
| 准入全部拒绝 | 验签 identity 与签名 identity 不一致 | 核对 `--certificate-identity` |
| 扫描说「未知覆盖」 | 扫描器降级 | fail-closed，直接判失败；修好扫描器 |
| 差分结果看着不对 | baseline/candidate 用了不同的 `--location` 或不同批次 | 统一分析多区域，等同一批次 |
| 上游漂移没被触发 | 探测脚本没跑 / Pub/Sub 主题没订阅 | 先 `gcloud pubsub topics publish` 手测 |
| 定时任务没执行 | Scheduler 时区错 / 目标服务未启用 | `asia-northeast1` 时区是 UTC+8，注意 cron 表达式 |
| 构建耗时暴涨 | 冷缓存 | 配 cache image / 远程缓存 |

---

## 11. 速查卡

| 维度 | 事实 |
|---|---|
| 触发类型 | `github` / `github-pull-request` / `schedule` / `pubsub` / `webhook` / `manual` |
| 推荐组合 | **GitHub push（实时）+ Scheduler→Pub/Sub（定时 + 上游漂移）** |
| 三层分离 | 控制面（Git）/ 构建面（Cloud Build）/ 制品面（GAR）+ 运行面（K8s） |
| 核心不变量 | **一次构建、一次推送、一次扫描**；部署用 digest |
| 仓库必须分开 | staging（未过门禁） vs prod（可部署）—— 靠 digest 而非 tag 区分 |
| 签名 | cosign keyless，identity 必须与准入策略一致 |
| 准入 | Binary Authorization + `imagesVerified` |
| mirror 注意 | `crane copy` **不搬签名**，要重签 |
| 最容易忽略 | **build SA 需要 `iam.serviceAccountTokenCreator`** 才能 keyless 签名 |
| 落地顺序 | P0 单镜像 → P1 门禁 → P2 家族化 → P3 自动修复 |

---

## 延伸

- [../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md](../../gcp/compute/cloud-build/how-to-github-trigger-cloud-build.md)（GitHub App / Developer Connect / GHE 场景 / IAM 全景）
- [../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md](../../gcp/compute/cloud-build/how-to-autofix-cve-with-cloud-build.md)（CVE 自动修复闭环）
- [../../safe/fix-cve/how-to-maintain-upstream-images.md](../../safe/fix-cve/how-to-maintain-upstream-images.md)（控制面/制品面范式）
- [03-upstream-build-and-release.md](03-upstream-build-and-release.md)（上游的同类做法）
