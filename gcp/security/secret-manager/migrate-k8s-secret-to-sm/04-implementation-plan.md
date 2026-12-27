# 04 · 实施计划（Wave 0 → Wave 5）

> 原则：**平台先行 → 小步试点 → 分批推广 → 收紧管控 → 证据闭环**。
> 每个 Wave 都有明确的**输入、动作、产出、门禁（Gate）、回滚**。
> 门禁不通过不进入下一 Wave。

---

## 0. 总体节奏

```mermaid
gantt
  title K8s Secret → GSM 迁移（示例节奏，按实际调整）
  dateFormat YYYY-MM-DD
  section Wave 0 设计
  盘点与分级              :w0a, 2026-07-01, 10d
  架构评审与合规口径对齐    :w0b, after w0a, 5d
  section Wave 1 平台就绪
  集群前置条件整改         :w1a, after w0b, 10d
  add-on 开启 + 审计日志    :w1b, after w1a, 5d
  section Wave 2 试点
  试点应用迁移(2个)        :w2a, after w1b, 10d
  回滚演练与复盘           :w2b, after w2a, 5d
  section Wave 3 推广
  分批迁移(按命名空间)      :w3a, after w2b, 30d
  section Wave 4 收紧
  准入策略 enforce         :w4a, after w3a, 5d
  清理存量 K8s Secret      :w4b, after w4a, 10d
  section Wave 5 收尾
  合规证据包与violation关闭 :w5a, after w4b, 5d
```

> 时间是示例；真实节奏取决于第 1 号 Wave 的盘点结果（应用数量与改造工作量）。

---

## 1. Wave 0 — 盘点与设计（不碰生产）

**输入**：violation 描述、集群清单、现有 SMS 规范。

**动作**

1. 在每个目标集群跑 [scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh)，产出 `secret-inventory.csv`。
2. 按 [03-assessment-checklist.md](03-assessment-checklist.md) §15 模板逐应用填表，得出 **迁移分级**。
3. 与安全团队确认 violation 的**判定口径**（是否允许过渡期存在 K8s Secret；SecretSync 是否被接受）。
4. 输出《迁移设计说明》与本目录 02 号文档的 ADR 确认稿。
5. 明确每个应用的目标方案（A/B/C）与改造工作量。

**产出**

- `secret-inventory.csv`（含 owner、敏感度、方案、工作量）
- 《迁移设计说明》+ ADR 确认
- 《应用改造清单》（含 env → 文件 的代码改造点）

**Gate 0**
- [ ] 所有 Secret 都有 owner
- [ ] 每个应用的目标方案已确认
- [ ] violation 口径已书面确认（谁签字）

---

## 2. Wave 1 — 平台就绪

**动作**

1. **集群版本与前置条件**
   ```bash
   # 检查版本与 WI Federation
   gcloud container clusters describe CLUSTER --location LOC \
     --format="value(currentMasterVersion, workloadIdentityConfig.workloadPool)"

   # 启用 Secret Manager add-on + 自动轮换（120s 默认）
   gcloud container clusters update CLUSTER --location LOC \
     --enable-secret-manager \
     --enable-secret-manager-rotation \
     --secret-manager-rotation-interval=120s
   ```
   > 需要 ≥ 1.32.2-gke.1059000 才有自动轮换。低于该版本先升级节点/集群。

2. **确认节点池 metadata server**
   Standard 集群：确保承载业务 Pod 的节点池带 `iam.gke.io/gke-metadata-server-enabled: "true"`。

3. **GSM 侧准备**
   - 按既有 SMS 规范创建 secret（命名：`<space>-<region>-<api>-<purpose>`）
   - 生产项目启用 CMEK；需要数据驻留则建 **regional secret** 并放在集群同区域
   - 版本引用策略：**写明版本号**（如 `versions/1`），不要用 `latest`

4. **审计基线**
   - 在 folder/org 层开启 Data Access 日志（默认关闭）
   - 建 Event Notification → Pub/Sub → SOC 告警
   - 记录迁移前基线：`gcloud secrets list` + `kubectl get secrets -A` 计数

5. **配额**
   - 检查 access quota（90k/min per project），按最大集群 Pod 数估算峰值，必要时申请提升。

