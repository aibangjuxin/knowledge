# 邮件系统接入术语澄清：Server Name / Service Name / EHLO Name

> 这份文档解决一个具体问题：向公司邮件团队提交**邮件系统接入申请**时，表单里的
> `Server Name`、`Service Name`、`EHLO` 到底是什么，该填什么。
>
> 场景：申请对象是运行在 GKE 中的 Java 应用，出网经过 Squid + NAT。

---

## 0. 为什么需要这份文档

企业邮件接入申请表里经常同时出现 `Server Name`、`Service Name`、`IP Address`、
`EHLO` 这几个字段，字面都像「名字」，但它们指向的**角色完全不同**。

最要命的一点：**`Server Name` 这个字段在不同公司的表单里含义不统一**，
至少有下面两种模型同时存在：

| 模型 | `Server Name` 指的是 | 表单里通常还有 |
| --- | --- | --- |
| **模型 A** | SMTP **目标端点**（要连接哪台邮件服务器） | `Service Name`（服务类型）、`Destination`、`EHLO Name` |
| **模型 B** | SMTP **客户端身份**（申请方自己的主机名） | `IP Address`、`Service Account`，通常**没有**单独的 EHLO 字段 |

**填反的后果**：模型 A 的表里填客户端逻辑名 → 邮件团队找不到目标端点；
模型 B 的表里填邮件服务器地址 → 等于把对方服务器填成「你的服务器」，审批与审计全乱。

