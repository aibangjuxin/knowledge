# 09 · 平滑迁移手册（上百条 API 场景）

> 问题本质：**"逐个改 Deployment 模板" 会把 N 次代码改动变成 N 次生产发布**，这才是不可承受的成本；
> 而单纯的 YAML 机械改动其实很便宜。
> 因此本手册的目标是：**把 N 次变更收敛为 M 次（M << N），并且每一步都能独立回滚。**

---

## 0. 结论速览

| 关键结论 | 说明 |
|---------|------|
| ① 成本瓶颈不是"改模板"，而是"改一次发一次" | 机械改动可用脚本批量完成；发布才是稀缺资源 |
| ② 优先找"公共模板杠杆" | 若团队共用一个 Helm chart / Kustomize base，改 1 处 → 全部应用受益；N 次发布仍需，但改动趋同、可批量 |
| ③ 用"影子挂载"消除切换风险 | 旧 K8s Secret 与新 CSI 卷**同时挂载**，应用先读旧 → 验证新链路 → 再切换；任何阶段都能秒级回滚 |
| ④ 让应用侧改动最小化 | 统一挂载点 `/var/secrets`、**文件名 = 原 Secret 的 key 名** → 应用只需把 `DB_PASSWORD` 改成 `/var/secrets/DB_PASSWORD` |
| ⑤ 平台级"零模板改动"是最后手段 | 准入层自动注入（mutating webhook）可做到 0 改动，但把显式配置变成隐式魔法，需平台团队自建并验证 |
| ⑥ SecretSync 只解决"不改模板"，不解决"关闭 violation" | 见 [adr/ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) |

---

## 1. 先把工作量算清楚

### 1.1 单个应用的改动量（机械部分）

一个 Deployment 的迁移改动固定是 3 处 + 1 处删除：

```yaml
# ① 绑定 KSA（若原来用 default SA）
spec:
  template:
    spec:
      serviceAccountName: my-app-ksa
      # ② 新增 CSI 卷
      volumes:
      - name: secrets-volume
        csi:
          driver: secrets-store-gke.csi.k8s.io
          readOnly: true
          volumeAttributes:
            secretProviderClass: myapp-secrets
      containers:
      - name: app
        # ③ 新增挂载
        volumeMounts:
        - name: secrets-volume
          mountPath: /var/secrets
          readOnly: true
        # ④ 删除 env 注入
        #    env:
        #    - name: DB_PASSWORD
        #      valueFrom: {secretKeyRef: {name: db-cred, key: password}}
```

**结论**：单点改动 ≤ 10 行，且高度模板化 → **完全可以脚本化**（见 [scripts/04-batch-inject-csi.py](scripts/04-batch-inject-csi.py)）。

### 1.2 真实成本模型

| 成本项 | 人工路径 | 脚本化后 |
|--------|---------|---------|
| YAML 改动 | N × 10 分钟 | 一次性：脚本批量生成 diff |
| 评审 | N 次 PR | 按 namespace/批次合并成 M 个 PR |
| **发布/变更窗口** | **N 次** | **M 次**（可批量的批次） |
| 验证 | N 次人工核对 | 每批一次自动化验收（[scripts/07-shadow-verify.sh](scripts/07-shadow-verify.sh)） |
| 回滚准备 | 每次单独准备 | 模板化 + `rollout undo` + 旧 Secret 保留 |

> **优化目标只有一个：把 N 次生产发布压到 M 次。** 下面五条路径都围绕这个目标。

### 1.3 上百条 API 的批次模型

| 批次 | 规模 | 变更窗口 | 每批耗时（含观察） | 合计 |
|------|------|---------|------------------|------|
| Wave 3a 非生产 | 全部 | 无限制 | 0.5 天 | 1~2 天 |
| Wave 3b 生产低风险 | 10 应用/批 | 1 个 | 0.5 天 | N/10 × 0.5 |
| Wave 3c 生产中风险 | 5 应用/批 | 1 个 | 1 天 | N/5 × 1 |
| Wave 3d 生产高风险 | 1 应用/批 | 1 个 | 1~2 天 | N × 1.5 |

**关键**：低风险批次可以**多个批次合并成一个窗口**（用脚本限制并发），把 M 压到最小。

---

## 2. 五条迁移路径（按"改动量从小到大"排列）

