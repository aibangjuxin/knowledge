# GCP Cloud NAT 出口白名单（Egress Allow-list）

> **主题**：让"无外部 IP 的实例"（经 Cloud NAT 出网）**只能访问白名单内的目标**，并可审计。
> **本文依据**（2026-12 抓取的官方文档，已逐条核对）：
> - Cloud NAT rules 总览：<https://docs.cloud.google.com/nat/docs/nat-rules-overview>
> - 使用 NAT rules：<https://docs.cloud.google.com/nat/docs/using-nat-rules>
> - NAT 与其它产品的交互：<https://docs.cloud.google.com/nat/docs/nat-product-interactions>
> - NAT 日志与监控：<https://docs.cloud.google.com/nat/docs/monitoring>
> - Cloud NGFW 网络防火墙策略：<https://docs.cloud.google.com/firewall/docs/network-firewall-policies>、<https://docs.cloud.google.com/firewall/docs/use-network-firewall-policies>
> - 防火墙规则评估顺序：<https://docs.cloud.google.com/firewall/docs/firewall-policies-rule-eval-order>
> - Private Google Access：<https://docs.cloud.google.com/vpc/docs/private-google-access>
>
> **本地 CLI 版本**：`gcloud 526.0.1 (2025.06)`。官方文档已更新到 2026-12，
> 因此部分**新参数**（如 `--source-nat-drain-ips`）在本地 CLI 里还没有（见 §13）。

---

## 0. 30 秒结论

```text
1. Cloud NAT 自身没有"目的 ACL 开关"，但 **Cloud NAT rules** 就是原生的"按目的地址处理"的机制：
   Public NAT 规则用 CEL 匹配 destination.ip（source.ip），命中即用该规则指定的出口 IP 做 SNAT。
2. 关键区别：**规则 = 选哪条路（哪个出口 IP），不等于拒绝**。
   未命中任何自定义规则的流量 → 落到 **默认规则（priority 65001，match 0.0.0.0/0）**。
   想让"白名单外 = 丢弃"，有两条路：
   a) 让默认规则 **Active IP 为空**（官方原文：Active 为空的规则，命中它的**新连接被丢弃**）；
   b) 更稳妥：在 **实例侧出口 VPC firewall** 上做白名单（ALLOW + 基线 DENY），
      被丢的包根本到不了 NAT 网关。
3. Public NAT rules 有前提：**NAT IP 分配方式必须是 MANUAL_ONLY**（手动指定外部 IP），
   且 **与 endpoint-independent mapping (EIM) 互斥**。
4. 官方给出的"落地路由"警告（最容易被忽略的一条）：
   **Public NAT 网关只能使用 next hop 为默认互联网网关的路由**。
   把 0.0.0.0/0 指向自建防火墙/代理 VM 的 next hop → 这些流量不再走 Public NAT，
   依赖 Public NAT 的那部分链路会断。
5. **Private Google Access**：Public NAT 网关**从不对**发往 Google API 外部 IP 的流量做 NAT。
   → 白名单必须显式放行 Google API 网段，否则 GCS/GKE API 等大面积失败。
6. FQDN 级白名单：Cloud NGFW 网络防火墙策略的 egress 规则支持 `--dest-fqdns`，
   是 GCP 原生的域名级出口白名单（详见 §5）。
```

---

## 1. 先分清三种"白名单"

| 类型 | 语义 | 原生支持 | 手段 |
|:---|:---|:---:|:---|
| **源白名单** | 哪些 VM / 哪些子网网段**可以使用 NAT** | ✅ 直接支持 | `--nat-custom-subnet-ip-ranges`、`--nat-primary-subnet-ip-ranges` |
| **目的白名单** | 只能访问**哪些目标地址** | ✅ **Cloud NAT rules（destination-based）** | §3；严格拒绝需配合 §4 |
| **出口 IP 白名单** | 对外暴露的是哪几个**固定出口 IP** | ✅ 静态 IP + 规则绑定 | `--nat-external-ip-pool`（默认规则）、`--source-nat-active-ips`（自定义规则） |

> 本文重点是**目的白名单**。

---

## 2. 能力矩阵

