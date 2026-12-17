
---

# 07 · 风险登记册

> 等级 = 可能性 × 影响。责任人列留空，按实际团队补齐。

| ID | 风险 | 可能性 | 影响 | 缓解措施 | 责任人 |
|----|------|--------|------|----------|--------|
| R1 | 集群 GKE 版本过低，无法启用 add-on / 自动轮换 | 中 | 高 | Wave 1 前先做版本审计与升级排期；无法升级的集群单独评估 | |
| R2 | 应用不支持读文件，改造工作量大 | **高** | 中 | Wave 0 立即量化 env 占比；env 型应用走过渡方案并登记退出计划 | |
| R3 | 应用只启动时读一次，轮换后仍用旧值 | 高 | 中 | 试点即验证热更新；不达标的应用列入"轮换需重启"清单并写进 SLA | |
| R4 | CSI 挂载失败导致 Pod 起不来（发布事故） | 中 | 高 | `maxUnavailable: 0` + 灰度 + 旧 Secret 保留 + `rollout undo` 预案 | |
| R5 | principal URI 写错（project id vs number） | 中 | 中 | 脚本统一生成；上线前用 probe Pod 验证 | |
| R6 | 共享 KSA 导致密钥权限放大 | 中 | 高 | 强制 per-app KSA；审计时检查 SA 复用情况 | |
| R7 | Access 配额打满（滚动发布惊群） | 中 | 中 | 分批滚动 + 预留并发上限 + 必要时提配额 | |
| R8 | 私有集群出网受限，CSI 拉不到密钥 | 中 | 高 | Wave 1 验证节点出网；配 PSC / Cloud NAT / 代理（GKE ≥1.35.5 支持代理） | |
| R9 | VPC-SC perimeter 不含 GSM，触发 ingress/egress violation | 中 | 高 | 提前核对 perimeter 与 supported products | |
| R10 | 轮换时旧版本未销毁，密钥泄露面长期存在 | 中 | 中 | 建立版本 TTL 策略 + 季度清理 | |
| R11 | 迁移后仍有人新建 K8s Secret（回流） | **高** | 高 | 准入策略 enforce + CI 拦截 + 例行审计 | |
| R12 | SecretSync 被误当作"已迁移"计入关闭证据 | 中 | 高 | 台账中单列；证据包 E8 单列；评审时逐项确认 | |
| R13 | 数据在迁移过程中泄露（脚本打印明文 / CI 日志） | 低 | **高** | 所有脚本只输出长度/哈希；CI 日志脱敏；禁止 `set -x` 处理密钥 | |
| R14 | Secret 名称/版本引用混乱，滚动到错误版本 | 中 | 中 | SPC 中固定版本号；变更走 Git Review | |
| R15 | 孤儿密钥（无 owner、无消费方）长期存在 | 中 | 低 | 定期用 CAI/IAM Recommender 找未使用 secret 并下线 | |
| R16 | 集群升级本身引入风险（与迁移叠加） | 中 | 中 | 升级与迁移**错峰**，不要同一天 | |
| R17 | 应用侧改造引入功能回归（配置解析差异） | 中 | 高 | 影子环境验证 + 与原值哈希比对 + 灰度 | |
| R18 | Operator 自行创建 K8s Secret，绕过治理 | 中 | 中 | 单独与安全团队对齐口径，纳入白名单审计 | |
| R19 | 审计日志未开启，无法证明可追溯 | 中 | **高** | Gate 1 强制检查：能查到一条 AccessSecretVersion | |
| R20 | 团队不知道新流程，绕过 SMS 自行建密 | 中 | 中 | 准入策略 + onboarding 文档 + 培训 | |
| R21 | imagePullSecrets 口径未定 → 无法彻底禁止 Secret 类型，violation 无法关闭 | 中 | 高 | Wave 0 明确口径（[adr/REVIEW-PACKAGE.md](adr/REVIEW-PACKAGE.md) Q3）；优先改用 Artifact Registry + WI 拉取 | |
| R22 | Secret 命名 / 层级混乱（跨环境复用、文件夹级共享密钥） | 中 | 中 | 强制命名模板 + label（ADR-003 §4.5）；跨项目共享需书面批准 | |
| R23 | 版本数无上限，成本与暴露面持续上升 | 中 | 中 | 版本数上限与保留窗口（ADR-003 §4.6）+ 季度清理作业 | |
| R24 | 轮换流水线被攻破 / 明文落 CI 日志 | 低 | **高** | 写密钥流水线只用临时身份 + 单 secret 的 secretVersionAdder；禁 set -x；临时文件 shred（[11-cicd-and-secret-sync-pipeline.md](11-cicd-and-secret-sync-pipeline.md)） | |
| R25 | 盘点口径不清（Violation 是"对象存在"还是"可被未授权读取"） | 中 | 高 | Wave 0 书面确认判定口径并产出命中清单（[10-discovery-and-triage.md](10-discovery-and-triage.md) §3） | |
| R26 | **GCP-2025-006（CSI Provider SA token 泄露）未修复**：托管 add-on 与自建 Provider **均受影响**，修复需升级**节点池**版本 | 中 | **高** | Wave 1 纳入节点池版本核查；跑 [scripts/10-cve-exposure-check.sh](scripts/10-cve-exposure-check.sh)；证据见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) §1.1 | |
| R27 | **把"迁移完成"当成"CVE 已修复"提交**，安全团队驳回 → 返工 | **高** | 中 | 严格双轴举证（Violation 轴交迁移证据，CVE 轴交升级记录）；评审材料用 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) §5 的话术 | |
| R28 | **用了托管 add-on 后安全水位绑定 GKE 版本**：GKE 不升级 → 驱动层 CVE 补丁拿不到 | 中 | **高** | 把 Secret Manager GKE integration release notes 的安全补丁跟踪纳入例行流程（季度）（[13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md) §2） | |
| R29 | **自建开源 CSI 组件的 CVE 无人跟踪**（CVE-2023-2878 / CVE-2025-7445） | 中 | 高 | ADR-001 已决定不新引入方案 D；存量的必须在 Wave 1 完成升级与日志级别收敛 | | 

---

## 风险处置原则

1. **R2/R3/R11/R19 是本项目的四个关键风险**：分别对应改造量、轮换有效性、防回流、可追溯性。任何一项未闭环，都不能进入 Wave 4/5。
2. 高风险项必须有**可演练的回滚方案**，且演练结果要有时间戳记录。
3. 任何"为了赶进度"的例外，都要写进证据包 E8，并指定责任人与到期日。
4. **R26/R27/R28 是 CVE 轴的三个关键风险**：分别对应"迁移引入的攻击面没修"、"把迁移当 CVE 修复提交"、"安全水位绑死在 GKE 版本上"。它们**不随迁移完成而自动关闭**，必须由平台运维并行推进（见 [13-cve-and-bulletin-mapping.md](13-cve-and-bulletin-mapping.md)）。