```mermaid
graph TB
  START["上百条 API 需要迁移"] --> Q1{"应用是否共用<br/>Helm chart /<br/>Kustomize base?"}
  Q1 -->|"是"| P1["P1 公共模板杠杆<br/>改 1 处公共模板<br/>成本最低"]
  Q1 -->|"否"| Q2{"应用能否读文件?"}
  Q2 -->|"能"| P2["P2 脚本批量 AST 改写<br/>+ 统一挂载约定"]
  Q2 -->|"不能 只能 env"| Q3{"有改造排期吗?"}
  Q3 -->|"有"| P2
  Q3 -->|"没有"| P5["P5 SecretSync 过渡<br/>0 模板改动<br/>但不算关闭 violation"]
  P1 --> P4
  P2 --> P4
  P4["P4 平台级自动注入<br/>0 模板改动, 1 次滚动<br/>需平台团队自建"]
```

### P1 · 公共模板杠杆（优先找这个）

**判据**：`helm template` / `kustomize build` 的输出里，多个应用的 Deployment 是否来自同一个模板文件？

**做法**

1. 找出公共 chart / base（如 `charts/app-chart/`、`base/deployment.yaml`）。
2. 在公共模板里引入**可选开关**：
   ```yaml
   {{- if .Values.gsm.enabled }}
   serviceAccountName: {{ .Values.gsm.ksa | default .Release.Service }}
   {{- end }}
   ...
   {{- if .Values.gsm.enabled }}
   volumes:
     - name: secrets-volume
       csi:
         driver: secrets-store-gke.csi.k8s.io
         readOnly: true
         volumeAttributes:
           secretProviderClass: {{ .Values.gsm.spc }}
   {{- end }}
   ```
3. 各应用只需在 values 里加 3 行：`gsm.enabled: true`、`gsm.ksa`、`gsm.spc`。
4. **收敛效果**：模板改动从 N×10 行 → 1×10 行 + N×3 行 values。

**收益**：评审量、回归风险、后续迭代成本都按"改 1 个 chart"计，而不是"改 N 个应用"。

### P2 · 脚本批量 AST 改写（通用兜底）

**做法**

1. 盘点（[scripts/00-inventory-k8s-secrets.sh](scripts/00-inventory-k8s-secrets.sh)）→ 得到 `namespace/工作负载 → secret/key` 矩阵。
2. 人工确认"每个工作负载要挂哪些 GSM secret"（决策表，见 §3）。
3. 用 [scripts/04-batch-inject-csi.py](scripts/04-batch-inject-csi.py) 对**仓库内的 YAML**做幂等改写：
   - 加 `serviceAccountName`、CSI 卷、`volumeMounts`；
   - 可选移除 `env.valueFrom.secretKeyRef`；
   - 默认只输出 **unified diff**，人工 review 后再合入。
4. SPC 用 [scripts/05-gen-namespace-spc.py](scripts/05-gen-namespace-spc.py) 或 [scripts/02-gen-secretproviderclass.sh](scripts/02-gen-secretproviderclass.sh) 生成。
5. **按 namespace / 团队拆 PR**，每个 PR ≤ 10 个工作负载，便于批量评审与批量发布。

**注意**：脚本只改 Git 里的 YAML，**不做 `kubectl apply`**（保持 GitOps 单写入点）。

### P3 · 命名空间级共享 SPC（减少每应用的心智负担）

- 一个 namespace 一个 SPC，列出该 ns 内允许访问的 GSM secret。
- 应用统一挂 `/var/secrets`，文件名 = key 名。
- **收益**：应用侧只关心"文件在哪个路径"，不需要理解 SPC；SPC 由平台统一管。
- **代价**：同一 namespace 内任一 Pod 挂上该卷即可读到该 ns 的全部 secret → **namespace 内权限放大**。
  - 缓解：namespace = 团队边界；敏感度高的 secret 走 per-app SPC；敏感 namespace 不使用共享 SPC。
  - **必须在 ADR/评审中明确记录这个取舍**（同类问题已列入 [adr/REVIEW-PACKAGE.md](adr/REVIEW-PACKAGE.md) Q3）。

### P4 · 平台级自动注入（0 模板改动，最后手段）

**原理**：在准入层用 mutating webhook，为满足条件的 Pod 自动注入 CSI 卷与挂载点 → **Deployment 模板完全不动**。

