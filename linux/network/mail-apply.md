# Exchange Application Integration 申请方案（GKE API → Squid → NAT → On-prem Exchange）

> 📖 术语前置：本文涉及的 `Server Name` / `Service Name` / `EHLO Name` /
> `Service Account` 在企业表单里有多种定义，先看
> [`mail-integration-terminology.md`](mail-integration-terminology.md)
> 澄清概念与判定方法，本文是**申请单与网络授权**的具体方案。

## 0. 背景与核心架构判断

根据已确认的三个条件，整个 Exchange Application Integration 申请方案可以明确下来。

**核心架构判断：**

> 以 **GKE API** 作为逻辑应用身份，以 **Squid / NAT 的实际出口地址** 作为 Exchange 网络授权身份。

实际场景并不是 GKE Pod 直接访问 Exchange，而是：

- **GKE**：运行实际的 API Workload。
- **Squid**：负责代理 API 的出站请求。
- **NAT**：负责将代理出口流量转换为 `10.100.0.0/18` 地址池中的源 IP。
- **On-premises Exchange**：接收来自 NAT 出口的 SMTP 连接，并根据来源 IP 和 Exchange 配置进行授权。

> ⚠️ 需要特别强调：`10.100.0.0/18` 是已确认的 NAT Source IP Pool，但仍需确保它确实是 **Exchange 最终看到的源地址**，而不仅仅是 NAT 设备内部配置的地址池。

---

## 1. 最终网络架构

```mermaid
flowchart TD
    A["External User"] --> B["api.prod.example.com"]
    B --> C["GKE Gateway / Ingress"]
    C --> D["Kubernetes Service"]
    D --> E["API Pods"]
    E --> F["Squid Proxy"]
    F --> G["NAT Gateway"]
    G --> H["SNAT: 10.100.0.0/18"]
    H --> I["Corporate Network"]
    I --> J["On-premises Exchange"]
    J --> K["SMTP Receive Connector"]
    K --> L["Sender Authorization"]
```

这里有两个完全不同的通信方向：

| 通信方向 | 协议 | 主要身份 |
| --- | --- | --- |
| 用户 → GKE API | HTTPS | `api.prod.example.com` |
| GKE API → Exchange | SMTP / STARTTLS | NAT 出口 IP + SMTP 客户端身份 |

所以，`api.prod.example.com` 是 API 的访问入口，**不代表它就是 Exchange 实际识别的 SMTP 服务器身份**。

---

## 2. 最终申请字段填写建议

