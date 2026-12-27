# GCP Project 级 IAM 权限收敛（Tighten IAM Control）——总体设计探索

> **文档定位**：面向 **GCP Infra Owner / 管理员** 的**架构级设计稿**（不含代码），回答两件事：
> 1. 当组织提出 "Tighten IAM Control" 这个概念时，在 **GCP Project 层面**到底要评估、考量哪些方面？
> 2. 这件事的**总体架构**长什么样——分几个控制面、每个面怎么落地、先动谁、如何不回退？
>
> **产品范围取自本人工作区（知识库 gcp/ 目录结构）**：GKE、GCE、Cloud Run、Cloud SQL、Cloud Storage、BigQuery、Pub/Sub、Artifact Registry、Secret Manager、Vertex AI、LB/GLB/Ingress、mTLS/Certificate Manager、PSC/PSA、Cloud Build、Firestore、Cloud Armor、网络与成本等。
> **既有资产复用**（本文不重复其内容，只做索引）：
> * [gcp/security/service-account/SA-Control-and-Compliance.md](../service-account/SA-Control-and-Compliance.md) —— SA 收敛的现状评估与分阶段建议
> * [gcp/security/service-account/gke-ksa-iam-authentication-flow.md](../service-account/gke-ksa-iam-authentication-flow.md) —— KSA↔GSA 映射与验证矩阵
> * [gcp/security/service-account/gcp-sa-housekeep.md](../service-account/gcp-sa-housekeep.md) —— SA Key 治理（Workload Identity / 模拟 / 挂载）
> * [gcp/security/service-account/service-agent.md](../service-account/service-agent.md) —— Service Agent 的授予面风险
> * [gcp/security/service-account/serviceaccountuser-securityreviewer.md](../service-account/serviceaccountuser-securityreviewer.md) —— serviceAccountUser / securityReviewer 语义
> * [gcp/security/service-account/verify-another-proj-sa.md](../service-account/verify-another-proj-sa.md) —— 跨项目 SA 授权核查
>
> **事实边界**：GCP IAM 的行为（传播时延、缓存、条件支持范围、角色权限集）以**官方文档与当期 API** 为准；本文写的是**设计框架与判断依据**，具体到某个角色包含哪些 permission，需要用 `gcloud iam roles describe` 现场核对，不要凭本文下结论。

---

## 0. TL;DR（先给结论）

| # | 结论 | 含义 |
|:--|:--|:--|
| 1 | "收紧 IAM" 在 GCP 上**不是删角色**这么简单，而是**四个控制面**同时收：主体（谁）、角色（授什么）、作用域（授在哪）、机制（怎么用） | 只做"删 Owner"会留下 `roles/iam.serviceAccountUser` 这类**可冒用身份**的漏洞 |
| 2 | **GCP IAM 只有"授予"，没有"拒绝"** | 真正的收口 = **不授予** + **Org Policy 限能力** + **Principal Access Boundary 限边界** + **VPC-SC 限数据面**，四者叠加 |
| 3 | 权限是**继承叠加**的：上级（Org/Folder）给的权限，下级**收不回来** | 收敛必须从**最高层**往下梳理；否则项目里删了角色，上级一给又全回来了 |
| 4 | **项目级**是执行落点，但**策略主体在 Org/Folder** | 结论：Org 定策略、Folder 分层、Project 落地执行，三层职责必须分开写清楚 |
| 5 | 最危险的不是 Owner，而是**"可委派身份"的三件套**：serviceAccountUser / serviceAccountTokenCreator / workloadIdentityUser | 拿到它们 = **以另一个身份行事且审计日志里看不到真人** |
| 6 | GKE 的 IAM 面是**双平面**：Kubernetes RBAC + GCP IAM；GCE 的 IAM 面是**节点身份 + OAuth scope** 两层 | 只收一边会出现"以为收紧了其实没有"的经典错觉 |
| 7 | 收紧必然带来**可用性风险**（自动化 SA 依赖被打断、凭据缓存未失效） | 必须有 **break-glass 通道 + 回滚预案 + 分批放量**，否则会从"权限过宽"变成"线上挂掉" |
| 8 | 一次性收敛会回弹 | 必须落 **策略即代码（Terraform）+ CI 门禁 + 漂移检测 + 定期 access review**，否则半年后回到原样 |

> 💡 **一句话**：Tighten IAM Control 的本质是 **把"人治的授权"换成"结构化的、可验证的、可回滚的授权结构"**，而不是把权限表删短。

---

## 1. 概念澄清：命题到底指什么

### 1.1 三种被混用的"Tighten"

| 说法 | 真实含义 | 典型动作 | 风险 |
|:--|:--|:--|:--|
| **A. 收紧授权面**（Reduce Grants） | 减少授予的角色、主体数量 | 删 Owner/Editor、撤掉越权绑定 | 中：可能打断自动化 |
| **B. 收紧能力边界**（Constrain Capabilities） | 限制身份"能做什么类型的事" | Org Policy、禁用 SA Key 创建、限定可创建资源的类型 | 低-中：影响面广但可预期 |
| **C. 收紧信任链**（Reduce Trust Paths） | 减少 A 能借用 B 身份的情况 | serviceAccountUser、SA 冒用、跨项目信任 | 高：**审计不可见** |

> 👉 一个合格的 "Tighten IAM Control" 方案必须**同时覆盖 A/B/C**。
> 只做 A 是"减法"，最容易被绕过（因为 `serviceAccountUser` 让你还能用别人的身份做 A 禁止的事）；只做 B 会让人被迫回到"提权找我"；只做 C 则无法覆盖新建资源的默认行为。

### 1.2 为什么在 **Project** 层面评估

