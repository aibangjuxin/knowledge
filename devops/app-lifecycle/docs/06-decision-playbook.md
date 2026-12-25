# 06 — 决策手册与落地剧本

> 这一篇是**总结与行动指南**:遇到具体问题先查这里,再回到 [02](02-lifecycle-landscape.md)
> 看原理,回到 [03](03-gke-cloud-deploy.md) / [04](04-own-services.md) / [05](05-operator-packaging.md) 看细节。

---

## 1. 30 秒决策树

```
你要解决什么问题?
│
├─ A. 把一个应用/服务发到多个环境,并且要审批、要审计
│     → GCP 项目里?  → Cloud Deploy(见 03)
│     → 开源自建?    → Argo CD + ApplicationSet(见 04 §2.2)
│
├─ B. 发版本时想要"先放 5% 流量看看,不行就退"
│     → Argo Rollouts(渐进式 + AnalysisTemplate)
│     → 想要全自动自动回滚?  → Flagger
│     → GCP 原生?        → Cloud Deploy canary target(见 03 §5)
│
├─ C. 集群里要装/升级一堆"扩展"(operator 类东西)
│     → 想要版本化 + 依赖 + 升级安全检查 → OLM(见 01/05)
│     → 想要 GCP 原生托管 + 统一 GitOps   → GKE Config Sync
│     → 只是装一个工具                     → Helm(最省事,见 05 §7)
│
├─ D. 要管云资源(不是 K8s 对象)
│     → Crossplane
│
└─ E. 要定义"新的一类资源 + 复杂状态机"
      → 写 Operator(先读 04 §7 的判据,别冲动)
```

**一句话总结**:
**应用 → GitOps/流水线;扩展 → OLM/Helm;放量 → Rollouts;云资源 → Crossplane。**

---

## 2. 剧本 A:GCP project 里的 GKE 交付(推荐姿势)

### 2.1 架构

```
  commit
    │
    ▼
Cloud Build ──构建──► Artifact Registry (镜像,不可变 tag)
    │
    ▼
gcloud deploy releases create  ──► Cloud Deploy
                                  │  DeliveryPipeline: dev → staging → prod
                                  │  dev:    自动 rollout
                                  │  staging: 自动 rollout + smoke job
                                  │  prod:   requireApproval: true
                                  ▼
                            DeployPolicy(冻结窗口)
                                  │
                                  ▼
                              GKE 集群
```

### 2.2 实施步骤

| 步 | 动作 | 命令 / 产物 |
|---|---|---|
| 1 | 启用 API | `gcloud services enable clouddeploy.googleapis.com cloudbuild.googleapis.com container.googleapis.com` |
| 2 | 建集群 | `gcloud container clusters create` + Workload Identity |
| 3 | 写 pipeline/target | `clouddeploy.yaml`(见 [03](03-gke-cloud-deploy.md) §2) |
| 4 | 注册 | `gcloud deploy apply --file=clouddeploy.yaml --region=us-central1` |
| 5 | 写 Skaffold | `skaffold.yaml`(见 03 §3) |
| 6 | CI 里发布 | `gcloud deploy releases create ... --images=...` |
| 7 | 审批流 | prod target 开 `requireApproval`;`gcloud deploy approvals list/approve` |
| 8 | 冻结窗口 | `DeployPolicy`(见 03 §7) |
| 9 | 金丝雀 | Cloud Deploy canary target **或** 集群内 Rollouts,**二选一** |
| 10 | 回滚演练 | `gcloud deploy targets rollback prod`,并在演练后记录时长 |

### 2.3 验收标准

- [ ] 一次 commit 能自动产出一个 release,且 release 带 commit SHA 标签
- [ ] prod 晋级**必须**有人工审批,且审批人可追溯
- [ ] 冻结窗口内 `releases promote` 会被拒绝
- [ ] 回滚能在 **5 分钟内**完成,并验证过
- [ ] 所有 target 都有对应的 Skaffold profile / deployParameters 差异

---

## 3. 剧本 B:自研服务(GitOps + 渐进式交付)

### 3.1 架构

```
  commit ──► Git(manifest + kustomize/helm values)
                │
                ▼
         Argo CD(ApplicationSet 生成多环境 Application)
                │  sync(selfHeal + prune)
                ▼
         Rollout(canary steps + AnalysisTemplate)
                │  setWeight 5→20→50→100
                ▼
            Prometheus 指标判定 ──失败──► 自动回退
```

### 3.2 实施步骤

