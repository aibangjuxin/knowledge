# 05 —— 路径 C：Git repo → Webhook → Cloud Build → 渲染

> **定位**：这是你提出���那条路线的完整落地版。
> **它确实可行**，而且**在合规叙事上非常顺**：
> 渲染动作不再发生在 pipeline（贵司管控的那条流水线）里，而是发生在
> **GCP 受管的 Cloud Build 服务**里，产物与日志天然落在 GCP 内，审计链路完整。
>
> 但要注意一个**本质区别**：Cloud Build 是"**CI 的一种形态**"，
> 不是"**非 CI 的形态**"。如果新约束的原文是"pipeline 里不允许有 helm 渲染步骤"，
> 把渲染搬到 Cloud Build 是合规的；
> 如果约束的原文是"**不允许再有 CI 驱动的自动渲染**"，
> 那这条路同样违规——**这一点必须先和管理约束的人确认清楚**。
> 见 §7「先确认约束的三种可能解读」。

---

## 1. Cloud Build 的 4 类触发器

| 触发器类型 | 事件来源 | 能否用 inline 配置 | 是否需要指定仓库 | 典型用途 |
|:---|:---|:---|:---|:---|
| **GitHub（1st gen）** | GitHub push / PR（经 Cloud Build GitHub App） | ✅ | `--repo-owner/--repo-name` | 仓库事件 → 渲染 |
| **GitHub 2nd gen** | 同上，走 `Repository` 资源（connection） | ✅ | `--repository=projects/…/connections/…/repositories/…` | 企业级连接管理 |
| **Pub/Sub** | 任意消息发布到 topic | ✅ | 可选 | 上游系统（审批流）驱动 |
| **Webhook** | **任意系统 POST 到固定 URL** | ✅ | 可选（`--repo` + `--branch`） | 非 Git 触发源 |
| **手动 / 定时** | 人工或 schedule | ✅ | 可选 | 定时全量渲染 |

**你提的"CI 触发一个 webhook 调起 Cloud Build"对应两类实现**：

- **A. GitHub 原生触发器**（推荐）：GitHub push → Cloud Build GitHub App → 直接起 build。
  **不需要你自己架 webhook 中转**，GitHub App 帮你把事件送进 Cloud Build。
- **B. 显式 webhook 触发器**：任何系统 POST 到
  `https://cloudbuild.googleapis.com/v1/projects/PROJECT/triggers/TRIGGER:webhook:KEY`，
  Cloud Build 校验签名后起 build。适合"审批系统放行后触发"这类非 Git 场景。

---

## 2. 完整流程（A 类：GitHub 原生触发）

```
  git push (main)
        │
        ▼
  GitHub 事件 ──► Cloud Build GitHub App ──► Cloud Build Trigger
                                              │
                                              ▼
                                   Build（容器化 step，跑 helm template）
                                              │
                        ┌─────────────────────┼─────────────────────┐
                        ▼                     ▼                     ▼
                 GCS 产物（YAML）      构建日志（审计）      kubectl apply（可选）
```

---

## 3. 可直接使用的配置

### 3.1 `cloudbuild.yaml`