| 层级 | 能决定什么 | 不能决定什么 | 在本方案中的角色 |
|:--|:--|:--|:--|
| **Organization** | 哪些 Service/配置可用、能否用 SA Key、能否用外部身份、审计日志强制开启 | 具体资源授权 | **策略层**（Org Policy、条件模板、角色定义） |
| **Folder** | 环境分层（prod / non-prod）、预算与配额归属、统一策略继承 | 资源级细粒度 | **结构层**（按环境/团队切分） |
| **Project** | 具体资源授权、SA 归属、数据面配置 | 组织级能力开关 | **执行层**（本方案主战场） |
| **Resource** | 单个 bucket / instance / topic 的精确授权 | 全局默认行为 | **收敛层**（把权限从项目级下沉到资源级） |

> **推论（结构性的）**：因为权限继承是**叠加**的，**在 Project 层删一个角色，如果 Org/Folder 上还有同角色绑定，效果为零**。
> 因此项目级收敛的**前置动作是"向上确认继承链"**（`gcloud projects get-ancestors`），否则会做很多无用功，也会误判"已经收紧了"。

### 1.3 GCP 的四个控制面（缺一不可）

| 控制面 | 管什么 | 典型手段 | 是否支持"拒绝" |
|:--|:--|:--|:--|
| **IAM** | 谁能在什么资源上做什么 | 角色绑定、IAM Conditions、自定义角色 | ❌ 只有授予 |
| **Org Policy** | 谁能用某类能力（不管具体资源） | `constraints/iam.disableServiceAccountKeyCreation`、`constraints/iam.disableServiceAccountKeyUpload` 等 | ✅ 能力被禁用 |
| **Principal Access Boundary (PAB)** | 哪些主体只能访问哪些资源 | 按项目/文件夹/组织设边界 | ✅ 越界即拒 |
| **VPC Service Controls** | 数据面访问是否走受控出口 | Perimeter + Access Level | ✅ 边界外断流 |

> **设计原则**：IAM 负责"授予什么"，Org Policy 负责"不许用什么"，PAB 负责"只能碰哪里"，VPC-SC 负责"数据怎么出"。
> 只用 IAM 收紧，永远可以用"再授一个更强的角色"绕回去。

---

## 2. 总体架构：四象限评估框架（核心）

这是本文回答"在 Project 层要关注哪些方面"的主框架。**每个象限独立评估、独立取证、独立收敛。**

```text
                     ┌─────────────────────────────────────────┐
                     │        Tighten IAM Control (Project)      │
                     └─────────────────────────────────────────┘
                        ▲            ▲            ▲            ▲
                        │            │            │            │
                  ┌─────┴─────┐┌─────┴─────┐┌─────┴─────┐┌─────┴─────┐
                  │ A 主体     ││ B 角色     ││ C 作用域   ││ D 机制     │
                  │ Principal ││ Role      ││ Scope     ││ Mechanism │
                  ├───────────┤├───────────┤├───────────┤├───────────┤
                  │ 人/组/SA  ││ 权限强度   ││ 授在哪    ││ 怎么用    │
                  │ 数量与    ││ 角色粒度   ││ Org/Folder││ Key/模拟/  │
                  │ 身份类别  ││ 自定义角色 ││ Project   ││ WI/短期凭据│
                  │           ││ 条件       ││ Resource  ││ 凭据缓存   │
                  └───────────┘└───────────┘└───────────┘└───────────┘
```

### 2.1 象限 A：主体（Principal）收敛

**关注什么**：到底有多少个"能进入这个项目"的身份，它们分别是谁。

| # | 评估项 | 典型问题 | 取证方式 |
|:--|:--|:--|:--|
| A1 | 主体数量与构成 | 项目里有几个 SA？几个 Group？几个外部/域账号？ | `gcloud projects get-iam-policy` 解析 `members` |
| A2 | **个人账号直授** | 有没有直接授给自然人（而非组）？离职后是否残留？ | members 中 `user:` 开头且非组 |
| A3 | **共享/通用 SA** | 有没有"全项目共用一个 SA"（common SA）？ | SA 命名与被引用面（见 `sa/SA-Control-and-Compliance.md`） |
| A4 | **Default SA** | `-compute@developer.gserviceaccount.com` 是否在用、是否有角色？ | `gcloud iam service-accounts list` + 绑定查询 |
| A5 | **Service Agent** | 哪些 `service-XXX@gcp-sa-*` 被授了角色？在 Org 层被授的？ | 参见 `sa/service-agent.md` |
| A6 | **外部主体** | 有没有外部账号、匿名主体（`allUsers`/`allAuthenticatedUsers`）？ | members 匹配 |
| A7 | **跨项目主体** | 有多少外部项目的 SA/用户被授权？ | `sa/verify-another-proj-sa.md` |
| A8 | **孤儿主体** | 绑定还在，但 SA 已删除 / 人已离职 / 集群已下线 | 主体存在性校验 |

### 2.2 象限 B：角色（Role）收敛

**关注什么**：授出去的是"什么级别的能力"，以及有没有更精确的替代品。

