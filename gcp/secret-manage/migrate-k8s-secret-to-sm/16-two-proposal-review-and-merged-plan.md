# 16 · 两份方案评审（A vs B）与合并方案

> **文档性质**：对两份外部候选答案（A / B）的**评审结论 + 合并后的评估方案**。
> **不修改**本目录任何既有文档；本篇只做「评审 + 合并 + 勘误」，既有文档仍是执行时的唯一事实来源。
> **事实基准**：本目录 [12-quick-start-two-paths.md](12-quick-start-two-paths.md) / [02-architecture-options.md](02-architecture-options.md) / [adr/](adr/README.md)（已逐条对照官方文档核对，2026-12-13）。
> **评审时间**：2026-12-20

---

## 0. TL;DR

- **判定：B 答案更好**。理由不是"更长"，而是它**把问题拆成了可交付的工程步骤**（盘点 → 建密 → 授权 → 灰度 → 收口 → 运营），并且**区分了 violation 轴与 CVE 轴**——这正是原始问题里"violation 或者说 CVE"两种动因的差别。
- **A 答案唯一的硬优势**：它比 B 更早、更明确地指出「**不要把 Secret Manager 的值同步进 K8s Secret 作为长期方案**」。这是本次评审最重要的一条判断，A 说对了，B 说得绕（把 sync 列为"过渡"是对的，但没说清"它不能计入关闭证据"）。
- **但 A 的可执行性差**：字段名、命令、flag 有多处会直接报错；排期（"6 周"）没有门禁、没有防回流、没有工作拆分依据。
- **两答案共同的硬伤**：都把 SecretProviderClass 写成了**开源 CSI Driver 的 GCP provider 格式**（`provider: gcp` / `parameters.objects` / `driver: secrets-store.csi.k8s.io`）——**GKE 托管 add-on 不认这套**，照抄必然 Pod 卡 `ContainerCreating`。
- **合并方案**：取 A 的架构判断 + B 的执行骨架 + 本仓库已核对的官方事实（`provider: gke`、`driver: secrets-store-gke.csi.k8s.io`、`gcloud secrets versions add`、SecretSync 定位、版本约束、CVE 双轴），见第 4 节。

---

## 1. 评审维度与打分

| 维度 | A 答案 | B 答案 | 说明 |
|---|:---:|:---:|---|
| **问题定性（violation / CVE / 审计三轴）** | ⚠️ 混为一谈 | ✅ **明确分表** | B 单独列出三类动因，直接决定"迁移能不能关闭问题" |
| **终态架构判断** | ✅ **强**：明确反对"同步回 K8s Secret 作长期方案" | 🔶 弱：说了 sync 是过渡，但没给"不能计入关闭证据"的硬结论 | **A 唯一明显领先项**，合并稿需保留并强化 |
| **架构选型完整度** | 🔶 两种（add-on / ESO） | ✅ **三种**（add-on / sync / 应用内 SDK 直读）并给出"主 + 辅"结论 | B 的分层更贴近真实遗留系统（env-only 应用大量存在） |
| **可执行性（命令 / YAML 能否跑）** | ❌ 多处报错 | ❌ 同样多处报错 | 见第 3 节勘误表；**两份都不能直接抄** |
| **分阶段与灰度** | 🔶 三阶段（双写/灰度/切换），无门禁 | ✅ **Phase 0→5**，含双写窗口与灰度比例 | B 的阶段划分可直接进项目管理 |
| **风险与回滚** | 🔶 回滚描述有误（"切回 SPC 旧版本号"） | ✅ 风险表 5 条 + 缓解措施 | B 明显更好 |
| **IAM / 权限模型** | ✅ 最小权限 + KSA principal | ✅ 最小权限 + KSA→GSA 绑定 | 两者思路对；**但身份模型统一到本仓库 ADR-002（KSA principal 直接绑，不经 GSA）** |
| **合规收口（防回流）** | ❌ 未提 | ✅ 提了 Gatekeeper / OPA + CI 拦截 | B 有，但只是"提了一句"，没给策略落点 |
| **CVE 与版本约束** | ❌ 未提版本下限 | ✅ 给了 add-on ≥1.27.14 / 轮换 ≥1.32.2 | B 更好，但**仍把 CVE 当成迁移能一起关掉**（要纠正） |
| **工作量估算依据** | ❌ 拍脑袋"6 周" | 🔶 有拆解但无公式 | 估算模型见 [09-smooth-migration-playbook.md](09-smooth-migration-playbook.md) |
| **与本仓库既有沉淀的衔接** | ❌ 与既有 ADR 结论冲突 | ❌ 与既有 ADR 结论冲突 | 合并稿统一到既有 ADR 口径 |