6. **CVE 轴并行推进**（详见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md)）
   ```bash
   # 跑一次 CVE 暴露面自查（GCP-2025-006 / CVE-2023-2878 / CVE-2025-7445 / CVE-2024-3177）
   ./scripts/10-cve-exposure-check.sh -c $CLUSTER -l $LOCATION
   ```
   - **节点池版本**需满足 GCP-2025-006 修复版（1.27.16 / 1.28.15 / 1.29.11 / 1.30.6 / 1.31.1 及以后）→ 修复在**节点池**，不在控制面，必须单独排升级窗口。
   - 若集群里有**自建**开源 CSI / sync-controller（CVE-2023-2878 / CVE-2025-7445），必须升级并收敛日志级别。
   - **升级与迁移错峰**（对应 R16）：节点池升级不要与迁移发布同一天。

**产出**：平台就绪检查表（全部打勾）、迁移前基线快照、CVE 暴露面自查报告。

**Gate 1**
- [ ] add-on 已启用且 `secretManagerConfig` 可见
- [ ] 自动轮换已启用（或明确记录"不启用"及原因）
- [ ] Data Access 日志已开启并能查到一条 AccessSecretVersion
- [ ] 试点应用的 secret 已在 GSM 创建并写入版本
- [ ] IAM 已在**单个 secret** 上绑定 KSA principal（secretAccessor）
- [ ] **节点池版本已含 GCP-2025-006 修复**（`10-cve-exposure-check.sh` 无 FAIL）
- [ ] **自建 CSI / sync-controller 已清零或升级**（CVE-2023-2878 / CVE-2025-7445）


---

## 3. Wave 2 — 试点（2 个应用，1 低风险 + 1 典型）

**选择标准**：低风险应用 = 只读、不含生产写路径、配置简单；典型应用 = 覆盖目标方案 A（文件挂载）。

**每个应用的标准动作序列**

1. **影子验证**（不动业务）
   ```bash
   # 1) 建 SPC（provider 必须是 gke）
   kubectl apply -f secretproviderclass-<app>.yaml -n <ns>

   # 2) 用一次性 Pod 验证挂载与内容（只打印长度/哈希，不打印明文）
   kubectl run csi-probe-<app> -n <ns> --rm -it --restart=Never \
     --image=busybox:1.36 \
     --overrides='
     {
       "spec": {
         "serviceAccountName": "<app>-ksa",
         "containers": [{"name":"probe","image":"busybox:1.36",
           "command":["sh","-c","ls -l /var/secrets && wc -c /var/secrets/password.txt && sha256sum /var/secrets/password.txt"],
           "volumeMounts":[{"name":"secrets-volume","mountPath":"/var/secrets","readOnly":true}]}],
         "volumes":[{"name":"secrets-volume","csi":{
           "driver":"secrets-store-gke.csi.k8s.io","readOnly":true,
           "volumeAttributes":{"secretProviderClass":"<app>-secrets"}}}],
         "nodeSelector":{"iam.gke.io/gke-metadata-server-enabled":"true"}
       }
     }'
   ```

2. **比对数据**：GSM 值（本地解密后 sha256） vs 挂载文件 sha256，必须一致。

3. **改造 Deployment**
   - 移除 `env.valueFrom.secretKeyRef` / `envFrom.secretRef`
   - 新增 CSI 卷 + volumeMount（`readOnly: true`）
   - 应用侧改为读文件（改配置模板 / 加启动期读取）
   - Standard 集群加 nodeSelector；Autopilot 不加

4. **灰度**：先 1 个副本（`maxSurge` 小、`maxUnavailable: 0`）→ 观察 → 全量滚动。

5. **轮换验证**：在 GSM 加一个新版本 → 等 rotation interval → 确认容器内文件已更新且 Pod 未重启。

6. **回滚演练**：故意改错 SPC 名 → 确认 Pod 启动失败 → 回退 Deployment 到上一版本（`kubectl rollout undo deploy/<app> -n <ns>`）→ 业务恢复。

**产出**：每个试点应用的迁移记录单（前后差异、验证结果、回滚演练结论）。