| # | 评估项 | 典型问题 | 处置方向 |
|:--|:--|:--|:--|
| B1 | **Basic Roles** | 有没有 Owner / Editor / Viewer？ | 替换为预定义角色或自定义角色（**Basic Roles 不支持 IAM Conditions**） |
| B2 | **权限过大角色** | `roles/owner`、`roles/editor`、`roles/iam.securityAdmin`、`roles/resourcemanager.projectIamAdmin`、`roles/compute.securityAdmin`、`roles/iam.serviceAccountAdmin` | 拆分到资源级 / 降级到自定义角色 |
| B3 | **可委派身份的角色** | `roles/iam.serviceAccountUser` / `serviceAccountTokenCreator` / `workloadIdentityUser` | 收窄到"指定 SA"而非"项目内全部 SA" |
| B4 | **数据面角色** | `roles/secretmanager.secretAccessor`、`roles/cloudkms.cryptoKeyEncrypterDecrypter`、`roles/bigquery.dataOwner`、`roles/storage.objectAdmin` | 下沉到具体资源；区分"只读/可解密" |
| B5 | **网络面角色** | `roles/compute.networkUser`、`roles/dns.admin`、`roles/compute.securityAdmin` | 网络管理权与业务权分离 |
| B6 | **自定义角色** | 有没有自定义角色被创建？内容是否合理、是否仍被引用？ | `gcloud iam roles list` + `describe` |
| B7 | **未使用角色** | 90 天未被使用的角色绑定 | Policy Intelligence / Recommender 建议 |
| B8 | **角色内的隐式能力** | 某些角色包含 `iam.serviceAccounts.actAs` / `getIamPolicy` / `setIamPolicy` | 逐条 `gcloud iam roles describe` 核对 |

### 2.3 象限 C：作用域（Scope）收敛

**关注什么**：同一个角色，授在**哪个层级**决定了它的爆炸半径。

| # | 评估项 | 典型问题 | 收敛方向 |
|:--|:--|:--|:--|
| C1 | **绑定位置分布** | 多少绑定在 Project 层、多少在资源层？ | **越靠近资源越好**（Project 层是"粗粒度默认"） |
| C2 | **继承链污染** | Org/Folder 上是否已有同角色绑定？ | 先向上确认，否则本层收敛无效 |
| C3 | **资源层绑定缺失** | bucket / topic / instance 是否只有项目级授权？ | 建资源级 IAM，把项目级撤掉 |
| C4 | **跨项目边界** | 跨项目授权是否遵循"从属项目→资源项目"单向 | 明确信任方向，画信任图 |
| C5 | **条件（Condition）使用** | 有没有用 IAM Conditions 做时间/资源/来源限制？ | 用条件替代"给全量角色" |
| C6 | **共享资源库** | 镜像仓库 / 制品库 / 日志桶 / 网络等"共享面"的授权面 | 单独一份共享面授权基线 |

### 2.4 象限 D：机制（Mechanism）收敛

**关注什么**：身份**怎么被使用**，也就是"凭据面"。

| # | 评估项 | 典型问题 | 收敛方向 |
|:--|:--|:--|:--|
| D1 | **SA Key 存量** | 有多少把 user-managed key？创建于何时？ | Workload Identity / 模拟 / 挂载替代；见 `sa/gcp-sa-housekeep.md` |
| D2 | **Key 创建能力** | 谁能再创建 key？ | Org Policy `disableServiceAccountKeyCreation` / `KeyUpload` |
| D3 | **凭据缓存与传播** | 改权限后，已缓存的 token 还在吗？ | 节点 SA 变更需重建节点；GKE metadata server 缓存凭据 |
| D4 | **人类访问路径** | 人怎么进项目？是否人人有 Editor？ | 组 + JIT 临时提权 + 审计 |
| D5 | **服务身份路径** | 服务怎么拿身份？WI / 模拟 / 挂载 / key？ | 每个工作负载一个专用 SA |
| D6 | **本地元数据服务** | GCE/GKE 上是否允许拉取任意凭据？ | 限制 metadata server 访问面（`roles/gke.gcpMetadataServer` 之类） |
| D7 | **SSH / 管理通道** | 是否有公网 SSH + 密钥？ | OS Login / IAP 转发 / 无公网 IP |

### 2.5 评估总览表（可直接当 checklist 用）

| 象限 | 核心问题 | 最高优先级动作 | 验证方式 |
|:--|:--|:--|:--|
| A 主体 | "有多少个身份能进来？" | 个人→组；通用 SA→专用 SA；删除孤儿 | IAM policy diff + 主体存在性扫描 |
| B 角色 | "进来的身份能干什么？" | Basic Role→预定义/自定义；拆数据面 | `roles describe` 核对 + Recommender |
| C 作用域 | "能干到多大范围？" | Project→Resource 下沉；向上确认继承 | 绑定层级分布统计 |
| D 机制 | "身份是怎么被冒用的？" | 消灭 Key；收敛模拟；断公网管理通道 | Key 清单归零 + 审计日志 |

---

## 3. 盘点与取证：怎么知道现状（Project 级）

### 3.1 取证清单（按象限对齐）

| 象限 | 需要拿到的事实 | 粒度 |
|:--|:--|:--|
| A | 项目 IAM policy 全文（含 Org/Folder 继承） | binding × member × role × condition |
| A | 主体清单：SA / 用户 / 组 / 域 / 匿名 | 每个主体 + 是否有对应实体存在 |
| B | 每个角色的权限集 | 角色 → permission 列表（含自定义角色） |
| B | 角色使用情况（是否被实际调用） | 90 天审计日志 |
| C | 资源清单与各自 IAM policy（资源级绑定） | bucket / instance / topic / dataset / cluster… |
| C | 信任关系图：谁被谁信任（WI、跨项目、SA impersonation） | 边 = (主体, 目标 SA/资源, 方式) |
| D | SA Key 清单、创建者、创建时间、使用痕迹 | key id / SA / created / 引用方 |
| D | 节点身份面：GKE 节点 SA、GCE 实例 SA、Cloud Run runtime SA、Build SA | 每个工作负载 → SA → 角色 |
| D | 管理通道：公网 IP、SSH key、IAP 状态 | 实例/节点池元数据 |

### 3.2 工具矩阵（能回答什么）

