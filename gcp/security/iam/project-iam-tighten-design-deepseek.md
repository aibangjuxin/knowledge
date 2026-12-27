# GCP Project 级 Tighten IAM Control —— 第二视角（DeepSeek）

> **这份文档是什么**：对同目录 [project-iam-tighten-design.md](project-iam-tighten-design.md) 的**独立重算**。
> 不重述原文结论，换一套坐标系重新推导，并在最后给出一份**实测核对过的 errata**。
> **原文档未改动**；两份文档并存，读法建议：先看原文档的"四控制面 + 四象限"当 checklist，
> 再用本文的"三张图 + 一条时间轴"去算**判定是否成立**。
>
> **本文的事实核对方式**：不靠记忆，凡涉及"某角色含什么权限 / 某命令存不存在 / 某能力是否还在 Preview"，
> 都用本机 `gcloud`（SDK 526.0.1）实际跑过一遍（见 §6 的"实测"列）。

---

## 0. 一句话

原文说"收紧 = 结构化、可验证、可回滚"——我同意，但我会把它压成一句可判定的命题：

> **收紧 IAM 的唯一合法判据是：给定 (主体 S, 资源 R, 动作 A)，能够证明"能做成这件事的路径"变少了，而且能被证明。**
>
> 凡是"看起来少了几条 binding"但算不出路径变化的，都不算收紧。

---

## 1. 第一原理：什么叫"收紧了"

### 1.1 有效权限是一个集合运算，不是一份 policy 文本

```text
有效权限(S, R, A) = [ 授予(S) 在 R 上的并集 ]            ← org ∪ folder ∪ project ∪ resource，继承只加不减
                  ∩ PAB 边界(S, R)                     ← Principal Access Boundary（越界即拒）
                  ∩ 组织能力(S, A)                     ← Org Policy（能力级开关）
                  ∩ 数据边界(S, R)                     ← VPC Service Controls
                  − 显式拒绝(S, R, A)                  ← IAM Deny Policy（Deny 优先于 Allow）
```

> ⚠️ **原文档说"GCP IAM 只有授予、没有拒绝"——这句已经过时。**
> 现在 `gcloud iam policies` 就是 **IAM Deny Policy** 的管理入口（本机实测：`gcloud iam --help` 显示 `policies: Manage IAM deny policies`）。
> 它的语义是 **Deny 优先于 Allow**，并且可以带 condition。
> 这一条改变了设计结论：**"收不掉的宽授权可以用 Deny 兜住"**——不需要非得把 binding 删干净（删不动/不敢删的场景有了新工具）。

### 1.2 三个必须承认的错觉

| # | 错觉 | 真相 | 后果 |
|:--|:--|:--|:--|
| J1 | "我把 policy 读了一遍，看见没啥问题" | 你读到的是 **binding 列表**，不是**有效权限**；还要算继承、条件、边界、Deny、身份链 | 结论过乐观 |
| J2 | "删了绑定立刻生效" | 已签发的 token 有生命周期；节点/实例级凭据要重建才换；传播有延迟 | "删了但还在用"→ 误判 |
| J3 | "没人报错 = 没人依赖" | 依赖方最长可能一年才跑一次（年检脚本、DR、回滚路径） | 延迟爆炸 |

> **结论**：判定权不在"读 policy"，在"算 effective"。
> 本机可用：`gcloud asset get-effective-iam-policy`（批量取有效策略）、
> `gcloud asset analyze-iam-policy`（按请求反查谁有权限）、`gcloud iam simulator`（改之前先模拟影响）。
> **这三条命令是原文档没提到的，我认为它们比 `get-iam-policy` 更接近"事实"。**

### 1.3 由此推出的两个硬要求

1. **任何收紧结论必须能被复算**：结论 = 命令 + 输出，不接受"我看过了"。
2. **任何收紧动作必须先能模拟**：改之前用 simulator 跑一遍"改了之后谁还能做这件事"，并留下 diff。

---

## 2. 我的坐标系：三张图 + 一条时间轴

原文档用"四象限"（主体/角色/作用域/机制）做静态盘点——适合做 checklist，但**算不出"可达性"**。
我给的是三张图 + 一条轴：**图算出路径，轴算出时效**。

### 2.1 图一：身份图（Identity Graph）

把"谁能变成谁"画成有向边。**边比点更重要**。

