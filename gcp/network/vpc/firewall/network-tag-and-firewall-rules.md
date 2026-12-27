# GCP VPC Firewall：多条规则共用同一个 network tag 时的行为解析

> **一句话结论**
> ★ GCP 的 network tag **不是**"指向某条防火墙规则的指针"，它只是一个**纯字符串标签**。
> 给 VM 打 tag 的效果是：**让这台 VM 成为所有"引用了这个 tag"的规则的候选目标**，
> 而不是"选中其中某一条规则"。真正决定放不放行的，是每条规则各自的
> **方向 + 优先级 + 源/目的条件 + 动作**。所以"两条规则用同一个 tag、各管各的 CIDR"能共存、能同时生效，
> 但它们对这台 VM 的**有效权限是叠加（并集）**，不是互斥选择。

---

## 0. 原始问题（保留原话）

> "假如说我在 GCP 工程里配置了两个 Firewall，它的规则名称可能不一样，比如一个叫
> `fw-example-vpc1-r2-a-e-all`、`fw-example-vpc1-r22-a-e-all`，
> 它们真正生成的 tag 的名字是一样的，比如说都叫 `tt-example-env-core-a-e-all`。
> 当然了，对于这两个规则来说，比如说第一个规则 R2 允许的目的地址，和第二个规则 R2 允许的目的地址是完全不一样的。
> 我发现的现实情况是，在我的这个 GCP Project 里面，这两个规则是同时可以并存的，虽然它的名字都长一样。
> 另一方面我理解，比如说我给一个 GCP Project 里面的 GCE 打这样一个 Tag，它同样还是能够工作的，
> 而且它能各自命中自己想要的这个规则。"

**用一句话翻译成机器版**：

```
1. 同一条 network tag 被多条 firewall rule 引用 → 合法，且不冲突
2. 给 VM 打 tag → 不是"绑定到某条规则"，而是"同时进入所有引用该 tag 的规则的候选集"
3. 之所以看起来"各自命中自己想要的规则" → 是因为区分它们的是**源/目的 CIDR 和优先级**，不是 tag
4. 真正的坑 → 有效权限是**并集**，多写一条同 tag 规则就会静默放大开口
```

> 本文所有名称均使用**通用占位符**（example-* / tt-example-*），不含任何真实环境标识。

---

## 1. 术语与占位符对照

| 概念 | 本文占位符 | 说明 |
|:---|:---|:---|
| 规则 A | fw-example-vpc1-r2-a-e-all | 与规则 B 同网络、同方向、同 tag，**目的/源 CIDR 不同** |
| 规则 B | fw-example-vpc1-r22-a-e-all | 同上 |
| 共享的 tag | tt-example-core-a-e-all | 两条规则各自的 targetTags（或 sourceTags）都写它 |
| VPC | example-vpc1 | 规则必须挂在同一个 network 下 |
| 主机 | vm-test | 被打了上述 tag 的 GCE 实例 |

---

## 2. Firewall Rule 的 5 个正交维度

一条 GCP VPC firewall rule 本质是下面 5 个维度的组合，**共同决定"这条规则管不管这个包"**：

| # | 维度 | 字段 | 作用 |
|:--:|:---|:---|:---|
| 1 | **方向** | direction | INGRESS / EGRESS，决定下面 source/destination 指的是谁 |
| 2 | **目标选择器** | targetTags / targetInstances / targetServiceAccounts | "这条规则作用在谁身上" |
| 3 | **流量条件** | ingress: sourceRanges / sourceTags；egress: destinationRanges | "什么样的包算命中" |
| 4 | **优先级** | priority（0–65535，**数字越小优先级越高**，默认 1000） | 多条都命中时谁说了算 |
| 5 | **动作** | action = ALLOW / DENY，以及 allowed / denied 端口协议 | 命中之后放行还是丢弃 |

**关键点**：targetTags 只是第 2 维。它**不携带**任何关于源/目的/优先级的信息。

```mermaid
flowchart LR
    P[一个网络包] --> D{方向?}
    D -->|INGRESS| S1[源侧条件: sourceRanges / sourceTags]
    D -->|EGRESS| S2[源侧: 本机 tag<br/>目的侧: destinationRanges]
    S1 --> T{目标侧条件<br/>targetTags 命中本机?}
    S2 --> T
    T -->|否| IMP[落到隐式规则<br/>ingress: deny / egress: allow]
    T -->|是| P1[按 priority 升序遍历候选规则]
    P1 --> M{端口协议匹配?}
    M -->|否| P1
    M -->|是| FIRST[第一条命中的规则决定<br/>ALLOW 放行 / DENY 丢弃]
```

