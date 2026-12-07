# TLS 1.0 扫描发现核查报告

> 归属目录：`safe/ssl/` · 相关文档：[docs/cipher-suites-explained.md](./docs/cipher-suites-explained.md)、[docs/tls-handshake-explained.md](./docs/tls-handshake-explained.md)、[../cwe/cwe-326.md](../cwe/cwe-326.md)、[../cwe/cwe-319.md](../cwe/cwe-319.md)
>
> 脱敏说明：本文档中的域名、解析 IP、组织名称均已替换为通用占位符，保留了原有的域名层级拓扑与可读性；实测方法、握手结果、套件结论与验证边界未作改动。

**目标**：`https://example-apiname1.staging.business.us.example.com/`（解析 IP：`203.0.113.10`，单 A 记录）
**核查时间**：2026-12-07（UTC 10:42–10:50）
**核查方式**：外部网络主动探测，OpenSSL 3.0.22 / curl 7.88.1 逐版本强制握手 + 逐套件枚举
**核查结论**：**该漏洞在当前公网端点上未复现，报告所述的“TLS 1.0 被支持”与实测结果不符。**

---

## 一、核心结论

| 项目 | 报告声称 | 实测结果 | 判定 |
|---|---|---|---|
| TLS 1.0 支持 | 支持（存在风险） | **服务器直接拒绝**，返回 `alert protocol version`（Alert 70） | ❌ 不成立 |
| TLS 1.1 支持 | — | **服务器直接拒绝**，返回 `alert protocol version`（Alert 70） | ✅ 已禁用 |
| TLS 1.2 | 建议启用 | 正常协商 | ✅ |
| TLS 1.3 | 建议启用 | 正常协商 | ✅ |
| BEAST 攻击面 | 可被利用 | 无 CBC 套件，仅 AEAD 套件 | ❌ 不成立 |
| PCI DSS 合规 | 2018-06-30 起不合规 | 已满足“禁用 TLS 1.0”要求 | ✅ 合规 |

**报告中的“actions: disable TLS 1.0 and replace it with TLS 1.2 or higher”——该整改动作在当前端点上已经落实，无需再次变更。**

---

## 二、实测证据

### 2.1 协议版本协商

| 协议 | 握手结果 | 服务端返回 | 说明 |
|---|---|---|---|
| TLS 1.0（带 SNI） | 失败 | `tlsv1 alert protocol version` (alert 70) | 服务端主动拒绝 |
| TLS 1.0（无 SNI / IP 直连） | 失败 | `tlsv1 alert protocol version` (alert 70) | 排除 SNI 差异 |
| TLS 1.1（带 SNI） | 失败 | `tlsv1 alert protocol version` (alert 70) | 已禁用 |
| TLS 1.2 | **成功** | `ECDHE-RSA-CHACHA20-POLY1305` | 前向安全 |
| TLS 1.3 | **成功** | `TLS_AES_256_GCM_SHA384` | 前向安全 |

> **关键点**：Alert 70（`protocol_version`）是**服务端**在收到 ClientHello 后主动发出的拒绝报文，而非客户端侧能力限制或网络超时。为排除客户端 OpenSSL 3.0 安全级别（SECLEVEL）的影响，已额外用 `curl --tlsv1.0 --tls-max 1.0 --ciphers 'ALL:@SECLEVEL=0'` 复测，同样得到服务端的 `tlsv1 alert protocol version`——证明拒绝来自服务器，而非本地策略。

### 2.2 密码套件（TLS 1.2）

| 套件 | 结果 | 安全评价 |
|---|---|---|
| `ECDHE-RSA-AES128-GCM-SHA256` | ✅ 支持 | AEAD + 前向安全 |
| `ECDHE-RSA-AES256-GCM-SHA384` | ✅ 支持 | AEAD + 前向安全 |
| `ECDHE-RSA-CHACHA20-POLY1305` | ✅ 支持 | AEAD + 前向安全 |
| `AES128-SHA` / `AES256-SHA`（CBC） | ❌ 拒绝（`handshake failure`, alert 40） | **BEAST 攻击面不存在** |
| `ECDHE-RSA-AES128-SHA` / `ECDHE-RSA-AES256-SHA`（CBC） | ❌ 拒绝 | 同上 |
| `DES-CBC3-SHA`（3DES） | ❌ 拒绝 | 排除 SWEET32 |
| `RC4-SHA` / `RC4-MD5` | ❌ 拒绝 | 排除 RC4 偏差攻击 |
| `NULL-SHA` / `EXPORT` 系列 | ❌ 拒绝 | 无降级风险 |
| `DHE-RSA-*` | ❌ 拒绝 | 静态 RSA 密钥交换已禁用 |

TLS 1.3 三种标准套件（`AES_128_GCM`、`AES_256_GCM`、`CHACHA20_POLY1305`）全部支持。

### 2.3 证书与握手安全性