**Gate 2**
- [ ] 2 个试点应用全部成功迁移并稳定运行 ≥ 3 天
- [ ] 轮换验证通过（文件自动更新，Pod 未重启）
- [ ] 回滚演练成功且耗时可接受（记录 RTO）
- [ ] 无新增告警、无性能退化
- [ ] 试点沉淀出标准操作模板（SPC + Deployment 片段）

---

## 4. Wave 3 — 分批推广

**分批策略（按风险从低到高）**

| 批次 | 特征 | 数量建议 | 变更窗口 |
|------|------|----------|----------|
| Wave 3a | 非生产环境（dev/sandbox） | 全部 | 任意工作时间 |
| Wave 3b | 生产 · 低风险（只读配置、Stateless） | ≤ 10 应用/批 | 工作日白天 |
| Wave 3c | 生产 · 中风险（多依赖、有限流） | ≤ 5 应用/批 | 工作日白天 + 值班 |
| Wave 3d | 生产 · 高风险（核心链路、共享 secret、需跨项目） | 1 个/批 | 专项评审 + 值班 + 回滚预案 |

> 分批维度的完整判定规则见本节 §4.0（环境 → 风险等级 → 业务线 → 命名空间）。

### 4.0 分批维度（命名空间 / 业务线 / 风险等级）

三条维度**同时存在**，批次由"维度组合"决定，而不是单选：

| 维度 | 取值 | 用途 |
|------|------|------|
| **环境** | 非生产（dev / sandbox / staging） → 生产 | **一级排序**：非生产永远在前（Wave 3a） |
| **风险等级** | 低（只读配置、Stateless）→ 中 → 高（核心链路、共享 secret、跨项目） | 决定批次大小、变更窗口、是否需要值班与专项评审 |
| **业务线 / 团队** | 按 owner 团队分 | 决定 PR 与发布窗口的归属，便于并行推进 |
| **命名空间** | 按 namespace 分 | 决定脚本批量改写的批次与回滚粒度 |

**分批规则（按顺序判定）**：

1. 先按**环境**切：非生产全部先迁（Wave 3a）。
2. 生产内部再按**风险等级**切：低 → 中 → 高（Wave 3b / 3c / 3d）。
3. 同一风险档内按**业务线**切：一次只动一个团队，方便沟通与并行。
4. 同一业务线内按**命名空间**切：一次 ≤ 10 个工作负载（脚本批量改写的安全上限）。
5. 命中"高风险"特征的应用（共享 secret、跨项目读、核心交易链路、需改应用代码）→ **单独成批**，不与其它应用混批。

**批次命名建议**：`<wave>-<env>-<risk>-<team>-<seq>`，例如 `3b-prod-low-payments-01`，与台账一一对应。

**每批标准流程**

```mermaid
flowchart LR
  A["① 建 SPC<br/>(Git PR)"] --> B["② GSM 建密+授权<br/>(幂等脚本)"]
  B --> C["③ 影子 Pod 验证"]
  C --> D["④ 改造 Deployment<br/>(Git PR + Review)"]
  D --> E["⑤ 灰度滚动"]
  E --> F["⑥ 观察 30-60min"]
  F --> G["⑦ 保留旧 K8s Secret<br/>(标记 deprecated)"]
  G --> H["⑧ 登记迁移台账"]
  H --> I["⑨ 下一批"]
  F -->|"异常"| R["⑩ rollout undo<br/>+ 保留现场"]
  R --> I
```

**批次节奏建议**：每批之间间隔 ≥ 1 个工作日；每批完成后更新台账与剩余量。

**台账字段**：应用、namespace、secret 名（旧/新）、方案、批次、迁移日期、验证人、回滚状态、旧 secret 销毁日期。

**Gate 3**
- [ ] Wave 3a/3b/3c 100% 完成且稳定
- [ ] Wave 3d 全部经专项评审
- [ ] 台账完整，无孤儿 secret
- [ ] 准入策略已在 `audit` 模式运行 ≥ 1 周，新增违规已清零

---

## 5. Wave 4 — 收紧管控（防回流 + 清理存量）

**动作**

