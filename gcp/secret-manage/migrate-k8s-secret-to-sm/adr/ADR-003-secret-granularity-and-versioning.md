# ADR-003 · 密钥粒度与版本引用策略

| 项 | 内容 |
|----|------|
| **状态** | `Draft` |
| **日期** | 2026-06 |
| **关联** | [ADR-001](ADR-001-secret-backend-and-injection-pattern.md)、[../05-runbook-commands.md](../05-runbook-commands.md) §2/§7/§8 |

---

## 1. Context

原生 K8s Secret 的常见形态是"一个对象装多个 key"（例如 `username` + `password` + `ca.crt`）。
迁移到 GSM 时必须决定：**一个 K8s Secret 映射成几个 GSM Secret？** 以及 **SPC 里引用具体版本还是 `latest`？**

这两个选择直接决定：最小权限是否成立、轮换是否可独立进行、审计是否能归因到具体用途。

## 2. Decision Drivers

1. **最小权限**：能否只把"数据库口令"授给需要它的应用，而不给"证书"。
2. **独立轮换**：口令轮换不应强制证书一起轮换。
3. **审计归因**：一次读取应能说明"读的什么"，而不是"读的某个多合一对象"。
4. **可回滚**：新版本有问题时能退回旧版本。
5. **操作成本**：不能因为拆分导致 Secret 数量爆炸、无法维护。

## 3. Options Considered

| 方案 | 最小权限 | 独立轮换 | 审计归因 | 操作成本 |
|------|---------|---------|---------|---------|
| ① 一语义一 Secret（推荐） | ✅ | ✅ | ✅ | Secret 数量增加，需要命名规范与台账 |
| ② 一个 K8s Secret → 一个 GSM Secret（多 key 打包进一个版本） | ❌ 权限只能整体授予 | ❌ | ⚠️ 语义模糊 | 低 |
| ③ 一个 K8s Secret → 多个 GSM Secret，但共用版本 | ⚠️ | ⚠️ | ⚠️ | 中 |

## 4. Decision

### 4.1 粒度规则

1. **一个语义一个 GSM Secret**（ADR-3 规则）：`<space>-<region>-<api>-<purpose>`，例如 `myproj-asia-east1-myapp-db-password`。
2. 原生 K8s Secret 中的**每个独立用途的 key 拆成一个 GSM Secret**。
   - 例：`db-cred{username,password,ca.crt}` → `myapp-db-username` / `myapp-db-password` / `myapp-db-ca-cert`。
   - 例外：**证书对**（`tls.crt` + `tls.key`）保持在一起，因为它们是同一份身份材料、必须同时轮换。
3. **共享 Secret 必须拆**：被多个 namespace/应用引用的 Secret 按消费方拆成 per-app 副本，避免权限放大（对应 R6）。
4. **孤儿 Secret（无消费方）不迁移**，直接走下线流程（对应 R15）。

### 4.2 版本引用策略

| 场景 | SPC 中引用 | 理由 |
|------|-----------|------|
| 默认 | **具体版本号**（`versions/1`） | 官方 best practice：引用具体版本而非 `latest`，出问题可按版本回滚 |
| 启用自动轮换的集群 | 具体版本号 + 依赖 CSI 自动轮换更新 | 见下方权衡 |
| 过渡期（Secret Sync） | 具体版本号 | 避免"一个 latest 变坏影响全部" |

**`latest` 的风险**：一旦新版本有问题，所有引用 `latest` 的工作负载会同时受影响且难以定位。
**因此本 ADR 规定：生产环境的 SPC 一律写具体版本号。**

### 4.3 "固定版本"与"自动轮换"如何共存

这是本 ADR 最关键的一点，必须写清楚，否则会出现"自动轮换了但 SPC 写死版本号"的困惑：

```mermaid
sequenceDiagram
  participant OP as 操作人
  participant GSM as Secret Manager
  participant CSI as CSI Driver
  participant APP as 应用
  OP->>GSM: 1) 新增版本 versions/2
  Note over CSI: add-on 定期检查 SPC 中列出的 secret<br/>是否有更新版本
  CSI->>GSM: 读取最新可用版本
  CSI->>APP: 2) 原地更新挂载文件（Pod 不重启）
  OP->>APP: 3) 确认业务生效
  OP->>GSM: 4) disable 旧版本 → 观察 → destroy
```

