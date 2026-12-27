# 一张图看懂 GCP VPC 与连接方式：Shared VPC、PSC、VPC Peering、NCC

![封面](images/cover.png)

> 决策公式：**Shared VPC 管地基 · Peering 连两网 · NCC 连多网 · PSC 连服务**

![GCP VPC and Connectivity 全图](images/gcp-vpc-connectivity.png)

## 这张图是怎么来的

灵感来自 X 上一张流传很广的 AWS 图《VPC and Connectivity》（原图署名 @e_opore，@AIGuideHQ 转发：https://x.com/AIGuideHQ/status/2133217020275491254 ）。那张图用 11 个板块讲清了 AWS 的 VPC 架构、路由表、安全组、Network ACL、VPC Peering、混合云、VPC Endpoints、多 AZ、监控、IP 与最佳实践。

作为 GCP infra 工程师，我的第一反应是：GCP 也值得有这样一张图。但不能照抄，因为 GCP 的网络模型和 AWS 有几个根本区别，照抄反而会把人带偏。下面这张 GCP 版保留了原图的 11 板块结构，内容全部换成 GCP 的真实模型。

## AWS 原图 11 板块 → GCP 对应

| # | AWS 原图 | GCP 对应 | 关键差异 |
|---|---|---|---|
| 1 | VPC Architecture (Multi-AZ)：VPC 10.0.0.0/16、Region 内多 AZ、Public/Private/Data Subnet、IGW、NAT | **Global VPC + Regional Subnet + Shared VPC** | GCP VPC 是 Global 资源、没有 VPC 级 CIDR；Subnet 是 Regional（跨全部 Zone）；无 Public/Private 之分；IGW 无此资源 |
| 2 | Route Tables：每 Subnet 一张表 | **Routes**：整个网络一套 | Subnet 路由自动生成；静态路由指定下一跳；动态路由由 Cloud Router 学 BGP |
| 3 | Security Groups：实例级、有状态 | **VPC Firewall Rules** | 按 target tag / service account 选目标；优先级 0–65535；隐含拒绝入站、允许出站 |
| 4 | Network ACLs：子网级、无状态 | **合并进 Firewall**，组织级有 Hierarchical Firewall Policy | GCP 只有一层有状态防火墙，没有 SG/NACL 两层 |
| 5 | VPC Peering：非传递 | **VPC Network Peering** | 几乎同名同义：两边各建一条才 Active、非传递、CIDR 不能重叠、可跨 Project/组织 |
| 6 | Hybrid Connectivity：Site-to-Site VPN、Direct Connect | **HA VPN / Cloud Interconnect + Cloud Router** | Cloud Router 统一交换 BGP 动态路由 |
| 7 | VPC Endpoints：Gateway（S3/DynamoDB）/ Interface（PrivateLink） | **PGA / PSA / PSC 三兄弟** | 这是 GCP 最容易混淆、也最值得单独画的一块，见下 |
| 8 | Multi-AZ Architecture：ALB + 三 AZ | **Global Load Balancer + Cloud Armor + 多 Region 后端** | 粒度从 AZ 升到 Region：一个 anycast IP 全球入口 |
| 9 | Monitoring：VPC Flow Logs、Reachability Analyzer | **VPC Flow Logs + Connectivity Tests + Network Analyzer** | Flow Logs 按 Subnet 开，送 Cloud Logging / BigQuery |
| 10 | IP Addressing：CIDR、Elastic IP、DNS 169.254.169.253 | **内部/外部 IP、Alias IP、Cloud DNS** | 元数据服务器是 169.254.169.254；标签用 Labels |
| 11 | Best Practices：最小权限、多 AZ、NAT、Tagging | **Custom Mode VPC、默认无外部 IP、Cloud NAT、VPC Service Controls** | VPC SC 防数据外带是 GCP 特有的一层 |

