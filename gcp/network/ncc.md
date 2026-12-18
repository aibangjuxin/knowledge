# NCC（Network Connectivity Center）基础概念

> 一句话：**NCC = GCP 的"网络连接中心"**，用一个全局 **Hub** 把散落在各区域、各 VPC、
> 各混合云连接（VPN / Interconnect / 路由设备）上的 **Spoke** 收拢起来，
> 做**统一的连接编排 + 路由分发 + 审批 + 拓扑可视化**。
>
> API：`networkconnectivity.googleapis.com`（Network Connectivity API）
> 本文内容基于本机实测：gcloud SDK **526.0.1** + API Discovery（`networkconnectivity` v1 / v1alpha1）。

---

## 1. 它是什么、不是什么

| | 说明 |
|---|---|
| **是什么** | GCP 网络连接的**集中式控制面（control plane）**：统一管理 hub/spoke、路由表、路由、审批、PSC 传递性 |
| **不是什么** | ❌ 不是转发流量的"网关设备"。绝大多数场景下**数据面不经过 Hub**（见第 5 节） |
| **不是什么** | ❌ 不是 `networkmanagement.googleapis.com`（那是 Connectivity Tests / VPC Flow Logs / 网络拓扑） |
| **不是什么** | ❌ 不是旧的 "Hub and Spoke" 模板（那个只是 VPC Peering + 静态路由的手工方案，已被 NCC 取代） |
| **同 API 不同产品** | 同一个 `networkconnectivity` API 里还塞了 PSC 家族资源：`serviceConnectionPolicies`、`internalRanges`、`regionalEndpoints`、`policyBasedRoutes`、`serviceConnectionMaps`——这些**不属于 NCC**，别混 |

---

## 2. 核心对象模型

```
                     ┌──────────────────────────────┐
                     │   Hub（全局，locations/global）│
                     │  - routeTables[]              │
                     │  - groups[]（spoke 组）        │
                     │  - exportPsc / presetTopology │
                     └───┬───────────┬───────────┬───┘
             spoke       │           │       spoke
        ┌────────────────┘           │           └───────────────┐
   ┌────▼─────┐  ┌────▼─────┐  ┌────▼──────┐            ┌───────▼──────┐
   │ VPC spoke│  │VPN spoke │  │Interconn. │            │Router Appl.  │
   │ (区域级) │  │          │  │ spoke     │            │ spoke        │
   └──────────┘  └──────────┘  └───────────┘            └──────────────┘
```

### 2.1 Hub

- **资源名**：`projects/{project_number}/locations/global/hubs/{hub_id}` —— **全局资源**，只有 `global` 一个 location。
- 官方定义（Discovery 原文）：
  > A Network Connectivity Center hub is a global management resource to which you attach spokes.
  > A single hub can contain spokes from multiple regions.
- 一个 Hub 可同时容纳**多个区域**的 spoke；使用 **site-to-site data transfer** 的 spoke，
  其关联资源**必须在同一个 VPC 网络**内（见第 9 节）。
- 关键字段：

| 字段 | 含义 |
|---|---|
| `policyMode` | 目前枚举只有 `PRESET`（默认）；`CUSTOM` 在描述中被提及但未开放 |
| `presetTopology` | `MESH` / `STAR` / `HYBRID_INSPECTION`（仅 `policyMode=PRESET` 时生效） |
| `exportPsc` | **PSC 传递性**开关：允许某个 VPC spoke 里的 PSC endpoint 被同 hub 的其它 spoke 访问 |
| `exportPscConfig` | 更细粒度的 PSC 传递控制：`publishedServicesAndRegionalGoogleApis`、`globalGoogleApis` |
| `routingVpcs[]` | 输出字段：该 hub 下所有 spoke 关联到的 VPC 网络列表（自动填充） |
| `spokeSummary` | 输出字段：spoke 按类型 / 按状态 / 按 inactive 原因的计数 |
| `routeTables[]` | 输出字段：hub 下的路由表 |
| `group`（在 Spoke 上） | spoke 归属的 **group**；group 决定它能学到哪张路由表 |

### 2.2 Spoke

- **资源名**：`projects/{project_number}/locations/{region}/spokes/{spoke_id}` —— **区域级**资源。
- 官方定义：
  > A Network Connectivity Center spoke represents one or more network connectivity resources.
  > When you create a spoke, you associate it with a hub. You must also identify a value for
  > **exactly one** of `linked_vpn_tunnels` / `linked_interconnect_attachments` /
  > `linked_router_appliance_instances` / `linked_vpc_network`（+ 新增的 producer VPC / gateway）。