**加权判定：B 胜。**

- A 的价值 ≈ **一条正确的架构直觉**（终态别把 SM 同步回 K8s Secret）。
- B 的价值 ≈ **一套可执行的迁移动线 + 合规双轴框架 + 风险治理**。
- 现实是：**架构直觉决定方向正确，迁移动线决定项目做得完**。故取 B 为主体、嵌 A 的架构判断。

---

## 2. 两份答案各自的优点（要保留进合并稿）

### 2.1 A 答案值得保留的三点

1. **终态判断**："不要把 Secret Manager 的值直接同步进 `Secret` 对象（etcd 明文）作为长期方案"——**这是本次评审的定盘星**，与本仓库 [ADR-001](adr/ADR-001-secret-backend-and-injection-pattern.md)、[ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) 一致。
2. **收益口径清晰**：版本 / 轮换 / 审计 / 细粒度 IAM / Pod 运行时取最新版本——这五条是**向合规方交差时最好用的语言**。
3. **回滚保底思路**：不要过早删除旧 K8s Secret，直到完全切换完成（方向对，表述需修正）。

### 2.2 B 答案值得保留的六点

1. **动因三分类**（策略 violation / CVE / 审计要求）→ 直接决定方案严格程度。
2. **三方案分层**：add-on（主）/ sync（跳板）/ SDK 直读（辅），并给出"A 为主 + C 为辅"的终态组合。
3. **限制点诚实**：add-on 不支持 Windows 节点、只能挂文件不能变 env 变量——**这是排期估算的输入**，A 完全没提。
4. **Phase 0→5 阶段化** + 双写过渡窗口 + 灰度比例，可直接映射到项目管理。
5. **风险表 5 条**（挂载失败 / IAM 配错 / env 依赖 / 策略回潮 / CMEK 与 region）——其中"IAM 配错是最常见坑"是实战经验。
6. **双端收口**：技术侧（Gatekeeper 禁建 Secret）+ 流程侧（CI 拦截）——与本仓库 [ADR-005](adr/ADR-005-admission-control-and-prevention.md) 同构。

---

## 3. ⚠️ 两份答案的技术勘误（照抄会失败）

> 完整错误写法对照表见 [12-quick-start-two-paths.md](12-quick-start-two-paths.md) 第 6 节。下表只列**在 A/B 中实际出现**的错误。

