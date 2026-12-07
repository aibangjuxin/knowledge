# GCE 双网卡 NAT Gateway 节点池需求说明

> **文档定位**：本文是**业务需求与技术约束的基准文档（baseline）**，只描述"要什么、约束是什么"，**不包含具体实施方案**。后续架构设计、部署与运维方案以本文为需求输入。
>
> **一句话目标**：在 GCP 中用 6 台双网卡 Linux GCE VM 组成一个固定的 NAT Gateway 节点池；每台 VM 绑定一个独立、预先分配、长期稳定的 Shared VPC 内网 IP 作为 SNAT 出口，使公司网络侧看到的是一份固定、可识别、可管理的出口 IP 清单。

---

## 1. 项目背景

目前有一个基于 GCP GCE 的网络转发场景，需要部署一组 Linux VM，作为内部网络与公司网络之间的 NAT 转发节点。

这些 VM 运行 Linux 系统，通过 iptables 实现 IP 转发和 SNAT。

内部业务系统通过这些 NAT VM 访问公司内部网络或第三方服务器。由于公司网络侧采用 IP 白名单机制，因此需要确保 NAT 转发后的源 IP 地址固定、可预测，并且能够长期保持稳定。

当前计划部署 6 台 GCE VM，形成一个固定的 NAT Gateway 节点池。

---

## 2. 核心需求

整体需求可以概括为：

在 GCP 中部署 6 台具有双网卡的 Linux GCE VM，每台 VM 负责接收内部网络的请求，并通过 Shared VPC 网卡访问公司网络。VM 使用 iptables 执行 SNAT，使公司网络侧看到的源 IP 为预先分配的固定 IP。6 台 VM 对应 6 个固定出口 IP，供公司网络侧配置 IP 白名单。整个节点池优先保证出口 IP 的稳定性，**不要求通过 GCP 原生 MIG Autoscaler 实现动态扩缩容**。

---

## 3. GCE VM 网络要求

每台 GCE VM 配置两块网卡，网卡顺序和用途固定。

| 网卡 | 所属网络 | IP 分配方式 | 主要用途 |
| --- | --- | --- | --- |
| NIC0 | Shared VPC | Static Internal IP | 连接公司网络，作为 SNAT 出口 |
| NIC1 | Internal VPC | Dynamic Internal IP | 接收内部业务请求 |

### 3.1 NIC0：Shared VPC

- 所有 NAT VM 的 NIC0 都连接到 Shared VPC。
- 每台 VM 的 NIC0 必须绑定一个预先分配的 **Static Internal IP**。
- 每台 VM 使用独立的 IP，不能重复。
- 这组 IP 是公司网络侧识别 NAT 出口的依据。
- 这组 IP 需要长期稳定，不能因为 VM 重启、维护或重建而随意变化。

### 3.2 NIC1：Internal VPC

- 所有 NAT VM 的 NIC1 都连接到 Internal VPC。
- NIC1 用于接收来自内部业务系统的请求。
- NIC1 使用动态分配的 Internal IP。
- NIC1 的 IP **不作为**公司网络侧的白名单地址。
- 具体内部网络路由和访问范围需要满足实际业务流量转发要求。

---

## 4. NAT 与流量转发要求

每台 VM 都运行 Linux，并通过 iptables 实现 NAT 转发。

### 4.1 流量方向

- 内部业务系统向 NAT Gateway 节点发起请求。
- NAT VM 通过 NIC1 接收请求。
- Linux 内核开启 IP Forwarding。
- iptables 根据目标地址和转发策略执行 SNAT。
- 请求通过 NIC0 发往 Shared VPC，再进入公司网络。
- 公司网络侧服务器收到请求时，看到的源 IP 是该 NAT VM 的 NIC0 Static Internal IP。
- 响应流量返回原 NAT VM，由 conntrack 和反向 NAT 机制处理。
- 最终通过 NIC1 返回原始内部客户端。

### 4.2 必须满足的约束