**前置条件**

| 条件 | 说明 |
|------|------|
| 命名空间共享 SPC（P3） | webhook 需要知道注入哪个 SPC |
| 统一 KSA 约定 | 建议每个 namespace 一个 KSA，webhook 注入或校验 `serviceAccountName` |
| 统一挂载点约定 | `/var/secrets`，文件名 = key 名 |
| 明确的注入范围白名单 | 只对带特定 label/annotation 的工作负载注入，避免误伤系统组件 |
| 平台团队自建 + 在测试集群验证 | webhook 失败会阻塞 Pod 创建；需要 HA、超时、失败策略（ignore） |

**收益**：N 个应用 0 模板改动，只需一次滚动重建 Pod。

**代价与风险**

- 可读性下降：看 Deployment 不知道密钥从哪来 → 必须在命名规范、文档、`kubectl describe` 输出里补足。
- webhook 顺序与冲突：需与其它 mutating webhook（如 Istio）联调。
- 故障半径：webhook 异常 → Pod 批量创建失败 → 需要"失败开放(ignore)"+ 熔断开关。
- **建议**：只在"应用数量多、模板不统一、平台团队有精力"时采用；先在 P1/P2 跑完 10~20 个应用，把模式固化后再决定。

### P5 · SecretSync 过渡（0 改动，但不关闭 violation）

- 适用：必须用 env 的遗留应用。
- 代价与门槛见 [adr/ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md)。
- **必须在台账单列**，不能计入关闭证据。

---

## 3. 决策表：每个应用走哪条路

| 应用特征 | 推荐路径 | 备注 |
|---------|---------|------|
| 共用同一 Helm chart | **P1** | 收益最大，优先做 |
| 自有仓库但用同一 base | P1 → P2 | 先改 base，再批量 |
| 自有仓库、模板各异、已支持读文件 | **P2** | 主力路径 |
| 自有仓库、模板各异、必须 env | P2（改应用读文件）或 P5（过渡） | 排期改造 |
| 必须用 K8s Secret API 的 Operator | P5 + 单独白名单 | 与安全团队对齐口径 |
| 数量极大（>200）且团队不统一 | 评估 **P4** | 先做 P1/P2 抽样验证可行性 |

---

## 4. 让应用侧改动最小：两条约定

### 约定 1 · 挂载点与文件名

- 挂载点统一：`/var/secrets`
- 文件名 = 原 K8s Secret 的 **key 名**（如原 `DB_PASSWORD` → `/var/secrets/DB_PASSWORD`）

**效果**：应用侧从

```bash
password: ${DB_PASSWORD}
```

变成

```bash
password: $(cat /var/secrets/DB_PASSWORD)
```

—— 只改一个路径常量；如果框架支持"从目录读配置"（Spring `spring.config.additional-location=file:/var/secrets/`），改动量趋近于 0。

### 约定 2 · 双读回退（过渡期）

过渡期应用实现"**文件优先、env 兜底**"：

```bash
DB_PASSWORD="$(cat /var/secrets/DB_PASSWORD 2>/dev/null || echo "$DB_PASSWORD")"
```

这样：

- Phase 1 期间即使 CSI 挂载失败，应用仍能用旧 env 值兜底（不中断）；
- 应用改造与平台迁移可以**解耦排期**，谁先完成都行。

> ⚠️ 长期必须移除 env 兜底（否则违反"零明文传播"），要在 Wave 4 前清零。

---

## 5. 影子迁移四阶段（核心的"平滑"机制）

```mermaid
sequenceDiagram
  participant Dev as 开发者/脚本
  participant Pod as Pod
  participant Old as 旧 K8s Secret
  participant New as CSI 到 GSM

  Note over Dev,New: Phase 0 影子挂载 业务无感知
  Dev->>Pod: 同时挂载 旧 Secret 卷 + CSI 卷
  New-->>Pod: 新文件写入
  Note over Pod: 应用仍读旧路径 业务无变化
  Dev->>New: 校验 两处值一致 哈希比对

  Note over Dev,New: Phase 1 双读切换 一次发布
  Dev->>Pod: 应用改为 文件优先 env 兜底
  Pod->>New: 读新文件
  Note over Pod: 出问题则 env 兜底自动生效

  Note over Dev,New: Phase 2 独占 新链路
  Dev->>Pod: 移除旧 Secret 引用与 env 注入
  Note over Pod: 只剩 CSI 路径

  Note over Dev,New: Phase 3 清理
  Dev->>Old: 观察 4 周后删除旧 K8s Secret
```