- **版本号写在 SPC 里 = "期望基线"**；CSI 的自动轮换会把**最新版本**同步到挂载文件（默认 120s 间隔，最小 60s）。
- 两条可选策略，二选一并写进台账：
  - **策略 S1（推荐，滚动式）**：SPC 固定版本号；轮换 = 新增版本 → 改 SPC 版本号 → 滚动发布。可审计、可回滚，但每次轮换需要一次发布动作。
  - **策略 S2（自动式）**：启用 `--enable-secret-manager-rotation`，CSI 自动把最新版本推给容器，无需发布。运维成本低，但"当前生效版本"由 CSI 决定，回滚需要手工把 SPC 改回旧版本号。
- **强制**：同一集群内同一应用只允许一种策略；台账里登记所选策略。

### 4.4 退役与销毁

1. 删除前先 `disable` 版本（效果等同销毁但可恢复），**观察 ≥ 1 周**。
2. 确认无依赖后再 `destroy`。
3. **生产 secret 不设 expiration**（误删即事故）；临时环境才用。
4. 旧版本清理纳入季度例行（对应 R10）。

### 4.5 Secret ID 命名与层级（项目级 vs 文件夹级）

#### 4.5.1 命名模板

沿用仓库既有的 SMS 规范（见 [../../sa-secret-manage.md](../../sa-secret-manage.md)）：

`<space>-<region>-<api>-<purpose>`

示例：`myproj-asia-east1-myapp-db-password`

| 段 | 含义 | 规则 |
|----|------|------|
| `space` | 业务空间 / 事业群 | 与 GSM 所在项目一致 |
| `region` | 密钥归属区域 | 与集群区域、regional secret 的 location 保持一致 |
| `api` | 应用 / 服务标识 | 与 KSA、应用名同名，便于反查 |
| `purpose` | 用途 | `db-password` / `api-key` / `signing-key` / `ca-cert` |

硬性约束：

1. 字符集：**小写字母 + 数字 + 连字符**；不使用下划线、驼峰、空格、中文。
2. 长度 ≤ 63（保持各段可读，便于人工排查与审计）。
3. **环境（dev/staging/prod）不写进 Secret 名**，用 label `env=prod` 表达，避免"名字带 prod 的密钥被非 prod 复用"。
4. 禁止同一 Secret 跨环境复用；跨环境需要时各自建一份。
5. **禁止用 Secret 名承载"用途之外"的信息**（如不写 `owner-team-a`、不写 `2024-01` 这类易过期信息）。

#### 4.5.2 层级：项目级 vs 文件夹级

| 维度 | **项目级 Secret（默认）** | 文件夹级 / 跨项目共享 |
|------|------------------------|-------------------|
| 适用 | 单个业务线 / 团队的绝大多数密钥 | 平台级共享密钥（统一第三方 API key、跨集群公共证书） |
| IAM | 单 secret 资源级授予 KSA principal（最小权限） | 文件夹级 IAM 继承，**天然放大权限**，易出现"拿到一个角色读全部密钥" |
| 配额 | 按项目计（access 90k/min per project） | 访问量分散到多个项目，限流口径变复杂 |
| 区域化 | regional secret 在项目内指定 location | 跨区域复制策略需额外评估 |
| 审计 | Data Access 日志在 folder/org 层开启即可覆盖 | 同左，但 principal 与 secret 不在同一项目，溯源需跨项目拼装 |
| 变更影响面 | 只影响本项目 | 一个角色的变更影响多个项目 |
| 结论 | ✅ 默认 | ⚠️ 需安全团队书面批准，且必须绑定明确的平台 owner |

**决策规则**：

1. 默认一律**项目级**；跨项目共享视为例外。
2. 允许文件夹级 / 跨项目共享需同时满足：① 同一生命周期与同一轮换策略；② 有平台级 owner（不是某个业务团队）；③ 已在台账登记并说明为何不能 per-app 拆分。
3. 跨项目读取的标准做法（**不需要**文件夹级角色）：

```bash
# secret 在项目 A，集群在项目 B：在 A 上给 B 的 WI principal 授 secretAccessor
gcloud secrets add-iam-policy-binding $SECRET_NAME --project=$GSM_PROJECT_ID --role=roles/secretmanager.secretAccessor --member="principal://iam.googleapis.com/projects/$CLUSTER_PROJECT_NUMBER/locations/global/workloadIdentityPools/$CLUSTER_PROJECT_ID.svc.id.goog/subject/ns/$NS/sa/$KSA"
```

> 注意 principal 里的 pool 始终属于**集群所在项目**，secret 所在项目只是被授权方。

#### 4.5.3 必备 label