| 工具 | 回答的问题 | 备注 |
|:--|:--|:--|
| `gcloud projects get-iam-policy` | 本项目有哪些 binding | 含 condition |
| `gcloud projects get-ancestors` | 上级继承链上有没有同名角色 | **前置动作**，不做会白干 |
| `gcloud asset search-all-iam-policies` | 跨项目/跨资源汇总 IAM policy | 适合做全组织视图 |
| `gcloud asset export` | 资源全量配置快照 | 与 `~/gcp-introspection-research.md` 一致的方法论 |
| Policy Intelligence / **IAM Recommender** | 哪些角色没用、哪些可降级 | 需开启 Recommender API 与相关权限 |
| **Security Command Center**（Premium） | IAM 误配、Effective IAM Policy Viewer | 有效权限视图非常关键 |
| **IAM Analyzer** | 资源级策略分析 | 资源级权限归因 |
| **Cloud Audit Logs** | 谁改过 IAM、谁用过 key、谁被模拟 | `SetIamPolicy` / `CreateServiceAccountKey` / 模拟类事件 |
| **Policy Troubleshooter** | 某主体为何能/不能做某操作 | 排障用，不适合批量 |
| **Terraform / Config Controller** | 把结论变成可执行的策略 | 见第 8 节 |

> ⚠️ **审计日志是 IAM 治理的"事实来源"**：没有审计日志，就无法回答"这个角色真的没人用吗""这把 key 还有人在用吗"。
> **DATA_READ / DATA_WRITE 审计日志默认可能不全**，在开始收敛前应先确认日志覆盖范围（这一点与 Artifact Registry 清理方案里 `DATA_WRITE 必须显式开启` 是同一个坑）。

### 3.3 基线快照（收敛前必须留）

收敛是一次**破坏性变更**，没有基线就无法证明"改好了"也无法回滚。建议基线包含：

* 项目 IAM policy 快照（项目级 + 资源级，按资源类型分文件）
* 继承链快照（Org/Folder 上所有相关 binding）
* SA / Key 清单
* 每个工作负载 → SA → 角色映射
* 审计日志里各角色的最近使用时间（用于"可删性"判断）
* 成本基线（与清理类工作一样，收紧 IAM 可能影响非生产环境的自动化密度）

---

## 4. 风险分级：决定"先动谁"

### 4.1 爆炸半径评分（建议的排序方法）

对**每一条 binding** 打分，先动高分：

```text
风险分 = 权限强度(1-5) × 主体类别权重(1-5) × 作用域系数(1-3) × 可委派加成(×1.5 if 可冒用)
```

| 维度 | 取值参考 |
|:--|:--|
| **权限强度** | 1 只读 / 2 受限写 / 3 资源级写+数据面 / 4 项目级写 / 5 IAM 写 + 身份委派 + 基本角色 |
| **主体类别** | 1 具名服务身份 / 2 专用 SA / 3 共享 SA / 4 个人账号 / 5 匿名或外部主体 |
| **作用域系数** | 1 资源级 / 2 项目级 / 3 Org/Folder 级 |
| **可委派加成** | 含 serviceAccountUser / TokenCreator / workloadIdentityUser / setIamPolicy 时 ×1.5 |

### 4.2 高危角色/权限速查表（Project 层重点）

| 角色 / 权限 | 为什么危险 | 收敛方向 |
|:--|:--|:--|
| `roles/owner` | 等价全项目 + 委派 | 立即替换 |
| `roles/editor` | 几乎全项目写 + 可改部分 IAM | 拆分 |
| `roles/iam.securityAdmin` | **能给自己加权限**（setIamPolicy） | 拆分到具体 SA |
| `roles/resourcemanager.projectIamAdmin` | **能改项目 IAM** | 同上 |
| `roles/iam.serviceAccountAdmin` | 可管理 SA（增删 key、改绑定） | 收窄到目标 SA |
| `roles/iam.serviceAccountUser` | **actAs** → 以该 SA 身份行事，审计只见 SA | 收窄到指定 SA；改用 WI |
| `roles/iam.serviceAccountTokenCreator` | 可**签发**该 SA 的 token | 更强，需严格管控 |
| `roles/iam.workloadIdentityUser` | 可把外部身份映射成该 GSA | 绑定关系要逐条审 |
| `roles/compute.securityAdmin` | 网络边界（防火墙/路由） | 分离网络权 |
| `roles/dns.admin` | 可改解析 → 流量劫持面 | 收窄到 zone |
| `roles/secretmanager.secretAccessor`（项目级） | 全项目密文可读 | 下沉到具体 secret |
| `roles/cloudkms.cryptoKeyEncrypterDecrypter` | 持钥即持数据 | 下沉到 key ring |
| `roles/bigquery.dataOwner` | 含删除与 ACL 修改 | 拆成 dataEditor/dataViewer |
| `roles/storage.objectAdmin` | 可删对象 | 视用途降级 |

### 4.3 三条"隐性高危"（最容易在盘点时被忽略）

| # | 现象 | 为什么隐蔽 | 后果 |
|:--|:--|:--|:--|
| H1 | **SA 被授了高权，但业务上它只做一件事** | 看到的是 SA 名字，不是用途 | 一次 SA Key 泄露 = 全项目沦陷 |
| H2 | **serviceAccountUser 形成的"权限套娃"** | 表面上 Holder 很"普通" | Holder 可以借用高权 SA，**审计日志只显示 SA** |
| H3 | **Org/Folder 上的宽绑定** | 项目级盘点看不到 | 项目里怎么改都没用 |

---

## 5. 产品维度的收敛要点

> 这一节把四象限框架**落到具体产品**，回答"我平时关注的这些产品，各自的 IAM 面长什么样"。