---

## 3. 为什么两条规则可以共存？（三个"没有约束"）

GCP 对 firewall rule 有非常少的唯一性约束，这直接回答了"为什么能并存"：

| 约束对象 | GCP 的约束 | 后果 |
|:---|:---|:---|
| **规则名** | 仅在 **同一 network + 同一 direction** 内唯一 | 两条规则名字不同 → 天然可并存；同方向同名第二条会创建失败 |
| **tag 字符串** | **完全无约束**：不是资源对象，没有 owner、没有唯一性、没有 schema | 同一个 tag 被 N 条规则引用是**正常用法**，不报错、不告警 |
| **规则之间** | 不做互斥校验、不做"一个 tag 只能属于一条规则"的检查 | 控制台不会提示你"这个 tag 已被别的规则用了" |

**所以"名字长得一样"这件事根本不重要**：
fw-...-r2-... 和 fw-...-r22-... 是两条**独立**的规则对象；
它们只是恰好在 targetTags 里写了同一个字符串。

> 对比理解：**AWS Security Group** 里 tag 是"规则引用的一种 selector"，但 SG 本身是有独立 ID 的资源，
> 引用的是 sg-id 的有界集合；**K8s NetworkPolicy** 里 labelSelector 也是纯标签，
> 多个 policy 命中同一个 Pod 时**同样会叠加**（allow 取并集，deny 也取并集）。
> GCP 的语义更接近 K8s：**标签只是选择器，规则之间彼此独立评估**。

---

## 4. 匹配的完整语义（一台被打 tag 的 VM 到底经历了什么）

设 vm-test 被打上 tt-example-core-a-e-all，它在 example-vpc1 里。

### 4.1 步骤拆解

1. **确定候选规则集**
   在 example-vpc1 中，取所有满足以下条件的规则：
   - direction 与当前流量方向一致；
   - targetTags 中**包含** tt-example-core-a-e-all（字符串相等即可，不需要额外声明 tag 从哪来）；
   - （若规则同时写 targetInstances，则该规则只作用于那些实例——**tag 与 instance 是"且"的关系**，不是"或"）

2. **逐条求交集**
   对候选集中的每条规则，再判断"这个具体的包"是否满足它的**流量条件**：
   - INGRESS：包的源 IP 属于 sourceRanges，**或** 源实例带 sourceTags 中的 tag（**或**关系）；
   - EGRESS：包的目的 IP 属于 destinationRanges。

3. **排序**
   候选中**流量条件也满足**的规则，按 priority **升序**（数字小 = 优先级高）排列。

4. **裁决**
   - 同一优先级多条同时命中：**ingress 下 DENY 优先于 ALLOW；egress 下 ALLOW 优先于 DENY**（以官方文档为准）；
   - 单条规则内若同时配了 allowed 和 denied，denied 优先；
   - 一条都不命中 → 落到**隐式规则**（见 §5）。

### 4.2 代入本例

假设规则 A（r2）是 EGRESS、目的是 10.10.1.0/24；规则 B（r22）是 EGRESS、目的是 10.20.1.0/24：

| 打 tag 前 | 打 tag 后 |
|:---|:---|
| vm-test 不带该 tag → 两条规则的 target 选择器都不命中 → 不是候选 → 行为完全由"其它规则 + 隐式规则"决定 | vm-test 带该 tag → **两条规则同时成为候选** |
| 发往 10.10.1.0/24：取决于其它规则 / 隐式规则 | 发往 10.10.1.0/24：命中 A（A 的 destinationRanges 匹配）→ 走 A 的动作/优先级 |
| 发往 10.20.1.0/24：同上 | 发往 10.20.1.0/24：命中 B → 走 B 的动作/优先级 |
| — | 发往 10.99.0.0/24（两个 CIDR 都不在）：两条都不命中流量条件 → 落到隐式规则 |

