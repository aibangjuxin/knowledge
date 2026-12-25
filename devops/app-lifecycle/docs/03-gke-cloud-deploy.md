# 03 — GCP 场景:GKE 上的 Cloud Deploy 全套

> **一句话结论**:在 GCP project 里给 GKE 做交付,**Cloud Deploy 就是那个"缺的那层"**——
> 它把 **应用制品 → 多个环境 → 审批 → 金丝雀 → 回滚** 做成托管服务。
> OLM 在这个场景里的位置很窄:**管理集群里的 operator**,而不是管理你的应用。

> 官方定义:Cloud Deploy 是 managed service,**按 promotion sequence 把应用交付到一系列 target 环境**。

---

## 1. 资源模型(记住这 7 个词)

| 资源 | 是什么 |
|---|---|
| **DeliveryPipeline** | 一条交付流水线:**promotion sequence**(target 的顺序)+ 引用各 target |
| **Target** | 一个部署目的地(GKE 集群 / GKE 集群组 / Run / 第三方)+ 可选 **approval**、**deployParameters**、**custom target** |
| **Release** | 一次"发布":**每个 target 的 rendered manifest**(镜像被钉到具体版本) |
| **Rollout** | 把某个 release 部署到某个 target 的一次执行 |
| **Approval** | target 上 `requireApproval: true` 时产生的待批条目(会发 Pub/Sub 消息) |
| **Job** | target 上挂的前置/后置动作(verify、predeploy、postdeploy) |
| **DeployPolicy** | 对 rollout 动作的**时间窗限制**(冻结窗口) |

**核心心智模型**:
```
定义 pipeline + target(声明拓扑)
   → 创建 release(渲染 manifest,钉住镜像)
   → 自动创建 rollout,部署到第一个 target
   → 逐级 promote(每个 target 之间可能有 approval)
   → 最后一个 target = 生产
```

> 重要约束:**同一个 delivery pipeline 内 target 不能重名**;但**多个 pipeline 可以共用同一个 target**。
> 这就是"同一个 prod 集群可以被 dev 流水线和主干流水线共同晋级"的实现方式。

---

## 2. 一份可用的 pipeline 定义

```
apiVersion: deploy.cloud.google.com/v1
kind: DeliveryPipeline
metadata:
  name: example-app-pipeline
description: example-apiname1 的交付流水线
serialPipeline:
  stages:
  - targetId: dev
  - targetId: staging
  - targetId: prod
---
apiVersion: deploy.cloud.google.com/v1
kind: Target
metadata:
  name: dev
description: 开发环境
gke:
  cluster: projects/example-project/locations/us-central1/clusters/example-dev-cluster
---
apiVersion: deploy.cloud.google.com/v1
kind: Target
metadata:
  name: staging
description: 预发环境
gke:
  cluster: projects/example-project/locations/us-central1/clusters/example-staging-cluster
---
apiVersion: deploy.cloud.google.com/v1
kind: Target
metadata:
  name: prod
description: 生产环境
requireApproval: true
gke:
  cluster: projects/example-project/locations/us-central1/clusters/example-prod-cluster
```

要点:

- pipeline 与 target **可以写在同一个文件里**(也可以拆开,target 用同一份定义复用);
- **promotion sequence 就是 stages 的顺序**;
- `requireApproval: true` 放在 **target** 上,不是 pipeline 上。

### 2.1 典型 GKE target 的补充字段

```
apiVersion: deploy.cloud.google.com/v1
kind: Target
metadata:
  name: prod
gke:
  cluster: projects/example-project/locations/us-central1/clusters/example-prod-cluster
  # 多集群场景:用 cluster selector 匹配一组集群
deployParameters:
  - key: image-tag
    value: v1
  - key: replicas
    value: "3"
```

> Cloud Deploy 字段随版本演进较快,**以 `gcloud deploy targets --help` 与官方 reference 为准**;
> 本文给出的是稳定的骨架:`gke.cluster`(集群 URI)、`requireApproval`、`deployParameters`。