| 方案 | 强制点 | 粒度 | FQDN | 审计日志 | 运维成本 | 官方状态 |
|:---|:---|:---|:---:|:---:|:---:|:---|
| **A. Cloud NAT rules（destination-based）** | NAT 网关内部 | IPv4 CIDR / 单 IP | ❌ | NAT 连接日志 | 低 | Public NAT：GA（compute/v1）；Private NAT：Preview |
| **B. 出口 VPC firewall 规则** | 实例网卡 | CIDR / 端口 | ❌ | VPC Flow Logs | 最低 | GA |
| **C. Cloud NGFW 网络防火墙策略** | Google 托管防火墙 / L7 代理 | CIDR + **FQDN** + 地理位置 | ✅ | 策略规则日志 | 中 | GA |
| **D. 自建防火墙设备 hairpin** | 自建设备 | CIDR + FQDN + 应用 | ✅ | 设备日志 | 高 | ⚠️ 与 Public NAT 路由冲突（§6） |
| **E. 显式代理（Squid）** | 代理 Pod / VM | FQDN + 域名正则 | ✅ | 代理 access log | 中 | 自建（本仓库已有落地文档） |
| **F. Private NAT + NCC hub** | Private NAT | 目的网段 + next hop | ❌ | NAT 日志 | 中 | Preview |

---

## 3. 方案 A：Cloud NAT rules（原生"按目的"机制）

### 3.1 官方模型

> 一条 NAT rule = **匹配条件 + 动作**。包命中条件 → Cloud NAT 应用该动作。
> Public NAT 与 Private NAT 都支持按**源**或**目的** IPv4 匹配，但**一条规则只能匹配源或目的之一**。

| 特性 | Public NAT | Private NAT |
|:---|:---|:---|
| 规则类型 | source-based / destination-based | source-based / destination-based / next-hop-only |
| 单规则内的组合 | 只源 **或** 只目的 | 只源 **或** 只目的（必须与 next hop 组合） |
| IP 版本 | **仅 IPv4** | 仅 IPv4 |
| 目的 | Internet | 私有网络（NCC hub / 混合网络） |
| 未命中任何自定义规则 | 走**默认规则**或丢弃 | **绕过 NAT**（用原源 IP）或丢弃 |

### 3.2 通用规格（官方原文要点）

| # | 规格 |
|:---:|:---|
| 1 | 规则 priority 唯一，取值 **0（最高）～ 65000（最低）**；**先命中先用**（按 priority 从高到低） |
| 2 | **默认规则 = priority 65001**，match 范围 `0.0.0.0/0`；**不能**自定义一条 `0.0.0.0/0` 的规则 |
| 3 | 一条规则**必须有非空 Active 或非空 Drain IP**；**Active 为空时，命中该规则的新连接被丢弃** |
| 4 | NAT rules **仅在 NAT IP 分配方式为 MANUAL_ONLY 时可用** |
| 5 | 同一条规则内所有 IP **必须同一 tier**（不能 Premium/Standard 混用，默认规则也算） |
| 6 | 跨规则的 match 网段**不得重叠**；同一包最多命中一条规则（源规则与目的规则同时命中 → 取 priority 更高的） |
| 7 | 跨规则的 **NAT IP 地址不得重叠** |
| 8 | **NAT rules 与 EIM（endpoint-independent mapping）互斥**：有规则的网关不能开 EIM，反之亦然 |
| 9 | **端口按规则独立计算**：每条规则都要独立满足 `minPortsPerVm`；可用 `minExtraIpsNeeded` 字段看还差几个 IP |
| 10 | **默认规则不处理 forwarded 流量**（开了 IP forwarding 的 VM）；forwarded 包必须命中 source-based 规则，否则丢弃 |

### 3.3 严格白名单怎么做（两种口径）

**口径 1（推荐，稳）：出口 firewall 兜底 + rules 分流**

```text
实例 ──▶ [出口 VPC firewall: ALLOW 白名单 CIDR / DENY 0.0.0.0/0]  ← 白名单外的包在这里死
   └──▶ [Cloud NAT rules: destination-based，决定用哪个出口 IP]
```

白名单外的包在 firewall 就被丢，**不会出现在 NAT 日志里**（排障时要同时看 Flow Logs）。

**口径 2（纯 NAT）：让默认规则没有 Active IP**

```yaml
rules:
- ruleNumber: 100        # destination-based：白名单目标 → 专用出口 IP
  match: inIpRange(destination.ip, '198.51.100.0/24')
  action:
    sourceNatActiveIps: [/projects/PROJECT/regions/REGION/addresses/nat-ip-allowlist]
# 默认规则（65001）：Active 为空 → 未命中白名单的新连接被丢弃
```