```text
  人 ──(组)──▶ Principal ──actAs / tokenCreator / WI(federation)──▶ SA ──▶ 资源
        ▲                    ▲
        └── 组管理权（元权限）  └── SA 自身的 IAM policy（谁能改它）
```

| 边的类型 | 含义 | 为什么是"权限放大器" |
|:--|:--|:--|
| `serviceAccountUser` (actAs) | 以该 SA 身份行事 | 审计日志**只记 SA，不记真人** |
| `serviceAccountTokenCreator` | 给该 SA **签发 token** | 可离线使用、可延期、可外带 |
| `workloadIdentityUser` | 把 K8s/external 身份映射成该 GSA | 绑定范围一宽，任意 Pod 都能变身 |
| **WIF 的 attribute condition** | 外部身份进云的准入条件 | 没写条件 ≈ 任何该 provider 的 token 都能换 GCP token |
| **组的成员管理权** | 谁能往组里加人 | **隐形 root**：加一个人=给一份权限，审计上只是"改了组" |
| **SA 的 `setIamPolicy`** | 谁能改某个 SA 的 IAM policy | **间接提权**：能改"谁能 actAs 它" |
| 跨项目绑定 | A 项目的主体在 B 项目有角色 | 信任方向必须单向且可枚举 |

**判定式（本文的核心指标）**：

```text
提权路径长度(S) = min( 边的条数: S ⇝ 拥有 owner-等效权限的任何主体 )
```

> 一个只有 `viewer` 的用户，如果他能 `actAs` 一个高权 SA，那么**他的有效权限 = 那个 SA 的**，
> 此时"提权路径长度 = 2"。**删 binding 不能改变这个长度，断边才能。**
> 所以我评判一次收紧是否成功：**不是看 binding 少了多少，而是看"最长/最短提权路径"有没有变短。**

**元权限（必须单列，原文档只零星提到）**：
组管理员、`roles/iam.serviceAccountAdmin`（含改 SA 的 key/policy）、`roles/iam.securityAdmin`（实测含 `resourcemanager.projects.setIamPolicy`，即**能给自己加权限**）、`orgpolicy.policyAdmin`、`roles/iam.denyAdmin`（改 Deny 的人也是 root）、`roles/iam.principalAccessBoundaryAdmin`。
👉 **凡是"能改权限系统本身"的角色，都是 root 等价物**，不能按普通角色管理。

### 2.2 图二：作用域树（Scope Tree）

```text
Organization ── Folder ── Project ── Resource
     ▲ 授予只会向下累积（union），不会向下"收窄"
```

| 事实 | 设计后果 |
|:--|:--|
| 上级给的权限，下级删不掉 | **下收上不收 = 无效**；收敛必须自上而下确认 |
| 资源级绑定是"更精确"的唯一方式 | Project 级应是**最小公共面**，不是默认容器 |
| 跨项目授权是图上的横向边 | 画信任图，明确方向（消费方→被消费方） |

**实操**：本机 `gcloud projects get-ancestors-iam-policy` 可以**一次**拿到项目+所有祖先的 IAM policy——
比"先 get-ancestors 再逐个 get-iam-policy"更省事，也更容易做成"一条命令出证据"。

### 2.3 图三：凭据面（Credential Surface）

| 凭据形态 | 生命周期 | 泄露后果 | 收紧方向 |
|:--|:--|:--|:--|
| user-managed SA Key（JSON） | 永久，除非手动删 | 永久可用、可离线、**无法撤销除非删 key** | **归零** |
| 短期 token（模拟 / WI / metadata） | 分钟~小时 | 有限窗口 | 作为唯一允许形态 |
| 节点/实例挂载（metadata server） | 随实例 | 任意 Pod/进程可读 | metadata 限制 + WI |
| 人的登录凭据 + gcloud ADC | 数小时~数周刷新 | 本地文件 | OS Login/IAP + 短时 ADC |
| CI 里的 secret | 取决于平台 | 长期 | 用 WI 联合（OIDC）而不是存 key |

> **判断一句话**：一条凭据**能不能被撤销**——不能被撤销的（key）必须清零；能撤销的（token）才允许存在。

### 2.4 一条时间轴：把"永久授权"换成"可过期授权"

这是我认为**原文档最该补、却几乎没写的第一杠杆**。