| 表单字段 | 推荐填写内容 | 说明 |
| --- | --- | --- |
| Server Name | `smtp-relay.corp.example.com` | SMTP 目标端点（模型 A）；若表单定义为客户端身份，则填 `mail-client.example.com`，详见 [2.1](#21-server-name先确认定义再填值) |
| Service Name | `SMTP Relay` | 服务类型；表单若为固定枚举，以邮件团队定义为准 |
| EHLO Name / Client Hostname | `mail-client.example.com` | SMTP 客户端身份；Pod 场景取值见 [2.4](#24-pod-场景下客户端身份ehlo-name-怎么定) |
| IP Address | 按 Exchange 团队要求填写 | 如果要求具体 IP，提供 NAT 出口 IP |
| IP Range | 留空 | 避免和 Subnet 重复 |
| IP Subnet | `10.100.0.0/18` | 需确认该地址池是 Exchange 实际看到的源地址范围 |
| Shared Mailbox Name/s | `<api-notification@example.com>` | 应用使用的共享邮箱 |
| Service Account Name/s | `api-prod-mail-svc@corp.example.com` | 实际的 Exchange / AD 服务账号；= **权限主体**，详见 [2.3](#23-四个名字的层级server-name--service-name--ehlo-name--service-account) |
| Client ID / App ID | 实际 OAuth Client ID | 如果使用 OAuth 应用认证 |
| Reply Capabilities | No | 只发送通知邮件时 |
| From Address | `<api-notification@example.com>` | 固定发件地址 |
| TLS | Yes | 使用 SMTP TLS / STARTTLS |
| Message Routing | SMTP Relay / 内部邮件路由 | 以表单实际选项为准 |

下面解释几个需要特别注意的地方。

### 2.1 Server Name：先确认定义，再填值

`Server Name` 在不同企业的申请表里含义**不统一**，至少存在两种模型：

| 模型 | `Server Name` 指的是 | 本方案填什么 |
| --- | --- | --- |
| **模型 A** | SMTP **目标端点**（要连接哪台邮件服务器） | `smtp-relay.corp.example.com`（由邮件团队提供） |
| **模型 B** | **客户端身份**（申请方自己的主机名，即 EHLO 名） | `mail-client.example.com`（平台侧逻辑名） |

判定方法（看表单结构即可）见
[`mail-integration-terminology.md`](mail-integration-terminology.md) §2.3：
有独立的 `Service Name` 枚举 / `Destination` 字段 / `EHLO` 字段 → 模型 A；
只有 `Server Name` + `IP Address` + `Service Account` → 模型 B。

**本方案的做法**：按模型 A 填 SMTP Endpoint；客户端身份写进 `EHLO Name` /
`Client Hostname` 字段（若表单没有该字段，就写进申请备注）。
若邮件团队确认是模型 B，则 Server Name 改填客户端逻辑名。

无论哪种模型，有一点不变：**不要填 API 的业务入口 `api.prod.example.com`**。

| 名称 | 用途 |
| --- | --- |
| `api.prod.example.com` | 用户访问 API |
| `smtp-relay.corp.example.com` | SMTP 目标端点（模型 A 的 Server Name） |
| `mail-client.example.com` | 客户端身份 / EHLO 名（模型 B 的 Server Name） |
| `10.100.0.0/18` | SMTP 网络出口地址池 |

> 客户端身份在 Pod 场景下具体怎么定，见
> [2.4](#24-pod-场景下客户端身份ehlo-name-怎么定)。
>
> 另注意：Microsoft Exchange 的 Receive Connector 也有自己的 FQDN 配置，那是
> **服务器向客户端展示的身份**，不要与客户端发送的 EHLO 混淆。（Microsoft Learn）

### 2.2 IP Address / IP Range / IP Subnet

这是建议重点向 Exchange 团队申请的内容。

**IP Subnet:**

```text
10.100.0.0/18
```

从 Exchange 的实现角度，Receive Connector 支持配置：

- 单个 IP
- IP Range
- CIDR Subnet

Microsoft 官方文档中的 `RemoteIPRanges` 就支持这些格式。（Microsoft Learn）

因此，从 Exchange 技术能力上讲，**CIDR 授权是可行的**。

不过，`10.100.0.0/18` 有 16,384 个地址，授权范围比较大。建议网络团队考虑以下两种方案：

| 方案 | Exchange 授权范围 | 推荐程度 |
| --- | --- | --- |
| A | 整个 `10.100.0.0/18` | NAT 池专用时可以考虑 |
| B | 独立的邮件出口 NAT IP / 小网段 | ✅ 推荐 |

例如方案 B：

```text
10.100.10.10
10.100.10.11
```

如果有多个固定出口 IP，可以直接登记多个 IP，而不是开放整个 `/18`。

> ⚠️ **注意**：不能仅因为地址属于这个 NAT Pool，就假定 Exchange 一定会看到它。需要从 Exchange 连接日志或网络抓包确认 NAT 后的源地址。

### 2.3 四个名字的层级：Server Name / Service Name / EHLO Name / Service Account

申请表里带 "Service" 的字段不止一个，含义各不相同。先把层级分清：

| 字段 | 所属层 | 回答的问题 | 本方案取值 |
| --- | --- | --- | --- |
| Server Name | 目标端点层（模型 A）或 主机身份层（模型 B） | 我要连接哪台服务器？ | 见 [2.1](#21-server-name先确认定义再填值) |
| Service Name | **服务定义层** | 我要用什么邮件服务？ | `SMTP Relay` |
| EHLO Name / Client Hostname | 协议 / 会话层 | 客户端自称是谁？ | `mail-client.example.com` |
| Service Account Name/s | 目录 / 权限层 | 以谁的身份发信？ | `api-prod-mail-svc@corp.example.com` |

#### 2.3.1 Service Name = 服务类型

| Service Name | 含义 | 适用 |
| --- | --- | --- |
| `SMTP` | 标准邮件传输服务 | 直连 Exchange 25 端口 |
| `SMTP Relay` | 邮件中继服务 | ✅ 应用发信最常见 |
| `SMTP Submission` | 客户端向邮件系统提交邮件 | 走 587 提交端口 |
| `SMTPS` | 基于 TLS 的 SMTP 接入 | 隐式 TLS（465） |
| `IMAP` / `POP3` | 邮件接收与读取 | 应用需要读邮件时 |

**三个容易混的「SMTP」**：

- **SMTP Relay**：强调**中继** —— 接收你的邮件后替你投递到最终收件人。
- **SMTP Submission**：强调**提交** —— 客户端把邮件交给邮件系统（通常先落到队列 / 本地邮箱）。
- **SMTP**：协议名称本身。

典型填写组合（示例，需以邮件团队为准）：

```text
Service Name: SMTP Relay
Protocol:    SMTP
Port:        587
Security:    STARTTLS
```

> ⚠️ 内部 Relay 也可能监听 25 端口，别假设一定是 587。
> 如果表单的 Service Name 是**固定枚举**，必须遵循邮件团队的定义，不要自造。

#### 2.3.2 EHLO Name 具体被用在哪

1. **SMTP 会话身份** —— 客户端在 `EHLO` 时声明的域名，服务器侧记录为连接来源。
2. **服务器识别客户端的依据之一** —— 服务器会综合 EHLO、源 IP、源 IP 的 PTR、EHLO 域名的 A 记录、
   SMTP AUTH 身份、TLS 客户端证书、发件域策略综合判断。
3. **TLS 校验** —— STARTTLS 下客户端按服务端域名校验证书 SAN；
   反向由服务端按「源 IP + EHLO 名」匹配 Receive Connector。
4. **反向 DNS / 声誉检查** —— 源 IP 的 PTR 应与 EHLO 名一致，否则可能被判为「冒名发信」。
5. **日志与审计** —— 连接日志、传输日志、消息追踪里出现的是这个名字。

> ⚠️ **EHLO 不是 SMTP AUTH**，不代表客户端已完成身份认证。没有 AUTH 的匿名连接，EHLO 只是自述。

#### 2.3.3 Service Account 具体被用在哪

1. **认证** —— SMTP AUTH 用它；或 OAuth 模式下由 Client ID 换 Token，Token 内携带该账号的 UPN。
2. **发件权限** —— 该账号需要对共享邮箱拥有 `Send As`，否则 `MAIL FROM:<共享邮箱>` 会被拒：
   `550 5.7.1 Access denied`。
3. **Permission Group** —— 若 Receive Connector 的 Authentication 限定了 `Authenticated users`
   以外的组，账号必须被加入该组，否则认证通过但发信仍被拒。
4. **审计归属** —— Exchange 审计日志里「谁发的」记的是这个账号，而不是 EHLO 名。

**四个容易混的 "Service"**：

| 概念 | 是什么 | 表单里对应哪个字段 |
| --- | --- | --- |
| Service Name | **服务类型**枚举 | `Service Name` |
| Service Account（AD 账号） | 登录凭据，机器可用的 AD 账号 | `Service Account Name/s` |
| Service Principal（Entra ID / Azure AD） | OAuth 应用注册对象，有 GUID | `Client ID / App ID` |
| Exchange Service / Receive Connector | Exchange 服务端对象（负责收信） | `Message Routing` |

关系：Service Principal 拿到 Token → Token 里带着 Service Account 的 UPN →
Exchange 用 UPN 匹配权限并记审计。**Service Account 与 Service Principal 通常成对出现，缺一不可。**

#### 2.3.4 应用侧怎么落地

```properties
# --- 目标端点（Server Name，模型 A）---
mail.smtp.host = smtp-relay.corp.example.com
mail.smtp.port = 587
mail.smtp.starttls.enable = true
mail.smtp.ssl.trust = smtp-relay.corp.example.com   # 校验证书的 hostname

# --- 客户端身份（EHLO Name）---
mail.smtp.localhost = mail-client.example.com       # EHLO 声明的名字

# --- 认证主体（Service Account）---
mail.smtp.auth = true
mail.smtp.username = api-prod-mail-svc@corp.example.com
mail.smtp.password = <secret>

# --- 发件地址（需该账号有 Send As）---
mail.smtp.from = api-notification@example.com
```

Spring Boot 等价写法：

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
          localhost: mail-client.example.com   # EHLO 名
```

#### 2.3.5 按报错阶段定位

| 现象 | 大概率原因 |
| --- | --- |
| `EHLO` 阶段被拒、TLS hostname mismatch | **EHLO Name** 填错 / 没建 A 记录或 PTR；或 Server Name（目标端点）填错 |
| `AUTH` 阶段 `535 Authentication failed` | **Service Account** 填错、账号未开通或凭据过期 |
| `MAIL FROM` 阶段 `550 5.7.1 Access denied` | Service Account 缺 `Send As` 权限，或未加入 Permission Group |
| `550 Sender not allowed` | From Address 与 Send As 授权不一致 |

#### 2.3.6 填表速查（字段 ↔ 作用点 ↔ 典型报错）

| 表单字段 | 应填 | 生效作用点 | 填错的典型报错 |
| --- | --- | --- | --- |
| Server Name | `smtp-relay.corp.example.com`（模型 A） | 连接目标 / DNS 解析 | 连不上、证书 hostname mismatch |
| Service Name | `SMTP Relay` | 服务类型与端口约束 | 端口被拒、连接被关闭 |
| EHLO Name | `mail-client.example.com` | EHLO / 反查 / 日志 | 反查失败、声誉检查不通过 |
| Service Account Name/s | `api-prod-mail-svc@corp.example.com` | AUTH / `Send As` 授权 | 535、550 5.7.1 Access denied |
| Shared Mailbox Name/s | `api-notification@example.com` | From 地址 | 550 Sender not allowed |
| IP Subnet | `10.100.0.0/18` | Receive Connector `RemoteIPRanges` | 连接超时 / 被防火墙丢弃 |
| Client ID / App ID | OAuth Client ID | Token 换取 | invalid_client / unauthorized_client |

> 术语的完整澄清（两种 Server Name 模型、Service Name 枚举、EHLO 协议细节、
> 平台级架构建议）见
> [`mail-integration-terminology.md`](mail-integration-terminology.md)。

### 2.4 Pod 场景下客户端身份（EHLO Name）怎么定

> 本节对两种 Server Name 模型都适用 —— 无论字段叫什么，
> **客户端身份该怎么定**是同一个问题。

**背景**：应用是 GKE 里的 Deployment / Pod，没有固定主机、没有固定 IP，出网还要经过 Squid + NAT。

**核心结论**：

> 客户端身份（EHLO Name）不是「机器名」，而是**一段稳定的逻辑身份 + 一条 DNS 契约**。

RFC 5321 §4.1.1.1 要求 EHLO / HELO 传的是**域名**（不能是裸 IP，也不能是集群内部名）；
§4.1.4 进一步给出反向解析（FCR）要求：这个域名最好能解析回**发送方的 IP 地址**。

而本场景中邮件服务器看到的发送方 IP 是 **NAT 出口 IP**，不是 Pod IP。所以判据只有一条：

> **邮件服务器看到的源 IP（做 PTR 反查）必须与 EHLO Name 对得上。**

#### 2.4.1 三种可选方案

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
| `api.prod.example.com`（用户访问 API 的入口） | 它指向 Ingress / 外部 LB，与 SMTP 源 IP 无关，反查对不上 |

#### 2.4.2 关键澄清：客户端身份 ≠ 发件人域

| | EHLO Name | From Address / 发件域 |
| --- | --- | --- |
| 所属层 | SMTP 会话层（EHLO 声明） | 邮件内容层（信封发件人 + 头部） |
| 作用 | 连接授权、TLS、声誉反查、日志标识 | 收件人显示、SPF / DKIM 签名、退信处理 |
| 本方案取值 | `mail-client.example.com` | `api-notification@example.com` |
| 两者关系 | 可以不同；DKIM 签名用的是**发件域**，与 EHLO 无关 | |

#### 2.4.3 应用侧必须显式覆盖 EHLO 名

JavaMail 默认用**本机 hostname**（即 Pod 名）做 EHLO：

```properties
mail.smtp.localhost = mail-client.example.com   # 覆盖 Pod 默认 hostname = EHLO Name
```

不显式设置的话，服务器日志里会出现 `EHLO api-7d9f8b-x2k4`，随每次发布漂移，
既无法与申请单里的客户端身份对上，也会触发反查失败。

#### 2.4.4 多副本 / 多出口时的取值规则

- 同一应用的所有副本（以及滚动更新期间的新旧 Pod）用**同一个** EHLO Name。
- 若有多个 NAT 出口 IP：要么统一把 PTR 都指向同一 EHLO Name；
  要么每个出口用不同 EHLO Name，并在邮件团队侧登记 **EHLO Name → IP** 的对应关系。
- Pod 生命周期变化不应引起任何邮件系统侧配置变更 —— 这是「逻辑名」方案的最大价值。

#### 2.4.5 写给邮件团队的说明句

```text
The sending workload is a containerized application running in a private GKE
cluster; it has no dedicated server host. All SMTP egress is routed through the
corporate NAT Gateway, so the Exchange server observes the NAT source address.

The client identity mail-client.example.com (SMTP EHLO name) is a stable
logical identity, not a physical host name. Forward and reverse DNS for it are
aligned to the NAT egress address.
```
---

## 3. 网络授权设计

建议把网络授权拆成三层。

### Layer 1：GKE → Squid

- **来源**：GKE API Workload
- **目标**：Squid Proxy

**控制：**

- 只允许指定 Namespace / Workload 使用代理。
- 限制目标 Exchange FQDN。
- 限制允许的目标端口。

### Layer 2：Squid → NAT

- **来源**：Squid Proxy Server
- **目标**：NAT Gateway

**控制：**

- 只允许访问 Exchange SMTP Endpoint。
- 固定出口 NAT Pool。
- 记录 SNAT 后的源 IP。

### Layer 3：NAT → Exchange

- **来源**：`10.100.0.0/18` 中实际使用的 NAT IP
- **目标**：On-premises Exchange

**控制：**

- Firewall Allowlist。
- Exchange Receive Connector `RemoteIPRanges`。
- SMTP TLS。
- From Address / Sender Permission。

### 额外的网络条件检查

- 企业内部网络必须有到 Exchange 的正确路由。
- Exchange 的返回流量必须能够通过正确路径返回 NAT 出口，**不能出现非对称路由**导致连接失败。

另外，Exchange 的 Receive Connector 不只是 IP 白名单，还包括 **Authentication Mechanism** 和 **Permission Groups**，需要 Exchange 团队按照实际 SMTP Relay 模式配置。（Microsoft Learn）

---

## 4. 必须确认的技术问题：Squid 能否代理 SMTP？

> ⚠️ 这里需要特别提醒，因为它可能影响整个方案能否真正工作。

**Squid 默认是 HTTP/HTTPS Proxy，不是 SMTP Proxy。**

例如，你的 Java API 使用 JavaMail：

```properties
mail.smtp.host = "smtp-relay.corp.example.com";
mail.smtp.port = 25;
mail.smtp.starttls.enable = true;
```

这种配置默认是**应用直接建立 SMTP TCP 连接**，并不会因为配置了普通 HTTP Proxy 就自动通过 Squid。

如果一定要经过 Squid，需要确认：

1. 是否配置了 HTTP CONNECT 隧道。
2. 应用客户端是否支持通过 HTTP CONNECT 代理 SMTP TCP 连接。

Squid 默认安全策略会限制 SMTP 相关端口，避免被滥用为邮件中继。（Squid Web Cache wiki）

### 可选方案

| 方式 | 架构 | 建议 |
| --- | --- | --- |
| 方案 A | API → 专用 SMTP Relay → NAT → Exchange | ✅ 推荐 |
| 方案 B | API → 支持 CONNECT 的 Squid → NAT → Exchange | 需验证客户端和 Squid 配置 |

如果目前 Squid 只是统一的 HTTP/HTTPS 出口代理，**不建议直接假定 SMTP 流量已经能够通过它**。

---

## 5. 最终验证流程

建议正式提交工单之前完成以下验证。

```mermaid
flowchart TD
    A["GKE API"] --> B["Test SMTP Connection"]
    B --> C["Squid Proxy"]
    C --> D["NAT Gateway"]
    D --> E["Verify SNAT Source IP"]
    E --> F["On-premises Firewall"]
    F --> G["Exchange Receive Connector"]
    G --> H{"SMTP Connection Accepted"}
    H -->|Yes| I["TLS Handshake"]
    H -->|No| J["Check IP Allowlist and Routing"]
    I --> K["SMTP Authentication"]
    K --> L["MAIL FROM / RCPT TO"]
    L --> M["Send Test Email"]
```

### 建议验证项

| 检查项 | 验证内容 |
| --- | --- |
| DNS | Exchange FQDN 能否解析 |
| Squid | 是否允许目标 Exchange 和 SMTP 端口 |
| NAT | 实际 SNAT IP 是否属于 `10.100.0.0/18` |
| Firewall | 是否允许 NAT 到 Exchange 的 SMTP 流量 |
| Exchange | Receive Connector 是否接受来源 IP |
| TLS | STARTTLS 握手是否成功 |
| SMTP | `MAIL FROM`、`RCPT TO`、`DATA` 是否成功 |

---

## 6. 最终向 Exchange 团队确认的内容

建议在申请备注里增加下面这段说明。

### Application Architecture

```text
The application is a REST API running on a private GKE cluster.

The API is exposed through the following application endpoint:
api.prod.example.com

The application needs to send notification emails through the corporate on-premises Exchange server.

The application acts as the SMTP client and connects to the corporate SMTP endpoint:
smtp-relay.corp.example.com
```

### Network Architecture

```text
Outbound traffic from GKE is routed through the corporate Squid Proxy and NAT Gateway before reaching the on-premises Exchange environment.

The NAT Gateway uses the following source IP pool:
10.100.0.0/18

The Exchange server should see the translated NAT source IP address when receiving SMTP connections.
```

### Exchange Integration Requirements

```text
- API Endpoint: api.prod.example.com
- SMTP Endpoint (Server Name): smtp-relay.corp.example.com
- Service Name: SMTP Relay
- Client Identity (EHLO Name): mail-client.example.com
- SMTP Source IP Pool: 10.100.0.0/18
- Service Account: api-prod-mail-svc@corp.example.com
- Mailbox: <api-notification@example.com>
- Sender Address: <api-notification@example.com>
- TLS: Enabled
- Reply Capability: Not required
```

### Clarifications Required

1. In this form, does "Server Name" mean the SMTP Endpoint we connect to
   (e.g. smtp-relay.corp.example.com), or our own client identity / EHLO name?
2. In this form, does "Service Name" mean the service type (SMTP Relay / SMTP
   Submission / SMTP), an AD Service Account, an Entra ID Service Principal
   (OAuth app registration), or an Exchange-side Service/Connector?
   Which format do you expect (enum value / sAMAccountName / UPN / GUID)?
3. Which SMTP endpoint, port and authentication mechanism should the application use?
4. Does the mail system require a specific EHLO FQDN for the client? If so, is it
   assigned by the mail team, and must it have forward AND reverse DNS records
   aligned with the NAT egress address?
5. Can Exchange authorize the application based on the NAT source IP subnet?
6. Does the Exchange team require a dedicated Receive Connector for this application?
7. Which Permission Group must the service account be added to, and does it need
   "Send As" on the shared mailbox api-notification@example.com?

---

## 7. 最终结论

本次申请可归纳为下表：

| 项目 | 最终设计 |
| --- | --- |
| API Endpoint | `api.prod.example.com` |
| SMTP Endpoint (Server Name, 模型 A) | `smtp-relay.corp.example.com` |
| Service Name | `SMTP Relay` |
| Client Identity (EHLO Name) | `mail-client.example.com` |
| Service Account (Permission Identity) | `api-prod-mail-svc@corp.example.com` |
| Workload | GKE Private API |
| Egress Proxy | Squid |
| NAT Source Pool | `10.100.0.0/18` |
| Exchange | On-premises |
| Network Authorization | NAT Source IP Allowlist |
| SMTP Security | TLS / STARTTLS |
| Sender | 专用 Application Mailbox |

有两个决定性事项不能忽略：

- ❌ 不要把 API Ingress IP、Pod IP 或 GKE Node IP 填成 Exchange 的授权 IP。应以 **Exchange 实际看到的 NAT Source IP** 为准。
- ⚠️ 确认 Squid 是否真的支持 SMTP 转发方式。**普通 HTTP Proxy 并不等同于 SMTP Relay。**

### 官方参考资料

- Microsoft Exchange – Receive connectors
- Microsoft Exchange – Set-ReceiveConnector
- Microsoft Exchange – New-ReceiveConnector
- Squid – Access Controls

---

> **建议**：本次 Exchange 工单以 **应用 FQDN + NAT Source IP Pool + 专用发件邮箱** 为核心申请内容。
> 这样能够把 GKE 内部的动态 Pod 生命周期与 Exchange 的网络授权解耦，后续应用扩容、滚动更新都不需要频繁修改 Exchange 配置。
