# 网络（Network）

GCP 网络方向的工程笔记：**VPC 连通性**、**Private Service Connect（PSC）**、**负载均衡与入口**、**Cloud Armor 边缘防护**，以及贯穿全目录的**跨项目 / 多租户网络架构**方案。

共 **327** 个文件（其中 **203** 个 Markdown），分布在 7 个子目录，另有大量 HTML/SVG 架构图与可直接执行的 shell 脚本。

## 子目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [cross-project/](cross-project/) | 跨项目 / 主租户（Master-Tenant）网络架构：PSC NEG 打通、跨项目网关、公共 mTLS 入口、Cloud Armor 跨项目绑定 | 126（62） |
| [psc/](psc/) | Private Service Connect 与 PSA：概念、选型对比、跨区域、子网容量、灾备与 SQL 落地 Demo | 72（35） |
| [cloud-armor/](cloud-armor/) | Cloud Armor 规则优先级、地址组、IP 过滤与封禁、CEL 表达式、独立防护实例（Dedicated Armor） | 45（34） |
| [vpc/](vpc/) | VPC 基础：NAT 出口白名单与超时、NCC、NEG、防火墙、Proxy-only Subnet、跨项目连通性 | 38（33） |
| [ingress/](ingress/) | GKE Ingress / Gateway API 控制器、资源组织、NetworkPolicy 联动、400 错误与性能排查 | 21（20） |
| [lb/](lb/) | 负载均衡：后端服务、超时配置、转发规则监控、SSL 证书信息获取 | 18（13） |
| [glb/](glb/) | 全球负载均衡：GTM、目标 HTTPS 代理、紧急切断（Emergency Cutoff）脚本 | 7（6） |

### 值得注意的嵌套目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [cross-project/public-mtls-ingress/](cross-project/public-mtls-ingress/) | 面向公共客户端的 mTLS 入口架构与 SNI 域名模型 | 36（7） |
| [cross-project/public-tls-ingress/](cross-project/public-tls-ingress/) | 公共 TLS 入口的 LB 选型、证书管理与 Nginx SNI 方案 | 14（8） |
| [cross-project/public-tls-basingpath-cross/](cross-project/public-tls-basingpath-cross/) | 经典 LB → 全球外部托管 LB 的原地迁移 | 11（8） |
| [cross-project/cross-project-firewall-netpol/](cross-project/cross-project-firewall-netpol/) | 跨项目防火墙与 NetworkPolicy 场景 A/B、PSC 速查 | 7（7） |
| [cross-project/cross-project-gateway/](cross-project/cross-project-gateway/) | 跨项目网关路由表、PSC Gateway 与 SAN 设计 | 5（4） |
| [psc/psc-sql-flow-demo/](psc/psc-sql-flow-demo/) | PSC + Cloud SQL 3307 端口全链路 Demo（含 Go 应用、K8s 清单、排障） | 32（10） |
| [psc/psc-sql/](psc/psc-sql/) | PSC 访问 Cloud SQL 的最小可运行示例 | 5（1） |
| [psc/psc-dr/](psc/psc-dr/) | PSC 跨区域灾备切换 Runbook 与验证脚本 | 4（2） |
| [vpc/psc-subnet/](vpc/psc-subnet/) | PSC 消费者子网：IP 段规划、利用率与 Proxy-only 对比 | 8（8） |
| [vpc/gcp-vpc-connectivity/](vpc/gcp-vpc-connectivity/) | GCP VPC 连通性方案与跨区子网通信 | 8（3） |
| [vpc/firewall/](vpc/firewall/) | 网络标签与防火墙规则 | 2（2） |
| [vpc/psc-sre/](vpc/psc-sre/) | PSC 监控与子网自动扩缩 | 2（2） |
| [cloud-armor/dedicated-armor/](cloud-armor/dedicated-armor/) | 独立防护实例 + 专用 URL Map 的切流方案 | 12（12） |
| [cloud-armor/armor-python/](cloud-armor/armor-python/) | Cloud Armor 相关的 Python 工具（IP 校验、地址组处理） | 8（1） |
| [cloud-armor/mtls-armor-cel-research/](cloud-armor/mtls-armor-cel-research/) | CEL 与 mTLS 变量可见性的调研报告 | 1（1） |

## 重点内容

按“先看结论、再看细节”的顺序推荐：

| 文档 | 内容 |
|:---|:---|
| [cross-project/cross-project-mindmap.md](cross-project/cross-project-mindmap.md) | 跨项目目录 61 篇文档的知识点总览与 Mermaid 思维导图，**首选入口** |
| [cross-project/cross-project-requirement.md](cross-project/cross-project-requirement.md) | 跨项目方案的原始需求前提（入口留在租户项目、服务在主项目、必须能挂 Cloud Armor） |
| [cross-project/cross-project-psc-architecture.html](cross-project/cross-project-psc-architecture.html) | 跨项目 PSC 架构设计说明（HTML 图，仓库内另有同名 SVG） |
| [psc/psc-concept.md](psc/psc-concept.md) | PSC 概念指南：生产者/消费者、Service Attachment、端到端流程 |
| [psc/why-using-psc.md](psc/why-using-psc.md) | 为什么用 PSC 而不是 VPC Peering：配额、IP 段限制、多租户可行性 |
| [psc/psc-psa-compare.md](psc/psc-psa-compare.md) | PSC 与 PSA 的适用边界对比 |
| [vpc/psc-subnet/psc-subnet.md](vpc/psc-subnet/psc-subnet.md) | PSC 消费者子网容量墙：并发连接数 ≠ 带宽的底层逻辑 |
| [ingress/ingress-control.md](ingress/ingress-control.md) | Ingress 控制器与官方文档入口集合 |
| [cloud-armor/cloud-armor-mindmap.md](cloud-armor/cloud-armor-mindmap.md) | Cloud Armor 目录 33 篇文档的知识点总览与思维导图 |
| [cloud-armor/summary-ban.md](cloud-armor/summary-ban.md) | 规则命中是否即终止、rate-based ban 行为等关键结论 |
| [lb/lb.md](lb/lb.md) | TCP / TCP_PROXY 负载均衡的类型与能力差异 |
| [glb/glb.md](glb/glb.md) | GLB 后端类型与 internal / https 变体速查 |

## 相关

- 上级分类：[GCP 知识库](../README.md)
- 兄弟分类：[网格（Mesh）](../mesh/README.md) · [安全（Security）](../security/README.md) · [架构决策记录（ADR）](../adr/README.md)
- 关联主题：[mesh/asm/cross-project-mesh.md](../mesh/asm/cross-project-mesh.md)（跨项目 PSC + Cloud Service Mesh）
