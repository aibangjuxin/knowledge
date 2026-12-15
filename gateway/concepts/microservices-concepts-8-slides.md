# 微服务核心概念（8 张图）

> 来源：[@rambuilds_（Ram）](https://x.com/rambuilds_/status/2132373070610571406)，2026-12-14 15:12（Asia/Singapore）
> 原帖正文只有一句，内容全部在 8 张配图里。本文按原图顺序整理，图片已下载到同目录 `images/` 下，离线也能看。

## 先说一个缺口

原图页码是 2/10、3/10、4/10、6/10、7/10、8/10、9/10、10/10，概念编号是 1、3、4、5、6、7、8、9。也就是说这条帖子实际只发了 8 张，**缺封面页（1/10）、第 5 页（5/10）和编号为 2 的那个概念**，缺的是什么从这条帖子看不出来。下面保留原编号，不自己补。

## 总览

| 编号 | 概念 | 一句话 | 解决的问题 |
|---|---|---|---|
| 1 | API Gateway | 所有客户端只认一个入口 | 客户端不用知道每个服务在哪 |
| 3 | Load Balancing | 请求摊到多个健康实例上 | 单实例扛不住、挂了没人接 |
| 4 | Circuit Breaker | 下游坏了就快速失败，别硬等 | 故障级联、线程被拖死 |
| 5 | Event-Driven Communication | 用事件通知，不直接调用 | 服务强耦合、同步等待 |
| 6 | CQRS | 读写用两套模型 | 读写负载互相拖累 |
| 7 | Saga Pattern | 长事务拆成步骤，失败逐步补偿 | 跨服务事务没法一键回滚 |
| 8 | Service Mesh | 流量、安全、可观测下沉到 Sidecar | 每个服务重复写治理逻辑 |
| 9 | Idempotency | 同一个请求重试，结果不变 | 重试导致重复扣款、重复下单 |

---

## 1. API Gateway（API 网关）

![1. API Gateway](images/01-api-gateway.jpg)

**核心**：在所有服务前面放一个统一入口，客户端（Web、Mobile、外部系统）只跟网关说话，不直接找各个服务。

网关在图里承担五件事：

- **Routing（路由）**：按路径/规则把请求分发到 Service A / B / C
- **Auth（认证）**：统一校验身份，服务内部不用各写一套
- **Rate Limiting（限流）**：入口处先挡住过量请求
- **Transform（转换）**：请求/响应格式适配
- **Logging（日志）**：统一记录，方便排查

**要点**：横切策略（认证、限流、日志）收敛到一处执行，客户端保持简单，后端服务怎么拆、怎么迁移，客户端无感知。

---

## 3. Load Balancing（负载均衡）

![3. Load Balancing](images/03-load-balancing.jpg)

**核心**：把进来的请求分发到多个实例上，而不是压在单个实例上。图中三个实例的负载分别是 50% / 30% / 20%，并且负载均衡器会持续检查每个实例是否健康，只把流量给健康的实例。

图里列的四种分发策略：

- **Round Robin（轮询）**：依次轮流分，简单均匀
- **Least Conn（最少连接）**：谁当前连接数最少给谁，适合请求时长不一的场景
- **IP Hash**：同一客户端 IP 固定落到同一实例，适合需要会话亲和的场景
- **Random（随机）**：随机选，量大时自然趋于均匀

**要点**：分发 + 健康检查一起做，才能同时拿到性能（摊开负载）和可用性（坏实例自动摘除）。

---

## 4. Circuit Breaker（熔断器）

![4. Circuit Breaker](images/04-circuit-breaker.jpg)

**核心**：调用的下游服务正在失败时，不要继续硬调——先「跳闸」快速失败，等它恢复了再小心翼翼地试探。图里是一个三状态循环：

- **CLOSED（关闭/正常）**：请求正常放行；失败、超时累积到阈值 → 跳到 OPEN
- **OPEN（断开）**：直接拦截请求、不再调用下游，改走 fallback（兜底响应）；等一段恢复时间 → 进入 HALF-OPEN
- **HALF-OPEN（半开）**：只放少量试探请求；成功 → 回到 CLOSED，失败 → 回到 OPEN

**要点**：熔断的价值是防止级联故障——一个下游变慢，如果上游一直等、一直重试，线程和连接会被占满，故障会顺着调用链往上蔓延。快速失败 + 兜底，先把自己保住。（注：原图侧边框把 Circuit Breaker 误写成了 “Circuit Balancer”。）

---

## 5. Event-Driven Communication（事件驱动通信）

![5. Event-Driven Communication](images/05-event-driven-communication.jpg)

**核心**：服务之间不直接互相调用，而是通过事件沟通。图里 Service A 是生产者（Producer），把事件发到中间的 Message Broker（消息代理 / 事件总线）；Service B、C、D 是消费者（Consumer），各自订阅自己关心的事件，事件按队列（Event 1、2、3）投递。

**要点**：生产者只管「发生了什么」，不关心谁在听、听完做什么；消费者异步反应。好处是解耦——新增一个消费者不用改生产者，某个消费者暂时挂了，事件还在队列里等它恢复。代价是流程不再是一条直观的调用链，排查问题要靠事件追踪。

---

## 6. CQRS（读写分离）

![6. CQRS](images/06-cqrs.jpg)

**核心**：Command Query Responsibility Segregation，把「写」和「读」拆成两套模型：

- **Write Model（命令侧）**：处理 Create / Update / Delete，落到 Primary DB，保证一致性
- **Read Model（查询侧）**：处理 Get / List / Search，从为查询优化过的 Read DB 读
- 两侧之间靠 **Event Sync / Replication（事件同步/复制）** 把写侧的变更同步到读侧

**要点**：读写通常负载特征完全不同（读多写少、查询形状复杂），拆开后各自可以独立优化、独立扩容。代价是读侧数据是最终一致的——刚写完立刻读，可能读不到最新值，业务上要能接受这个窗口。

---

## 7. Saga Pattern（Saga 模式）

![7. Saga Pattern](images/07-saga-pattern.jpg)

**核心**：跨多个服务的长事务没法用一个数据库事务包住，就拆成一串本地步骤顺序执行；某一步失败时，反向执行已完成步骤的补偿动作。图里是一个订单 Saga，由 Orchestrator（编排器）协调四步：

1. Create Order（订单服务建单）
2. Reserve Inventory（库存服务预留库存）
3. Process Payment（支付服务扣款）
4. Confirm Order（订单服务确认）

失败时按相反顺序补偿：Cancel Payment（退支付）→ Release Inventory（释放库存）→ Cancel Order（取消订单）。

**要点**：Saga 不是回滚（rollback），是补偿（compensation）——每一步都已经真实提交了，只能再做一个反向业务动作去抵消。所以每个步骤在设计时就要同时想好它的补偿动作，而且补偿本身也要能重试（和下面第 9 点幂等是配套的）。

---

## 8. Service Mesh（服务网格）

![8. Service Mesh](images/08-service-mesh.jpg)

**核心**：把服务间通信的治理能力从业务代码里抽出来，下沉到基础设施层。图里两层：

- **数据面**：每个服务旁边配一个 Sidecar Proxy（图中以 Envoy 为例），所有进出流量都经过它
- **控制面**：Service Mesh Control Plane（图中举例 Istio / Linkerd），负责下发 Config（配置）、Policy（策略），收集 Telemetry（遥测）

由此得到两组能力：Traffic Management（路由、重试、负载均衡）和 Observability（指标、链路追踪、日志），外加服务间的安全通信。

**要点**：治理逻辑写一遍、处处生效，业务服务不用各自实现重试、熔断、埋点。代价是每个 Pod 多一个 Sidecar 的资源和运维复杂度——这正是 GKE 上 Istio 这类方案要权衡的地方。

---

## 9. Idempotency（幂等性）

![9. Idempotency](images/09-idempotency.jpg)

**核心**：同一个请求执行一次和执行多次，效果一样。图里的做法是给请求带一个 Idempotency Key（幂等键），服务端维护一个 Idempotency Store（存已处理过的键和结果）：

- **键不存在**：正常处理请求，把键和结果一起存下来
- **键已存在**：不重复处理，直接返回上次存好的结果

**要点**：网络超时不等于对方没收到——客户端重试时，如果服务端不做幂等，就可能重复下单、重复扣款。幂等键把「重试」从危险动作变成安全动作，它是重试、Saga 补偿、事件重复投递这些机制能成立的前提。

---

## 这 8 个概念怎么串起来

按一次请求的生命周期看，它们其实是一条链：请求先经 **API Gateway** 进来，被 **Load Balancing** 分到某个实例；服务间调用由 **Service Mesh** 治理、被 **Circuit Breaker** 保护；不想同步等待的环节改走 **Event-Driven**；数据层用 **CQRS** 分开读写；跨服务的长流程用 **Saga** 编排补偿；而所有重试和补偿能安全进行，靠的是 **Idempotency** 兜底。

## 图片清单

| 文件 | 概念 | 原图直链 |
|---|---|---|
| `images/01-api-gateway.jpg` | 1. API Gateway | https://pbs.twimg.com/media/HZe18qdbEAA0QuO.jpg?format=jpg&name=large |
| `images/03-load-balancing.jpg` | 3. Load Balancing | https://pbs.twimg.com/media/HZe19HbbsAAizIT.jpg?format=jpg&name=large |
| `images/04-circuit-breaker.jpg` | 4. Circuit Breaker | https://pbs.twimg.com/media/HZe19j1bIAEooyD.jpg?format=jpg&name=large |
| `images/05-event-driven-communication.jpg` | 5. Event-Driven Communication | https://pbs.twimg.com/media/HZe1-CoaAAA9uln.jpg?format=jpg&name=large |
| `images/06-cqrs.jpg` | 6. CQRS | https://pbs.twimg.com/media/HZe1-h8aAAAKFHv.jpg?format=jpg&name=large |
| `images/07-saga-pattern.jpg` | 7. Saga Pattern | https://pbs.twimg.com/media/HZe1_Dtb0AE1UGD.jpg?format=jpg&name=large |
| `images/08-service-mesh.jpg` | 8. Service Mesh | https://pbs.twimg.com/media/HZe1_jcbAAAwvfI.jpg?format=jpg&name=large |
| `images/09-idempotency.jpg` | 9. Idempotency | https://pbs.twimg.com/media/HZe2AGMaAAEhDNb.jpg?format=jpg&name=large |

8 张图均为 1440×1801 JPEG。图片版权归原作者，本文为个人学习整理。
