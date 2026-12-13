# 11 · CI/CD 集成与密钥同步流水线

> 目的：回答"**Pipeline 里如何同步 Secret 到 Secret Manager**"以及"**谁来写、谁在读、怎么审**"。
> 关联：[02-architecture-options.md](02-architecture-options.md) §3、[06-security-compliance.md](06-security-compliance.md) §2、[adr/ADR-002](adr/ADR-002-identity-model.md)、[adr/ADR-005](adr/ADR-005-admission-control-and-prevention.md)。

---

## 0. 先分清三种"同步"

最常见的混乱是把下面三件事当成一件。它们的**身份、权限、频率、失败影响**完全不同：

| # | 同步 | 方向 | 执行者身份 | 需要的权限 | 频率 | 失败影响 |
|---|------|------|-----------|-----------|------|---------|
| ① | **清单同步**（GitOps） | Git → 集群 | Argo CD / CI 的 KSA | 写 SPC、Deployment 等 K8s 资源 | 每次发布 | 应用没更新（可回滚） |
| ② | **密钥物料同步** | 密钥来源 → GSM | 轮换流水线 / SMS 平台 | `roles/secretmanager.secretVersionAdder`（单 secret） | 轮换周期 / 按需 | 旧版本仍在用（**不影响业务**） |
| ③ | **运行时读取** | GSM → Pod | 业务 Pod 的 KSA（WI principal） | `roles/secretmanager.secretAccessor`（单 secret） | Pod 启动 + 轮换检查 | 应用起不来（**影响业务**） |

> **铁律**：①与②分离，②与③分离。
> - CI（清单流水线）**不需要** GSM 写权限，只需要能创建 SPC；
> - 轮换流水线**不需要**读值权限（只加版本）；
> - 运行时**永远不参与写入**。

---

## 1. 流水线职责矩阵

| 流水线 | 阶段 | 做什么 | 不做什么 | 身份 / 角色 |
|--------|------|--------|---------|-------------|
| **① 清单流水线**（PR / GitOps） | Lint | 渲染 Helm/Kustomize，扫描 `kind: Secret` 出现即失败 | 不读取任何密钥 | CI KSA，无 GSM 权限 |
| | Validate | 校验 SPC：`provider: gke`、`resourceName` 区域与集群一致、版本号存在 | 不写 GSM | 同上 |
| | Deploy | apply SPC / Deployment | 不建 K8s Secret | 同上（Argo CD 用自己的 KSA） |
| **② 密钥流水线**（轮换） | Fetch | 从受控来源取新值（见 §3） | 不把值落到 Git / 不打印 | 临时身份，分钟级有效 |
| | AddVersion | `gcloud secrets versions add ... --data-file=-` | 不删旧版本、不改 IAM | `secretVersionAdder`（单 secret） |
| | Verify | 校验新版本可读、通知消费方 | 不读旧版本 | 同上 |
| **③ 运行时**（Pod） | Mount | CSI 拉取最新版本并原地更新文件 | 不写 GSM | `secretAccessor`（单 secret） |

---

## 2. 清单流水线（GitOps 侧）

### 2.1 必须有的三道 CI 检查

```bash
# ① 渲染结果里不得出现 Secret 对象
helm template ./chart -f values-prod.yaml | grep -qE '^kind: Secret$' && {
  echo "ERROR: 渲染结果包含 kind: Secret，请改用 SecretProviderClass 引用 GSM"; exit 1; }

# ② SPC 关键字段校验
yq -r '.spec.provider' secretproviderclass.yaml | grep -qx 'gke' || {
  echo "ERROR: provider 必须为 gke（不是开源驱动的 gcp）"; exit 1; }

# ③ 引用版本必须是具体版本号，不允许 latest
grep -n 'versions/latest' secretproviderclass.yaml && { echo "ERROR: 禁止使用 latest"; exit 1; }
```

> 详见 [adr/ADR-005](adr/ADR-005-admission-control-and-prevention.md) 的"流水线侧（左移）"。

### 2.2 Helm chart 的正确写法

```yaml
# ❌ 错误：把密钥值塞进 values.yaml
env:
  - name: DB_PASSWORD
    value: "plain-text-password"

# ✅ 正确：只声明"去哪里取"，值在 GSM
volumes:
  - name: secrets-volume
    csi:
      driver: secrets-store-gke.csi.k8s.io
      readOnly: true
      volumeAttributes:
        secretProviderClass: {{ .Release.Name }}-secrets
```

### 2.3 PR 模板要求（迁移期）

| 字段 | 说明 |
|------|------|
| 影响的 GSM Secret ID | 新建还是复用 |
| 旧 K8s Secret 名 | 回滚依据 |
| 是否改变引用版本 | 是 → 必须说明原因 |
| 消费方 | 哪些 Deployment/工作负载 |
| 回滚方式 | `kubectl rollout undo deploy/<app> -n <ns>` |
| 观察窗口 | 多久算稳定 |

---

## 3. 密钥流水线（轮换侧）

### 3.1 触发源

| 触发 | 说明 |
|------|------|
| 周期到期 | 敏感度 L1/L2/L3 的轮换 SLA（[10-discovery-and-triage.md](10-discovery-and-triage.md) §2） |
| 人工发起 | 疑似泄露、账号离职、外部服务强制换钥 |
| 外部事件 | 外部系统 webhook（证书签发、DB 轮换） |
| 合规要求 | 安全团队批量轮换指令 |

### 3.2 标准步骤（只输出长度/哈希，绝不打印明文）