> **这里就是用户直觉的落点**：
> "它能各自命中自己想要的规则"——对，但**原因不是 tag 选中了规则**，
> 而是"tag 让两条规则都参与了评估，而区分它们的是 destination CIDR（以及优先级）"。

---

## 5. "默认 deny all" 的真相：ingress 与 egress 不对称

原始描述："默认 GCE instance 所有规则都是 deny all，包括 ingress 和 egress"。**这里必须纠正**：

| 方向 | GCP 的**隐式规则**（无需创建，天然存在） | 优先级 |
|:---|:---|:---|
| **INGRESS** | **deny all**（入站默认全禁） | 65535 |
| **EGRESS** | **allow all**（出站默认全放） | 65535 |

也就是说：

- **ingress 默认拒绝** → 打 tag 后能通，是因为**某条 ALLOW 规则命中了**，属于"显式放行"。
- **egress 默认放行** → 如果你的环境里 egress 被挡了，那**一定存在显式的 deny 规则**
  （常见于"安全基线"模板：priority 1000 deny egress all 或 65534），
  或者存在 **hierarchical firewall policy**（组织/文件夹级）里的 deny，
  或者根本不是 firewall 拦的（路由缺失、无 NAT、Private Google Access 未开、组织策略限制等）。

**这个纠正很重要**，因为它决定了"打 tag 后为什么通了"的归因方向：

| 现象 | 真正原因 |
|:---|:---|
| ingress 打 tag 后通 | 命中了某条 ALLOW 规则（tag 只是让这条规则成为候选） |
| egress 打 tag 后通 | 可能只是**恢复了隐式 allow**，跟 tag 无关 —— 去掉 tag 再测一次即可区分 |
| egress 打 tag 后**不通** | 有更高优先级的显式 DENY 压住了 ALLOW，或流量根本没到 firewall 层 |

### 5.1 优先级如何决定"打 tag 到底有没有用"

典型"默认拒绝 + 按需放行"的模板：

```
priority 65534  DENY  ingress all            # 基线拒绝
priority 900    ALLOW  ingress tcp:443 from 10.10.0.0/16  targetTags=tt-example-core-a-e-all
```

- ALLOW 的 priority（900）**小于** DENY 的（65534）→ ALLOW 优先级更高 → 打 tag 后命中 ALLOW → 放行。✅
- 如果把 ALLOW 写成 priority **65535** 或更大（优先级更低）→ DENY 先裁决 → **打 tag 也没用**。❌
- 如果基线 DENY 写的是 sourceRanges=0.0.0.0/0 且优先级更低 → 同上。

> **排查口诀**：tag 打对了但不通 → **先看 priority，再看 CIDR 交集，最后才怀疑 tag 没生效。**

---

## 6. "有效权限 = 叠加（并集）"——这才是真正的坑

由于第 4 节的评估是"逐条独立评估"，当多条规则都引用同一个 tag 时：

> **这台 VM 的实际可达范围 = 所有命中该 VM 的规则的允许集合之并集**，
> 再被**更高优先级的 DENY** 减去。**不存在"这条规则覆盖了那条规则"的互斥语义。**

具体到你这个场景：

- 打 tag 之前：VM 与这两条规则**无关**。
- 打 tag 之后：VM 同时获得 **规则 A 的目的网段可达性** 和 **规则 B 的目的网段可达性**。
- 如果再有人加一条同样引用该 tag、但 destination 更宽的规则（或 priority 更高的 ALLOW），
  **VM 的开口会静默变大**，而 VM 侧没有任何改动。

### 6.1 三种"看起来一样、实际不同"的组合

| 组合 | 行为 | 风险 |
|:---|:---|:---|
| 同 tag、不同 CIDR、**都是 ALLOW** | 允许范围 = 两个 CIDR 的**并集** | 中：新增规则会静默扩权 |
| 同 tag、一个 ALLOW 一个 DENY、**优先级不同** | 高优先级 DENY 覆盖低优先级 ALLOW（同一交集部分） | 高：很容易被误配优先级导致放行/拒绝翻转 |
| 同 tag、**完全相同 CIDR**、一个 ALLOW 一个 DENY、同优先级 | ingress 下 DENY 赢 | 高：必须显式规划优先级，不能依赖默认值 |

### 6.2 同一份 tag 被"不同位置的规则"引用时的语义

同一个 tag 字符串可以**同时**出现在不同规则的不同位置，语义各不相同，互不冲突：

