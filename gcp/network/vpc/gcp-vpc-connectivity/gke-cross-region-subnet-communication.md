# 跨 Region 的 Subnet 天然互通：多个 GKE 分布在不同 Subnet 的连通性

> 一句话：**同一个 VPC network 里，任何两个 Subnet（不论是否同一 Region）之间，内网 IP 天然互通**——
> 不需要 VPC Peering、不需要 Cloud Router、不需要网关、更不需要依赖任何一台「工程机 / 跳板机」的路由。
> 多个 GKE 落在不同 Subnet（包括不同 Region），只要在同一个 VPC 里，数据面就是直连的。

---

## 1. 结论先行（TL;DR）

| 问题 | 答案 |
|---|---|
| 两个 Region 的 Subnet 需要 Peering 吗？ | **不需要**。Peering 是用来连**两个不同的 VPC** 的 |
| 需要网关 / 路由器 / VPN 吗？ | **不需要**。VPC 是全局资源，底层跑在 Google 的全球骨干网 fabric 上，路由由平台自动下发 |
| 需要依赖某台工程机 / 跳板机的路由吗？ | **不需要**。跳板机只是一台普通 VM，它的路由表跟数据面无关 |
| 同一个 Project 里两个不同 Subnet 的 GKE 能互通吗？ | **能**（前提：同一个 VPC network） |
| 不同 Project 但共用 Shared VPC 的两个 GKE 能互通吗？ | **能**（Host Project 的 VPC 是同一张全局网络） |
| 两个集群在不同 VPC（各自创建的 VPC）能互通吗？ | **不能自动互通**，需要 Peering 或 NCC |
| 跨 Region 通信「通了」就等于「能跑业务」吗？ | 不等于。还要看防火墙规则、Pod 网段是否重叠、延迟、跨集群 DNS / 服务发现 |

---

## 2. 为什么 Subnet 跨 Region 天然互通

### 2.1 资源作用域

| 资源 | 作用域 | 说明 |
|---|---|---|
| VPC network | **Global** | 一个项目里建一次，所有 Region 共享同一张网络与同一套路由 |
| Subnet | **Regional** | 挂在某个 Region、跨该 Region 的所有 Zone；但它是「全局网络里的一个片段」 |
| Route（系统） | 随 VPC | 跨 Region 的 Subnet 路由由平台自动生成，无需手工写 |
| Firewall rule | VPC 级 | 一条规则对整个 VPC 生效（可用 network tags 限定目标） |

### 2.2 数据面路径

```text
┌───────────── VPC network（全局）──────────────────────────┐
│                                                          │
│  Subnet A (region-a)          Subnet B (region-b)       │
│  10.10.0.0/24                 10.20.0.0/24             │
│  ├ node-1  10.10.0.10         ├ node-9  10.20.0.10      │
│  │  └ pod alias-IP 172.20.1.5│  └ pod alias-IP 172.30.1.7│
│  └────────────────┐          ┌────────────────┐        │
│                   ▼          ▼                │        │
│              ┌──────────────────────┐         │        │
│              │  Google 全球骨干网     │         │        │
│              │  (自动路由，无网关)     │         │        │
│              └──────────────────────┘         │        │
└──────────────────────────────────────────────────────────┘
```

要点：

- **没有「VPC 出口 / 入口」这个概念**（AWS 语境下的 IGW）。GCP 的 VPC 不是一个需要「出网关」的盒子。
- 跨 Region 的 Subnet 互通是**平台的默认行为**，不是「自动帮你建了一条 Peering」。
  Peering 的作用是**跨 VPC**，跨 Subnet 根本用不上。
- 用户能看到的路由里，跨 Region 的那一跳是系统自动生成的（`destRange` = 目标 Subnet CIDR），
  没有 next hop，也不需要你配 next hop。

### 2.3 和 AWS 的对照