**Spoke 类型（`spokeType` 枚举）与对应字段：**

| spokeType | 关联字段 | 含义 |
|---|---|---|
| `VPC_NETWORK` | `linkedVpcNetwork` | 一个 VPC 网络作为 spoke（最常用） |
| `VPN_TUNNEL` | `linkedVpnTunnels` | 一组 Cloud VPN 隧道（冗余 HA VPN 最佳） |
| `INTERCONNECT_ATTACHMENT` | `linkedInterconnectAttachments` | 一组 Cloud Interconnect VLAN attachment |
| `ROUTER_APPLIANCE` | `linkedRouterApplianceInstances` | 用户自带的路由设备实例（instance + ip） |
| `GATEWAY` | `gateway` | 特殊流量处理网关（如 SAC attachment），通过 `gatewayAdvertisedRoutes` 向 hub 通告路由 |
| `PRODUCER_VPC_NETWORK` | `linkedProducerVpcNetwork` | 生产者/消费者 VPC 模型中的 **Producer VPC** spoke |

其它常用字段：

| 字段 | 含义 |
|---|---|
| `hub` | 所属 hub（immutable） |
| `group` | 所属 spoke group |
| `includeExportRanges` / `excludeExportRanges` | 本 spoke **导出**给其它 VPC 的网段过滤（VPC spoke 场景） |
| `includeImportRanges` / `excludeImportRanges` | 本 spoke **导入**的 hub 路由过滤（VPN / Interconnect / Router Appliance spoke） |
| `proposedIncludeExportRanges` 等 | "**待审批**"的变更提案，等待 hub admin 批准 |
| `fieldPathsPendingUpdate` | 正在等待 hub admin 审批的字段清单 |
| `siteToSiteDataTransfer` | 是否启用 **site-to-site 数据传输**（见第 9 节） |
| `state` / `reasons` | 生命周期状态与 inactive 原因 |

### 2.3 Group（spoke 组）与 Route Table（路由表）

- **Group**：`projects/{project_number}/locations/global/hubs/{hub}/groups/{group_id}`
  > A group represents a subset of spokes attached to a hub.
- **每个 group 绑定一张 route table**（`group.routeTable`，输出字段），即：
  **"路由可见性由 group 决定"** —— spoke 只学到它所属 group 的路由表里的路由。
- Group 上有 `autoAccept`（`AutoAccept.autoAcceptProjects`）：指定哪些项目的 spoke 可以**自动加入**，
  无需 hub admin 人工审批；否则 spoke 进入 `INACTIVE` + `PENDING_REVIEW` 等待审批。
- **Route**：`projects/{project_number}/locations/global/hubs/{hub}/routeTables/{rt}/routes/{route_id}`
  > A route defines a path from VM instances within a spoke to a specific destination resource.
  > **Only VPC spokes have routes.**
- Route 类型（`type` 枚举）：`VPC_PRIMARY_SUBNET`、`VPC_SECONDARY_SUBNET`、`DYNAMIC_ROUTE`（BGP 动态路由）、`PSC_GLOBAL_GAPI`。
- Route 的 next hop 可以是：`nextHopSpoke` / `nextHopVpcNetwork` / `nextHopVpnTunnel` /
  `nextHopInterconnectAttachment` / `nextHopRouterApplianceInstance`。
- 优先级 `priority`：数值小者优先，用于同一目的前缀多路由时打破平局。

> 💡 记忆法：**Hub = 策略与可见性**；**Group = 隔离单元**；**RouteTable = 该单元的路由视图**。

---

## 3. 预设拓扑（presetTopology）

| 取值 | 拓扑 | 适用 |
|---|---|---|
| `MESH` | 全互联：hub 内所有 spoke 两两互通 | 少量节点、扁平化 |
| `STAR` | 星型：以 hub 为中心 | 常规 hub-and-spoke |
| `HYBRID_INSPECTION` | 混合检查：流量经指定检查点 spoke（安全检测/审计） | 需要集中探针/IDS/NGFW 检查 |

---

## 4. 审批工作流（谁批准谁）

NCC 是**多团队共享**的控制面，因此引入了 "spoke 管理员" 与 "hub 管理员" 的双角色模型：