所以第一步永远是：**确认字段定义，再填值**（判定方法见 [2.3](#23-如何判定表单用的是哪种模型)）。

---

## 1. 三个核心概念

| 概念 | 实际含义 | 回答的问题 |
| --- | --- | --- |
| **Server Name** | 邮件服务器的主机名或 FQDN | **我要连接哪台服务器？** |
| **Service Name** | 邮件服务器提供的服务类型 | **我要使用什么邮件服务？** |
| **EHLO Name** | SMTP 客户端向邮件服务器声明的客户端主机名 | **连接我的客户端自称是谁？** |

### 1.1 关系示意

```mermaid
flowchart LR
    POD["GKE Pod / Java Application<br/>(SMTP Client)"]
    EHLO["EHLO: mail-client.example.com"]
    CONN["SMTP Connection"]
    SRV["Internal Mail Server<br/>smtp-relay.corp.example.com"]
    SVC["Service Name: SMTP Relay"]
    PROTO["Protocol: SMTP / Port 587"]

    POD --> EHLO --> CONN --> SRV
    SRV --- SVC
    SRV --- PROTO
```

> ⚠️ 上面是示意配置，实际的服务器地址、端口、EHLO 名称都必须由公司邮件团队确认。

### 1.2 一次完整的 SMTP 会话

```mermaid
sequenceDiagram
    participant J as Java Application
    participant M as Mail Server
    J->>M: TCP 连接
    M-->>J: 220 SMTP Server Ready
    J->>M: EHLO mail-client.example.com
    M-->>J: 250 OK / 250-STARTTLS / 250-AUTH
    J->>M: STARTTLS
    J->>M: AUTH LOGIN ...
    J->>M: MAIL FROM
    J->>M: RCPT TO
    J->>M: DATA
```

---

## 2. Server Name 到底是什么

### 2.1 模型 A：Server Name = SMTP 目标端点（本文主假设）

在**模型 A** 下，Server Name 就是 Java 应用实际连接的那个邮件服务器地址，例如：

```text
smtp-relay.corp.example.com
exchange-mail.corp.example.com
```

```mermaid
flowchart TD
    POD["GKE Pod"]
    POD -->|"SMTP Connection :587"| SRV["smtp-relay.corp.example.com"]
```

#### 2.1.1 Server Name 不一定是某台 Exchange 主机

公司邮件系统通常有多台 Exchange Server：

```text
exchange01.corp.example.com
exchange02.corp.example.com
exchange03.corp.example.com
```

但邮件团队一般会提供一个**统一的 SMTP Relay 地址**：

```text
smtp-relay.corp.example.com
```

它背后可能是：

- DNS 负载均衡
- Exchange Load Balancer
- SMTP Gateway
- 独立的邮件中继服务

**应用侧一律使用邮件团队给的统一 SMTP Endpoint，不要自己挑某台 Exchange Server。**

#### 2.1.2 Server Name 和 API 的域名没有关系

平台侧架构可能是：

```text
api.company.com
    |
    +-- /api-a
    +-- /api-b
    +-- /api-c
```

不同 API 通过统一域名 + 不同 Path 路由。但 Java 应用发邮件时连的是：

```text
smtp-relay.corp.example.com:587
```

| 地址 | 用途 |
| --- | --- |
| `api.company.com` | 用户访问 API 平台的入口 |
| `/mail/send` | API 路由 Path |
| `smtp-relay.corp.example.com` | Java 应用连接的 SMTP Server |

HTTP API 接入和 SMTP 邮件传输是两个完全不同的通信过程，**API 平台的入口域名不能代替邮件服务器的 Server Name**。

### 2.2 模型 B：Server Name = 客户端身份

有些企业把「申请接入的应用叫什么」叫做 Server Name，此时它对应的是：

- 应用侧的**客户端主机名 / 逻辑身份**
- 可能需要与 SMTP 会话的 EHLO 名称一致
- 可能需要正向 + 反向 DNS（A 记录 + PTR）与出口 IP 对齐

模型 B 下 Server Name 的取值规则见 [7. Pod 场景下客户端身份怎么定](#7-pod-场景下客户端身份ehlo-name-怎么定)
（该章节对两种模型都适用 —— 无论字段叫什么，客户端身份该怎么定是一样的）。

### 2.3 如何判定表单用的是哪种模型

**不需要猜，看表单结构即可**：

| 表单特征 | 判定 | Server Name 填什么 |
| --- | --- | --- |
| 有 `Service Name`（且是 SMTP Relay / Submission 这类枚举） | 模型 A | SMTP Endpoint，如 `smtp-relay.corp.example.com` |
| 有独立的 `Destination` / `Destination Host` 字段 | 模型 A | SMTP Endpoint |
| 有独立的 `EHLO` / `EHLO Name` / `Client Hostname` 字段 | 模型 A | SMTP Endpoint（EHLO 填另一个字段） |
| 只有 `Server Name` + `IP Address` + `Service Account`，无 EHLO 字段 | 模型 B | 客户端逻辑身份，如 `mail-client.example.com` |
| `Service Name` 旁边写的是「AD / 服务账号 / Principal」 | 模型 B（Service Name = 账号） | 客户端身份 / 服务账号，按字段提示填 |

> 拿不准就直接问邮件团队一句话：
> **「表单里的 Server Name，是指我要连接的 SMTP 服务器地址，还是指我这个客户端的身份（EHLO 名）？」**

---

## 3. Service Name 到底是什么

Service Name 更偏向**服务定义**，而不是服务器地址。常见取值：

| Service Name | 含义 | 适用 |
| --- | --- | --- |
| `SMTP` | 标准邮件传输服务 | 通用 / 直连 Exchange 25 端口 |
| `SMTP Relay` | SMTP 邮件中继服务 | ✅ 应用发信最常见 |
| `SMTP Submission` | 客户端向邮件系统**提交**邮件 | 走 587 提交端口 |
| `SMTPS` | 基于 TLS 的 SMTP 接入 | 隐式 TLS（465） |
| `IMAP` | 邮件接收与读取 | 应用需要读邮件时 |
| `POP3` | 邮件接收 | 少用 |

### 3.1 三个容易混的「SMTP」

- **SMTP Relay**：强调**中继**功能 —— 接收你的邮件后替你投递到最终收件人。
- **SMTP Submission**：强调**提交** —— 客户端把邮件交给邮件系统（通常先落到本地邮箱/队列）。
- **SMTP**：协议名称本身。

### 3.2 典型填写组合（示例，需以邮件团队为准）

如果 Java 应用只负责**发通知邮件**，通常申请：

```text
Service Name: SMTP Relay
Protocol:    SMTP
Port:        587
Security:    STARTTLS
```

> ⚠️ 这只是常见示例，不能假设公司就用 587 + STARTTLS。
> 内部 SMTP Relay 也可能监听 25；请以邮件团队给的接入参数为准。
> 如果表单的 Service Name 是**固定枚举**，必须遵循邮件团队的定义，不要自造。

---

## 4. EHLO 到底是什么（重点）

EHLO 是 SMTP 客户端连接邮件服务器后，**主动向服务器声明自己身份**的 SMTP 命令。

### 4.1 实际会话示例

假设 Java Pod 连接公司邮件服务器：

```text
S: 220 smtp-relay.corp.example.com ESMTP ready
C: EHLO mail-client.example.com
S: 250-smtp-relay.corp.example.com
S: 250-STARTTLS
S: 250-AUTH LOGIN PLAIN
S: 250 SIZE 52428800
C: STARTTLS
```

| 参数 | 值 | 说明 |
| --- | --- | --- |
| SMTP Server | `smtp-relay.corp.example.com` | 目标服务器 |
| EHLO | `mail-client.example.com` | 客户端声明的身份 |
| STARTTLS | TLS 升级 | 通信安全机制 |
| AUTH | LOGIN / PLAIN | 认证机制示例 |

注意 `smtp-relay.corp.example.com`（服务器）和 `mail-client.example.com`（客户端）
**完全可以是两个不同的域名**。

### 4.2 EHLO 是服务器识别客户端的依据之一

邮件服务器判断「你是谁、从哪来、能不能放行」时，会综合：

- EHLO 声明的主机名
- TCP 连接的**源 IP**
- 源 IP 的 **PTR 反向 DNS**
- EHLO 域名的 **DNS 记录**
- **SMTP AUTH** 认证身份
- **TLS 客户端证书**（如果有）
- 邮件发送域名及邮件安全策略（SPF/DKIM 等）

所以 EHLO 是客户端身份信息的**一部分**，但不是唯一凭据。

> ⚠️ **EHLO 不是 SMTP AUTH**，不代表客户端已完成身份认证。
> 没有 AUTH 的匿名连接，EHLO 只是个自述而已。

### 4.3 EHLO ≠ Server Name（模型 A 下）

| | EHLO Name | Server Name（模型 A） |
| --- | --- | --- |
| 谁发出 | 客户端 | —— |
| 出现在 | `EHLO xxx` 命令行 | DNS 解析、连接目标、证书校验 |
| 谁看到 | 邮件服务器 | 客户端自己 + 网络/DNS |
| 作用 | 声明客户端身份 | 指明连接目标 |
| 谁来定 | 平台自己定义（需符合邮件团队策略） | 邮件团队提供 |

---

## 5. 结合 GKE 平台：两段完全独立的通信

平台假设：

- 统一 API Gateway
- 统一 API 域名 + Path 路由
- 请求转发到不同 GKE Runtime
- 某个 Java 应用作为 SMTP Client 负责发信

### 5.1 第一阶段：用户访问 API 平台

```mermaid
flowchart LR
    C["API Consumer"] --> H["HTTP Client"] --> GW["API Gateway<br/>api.company.com<br/>(Path-based Routing)"] --> RT["GKE Runtime<br/>Java Application"]
```

### 5.2 第二阶段：Java 应用发送邮件

```mermaid
flowchart LR
    JA["GKE Runtime<br/>Java Application / SMTP Client"] -->|"SMTP / TCP / TLS"| RELAY["Corporate SMTP Relay<br/>smtp-relay.corp.example.com:587"] --> EX["Corporate Exchange"]
```

### 5.3 API Consumer 需要知道什么

从 API 使用者视角：

```text
API Endpoint: https://api.company.com/mail/send
```

用户只需要知道：

- API Hostname
- API Path
- API Authentication
- API Request Parameters

用户**不需要**知道 `smtp-relay.corp.example.com` —— SMTP 连接是平台内部 Java 应用负责的。

| 角色 | 名称 | 由谁提供 |
| --- | --- | --- |
| API Consumer 访问的平台入口 | `api.company.com` | 平台 |
| Java SMTP Client 连接的邮件服务器 | `smtp-relay.corp.example.com` | 邮件团队 |
| Java SMTP Client 的客户端身份 | `mail-client.example.com` | 平台（需邮件团队认可） |
| 服务类型 | `SMTP Relay` | 邮件团队 |

---

## 6. 架构建议：把邮件接入定义成平台级外部依赖

推荐做法 —— **不要让每个 API Consumer 各写一套邮件配置**：

- API Consumer 只调用统一 API Endpoint（如 `/mail/send`）
- GKE Java Application 负责连接公司 SMTP Relay
- 平台统一管理 **Server Name / Service Name / EHLO Name / 凭据**
- 网络团队通过 GKE Egress NAT IP Pool 做源 IP 授权
- 邮件团队依据 SMTP Relay + EHLO + 认证策略决定是否放行

这样 API 平台与底层邮件系统解耦：换邮件系统只改平台侧配置，业务方无感。

---

## 7. Pod 场景下客户端身份（EHLO Name）怎么定

> 本节对模型 A / 模型 B 都适用 —— 无论字段叫什么，
> **客户端身份该怎么定**是同一个问题。

**背景**：应用是 GKE 里的 Deployment / Pod，没有固定主机、没有固定 IP，出网还要经过 Squid + NAT。

**核心结论**：

> 客户端身份（EHLO Name）不是「机器名」，而是**一段稳定的逻辑身份 + 一条 DNS 契约**。

RFC 5321 §4.1.1.1 要求 EHLO / HELO 传的是**域名**（不能是裸 IP，也不能是集群内部名）；
§4.1.4 进一步给出反向解析（FCR）要求：这个域名最好能解析回**发送方的 IP 地址**。

而本场景中邮件服务器看到的发送方 IP 是 **NAT 出口 IP**，不是 Pod IP。所以判据只有一条：

> **邮件服务器看到的源 IP（做 PTR 反查）必须与 EHLO Name 对得上。**

### 7.1 三种可选方案

| 方案 | EHLO Name 填什么 | DNS 要求 | 优点 | 缺点 |
| --- | --- | --- | --- | --- |
| A | NAT 出口设备的真实 FQDN | 已有 A + PTR | 天然满足 RFC，声誉检查直接通过 | 名字是网络设备名，业务语义弱 |
| B ✅ | 专用逻辑名 `mail-client.example.com` | A 记录 → NAT 出口 IP，**且该 NAT 出口 IP 的 PTR 也要设成同一个名字** | 语义清晰、稳定、与 Pod 生命周期解耦 | 需要网络团队配合改两条 DNS（正向 A + 反向 PTR） |
| C | 纯逻辑名，不落 DNS | 无 | 申请快 | 邮件服务器若做 DNS / PTR 校验会被拒，需团队书面确认 |

> 方案 B 的关键是**正反向对齐**：`mail-client.example.com` 的 A 记录指向 NAT 出口 IP，
> 且 NAT 出口 IP 的 PTR 反查也返回 `mail-client.example.com`。两边对不上，声誉检查照样会挂。

**绝对不要**：

| 错误填法 | 为什么不行 |
| --- | --- |
| Pod 自身 hostname，如 `api-7d9f8b-x2k4.prod.svc.cluster.local` | 每次滚动更新都变；集群内 DNS 外部解析不了；RFC 5321 的要求不满足 |
| 裸 IP 地址 | RFC 5321 要求传域名（或 address literal 形式），服务端常直接拒绝或降级处理 |
| `api.company.com`（用户访问 API 的入口） | 它指向 Ingress / 外部 LB，与 SMTP 源 IP 无关，反查对不上 |

### 7.2 关键澄清：客户端身份 ≠ 发件人域

| | EHLO Name | From Address / 发件域 |
| --- | --- | --- |
| 所属层 | SMTP 会话层（EHLO 声明） | 邮件内容层（信封发件人 + 头部） |
| 作用 | 连接授权、TLS、声誉反查、日志标识 | 收件人显示、SPF / DKIM 签名、退信处理 |
| 本方案取值 | `mail-client.example.com` | `api-notification@example.com` |
| 两者关系 | 可以不同；DKIM 签名用的是**发件域**，与 EHLO 无关 | |

### 7.3 应用侧必须显式覆盖 EHLO 名

JavaMail 默认用**本机 hostname**（即 Pod 名）做 EHLO：

```properties
mail.smtp.localhost = mail-client.example.com   # 覆盖 Pod 默认 hostname = EHLO Name
```

不显式设置的话，服务器日志里会出现 `EHLO api-7d9f8b-x2k4`，随每次发布漂移，
既无法与申请单里的客户端身份对上，也会触发反查失败。

### 7.4 多副本 / 多出口时的取值规则

- 同一应用的所有副本（以及滚动更新期间的新旧 Pod）用**同一个** EHLO Name。
- 若有多个 NAT 出口 IP：要么统一把 PTR 都指向同一 EHLO Name；
  要么每个出口用不同 EHLO Name，并在邮件团队侧登记 **EHLO Name → IP** 的对应关系。
- Pod 生命周期变化不应引起任何邮件系统侧配置变更 —— 这是「逻辑名」方案的最大价值。

---

## 8. Java / Spring Boot 配置示例

### 8.1 Spring Boot

```yaml
spring:
  mail:
    host: smtp-relay.corp.example.com
    port: 587
    properties:
      mail:
        smtp:
          auth: true
          starttls:
            enable: true
            required: true
          # SMTP 客户端身份 —— EHLO 名
          localhost: mail-client.example.com
```

### 8.2 JavaMail 原生 properties

```properties
mail.smtp.host = smtp-relay.corp.example.com     # Server Name（目标端点）
mail.smtp.port = 587
mail.smtp.starttls.enable = true
mail.smtp.auth = true
mail.smtp.localhost = mail-client.example.com    # EHLO Name（客户端身份）
mail.smtp.username = api-prod-mail-svc@corp.example.com   # Service Account（认证主体）
mail.smtp.password = <secret>
mail.smtp.from = api-notification@example.com              # 发件地址（需 Send As 权限）
```

### 8.3 配置项 ↔ 概念对应表

| Java 配置 | 对应概念 | 示例 |
| --- | --- | --- |
| `spring.mail.host` / `mail.smtp.host` | Server Name（SMTP Endpoint） | `smtp-relay.corp.example.com` |
| `spring.mail.port` / `mail.smtp.port` | SMTP Port | `587` |
| `mail.smtp.localhost` | **EHLO Name（客户端身份）** | `mail-client.example.com` |
| `mail.smtp.starttls.enable` | TLS 配置 | `true` |
| `mail.smtp.auth` / `mail.smtp.username` | SMTP 认证主体（Service Account） | `api-prod-mail-svc@corp.example.com` |
| `mail.smtp.from` | 发件地址 | `api-notification@example.com` |

> 不同 JavaMail 实现及版本对相关属性的支持略有差异，需结合实际依赖版本验证。

---

## 9. 申请表填写模板

### 9.1 模型 A（Server Name = SMTP Endpoint）

| Field | Example Value |
| --- | --- |
| Application Name | `example-mail-api` |
| Application Platform | GKE |
| Server Name | `smtp-relay.corp.example.com` |
| Service Name | SMTP Relay |
| Protocol | SMTP |
| Port | 587 |
| TLS | STARTTLS |
| Client Type | Java SMTP Client |
| EHLO Name | `mail-client.example.com` |
| Source IP | GKE Egress NAT IP (池 `10.100.0.0/18`) |
| Destination | Corporate Exchange |

### 9.2 模型 B（Server Name = 客户端身份）

| Field | Example Value |
| --- | --- |
| Server Name | `mail-client.example.com` |
| Service Name | SMTP Relay（或邮件团队定义的服务类型） |
| Destination / Endpoint | `smtp-relay.corp.example.com` |
| Port | 587 |
| TLS | STARTTLS |
| Service Account | `api-prod-mail-svc@corp.example.com` |
| Source IP | GKE Egress NAT IP (池 `10.100.0.0/18`) |

> 以上均为示例值，尤其 EHLO Name 与 SMTP 连接参数需邮件团队确认。

---

## 10. 必须向邮件团队确认的问题清单

1. **表单里的 `Server Name` 是指 SMTP Relay Endpoint，还是指我这个客户端的身份（EHLO 名）？**
2. `Service Name` 的取值枚举有哪些？应填 `SMTP Relay` 还是 `SMTP Submission`？
3. 邮件系统是否要求指定 EHLO FQDN？若要求，是否由邮件团队指定一个符合公司 DNS 和邮件安全策略的客户端身份？
4. 接入的 SMTP Endpoint、端口、认证机制分别是什么？
5. 是否强制要求客户端身份具备 DNS A 记录 / PTR 反向解析，且与出口 IP 对齐？
6. 是否需要专用 Receive Connector？Service Account 需要加入哪个 Permission Group？
7. Service Account 是否需要对共享邮箱拥有 `Send As`？

---

## 11. 总结：真正要区分的四个名字

| 概念 | 所属角色 | 是否由 API Consumer 提供 | 谁来定 |
| --- | --- | --- | --- |
| API Hostname | API Gateway | 是 | 平台 |
| SMTP Server Name | Java SMTP Client（连谁） | 否 | 邮件团队 |
| SMTP Service Name | 邮件服务接入（什么服务） | 否 | 邮件团队 |
| SMTP EHLO Name | Java SMTP Client（我是谁） | 否 | 平台定义 + 邮件团队认可 |

**下一步最该做的事**：拿到表单后，先确认 `Server Name` 的定义（问题 1），
再确认 EHLO 的要求（问题 3）。这两个定了，其余字段都是机械填写。

---

## 参考

- RFC 5321 §4.1.1.1（EHLO / HELO 命令与域名要求）、§4.1.4（反向解析 FCR）
- RFC 8314 — SMTP TLS 重构（465 隐式 TLS vs 587 STARTTLS）
- Microsoft Learn — Receive connectors / Set-ReceiveConnector
- 关联文档：[`mail-apply.md`](mail-apply.md) — 本方案的申请单与网络授权细节