原图没画、GCP 版补上的：**Network Connectivity Center（NCC）**。它对应 AWS 的 Transit Gateway——Hub-and-Spoke 中枢，解决 Peering 不传递的问题，多 VPC 和本地网络都作为 Spoke 接入。AWS 原图缺了 TGW，GCP 版把 NCC 放在 Peering 旁边，正好形成对照：连两个网络用 Peering，连很多个用 NCC。

## 三个不能照抄的地方

**1. VPC 的作用域。** AWS 的 VPC 在一个 Region 里，所以原图是「一个 VPC、三个 AZ、九个 Subnet」。GCP 的 VPC network 是 Global 资源，Subnet 才是 Regional 的。两个 Region 的 Subnet 天然用内网 IP 互通，不需要 Peering，也不需要网关。这是 AWS 背景的人转 GCP 时第一个要换的脑子。

> 展开阅读：[跨 Region 的 Subnet 天然互通：多个 GKE 分布在不同 Subnet 的连通性](gke-cross-region-subnet-communication.md)

**2. Project 是网络的组织单位。** AWS 图里没有 Project 这一层。GCP 企业网络的地基是 Shared VPC：Host Project 拥有 VPC、Subnet、路由和防火墙，Service Project 只往共享 Subnet 里部署 GKE/VM，权限按 Subnet 用 IAM 授权。所以 GCP 版的中心不是单个 VPC，而是 Host Project + 多个 Service Project。

**3. Subnet 不分公私，GKE 住在 Secondary Range 里。** 是否暴露看资源有没有外部 IP 和防火墙规则，而不是 Subnet 类型。另外 GKE 的 Pod/Service IP 在 Subnet 的 Secondary Range 里，规划 CIDR 时必须一起算——这是原图完全没有、但 GCP 平台团队天天碰的东西。

## 私有访问三兄弟：PGA / PSA / PSC

这是全图最有传播力的一块，因为名字太像了：

- **Private Google Access（PGA）**：Subnet 上的一个开关。没有外部 IP 的机器也能访问 Google API（Cloud Storage、BigQuery 等）。角色上≈ AWS Gateway Endpoint。
- **Private Services Access（PSA）**：你划一段 IP 范围给 Google，底层是到生产者网络的 Peering。Cloud SQL、Memorystore 的私有 IP 走这条。注意：服务不在你的 Subnet 里。
- **Private Service Connect（PSC）**：生产者把一个服务发布为 Service Attachment，消费者在自己 VPC 里拿到一个内网 IP 去连它。不交换路由，所以 IP 可以重叠、单向、可跨组织。≈ AWS PrivateLink。

记法：**访问 Google API 用 PGA · 接托管数据库用 PSA · 连别人发布的一个服务用 PSC。**

顺带一个坑：PSC Endpoint 不会经 VPC Peering 传递。A 和 B Peering 了，B 里的 PSC Endpoint，A 是用不了的——要么 A 自己建 Endpoint，要么用 NCC 的 PSC 传播。

## 决策公式

> **Shared VPC 管地基 · Peering 连两网 · NCC 连多网 · PSC 连服务**

- 同组织、多个 Project 共用一套网络 → Shared VPC（prod / non-prod 分开 Host Project）
- 两个 VPC 互通、各自独立管理 → VPC Network Peering
- 多个 VPC + 本地网络、需要传递路由 → NCC
- 只连对方的一个服务、不想打通整个网络 → PSC
- 连本地机房 → HA VPN（快）或 Cloud Interconnect（稳），都挂 Cloud Router 学 BGP

## 出处与说明

- 灵感来源：@e_opore 的 AWS《VPC and Connectivity》图解，经 @AIGuideHQ 转发（https://x.com/AIGuideHQ/status/2133217020275491254 ）。本文为 GCP 模型的原创重绘与解读，未转载原图。
- 图中 CIDR、Region 名均为示意；PSC 传播、Private NAT 等 NCC 能力以 Google Cloud 官方文档当前说明为准，落地前请核对适用范围与配额。