1. **Spoke admin** 在自己的项目里创建 spoke，指向某个 hub；
2. Spoke 进入 `INACTIVE` + `PENDING_REVIEW`，等待 **hub admin** 审批；
   - 若该 group 配了 `autoAccept` 且 spoke 属于被允许的项目 → 直接 `ACTIVE`；
3. Hub admin 调用 `hubs.acceptSpoke` / `hubs.rejectSpoke`（`rejectSpoke` 可带 `details` 说明）；
4. **更新也要审批**：修改 spoke 的关键字段（网段范围等）会进入 `UPDATE_PENDING_REVIEW`，
   通过 `acceptSpokeUpdate` / `rejectSpokeUpdate` 处理，未批准前字段值为 `proposed*` 字段。

对应 API：

| 方法 | 作用 |
|---|---|
| `POST v1/{hub}:acceptSpoke` | 接受 spoke（请求体 `spokeUri`） |
| `POST v1/{hub}:rejectSpoke` | 拒绝 spoke（请求体 `spokeUri` + `details`） |
| `POST v1/{hub}:acceptSpokeUpdate` | 批准 spoke 变更 |
| `POST v1/{hub}:rejectSpokeUpdate` | 驳回 spoke 变更 |
| `GET  v1/{hub}:listSpokes` | 列出 hub 下 spoke（支持 `view`、`spokeLocations`、`filter`） |

---

## 5. 原理：控制面 vs 数据面（**最容易搞错的一点**）

```
控制面 (NCC)                              数据面 (真正的报文路径)
┌───────────┐   approve/路由下发   ┌──────────────────────────┐
│  Hub     │ ───────────────────► │ Cloud Router (spoke VPC)  │
│ (全局)   │   动态路由学习        │ VPC Peering (自动创建)   │
└───────────┘                     └──────────────────────────┘
   ▲ 不转发任何用户流量                    ▲ 用户流量走这里
```

- **Hub 不在数据路径上**。Hub 只是"路由信息交换中心 + 审批 + 可视化"。
- VPC spoke 之间连通的两条腿：
  1. **VPC Peering**（NCC 自动创建 / 托管）；
  2. **Cloud Router 动态路由**（NCC 组织的 BGP 交换，路由类型 `DYNAMIC_ROUTE`）。
- 因此**排错要点**：流量不通时先看
  ① spoke 是否 `ACTIVE`；② VPC peering 是否 `ACTIVE`；③ Cloud Router 的 BGP 邻居与学到的路由；
  ④ group / route table 的 include-exclude 过滤是否把前缀滤掉了。
- **例外**：`siteToSiteDataTransfer`（site-to-site 数据传输）场景下，数据面**确实**由 NCC 承担。

---

## 6. PSC 传递性（Private Service Connect Transitivity）

问题：VPC A 里有一个 PSC endpoint（消费了某 Google API 或托管服务），VPC B 想访问它，
但默认 PSC 是"消费者 VPC 内部可达"，跨 VPC 需要 NCC 来打通。

- Hub 级开关：`hub.exportPsc = true`
- 细粒度开关 `hub.exportPscConfig`：
  - `publishedServicesAndRegionalGoogleApis`：是否传递**已发布服务 / 区域 Google API** 的 PSC endpoint（`exportPsc=true` 时默认 true）
  - `globalGoogleApis`：是否传递**全局 Google API** 的 PSC endpoint（默认 false）
- 查询传播状态：`GET v1/{hub}:queryStatus` → `QueryHubStatusResponse`
  （内部是 `PscPropagationStatus` / `HubStatusEntry`，按维度聚合 PSC 连接的传播状态）

---

## 7. 路由过滤（include / exclude ranges）

不同类型 spoke 的过滤语义不同：

| spoke 类型 | 可用过滤 | 方向 |
|---|---|---|
| VPC spoke | `includeExportRanges` / `excludeExportRanges` | 本 VPC **导出**给对端 VPC（peering 场景） |
| VPN / Interconnect / Router Appliance spoke | `includeExportRanges` / `excludeExportRanges` | 向 hub **导出**动态路由 |
| 同上 | `includeImportRanges` / `excludeImportRanges` | 从 hub **导入**路由 |

- `include*`：只有**完全落在**该范围内的路由才会被导入/导出。
- `exclude*`：与该范围**重叠**的动态路由会被丢弃。
- 修改这些字段需要 hub admin 审批（`proposed*` 字段）。