INDEFINITE（永久绑定） → 这是默认，也是问题的根源。
**收紧的终极形态不是"更小的永久权限"，而是"不需要永久权限"。**

| 档位 | 机制 | 效果 |
|:--|:--|:--|
| 1 | IAM Condition 带 `request.time` 过期时间 | 绑定会自动失效，无需回来删 |
| 2 | JIT 临时提权（审批 → 发放 → 到期回收） | 平时零权限，用的时候给几小时 |
| 3 | 短期凭据替代永久 key（WI / impersonation / metadata） | 无长期秘密可泄露 |
| 4 | Deny 兜底（对"必须留着但不想被滥用"的宽角色加条件性 Deny） | 不删也能限 |

> 我的判断：**用"永久绑定 + 更小角色"做到极致，也不如"保留原角色但让它可过期/可审批"。**
> 因为真正的风险不是"这个角色太大"，而是"它 365 天都在那儿"。

### 2.5 五道闸口（一个请求的旅程）

```text
请求 ─▶ ①认证（我是谁：用户/SA/外部联合）
     ─▶ ②授权（IAM Allow ∪ 继承 ∩ PAB − Deny）
     ─▶ ③能力（Org Policy 允许这种操作吗）
     ─▶ ④边界（VPC-SC 允许这个数据访问吗）
     ─▶ ⑤审计（Admin Activity / Data Access 记下来了吗）
```

**判断一次收紧是否"完整"**：问这五道闸口各变了什么。只在②上动，等于只关了一扇门。

---

## 3. 三个北极星指标（我砍掉了原文档 11 项看板）

原文档的看板（binding 数、Key 数、WI 占比等）都对，但那是**过程指标**。
如果只能保留三个，我选这三个：

| 指标 | 定义 | 目标 |
|:--|:--|:--|
| **N1 最短提权路径** | 任意非特权主体 ⇝ owner-等效权限的**最少边数** | 变得 ≥3 且**无法靠加 binding 变短** |
| **N2 永久高权绑定数** | 无过期条件 + 高权角色（含元权限）的 binding 数 | 单调下降，最终只剩 break-glass |
| **N3 未告警的越权变更数** | 能改 IAM 但没触发告警/审批的次数 | **恒为 0** |

> N1 是唯一能反映"你被绕过了吗"的指标；N2/N3 是过程可控项。
> 其余指标（Owner 数、Key 数、SSH 数）都作为**分项**挂在这三个下面。

---

## 4. 原文档没覆盖 / 我要补的六个面

| # | 面 | 为什么重要（原文档的缺口） |
|:--|:--|:--|
| **B1** | **IAM Deny Policy** | 原文建立在"IAM 没有拒绝"上 → 结论过窄。有了 Deny，就有"不删也能限"的第三条路（尤其适合：Org 层给了宽角色、项目层删不掉的情况） |
| **B2** | **外部身份联邦（WIF）** | 原文只在"跨项目主体"里带过。WIF 的 **attribute condition / 允许的外部主体 / provider 的 audience** 是今天最容易"以为加了限制其实没有"的地方；一个没写条件的 OIDC provider = 任何拿到该 issuer token 的人都能换 GCP 身份 |
| **B3** | **组的成员管理权 = 元权限** | 原文说"授权给组"，但没说"谁能改组"本身是最高杠杆。**收敛到组 = 把风险转移给了组管理员**，必须一起收 |
| **B4** | **SA 自身的 IAM policy** | SA 是一个资源，它也有 `getIamPolicy/setIamPolicy`。谁能改它 = 谁能决定"谁可以 actAs 它" → 间接提权面，原文未提 |
| **B5** | **审计可见性分层** | 原文说"要开审计日志"，但没区分：Admin Activity（默认开）/ Data Access（**默认关**）/ K8s 审计 / VPC Flow。**你能回答什么问题，取决于你开了哪层**——没开 Data Access 就回答不了"这个角色真的没人用吗" |
| **B6** | **"未使用"的时间陷阱 + 删 SA 的连锁** | 原文用"90 天未用"当可删依据。但回滚路径、DR 脚本、年检、低频批处理都可能超过 90 天。更危险的是：**删 SA 会同时废掉它的 key 与绑定**，删错了不可逆。正确判据是"**依赖面已知 + 可恢复**"，不是"没报错" |