| # | 出现在 | ❌ 错误写法 | ✅ 正确写法 | 后果 |
|---|:--:|---|---|---|
| 1 | A + B | SPC 用 `provider: gcp` + `parameters.objects`（A 是 `parameters.secrets` 数组） | GKE 托管 add-on：`apiVersion: secrets-store.csi.x-k8s.io/v1` + `provider: gke` + `parameters.secrets: \|`（**块字符串**） | A：字段层级错；B：用的是开源 CSI Driver 的 GCP provider 格式 → 两者 Pod 均挂载失败 |
| 2 | A + B | Deployment 用 `driver: secrets-store.csi.k8s.io`（B）/ `volumeHandle`（A 无） | `driver: secrets-store-gke.csi.k8s.io` + `volumeAttributes.secretProviderClass: <SPC 名>` | driver 不存在 → Pod 卡 `ContainerCreating` |
| 3 | A | `gcloud secrets create --secret-name= --secret-value= --secret-value-file=` | `gcloud secrets create NAME` → `printf '%s' "$V" | gcloud secrets versions add NAME --data-file=-` | flag 不存在，命令直接失败 |
| 4 | A | `gcloud secret versions create` | `gcloud secrets versions add` | 无 `gcloud secret` 命令组 |
| 5 | A | SPC 的 `secrets:` 写成 YAML 列表 | `secrets: \|` 块字符串，每行 `- resourceName: ...` + `path: ...` | 列表格式解析失败 |
| 6 | A | 以为 GKE add-on 能"同步成 K8s Secret"（并把 sync 当加号） | 官方明确 **add-on 不支持**同步；要用同步请走 `SecretSync`（需 GKE ≥ 1.33） | 方案选错，且合规证据不成立 |
| 7 | A | `gcloud secrets create --region=us-east1` | 全局：`--replication-policy=automatic`；区域：按 [05-runbook-commands.md](05-runbook-commands.md) 的区域写法（location 需与集群区域一致） | flag 不存在 |
| 8 | B | `gcloud secrets addIamPermissions` | `gcloud secrets add-iam-policy-binding` | 命令不存在 |
| 9 | B | GSA→KSA 绑定 `roles/iam.workloadIdentityUser` + `serviceAccount:PROJECT.svc.id.goog[ns/sa]` | 统一走 **KSA principal** 直接绑 `roles/secretmanager.secretAccessor`（见 [ADR-002](adr/ADR-002-identity-model.md)） | 多一跳身份，多一处可配错点 |
| 10 | B | "add-on（1.27+）"与"Secret Sync"混用，暗示 add-on 可同步 | add-on ≥ `1.27.14-gke.1042001`；自动轮换 ≥ `1.32.2-gke.1059000`；Secret Sync 需 ≥ `1.33` | 版本判断错，排期失真 |
| 11 | A | 回滚 = "把 Pod 切回 SecretProviderClass 的旧版本号" | 回滚 = **切回旧 K8s Secret 引用**（保留旧对象直到观察期结束）；版本回退只在 GSM 侧做，且不可逆风险另计 | 回滚动作无效 |
| 12 | A + B | 默认"迁移可一并关闭 CVE" | **双轴**：迁移关闭 violation 轴；CVE 轴需单独升级关闭（如 GCP-2025-006 需升级节点池版本） | 合规陈述失实 |

> 另有 `kind: SecretSyncConfig`、`secretName: PROJECT:region/name`、`workloadPoolConfig` 等常见错法，**A/B 均未出现**，详见 12 号文档第 6 节。

---

## 4. 合并后的评估方案（B 为主体 + A 的架构判断 + 已核对事实）

### 4.1 一句话结论

> **终态 = GKE Secret Manager add-on（CSI 文件挂载）+ Workload Identity + 自动轮换**；
> **过渡桥 = `SecretSync`（仅在应用无法读文件时用，且不计入 violation 关闭证据，必须带退出计划与截止日期）**；
> **收口 = Gatekeeper/Policy Controller 准入 + CI 拦截 + 双轴证据包**。

### 4.2 目标架构三选一（合并 A 的分层 + B 的定位）

| 方案 | 机制 | 集群内是否产生 K8s Secret | 适用 | 定位 |
|---|---|:--:|---|---|
| **A. add-on（CSI 挂载）** | 托管 driver `secrets-store-gke.csi.k8s.io` 以 Pod 的 WI 身份调 `AccessSecretVersion`，写入容器内只读文件 | **否** | 应用能读文件（绝大多数） | **终态主路径** |
| **B. `SecretSync`** | 同上，但把内容写回 K8s `Secret` 对象 | **是** | 应用只能读 env / 必须用 Secret API | **过渡跳板，不计入关闭证据** |
| **C. 应用内 SDK 直读** | Pod 用 WI + Client Library 运行时取，密钥只在进程内存 | 否 | 密钥需程序动态使用（签名、加密主密钥） | 辅助，按需 |

### 4.3 迁移动因必须先分类（合并 B 的三分类 + 双轴纠正）