---

## 8. 状态机与原因码

**Spoke / Hub 状态（`state`）：**
`STATE_UNSPECIFIED` → `CREATING` → `ACTIVE` → `DELETING`
以及 `ACCEPTING` / `REJECTING` / `UPDATING` / `INACTIVE` / `OBSOLETE` / `FAILED`

**INACTIVE / 异常原因（`reasons[].stateReasonCode`）：**

| reason code | 含义 |
|---|---|
| `PENDING_REVIEW` | 等 hub admin 审批 |
| `REJECTED` | 被 hub admin 拒绝 |
| `PAUSED` | 已暂停 |
| `FAILED` | 创建/更新失败 |
| `UPDATE_PENDING_REVIEW` | 变更待审批 |
| `UPDATE_REJECTED` | 变更被驳回 |
| `UPDATE_FAILED` | 变更失败 |

---

## 9. Site-to-site 数据传输（siteToSiteDataTransfer）

- 用于 **spoke ↔ spoke 直连**（不走 VPC peering）的场景，典型是混合云链路互访。
- 该字段在 VPN / Interconnect / Router Appliance 的 `linked*` 结构上：
  `linkedVpnTunnels.siteToSiteDataTransfer` / `linkedInterconnectAttachments.siteToSiteDataTransfer` /
  `linkedRouterApplianceInstances.siteToSiteDataTransfer`。
- **硬约束**：一个 hub 里，只要**有任何一个 spoke 开启**了 site-to-site data transfer，
  则**该 hub 所有 spoke 关联的资源必须位于同一个 VPC 网络**；
  未开启该特性的 spoke 可以关联任意 VPC。官方原文：

  > However, if any of a hub's spokes use the site-to-site data transfer feature,
  > the resources associated with those spokes must all be in the same VPC network.
- Hub 输出字段 `routingVpcs[].requiredForNewSiteToSiteDataTransferSpokes` 用来提示
  "这个 VPC 已经被 site-to-site spoke 占用，新建同类 spoke 时会被拒"。
- 仅部分区域支持（见官方 supported locations 列表）。

---

## 10. Producer VPC spoke 与 Gateway spoke

- **Producer VPC spoke**（`PRODUCER_VPC_NETWORK`）
  - 用于"服务生产者 / 消费者"模型：生产者 VPC（tenant project）与消费者 VPC 之间通过
    **NCC 托管的 VPC peering** 打通，消费者无需在生产者网络里开 peering。
  - `linkedProducerVpcNetwork` 字段：
    - `peering`：定义在 tenant project 里的 VPC peering 名称（必须 `ACTIVE`）
    - `network`：与 Producer VPC peering 的 Service Consumer VPC
    - `producerNetwork`：Producer VPC URI（输出）
    - `serviceConsumerVpcSpoke`：对应的消费者 VPC spoke（输出）
  - `linkedVpcNetwork.producerVpcSpokes[]` 会列出"我这个 VPC 作为消费者，被哪些 producer VPC 连着"。
- **Gateway spoke**（`GATEWAY`）
  - `gateway` 结构：`sacAttachment`（已连接的 SAC attachment）、`capacity`
    （`CAPACITY_1_GBPS` / `CAPACITY_10_GBPS`）、`ipRangeReservations`、`cloudRouters`。
  - 通过 `spokes.gatewayAdvertisedRoutes`（子资源）向 hub 通告路由，
    `recipient = ADVERTISE_TO_HUB`，`ipRange` 为通告前缀，`priority` 默认 100。

---

## 11. API 与 CLI（命令均在本机 gcloud 526.0.1 实测过语法）

### 11.1 API 端点与资源路径

```
Endpoint : https://networkconnectivity.googleapis.com
Versions : v1 (GA) / v1alpha1
Hub      : /v1/projects/{project}/locations/global/hubs/{hub}
Spoke    : /v1/projects/{project}/locations/{region}/spokes/{spoke}
Group    : /v1/projects/{project}/locations/global/hubs/{hub}/groups/{group}
RouteTbl : /v1/projects/{project}/locations/global/hubs/{hub}/routeTables/{rt}
Route    : /v1/projects/{project}/locations/global/hubs/{hub}/routeTables/{rt}/routes/{route}
```

### 11.2 gcloud 命令组

```bash
gcloud network-connectivity --help          # GA 组
gcloud alpha network-connectivity --help    # alpha 组（部分 spoke 命令只在 alpha）
```