---

## 3. Skaffold:Cloud Deploy 的渲染层

Cloud Deploy 用 **Skaffold** 做"manifest 渲染 + 镜像替换"。最小配置:

```
apiVersion: skaffold/v4beta11
kind: Config
metadata:
  name: example-app
build:
  artifacts:
  - image: registry.example.com/example-apiname1
    docker:
      dockerfile: Dockerfile
deploy:
  kubectl:
    manifests:
    - k8s/deployment.yaml
    - k8s/service.yaml
```

要点:

- `build.artifacts[].image` 决定了"**镜像名**";发布时用 `--images=image=tag` 告诉 Cloud Deploy 用哪个新镜像;
- `deploy.kubectl.manifests` 是要渲染进 release 的 K8s 清单;
- 也可以用 `kustomize` / `helm` 段落代替 kubectl(Skaffold 支持 helm/kustomize/buildpacks);
- release 里存的是 **rendered manifest + 具体镜像**,所以**同一个 release 在不同 target 上内容一致**,差异由 target 的 deployParameters / profile 决定。

---

## 4. 日常命令(已核对官方 reference)

### 4.1 注册与查看

```
# 一次性注册 pipeline 与 targets(也用于 deploy policy)
gcloud deploy apply --file=clouddeploy.yaml --region=us-central1 --project=example-project

# 看拓扑
gcloud deploy delivery-pipelines describe example-app-pipeline --region=us-central1
gcloud deploy delivery-pipelines export example-app-pipeline --region=us-central1

# 看目标
gcloud deploy targets list --region=us-central1
gcloud deploy targets describe prod --region=us-central1
gcloud deploy targets export prod --region=us-central1
```

### 4.2 创建 release 并部署到第一个 target

```
gcloud deploy releases create release-001 \
  --delivery-pipeline=example-app-pipeline \
  --region=us-central1 \
  --project=example-project \
  --skaffold-file=skaffold.yaml \
  --images=example-apiname1=gcr.io/example-project/example-apiname1:v1.2.3
```

常用变体:

- `--from-k8s-manifest=path/to/k8s.yaml`:没有 skaffold.yaml 时让 Cloud Deploy 自动生成;
- `--to-target=prod`:直接投放到指定 target(仍属于该 pipeline);
- `--disable-initial-rollout` / `--enable-initial-rollout`:只创建 release,不自动开始第一次 rollout;
- `--gcs-source-staging-dir`:源码暂存桶,默认 `gs://[DELIVERY_PIPELINE_ID]_clouddeploy/source`;
- `--labels` / `--annotations`:给 release 打标(审计用,推荐带上 commit / 版本号);
- `--deploy-parameters`:覆盖 target 上的 deployParameters。

### 4.3 晋级与审批

```
# 晋级到下一个 target
gcloud deploy releases promote release-001 \
  --delivery-pipeline=example-app-pipeline \
  --to-target=staging \
  --region=us-central1

# 查看待审批
gcloud deploy approvals list --region=us-central1

# 批准 / 拒绝
gcloud deploy approvals approve APPROVAL_ID --region=us-central1
gcloud deploy approvals reject  APPROVAL_ID --region=us-central1
```

> `approvals` 子命令的具体形态请以 `gcloud deploy approvals --help` 为准(不同 SDK 版本略有差异)。

### 4.4 回滚与重投

```
# 把 target 回滚到上一个 rollout
gcloud deploy targets rollback prod --region=us-central1

# 重新部署该 target 上最后一个 release
gcloud deploy targets redeploy prod --region=us-central1
```

---

## 5. 金丝雀:两种做法

### 5.1 Cloud Deploy 原生 canary target

在 prod target 上声明 canary,并在 target 的 `gke` 下指定被切流量的 Service:

```
apiVersion: deploy.cloud.google.com/v1
kind: Target
metadata:
  name: prod
requireApproval: true
gke:
  cluster: projects/example-project/locations/us-central1/clusters/example-prod-cluster
canary:
  runtimeConfig:
    gke:
      serviceName: example-apiname1
      serviceAccount: example-canary-sa
      percent: 10
```

语义:先按 `percent` 把一部分流量给新版本,验证通过再晋级到 100%。
(canary 的 `runtimeConfig` 支持多种运行时,GKE 只是其中一种;字段以 `gcloud deploy reference` 为准。)

### 5.2 集群内做金丝雀:Argo Rollouts / Flagger

如果你已经在用 Argo CD 管理应用(见 [04](04-own-services.md)),
可以**把 Cloud Deploy 的 target 当作"环境边界"**,而把灰度交给集群内的 Rollouts:
Cloud Deploy 只负责"哪个环境、哪个版本",Rollouts 负责"这个环境里怎么放量"。

> **不要两套都做**:同一份服务既被 Cloud Deploy canary 切流、又被 Rollouts 切流,
> 会出现流量权重互相覆盖的诡异现象。**选一个层做灰度**。

---

## 6. Job:发布前后的自定义动作

target 可以挂 job,典型三类:

| Job 类型 | 时机 | 典型用途 |
|---|---|---|
| **verify** | 部署前 | 冒烟测试 / 连通性检查(失败则不部署) |
| **predeploy** | 部署前 | 数据迁移、准备 |
| **postdeploy** | 部署后 | 回归测试、通知、冒烟 |

job 本质是**跑一个容器镜像**,所以:

- 镜像要能访问目标集群(用 Workload Identity 或服务账号密钥,别写死凭据);
- job 是**一次性容器**,不是常驻 controller;
- 分析型验证(基于 Cloud Observability 指标判断健康)属于 Cloud Deploy 的 **analysis** 能力,与 job 并列但机制不同。

> 字段细节见 Cloud Deploy 文档的 deploy hooks / analysis job 章节。

---

## 7. DeployPolicy:给 rollout 加"冻结窗口"

这是 Cloud Deploy 里最容易被忽略、但对生产最有用的一块。**deploy policy 限制 rollout 动作**,用于封网/节假日冻结。

### 7.1 判定顺序(官方原文要点)

1. 先检查 **IAM 权限**——权限不够就直接不执行,不再评估 policy;
2. 找适用的 policy(按 target / delivery pipeline 匹配);
3. 评估 action 是否被 rule 覆盖,**以及当前时间是否落在 timeWindows 内**;
4. 落在窗口内且 rule 命中 → **阻断该动作**。

### 7.2 可被限制的动作

```
ADVANCE        推进 rollout 阶段被禁止
APPROVE        批准晋级被禁止
CANCEL         取消 rollout 被禁止
CREATE         创建 rollout 被禁止(注意:release 仍可创建,只是不会产生 rollout)
IGNORE_JOB     忽略 job 被禁止
RETRY_JOB      重试 job 被禁止
ROLLBACK       回滚被禁止
TERMINATE_JOBRUN  终止 job run 被禁止
```

### 7.3 YAML 示例

```
apiVersion: deploy.cloud.google.com/v1
kind: DeployPolicy
metadata:
  name: freeze-weekends
description: 周末与封网期冻结生产变更
selectors:
  - deliveryPipeline:
      id: "*"
    target:
      id: prod
rules:
  - id: block-all-actions
    action: rolloutRestriction
    timeWindows:
      timeZone: Asia/Shanghai
      weeklyWindows:
        - daysOfWeek: [FRIDAY]
          startTime: "17:00"
          endTime: "24:00"
        - daysOfWeek: [SATURDAY, SUNDAY]
          startTime: "00:00"
          endTime: "24:00"
```

规则要点:

- selector 里各字段之间是 **AND**,多个 selector 之间是 **OR**;`id: "*"` 表示"全部"(只支持全选,不支持任意通配);
- 每个 rule 至少一个 `timeWindows`,里面至少一个 `oneTimeWindows` 或 `weeklyWindows`;
- `timeZone` **必填**;
- 一次性窗口(年度封网)用 `oneTimeWindows`,`start`/`end` 格式 `"2024-12-22 17:00"`;
- 每项目/区域最多 **1000** 条 deploy policy;
- 权限:`roles/clouddeploy.policyAdmin`(含 create/update/delete/get/list/override),
  `roles/clouddeploy.policyOverrider`(仅 override)——**override 可以临时放行**,要纳入审计。

---

## 8. 与 OLM / Config Sync 的分工(本场景的关键)

| 要装的东西 | 用什么 |
|---|---|
| 你的业务应用 | **Cloud Deploy**(多环境晋级 + 审批 + 审计) |
| 集群里的 operator(Cert Manager、Argo CD、数据库 operator 等) | **OLM**(catalog/channel/依赖)或 **Config Sync**(铺 YAML) |
| 集群配置与策略的统一收敛 | **GKE Config Sync**(Git/OCI/Helm chart 作为 source of truth) |
| 应用内部的灰度与自动回滚 | **Argo Rollouts / Flagger**(见 [04](04-own-services.md)) |

**Config Sync 的官方定位**(GKE 文档原文):它是 **"included with GKE 的 GitOps 服务"**,
持续监控 source of truth(Git 仓库 / OCI 镜像 / Helm chart)并把集群状态收敛过去;
优势是与 GKE、Policy Controller、Workload Identity Federation、Cloud Monitoring 的**原生集成**、
**内置可观测性**(控制台 dashboard + CLI 查 reconcile 问题)、以及**多集群多团队的横向扩展能力**。

→ 如果你想要"Google 托管的 GitOps"又不想自己运维 Argo CD,**Config Sync 是 GCP 原生答案**;
Cloud Deploy 与 Config Sync **可以叠加**:Cloud Deploy 管"发布流水线与晋级",Config Sync 管"集群基线配置"。

---

## 9. 落地路线(建议)

| 阶段 | 做什么 | 完成标准 |
|---|---|---|
| **P0** | 启用 API(Cloud Deploy / Cloud Build / GKE / GCS);建一个 pipeline + dev/prod 两个 target;用 `gcloud deploy apply` 注册 | 能手动创建一个 release 并落到 dev |
| **P1** | 接 CI(Cloud Build 构建 → 推 Artifact Registry → 调 `releases create`);release 上带 labels/annotations | 一次 commit 能自动产生一个 release |
| **P2** | 加 staging;给 prod 加 `requireApproval`;再加一个 approval 流程(或接 Pub/Sub 通知) | prod 晋级需要人工点确认 |
| **P3** | 上 deploy policy(封网冻结)+ rollback 演练;再考虑 canary target 或集群内 Rollouts | 出问题能一键回滚,且冻结窗口生效 |
| **P4** | 把 operator 的安装从"手工 YAML"迁到 OLM 或 Config Sync | 集群扩展有版本、有来源、有依赖关系 |

## 10. 前置条件与权限(速查)

- **API**:启用 Cloud Deploy、Cloud Build、GKE、Cloud Storage;
- **典型角色**:`roles/clouddeploy.developer` / `roles/clouddeploy.jobRunner`,
  以及集群侧的 Kubernetes 权限(GKE 节点/集群 IAM 绑定);
- **源码暂存**:默认 `gs://[DELIVERY_PIPELINE_ID]_clouddeploy/source`,桶会自动创建;
- **Skaffold 版本**:可用 `--skaffold-version` 指定。

---

## 参考

- Cloud Deploy 总览:<https://cloud.google.com/deploy/docs/overview>
- GKE 快速开始:<https://cloud.google.com/deploy/docs/deploy-app-gke>
- Deploy policy:<https://cloud.google.com/deploy/docs/deploy-policy>
- gcloud deploy references:<https://cloud.google.com/sdk/gcloud/reference/deploy>
- Config Sync 总览:<https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/overview>