| 动因 | 迁移能否关闭 | 附加动作 |
|---|:--:|---|
| 策略 violation（集群内不得存在承载敏感值的 K8s Secret） | ✅ 能 | 双端收口：准入策略 + CI |
| 审计要求（密钥级可审计 / 可轮换 / CMEK） | ✅ 能 | 开启 Data Access 日志、CMEK、轮换计划 |
| **CVE** | 🔶 **部分** | **单独立项**：迁移只消除触发前提，修复靠升级（GCP-2025-006 需升级节点池版本；CVE-2024-3177 需升级 kube-apiserver） |

> 双轴映射与证据对照表见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md)，自查脚本 `scripts/10-cve-exposure-check.sh`（FAIL 必须清零）。

### 4.4 分阶段计划（合并 A 的双写/灰度 + B 的 Phase 0→5 + 本仓库 Wave 0~5）

| 阶段 | 内容 | 门禁（Gate） | 产物 |
|:--:|---|---|---|
| **Phase 0 盘点** | 用 `scripts/00-inventory-k8s-secrets.sh` + `09-violation-triage.sh` 出清单：K8s Secret → GSM Secret 映射、消费方 workload、注入方式（env / envFrom / volume）、敏感度分级 | 清单覆盖率 ≥ 100%，且每条都有消费方 | 映射表 + 迁移分级建议 |
| **Phase 1 建密** | `scripts/01-create-sm-secrets.sh` 幂等建 GSM Secret（global / regional）+ 写版本 + 标签；**导入走 `--data-file`，不 shell 明文回显** | 导入后查 Audit Log 确认无泄露；版本数与命名符合规范 | GSM Secret 清单 + 导入审计证据 |
| **Phase 2 通道** | 启用 add-on（+ rotation）、Workload Identity、KSA principal 授 `secretAccessor`（**按 secret 粒度**）、生成 SPC | `scripts/06-preflight-check.sh` 全绿：版本 / add-on / WI / 节点 / SPC / IAM / 审计 / 残留 | SPC + IAM 绑定表 |
| **Phase 3 影子与灰度** | 先 `07-shadow-verify.sh` 比对旧值 vs 新文件哈希；再 `04-batch-inject-csi.sh`（shadow → switch → exclusive）改写 Deployment；`08-safe-rollout.sh` 灰度滚动 + 失败自动回滚 | Pod readiness 正常；挂载文件哈希一致；轮换生效（加版本 → 一个 rotation interval → 文件哈希变化、`restartCount` 不变） | 逐 namespace 的迁移记录 |
| **Phase 4 清理与收口** | 观察 ≥ 4 周后删旧 K8s Secret（先打 label 标记）；更新 Helm / Terraform；准入策略禁建 Secret；CI 拦截 `secretRef` / 明文 Secret | `03-verify-migration.sh` 显示无残留消费方 | 关闭证据包 |
| **Phase 5 长期运营** | 轮换计划（证书类优先）、Audit Log 告警（`AccessSecretVersion` 异常）、SPC 入 GitOps、**GKE 版本升级纳入例行**（用了托管 add-on = 安全水位绑版本） | 季度复核 | 运营手册 |

### 4.5 风险与缓解（合并 B 的风险表 + A 的回滚 + 仓库 risk register）

| 风险 | 缓解 |
|---|---|
| 切换瞬间 Pod 挂不起来 | staging 全量验证 + 灰度；**保留旧 K8s Secret 引用一个短过渡窗口**；`08-safe-rollout.sh` 失败自动回滚 |
| IAM 配错导致 Pod 拿不到 secret（最常见坑） | `kubectl describe pod` 看 CSI attach event；KSA↔principal 双向核对表（ADR-002 口径）；preflight 脚本把关 |
| 应用只能读 env | 走 `SecretSync` 过渡并**登记退出计划 + 截止日期**；或推动改造读文件 |
| 策略回潮（CI 重新部署老配置） | 准入 webhook（禁建 Secret）+ CI policy check 双拦 |
| 配额打满（每次 Pod 启动一次 `AccessSecretVersion`，项目级 90,000 次/分钟） | 全量滚动分批；错峰 |
| **用了 add-on 但 GKE 版本不升** | 版本升级进例行流程（见 13 号文档） |