可用子命令（本机实测）：

| 命令组 | 子命令 |
|---|---|
| `hubs` | `create` / `list` / `describe` / `delete` / `update` / `accept-spoke` / `reject-spoke` / `accept-spoke-update` / `reject-spoke-update` / `list-spokes` / `query-status` / `get-iam-policy` / `set-iam-policy` |
| `hubs groups` | `list` / `describe` / `update` / IAM 相关 |
| `hubs route-tables` | `list` / `describe` |
| `spokes` | `list` / `describe` / `delete`；`spokes linked-vpc-network create\|update`；另有 `linked-vpn-tunnels` / `linked-interconnect-attachments` / `linked-router-appliances` / `linked-producer-vpc-network` |
| `spokes create` | 仅 `gcloud alpha network-connectivity spokes create`（alpha 走 v1alpha1 API） |
| 其它 | `internal-ranges` / `policy-based-routes` / `regional-endpoints` / `service-connection-policies`（PSC 家族） |

### 11.3 常用命令样例

```bash
PROJECT=example-project
HUB=example-hub

# 1) 建 hub（全局资源）
gcloud network-connectivity hubs create $HUB \
  --project=$PROJECT \
  --description="example hub"

# 2) 建 VPC spoke（global 位置的 spoke）
gcloud network-connectivity spokes linked-vpc-network create example-spoke \
  --hub="https://www.googleapis.com/networkconnectivity/v1/projects/$PROJECT/locations/global/hubs/$HUB" \
  --vpc-network="https://www.googleapis.com/compute/v1/projects/$PROJECT/global/networks/example-vpc" \
  --global \
  --include-export-ranges=10.10.0.0/16

# 3) 看 hub 里的 spoke（含 global 与各区域）
gcloud network-connectivity hubs list-spokes $HUB \
  --project=$PROJECT \
  --spoke-locations=global,us-central1 \
  --format="table(name, spokeType, state, group)"

# 4) hub admin 审批
gcloud network-connectivity hubs accept-spoke $HUB \
  --spoke="https://www.googleapis.com/networkconnectivity/v1/projects/$PROJECT/locations/global/spokes/example-spoke"

# 5) 看路由表与路由
gcloud network-connectivity hubs route-tables list $HUB --project=$PROJECT
gcloud network-connectivity spokes list --project=$PROJECT --region=global

# 6) PSC 传递状态
gcloud network-connectivity hubs query-status $HUB --project=$PROJECT
```

> 注意：`--hub` / `--vpc-network` / `--spoke` 这类字段传的是**完整资源 URI**，
> 不是裸 ID（CLI 帮助里是这么给的示例）。

### 11.4 REST / curl 样例

```bash
ACCESS_TOKEN=$(gcloud auth print-access-token)

# 列 hub
curl -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://networkconnectivity.googleapis.com/v1/projects/example-project/locations/global/hubs"

# 列某个 hub 的 spoke
curl -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://networkconnectivity.googleapis.com/v1/projects/example-project/locations/global/hubs/example-hub:listSpokes"

# 接受 spoke
curl -X POST -H "Authorization: Bearer $ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"spokeUri":"projects/example-project/locations/global/spokes/example-spoke"}' \
  "https://networkconnectivity.googleapis.com/v1/projects/example-project/locations/global/hubs/example-hub:acceptSpoke"
```

---

## 12. IAM 权限

- NCC 资源自身支持 IAM（`getIamPolicy` / `setIamPolicy` / `testIamPermissions`）：
  **Hub、Group、Spoke、RouteTable** 都有独立的 IAM policy。
- 权限族（按 Discovery 的方法划分，注意是 `networkconnectivity.*` 前缀）：

  | 资源 | 典型权限 |
  |---|---|
  | Hub | `networkconnectivity.hubs.get` / `.list` / `.create` / `.update` / `.delete` / `.acceptSpoke` / `.rejectSpoke` / `.listSpokes` / `.queryStatus` |
  | Spoke | `networkconnectivity.spokes.get` / `.list` / `.create` / `.update` / `.delete` |
  | Group | `networkconnectivity.groups.get` / `.list` / `.update` |
  | RouteTable | `networkconnectivity.routeTables.get` / `.list` |

  > ⚠️ 权限名以官方文档为准，落地前请本机核对：
  > `gcloud iam roles list --filter="name:networkconnectivity"`
  > `gcloud iam roles describe roles/networkconnectivity.admin`