| 步 | 动作 | 产物 |
|---|---|---|
| 1 | 把 manifest 收进 Git | `k8s/base` + `k8s/overlays/{dev,staging,prod}` |
| 2 | 装 Argo CD(高可用 + SSO + RBAC Project) | Helm 或官方 manifest |
| 3 | 一个环境一个 Application,先手动 sync | 验证 diff 正确 |
| 4 | 开 `automated + prune + selfHeal` | 注意 selfHeal 会改回手工改动 |
| 5 | 把 Deployment 换成 **Rollout** | canary steps + stable/canary Service |
| 6 | 写 `AnalysisTemplate`(错误率 + p99 延迟) | 指标从 Prometheus 取 |
| 7 | 多集群用 **ApplicationSet**(git generator / cluster generator) | |
| 8 | prod 的 sync 保持**手动**,或用 PR 审批驱动 | |

### 3.3 验收标准

- [ ] 在集群里手动改一个字段,Argo CD 能自动改回去(selfHeal 生效)
- [ ] 金丝雀期间 5xx 率超阈值时,**流量自动回到 0%**
- [ ] 每个 Application 都有明确 owner,且有 Project/RBAC 边界
- [ ] 镜像全部用不可变 tag / digest,没有 `latest`
- [ ] 没有"两个人同时写同一个 Deployment"(Argo CD / Flagger / Rollouts 三选一)

---

## 4. 剧本 C:集群扩展(operator)的分发

### 4.1 什么时候用 OLM,什么时候用 Config Sync

| 需求 | 选 |
|---|---|
| 装一个 operator,管住版本与升级 | **Helm**(最省事) |
| 一堆 operator,要统一版本/依赖/审批 | **OLM** |
| 想让 GCP 托管 GitOps、不想自己运维 Argo CD | **Config Sync** |
| operator 是自己写的,要发给别人 | **OLM bundle + FBC catalog**(见 [05](05-operator-packaging.md)) |

### 4.2 消费现成 operator 的最短路径

```
# 1) 找 bundle / catalog
#    - 官方 operatorhub.io
#    - 或自己维护一个 FBC catalog(见 05 §4)

# 2) 集群里挂 catalog(OLM v0)
kubectl create -f catalogsource.yaml     # CatalogSource → CatalogSource 变成 READY

# 3) 订阅 + 手动批准
kubectl create -f subscription.yaml
kubectl get installplan -n example-apiname1
kubectl patch installplan <name> -n example-apiname1 \
  -p '{"spec":{"approved":true}}' --type merge

# 4) 看结果
kubectl get csv -n example-apiname1
kubectl get pods -n example-apiname1
```

### 4.3 验收标准

- [ ] 每个 operator 都有明确的 owner(OLM 还是 Helm,不是两者)
- [ ] 生产上的 operator 升级是 **Manual 审批**,不是自动
- [ ] 做过一次 operator **降级演练**(切回旧 CSV)
- [ ] 有 catalog 镜像的版本化 tag,能回滚索引本身

---

## 5. 三种"全家桶"组合

| 组合 | 组成 | 适用 | 代价 |
|---|---|---|---|
| **A. GCP 原生** | Cloud Build + Cloud Deploy + GKE + Config Sync | 已在 GCP、成本敏感、想要托管 | 灰度能力弱(需自己补 Rollouts 或用 canary target) |
| **B. 开源全家桶** | Argo CD + Argo Rollouts + Argo(事件/工作流) | 要完整 GitOps + 渐进式 | 要自己运维 2~3 个控制器 |
| **C. 混合(推荐起点)** | Cloud Deploy(审批/晋级) + Argo CD(收敛) + Rollouts(放量) | 既要审批又要 GitOps | **必须明确"单一写者"**(见 04 §4) |

---

## 6. 反模式清单(见到就改)

| # | 反模式 | 为什么错 | 改成 |
|---|---|---|---|
| 1 | 同时用 Cloud Deploy 和 Argo CD 写同一批资源 | 互相打架,谁后写谁赢 | 单一写者,或职责分离(CD 只审批) |
| 2 | Rollouts 和 Flagger 同时管一个 Deployment | 两套控制器抢同一对象 | 二选一 |
| 3 | Git 里同时有 Deployment 和 Rollout | 同上 | 只留 Rollout |
| 4 | 用 `latest` 镜像 | 无法回滚、无法复现 | 不可变 tag / digest |
| 5 | 金丝雀只看 Pod 是否 Ready | 健康 ≠ 业务正确 | AnalysisTemplate 查业务指标 |
| 6 | 没有 traffic router 却要求精确流量比例 | 权重是近似值 | 上 Istio/Gateway API,或接受近似 |
| 7 | OLM 和 Helm 装同一个 operator | 状态不一致 | 选一个 owner |
| 8 | Operator 权限直接写 `*` | 供应链风险 | 最小权限 |
| 9 | catalog 里版本链断裂(replaces 缺失) | 升级路径算不出来 | opm validate + CI 卡住 |
| 10 | 生产 operator 自动升级 | 出事无法控制 | Manual 审批 |
| 11 | Argo CD 凭据进 Git | 泄露 | SOPS/Sealed Secrets/External Secrets |
| 12 | 没有演练回滚 | 真出事时手生 | 定期做回滚演练并记录时长 |
| 13 | 一个应用两个 Application 同步到同一个 namespace | 互相 prune | 一个应用一个 Application |

