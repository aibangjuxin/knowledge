# Etna 考证笔记（Gateway 视角）

> 调研日期：2026-12-01
> 结论一句话：**公开渠道不存在名为 `Etna` 的网关 / Gateway 项目**；技术圈里叫 "Etna" 的东西有 10+ 个，但没有一个是网关。

## 这个目录在做什么

用户线索只有两个字："Etna" + "应该是 Gateway 相关"。
本目录把这次考证过程沉淀下来，包含三篇：

| 文档 | 内容 |
|---|---|
| [01-etna-census.md](01-etna-census.md) | **考证报告**：结论、逐条证据（可复现命令）、技术界所有叫 Etna 的项目清单 |
| [02-gateway-candidates.md](02-gateway-candidates.md) | **网关语境下的候选与定位决策树**：如果那个 "Etna" 其实是别的东西，最可能是哪些 |
| [03-research-playbook.md](03-research-playbook.md) | **考证方法论**：10 分钟确认一个陌生网关项目的流程 + 本机检索通道可用性矩阵 |

## 核心结论

1. **没有 Etna 网关。** GitHub / GitLab / Docker Hub / PyPI / npm / crates.io / pkg.go.dev /
   Hacker News / Wikipedia / Bing 系索引（rightdao）全部无果；精确短语 `"Etna" "API gateway"`
   在 Bing 系索引中**零结果**。
2. **Etna 是个高度"重名"的词。** 火山（Mount Etna）、Tinkoff 的时间序列库 ETNA、
   Vivante GPU 驱动 etnaviv、Avalanche 的 Etna 升级、Datadog 的 etna-workloads、
   npm 的 `etna` 内存 NoSQL、UCSF 的火山数据集、法国的 ETNA 学校……
   任何一个都可能被人误当成"某个技术项目"。
3. **最可能的口误 / 混淆来源**（按概率排序）：
   - **Envoy** / **Envoy Gateway**（听音最接近，且确实是网关）
   - **Envoy AI Gateway** —— 该仓库已迁移为 **theagentrouter/agent-router**（站点 theagentrouter.ai）
   - **ZTNA**（Zero Trust Network Access，零信任接入，也常被叫"网关"）
   - 某个**内部项目代号**（火山系命名是基础设施项目的常见习惯）

## 一句话行动项

想继续推进，只需要补一个信息：**"Etna" 出现在哪**（哪篇文档 / 哪个截图 / 谁的博客 / 什么上下文）。
有了出处，定位就变成一次精确检索，而不是全网碰运气。
[01-etna-census.md](01-etna-census.md) 末尾给了"拿到出处后怎么查"的操作清单。