### 5.1 GKE（重点）

GKE 的 IAM 面有**三块**，必须分开看：

```text
┌─ 控制面 (Control Plane) ────────────┐  ┌─ 数据面 (Workload) ─────────┐
│ · GCP IAM（谁能管集群）              │  │ · KSA → GSA 绑定（Workload Identity）
│ · Kubernetes RBAC（集群内）          │  │ · Pod 实际用哪个 GSA
│ · Authorized Networks / 私有控制面    │  │ · Pod 访问外部 API 的权限
└─────────────────────────────────────┘  └─────────────────────────────┘
                     ┌─ 节点面 (Node) ─────────────────────────┐
                     │ · 节点 Service Account 及其角色          │
                     │ · Metadata Server 可拉取什么             │
                     │ · 节点组模板 / 自动伸缩                    │
                     └─────────────────────────────────────────┘
```

| # | 收敛项 | 现状常见问题 | 收敛动作 |
|:--|:--|:--|:--|
| G1 | **节点 SA 角色** | 用了默认 compute SA + `cloud-platform` scope → 节点上任何 Pod 泄露都能拿到全项目权限 | 建**集群专用节点 SA**，只授最小角色集（如日志/监控写入、镜像拉取、元数据服务访问）；**禁用默认 SA** |
| G2 | **节点 SA scope** | 默认 scope 包含全量 API | 用细粒度 scope + 依赖 IAM 控制（scope 只用于限"能签发哪种 token"） |
| G3 | **KSA→GSA 粒度** | 多个 KSA 绑同一个 GSA；或一个 KSA 绑高权 GSA | **一 KSA 一 GSA 一职责**；用 principalSet 按 namespace/sa 精确绑定 |
| G4 | **Workload Identity 覆盖** | 仍有 Pod 在用节点 SA 身份跑（metadata 泄漏） | 开启 WI 并逐 Pod 迁移；开启 metadata hardening |
| G5 | **Kubernetes RBAC** | ClusterRole 里有 `cluster-admin`；且与 GCP IAM 无映射 | RBAC 收敛 + 考虑 GCP IAM for GKE（`--authenticator-config`）让权限模型统一 |
| G6 | **部署者权限** | 部署 SA 拿 `roles/container.developer`（可读 Secret、可拉全量日志） | 拆分为"能部署"与"能读密钥/日志"；Secret 走独立 SA |
| G7 | **节点元数据访问** | 任意 Pod 可读节点 metadata | 限制 metadata server 可访问的主体与字段 |
| G8 | **控制面暴露面** | 公网控制面 / 宽泛 authorized networks | 私有控制面 + 精确网段 + 组织级约束 |
| G9 | **审计** | 只有审计日志，没有"谁用了哪个 GSA"的视图 | 关联 Cloud Audit Logs（token 签发/模拟）与 K8s 审计日志 |

> 📌 **与既有资产衔接**：KSA↔GSA 的映射与验证矩阵见 [gke-ksa-iam-authentication-flow.md](../service-account/gke-ksa-iam-authentication-flow.md)；跨项目 Workload Identity 的验证见 [verify-another-proj-sa.md](../service-account/verify-another-proj-sa.md)。

### 5.2 GCE（重点）

| # | 收敛项 | 现状常见问题 | 收敛动作 |
|:--|:--|:--|:--|
| C1 | **实例 SA 选择** | 大量实例用**默认 compute SA** | 每实例/每模板**专用 SA**；不再使用的默认 SA 清空角色并禁用 |
| C2 | **SA scope** | `--scopes` 默认含 `cloud-platform` → token 可调全部 API（哪怕 SA 角色不多，但一旦角色被误授即全量） | 改为**细粒度 scope**（identity + logging/monitoring），把授权判断交回 IAM |
| C3 | **无 SA 实例** | 部分实例不应有身份 | 显式 `--no-service-account` |
| C4 | **模板/MIG 一致性** | 模板改了，存量实例没重建 → 权限漂移 | 模板变更纳入版本化 + 滚动重建计划 |
| C5 | **SSH / 管理通道** | 公网 IP + 元数据 SSH key | **OS Login**、**IAP TCP 转发**、无公网 IP；移除 metadata 里的 SSH key |
| C6 | **串口/调试** | 串口输出可用于窃取凭据 | Shielded VM：禁串口访问 |
| C7 | **actAs 面** | 谁被授 `serviceAccountUser` 于这些 SA | 收窄到指定 SA；部署 SA 单独 |
| C8 | **元数据服务 SSRF 面** | 应用可访问 metadata 拿节点凭据 | 应用侧禁用 metadata 访问；网络策略 |

### 5.3 其他产品全景表（按工作区关注点）