---

## 7. 上线前检查清单(通用)

**期望状态层**
- [ ] 期望状态的**唯一载体**明确(Git / catalog / pipeline 文件),且有 code review
- [ ] 所有引用都指向不可变版本(tag / digest / CSV 版本号)
- [ ] 有 `validate` 环节(`opm validate` / `kubectl apply --dry-run=server` / Skaffold render)

**执行层**
- [ ] 每一类资源有且只有一个 owner
- [ ] 控制器有高可用与资源限制
- [ ] 权限最小化;服务账号用 Workload Identity,不落密钥

**放量层**
- [ ] 有明确的金丝雀步骤与观察窗口
- [ ] 有业务指标(错误率、延迟、饱和度),不只是 Pod 状态
- [ ] 有自动中止与人工中止两条路径

**可运维层**
- [ ] 有 release / rollout 的可追溯记录(commit、审批人、时间)
- [ ] 回滚路径写进 runbook,并且演练过
- [ ] 有冻结窗口机制(变更冻结期)
- [ ] 出问题时的"谁能做什么"写清楚了(`roles/clouddeploy.policyOverrider` 这类临时权限要审计)

---

## 8. 术语表

| 术语 | 含义 |
|---|---|
| **reconcile / 调谐** | 控制器不断把实际状态拉向期望状态的过程 |
| **promotion / 晋级** | 把一个制品从环境 A 推到环境 B |
| **golden signals** | 延迟(L)、流量(T)、错误(E)、饱和度(S) |
| **analysis** | 金丝雀期间按指标做自动判定 |
| **bundle** | 一个 operator 版本的制品(镜像 + CSV + CRD) |
| **FBC** | File-based Catalog,用目录结构 + JSON 描述 catalog |
| **channel** | catalog 里的一条版本链(stable/fast 等) |
| **CSV** | ClusterServiceVersion,OLM 的安装单元描述 |
| **InstallPlan** | OLM 生成的"将要安装什么"的计划,需批准 |
| **drift** | 集群实际状态与期望状态的偏离 |
| **selfHeal** | Argo CD 自动把偏离改回去 |
| **traffic router** | 能按比例/规则切流量的组件(Istio/NGINX/Gateway API) |
| **single writer** | 同一批资源只能由一个控制器写 |

---

## 9. 90 天路线图(通用模板)

| 阶段 | 目标 | 关键动作 |
|---|---|---|
| **第 1–2 周** | 看清现状 | 盘一遍:谁在写集群?有没有两个工具抢?镜像有没有 `latest`? |
| **第 3–6 周** | 建立单一写者 | 选定 GitOps 或 Cloud Deploy 其中之一作为唯一写者;把 YAML 收进 Git |
| **第 7–10 周** | 建立晋级与审批 | 多环境 + prod 审批 + 冻结窗口 + 回滚演练 |
| **第 11–13 周** | 建立灰度与观测 | Rollout + AnalysisTemplate + 指标看板 |

> 每阶段都要有**可验证的产出**(演练记录、指标图、审计日志),而不是"配置好了"。

---

## 参考

- 关联文档:[01 OLM 概念](01-what-is-olm.md) · [02 生态横评](02-lifecycle-landscape.md) ·
  [03 Cloud Deploy](03-gke-cloud-deploy.md) · [04 自研服务](04-own-services.md) ·
  [05 Operator 打包分发](05-operator-packaging.md)
- Cloud Deploy:<https://cloud.google.com/deploy/docs>
- Argo CD:<https://argo-cd.readthedocs.io/>
- Argo Rollouts:<https://argo-rollouts.readthedocs.io/>
- Flagger:<https://flagger.app/>
- OLM:<https://olm.operatorframework.io/>
- GKE Config Sync:<https://cloud.google.com/kubernetes-engine/enterprise/config-sync>