1. **准入策略 enforce**
   - Policy Controller / Gatekeeper 规则：拒绝创建 `kind: Secret`（豁免：`kubernetes.io/service-account-token` 由控制器生成、CI 临时对象需带到期标签）
   - 先 `audit` → 清理违规 → 再 `enforce`
   - Git CI 增加检查：渲染清单出现 `kind: Secret` 直接失败

2. **清理存量 K8s Secret（分两阶段）**
   - 阶段 1（迁移后 ≥ 2 周）：把旧 Secret 打标签 `migration=gsm-done`、加 `owner` 标注，**暂不删**
   - 阶段 2（≥ 4 周）：`disable` 语义上先冻结 → 观察 → 删除
   - 删除前必须确认：无 Pod 引用（`kubectl get secret -A -o json` 扫引用为空）

3. **权限收敛**
   - 移除迁移过程中临时授予的宽权限（如项目级 secretAccessor）
   - 清理 `deleted:serviceAccount:...` 残留绑定
   - 确认运行时 SA 没有 `secretmanager.admin` / `editor`

**Gate 4**
- [ ] 准入策略 enforce 已生效
- [ ] 集群中不再存在承载敏感值的 K8s Secret（可用 `scripts/03-verify-migration.sh` 验证）
- [ ] IAM 过宽绑定已清理

---

## 6. Wave 5 — 合规闭环

**动作**

1. **证据包**（见 [06-security-compliance.md](06-security-compliance.md) §6）
2. **提交 violation 关闭申请**：附证据包、残留清单（SecretSync 过渡项单列 + 退出计划）、风险接受项
3. **建立长期机制**
   - 密钥申请走 SMS onboarding（含 owner、轮换策略、敏感度）
   - 季度轮换审计 + 版本治理
   - Data Access 日志看板常态化
   - 准入策略持续 audit

**Gate 5**
- [ ] 证据包齐备并通过安全团队复核
- [ ] violation 状态更新为 closed / accepted-with-plan
- [ ] **CVE 轴证据单独成册**（升级记录 + `10-cve-exposure-check.sh` 无 FAIL），**不与 violation 证据混为一谈**（见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) §3）
- [ ] 长期机制有 owner 与周期（含 GKE 版本升级 SLA 与 CVE 补丁跟踪）

---

## 7. 回滚策略（总览）

| 场景 | 回滚动作 | 数据影响 |
|------|----------|----------|
| CSI 挂载失败（Pod 起不来） | `kubectl rollout undo deployment/<app> -n <ns>` | 无（旧 Secret 仍在） |
| 应用读不到文件/解析失败 | 回退 Deployment + 应用侧改回读 env | 无 |
| 密钥值错误（挂错版本） | 改 SPC 的 `resourceName` 版本号 + 滚动；或加新版本后重指向 | 无 |
| IAM 授权错误导致拉不到 | 补 `secretAccessor` 绑定 | 无 |
| GSM 侧误操作（删了版本） | 用 GSM backup/restore 恢复；或重新写入版本 | 短暂不可用 |
| 配额打满（Access 429） | 暂停批量滚动，降低并发，提交配额提升 | 滚动变慢 |

**回滚前提（不可省略）**

1. 旧 K8s Secret 在整个推广期（建议 ≥ 4 周）内**保留不删**。
2. Deployment 变更走 Git，随时可 `rollout undo`。
3. 每批次前确认 `maxUnavailable: 0`，保证有可用副本。

---

## 8. 时间与人力估算（经验值）

| 阶段 | 人力 | 说明 |
|------|------|------|
| Wave 0 盘点与设计 | 1 人 × 2 周 | 主要成本在盘点与沟通 |
| Wave 1 平台就绪 | 1 人 × 1 周 | 加上一轮集群升级窗口 |
| Wave 2 试点 | 2 人 × 2 周 | 含改造与回滚演练 |
| Wave 3 推广 | 每 10 个应用 ≈ 3-5 人日 | 改造量取决于 env 占比 |
| Wave 4 收紧 | 1 人 × 2 周 | 策略 + 清理 |
| Wave 5 收尾 | 1 人 × 1 周 | 证据包 |

> 关键路径不是平台建设，而是**应用侧 env → 文件 的代码改造**。这一项应尽早用试点量化。