| 产品 | 主要 IAM 面 | 常见过宽点 | 收敛要点 |
|:--|:--|:--|:--|
| **Cloud Run** | runtime SA、`roles/run.invoker` | `allUsers` invoker；runtime SA 权限大 | invoker 精确到服务；runtime SA 按服务专用；明确"入站谁能调" |
| **Cloud SQL** | `cloudsql.client`、实例级 IAM、代理连接 | 项目级 client 角色；用户密码/IAM 混用 | client 角色下沉到实例；统一走 IAM 认证 |
| **Cloud Storage** | bucket 级 IAM、Uniform Bucket-Level Access | 项目级 objectAdmin；匿名可读 | 全部下沉到 bucket；禁匿名；签名 URL 短期有效 |
| **BigQuery** | dataset/table ACL（遗留）、IAM | 项目级 dataOwner（可改 ACL/删表） | 统一到 IAM；dataViewer/dataEditor 分离；迁移遗留 ACL |
| **Pub/Sub** | topic/subscription 发布订阅权 | 项目级 publisher/subscriber；跨项目全开 | 下沉到 topic/subscription；跨项目按订阅逐条授权 |
| **Artifact Registry** | reader/writer | 项目级 writer（可覆盖镜像→供应链风险） | 下沉到 repository；**清理策略的删除由 AR Service Agent 执行**（见 [cleanup-policy-design.md](../../compute/artifact-registry/cleanup-policy-design.md)） |
| **Secret Manager** | secretAccessor / secretAdmin | 项目级 accessor（可读全部密文） | 下沉到具体 secret；分离"读"与"管理" |
| **Vertex AI** | `roles/aiplatform.user`、运行时 SA、BYOC | 平台角色过宽；训练作业 SA 权限大 | 拆 user/admin；BYOC 用专用 SA（见 [byoc-iam-cicd.md](../../compute/vertex-ai/byoc-iam-cicd.md)） |
| **LB / GLB / Ingress** | `roles/compute.networkUser`、IAP accessor、证书角色 | 网络用户角色给到业务 SA | 网络权与业务权分离；证书角色最小化 |
| **mTLS / Certificate Manager** | 证书私钥访问权 | 谁能读私钥=谁能冒充 | 私钥访问角色收窄到签发流水线 SA |
| **PSC / PSA** | producer/consumer 角色、endpoint 访问 | 跨项目 PSC 授权过宽 | 按 endpoint 逐条授权 |
| **Cloud Build** | build SA、`roles/cloudbuild.builds.builder`、源仓库读写 | build SA 权限大；能读源仓库全部 | build SA 专用 + 最小；源仓库按需读；产物库权限分离 |
| **Firestore** | database 级 IAM | 项目级 admin | 下沉到 database |
| **Cloud Armor** | 安全策略管理权 | 与业务部署权混用 | 安全策略变更权独立 |
| **Logging / Monitoring** | view/write 角色 | 日志里可能含密文，viewer 即泄密 | 日志项目独立；sink 权限分离；敏感日志单独桶 |
| **KMS / CMEK** | 加解密角色 | 项目级密钥角色 | 下沉到 key ring；区分 encrypter / decrypter |
| **DNS** | `roles/dns.admin` | 可改解析 | 收窄到 zone |
| **IAM / SA 自身** | `serviceAccountAdmin`、`orgPolicyAdmin`、`projectIamAdmin` | **能改 IAM 的人就是 root** | 严格双人审批 + 独立 SA + 全部审计 |
| **Service Agent** | `service-XXX@gcp-sa-*` | 在 Org 层被授宽角色 | 降回项目级；见 [service-agent.md](../service-account/service-agent.md) |

### 5.4 人与流程侧（常被忽略但很关键）

| # | 评估项 | 收敛方向 |
|:--|:--|:--|
| H1 | 人是否走**组**（Group）而不是个人账号 | 建组映射（团队/职能/环境），授权给组，人随组进出 |
| H2 | 是否有人拿着**长期高权**做日常运维 | 日常只读 + 按需临时提权（JIT / PAM），提权带审批与时限 |
| H3 | 是否有 **break-glass**（紧急账号） | 必须有、必须离线保管凭据、必须有使用告警与事后复核 |
| H4 | 离职/转岗流程是否触发权限回收 | 与 HR 事件联动；定期"主体存在性"扫描 |
| H5 | 外部供应商/合作方的访问 | 优先用临时身份 + 条件限制（时间/资源），而不是常驻用户 |

---

## 6. 收敛动作谱系（Levers）

| # | 动作 | 控制面 | 影响面 | 可回滚 | 备注 |
|:--|:--|:--|:--|:--|:--|
| L1 | 删除高危 binding（Owner/Editor/空转角色） | IAM | 立即 | 需重新授予 | 先确认无人依赖 |
| L2 | 角色降级（预定义 → 更小的预定义 / 自定义角色） | IAM | 立即 | 易 | 自定义角色需走创建流程 |
| L3 | 绑定下沉（Project → 资源级） | IAM | 立即 | 易 | 需先在资源级建好再删项目级 |
| L4 | **加 IAM Conditions**（时间/资源/来源/主体类型） | IAM | 立即 | 易 | ⚠️ Basic Roles 不支持 Conditions |
| L5 | 用**专用 SA** 替代共享 SA / 默认 SA | IAM + D | 需重建工作负载 | 中 | 灰度重建 |
| L6 | **Workload Identity** 替代 SA Key | D | 需改 Pod/工作负载 | 中 | 见 `sa/iam-based-authentication.md` |
| L7 | **SA 模拟 / 短期凭据** 替代 Key | D | 需改调用方 | 中 | 需调用方支持 |
| L8 | Org Policy：禁用 SA Key 创建/上传 | B | 项目/文件夹级 | 可（可改回） | 需先清零存量 |
| L9 | **Principal Access Boundary** | 边界 | 组织级 | 可 | Preview 特性，需验证覆盖 |
| L10 | VPC-SC Perimeter | 边界 | 数据面 | 中 | 影响面大，需排期 |
| L11 | 关闭公网 SSH / 启用 OS Login / IAP | D | 需运维改造 | 中 | 先验证 IAP 通路 |
| L12 | 限制 Metadata Server 访问 | D | 需应用配合 | 中 | |
| L13 | 审计日志强制开启 + 变更告警 | 观测 | 无 | — | **前置动作**，别省 |
| L14 | 策略即代码（Terraform）+ CI 门禁 | 治理 | 无 | — | 防回退的关键 |
| L15 | 定期 access review + 漂移检测 | 治理 | 无 | — | 防止半年后回弹 |