| | AWS | GCP |
|---|---|---|
| VPC 作用域 | Region 内 | **Global** |
| Subnet 作用域 | 一个 AZ 一个 | 一个 Region 一组（跨全部 Zone） |
| 跨 AZ 同 VPC | 天然互通 | 天然互通（等价于 GCP 同 Region） |
| 跨 Region 同「VPC」 | 不存在（VPC 本身不跨 Region） | **天然互通**（这才是真正的差异点） |
| 跨账号 | Transit Gateway / VPC Peering | Peering / NCC / PSC |

> AWS 用户最容易踩的坑：把 GCP 的「跨 Region Subnet 直通」误当成需要 TGW 的场景。
> 在 AWS 里跨 VPC 要 TGW，在 GCP 里**同一 VPC 内根本不需要任何连接产品**。

---

## 3. 场景：多个 GKE 分布在不同 Subnet

### 3.1 前提清单

要「通」，下面几条必须同时成立：

1. **同一个 VPC network**
   - 同 Project 同一 VPC ✅
   - 同 Project 不同 VPC ❌（需要 Peering / NCC）
   - 不同 Project 但都在 Shared VPC 的 Host Project 里 ✅
2. **IP 段不重叠**（见 §4.1）
3. **VPC Firewall 允许**（见 §4.2）
4. 节点本身有内网 IP（Private Cluster 的节点天然有）

### 3.2 路径拆解：Pod 到 Pod 跨 Subnet / 跨 Region

```text
Pod A (alias-IP 172.20.1.5)
  └─ veth → node-A (10.10.0.10)
       ├─ 路由判断：目标 172.30.0.0/16 → 走 VPC 默认出口
       └─ Google fabric（自动路由，无网关）
            └─ node-B (10.20.0.10)
                 └─ 路由判断：目标 172.30.1.7 是本节点 Pod CIDR → 本地 veth
                      └─ Pod B
```

关键点：

- **Alias IP（Pod IP）跨集群也是通的**。GKE VPC-native 集群把 Pod CIDR 作为 Subnet 的
  secondary range 挂上去，平台的 Subnet secondary range 扩展机制会把这段路由传播到网络里，
  所以「另一个集群的节点」知道去哪儿把包送到目标 Pod。
- **不经过 NAT、不经过 Cloud Router**。Cloud NAT 只管出公网，出公网才需要它。
- **不经过跳板机**。跳板机只是 SSH 入口。

### 3.3 到底需要配置什么

| 要做的事 | 需要 | 说明 |
|---|---|---|
| VPC Peering | ❌ | 同 VPC 内无意义 |
| Cloud Router / 静态路由 | ❌ | 系统自动路由 |
| Cloud NAT | ❌ | 只有访问公网（且无外部 IP）才需要 |
| HA VPN / Interconnect | ❌ | 只有连本地机房才需要 |
| 跳板机的路由 / 转发 | ❌ | 完全无关 |
| VPC Firewall rule | ✅ | 允许对端 node CIDR + 对端 Pod secondary range |
| Pod / Service secondary range 规划 | ✅ | 两个集群之间不能重叠 |
| 集群外部 IP | ❌ | 私有集群内部通信本来就不需要外部 IP |

### 3.4 Private Cluster 特殊注意

- 私有集群的节点没有外部 IP，但**节点之间、节点到 Google API 都能走内网**。
- 控制面 → 节点的流量走 `private.googleapis.com` / `restricted.googleapis.com`，
  需要 Private Google Access 或 Private Service Connect 打通（跟集群间通信是两件事，别混）。
- 跨集群的 Pod → Pod 不需要为控制面额外做任何事。

---

## 4. 三个最容易踩的坑

### 4.1 Pod 网段（secondary range）重叠 → 路由歧义

两个集群如果用了**同一个 Pod CIDR**，在同一个 VPC 里会出现「同一个 IP 属于两个集群」的歧义，
流量可能被送到错误的集群。

规划规则：

- 每个集群的 Pod CIDR 在**同一个 VPC 内唯一**（两个集群不能共用同一段）。
- Service CIDR 同理，且 Pod CIDR / Service CIDR 不能和 Subnet 主网段、其它集群的网段重叠。
- 典型做法：按集群预留 /20，例如 `172.20.0.0/16` 给 cluster-a、`172.21.0.0/16` 给 cluster-b。
- 检查方法：