```bash
# ① 取值：只能来自受控来源，绝不从 Git / 消息体 / 日志里取
#    方式一：从另一个受控 secret 复制（跨系统轮换）
gcloud secrets versions add "$TARGET_SECRET" \
--project="$GSM_PROJECT_ID" \
--data-file=<(gcloud secrets versions access latest --secret="$SOURCE_SECRET" --project="$SOURCE_PROJECT")

# ② 校验（只输出长度/哈希）
gcloud secrets versions access latest --secret="$TARGET_SECRET" --project="$GSM_PROJECT_ID" | wc -c
gcloud secrets versions access latest --secret="$TARGET_SECRET" --project="$GSM_PROJECT_ID" | sha256sum

# ③ 通知消费方（触发滚动，或等待 CSI 自动轮换）
```

### 3.3 安全要求（写密钥的流水线比读密钥的更危险）

| 要求 | 原因 |
|------|------|
| 临时文件用完即删（`shred -u`），且在专用工作目录 | CI runner 是共享的，残留文件会被后续任务读到 |
| 禁止 `set -x` / 禁止 echo 密钥 | CI 日志是明文可读的长期存储（对应 R13） |
| CI 身份用 **OIDC / Workload Identity Federation** 换取短期凭据 | 避免长期 GSA key 落到流水线环境变量里 |
| 角色只到 **单个 secret** 的 `secretVersionAdder` | 流水线被攻破时爆炸半径 = 1 个 secret |
| 不给 `secretAccessor` | 流水线只需要"写版本"，不需要"读值" |
| 不删旧版本 | 删除由人工按 [05-runbook-commands.md](05-runbook-commands.md) §7/§8 的 disable→观察→destroy 流程执行 |

### 3.4 失败处理

| 失败点 | 处理 |
|--------|------|
| 取值失败 | 不写版本，告警，保留旧版本 |
| 加版本失败（配额 429） | 退避重试；全局 secret 限速 2 qps / 120 qpm，批量轮换要限速（见 [03-assessment-checklist.md](03-assessment-checklist.md) §11） |
| 校验失败（长度/哈希不符） | 不切流量，告警，人工介入 |
| 新版本生效后业务异常 | 改 SPC 指向旧版本 + 滚动（策略 S1 可秒级回退）；自动轮换策略 S2 需手工改回版本号 |

---

## 4. 身份与权限配置

### 4.1 Cloud Build（与仓库现有 Prow / Cloud Build 体系一致）

```bash
# 轮换流水线的 SA：下沉到单个 secret 资源级
gcloud secrets add-iam-policy-binding "$SECRET_NAME" \
--project="$GSM_PROJECT_ID" \
--member="serviceAccount:$PROJECT_NUMBER@cloudbuild.gserviceaccount.com" \
--role="roles/secretmanager.secretVersionAdder"
```

### 4.2 GitHub Actions → GCP（OIDC 直连）

```yaml
permissions:
  id-token: write   # 只给 OIDC 令牌权限，不要把密钥值塞进 Actions Secrets
  contents: read

jobs:
  rotate:
    steps:
      - uses: actions/checkout@v4
      - uses: google-github-actions/auth@v2
        with:
          workload_identity_provider: ${{ vars.WIF_PROVIDER }}
          service_account: ${{ vars.ROTATOR_SA }}
      - name: Add secret version
        run: |
          set +x
          gcloud secrets versions add "${{ vars.SECRET_ID }}"   --data-file="$RUNNER_TEMP/secret.bin"
          shred -u "$RUNNER_TEMP/secret.bin"
```

> ⚠️ **不要**把密钥值放在 GitHub Actions Secrets 里再传给流水线——那等于又建了一个"外部 Secret 存储"。
> 值应来自受控来源（另一个 GSM secret / KMS / 内部签发服务）。

---

## 5. 与 SMS 自助平台的关系

仓库既有的 Secret Manager 自助平台（SMS 2.0）负责 **onboarding 与权限申请**（见 [../sa-secret-manage.md](../sa-secret-manage.md)、[../onboarding.md](../onboarding.md)）；本方案负责 **运行时读取方式**。

| 环节 | 归属 | 说明 |
|------|------|------|
| 新建密钥申请 | SMS | 走既有流程，产出 secret ID + owner |
| 密钥值写入 / 轮换 | SMS 或轮换流水线 | 复用 SMS 的角色模型（`secretVersionManager` / `secretVersionAdder`） |
| 集群侧引用 | 本方案 | SPC + CSI（或 SDK 直读） |
| 权限申请 | SMS | 目标 IAM 主体改为 **KSA principal**（见 [adr/ADR-002](adr/ADR-002-identity-model.md)） |

> 📌 迁移期间 SMS 仍按"RT GSA"模型发权限，新迁移的应用需要**额外**在 GSM 上绑定 KSA principal；
> 两套并存期要有明确清单，避免"以为已授权"（对应 [adr/ADR-002](adr/ADR-002-identity-model.md) §4.5）。

---

## 6. 流水线侧检查清单（Wave 1 Gate 1 之前完成）

- [ ] 清单流水线已能识别并阻断 `kind: Secret`（CI + 准入双层）
- [ ] SPC 校验已进 CI（provider / 区域 / 版本号 / 禁止 latest）
- [ ] 轮换流水线只用临时身份 + 单 secret 的 `secretVersionAdder`
- [ ] 轮换流水线无明文日志、无残留临时文件
- [ ] 密钥值来源受控（不来自 Git / Actions Secrets / 工单附件）
- [ ] 轮换失败不删旧版本、有告警通道
- [ ] GitOps 与轮换流水线的职责边界已写进文档（避免互相覆盖）