每个 GSM Secret 必须带以下 label（缺一不予通过 Gate 1）：

```text
app=<应用名>   env=<dev|staging|prod>
owner=<团队或责任人>   sensitivity=<L0|L1|L2|L3>
purpose=<用途短标签>   rotation=<周期，如 60d>
```

> label 同时是**证据包 E3**（GSM 清单）与后续治理（批量轮换、批量清理、看板分组）的依据。

### 4.6 版本数量上限与保留窗口

"版本策略"不只是"引用哪个版本"，还包括**留多少、留多久**。

| Secret 类型 | 建议保留版本上限 | 保留窗口 | 说明 |
|------------|----------------|---------|------|
| 生产 L3（签名密钥 / 主密钥） | ≤ 3 | 当前 + 上一个 | 密钥影响面大，旧版本越少越好 |
| 生产 L2（DB / 第三方凭证） | ≤ 5 | 当前 + 最近 4 个 | 覆盖 2 周内的误操作回滚 |
| 生产 L1（内部服务凭证） | ≤ 3 | 当前 + 最近 2 个 | |
| 证书类 | ≤ 3 | 当前 + 上一个 + 待生效下一个 | 便于证书提前预置 |
| 非生产 | ≤ 10 | 不限 | 便于回滚与调试，但需季度清理 |

规则：

1. **保留窗口必须 ≥ 业务最长回滚窗口**（建议 4 周，与旧 K8s Secret 保留期对齐，见 [../04-implementation-plan.md](../04-implementation-plan.md) §7）。
2. **生产 secret 不设 expiration**；版本清理靠定期作业，不靠自动过期。
3. 清理顺序固定：`disable` → 观察 ≥ 1 周 → `destroy`（每次 destroy 都是一条 ADMIN_WRITE 审计记录，可追溯）。
4. GSM 按**版本数**计费，版本数是主要成本项 → 季度版本治理必须落到人（见 [../06-security-compliance.md](../06-security-compliance.md) §7）。
5. 批量清理前先核对"该版本是否仍被 SPC 引用"（SPC 里写的是具体版本号，销毁在用的版本 = 直接挂应用）。

## 5. Compliance Impact

- 单 secret 粒度授权 → 满足"最小权限"。
- 每次读取可归因到具体用途的 secret → 满足审计归因。
- 版本化 + 延迟销毁 → 满足生命周期与"可回滚"要求。
- 拆分明细进入证据包 E3（GSM 清单）+ E8（残留/豁免）。

## 6. Consequences

**Positive**：权限可精确到用途；轮换互不牵连；审计可解释；可回滚。
**Negative**：Secret 数量增加（需命名规范 + 台账 + 定期治理）；S1 策略下每次轮换需要一次发布。
**Risks**：拆分遗漏导致应用拿不到密钥 → 用脚本按"消费方 × key"自动生成清单，避免手工遗漏；命名混乱 → 强制命名模板 + owner label。

## 7. Validation Plan

| 验证项 | 方法 | 通过标准 |
|--------|------|----------|
| 粒度正确 | 盘点表比对：K8s key 与 GSM secret 一一对应 | 无"多合一"残留 |
| 授权最小 | 逐 secret 检查 IAM | 无跨用途授权 |
| 版本可回滚 | 试点演练：指向坏版本 → 改回旧版本号 → 滚动 | 业务恢复 |
| 退役安全 | disable → 观察 → destroy 演练 | 无中断 |
| 无孤儿 | 定期扫描无消费方的 secret | 清单可处置 |
| 命名合规 | 抽查 Secret 名是否符合 `<space>-<region>-<api>-<purpose>` 且字符集 / 长度合规 | 100% 合规 |
| 层级合规 | 检查是否存在"文件夹级 / 跨项目共享密钥"且无平台 owner | 0 例外或全部有书面批准 |
| label 完整 | `gcloud secrets list --format=json` 检查 app / env / owner / sensitivity | 100% 齐全 |
| 版本数达标 | 统计每个 secret 的 enabled 版本数 | 不超过 §4.6 上限 |

## 8. Revisit Triggers

1. 应用侧提出"多个用途必须原子轮换"的新需求（→ 评估"证书对"以外的成组场景）。
2. GSM 引入新的版本别名/标签机制。
3. 合规要求"不得使用 latest"放宽。

## 9. 评审记录

| 角色 | 姓名 | 意见 | 日期 |
|------|------|------|------|
| 安全负责人 | | | |
| 平台架构负责人 | | | |
| 合规 | | | |
