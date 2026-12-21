# Exchange Application Integration 申请方案（GKE API → Squid → NAT → On-prem Exchange）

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
| Server Name | `mail-api.prod.example.com` | 建议使用稳定的应用逻辑 FQDN；= **主机身份**，详见 [2.3](#23-server-name-与-service-nameservice-account-name-的区别) |
| IP Address | 按 Exchange 团队要求填写 | 如果要求具体 IP，提供 NAT 出口 IP |
| IP Range | 留空 | 避免和 Subnet 重复 |
| IP Subnet | `10.100.0.0/18` | 需确认该地址池是 Exchange 实际看到的源地址范围 |
| Shared Mailbox Name/s | `<api-notification@example.com>` | 应用使用的共享邮箱 |
| Service Account Name/s | `api-prod-mail-svc@corp.example.com` | 实际的 Exchange / AD 服务账号；= **权限主体**，详见 [2.3](#23-server-name-与-service-nameservice-account-name-的区别) |
| Client ID / App ID | 实际 OAuth Client ID | 如果使用 OAuth 应用认证 |
| Reply Capabilities | No | 只发送通知邮件时 |
| From Address | `<api-notification@example.com>` | 固定发件地址 |
| TLS | Yes | 使用 SMTP TLS / STARTTLS |
| Message Routing | SMTP Relay / 内部邮件路由 | 以表单实际选项为准 |

下面解释几个需要特别注意的地方。

### 2.1 Server Name

建议使用：

```text
mail-api.prod.example.com
```

而不是：

```text
api.prod.example.com
```

**原因**：建议将 API 的业务入口和 SMTP 发送身份分开。

| 名称 | 用途 |
| --- | --- |
| `api.prod.example.com` | 用户访问 API |
| `mail-api.prod.example.com` | Exchange 申请中的逻辑应用名称 |
| `10.100.0.0/18` | SMTP 网络出口地址池 |

> `mail-api.prod.example.com` 是建议使用的命名，**并不要求**你一定要为它创建独立服务器。

如果 Exchange 要求它作为 SMTP EHLO 名称，那么应用也应该配置对应的 SMTP 客户端身份：

```text
EHLO mail-api.prod.example.com
```

但是要注意：

- `Server Name` 字段是否必须与 EHLO 一致，需要 Exchange 团队确认。
- Microsoft Exchange 的 Receive Connector 也有自己的 FQDN 配置，那是**服务器向客户端展示的身份**，不要与客户端发送的 EHLO 混淆。（Microsoft Learn）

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

### 2.3 Server Name 与 Service Name（Service Account Name）的区别

「Exchange Application Integration」这类表单里经常同时出现 `Server Name` 和 `Service Name`
（或 `Service Account Name/s`）两个字段，字面都像「名字」，但它们属于**完全不同的身份层**。

| 维度 | Server Name | Service Name / Service Account Name |
| --- | --- | --- |
| 它回答的问题 | 「这台发信服务器**叫什么**？」 | 「这台服务器**以谁的身份**发信？」 |
| 身份层 | 网络 / 协议层（主机身份） | 目录 / 权限层（主体身份） |
| 典型格式 | FQDN：`mail-api.prod.example.com` | AD 账号：`api-prod-mail-svc` 或 UPN：`api-prod-mail-svc@corp.example.com` |
| 协议体现 | `EHLO/HELO` 名字、TLS 证书 hostname 校验、DNS 正向 + 反向解析 | `AUTH` 用户名、SASL / XOAUTH2 的 subject、OAuth Client ID → Service Principal |
| Exchange 侧落地 | Receive Connector 的 `Fqdn`、连接来源服务器标识、证书匹配 | Authentication mechanism、Permission Group、`Send As` 授权、共享邮箱映射 |
| 需要 DNS 吗 | 通常需要：A 记录 + PTR 反查 | 不需要 |
| 变更触发场景 | 换机房 / 换机器 / 换出口 IP | 换认证方式 / 轮换凭据 / 账号迁移 |
| 能否留空 | 一般必填 | 匿名 relay 场景才可留空 |

**一句话记法**：

> `Server Name` 决定「网络上看你是谁」，`Service Name` 决定「权限上你是谁」。
> 两者是**多对多**关系：一个 Server Name 可以挂多个服务账号，同一个服务账号也可以被多套应用共用。

#### 2.3.1 Server Name 具体被用在哪

1. **SMTP 会话身份** —— 客户端在 `EHLO` 时声明的域名，Exchange 侧记录为连接来源。
2. **TLS 校验** —— STARTTLS 下客户端按 Server Name 校验服务器证书 SAN；
   反向由 Exchange 按「源 IP + Server Name」匹配 Receive Connector 的 `Fqdn`。
3. **反向 DNS / 声誉检查** —— Exchange 的 IP 信誉检查会做 PTR 反查，结果应与 Server Name 一致，
   否则可能被判为「冒名发信」而拒收或打上垃圾邮件标记。
4. **日志与审计** —— 连接日志、传输日志、消息追踪里出现的是这个名字。

因此它必须是**真实存在且可解析的 FQDN**：不能填 IP、不能带 URL scheme、不能带下划线。

> 如果只想申请一个「逻辑名」而不建 A 记录，必须先与 Exchange 团队确认是否会做 DNS 校验，
> 否则会出现「申请通过但连接被拒」的典型坑。

#### 2.3.2 Service Name / Service Account 具体被用在哪

1. **认证** —— SMTP AUTH 用它；或 OAuth 模式下由 Client ID 换 Token，Token 内携带该账号的 UPN。
2. **发件权限** —— 该账号需要对共享邮箱拥有 `Send As`，否则 `MAIL FROM:<共享邮箱>` 会被拒：
   `550 5.7.1 Access denied`。
3. **Permission Group** —— 如果 Receive Connector 的 Authentication 限定了 `Authenticated users`
   以外的组，账号必须被加入该组，否则认证通过但发信仍被拒。
4. **审计归属** —— Exchange 审计日志里「谁发的」记的是这个账号，而不是 Server Name。

**三个容易混的概念**：

| 概念 | 是什么 | 表单里对应哪个字段 |
| --- | --- | --- |
| Service Account（AD 账号） | 登录凭据，机器可用的 AD 账号 | `Service Account Name/s` |
| Service Principal（Entra ID / Azure AD） | OAuth 应用注册对象，有 GUID | `Client ID / App ID` |
| Exchange Service / Receive Connector | Exchange 服务端对象（负责收信） | `Message Routing` |

三者的关系：Service Principal 拿到 Token → Token 里带着 Service Account 的 UPN →
Exchange 用 UPN 匹配权限并记审计。**两者通常成对出现，缺一不可。**

#### 2.3.3 在应用侧怎么落地（JavaMail 示例）

```properties
# --- Server Name 侧 ---
mail.smtp.host = exchange.prod.example.com        # Exchange 服务器地址（注意：不是 Server Name）
mail.smtp.port = 587
mail.smtp.starttls.enable = true
mail.smtp.localhost = mail-api.prod.example.com   # EHLO 声明的名字 = Server Name
mail.smtp.ssl.trust = exchange.prod.example.com   # 校验证书的 hostname

# --- Service Account 侧 ---
mail.smtp.auth = true
mail.smtp.username = api-prod-mail-svc@corp.example.com   # Service Account
mail.smtp.password = <secret>
mail.smtp.from = api-notification@example.com               # 需要该账号对共享邮箱有 Send As
```

**排查口诀**：

| 现象 | 大概率原因 |
| --- | --- |
| `EHLO` 阶段被拒、TLS hostname mismatch | **Server Name** 填错 / 没建 A 记录或 PTR |
| `AUTH` 阶段 `535 Authentication failed` | **Service Name** 填错、账号未开通或凭据过期 |
| `MAIL FROM` 阶段 `550 5.7.1 Access denied` | Service Account 缺 `Send As` 权限，或未加入 Permission Group |

#### 2.3.4 填表速查（字段 ↔ 作用点 ↔ 典型报错）

| 表单字段 | 应填 | 生效作用点 | 填错的典型报错 |
| --- | --- | --- | --- |
| Server Name | `mail-api.prod.example.com` | EHLO / TLS / DNS | TLS hostname mismatch、连接被 Receive Connector 拒绝 |
| Service Account Name/s | `api-prod-mail-svc@corp.example.com` | AUTH / `Send As` 授权 | 535 Authentication failed、550 5.7.1 Access denied |
| Shared Mailbox Name/s | `api-notification@example.com` | From 地址 | 550 Sender not allowed |
| IP Subnet | `10.100.0.0/18` | Receive Connector `RemoteIPRanges` | 连接超时 / 被防火墙丢弃 |
| Client ID / App ID | OAuth Client ID | Token 换取 | invalid_client / unauthorized_client |

#### 2.3.5 需要向 Exchange 团队确认的两个歧义点

1. 表单上的 `Service Name` 到底指 **AD Service Account**、**Entra ID Service Principal**，
   还是 Exchange 侧的 **Service / Connector**？三者格式完全不同
   （`svc-name` / GUID / 完整 DN 路径），填错格式可能被表单校验拒绝，或建出无效对象。
2. `Server Name` 是否强制要求「正向 + 反向 DNS 均可解析」？若只做展示用途，
   可以申请纯逻辑名，但要在申请备注里写明「暂无 A 记录」。

### 2.4 场景：发送方不是「服务器」，而是 GKE 里的 Pod

**背景**：应用是 GKE 里的 Deployment / Pod，没有固定主机、没有固定 IP，出网还要经过 Squid + NAT。

**核心结论**：

> Server Name 不是「机器名」，而是**一段稳定的逻辑身份 + 一条 DNS 契约**。

RFC 5321 §4.1.1.1 要求 EHLO / HELO 传的是**域名**（不能是裸 IP，也不能是集群内部名）；
§4.1.4 进一步给出反向解析（FCR）要求：这个域名最好能解析回**发送方的 IP 地址**。

而本场景中 Exchange 看到的发送方 IP 是 **NAT 出口 IP**，不是 Pod IP。所以判据只有一条：

> **Exchange 看到的源 IP（做 PTR 反查）必须与 Server Name 对得上。**

#### 2.4.1 三种可选方案

| 方案 | Server Name 填什么 | DNS 要求 | 优点 | 缺点 |
| --- | --- | --- | --- | --- |
| A | NAT 出口设备的真实 FQDN | 已有 A + PTR | 天然满足 RFC，声誉检查直接通过 | 名字是网络设备名，业务语义弱 |
| B ✅ | 专用逻辑名 `mail-api.prod.example.com` | A 记录 → NAT 出口 IP，**且该 NAT 出口 IP 的 PTR 也要设成同一个名字** | 语义清晰、稳定、与 Pod 生命周期解耦 | 需要网络团队配合改两条 DNS（正向 A + 反向 PTR） |
| C | 纯逻辑名，不落 DNS | 无 | 申请快 | Exchange 若做 DNS / PTR 校验会被拒，需团队书面确认 |

> 方案 B 的关键是**正反向对齐**：`mail-api.prod.example.com` 的 A 记录指向 NAT 出口 IP，
> 且 NAT 出口 IP 的 PTR 反查也返回 `mail-api.prod.example.com`。两边对不上，声誉检查照样会挂。

**绝对不要**：

| 错误填法 | 为什么不行 |
| --- | --- |
| Pod 自身 hostname，如 `api-7d9f8b-x2k4.prod.svc.cluster.local` | 每次滚动更新都变；集群内 DNS 外部解析不了；RFC 5321 的要求不满足 |
| 裸 IP 地址 | RFC 5321 要求传域名（或 address literal 形式），Exchange 侧常直接拒绝或降级处理 |
| `api.prod.example.com`（用户访问 API 的入口） | 它指向 Ingress / 外部 LB，与 SMTP 源 IP 无关，反查对不上 |

#### 2.4.2 关键澄清：Server Name ≠ 发件人域

| | Server Name | From Address / 发件域 |
| --- | --- | --- |
| 所属层 | SMTP 会话层（EHLO 声明） | 邮件内容层（信封发件人 + 头部） |
| 作用 | 连接授权、TLS、声誉反查、日志标识 | 收件人显示、SPF / DKIM 签名、退信处理 |
| 本方案取值 | `mail-api.prod.example.com` | `api-notification@example.com` |
| 两者关系 | 可以不同；DKIM 签名用的是**发件域**，与 Server Name 无关 | |

#### 2.4.3 应用侧必须显式覆盖 EHLO 名

JavaMail 默认用**本机 hostname**（即 Pod 名）做 EHLO：

```properties
mail.smtp.host = exchange.prod.example.com
mail.smtp.localhost = mail-api.prod.example.com   # 覆盖 Pod 默认 hostname = Server Name
mail.smtp.port = 587
mail.smtp.starttls.enable = true
```

不显式设置的话，Exchange 日志里会出现 `EHLO api-7d9f8b-x2k4`，随每次发布漂移，
既无法与申请单里的 Server Name 对上，也会触发反查失败。

#### 2.4.4 多副本 / 多出口时的取值规则

- 同一应用的所有副本（以及滚动更新期间的新旧 Pod）用**同一个** Server Name。
- 若有多个 NAT 出口 IP：要么统一把 PTR 都指向同一 Server Name；
  要么每个出口用不同 Server Name，并在 Exchange 侧登记 **Server Name → IP** 的对应关系。
- Pod 生命周期变化不应引起任何 Exchange 侧配置变更 —— 这是「逻辑名」方案的最大价值。

#### 2.4.5 写给 Exchange 团队的说明句

```text
The sending workload is a containerized application running in a private GKE
cluster; it has no dedicated server host. All SMTP egress is routed through the
corporate NAT Gateway, so the Exchange server observes the NAT source address.

The Server Name mail-api.prod.example.com is a stable logical identity for the
application, not a physical host name. Forward and reverse DNS for it are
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
mail.smtp.host = "exchange.prod.example.com";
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
- Application FQDN: mail-api.prod.example.com
- SMTP Source IP Pool: 10.100.0.0/18
- Service Account: api-prod-mail-svc@corp.example.com
- Mailbox: <api-notification@example.com>
- Sender Address: <api-notification@example.com>
- TLS: Enabled
- Reply Capability: Not required
```

### Clarifications Required

1. Can Exchange authorize the application based on the NAT source IP subnet?
2. Is the application FQDN required to have forward and reverse DNS records?
3. Does the Server Name need to match the SMTP EHLO identity?
4. Does the Server Name require forward AND reverse DNS records to exist?
5. In the form, does "Service Name" mean an AD Service Account, an Entra ID
   Service Principal (OAuth app registration), or an Exchange-side Service/Connector?
   Which format (sAMAccountName / UPN / GUID) do you expect?
6. Which SMTP endpoint, port and authentication mechanism should the application use?
7. Does the Exchange team require a dedicated Receive Connector for this application?
8. Which Permission Group must the service account be added to, and does it need
   "Send As" on the shared mailbox api-notification@example.com?

---

## 7. 最终结论

本次申请可归纳为下表：

| 项目 | 最终设计 |
| --- | --- |
| Application Identity (Server Name) | `mail-api.prod.example.com` |
| API Endpoint | `api.prod.example.com` |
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