### 4.6 身份模型定稿（合并 A/B 后统一到 ADR-002）

```bash
# KSA principal 直接绑 secretAccessor（不经过 GSA key，不建 GSA→KSA 二次绑定）
gcloud secrets add-iam-policy-binding <SECRET_NAME> \
  --project=<PROJECT_ID> \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/<PROJECT_ID>.svc.id.goog/subject/ns/<NAMESPACE>/sa/<KSA_NAME>"
```

> `<PROJECT_NUMBER>`（数字）与 `<PROJECT_ID>`（字符串）不同，**principal URI 里必须用 number**。

### 4.7 一页纸可复制清单（校正后）

```bash
# 1) API
gcloud services enable secretmanager.googleapis.com container.googleapis.com

# 2) 建密 + 写版本（命令是 versions add，不是 versions create）
gcloud secrets create <SECRET_NAME> --project=<PROJECT_ID> --replication-policy=automatic
printf '%s' "<VALUE>" | gcloud secrets versions add <SECRET_NAME> --project=<PROJECT_ID> --data-file=-

# 3) 启用 add-on + 自动轮换（先自检 gcloud 是否支持这些 flag）
gcloud container clusters update <CLUSTER> --location=<LOCATION> \
  --enable-secret-manager --enable-secret-manager-rotation --secret-manager-rotation-interval=120s

# 4) SPC：provider 必须是 gke，secrets 必须是块字符串
#    driver 必须是 secrets-store-gke.csi.k8s.io

# 5) 验证：看文件与哈希，不看内容
kubectl exec -n <NS> <POD> -- ls -l /var/secrets
kubectl exec -n <NS> <POD> -- sha256sum /var/secrets/password.txt
```

---

## 5. 结论与后续动作

1. **对外口径**：采用合并方案（第 4 节），以 **B 的阶段结构**为骨架、**A 的终态判断**为原则、**本目录已核对事实**为唯一技术细节来源。
2. **不对外发布 A/B 原文**：两答案均含会直接失败的字段与命令，**不要进 Wiki / Issue / 评审材料**。
3. **本次评审新增的结论沉淀**（相对既有文档）：
   - 新增"两份外部候选方案的评审"视角 → 即本篇；
   - 再次确认 add-on 与 Secret Sync **不可混用**，`provider: gke` 与 `provider: gcp` 是两套东西；
   - 确认 CVE 轴必须单独立项，不能写进"迁移已修复"的合规陈述。

---

## 6. 关联文档（本目录既有沉淀，本文不重复其内容）

| 文档 | 关系 |
|---|---|
| [README.md](README.md) | 方案总入口：索引、脚本、版本约束、三个大坑 |
| [01-context-and-scope.md](01-context-and-scope.md) | 背景、violation 定性、Exit Criteria、术语表 |
| [02-architecture-options.md](02-architecture-options.md) | 四种目标架构的技术展开（本文 4.2 的依据） |
| [03-assessment-checklist.md](03-assessment-checklist.md) | 落地前 14 类评估事项 |
| [04-implementation-plan.md](04-implementation-plan.md) | Wave 0~5 实施计划与门禁（本文 4.4 的细化） |
| [05-runbook-commands.md](05-runbook-commands.md) | 端到端命令手册（本文 4.7 的完整版） |
| [06-security-compliance.md](06-security-compliance.md) | 合规控制与证据包 |
| [07-risk-register.md](07-risk-register.md) | 风险登记册（本文 4.5 的完整版） |
| [09-smooth-migration-playbook.md](09-smooth-migration-playbook.md) | 平滑迁移手册 + 工作量估算模型 |
| [12-quick-start-two-paths.md](12-quick-start-two-paths.md) | 两条路径速查 + **10 条高频错误写法对照表** |
| [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) | CVE 轴 / Violation 轴双轴映射与证据 |
| [adr/](adr/README.md) | 6 条正式 ADR（身份模型、粒度、Sync 定位、防回流、轮换） |
| [15-migration-assessment-framework.md](15-migration-assessment-framework.md) | 需求侧评估框架（上游输入） |