> 【待实测】默认规则的 Active IP 是否可被清空（`gcloud compute routers nats update --nat-external-ip-pool=` 的行为）、
> 以及清空后是否真的丢弃而非回落。官方文档描述了"Active 为空 → 丢弃"的语义，但没给默认规则清空的操作示例。

### 3.4 命令（官方文档原文形式）

```bash
REGION=us-central1
ROUTER=example-router
NAT=example-nat

# 1) 预留 regional 外部 IP（NAT rules 要求 MANUAL_ONLY）
gcloud compute addresses create nat-ip-allowlist \
  --region=$REGION --network=example-network --addresses=203.0.113.10

# 2) 建网关（带默认规则 IP + 规则文件）
gcloud compute routers nats create $NAT \
  --router=$ROUTER --region=$REGION \
  --nat-external-ip-pool=nat-ip-default \
  --nat-all-subnet-ip-ranges \
  --rules=./nat-rules.yaml

# 3) 往已有网关上加规则
gcloud compute routers nats rules create 100 \
  --router=$ROUTER --region=$REGION --nat=$NAT \
  --match='inIpRange(destination.ip, "198.51.100.0/24")' \
  --source-nat-active-ips=nat-ip-allowlist

# 单 IP 精确匹配
gcloud compute routers nats rules create 200 \
  --router=$ROUTER --region=$REGION --nat=$NAT \
  --match='destination.ip == "198.51.100.20"' \
  --source-nat-active-ips=nat-ip-allowlist

# 4) 更新（含 Drain：停新连接、保留老连接）
gcloud compute routers nats rules update 100 \
  --router=$ROUTER --region=$REGION --nat=$NAT \
  --match='inIpRange(destination.ip, "198.51.100.0/24")' \
  --source-nat-active-ips=nat-ip-allowlist \
  --source-nat-drain-ips=nat-ip-old        # 新参数，需新版 gcloud

# 5) 查看
gcloud compute routers nats rules list --router=$ROUTER --region=$REGION --nat=$NAT
gcloud compute routers nats rules describe 100 --router=$ROUTER --region=$REGION --nat=$NAT

# 6) 删除
gcloud compute routers nats rules delete 100 --router=$ROUTER --region=$REGION --nat=$NAT
```

### 3.5 规则文件（YAML）格式

```yaml
rules:
- ruleNumber: 100
  match: inIpRange(source.ip, '10.10.1.0/24')
  action:
    sourceNatActiveIps:
    - /projects/PROJECT_ID/regions/REGION/addresses/IP_ADDRESS_1
- ruleNumber: 200
  match: destination.ip == '198.51.100.10'
  action:
    sourceNatActiveIps:
    - /projects/PROJECT_ID/regions/REGION/addresses/IP_ADDRESS_2
    - /projects/PROJECT_ID/regions/REGION/addresses/IP_ADDRESS_3
    sourceNatDrainIps:
    - /projects/PROJECT_ID/regions/REGION/addresses/IP_ADDRESS_OLD
```

> 规则文件**只能**用 `gcloud`（`--rules` / `nats update --rules`），控制台不支持文件导入。

### 3.6 CEL 表达式速查（官方示例）

| 目的 | 表达式 |
|:---|:---|
| 目的单 IP | `destination.ip == "198.51.100.10"` |
| 目的网段 | `inIpRange(destination.ip, "198.51.100.8/30")` |
| 目的 IP 或网段 | `destination.ip == "198.51.100.20" || inIpRange(destination.ip, "198.51.100.8/30")` |
| 源单 IP / 网段 | `source.ip == "10.0.0.25"` / `inIpRange(source.ip, "10.0.2.0/24")` |
| Private NAT：+ hub | `destination.ip == "192.168.2.2" && nexthop.hub == "//networkconnectivity.googleapis.com/projects/PROJECT_ID/locations/global/hubs/HUB"` |
| Private NAT：混合网络 | `inIpRange(destination.ip, "192.168.2.0/24") && nexthop.is_hybrid` |

属性：`source.ip`、`destination.ip`（Public/Private）；`nexthop.hub`、`nexthop.is_hybrid`（Private）。
操作符：`inIpRange(x, y)`、`||`、`==`；`&&` **仅 Private NAT**。

