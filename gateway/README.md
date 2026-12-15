# Gateway

网关（Gateway）相关知识库：产品对比（Kong / Higress）、Gateway 2.0 无网关模式、
Gateway API 通用设计与配额，以及疑难名词考证（Etna）。

## 目录结构

```
gateway/
├── README.md          # 本说明文件
├── gateway-mindmap.md # 整个目录的知识点分析与 MindMap
├── concepts/          # 网关核心概念（Transform / Logging）
├── docs/              # 网关通用设计与配额
├── etna/              # Etna 名词考证（公开渠道无此网关项目）
├── higress/           # Higress（Istio + Envoy 内核的云原生网关）
├── kong/              # Kong（docs / kongdp / scripts）
└── no-gateway/        # Gateway 2.0 无网关模式（diagram / version-control）
```

## 子目录内容

| 目录 | 内容 |
|---|---|
| `concepts/` | 网关核心概念：[Transform（报文转换）](concepts/transform.md)、[Logging（网关日志）](concepts/logging.md)、[Circuit Breaker（熔断）](concepts/circuit-breaker.md)、[各平台能力对照](concepts/implementations-comparison.md) |
| `docs/` | 网关通用文档：`Design.md`（网关设计原则与模式）、`gke-gateway-quota*.md`（配额）、`current-q.md` |
| `etna/` | ["Etna" 考证笔记](etna/README.md)：考证报告、网关候选决策树、调研方法论 |
| `higress/` | `Higress.md`（概览）、`README.md` |
| `kong/` | `docs/`（30+ 篇实战）、`kongdp/`（数据面脚本）、`scripts/` |
| `no-gateway/` | Gateway 2.0 模式：架构、TLS 终止、路由转写、版本控制与平滑切换 |

## 快速检索

- 网关设计原则 → `docs/Design.md`
- Transform / Logging / 熔断 是什么 → [concepts/README.md](concepts/README.md)
- 某平台能不能改 body / 怎么记日志 → [concepts/implementations-comparison.md](concepts/implementations-comparison.md)
- 无网关方案 → `no-gateway/`
- Kong 实战排障 → `kong/docs/`
- "Etna 是什么" → [etna/README.md](etna/README.md)
