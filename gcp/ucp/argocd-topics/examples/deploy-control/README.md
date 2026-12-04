# examples/deploy-control/ · Deploy Control 的策略样例 ＋ 静态校验

> 这个目录把 [`gh-enterprise/30-deploy-control-design.md`](../../gh-enterprise/30-deploy-control-design.md)
> 里的设计变成**一个策略文件 + 一个部署记录样例 + 一个能跑的校验器**。
>
> **一句话**：Deploy Control 的四条主链路（CR 校验 → 窗口判定 → 触发 Argo CD → 回写+审计）
> 在这里被固化成**可评审、可静态检查**的配置。

---

## 1. 文件清单

| 文件 | 是什么 | 角色 |
|---|---|---|
| [`deploy-policy.yaml`](./deploy-policy.yaml) | ★ **策略（唯一真相）**：CR 门禁 / 窗口 / 四个 deadline / 目标与验证 / 回写 | 声明（data） |
| [`deploy-record.example.json`](./deploy-record.example.json) | ★ **一次部署的完整记录**（含状态机、gate 判定、Argo CD 结果、验证结论、回写 payload、审计事件） | 数据模型样例 |
| [`validate-deploy-policy.py`](./validate-deploy-policy.py) | 静态校验：把 **10 条护栏（D1–D10）** 变成断言 | 策略检查 |

## 2. 30 秒跑起来

```bash
cd argocd-topics/examples/deploy-control

# 静态校验（不连任何系统）
python3 validate-deploy-policy.py
python3 validate-deploy-policy.py --strict      # 警告也算失败
```

## 3. 策略文件的四段

```
cr         → 什么样的 CR 可以部署（状态白名单 / 审批数 / 禁自审 / 必须判有效期 / readOnly）
windows    → 什么时候可以部署（周重复窗口 + overrunPolicy：hard-stop / grace / ignore）
timeouts   → 四个 deadline（gate / waiting / sync / verify）
targets    → 部署什么、怎么算成功（app / 集群 / namespace + L1/L2/L3 验证）
argocd     → 怎么调（显式 revision / 轮询退避 / 要求关掉自动同步）
concurrency→ 并发上限
writeback  → 结果写到哪里（★ CR 平台只读 → GitHub deployment + 账本）+ 重试 + 对账
notifications → ★ Argo CD 怎么通知我们"完成了"（service / endpoint / trigger /
                关联键 (app,revision) / 轮询兜底）
```

> ★ **和 CR Check 的 policy.yaml 是同一套思路**：规则数据（阈值 / 名单 / 窗口）写文件，
> 判定逻辑写代码。改策略走 PR + Argo CD sync，分钟级生效；改代码要 CI + 发版。

## 4. ★ 校验规则速查（D1–D11）

| 编号 | 规则 | 挡住的坑 |
|---|---|---|
| D1 | 时区必须 IANA 名 | UTC 偏移写死 DST 规则 |
| D2 | 窗口 start/end 合法（HH:MM，end > start） | 窗口永远匹配不到 |
| D3 | 四个 timeout 齐全且合法 | 部署卡死没人管 |
| D4 | overrunPolicy 合法；生产不得为 ignore | **窗口形同虚设**（没做完也能完成） |
| D5 | 可执行状态白名单干净；必须判 CR 有效期；审批数 ≥ 1 | 未审批 / 过期的 CR 也能部署 |
| D6 | target 字段齐全；**生产必须有必需 L2 验证** | "部署成功" = "没验证过" |
| D7 | 验证 level 合法；生产探针必须 https | 验证形同虚设 |
| D8 | explicitRevision 必须 true | 同步到"当前版本"，可能不是审批的那版 |
| D9 | CR 平台**只读** + GitHub deployment 必开 + **deploymentOwner=deploy-control** + 账本/对账必开 | 部署了但没人知道 / 出现状态互相矛盾的两个 deployment |
| D10 | 并发上限合理 | 同 app 并发互相踩 |
| **D11** | **完成通知必须配齐**（service / endpoint / trigger / 关联键 / 轮询兜底） | **通知丢了没人兜底 → 部署永远卡在 Syncing** |

## 5. 部署记录样例怎么看

| 字段 | 回答什么 |
|---|---|
| `state` + `failed_phase` | 这次部署**现在什么状态**、失败在**哪一步** |
| `gate.checks` | 闸门逐项判定结果（CR 存在 / 可执行 / 审批 / 窗口 / 有效期 / 版本一致 / 目标允许） |
| `gate.window` + `policy_version` | 判定时的**窗口快照**与**策略版本**（合规证据） |
| `deployed` / `verified` | ★ **双信号**：资源更新了没 / 验证过了没 |
| `argocd.sync_result_revision` | **实际同步的版本**是否等于我们请求的 revision |
| `_writeback` | 回写契约：全量快照 + seq，幂等键 = (deploy_id, seq)；★ deployment 对象**只由 Deploy Control 创建** |
| `_audit.events` | 每条状态转移一条记录（append-only） |
| `_notification` | ★ 收到的 Argo CD 完成通知 + **(app, revision) → deploy_id 的关联解析** |

## 6. 关联文档

| 主题 | 文档 |
|---|---|
| ★ **Deploy Control 完整设计**（状态机 / 窗口 / 验证 / 回写 / 28 条评估点） | [`gh-enterprise/30-deploy-control-design.md`](../../gh-enterprise/30-deploy-control-design.md) |
| ★ **CR Check（CI 阶段孪生体）实现** | [`git-apps/cr-check/`](../../git-apps/cr-check/) |
| 五层框架 / 同步窗口 / Hook 与阶段 / CD Driver | [`gh-enterprise/18`](../../gh-enterprise/18-framework-github-first-gitops.md) · [`21`](../../gh-enterprise/21-sync-windows-and-auto-sync.md) · [`22`](../../gh-enterprise/22-resource-hooks-and-sync-phases.md) · [`23`](../../gh-enterprise/23-cd-driver-and-argocd-api-sync.md) |
| GitHub 回写通道 / Environment 保护 | [`20`](../../gh-enterprise/20-argocd-webhook-and-notifications.md) · [`25`](../../gh-enterprise/25-github-environments-and-deployment-protection.md) |