### 3.7 端口容量（rules 场景最容易踩的坑）

- 一个 NAT IP 提供 **64,512** 个可用端口；`minPortsPerVm=1024` 时，一个 IP 最多支撑 **63 台 VM**。
- **每条规则独立计算端口**：1 条默认规则 + 2 条 destination 规则 ⇒ **每台 VM 从每条规则各拿一份** `minPortsPerVm`。
- 端口不够 ⇒ 命中该规则的流量被丢（连接建立失败），表现为"部分目标间歇性不通"。
- 规则里的 IP 不够时，用 `minExtraIpsNeeded` 字段看**还差几个 IP**。
- Private NAT 每条规则**预留 2×** `minPortsPerVm`（默认动态端口分配下 minPortsPerVm=32）。

---

## 4. 方案 B：出口 VPC firewall 规则（最常见的白名单实现）

### 4.1 官方裁决顺序（Cloud NGFW 评估顺序页原文）

评估链（`AFTER_CLASSIC_FIREWALL` 为默认）：

```text
1. Hierarchical firewall policies（组织 → 文件夹祖先 → 项目，逐层）
2. Regional system firewall policies
3. VPC firewall rules（经典 VPC 规则）
4. Global network firewall policy
5. Regional network firewall policy
```

- 每一层内部：**先过滤 target 不匹配、方向不匹配的规则，再按 priority 从高到低评估**；
  **第一条匹配的规则即决定结果**（allow / deny / apply_security_profile_group / goto_next）。
- VPC firewall rules 这一层官方原文：
  *"If two rules match, they must have the same priority but different actions.
  In this case, Cloud NGFW enforces the deny VPC firewall rule, and ignores the allow VPC firewall rule."*
  → **同优先级、不同动作时 deny 胜**。
- 层级之间可以用 `goto_next` / implied `goto_next` 串联；某层没命中才继续往下评估。

### 4.2 白名单的标准写法

```bash
# 白名单允许项：priority 小 = 优先级高
gcloud compute firewall-rules create allow-egress-whitelist \
  --network=example-network --direction=EGRESS --action=ALLOW \
  --rules=tcp:80,tcp:443,tcp:53,udp:53 \
  --destination-ranges=198.51.100.0/24,203.0.113.0/24 \
  --target-tags=example-egress-allowed \
  --priority=900

# 基线拒绝：priority 大 = 优先级低（压不过上面的 ALLOW）
gcloud compute firewall-rules create deny-egress-default \
  --network=example-network --direction=EGRESS --action=DENY \
  --rules=all --destination-ranges=0.0.0.0/0 \
  --target-tags=example-egress-allowed \
  --priority=65534

gcloud compute instances add-tags example-instance \
  --tags=example-egress-allowed --zone=us-central1-a
```

> **同优先级陷阱**：若 ALLOW 与基线 DENY 都是 1000，官方规则是"deny 胜"，
> 白名单外的流量也会被放行（因为隐式的 egress allow all 也参与了匹配）。
> → **ALLOW 的 priority 数字必须严格小于基线 DENY**（如 900 vs 65534）。
> 本仓库对经典 VPC 规则的裁决链有更完整的实验记录：
> [firewall/network-tag-and-firewall-rules.md](firewall/network-tag-and-firewall-rules.md)。

### 4.3 与 Cloud NAT 的关系

- 出口 firewall 作用于**实例网卡的出向报文**，Cloud NAT 做的是**源地址**翻译；
  出口规则的 `--destination-ranges` 匹配的是**原始目的地址**。
- 被 firewall 丢掉的包**不会到达 NAT 网关**，NAT 日志里也看不到 → 审计"越权尝试"要看 **VPC Flow Logs**。
- **NAT 网关本身没有 firewall**，别指望在 NAT 子网加规则来管 NAT 流量。

### 4.4 必须处理的绕过点

| 绕过点 | 官方依据 | 处理 |
|:---|:---|:---|
| 实例挂 **external IP** | 流量直接出网，不经 Cloud NAT | 管控实例禁挂 external IP；用组织策略禁止 |
| **Private Google Access** | *"A Public NAT gateway never performs NAT for traffic sent to the select external IP addresses for Google APIs and services"* | 白名单必须显式包含 Google API 网段（见 Private Google Access 文档） |
| **自定义路由劫持** | Public NAT 只用 default-internet-gateway 的路由 | 审计 `gcloud compute routes list` |