| 出现位置 | 含义 | 例子 |
|:---|:---|:---|
| 规则的 targetTags | "这条规则作用于带此 tag 的 VM" | 规则 A/B 的 target |
| 规则的 sourceTags | "只有带此 tag 的实例发来的包才算命中" | "允许 tt-example-core-a-e-all 访问 tt-example-api" |
| 规则的 targetServiceAccounts | 用 SA 代替 tag 做身份绑定 | 更强的目标选择器 |

**"带同一个 tag 的 A 实例访问带同一个 tag 的 B 实例"** 这类自引用场景，
实际会同时触发 **ingress 侧**（B 的 ingress 规则用 sourceTags 匹配 A）和
**egress 侧**（A 的 egress 规则用 targetTags 匹配 A）两套评估——两套都要放行才通。

---

## 7. 常见误区清单

| # | 误区 | 事实 |
|:--:|:---|:---|
| 1 | "防火墙规则会**创建** tag" | 不会。Firewall rule 只是**引用** tag；tag 必须由 gcloud compute instances create/update --tags、instance template、或 GKE 节点池显式打上 |
| 2 | "同一个 tag 只能配一条规则" | 无此限制，多条规则引用同一 tag 是正常且常见 |
| 3 | "同名规则会互相覆盖" | 规则名只在 **同 network + 同 direction** 内唯一；同方向同名 → 第二条创建失败（报错），不会覆盖 |
| 4 | "tag 决定了流量走哪条规则" | tag 只决定"是否成为候选"；裁决靠 priority + 端口 + 源/目的条件 |
| 5 | "打 tag 就等于放通" | tag 只让 ALLOW 规则有机会命中；还要看 priority 与 CIDR 交集 |
| 6 | "GCP 默认 egress 也 deny" | **ingress deny、egress allow**，两者不对称 |
| 7 | "同一 tag 在不同项目/网络间通用" | tag 是**实例级元数据**，跨 Shared VPC 依然有效（规则在 host project，实例在 service project 也能按 tag 命中）；但规则本身只作用于自己所在 network |
| 8 | "改完 tag 立刻生效" | 有传播延迟（通常数秒，极端情况更久）；规则变更同理。测试前建议等待并复测 |

---

## 8. 验证方法（把"猜"变成"看"）

### 8.1 找出所有引用该 tag 的规则（最关键的一条）

```bash
# 方式 A：gcloud filter（repeated field，任意元素匹配即可）
gcloud compute firewall-rules list \
  --project=example-project \
  --filter="targetTags:tt-example-core-a-e-all"

# 方式 B：同时看 sourceTags 侧
gcloud compute firewall-rules list \
  --project=example-project \
  --filter="sourceTags:tt-example-core-a-e-all"

# 方式 C：jq 全量扫描（最可靠，不受 filter 语法影响）
gcloud compute firewall-rules list --project=example-project --format=json | \
jq -r '.[] | select(((.targetTags // []) + (.sourceTags // [])) | index("tt-example-core-a-e-all")) |
       [.name, .direction, (.priority|tostring), (.network|tostring), (.disabled|tostring)] | @tsv'
```

> 输出多于 1 行，就说明这个 tag **正在被多条规则共享**——回到 §6 评估有效权限并集。

### 8.2 看某台实例的"生效规则"（GCP 官方提供）

```bash
gcloud compute instances network-interfaces get-effective-firewall-rules vm-test \
  --network=example-vpc1 --project=example-project
```

该命令会列出对该实例 NIC 实际生效的规则（已按方向/优先级组织），
是排查"到底哪条规则在管我"的**首选**。

### 8.3 确认 tag 真的打上了

```bash
gcloud compute instances describe vm-test \
  --project=example-project --format="value(tags.items)"

# MIG 场景
gcloud compute instance-groups managed list-instances mig-example --project=example-project
```

### 8.4 逐条规则详情

```bash
gcloud compute firewall-rules describe fw-example-vpc1-r2-a-e-all  --project=example-project
gcloud compute firewall-rules describe fw-example-vpc1-r22-a-e-all --project=example-project
```

关注 priority、disabled、sourceRanges/destinationRanges、allowed/denied。

### 8.5 打开防火墙日志（确认是"被丢"还是"根本没到"）