补充（B7，小但常踩）：**收权会改变自动化密度**——把"人肉拿权限"变成"求你审批"之后，团队往往会长出"共享 key / 共享 SA / 个人长期 token"这类影子路径。**影子路径是收紧失败的最强信号**，必须进指标（原文 X7 提到，但没给观测手段：看 key 数量的反常增长、看新建 SA 的速度、看共享身份被调用的广度）。

---

## 5. 我认同原文档的部分（不重复展开）

| 原文档结论 | 我的意见 |
|:--|:--|
| 四控制面叠加（IAM + Org Policy + PAB + VPC-SC） | ✅ 框架对；我补 Deny 作为第五道 |
| 继承叠加 → 必须从组织层往下梳理 | ✅ 完全同意，且这是最容易白干的点 |
| 可委派三件套（actAs / tokenCreator / workloadIdentityUser）比 Owner 更危险 | ✅ 同意，且我把它抽象成"边"（§2.1） |
| GKE 双平面 / 节点 SA / KSA→GSA 粒度 / metadata 面 | ✅ 同意，产品落点写得细 |
| GCE 节点身份 + scope 两层 / OS Login + IAP / 无公网 | ✅ 同意 |
| 先有眼睛、break-glass、IaC + CI 防回退、分批放量 | ✅ 同意；我另外加了"先 simulator 再改" |
| 风险分级"爆炸半径评分" | ✅ 思路对，但评分是主观权重；我改成**提权路径长度**这种可计算量 |

---

## 6. Errata：原文档需要修正或现场核实的 6 点（含实测）

| # | 原文档的说法 | 实测 / 更正 | 实测方式 |
|:--|:--|:--|:--|
| E1 | "GCP IAM **只有授予，没有拒绝**" | ❌ 已过时。现在有 **IAM Deny Policy**（`gcloud iam policies` 存在，Deny 优先于 Allow，支持条件） | `gcloud iam --help` → `policies  Manage IAM deny policies` |
| E2 | `roles/gke.gcpMetadataServer` | ❌ **不存在**该角色。metadata 面应从 **GKE 集群/节点池配置**入手（Workload Identity、metadata 可见性/隐藏、节点 SA 权限），不是找一个角色 | `gcloud iam roles describe roles/gke.gcpMetadataServer` → `not found` |
| E3 | "`roles/editor` 可改部分 IAM" | ⚠️ 不准确。`roles/editor` **不含** `setIamPolicy`（项目级 IAM 改不动）；真正能自提权的是 `roles/iam.securityAdmin`（实测含 `resourcemanager.projects.setIamPolicy`） | `gcloud iam roles describe roles/editor` → 无 `setIamPolicy`；`securityAdmin` 第 2555 行有 |
| E4 | "PAB 是 Preview 特性，需验证覆盖" | ⚠️ 已不是 Preview 口径：`gcloud iam principal-access-boundary-policies` 与 `gcloud iam policy-bindings` 均为正式命令组。仍需核实**当前不被覆盖的产品面**（PAB 有 Supported services 列表） | `gcloud iam --help` |
| E5 | 用 `get-ancestors` + 逐个 `get-iam-policy` 取继承 | 🔧 有更直接的命令：`gcloud projects get-ancestors-iam-policy`（**一次**取项目+祖先的全部 IAM policy） | `gcloud projects --help` |
| E6 | 未提"改之前先算影响" | 🔧 补：`gcloud iam simulator` 可在改前模拟"改完谁还能做什么"；批量反查用 `gcloud asset analyze-iam-policy` / `get-effective-iam-policy` | `gcloud iam --help` / `gcloud asset --help` |

> 其余涉及"行为/时延/配额"的表述（如凭据传播时间、delete 配额、Recommender 观察窗口），
> 原文档已标注"以官方文档为准"，我认同这种写法——**这类数字不要写死，写清在哪查**。

---

## 7. 顺序：我排的落地序（与原文略有不同）

原文顺序：先有眼睛 → 减权 → 下沉 → 换机制 → 加边界 → 防回退。
我的调整：**把"可模拟/可计算"前置成第 0 步，把"可过期"放进第 2 步，Deny 作为"删不动时的替代"放到第 3 步。**