---

## 5. 方案 C：Cloud NGFW 网络防火墙策略（FQDN 级出口白名单）

Cloud NGFW（网络防火墙策略）支持 **egress 规则**，目的维度可选：

- IPv4 CIDR（`--dest-ip-ranges`）、IPv6
- **FQDN**（`--dest-fqdns`）—— 域名级白名单
- 地理位置、地址组（address group）、Google Threat Intelligence 列表
- **destination network context**：`INTERNET` / `NON_INTERNET`（区分"出公网"与"出内网"）

动作：`ALLOW` / `DENY` / `GO_TO_NEXT`；还能 `apply security profile group`（送去做 L7 检测）。

```bash
# 出口白名单：只允许访问指定域名
gcloud compute network-firewall-policies rules create 100 \
  --firewall-policy=example-policy --project=example-project \
  --global-firewall-policy \
  --direction=EGRESS --action=ALLOW \
  --dest-network-context=INTERNET \
  --dest-fqdns=example-saas-fqdn-object \
  --layer4-configs='[{"protocol":"tcp","ports":["443"]}]' \
  --enable-logging

# 其余公网出口一律拒绝
gcloud compute network-firewall-policies rules create 900 \
  --firewall-policy=example-policy --project=example-project \
  --global-firewall-policy \
  --direction=EGRESS --action=DENY \
  --dest-network-context=INTERNET \
  --dest-ip-ranges=0.0.0.0/0
```

要点：
- egress 规则**只作用于 Compute Engine 实例的网络接口**（target type = Instances）。
- FQDN 对象需先在项目里创建（FQDN objects 文档）；**FQDN 过滤属于 L7 能力**，
  需要把流量送到 Cloud NGFW 的 L7 检查点（firewall endpoint / intercept endpoint）才会生效——
  L7 场景通常配合"代理子网 + Cloud NAT"出网。
- 规则日志（firewall rules logging）记录命中情况，审计友好。

> 【待实测】L7/FQDN 出口检查点的最小可用拓扑（子网、路由、Cloud NAT 关系），
> 本文只给策略层命令，不臆造拓扑细节。

---

## 6. 方案 D：自建防火墙设备 hairpin —— 与 Public NAT 存在冲突

经典企业架构是"VM → 路由 next hop 指向防火墙设备 → 防火墙 → Cloud NAT"。
**官方明确指出这条路与 Public NAT 冲突**（Cloud NAT product interactions 原文）：

> *"A Public NAT gateway can only use routes whose next hops are the default internet gateway."*
> *"If you create a static route with next hops set to any other type of static route next hop,
> then packets with destination IP addresses matching the destination of the route are sent to that
> next hop instead of to the default internet gateway… The next-hop VMs require external IP addresses.
> Thus, traffic from the VMs that rely upon the next-hop VMs or the next-hop VMs themselves cannot use
> Public NAT gateways."*

推论：

1. 把 `0.0.0.0/0`（甚至 `0.0.0.0/1` + `128.0.0.0/1`）指向防火墙设备 next hop，
   **Public NAT 网关就用不了这些路由** → 原本依赖 NAT 的出网链路断掉。
2. 同理，指向 Cloud VPN tunnel 的静态路由，Public NAT 也不能用。
3. on-prem 路由器向 Cloud Router 通告 `0.0.0.0/0` 动态路由，同样会让 Public NAT 失效。

因此本方案有两条可行变体：

- **变体 1**：防火墙设备自带外部 IP 并自己做 SNAT（不再依赖 Cloud NAT）——
  出口 IP、审计都在设备侧，Cloud NAT 只保留给其它子网。
- **变体 2**：防火墙设备无外部 IP，但**只对特定网段**（而非默认路由）做转发，
  这些目标由设备放行后交给 Cloud NAT（设备与目标同 VPC 时可行；注意仍要确认路由不覆盖默认路由）。

---

## 7. 方案 E：显式代理（Squid）+ FQDN 白名单

本仓库已有完整落地文档（ASM / GKE 场景）：

- [../asm/istio-egress/istio-egress-squid.md](../../mesh/asm/istio-egress/istio-egress-squid.md)
  —— Istio Egress Gateway + Squid：按 SaaS FQDN allow-list、按 ServiceAccount 授权、业务 Pod 不可直连公网。