```bash
gcloud compute firewall-rules update fw-example-vpc1-r2-a-e-all \
  --enable-logging --project=example-project
```

```bash
gcloud logging read \
  'resource.type="gce_subnetwork" AND logName="projects/example-project/logs/compute.googleapis.com%2Ffirewall"' \
  --project=example-project --limit=50 --format=table
```

常见判读：

| 日志特征 | 含义 |
|:---|:---|
| 有 discarded_by 且 firewall_rule_name = 某条规则 | 被那条规则丢弃（去看它的 priority 和 denied 列表） |
| 完全没有 firewall 日志 | 包没到 firewall 层 → 查路由 / VPC peering / PSC / NAT / 源实例自身 firewall |
| connection.src_ip 不是你以为的源 IP | 流量经过了 SNAT（PSC NAT、NAT 网关、LB 代理）——源 CIDR 判断要按**落地 IP** |

> **坑提醒**：日志里的源 IP 可能是 SNAT 后的地址。规则里写 CIDR 时必须写**流量真正到达目的 VM 时的源 IP**。

---

## 9. 可复现实验（30 分钟把上面的结论跑出来）

### 9.1 准备

```bash
export PROJECT=example-project
export NETWORK=example-vpc1
export TAG=tt-example-core-a-e-all
gcloud config set project "$PROJECT"
```

### 9.2 造两条"同 tag、不同目的 CIDR"的规则

```bash
# 规则 A：允许去 10.10.1.0/24，优先级更高
gcloud compute firewall-rules create fw-example-vpc1-r2-a-e-all \
  --network="$NETWORK" --direction=EGRESS --action=ALLOW --priority=900 \
  --target-tags="$TAG" --destination-ranges=10.10.1.0/24 --allow=tcp:443 \
  --description="egress to region-A subnet" --project="$PROJECT"

# 规则 B：允许去 10.20.1.0/24，优先级更低
gcloud compute firewall-rules create fw-example-vpc1-r22-a-e-all \
  --network="$NETWORK" --direction=EGRESS --action=ALLOW --priority=901 \
  --target-tags="$TAG" --destination-ranges=10.20.1.0/24 --allow=tcp:443 \
  --description="egress to region-B subnet" --project="$PROJECT"
```

> 注意 EGRESS 规则里：--target-tags 指的是**发起方**（带 tag 的这台 VM），
> --destination-ranges 才是"允许去的地址"。这正是 §2 维度 1/2/3 的体现。

### 9.3 五组对比测试

| 测试 | 操作 | 期望 | 证明的结论 |
|:--:|:---|:---|:---|
| T1 | 实例**不带** tag，去 10.10.1.0/24 | 被拒（或走隐式规则） | tag 未命中 → 规则不成为候选 |
| T2 | 实例**带** tag，去 10.10.1.0/24 | 通 | tag 命中 → 规则 A 成为候选，且流量条件满足 |
| T3 | 实例**带** tag，去 10.20.1.0/24 | 通 | **同一条 tag 同时让规则 B 生效**——证明 tag 不是"选一条规则" |
| T4 | 实例**带** tag，去 10.99.0.0/24 | 被拒 | 两条规则的 CIDR 都不覆盖 → 落到隐式规则 |
| T5 | 再加一条同 tag、--destination-ranges=0.0.0.0/0 的规则，重跑 T4 | 变通 | **有效权限是并集**，新增同 tag 规则会静默放大开口 |

T5 是最关键的一个实验：**它把"并集"从理论变成可观测事实**。

### 9.4 用 effective-firewall-rules 交叉验证

```bash
gcloud compute instances network-interfaces get-effective-firewall-rules vm-test \
  --network="$NETWORK" --project="$PROJECT"
```

观察输出中是否**同时**出现两条规则、priority 分别是多少。

---

## 10. Terraform 对照写法