```yaml
steps:
  # ① 渲染（核心动作）
  - id: render
    name: alpine/helm:4.3.1
    entrypoint: /bin/sh
    args:
      - |
        set -euo pipefail
        helm pull oci://ghcr.io/agntcy/slim/helm/slim \
          --version "${_CHART_VERSION}" --destination /tmp/chart
        helm template slim /tmp/chart/slim-${_CHART_VERSION}.tgz \
          --namespace "${_NAMESPACE}" \
          --values /workspace/values/prod.yaml \
          --output-dir /out
        # 产物：多文档 YAML 分文件写出，便于后续逐个 apply
        find /out -name '*.yaml' -print0 | xargs -0 -I{} sh -c 'echo "--- {}" >> /workspace/rendered.yaml; cat {} >> /workspace/rendered.yaml'
        # 记录可复现信息
        sha256sum /workspace/rendered.yaml | tee /workspace/rendered.sha256
        helm version | tee /workspace/helm-version.txt

  # ② 校验（渲染产物是否合法、是否符合策略）
  - id: validate
    name: gcr.io/k8s/kube-linter:v0.7.2
    args: ["lint", "/out"]

  # ③ 上传产物到 GCS（按 commit 打标签，便于追溯与回滚）
  - id: upload
    name: gcr.io/cloud-builders/gcloud
    entrypoint: bash
    args:
      - |
        set -euo pipefail
        gsutil -m cp /workspace/rendered.yaml "gs://${_BUCKET}/renders/${_NAMESPACE}/${SHORT_SHA}/rendered.yaml"
        gsutil -m cp /workspace/rendered.sha256 "gs://${_BUCKET}/renders/${_NAMESPACE}/${SHORT_SHA}/rendered.sha256"

# ④ 可选：部署（谨慎，见 §5）
# - id: deploy
#   name: gcr.io/google.com/cloudsdktool/cloud-sdk:slim
#   entrypoint: gcloud
#   args: ["container","clusters","get-credentials", "${_CLUSTER}", "--region", "${_CLUSTER_REGION}", "--project", "${_PROJECT}"]
#
# - id: apply
#   name: gcr.io/k8s/kubectl:v1.31
#   entrypoint: kubectl
#   args: ["apply", "-f", "/workspace/rendered.yaml"]

substitutions:
  _CHART_VERSION: v2.9.2
  _NAMESPACE: appteam
  _BUCKET: example-render-artifacts
  _PROJECT: example-project
  _CLUSTER: example-cluster
  _CLUSTER_REGION: asia-southeast1

options:
  logging: CLOUD_LOGGING_ONLY        # 日志进 Cloud Logging（审计需要）
  machineType: E2_HIGHCPU_8
  env: [ 'DOCKER_BUILDKIT=1' ]

timeout: 600s
```

> ⚠️ **注意 `_PROJECT` 替换变量的坑**：Cloud Build 会自动注入 `$PROJECT_ID` 等内置变量，
> 自定义的 `_PROJECT` 与内置 `$PROJECT_ID` 容易混淆——建议改名为 `_GCP_PROJECT_ID`。

### 3.2 创建触发器

**A 类（GitHub 原生）**：

```bash
# 前置：连接 GitHub 仓库（Cloud Build GitHub App 或 `gcloud alpha builds repositories create`）
gcloud services enable cloudbuild.googleapis.com

gcloud builds triggers create github \
  --name=render-slim \
  --region=REGION \
  --repo-name=REPO_NAME \
  --repo-owner=REPO_OWNER \
  --branch-pattern='^main$' \
  --build-config=cloudbuild.yaml \
  --service-account="projects/PROJECT_ID/serviceAccounts/render-byosa@example-project.iam.gserviceaccount.com"
```

**B 类（Webhook，任意系统可触发）**：

```bash
# 前置：在 Secret Manager 里放一个含 API key 的 secret（webhook 鉴权用）
gcloud secrets create render-webhook-secret --data-file=- <<'EOF'
{"token":"YOUR_API_KEY"}
EOF

gcloud builds triggers create webhook \
  --name=render-slim-webhook \
  --region=REGION \
  --secret="projects/PROJECT_ID/secrets/render-webhook-secret/versions/latest" \
  --branch=main \
  --repo="https://github.com/REPO_OWNER/REPO_NAME" \
  --repo-type=GITHUB \
  --build-config=cloudbuild.yaml \
  --service-account="projects/PROJECT_ID/serviceAccounts/render-byosa@example-project.iam.gserviceaccount.com"

# 触发器建好后，gcloud describe 里会给出 webhook URL 形态：
# https://cloudbuild.googleapis.com/v1/projects/PROJECT_ID/triggers/TRIGGER_NAME:webhook:KEY
```

**C 类（Pub/Sub，审批流驱动）**：

```bash
gcloud pubsub topics create render-requests
gcloud builds triggers create pubsub \
  --name=render-slim-pubsub \
  --region=REGION \
  --topic="projects/PROJECT_ID/topics/render-requests" \
  --build-config=cloudbuild.yaml \
  --service-account="projects/PROJECT_ID/serviceAccounts/render-byosa@example-project.iam.gserviceaccount.com"
```