- [../asm/istio-egress/istio-egress.md](../../mesh/asm/istio-egress/istio-egress.md)
  —— 方案对比与清单拆解。

要点：代理自身出网仍经 Cloud NAT；代理子网与业务子网之间的 egress firewall 规则
只允许"业务侧 → 代理端口"，并阻断业务侧直连公网（避免旁路）。

> ⚠️ 若采用"静态路由 next hop → 代理 VM"的写法，同样会命中 §6 的 Public NAT 路由限制。

---

## 8. 方案 F：Private NAT + Network Connectivity hub（Preview）

- Private NAT 用于 **private-to-private**（VPC↔VPC / 到 on-prem），**不能**替代 Public NAT 出公网。
- 规则**必须包含 next hop**（NCC hub 或混合网络）；同一网关内**所有规则必须指向同一个 next hop**。
- next-hop-only 规则等价于一条 `0.0.0.0/0` 的 destination-based 规则，
  由于按**最长前缀匹配**评估，任何指定了目的地址的规则都**优先于** next-hop-only 规则（与 priority 无关）。
- 源规则与目的/next-hop 规则同时命中时 → **取 priority 更高的**；若两者共存，next-hop-only 规则要设更低的 priority。
- 未命中任何规则的包：**绕过 NAT**（用原源 IP 发出）；若源 IP 属于 NCC spoke 的 excluded export range 则丢弃。

---

## 9. 推荐组合（分层落地）

```text
┌─ L1 基础（所有场景都要做）─────────────────────────────────────────┐
│ • 管控实例不挂 external IP；出口统一经 Cloud NAT                    │
│ • 出口 firewall：ALLOW(900) 白名单 + DENY(65534) 基线  ← 真正的"拒绝"│
│ • Cloud NAT 开启日志：--enable-logging --log-filter=ALL             │
└───────────────────────────────────────────────────────────────────┘
┌─ L2 分流（按目标走不同出口 IP 时）─────────────────────────────────┐
│ • Cloud NAT rules（destination-based）：CEL(destination.ip) →        │
│   --source-nat-active-ips；MANUAL_ONLY 分配方式；注意端口独立计算   │
└───────────────────────────────────────────────────────────────────┘
┌─ L3 精细化（需要域名级控制 / 集中审计时）──────────────────────────┐
│ • Cloud NGFW egress 规则：--dest-fqdns（+ --dest-network-context） │
│   或 自建 Squid 代理（本仓库已有 Istio 落地文档）                    │
└───────────────────────────────────────────────────────────────────┘
```

**为什么不能只靠一种**：CIDR 级白名单在公有云上很快腐化（CDN 网段经常变），域名级才是稳定契约；
但域名级需要代理 / NGFW 这类有状态组件。所以生产上一般是 **L1 打底 + L2 分流 + L3 兜底**。

---

## 10. 落地步骤（gcloud 完整序列，示例环境）

```bash
REGION=us-central1
NET=example-network
ROUTER=example-router
NAT=example-nat
TAG=example-egress-allowed

# --- 0) 现状盘点 ---
gcloud compute routers nats list --router=$ROUTER --region=$REGION
gcloud compute routes list --filter="network=$NET"
gcloud compute instances list --filter="network:$NET" \
  --format="table(name,zone,networkInterfaces[0].accessConfigs[0].natIP:label=NATIP)"

# --- 1) 静态出口 IP（rules 场景必须是 MANUAL_ONLY）---
gcloud compute addresses create nat-ip-allowlist --region=$REGION --network=$NET --addresses=203.0.113.10
gcloud compute addresses create nat-ip-default    --region=$REGION --network=$NET --addresses=203.0.113.11

# --- 2) NAT 网关 ---
gcloud compute routers nats create $NAT --router=$ROUTER --region=$REGION \
  --nat-external-ip-pool=nat-ip-allowlist,nat-ip-default \
  --nat-all-subnet-ip-ranges \
  --enable-logging --log-filter=ALL

# --- 3) 目的规则（分流到专用出口 IP）---
gcloud compute routers nats rules create 100 --router=$ROUTER --region=$REGION --nat=$NAT \
  --match='inIpRange(destination.ip, "198.51.100.0/24")' \
  --source-nat-active-ips=nat-ip-allowlist

# --- 4) 出口白名单（CIDR 级强制点：真正的"拒绝"发生在这里）---
gcloud compute firewall-rules create allow-egress-whitelist \
  --network=$NET --direction=EGRESS --action=ALLOW \
  --rules=tcp:80,tcp:443,tcp:53,udp:53 \
  --destination-ranges=198.51.100.0/24,203.0.113.0/24 \
  --target-tags=$TAG --priority=900

gcloud compute firewall-rules create deny-egress-default \
  --network=$NET --direction=EGRESS --action=DENY --rules=all \
  --destination-ranges=0.0.0.0/0 --target-tags=$TAG --priority=65534

# --- 5) 打标签（灰度：先 1 台）---
gcloud compute instances add-tags example-instance --tags=$TAG --zone=us-central1-a
```