| 检查项 | 结果 |
|---|---|
| 证书主体 | `CN = example-apiname1.staging.business.us.example.com`，O = Example Group Services Limited |
| SAN | `DNS:example-apiname1.staging.business.us.example.com` — 与访问主机名**完全匹配** |
| 签发机构 | DigiCert Global G2 TLS RSA SHA256 2020 CA1 → DigiCert Global Root G2 |
| 有效期 | 2026-10-08 至 2027-04-24（当前有效，剩余约 4.5 个月） |
| 密钥/签名 | RSA 2048 / RSA-SHA256 |
| 证书链验证 | `Verify return code: 0 (ok)`，三级链完整 |
| 密钥交换 | X25519（253 bit），具备前向安全性 |
| 安全重协商 | 支持（`Secure Renegotiation IS supported`） |
| TLS 压缩 | 已禁用（`Compression: NONE`，排除 CRIME） |
| 无 SNI 访问 | 仍返回同一张证书并正常协商 TLS 1.3，无证书混淆 |

### 2.4 服务端架构

- 端口 80 明文返回 `HTTP/1.1 503 Service Unavailable`，`server: istio-envoy`。
- 该端点为 **Istio/Envoy 网关**（部署于 Google Cloud，`203.0.113.10`），根路径 `/` 无业务内容（HTTPS 下返回空响应）。
- 端口 80 未配置 301 跳转至 HTTPS，但因不承载任何业务内容（固定 503），实际不存在明文降级窃听风险。

---

## 三、为什么扫描器会报出这个漏洞

报告与实测不符，通常有以下几种原因，建议按顺序排查：

1. **扫描目标与公网入口不一致（最可能）**。`staging` 为预生产环境，Invicti 扫描器很可能部署在组织内网，命中的是**内部 Ingress / 内部负载均衡 / 源站 Pod**，而非这台面向公网的 Envoy 网关。内网入口若未同步 TLS 策略，TLS 1.0 仍可能开启。
2. **扫描时间早于修复**。证书为 2026-10-08 新签发，若扫描发生在近期 TLS 策略变更之前，属历史遗留结果。
3. **扫描器误判 / 指纹误报**。部分扫描器在握手超时或中间设备干扰时，会将“未知协议状态”标记为“支持旧协议”；此问题在 Invicti/Nessus 类工具中并不罕见。
4. **命中了其他端口或同 IP 上的其他监听器**。当前主机仅开放 80/443，443 已确认无 TLS 1.0。

---

## 四、建议处置

**针对该漏洞工单：**

1. 建议以**“无法复现 / 已修复”**关闭，前提是确认扫描器的实际扫描目标与本报告的公网端点为同一资产。
2. 若扫描器指向内网入口，需在**内网 Ingress / 源站**上复核并单独整改（Envoy/Istio 的 `min_protocol_version` 应设为 `TLSv1_2`，Istio `MeshConfig` 或 Gateway `tls.minProtocolVersion`）。
3. 建议向扫描方索取**扫描时间、扫描源 IP、目标 IP/端口**三项信息，用于比对资产一致性。

**复现命令（供内部复核使用）：**

```bash
# 预期：服务端返回 alert protocol version (70)
openssl s_client -connect example-apiname1.staging.business.us.example.com:443 \
  -servername example-apiname1.staging.business.us.example.com -tls1 </dev/null

# 预期：成功协商 TLSv1.3
openssl s_client -connect example-apiname1.staging.business.us.example.com:443 \
  -servername example-apiname1.staging.business.us.example.com -tls1_3 </dev/null
```

---

## 五、附带的观察项（非本工单范围）

| 观察 | 说明 | 建议 |
|---|---|---|
| 端口 80 未跳转 HTTPS | 返回 503 而非 301 | 低优先级；若未来 80 承载内容需补跳转 |
| 证书剩余有效期约 4.5 个月 | 到期日 2027-04-24 | 确认自动续期正常 |
| HSTS 响应头 | **未能验证**——根路径返回空响应，无 HTTP 头可读取 | 建议在真实业务路径上确认 `Strict-Transport-Security` 配置 |

---

## 六、结论与验证边界

**结论**：在本次核查的公网端点上，**TLS 1.0 与 TLS 1.1 均已被服务端明确拒绝，TLS 1.2/1.3 正常工作，且仅提供 AEAD 强套件**。报告描述的 TLS 1.0 风险、BEAST 攻击面与 PCI DSS 不合规三项判断，在该端点上均不成立。报告要求的整改动作已处于完成状态。

**验证边界（请注意）**：

- 本次核查为**外部网络视角**，仅覆盖 `203.0.113.10` 的 80/443 端口；**未覆盖**组织内网入口、源站后端、其他端口及同一环境下的其他主机。
- 若 Invicti 扫描目标为内网地址或非本 IP，则本报告结论不能直接用于关闭该工单，需在对应资产上另行验证。
- HSTS 及应用层安全头因根路径无响应内容而未能验证。