> **杠杆选择的顺序建议**：
> **L13（先有眼睛） → L1/L2/L4（减权） → L3（下沉） → L5/L6/L7（换机制） → L8/L9/L10（加边界） → L14/L15（防回退）**
> 顺序错位的典型失败：先删 Key 再上线 WI（服务直接挂）；先改 Org Policy 再清存量（创建操作被拒，交付阻塞）。

---

## 7. 落地路线图（分阶段、可回滚）

### Phase 0：盘点与基线（不改变任何权限）

| 动作 | 产出 |
|:--|:--|
| 导出项目 + 继承链 IAM policy、SA/Key 清单、审计日志覆盖确认 | 基线快照（进 Git/归档） |
| 跑出"角色使用情况"（90 天未用角色） | 可删候选清单 |
| 建信任图（谁 actAs 谁、WI 映射、跨项目授权） | 信任图 + 高危清单 |
| 标注每个工作负载 → SA → 角色 | 依赖映射表 |

**门禁**：基线完整 + 审计日志可用 + break-glass 账号可用。

### Phase 1：高危速降（低风险、高收益）

| 动作 | 验证 |
|:--|:--|
| 删除 Owner/Editor/Viewer 等 Basic Role | 无人报错；部署流水线正常 |
| 清理无人使用的角色绑定（90 天） | 业务无异常 |
| 清理个人账号直授 → 改授组 | 人员访问正常 |
| 清理孤儿绑定（主体已删除） | — |
| 收紧 `serviceAccountUser` 到指定 SA | 部署链路正常 |

**门禁**：连续观察期无 IAM 相关故障；审计日志无异常调用。

### Phase 2：结构性收敛（中风险，需重建/改造）

| 动作 | 验证 |
|:--|:--|
| GKE：节点 SA 专用化 + 角色最小化 + WI 全覆盖 | 集群滚动升级后工作负载正常；metadata 不可达 |
| GCE：实例专用 SA + 细粒度 scope + OS Login/IAP + 无公网 IP | 存量重建后业务正常 |
| 资源级绑定下沉（bucket/topic/dataset/secret/key） | 各消费方逐一验证 |
| 引入 IAM Conditions 替代部分宽授权 | 目标场景可用、非目标场景被拒 |
| 清理全部 SA Key（存量归零） | CI/运行时全部走 WI 或模拟 |

**门禁**：每个产品有独立的验证清单与回滚步骤；按产品分批，不混做。

### Phase 3：边界与自动化（长期）

| 动作 | 验证 |
|:--|:--|
| Org Policy 落地（禁用 SA Key 创建等） | 无人被阻断；新流程走 WI |
| PAB / VPC-SC（按需） | 越界访问被拒且业务正常 |
| IAM 策略进 Terraform + CI 漂移检测 | 手工改动被 PR 拦截 |
| 定期 access review + IAM 变更实时告警 | 越权变更能被发现并回滚 |

---

## 8. 防回退与持续治理（最容易被忽略的一节）

| # | 机制 | 说明 |
|:--|:--|:--|
| P1 | **策略即代码** | 项目 IAM 绑定用 Terraform（`google_project_iam_member` / `google_project_iam_binding`）声明；变更走 PR 评审 |
| P2 | **CI 门禁** | 检测"新增高危 binding / 新增 Basic Role / 新增 SA Key 创建 / 放宽条件" → 阻断或要求安全审批 |
| P3 | **漂移检测** | 线上实际 IAM policy 与期望状态 diff → 告警（防止有人绕过 Terraform 直改） |
| P4 | **变更审计告警** | 审计日志里 `SetIamPolicy` / `AddBinding` / `CreateServiceAccountKey` 实时告警，尤其非工作时段与非运维账号 |
| P5 | **异常使用检测** | 某 SA 在从未用过的项目/资源上被调用 → 告警 |
| P6 | **定期 access review** | 季度/半年：角色是否还需要？人员是否还在？ |
| P7 | **新资源默认策略** | 资源创建即带最小权限，而不是"先建再补权限" |
| P8 | **交付流程内置** | 上线检查项加入"权限已最小化、无长期 key" |

> 💡 **判断一个 IAM 治理是否真的成熟**：不看当前 policy 有多短，看**"一个工程师能不能在你不注意的情况下给自己加权限"**。
> 能，就是没收紧；不能，才算收紧。

---

## 9. 度量与看板（怎么证明有效）

| 类别 | 指标 | 目标方向 | 采集方式 |
|:--|:--|:--|:--|
| 主体 | 项目级 binding 数、Basic Role 数、个人账号绑定数 | ↓ | IAM policy 统计 |
| 主体 | 共享/默认 SA 的角色数 | ↓ | SA 绑定统计 |
| 角色 | Owner/Editor/Viewer 绑定数 | → 0 | policy 统计 |
| 角色 | 高危角色（`serviceAccountUser` 等）绑定数 | ↓ | policy 统计 + 角色白名单 |
| 作用域 | Project 级 binding 占比、资源级 binding 占比 | 资源级 ↑ | 资源 inventory |
| 机制 | user-managed SA Key 数、Key 平均存活天数 | → 0 | SA key 列表 |
| 机制 | 使用 WI 的工作负载占比 | → 100% | 集群/实例元数据 |
| 机制 | 公网 SSH 实例数 | → 0 | 实例 inventory |
| 效能 | IAM 变更导致的生产故障数 | → 0 | incident 复盘 |
| 效能 | 权限申请平均交付时长 | 观测（防止过度收紧） | 工单系统 |
| 效能 | 因缺权限产生的"临时提权"次数 | 观测 | 提权记录 |

