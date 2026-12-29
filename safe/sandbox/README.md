# Sandbox（沙箱 / chroot）最佳实践探索

> 探索主题：计算机领域里 **Sandbox / chroot** 的应用场景、隔离技术选型，以及
> 「给用户一个只能执行白名单命令（kubectl / helm / gcloud / curl / git / terraform）
> 的受限执行环境」这一具体场景的落地方法。
>
> 本目录为**知识沉淀型探索文档**，不是可直接投产的配置；所有示例需按自身环境评估后再用。

## 一句话结论

1. **chroot 不是安全边界**，它只是"文件系统的视图切换"。安全边界来自它与
   namespaces / capabilities / seccomp / Landlock / cgroup 的**组合**。
2. **"命令白名单"本身几乎不提供安全性**。真正的保护来自：
   *受限文件系统视图* + *非特权执行* + *系统调用过滤* + *网络出口控制* + *凭证最小化* + *审计*。
3. 对 `kubectl / helm / terraform / gcloud` 这类**带凭证的客户端**，沙箱的首要价值是
   **限制横向移动半径（blast radius）**，而不是防"用户逃逸到 root"。
   威胁模型必须写清楚，否则会做出一堆"看着安全、实际没拦住"的东西。

## 文档地图

| 文档 | 内容 |
|:---|:---|
| [docs/01-concepts-and-boundaries.md](docs/01-concepts-and-boundaries.md) | Sandbox 的三层含义、chroot 的能力与局限、与容器的继承关系、四类典型用途 |
| [docs/02-isolation-technologies.md](docs/02-isolation-technologies.md) | chroot/pivot_root、各类 namespace、cgroup v2、seccomp-bpf、Landlock、rlimit、LSM、gVisor/微型 VM 的对比表 |
| [docs/03-command-whitelist-sandbox.md](docs/03-command-whitelist-sandbox.md) | **核心文档**：白名单命令沙箱的分层设计、bwrap/nsjail/受限 rootfs 三种实现、git/kubectl/helm/terraform 的适配要点与攻击面、选型矩阵 |
| [docs/04-threat-model-and-escape.md](docs/04-threat-model-and-escape.md) | 经典 chroot 逃逸、路径与解释器注入、凭证/网络/资源侧逃逸、缓解措施对照表、逃逸测试用例 |
| [docs/05-reference-architectures.md](docs/05-reference-architectures.md) | 内部 DevOps 沙箱服务、K8s 多租户、CI Runner、策略执行点（OPA）、不可信代码执行五类架构 |
| [docs/06-best-practices-checklist.md](docs/06-best-practices-checklist.md) | 分层检查清单、反模式清单、验证方法、内核/发行版要求 |
| [docs/07-restricted-ops-sandbox.md](docs/07-restricted-ops-sandbox.md) | **受限运维操作沙箱（架构设计）**：目标与非目标、威胁模型与八类攻击面、能力模型 L0–L3、命令白名单工程实现、参考架构、方案选型、能做到什么程度、落地路线与验收标准 |
| [docs/08-roles-and-decisions.md](docs/08-roles-and-decisions.md) | **角色清单与决策归属**：10 个角色定义与职责边界、Q1–Q10 决策矩阵（A/R/C/I + 时限）、角色→能力档位映射、身份映射规则、审批流、逃逸事件角色链、例行节奏、落地检查清单 |
| [opa/README.md](opa/README.md) | **OPA 策略 Bundle（可运行）**：命令白名单的准入判定实现——Rego 策略、单元测试、示例输入、构建脚本 |
| [references.md](references.md) | 一手资料与链接（内核文档、bubblewrap/nsjail README、K8s 文档） |

## 目录结构

```
safe/sandbox/
├── README.md                       # 本文件：索引与核心结论
├── references.md                   # 一手资料链接
├── docs/
│   ├── 01-concepts-and-boundaries.md
│   ├── 02-isolation-technologies.md
│   ├── 03-command-whitelist-sandbox.md
│   ├── 04-threat-model-and-escape.md
│   ├── 05-reference-architectures.md
│   ├── 06-best-practices-checklist.md
│   ├── 07-restricted-ops-sandbox.md
│   └── 08-roles-and-decisions.md
└── scripts/
    ├── bwrap-sandbox.sh            # bubblewrap 实现（无 root，user namespace）
    ├── nsjail-sandbox.sh           # nsjail 实现（chroot/pivot_root + seccomp + cgroup）
    ├── nsjail-sandbox.cfg          # nsjail protobuf 配置示例
    ├── sandbox-rootfs-layout.md    # 极简 rootfs 构建说明
    └── k8s-sandbox-pod.yaml        # K8s 侧等价方案（PSS restricted + NetworkPolicy）
└── opa/                            # OPA 准入策略（可运行）
    ├── README.md
    ├── scripts/build.sh          # 构建 + 检查 + 测试 + 评估
    ├── bundle/
    │   ├── data/sandbox/config.json   # 策略即数据（白名单/命名空间/出网/审批）
    │   ├── policy/sandbox/            # action.rego + common/ + tools/
    │   └── tests/action_test.rego     # 21 条单元测试
    └── examples/                   # 示例输入（5 个）
```

## 阅读路径建议

- **只想落地一个白名单命令沙箱** → 直接看 [docs/03-command-whitelist-sandbox.md](docs/03-command-whitelist-sandbox.md)，
  再对照 [docs/06-best-practices-checklist.md](docs/06-best-practices-checklist.md) 自查。
- **要做方案选型/评审** → [docs/02-isolation-technologies.md](docs/02-isolation-technologies.md) + [docs/05-reference-architectures.md](docs/05-reference-architectures.md)。
- **担心"用户跑出沙箱"** → [docs/04-threat-model-and-escape.md](docs/04-threat-model-and-escape.md)。
- **要定"谁来拍板、谁审批、谁值班"** → [docs/08-roles-and-decisions.md](docs/08-roles-and-decisions.md)（角色清单 + 决策矩阵 + 审批流）。
- **想看可运行的准入策略代码** → [opa/README.md](opa/README.md)（OPA bundle，含测试与示例）。
- **要做"受限运维操作沙箱"的架构设计与立项** → [docs/07-restricted-ops-sandbox.md](docs/07-restricted-ops-sandbox.md)（含目标/非目标、攻击面枚举、选型、路线图、验收标准与待拍板点）。

## 边界声明

- 文档中的示例不含任何真实环境标识，示例项目名统一使用 `example-project` 一类占位符。
- 内核语义细节以 [references.md](references.md) 中的一手文档为准；本文写作时引用的一手资料
  已在 references 中标注了抓取时间（2026-12）。