- 常见做法：
  - **Hub admin**：授予 hub / group 的 admin 权限（管审批、路由表）；
  - **Spoke admin**：只授予自己项目里的 spoke 权限（能提申请，不能审批）；
  - 查看者：`roles/networkconnectivity.viewer`（若存在，以 `gcloud iam roles list` 输出为准）。

---

## 13. 与其它方案的对比

| 方案 | 控制面 | 数据面 | 适用场景 |
|---|---|---|---|
| **NCC hub & spoke** | 中心化、审批制、路由表分组 | VPC peering + Cloud Router 动态路由 | 多 VPC / 多云 / 混合云统一编排、需要审批与隔离 |
| VPC Peering | 无 | 直接 peering | 少量 VPC，两两直连（注意 peering 数量配额 O(n²)） |
| Shared VPC | 强（统一子网与防火墙） | 同一 VPC 内 | 组织级统一网络，多项目共享子网 |
| PSC | 私网访问托管服务 | endpoint 映射 | 访问 Google API / 托管服务，**不解决 VPC 间互访** |
| 旧版 "Hub and Spoke" 模板 | 无（手工） | peering + 静态路由 | 已被 NCC 取代 |
| 第三方 SD-WAN / Transit Gateway | 厂商 | 厂商 | 多云强需求、需 SLA 承诺时 |

---

## 14. 排错 Checklist

**spoke 一直 `INACTIVE`**
1. 看 `reasons[].stateReasonCode` 是不是 `PENDING_REVIEW` → 需要 hub admin `acceptSpoke`；
2. 检查该 spoke 所属 group 的 `autoAccept.autoAcceptProjects` 是否覆盖了 spoke 所在项目；
3. 确认 spoke 项目与 hub 项目是否同一个组织（跨组织需要额外授权）。

**VPC 之间不通**
1. spoke 是否 `ACTIVE`；
2. VPC peering 是否 `ACTIVE`（`gcloud compute networks peerings list`）；
3. Cloud Router BGP 邻居是否 Established，学到的路由是否覆盖目标网段；
4. group / route table 的 `include*` / `exclude*` 是否把前缀滤掉；
5. 目标网段是不是 secondary subnet（路由类型 `VPC_SECONDARY_SUBNET`）。

**PSC endpoint 跨 VPC 不通**
1. `hub.exportPsc` 是否为 true；
2. `exportPscConfig.globalGoogleApis` / `publishedServicesAndRegionalGoogleApis` 是否覆盖你的场景；
3. `hubs query-status` 看传播状态与失败原因；
4. 消费方与提供方是否在**同一区域**（PSC endpoint 有区域约束）。

**创建 spoke 报"必须在同一个 VPC 网络"**
→ 该 hub 下已有 spoke 开启了 `siteToSiteDataTransfer`，所有相关 spoke 必须落在同一个 VPC；
或改用不启用该特性的 spoke / 另建一个 hub。

---

## 15. 本文的验证方式与数据来源

```bash
# 本机 SDK
gcloud --version                       # 526.0.1
gcloud network-connectivity --help      # GA 命令组
gcloud alpha network-connectivity --help

# 官方 API Discovery（可直接抓，无需登录）
curl -s 'https://networkconnectivity.googleapis.com/$discovery/rest?version=v1' \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['revision'], sorted(d['schemas'])[:5])"

curl -s 'https://networkconnectivity.googleapis.com/$discovery/rest?version=v1alpha1' \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['revision'])"
```

- 本文所有**枚举值、字段名、方法名、资源路径**均直接来自上述 Discovery 文档（`networkconnectivity` v1 / v1alpha1）
  与本机 `gcloud ... --help` 输出，可信度高。
- **未能在线核实的部分**（本机网络无法访问 `cloud.google.com` 文档站，已在文中标注）：
  官方文档正文、IAM 预定义角色清单、具体配额数字、Console 菜单位置。

## 16. 官方文档（标准 URL，本机访问被限流，供后续查阅）

- 概览：<https://cloud.google.com/network-connectivity-center/docs/overview>
- 中心辐射型拓扑：<https://cloud.google.com/network-connectivity-center/docs/concepts/hub-and-spoke>
- REST 参考：<https://cloud.google.com/network-connectivity/docs/reference/networkconnectivity/rest>
- 配额：<https://cloud.google.com/network-connectivity-center/quotas>