### 3.3 触发器的服务账号（最小权限）

```bash
gcloud iam service-accounts create render-byosa \
  --display-name="Cloud Build renderer (BYOSA)"

# 写 GCS 产物
gcloud storage buckets add-iam-policy-binding gs://example-render-artifacts \
  --member="serviceAccount:render-byosa@example-project.iam.gserviceaccount.com" \
  --role="roles/storage.objectAdmin"

# 若步骤里还要 kubectl apply（可选，且要谨慎）：
gcloud container clusters get-credentials example-cluster --region=REGION
gcloud projects add-iam-policy-binding example-project \
  --member="serviceAccount:render-byosa@example-project.iam.gserviceaccount.com" \
  --role="roles/container.developer"
```

> **官方建议用用户指定的服务账号（BYOSA）**，而不是默认的 Compute Engine / 旧版 Cloud Build SA，
> 这样触发器权限最小、归属清晰。组织策略 `constraints/cloudbuild.allowedServiceAccounts`
> 可能限制可选 SA，创建前先确认。

---

## 4. 关键设计问题：Cloud Build 怎么访问 GKE 集群？

这是本路径**最需要设计**的一点，三种做法：

| 做法 | 描述 | 优点 | 缺点 |
|:---|:---|:---|:---|
| **① 只渲染不部署**（推荐） | build 只产出 GCS 制品；部署由集群内控制器/Job 拉取制品完成 | Cloud Build **不需要任何集群权限**，攻击面最小 | 多一跳；部署延迟 |
| **② 用 GKE 凭据直连** | build 里 `gcloud container clusters get-credentials` + `kubectl apply` | 一条链路搞定 | Cloud Build SA 拿到 cluster 权限；`--dry-run=server` 可用；**跨网络（集群私有端点 + build 出口 IP）需打通** |
| **③ GKE 集群内 Job 拉制品** | Job 用 Workload Identity + GCS 凭据读制品并 apply | 集群权限留在集群内 | 需要一个常驻/定时 Job 或控制器 |

**推荐的分工**（与 [06-gitops-render-controllers.md](06-gitops-render-controllers.md) 配合）：

```
Cloud Build（只读 chart + 只写 GCS）  ──►  GCS 制品
                                            │
                                            ▼
                       GitOps 控制器 / 集群内 Job（唯一有集群写权限的组件）
```

这样**集群写权限只有一个归属**，而渲染发生在 GCP 受管服务里——两条合规诉求同时满足。

---

## 5. 安全注意事项

| 风险 | 说明 | 缓解 |
|:---|:---|:---|
| **PR 触发的代码注入** | 官方明确提示：GitHub PR 触发时，**任何有仓库读权限的人**提交 PR 就可能执行构建，从而获得触发器 SA 的权限 | PR 触发**不要**配 deploy 步骤；或用 `--require-approval`；或只对 `main` 分支配部署 |
| **供应链** | 构建时 `helm pull` 拉的 chart 来自第三方 registry | 固定 version + 校验 digest；私有 chart 放自己的 Artifact Registry |
| **凭据外泄** | values 文件里带密钥 | 值放 Secret Manager；构建时以引用注入，**产物里不含明文密钥** |
| **Webhook URL 泄漏** | 拿到 webhook URL 就能起构建 | URL 内的 KEY 视为密钥；Secret Manager 存 API key；配合 IAM 限制 |
| **构建产物篡改** | GCS 对象被改 | 开启对象版本；记录 sha256；下游 apply 前校验 sha256 |
| **成本失控** | 频繁 push 触发大量构建 | 触发器加 branch 过滤；`concurrencyPolicy` 思路在 Cloud Build 侧用队列/速率限制替代 |

---

## 6. 优缺点