> **顺序提醒**：先建 ALLOW 再建 DENY；先建规则再打 tag；先确认路由没被劫持。
> 任何一步中途失败都可能造成"实例完全断网"，务必留 VNC/串口回退通道。

---

## 11. 验证与审计

### 11.1 规则层

```bash
gcloud compute firewall-rules list --filter="network=$NET AND direction=EGRESS" \
  --format="table(name,priority,action,destinationRanges.list():label=DST,targetTags.list():label=TAGS)"
gcloud compute routers nats rules list --router=$ROUTER --region=$REGION --nat=$NAT
gcloud compute routers nats describe $NAT --router=$ROUTER --region=$REGION
```

### 11.2 数据面（从实例内测）

```bash
curl -s https://api.ipify.org ; echo        # 看出口 IP：应落在规则指定的 IP 上
curl -sS -m 5 https://example.com ; echo "exit=$?"   # 白名单外：应超时/失败
```

### 11.3 日志

- **Cloud NAT 日志**（`--enable-logging`）：记录 NAT 连接与错误。
  - 只支持 **TCP/UDP**；
  - 只记录 **egress** 方向被丢弃的包（因为端口不可用等），不记录 ingress 丢弃；
  - 速率限制：**每 VM 每 vCPU 每秒 50–100 条**，超出会丢日志 → 不要指望全量；
  - 不记录每一个包。
  - 过滤：`--log-filter=ALL | TRANSLATIONS_ONLY | ERRORS_ONLY`。
  - 查：见 [monitoring 文档](https://docs.cloud.google.com/nat/docs/monitoring)。
- **VPC Flow Logs**：记录实例网卡流量（含被 firewall 丢弃的）→ 审计"谁尝试访问白名单外目标"用它。
- **Cloud NGFW 规则日志**：FQDN 级命中的审计来源。
- **Cloud Audit Logs**（`compute.googleapis.com`）：NAT 配置变更审计，见 [audit-logging 文档](https://docs.cloud.google.com/nat/docs/audit-logging)。

```bash
gcloud compute routers nats update $NAT --router=$ROUTER --region=$REGION \
  --enable-logging --log-filter=ALL
gcloud logging read 'resource.type="nat_address" AND resource.labels.region="'$REGION'"' \
  --limit=50 --format=json
```

---

## 12. 陷阱清单

| # | 陷阱 | 后果 | 对策 |
|:---:|:---|:---|:---|
| 1 | 以为 NAT rules = 白名单 | 未命中规则的流量走**默认规则**（照常放行） | 配 §4 出口 firewall 兜底，或清空默认规则 Active IP（待实测） |
| 2 | ALLOW 与基线 DENY **同 priority** | 官方规则：deny 胜 ⇒ 白名单外被放行 | ALLOW 数字严格小于基线 DENY（900 vs 65534） |
| 3 | 基线 DENY 数字太小 | 压死白名单 ALLOW → 全断网 | 基线 DENY 用 65534 这类大数字 |
| 4 | NAT rules 用 **AUTO 分配 IP** | 官方：rules 仅支持 MANUAL_ONLY | 手动预留 external IP 并用 `--nat-external-ip-pool` |
| 5 | 网关上开了 **EIM** | 与 NAT rules 互斥，规则加不上去 | 删掉 EIM 再加规则 |
| 6 | 每条规则的 IP 太少 | 端口不够 ⇒ 命中该规则的目标间歇性不通 | 按 `minPortsPerVm` × VM 数算，用 `minExtraIpsNeeded` 查缺口 |
| 7 | 忘了 **Google API 网段** | GCS / GKE API 等大面积失败 | 白名单显式包含 Google API 网段 |
| 8 | 实例挂 external IP | 不经 NAT，NAT 侧规则全失效 | 管控实例禁挂 external IP |
| 9 | 自建防火墙/代理 next hop 劫持默认路由 | **Public NAT 网关失效**（官方明确） | 见 §6，要么设备自带外部 IP 自做 SNAT，要么用 NGFW/代理方案 |
| 10 | 用 `0.0.0.0/0` 写自定义 NAT 规则 | 被拒（0.0.0.0/0 属于默认规则） | 用 CIDR 白名单条目；兜底交给默认规则/firewall |
| 11 | 跨规则的 IP 段或 IP 地址重叠 | 规则被拒或行为异常 | 规划时不重叠 |
| 12 | 排查"没出网"只看 NAT 日志 | 误判（被 firewall 丢的包 NAT 没日志） | 同时看 Flow Logs / NGFW 规则日志 |
| 13 | Cloud NAT 日志当全量审计 | 有速率限制且只覆盖 TCP/UDP | 关键路径配 Flow Logs |

---

## 13. 待实测项（官方文档未覆盖或需按环境确认）

| # | 待验证 | 方法 |
|:---:|:---|:---|
| 1 | 默认规则的 Active IP 能否清空，从而实现"未命中即丢弃" | `nats update --nat-external-ip-pool=` 后观察未命中目标的出口行为 |
| 2 | 本地 gcloud 526.0.1 缺 `--source-nat-drain-ips` | 升级 gcloud 或用 `--rules` YAML 文件更新 |
| 3 | Cloud NGFW L7/FQDN 检查点的最小可用拓扑（子网/路由/Cloud NAT） | 官方 L7 文档 + 实测 |
| 4 | Private NAT rules（Preview）在目标环境的可用性 | 确认组织白名单/GA 状态 |
| 5 | Terraform 对 NAT rules 的支持 | 查 provider 文档（`google_compute_router_nat` 不含 rules 字段） |
| 6 | 本环境实际生效的 NAT IP 分配方式（MANUAL_ONLY 才能加规则） | `gcloud compute routers nats describe` |

---

## 14. 官方参考

| 主题 | 链接 |
|:---|:---|
| Cloud NAT 总览 | <https://docs.cloud.google.com/nat/docs/overview> |
| Cloud NAT 设置与管理 | <https://docs.cloud.google.com/nat/docs/set-up-manage-network-address-translation> |
| **NAT rules 总览（规格/优先级/端口）** | <https://docs.cloud.google.com/nat/docs/nat-rules-overview> |
| **使用 NAT rules（命令 + YAML）** | <https://docs.cloud.google.com/nat/docs/using-nat-rules> |
| NAT 与其它产品的交互（路由 / Private Google Access） | <https://docs.cloud.google.com/nat/docs/nat-product-interactions> |
| NAT 日志与监控 | <https://docs.cloud.google.com/nat/docs/monitoring> |
| NAT 审计日志 | <https://docs.cloud.google.com/nat/docs/audit-logging> |
| Private NAT | <https://docs.cloud.google.com/nat/docs/private-nat> |
| Cloud NGFW 网络防火墙策略 | <https://docs.cloud.google.com/firewall/docs/network-firewall-policies> |
| 创建网络防火墙策略的 egress 规则 | <https://docs.cloud.google.com/firewall/docs/use-network-firewall-policies> |
| 防火墙规则评估顺序 | <https://docs.cloud.google.com/firewall/docs/firewall-policies-rule-eval-order> |
| FQDN 对象 | <https://docs.cloud.google.com/firewall/docs/fqdn-objects-overview> |
| Private Google Access（Google API 网段） | <https://docs.cloud.google.com/vpc/docs/private-google-access> |
| 本仓库相关 | [nat.md](nat.md)（NAT 排障）、[nat-timeout.md](nat-timeout.md)（端口/超时）、[firewall/network-tag-and-firewall-rules.md](firewall/network-tag-and-firewall-rules.md)（规则裁决实验）、[../asm/istio-egress/istio-egress-squid.md](../../mesh/asm/istio-egress/istio-egress-squid.md)（FQDN 白名单落地） |

---

> 文档中所有资源名均为示意（`example-*`），未包含任何真实环境标识符。