```bash
# 看所有集群的 secondary range
gcloud container clusters list --region region-a \
  --format="table(name,location,ipAllocationPolicy.clusterIpv4Cidr,ipAllocationPolicy.servicesIpv4Cidr)"

# 看 subnet 挂了多少 secondary range
gcloud compute networks subnets describe SUBNET_A --region region-a
```

> 如果两个集群**确实**用了同一段 Pod CIDR，GKE 在创建时就可能报
> 「secondary range already in use」类错误——这正是平台在帮你挡住这个坑。

### 4.2 防火墙：VPC rule 要同时覆盖 node 和 pod 两段

跨集群调用要放行两段源地址：

| 方向 | source ranges |
|---|---|
| 对端集群 → 我的 Pod | 对端 **Pod secondary range**（172.30.0.0/16） |
| 对端集群 → 我的 Node | 对端 **node CIDR**（10.20.0.0/24） |

```bash
gcloud compute firewall-rules describe allow-from-cluster-b --project=example-project
gcloud compute firewall-rules list --project=example-project \
  --filter="direction=INGRESS AND network=default"
```

同时注意 **Kubernetes 层的 NetworkPolicy 也在生效**：VPC 防火墙放行了，不代表
Pod 之间在 K8s 语义上允许——如果 namespace 里有 default-deny 的 NetworkPolicy，
跨集群调用照样被拒。排查时先看 VPC 防火墙，再看 NetworkPolicy。

### 4.3 延迟与计费

- **延迟**：同 Region 跨 Subnet 是毫秒级；**跨 Region 通常几十毫秒**（取决于两地距离）。
  对延迟敏感的调用（数据库事务、gRPC 串行链路）要重新评估，超时值也要相应放宽。
- **计费**：Google Cloud **同 Region 内**的出流量免费；**跨 Region** 按 Premium Tier 标准计费。
  跨 Region 的集群间流量是要计费的，量大的话值得单独算一笔账。
- **可靠性**：跨 Region 链路不等于「容灾」。默认的集群间流量没有任何 failover 语义，
  要真正做容灾，需要 Global Load Balancer（anycast 入口 + 多 Region 后端）而不是直接互访。

---

## 5. 「要不要依赖跳板机的路由？」

**不需要。** 逐条说清楚：

| 误解 | 事实 |
|---|---|
| 「跳板机上有到对端 Subnet 的路由，所以能通」 | 跳板机的路由只影响**以它为源 / 为目的**的流量。集群 A 的 Pod 发的包根本不经过跳板机 |
| 「GCP 需要在某台机器上做路由中继」 | GCP 没有这种模型。混合云（本地机房）才需要 Cloud Router + VPN / Interconnect，那是**另一条**路径 |
| 「跨 Region 要加网关做 NAT」 | NAT 只用于出公网。GCP VPC 内部私网地址之间通信不做 NAT，也没有 NAT 网关 |
| 「Peering 是给跨 Region 用的」 | Peering 是跨 **VPC**（也可以跨 Region，但前提是两个不同 VPC）。同 VPC 跨 Region 用不上 |

唯一和「跳板机」沾边的场景是 **Hybrid**：本地机房 → VPN / Interconnect → Cloud Router →
学到的动态路由 → 需要把这段路由**注入**到 VPC（Peering export / NCC spoke）。
这时「路由」确实要靠 Cloud Router，但那是**云上 → 本地**的方向，不是「集群 A → 集群 B」。

---

## 6. 跨集群的「能通」≠「能访问服务」

网络层面通了，业务层面还有一道：