| 优点 | 缺点 |
|:---|:---|
| 渲染发生在 **GCP 受管服务**内，审计/合规叙事顺 | **本质仍是 CI 的一种形态**——需确认新约束的原文口径（见 §7） |
| 构建记录、日志、制品天然集中留存 | 无法读集群真实状态（`lookup` 恒空），除非打通集群访问 |
| 无需自己写服务（对比路径 B） | 每次渲染有构建调度开销（分钟级），不适合高频调用 |
| 参数化靠 substitutions，够用但弱 | 参数化程度远低于 [B 渲染服务 API](04-render-service-api.md) |
| 触发源灵活：Git / Pub/Sub / 任意 webhook | 需要维护 `cloudbuild.yaml` + 触发器 + SA + IAM 四件套 |
| 天然支持"渲染 → 校验 → 归档"多步流水线 | 集群写权限若给 Cloud Build，边界就散了 |

---

## 7. 先确认约束的三种可能解读

这条路的**唯一致命风险**是"你以为绕开了约束，其实没绕开"。新约束"pipeline 里渲染不被允许"，
至少有三种解读：

| 解读 | 含义 | 本路径是否合规 | 替代路径 |
|:---|:---|:---|:---|
| **① 特定流水线不允许有 helm 渲染步骤**（工具链管控） | 只是"这条流水线里不许出现 helm" | ✅ 合规 | —— |
| **② 渲染必须在 GKE 集群内发生**（数据不出集群 / 责任边界） | 渲染的执行位置被限定在集群内 | ❌ 不合规 | [A](03-in-cluster-render-job.md) / [B-集群内](04-render-service-api.md) / [D](06-gitops-render-controllers.md) |
| **③ 不允许再有 CI 驱动的自动渲染**（流程合规：人审 + 自动 apply 分离） | 渲染不能由任何自动化流水线触发 | ❌ 不合规 | [B](04-render-service-api.md)（人来调）+ [D](06-gitops-render-controllers.md)（控制器收敛） |

> **行动项**：找提出约束的人，确认是 ① / ② / ③。
> 如果是 ② 或 ③，Cloud Build 这条路要重新定位——它可以退居为
> "**只做 chart 打包 / 依赖预热 / 制品签名**"的角色，而**渲染本身回到集群内**。
> 这个组合（Cloud Build 打包 + 集群内渲染）在合规上最稳，两种解读都满足。

---

## 8. 什么情况下选它

- ✅ 约束口径是 ①（工具链/流水线管控），且希望**保留 Git 事件驱动**的体验。
- ✅ 需要完整的构建审计链路（谁在什么时间渲染了什么版本）。
- ✅ 渲染产物的归档与生命周期管理是一等需求（GCS 天然支持）。
- ✅ 团队不想自己维护一个渲染服务（不想写 Go、担升级）。
- ❌ 约束口径是 ② 或 ③ → 换集群内路径。
- ❌ 需要高频参数化调用 → [B](04-render-service-api.md)。
- ❌ 需要产物直接收敛到集群 → [D](06-gitops-render-controllers.md)。

---

## 9. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| 触发器不触发 | GitHub App 未授权该仓库 / branch 过滤不匹配 | 重新连接仓库；`gcloud builds triggers describe` 看配置；看 GitHub 侧 check 状态 |
| `helm pull` 拉不到私有 chart | build 里没有 registry 凭据 | Artifact Registry 用 SA token；或用 `--repository-config` 配凭据文件（Secret Manager 注入） |
| `kubectl apply` 报连不上集群 | 集群私有控制面 + build 出口 IP 未授权 | 给集群节点/控制面加 build 出口 IP；或用 ③ 的集群内 Job 方案 |
| 构建很慢 | 冷启动 + 每次现拉 chart | 预热镜像层（把 chart 打进镜像）；开 Cloud Build 缓存 |
| 产物在 GCS 但没人部署 | 缺"制品 → 部署"的衔接 | 明确设计：GitOps 控制器订阅，或集群内 Job 定时拉取 |
| PR 能跑出部署 | PR 触发 + 配了部署步骤 | PR 触发只做 lint/render；部署步骤用 `--require-approval` 或只绑 main |
| 同一 commit 触发了多次构建 | push + PR 双触发 | 触发器只保留需要的那一个类型 |