```hcl
locals {
  tag = "tt-example-core-a-e-all"
}

# 规则 A：去 A 网段
resource "google_compute_firewall" "fw_example_r2_a_e_all" {
  name      = "fw-example-vpc1-r2-a-e-all"
  network   = "example-vpc1"
  direction = "EGRESS"
  priority  = 900
  target_tags = [local.tag]

  destination_ranges = ["10.10.1.0/24"]
  allow { protocol = "tcp" ports = ["443"] }
}

# 规则 B：去 B 网段（共用同一个 tag，priority 拉开）
resource "google_compute_firewall" "fw_example_r22_a_e_all" {
  name      = "fw-example-vpc1-r22-a-e-all"
  network   = "example-vpc1"
  direction = "EGRESS"
  priority  = 901
  target_tags = [local.tag]

  destination_ranges = ["10.20.1.0/24"]
  allow { protocol = "tcp" ports = ["443"] }
}

# VM 侧：显式打 tag（注意：firewall 不会替你创建 tag）
resource "google_compute_instance" "vm_test" {
  name         = "vm-test"
  machine_type = "e2-medium"
  zone         = "example-zone-a"
  tags         = [local.tag]
  network_interface { network = "example-vpc1" }
  boot_disk { initialize_params { image = "debian-cloud/debian-12" } }
}
```

**Terraform 侧的注意点**：

- google_compute_firewall 的 target_tags 只是一组字符串，**不会**在 VM 上自动创建 tag；
  tag 缺失时 Terraform 不会报错，只会"规则存在但永不命中"——**这是最常见的静默失效**。
- priority 一定要**显式**写，不要依赖默认 1000；
  同一条 tag 下的多条规则若都用默认 1000，命中行为会退化成"同优先级 deny 优先"的隐性规则。
- 用 for_each 统一管理同 tag 的规则集合，比复制粘贴多段 resource 更安全。

---

## 11. 设计建议（把"能跑"升级成"可维护"）

### 11.1 Tag 命名规范

| 建议 | 理由 |
|:---|:---|
| tag 表达**角色/身份**，不表达**规则 ID** | 例如 role-example-core-api；把规则 ID 编进 tag 名（如 r2/r22）会诱导人以为 tag 与规则一一对应 |
| 一条 tag 只允许**一种语义**（要么永远当 target，要么永远当 source） | 避免 §6.2 的自引用歧义 |
| 共享 tag 的多条规则，**名称前缀统一**（如 fw-example-vpc1-r2-*） | 便于 gcloud compute firewall-rules list 一眼归类 |
| 用**层级前缀**表达环境/网络边界 | 防止跨网络误引用 |

### 11.2 优先级分层模板

```
100–499    业务专用 ALLOW（带 targetTags，粒度最细）
500–999    通用 ALLOW（按服务账号 / 大网段）
1000       保留（避免与默认 1000 混淆）
60000–65534  基线 DENY（显式 deny-all ingress / egress）
65535      隐式规则（不可占用）
```

这样"打 tag 是否生效"就变成一条可预测的规则：**ALLOW 的 priority 必须 < 基线 DENY 的 priority**。

### 11.3 更强的目标选择器

如果 tag 被多条规则共享导致"说不清到底谁在管"，优先考虑：

1. **targetServiceAccounts** —— 用 SA 代替 tag 做目标绑定，身份更明确、可审计（与 IAM 视角对齐）；
2. **Hierarchical firewall policy**（组织/文件夹级）—— 集中定义基线 deny，项目级只写例外；
3. **VPC firewall policy** —— 把规则从"实例级网络资源"升级为"策略资源"，便于 dry-run 与批量审查。

### 11.4 变更前后的自检清单

- [ ] gcloud compute firewall-rules list --filter="targetTags:<TAG>" —— 这个 tag 被几条规则引用？
- [ ] 每条的 priority 是否显式且互不相同？
- [ ] 是否有"基线 deny"规则？它的 priority 数值是多少？
- [ ] 该 tag 在**其它 network** 里是否也被引用？（规则只在同 network 生效，但心智上容易混淆）
- [ ] 该 tag 是否被 GKE 节点池/instance template 复用？（GKE 会自己管理 gke-* tag 和大量 firewall rule）
- [ ] 变更后是否留出**传播延迟**再复测？
- [ ] 审计日志是否覆盖了这两条规则（firewall log）？

---

## 12. 与其它云/平台的语义对照