**每一阶段都可独立回滚**：

| 阶段 | 回滚动作 | 回滚耗时 | 业务影响 |
|------|----------|---------|---------|
| Phase 0 | 移除新增的 CSI 卷（应用未改，零影响） | 1 次滚动 | 无 |
| Phase 1 | 应用回退到只读 env（`rollout undo`） | 1 次滚动 | 无（旧值仍有效） |
| Phase 2 | `rollout undo` 回退到双读版本 | 1 次滚动 | 无 |
| Phase 3 | 旧 Secret 尚未删 → 立即恢复 | 立即 | 无 |

**铁律：Phase 3 之前，旧 K8s Secret 一律不删。**（对应 [adr/ADR-003](adr/ADR-003-secret-granularity-and-versioning.md) §4.4）

---

## 6. 批量流水线（从盘点到发布）

```mermaid
flowchart LR
  A["① 盘点<br/>00-inventory"] --> B["② 决策表<br/>人工确认"]
  B --> C["③ 生成 SPC<br/>05-gen-namespace-spc /<br/>02-gen-spc"]
  B --> D["④ 批量改写 YAML<br/>04-batch-inject-csi<br/>输出 diff"]
  C --> E["⑤ Git PR<br/>按 namespace 拆"]
  D --> E
  E --> F["⑥ 影子验证<br/>07-shadow-verify"]
  F --> G["⑦ 灰度滚动<br/>08-safe-rollout"]
  G --> H["⑧ 验收<br/>03-verify-migration"]
```

**每一步都有脚本**，评审时只需看 diff 与决策表，不需要人工逐个 YAML。

---

## 7. 批次与并发控制（上百 API 必读）

| 关注点 | 建议 |
|--------|------|
| PR 粒度 | 一个 PR ≤ 10 个工作负载，且同一 namespace |
| 发布粒度 | 一个变更窗口 ≤ 10 个应用（低风险可更多） |
| 滚动并发 | `maxSurge: 1`、`maxUnavailable: 0`；批次内串行，避免同时滚动上百个 Pod |
| GSM 配额 | 全量滚动 = Pod 数 × 密钥数的 `AccessSecretVersion` 调用；项目级 access 配额 90,000 次/分钟 → 1000 Pod × 3 密钥 = 3000 次，**安全**；但若一次性重建数千 Pod，需分批或申请提额 |
| 观察窗口 | 每批观察 30~60 分钟；异常自动回滚（[scripts/08-safe-rollout.sh](scripts/08-safe-rollout.sh)） |
| 夜间批处理 | 大批次安排在低峰，避免和业务发布叠加 |

---

## 8. 度量与看板（给管理层看的数字）

| 指标 | 定义 | 目标 |
|------|------|------|
| 迁移率 | 已迁至 GSM 的工作负载 / 总数 | 100% |
| env 残留率 | 仍用 `secretKeyRef` 的工作负载占比 | 0 |
| K8s Secret 残留数 | 承载敏感值的 Secret 对象数 | 0（豁免单列） |
| 过渡项数 | SecretSync / 未改造应用数 | 逐周下降，Wave 4 前归零 |
| 轮换就绪度 | R1 / R2 / R3 / R4 分布 | R3 占比下降 |
| 审计覆盖率 | 有 Data Access 记录的 secret 占比 | 100% |

---

## 9. 给"上百条 API"的最终建议

1. **第 1 周**：只做盘点 + 找公共模板杠杆（P1）。这一步决定后面所有成本。
2. **第 2 周**：选 2 个应用跑通完整 4 阶段（影子 → 双读 → 独占 → 清理），沉淀模板与脚本。
3. **第 3 周起**：批量改造。低风险用 P1/P2，env 型排期改造或用 P5 过渡。
4. **同时推进**：准入策略（[adr/ADR-005](adr/ADR-005-admission-control-and-prevention.md)）在 audit 模式跑，防止边迁边造。
5. **不要**为省事直接上 P4 自动注入 —— 先把 P1/P2 的模式固化，P4 作为规模化后的可选项评估。
