# 「Etna」在网关语境下的候选与定位决策树

> 调研日期：2026-12-01
> 前提：[01-etna-census.md](01-etna-census.md) 已确认公开渠道无 Etna 网关。
> 本篇给出"你听到的那个词最可能是什么"以及**怎么快速自证**。

---

## 1. 候选清单（事实均已于 2026-12-01 核验）

| 候选 | 仓库 / 站点 | 官方描述 | 规模 | 许可 |
|---|---|---|---|---|
| **Envoy Gateway** | `envoyproxy/gateway` · gateway.envoyproxy.io | "Manages Envoy Proxy as a Standalone or Kubernetes-based Application Gateway" | 3177★ | Apache-2.0 |
| **Kong** | `Kong/kong` · konghq.com | "🦍 The API and AI Gateway" | 44433★ | Apache-2.0 |
| **Higress** | `higress-group/higress` · higress.ai | "🤖 AI Gateway \| AI Native API Gateway" | 9889★ | Apache-2.0 |
| **Gateway API** | `kubernetes-sigs/gateway-api` · gateway-api.sigs.k8s.io | "next iteration of composite service (e.g. Ingress) and load balancing APIs" | 3059★ | Apache-2.0 |
| **Envoy AI Gateway → Agent Router** | `envoyproxy/ai-gateway` **已重定向** → `theagentrouter/agent-router` · theagentrouter.ai | "Manages Unified Access to Generative AI Services built on Envoy Gateway" | 2470★ | Apache-2.0 |
| **Gloo** | `solo-io/gloo` · docs.solo.io | "The Cloud-Native API Gateway and AI Gateway" | 173★ | Apache-2.0 |
| **Vulcain**（火山系命名参考） | `dunglas/vulcain` | "Fast and idiomatic client-driven REST APIs"（Symfony / API Platform 生态，**非网关**） | 3594★ | MIT |

> ★ 数为当日快照，会变化；引用时请注明日期。

**注意 "Envoy AI Gateway" 已经改过名**（仓库重定向到 `theagentrouter/agent-router`），
这本身就是"名字对不上"的常见来源之一。

---

## 2. 定位决策树

```
听到 "Etna 是网关"
        │
        ├─ 上下文出现 Istio / Envoy / xDS / Go 控制面？
        │      → 几乎肯定是 Envoy Gateway（或 Higress：Higress = Istio + Envoy 内核）
        │
        ├─ 上下文出现 "AI Gateway / LLM / 模型路由 / token 计量"？
        │      → Envoy AI Gateway（现 Agent Router）或 Higress 的 AI 能力
        │
        ├─ 上下文出现 "Zero Trust / ZTNA / 远程接入 / 替代 VPN"？
        │      → 说的是 ZTNA（Zero Trust Network Access），不是 Etna
        │
        ├─ 上下文出现 "HTTPRoute / GatewayClass / Gateway API / 多入口灰度"？
        │      → Gateway API 生态；本仓库 no-gateway/ 那 30+ 篇讲的就是这套
        │
        ├─ 上下文出现 "插件 / Lua / OPA / 限流 / 鉴权插件链"？
        │      → Kong
        │
        └─ 上下文只有 "内部平台 / 另一个组的项目 / 架构图角落里的字"
               → 私有项目或口误，公开渠道无可查线索。
                  此时最有效的动作是回到出处（文档 / 截图 / 聊天记录）拿上下文，
                  而不是继续全网搜。
```

---

## 3. 怎么自证（每个候选 30 秒）

```bash
# 看仓库真实身份（gh 已登录，最可靠）
gh repo view envoyproxy/gateway --json nameWithOwner,description,stargazerCount,homepageUrl,licenseInfo
gh repo view higress-group/higress --json nameWithOwner,description,stargazerCount
gh repo view theagentrouter/agent-router --json nameWithOwner,description,stargazerCount

# 看是不是"看起来像网关"：关键信号 = 有没有 Gateway API 的 CRD
gh search code 'GatewayClass' --repo envoyproxy/gateway --limit 5 --json path
gh search code 'GatewayClass' --repo higress-group/higress --limit 5 --json path

# 确认重定向关系（老名字还在不在）
curl -s -o /dev/null -w '%{http_code} %{url_effective}\n' -L https://github.com/envoyproxy/ai-gateway
```

**判定"是不是 Gateway 项目"的三条硬信号**：

1. 声明 / 实现 **Gateway API**（`Gateway`、`GatewayClass`、`HTTPRoute` 等 CRD）
2. 数据面是 **Envoy / NGINX / OpenResty** 之类的高性能代理
3. 面向**南北向**（公网入口）或**东西向**（服务间）流量治理，
   而不是单纯的反向代理配置（后者更像 Ingress Controller）

---

## 4. 与本仓库既有内容的关系

本仓库 `gateway/` 已有的主线（见 [../gateway-mindmap.md](../gateway-mindmap.md)）：

- `no-gateway/`：**Gateway 2.0 模式** —— 把 API 版本控制与平滑切换下沉到路由层，
  多入口并存 + 按标签灰度，不依赖"改配置 → 滚动发布"
- `kong/`：CP/DP 职责、插件与鉴权、零停机升级、错误分析、OpenTelemetry
- `higress/`：Higress 概览（Istio + Envoy 内核的云原生网关）
- `docs/`：网关通用设计、Gateway 配额

**Etna 若真是某个新网关，落点就是这棵树里**：
先判断它是**数据面内核**（Envoy / NGINX）、**控制面 API**（Gateway API 风格 CRD），
还是**流量治理能力**（灰度 / 配额 / 鉴权 / 可观测）。
三选一，就能对号入座到已有笔记，而不必从零读代码。