- 每台 VM 的 SNAT 出口 IP 与自己的 NIC0 地址一致。
- SNAT 后的源 IP 必须是预先分配的固定 IP。
- 不使用动态地址作为公司侧白名单身份。
- 返回流量能够正确经过原 NAT VM。
- 转发过程中不能出现错误的路由选择或非对称路由问题。

---

## 5. 固定出口 IP 池要求

计划部署 6 台 NAT VM，并预先分配 6 个固定出口 IP。

| NAT VM | Shared VPC NIC0 | Internal VPC NIC1 | SNAT 出口身份 |
| --- | --- | --- | --- |
| NAT-01 | Static IP-01 | Dynamic IP | Static IP-01 |
| NAT-02 | Static IP-02 | Dynamic IP | Static IP-02 |
| NAT-03 | Static IP-03 | Dynamic IP | Static IP-03 |
| NAT-04 | Static IP-04 | Dynamic IP | Static IP-04 |
| NAT-05 | Static IP-05 | Dynamic IP | Static IP-05 |
| NAT-06 | Static IP-06 | Dynamic IP | Static IP-06 |

具体要求：

- 6 个 IP 在部署 VM **之前**完成规划和预留。
- 每台 VM 与一个固定出口 IP 建立一一对应关系。
- 公司网络侧将这 6 个 IP 加入白名单。
- VM 重启、停止、维护或重建时，尽可能保持原有 IP 绑定关系。
- 不希望因为 VM 替换或节点数量变化而频繁修改公司网络白名单。

> **口径澄清**：这里的"出口 IP"指的是 **Shared VPC NIC0 的 GCP Internal IP**，不是公网 IP。

---

## 6. 节点数量与生命周期要求

当前业务规模确定为 6 台 VM。

- 初始部署 6 台 VM，作为固定的 NAT 节点池运行。
- 优先保证节点与出口 IP 的绑定关系稳定。
- **不要求**使用 GCP 原生 MIG Autoscaler 动态增加或减少 VM。
- 可以接受固定 6 台 VM 的管理方式。
- VM 故障、升级、维护或重建时，需要能够恢复原来的节点配置和出口 IP。
- 节点维护不能导致出口 IP 被释放或分配给其他资源。

> 重点不是"VM 数量必须永远不能变化"，而是：**即使将来需要替换某台 VM，也应尽量继续使用原来分配给该节点的出口 IP。**

---

## 7. 公司网络侧要求

公司网络或第三方服务器是 NAT 流量的最终访问目标。公司网络侧需要：

- 将 6 个固定出口 IP 加入 IP 白名单。
- 允许来自这 6 个 IP 的业务访问。
- 能够通过源 IP 识别请求来自 NAT 节点池。
- 保证返回流量能够正确路由到 GCP Shared VPC 网络。

因此整个方案必须确保：

> **公司服务器实际看到的源 IP，就是预先提供给公司网络团队的 6 个固定 IP。**

不能只验证 GCP VM 的网卡地址，还必须**从公司网络侧验证最终收到的源 IP**。

---

## 8. 网络架构约束

| 项目 | 当前要求 |
| --- | --- |
| 云平台 | Google Cloud Platform |
| 计算资源 | GCE VM |
| VM 数量 | 6 台 |
| 操作系统 | Linux |
| 网卡数量 | 每台 2 块 |
| NIC0 | Shared VPC |
| NIC1 | Internal VPC |
| NIC0 IP | Static Internal IP |
| NIC1 IP | Dynamic Internal IP |
| NAT 实现 | Linux iptables |
| 转发机制 | Linux IP Forwarding |
| SNAT 出口 | Shared VPC NIC0 |
| 出口 IP 数量 | 6 个 |
| 公司侧访问控制 | IP Allowlist |
| 扩缩容方式 | 固定 6 台 VM，优先保证 IP 稳定 |
| IP 生命周期 | VM 重启、维护、替换时保持稳定 |

---

## 9. 本次需求的边界