| 平台 | 标签/选择器语义 | 多规则命中同一目标时 |
|:---|:---|:---|
| **GCP VPC firewall rules** | network tag 纯字符串，无所有权、无唯一性 | **独立评估 + 优先级裁决**；有效允许集 = 并集，再被高优先级 deny 减去 |
| **GCP Hierarchical firewall policy** | 同样是标签选择器 | 组织 > 文件夹 > 项目 逐级评估，deny 优先 |
| **AWS Security Group** | tag 用于**引用 SG**（有界 ID 集合） | 被多个 SG 引用时，SG 之间是**并集**（allow 并集、deny 并集） |
| **K8s NetworkPolicy** | labelSelector 纯标签 | 命中同一 Pod 的多个 policy **叠加**（allow 并集 / deny 并集） |
| **GKE NetworkPolicy** | podSelector + namespaceSelector | 同上，叠加 |

> 共同规律：**凡是基于标签/选择器的策略系统，多条策略命中同一主体时都是"叠加"而非"互斥"。**
> 差别只在"标签是否是有 ID 的资源"和"同优先级如何裁决"。

---

## 13. 排查速查卡（贴到工位）

```
打 tag 后不通，按顺序查：
 1) tag 打上了吗？          gcloud compute instances describe ... --format="value(tags.items)"
 2) 规则引用的是这个 tag 吗？gcloud compute firewall-rules list --filter="targetTags:<TAG>"
 3) 规则在这台 VM 的 network 里吗？（规则只在同 network 生效）
 4) 优先级够高吗？          ALLOW.priority < 基线DENY.priority ?
 5) CIDR 交集对吗？         注意 SNAT 后的真实源 IP
 6) 端口协议对吗？          allowed: tcp:443 vs tcp:22
 7) 规则 disabled 吗？      gcloud compute firewall-rules describe
 8) 生效规则全景            gcloud compute instances network-interfaces get-effective-firewall-rules
 9) 包到底到没到 firewall？  firewall log 有没有记录
10) 再往上游查             路由 / peering / PSC / NAT / 源侧自身 firewall
```

---

## 14. 参考文档

- Firewall rules 总览与规则评估：<https://cloud.google.com/vpc/docs/firewall-rules>
- 网络标签（network tags）与防火墙：<https://cloud.google.com/vpc/docs/using-firewall-rules>
- Firewalls API（targetTags / sourceTags / priority 字段定义）：<https://cloud.google.com/compute/docs/reference/rest/v1/firewalls>
- 层级防火墙策略：<https://cloud.google.com/vpc/docs/firewall-policies>
- Firewall Rules Insights（识别未使用/冗余规则）：<https://cloud.google.com/network-intelligence-center/docs/firewall-rules-insights>
- Terraform google_compute_firewall：<https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall>

---

## 15. 最终回答（直接回答原始问题）

> **Q1：两个规则名字不一样、tag 名字一样，为什么能并存？**
> A：因为 GCP 只要求 **规则名在同 network + 同 direction 内唯一**；
> network tag 只是一个**没有任何约束的字符串**，不是资源对象。
> 同一个 tag 被多条规则引用是设计允许的正常用法，不冲突、不报错。

> **Q2：给 GCE 打这个 tag，为什么它"能工作"？**
> A：打 tag **不会**"打开"任何东西，它只是让这台 VM 成为**所有引用该 tag 的规则**的候选目标。
> 能通是因为某条 ALLOW 规则的**流量条件（源/目的 CIDR）+ 优先级 + 端口**都满足了。
> （补充纠正：GCP 隐式规则是 **ingress deny / egress allow**，
> 如果你看到 egress 也被禁，那条 deny 一定是显式创建的，其优先级可能正压着你的 ALLOW。）

> **Q3：为什么它能"各自命中自己想要的规则"？**
> A：它其实**同时命中了两条规则**（都在候选集里）。
> 之所以表现上"各管各的"，是因为两条规则的 **destination CIDR 不同**，
> 一个具体的包只会满足其中一条的流量条件。
> **tag 从来没有"选中"某条规则**——它是"同时进入所有相关规则的候选集"的准入条件。

> **Q4：这个设计有什么风险？**
> A：有效权限是**并集**。后续任何人新增一条引用同一 tag 的规则，
> 都会**静默放大**这台 VM 的可达范围，而 VM 侧毫无改动。
> 缓解手段：显式规划 priority 分层、优先用 targetServiceAccounts、
> 把基线 deny 显式化并锁在低优先级（数字大）、
> 变更前用 --filter="targetTags:<TAG>" 审计全部引用方、
> 并用 get-effective-firewall-rules 做交叉验证。