> ⚠️ **不要只看"权限变少了"**。过度收紧的信号是：申请量暴涨、提权频次上升、有人开始用共享账号绕过流程——这些都要进看板。

---

## 10. 风险与反模式

| # | 反模式 / 风险 | 现象 | 后果 | 对策 |
|:--|:--|:--|:--|:--|
| X1 | **只删角色不查继承** | 项目里删了 Owner，Org 上还有 | 白干，还误判"已收紧" | 先 `get-ancestors` |
| X2 | **先断凭据后建通道** | 先删 SA Key，WI 还没上线 | 服务直接挂 | 通道先行、凭据后断 |
| X3 | **Org Policy 早于存量清理** | 先禁 Key 创建，存量 key 还在且没轮换 | 无收益或有阻断 | 存量归零 → 再启用 |
| X4 | **没有 break-glass** | 收紧后出事无人能救 | 小故障放大成大事故 | 离线保管的紧急账号 + 告警 |
| X5 | **凭据缓存未失效** | 改了权限，旧 token 仍可用 | 收敛"看起来没生效" | 等待传播 + 重启/清缓存；节点 SA 变更需重建节点 |
| X6 | **把部署权=管理权** | 部署 SA 带 projectIamAdmin | 一次 CI 泄密即沦陷 | 部署与授权分离 |
| X7 | **收紧到无法工作** | 权限申请全靠人肉 | 影子 IT、共享账号回潮 | 观察申请量与提权频次 |
| X8 | **共享 SA 继续复用** | 换机制不换身份 | 收敛无效 | 一工作负载一身份 |
| X9 | **只在 Project 层做，忽略组织层** | 策略与 Org 冲突 | 实际行为与预期不符 | 组织/文件夹/项目三层职责分离 |
| X10 | **忽略"资源级已收窄"** | 项目级撤了但资源级还留着 | 权限没降 | 绑定层级分布统计 |
| X11 | **收紧期间发布高峰** | 变更撞上发版 | 故障与变更混在一起 | 避开发布窗口 |
| X12 | **不记录基线** | 无法证明效果、无法回滚 | 反复震荡 | 基线快照强制化 |

---

## 11. 需要决策的开放问题

| # | 问题 | 影响 | 建议默认 |
|:--|:--|:--|:--|
| Q1 | Org 层是否会统一收口（Org Policy / 角色定义）？ | 决定项目层能做什么 | 推动 Org 层统一策略，项目层只做落地 |
| Q2 | 生产与非生产是否分层（Folder）？ | 决定保留期与角色差异 | 分层，prod 更严 |
| Q3 | 是否有统一的 SA 托管项目（central SA project）？ | 决定跨项目信任结构 | 有，且用 WI 而非 key |
| Q4 | 人类临时提权用什么机制？ | 决定日常权限基线 | 组 + JIT + 审批 |
| Q5 | 是否接受 PAB / VPC-SC 进入方案？ | 决定边界强度 | 分阶段，先 Org Policy |
| Q6 | 收紧的验收标准是什么（谁签字、什么指标） | 决定能否收尾 | 第 9 节的指标 + 零故障期 |
| Q7 | 各产品的 owner 是谁（收敛需要他们配合） | 决定能否推进 | 从 GKE/GCE 开始（重点） |
| Q8 | 审计日志的保留期与覆盖（DATA_READ/DATA_WRITE） | 决定能否做使用度分析 | 先补齐再动权限 |

---

## 12. 一页纸总览（拿去汇报）

```text
目标：让"谁能对什么做什么"从人治变成结构化、可验证、可回滚。

四个控制面（缺一不可）
  IAM        → 授什么（少而精）
  Org Policy → 不许用什么（禁能力）
  PAB/VPC-SC → 只能碰哪里（限边界）
  审计       → 发生了什么（可追溯）

四个象限（逐项评估）
  A 主体：多少个身份能进来？个人→组，共享→专用，删孤儿
  B 角色：能干什么？Basic→预定义，拆数据面
  C 作用域：干到多大？Project→Resource，先查继承
  D 机制：怎么被冒用？消灭 Key，收敛模拟，断公网管理通道

三个重点产品
  GKE：节点 SA / KSA→GSA 粒度 / RBAC 双平面 / metadata 面
  GCE：实例 SA / scope / OS Login+IAP / 无公网
  其他：按资源下沉，Cloud Run/SQL/Storage/BigQuery/PubSub/AR/SM/KMS 各有各的收口点

落地顺序
  先有眼睛（审计日志+基线）→ 减权（删/降级/条件）→ 下沉（资源级）
  → 换机制（WI/模拟，消灭 Key）→ 加边界（Org Policy/PAB）→ 防回退（IaC+CI+巡检）

验收
  一个人不能在你不注意的情况下给自己加权限
  且：Owner/Editor = 0，SA Key = 0，公网 SSH = 0，Project 级高危 binding = 0
```

---

## 13. 参考

* 官方：IAM overview / Roles & permissions / IAM Conditions / Service account impersonation / Workload Identity Federation / Principal Access Boundary / Org Policy constraints / Policy Intelligence / Security Command Center IAM findings
* 仓库内：[gcp/security/service-account/](../service-account/)（SA 与身份治理）、[gcp/compute/gke/](../../compute/gke/)（集群）、[gcp/compute/gce/](../../compute/gce/)（实例）、[gcp/network/psc/](../../network/psc/)（网络边界）、[gcp/compute/artifact-registry/cleanup-policy-design.md](../../compute/artifact-registry/cleanup-policy-design.md)（同类的"治理 + 可回滚"设计范式）
* 方法论参考：`~/gcp-introspection-research.md`（用 Cloud Asset Inventory 做项目全量资源导出的工具选型）