本次需要解决的问题**不是**简单地创建 6 台 GCE VM，而是要建立一套**具有固定出口身份的 NAT 节点池**。

需要重点关注的六个问题：

| # | 主题 | 要回答的问题 |
| --- | --- | --- |
| 1 | 双网卡设计 | 如何确保 NIC0 和 NIC1 的网络职责、路由及流量方向正确 |
| 2 | 固定 IP 管理 | 如何确保每台 VM 的 Shared VPC NIC0 地址长期稳定 |
| 3 | NAT 转发 | 如何保证所有公司网络访问流量通过对应 VM 的 NIC0 执行 SNAT |
| 4 | 回程路由 | 如何保证公司网络响应能够返回原 NAT VM，并正确完成反向 NAT |
| 5 | 节点生命周期 | 如何在 VM 重启、故障、维护和替换过程中保持出口 IP 不变 |
| 6 | 节点管理 | 如何对 6 台 VM 进行统一管理、健康检查和故障恢复 |

---

## 10. 需求边界确认

当前需求被理解为：

> **6 台 VM 各自拥有一个固定的 SNAT 出口 IP；内部请求由节点池中的某台 VM 处理。**

即：

- ❌ **不是**要求所有请求都必须使用同一个出口 IP；
- ❌ **不是**要求每台 VM 同时使用全部 6 个 IP；
- ✅ 每台 VM 只负责自己那一个固定 IP；
- ✅ 请求落在哪台 VM 上，就以哪台 VM 的 NIC0 地址作为源 IP 出网。

**此边界已确认，本需求说明可作为后续架构设计的基准。**

### 10.1 待确认项（不改变上述边界）

以下问题留给架构设计阶段澄清，本阶段不阻塞：

- 6 台 VM 的可用区分布要求（是否强制跨 AZ 分布以获得可用性）？
- 是否需要预留备用出口 IP（用于实例被永久删除后由新实例接替）？
- 白名单清单由哪一侧维护、变更如何同步（谁先改、什么顺序）？
- 节点健康检查与故障恢复的期望方式（自愈脚本 / 编排工具 / 人工）？
- 内部业务系统到 NIC1 的流量如何送达（路由 / 内部 LB / 客户端直连）？

---

## 11. 一句话总结

**最终业务目标**：在 GCP 中建立一个由 6 台双网卡 Linux GCE VM 组成的 NAT Gateway 节点池。

每台 VM 通过 NIC1 接收 Internal VPC 的业务流量，通过 NIC0 连接 Shared VPC，并利用 iptables 执行 SNAT。

每台 VM 的 NIC0 绑定一个独立、预先分配且长期稳定的 Static Internal IP。公司网络侧将这 6 个 IP 配置到白名单中，从而实现内部业务访问公司网络时，具有固定、可识别、可管理的出口 IP 身份。

---

## 关联文档

| 文档 | 关系 |
| --- | --- |
| [`nhf-static-egress-ip.md`](./nhf-static-egress-ip.md) | 同主题的**既有实现路径**：在 Shared VPC 现有子网内预留静态 IP + per-instance config 绑定，把 MIG 的随机出口 IP 固定化；并说明 stateful MIG 与 autoscaler 互斥等平台约束 |
| [`nhf-egress-ip.md`](./nhf-egress-ip.md) | 出局 IP 的角色定位：给 on-prem 目标授权白名单时该填什么，回程路由如何确认 |
| [`snat-Masquerade.md`](./snat-Masquerade.md) | Pod / Node / Service 三类 IP 的出站特性与围栏，作为 SNAT 行为的补充背景 |
| `~/git/gcp/linux/networking/nhf.md` | 双网卡 + iptables SNAT 的权威实现细节（路由表、三段防火墙、`/opt/abj-nat.sh`） |
| `~/git/gcp/HGKE/egress.md` | 同类双网卡出网关的方案选型：NHF 镜像 vs Cloud NAT vs BGP 的取舍 |
