# 网格（Service Mesh）

GCP 服务网格方向的工程笔记：**Cloud Service Mesh（ASM）/ Istio** 的安装与调试、**跨项目网格**、**授权与 mTLS 策略**、**Ambient（无 sidecar）模式**探索，以及 **Gloo Mesh Enterprise** 的选型对比。

共 **247** 个文件（其中 **114** 个 Markdown），内容集中在 [asm/](asm/) 一个子目录下，其余为架构图（HTML/SVG）与 YAML 清单。

## 子目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [asm/](asm/) | ASM / Istio 全量资料：安装与控制面对比、跨项目网格、ServiceEntry 与授权策略、Ambient 与 Gloo 探索 | 247（114） |

### asm/ 下的子目录

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [asm/k8s-gateway-ambient/](asm/k8s-gateway-ambient/) | **最大的专题**：K8s Gateway API + Ambient 模式，从 sidecar→ambient 迁移、waypoint 设计、revision 升级到 ztunnel mTLS 与证书轮换 | 96（42） |
| [asm/gloo/](asm/gloo/) | Gloo Mesh Enterprise 核心概念、Ambient 架构选型、GKE 安装与 step-by-step 部署（含完整 YAML） | 44（15） |
| [asm/diagram/](asm/diagram/) | 网格架构图：入口/出口流、sidecar 注入链路、命名空间隔离、CRD 关系等 | 17（1） |
| [asm/solo/](asm/solo/) | Solo.io Ambient Mesh 独立实验：新架构下 TLS/mTLS 的根本变化与安装步骤 | 13（5） |
| [asm/istio-egress/](asm/istio-egress/) | 基于 Egress Gateway 的 SaaS 出站控制全套 YAML（ServiceEntry → 路由 → mTLS DR → 授权策略 → NetworkPolicy） | 12（3） |
| [asm/no-mtls/](asm/no-mtls/) | 无 sidecar / 无 mTLS 的网关部署方案与 YAML | 9（3） |
| [asm/no-mtls-sidecar-yamls/](asm/no-mtls-sidecar-yamls/) | 纯网关路由 + TLS 终止的最小 YAML 集合 | 7（0） |
| asm/ 根目录 | 控制面对比、跨项目部署、调试与 trace、策略能力（AuthorizationPolicy / PeerAuthentication / ServiceEntry）等散篇 | 49（45） |

### k8s-gateway-ambient/ 下的实战案例

| 子目录 | 说明 | 文件数（md） |
|:---|:---|:---:|
| [asm/k8s-gateway-ambient/case-lex/](asm/k8s-gateway-ambient/case-lex/) | 公共出口（Public Egress）完整案例：命名空间、waypoint、NetworkPolicy、ServiceEntry 与 HTTPRoute 分析 | 27（8） |
| [asm/k8s-gateway-ambient/case-lex-intra-call/](asm/k8s-gateway-ambient/case-lex-intra-call/) | 命名空间内调用版本化 + mTLS 案例（含验证与拆除脚本） | 14（2） |
| [asm/k8s-gateway-ambient/upgrade/](asm/k8s-gateway-ambient/upgrade/) | Ambient 零停机升级策略探索 | 2（2） |
| [asm/k8s-gateway-ambient/values/](asm/k8s-gateway-ambient/values/) | istiod / cni / ztunnel 的 Helm values 基线 | 4（0） |

## 重点内容

| 文档 | 内容 |
|:---|:---|
| [asm/asm-mindmap.md](asm/asm-mindmap.md) | asm/ 目录 114 篇文档的知识点总览与 Mermaid 思维导图，**首选入口** |
| [asm/asm.md](asm/asm.md) | ASM 控制面安装方式对比：集群内控制面 vs Google 托管控制面 vs 多集群网格 |
| [asm/cross-project-mesh.md](asm/cross-project-mesh.md) | 跨项目 PSC NEG 打通后，在主项目引入 Cloud Service Mesh 的部署指南 |
| [asm/3.md](asm/3.md) | 跨项目 PSC NEG 实现方案（问题描述 → 目标 → 落地步骤） |
| [asm/asm-mtls-explorer.md](asm/asm-mtls-explorer.md) | Pod 间 mTLS 实现机制、ASM 与上游 Istio 差异、故障排查 |
| [asm/istio-context.md](asm/istio-context.md) | Istio Context Path 与 Request Path 一致性最佳实践 |
| [asm/authorizationPolicy-and-Peerauthentication.md](asm/authorizationPolicy-and-Peerauthentication.md) | 授权与双向认证策略的能力与用例 |
| [asm/ServiceEntry.md](asm/ServiceEntry.md) | ServiceEntry 的能力边界与用法 |
| [asm/k8s-gateway-ambient/README.md](asm/k8s-gateway-ambient/README.md) | Ambient 探索专题的目录说明与起点边界 |
| [asm/k8s-gateway-ambient/01-ambient-vs-sidecar.md](asm/k8s-gateway-ambient/01-ambient-vs-sidecar.md) | Ambient 与 sidecar 的本质差异与选型（ztunnel L4 mTLS + waypoint L7 策略） |
| [asm/gloo/gloo-concepts.md](asm/gloo/gloo-concepts.md) | Gloo Mesh Enterprise 核心概念与选型指南（含 Ambient 特性） |
| [asm/no-mtls/How-to-setup-istio-nosidecar.md](asm/no-mtls/How-to-setup-istio-nosidecar.md) | ASM 托管控制面下部署无 sidecar 的 Istio Ingress Gateway 完整步骤 |
| [asm/solo/solo.md](asm/solo/solo.md) | Solo.io Ambient Mesh：切到 Ambient 后资源与 mTLS 语义的变化 |

## 相关

- 上级分类：[GCP 知识库](../README.md)
- 兄弟分类：[网络（Network）](../network/README.md) · [安全（Security）](../security/README.md) · [架构决策记录（ADR）](../adr/README.md)
- 关联主题：[network/cross-project/](../network/cross-project/)（跨项目 PSC 架构，与本目录的网格部分强相关）