| 需求 | 做法 |
|---|---|
| 跨集群调用 Pod（IP 直连） | 直接用 Pod IP / node IP + 端口，网络层已通 |
| 跨集群访问 **Service**（ClusterIP） | ClusterIP 只在集群内有意义，跨集群要用 **Multi-cluster Ingress**、**Gateway / Multi-cluster Gateway**、或**内部负载均衡 + Cloud DNS** |
| 跨集群统一入口 | **Global external / internal Application Load Balancer** + 多 Region backend service（跨 Region 容灾的标准做法） |
| 跨集群 DNS 解析 | 集群内置 DNS 只解析本集群；用 Cloud DNS 私有 zone 或服务网格（ASM）统一解析 |
| Fleet 内多集群 | 同一 fleet 的集群需在同一 VPC，或启用 **flattened networking**（跨 Peering 统一 Pod CIDR 规划） |

---

## 7. 不同 VPC 时怎么办（对照表）

| 关系 | 方案 | 是否交换路由 | 备注 |
|---|---|---|---|
| 同 VPC 跨 Subnet / 跨 Region | 无需任何连接 | — | 本文的默认场景 |
| 两个不同 VPC | **VPC Network Peering** | ✅ | 双方各建一条；非传递；CIDR 不可重叠 |
| 多个 VPC + 本地网络 | **NCC**（Hub & Spoke） | ✅ | 解决 Peering 非传递问题 |
| 只访问对方一个服务 | **PSC** | ❌ | IP 可重叠、单向、跨组织 |
| 云 ↔ 本地机房 | HA VPN / Cloud Interconnect + Cloud Router | ✅ | BGP 动态路由 |

> 注意：Peering 本身**不传递**——A↔B、B↔C 建立了 Peering，不代表 A 能访问 C，
> 需要 NCC 或手工配置。

---

## 8. 排查清单（按顺序执行）

```bash
# 1. 确认两个集群在同一个 VPC
gcloud container clusters describe CLUSTER_A --region region-a \
  --format="value(network,subnetwork,location)"

# 2. 看两个集群的网段是否重叠（关键！）
gcloud container clusters list --project=example-project \
  --format="table(name,location,ipAllocationPolicy.clusterIpv4Cidr)"

# 3. 看 VPC 里的系统路由（应该已经有跨 Subnet / 跨 Region 的条目，不需要手工建）
gcloud compute networks routes list --network=default --project=example-project \
  --format="table(name,destRange,nextHop,priority)"

# 4. 看防火墙是否放行了对端的 node / pod 网段
gcloud compute firewall-rules list --project=example-project

# 5. 从集群 A 的 Pod 里实测（最直接）
kubectl run nettest --rm -it --image=registry.k8s.io/e2e-test-images/agnhost:2.47 \
  --restart=Never -- sh -c "wget -qO- --timeout=5 http://NODE_B_IP:PORT/ ; nc -zv NODE_B_IP PORT"

# 6. 若集群在不同 VPC，用 Connectivity Tests 看可达性
gcloud network-connectivity connectivity-tests describe TEST_ID --project=example-project
```

排查顺序建议：**网段重叠 → 防火墙 → NetworkPolicy → 路由 → DNS / 服务发现 → 延迟**。
前两项占了绝大多数 case。

---

## 9. 一页速查

```text
同一 VPC 内，跨 Subnet（含跨 Region）默认互通
        │
        ├─ 需要 Peering？        否（Peering = 连另一个 VPC）
        ├─ 需要 Cloud Router？   否
        ├─ 需要 NAT？            否（只有出公网才要）
        ├─ 需要跳板机 / 网关？   否
        │
        └─ 真正要做的是：
             ① Pod CIDR 在 VPC 内唯一、不重叠
             ② VPC Firewall 放行对端 node CIDR + Pod CIDR
             ③ K8s NetworkPolicy 允许
             ④ 跨集群服务发现用 Multi-cluster Ingress / Gateway / 内部 LB
             ⑤ 评估跨 Region 延迟与出流量计费
```

---

## 10. 相关文档

- [一张图看懂 GCP VPC 与连接方式](gcp-vpc-connectivity.md) —— Shared VPC / Peering / NCC / PSC 全景
- [NCC（Network Connectivity Center）基础概念](../ncc.md)
- [GKE 是什么](../../../compute/gke/what-gke.md) —— 集群与节点基础概念

> 文中 CIDR、Region 名、子网名均为示意；具体行为以 Google Cloud 官方文档当前说明为准。