| 步 | 动作 | 产出 | 为什么这个顺序 |
|:--|:--|:--|:--|
| **S0** | 建"算力"：effective IAM API + simulator + 审计日志覆盖确认 | 能复算的证据链 | 没有这个，后面全是"我以为" |
| **S1** | 画身份图（含组管理权、WIF attribute、SA 自身 policy） | 提权路径长度 = N1 基线 | 这是唯一能证明"收紧了"的尺子 |
| **S2** | 断边（比删角色更高杠杆）：收窄 actAs / tokenCreator / WI 的 principalSet；收窄谁能改组 / 改 SA policy | 路径长度变长 | 删角色的收益常被"边还在"抵消 |
| **S3** | 把"永久"变"可过期"：JIT + 条件过期 + 短期凭据（消灭 key） | N2 下降 | 比"把角色换小一号"更根治 |
| **S4** | 删不动/不敢删的，用 **Deny** + PAB + Org Policy 兜住 | 能力面 + 边界 | 不必等 binding 谈拢 |
| **S5** | 防回退：IaC + CI 门禁 + 变更告警（N3=0） | 不回弹 | 最后一步放，但必须"在上线前就位" |

---

## 8. 12 个自检问题（评审时直接问）

1. 这个项目里，**最短提权路径**是几步？能画出那条路吗？
2. 有多少 binding 是**没有过期时间**的高权绑定？
3. 谁能改**组**？谁被加进组，审计上看得见吗？
4. 有多少个 SA 的 `setIamPolicy` 给了"不该给的人"？
5. `serviceAccountUser` / `tokenCreator` 是授到**项目级**还是**单个 SA**？
6. WIF provider 有没有 **attribute condition**？没写条件的有几个？
7. 现在还有多少把 **user-managed key**？它们能被谁创建？
8. 有没有 **Deny policy**？如果没有，那些"删不动"的宽角色靠什么兜？
9. **Data Access 审计日志**开了吗？（没开就回答不了第 2、5 问的使用情况）
10. 一个"看起来没人用"的角色，**回滚路径上**会不会用到？
11. 上次改 IAM，有没有触发告警/审批？（没有 → N3>0）
12. 收紧之后的**替代通道**是什么？（如果答不出，团队一定会去造影子路径）

---

## 9. 一页纸（我的版本）

```text
判定标准：能证明"到达 owner 的路径变长了"，而不是"binding 变少了"。

有效权限 = 并集(继承) ∩ PAB ∩ OrgPolicy ∩ VPC-SC − Deny
                    ↑ 现在有 Deny 了（原文档这句话已过时）

三张图 + 一条轴
  图一 身份图  ：边 > 点。actAs / tokenCreator / WI 条件 / 组管理权 / SA 自身 policy
                  核心量：提权路径长度 N1
  图二 作用域树：下收上不收 = 无效。get-ancestors-iam-policy 一条命令取证
  图三 凭据面  ：能被撤销的才允许存在（token ✓ / key ✗）
  时间轴      ：把"更小的永久权限"换成"可过期的权限"（JIT + 条件 + 短期凭据）

三个北极星
  N1 最短提权路径    N2 永久高权绑定数    N3 未告警越权变更 = 0

我补的六个面
  Deny 政策 / WIF 准入条件 / 组管理权=元权限 / SA 自身 IAM policy
  / 审计可见性分层 / "未使用"陷阱 + 删 SA 连锁 (+ 影子路径观测)

顺序
  S0 建算力（effective API + simulator + 审计）
  S1 画身份图 → S2 断边 → S3 可过期 → S4 Deny/PAB 兜底 → S5 防回退

三句自检
  1) 一个人能不能在你不注意时给自己加权限？（不能，才算收紧了）
  2) 一个"没人用"的角色，真的没人用吗？（回滚路径算不算用）
  3) 收紧后替代通道是什么？（答不出，团队会造影子）
```

---

## 10. 参考与依据

* 同目录：[project-iam-tighten-design.md](project-iam-tighten-design.md)（原文档，未改动）
* 本机验证：`gcloud --version` → SDK 526.0.1；相关命令组 `gcloud iam` / `gcloud asset` / `gcloud projects`
* 仓库内相关：[../sa/](../service-account/)（SA / KSA↔GSA / Key 治理 / Service Agent）、[../gke/](../../compute/gke/)、[../gce/](../../compute/gce/)
* 官方主题：IAM deny policies / Principal access boundary / IAM Conditions / Workload Identity Federation /
  Policy Simulator / Policy Analyzer（analyze-iam-policy）/ Cloud Asset Inventory（effective IAM policy）/ Org Policy 约束
