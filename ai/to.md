macOS 本地 AI 夜间自学习与知识库自动整理方案

> [!WARNING]
> **本文为原始提案（他人 AI 起草，2026-12-11 之前）。**
> 复核本机实测环境后，已重写为可执行版本：**[ai/nightly-plan.md](nightly-plan.md)**。
> 差异要点：不再新建 `nightly_ai.py` + 第二套 SQLite（复用 `rag/data/meta/index.db`）；
> 摘要模型从 `gemma4:e4b`(9.6GB) 改为 `gemma3:4b-rag`(3.3GB)；
> 报告输出从 `knowledge/reports/` 改到 `/Users/lex/git/nightly/`（本仓库是 public，AI 产物不宜直接入库）；
> 排程从 22:00 起改为 03:00（避开已有的 02:00 ingest 与 05:00 autoresearch）。
> 下方原文保留作为思路存档。

---


采用一种 Local AI + RAG + Scheduled Agent（本地 AI 智能体 + 知识库 + 定时任务） 的架构。

一个核心判断：

在晚上执行一套有目标、有输入、有输出、有记录的知识处理流水线。

这样，即使你购买的 AI Token Plan 每天有 10 个小时无法使用，你的 Mac mini 仍然可以利用本地开源模型完成大量工作。

我建议把需求分成三个独立任务：

- Daily Intelligence：每日工作总结——整理当天的聊天、技术问题、文档和工作记录。
- Knowledge Curation：知识库整理——自动分类、提取概念、建立知识关联、发现重复和过时内容。
- Knowledge Learning：知识库深度学习——让本地模型对已有知识库进行分主题学习，形成知识体系、技术专题和长期总结。

cronjob 
`grep -l -E "StartCalendarInterval|StartInterval" ~/Library/LaunchAgents/* /Library/LaunchAgents/* /Library/LaunchDaemons/* /System/Library/LaunchAgents/* /System/Library/LaunchDaemons/*`
/Users/lex/Library/LaunchAgents/com.lex.rag-autoresearch.plist
/Users/lex/Library/LaunchAgents/com.lex.rag-ingest.plist

这三个任务不需要全部依赖同一个模型，也不需要消耗你的付费 Token。

一、整体架构设计

我建议采用以下架构：

Mac mini — Night AI Worker

本地运行，不依赖付费 Token

输入数据层

Knowledge Base
/Users/lex/git/knowledge
/Users/lex/git/gcp

Markdown / PDF / YAML

Daily Activities

Chat / Notes / Git / Logs

Scheduler — macOS launchd

Local AI Processing ==> 我的本地有rag 在运行的任务 你可以学习下/Users/lex/git/rag

LLM

Ollama / Gemma / Qwen

Embedding

EmbeddingGemma

RAG

ChromaDB / SQLite

Agent

Hermes / Python

输出层

- Daily Report：每日工作报告
- Knowledge Summary：知识点汇总
- Topic Index：技术主题索引
- Knowledge Graph：知识关联
- Review Queue：待人工审核内容


二、技术选型：我建议复用你现有的技术栈

结合你之前在 Mac mini 上搭建的 Hermes Agent，以及你已经探索过的 Ollama、EmbeddingGemma、ChromaDB、SQLite，我不建议推倒重来。

你已经具备了一个很好的基础。

1. 推荐组件

组件 推荐技术 主要职责
Agent Hermes Agent 任务编排、工具调用
本地 LLM Ollama + Gemma / Qwen 阅读、理解、总结
Embedding EmbeddingGemma 300M 文本向量化
Vector DB ChromaDB 语义检索
Metadata DB SQLite 任务状态、文档索引
Scheduler macOS launchd 夜间定时执行
Processing Python 文档解析、分类、报告生成
Output Markdown 知识沉淀

其中有一个很重要的区别：

- LLM：负责理解知识、总结知识、提取概念。
- Embedding Model：负责将知识转换成向量，便于相似度检索。
- Vector Database：负责存储和检索向量。
- Agent：负责决定什么时候执行什么任务。

EmbeddingGemma 本身不是用来代替 Gemma 或 Qwen 做知识总结的。

2. 本地模型应该如何组合？

我建议不要一开始就部署很多模型，而是采用两个模型的组合。

Gemma / Qwen 本地 LLM

知识理解与总结

负责概念提取、分类、主题归纳、Markdown 报告生成。

EmbeddingGemma 300M

知识向量化

负责文档向量化、相似内容查找、知识关联。

你之前使用过的 gemma4:e4b 可以作为第一版本地总结模型继续测试，不必马上换模型。

如果后续发现它在长文档理解、复杂技术概念归纳方面能力不足，再测试 Qwen 系列的本地模型。

模型大小需要根据 Mac mini 的统一内存决定，不能只看模型名称。大模型通常需要更多内存，也会影响并发处理速度。

官方技术资料：

- Ollama API：Structured Outputs 与 Embeddings⁠￼：支持 JSON Schema 输出，适合让模型按照固定格式生成知识条目。
- ChromaDB 官方 Cookbook⁠￼：介绍本地向量数据库、Metadata、检索和过滤。

3. 我建议不要把 Hermes 当成唯一执行引擎

这里我想特别强调一下。

你之前的 Hermes 使用的是 MiniMax 3.1 Provider。它如果仍然依赖远程 API，那么即使 Hermes 在晚上运行，也不代表它可以在 Token Plan 不可用的时候继续工作。

所以建议：

- Hermes：作为可选的任务管理和交互入口。
- Python：负责真正的批处理工作。
- Ollama：提供本地推理能力。
- ChromaDB：提供知识检索能力。

这样即使 Hermes 的远程模型不可用，Python + Ollama 仍然可以独立完成任务。

三、需求一：每日工作报告 Daily Intelligence

我认为这是最应该优先实现的功能。

你每天实际上产生了大量有价值的信息：

- 和 AI 讨论的技术问题。
- 解决的 GKE、Kubernetes、GCP 问题。
- 写过的 Shell、Python、YAML 配置。
- Git Commit、代码修改。
- 新增的 Markdown 知识文档。
- 自己记录的技术想法。

这些信息如果没有被整理，很容易过几天就忘记。

1. 每日报告的数据来源

我建议将数据源分成四类：

数据源 获取方式 优先级
Knowledge Markdown 扫描本地目录 高
Git Commit Git Log 高
Daily Notes Markdown / 日志 高
ChatGPT 对话 导出或同步记录 高

特别注意：ChatGPT 中的聊天记录不会因为 Mac 本地运行了 Ollama 就自动出现在你的 Mac 上。

需要建立一个明确的数据同步机制，例如定期导出对话，或者通过已有的 Hermes 工作流把需要保留的讨论沉淀到本地。

我建议统一形成一个 Daily Inbox：

/Users/lex/git/knowledge/
├── inbox/
│ └── daily/
│ ├── 2026-12-10/
│ │ ├── chat.md
│ │ ├── git.md
│ │ ├── notes.md
│ │ └── documents.md
│ │
│ └── 2026-12-11/
│
├── reports/
│ └── daily/
│ ├── 2026-12-10.md
│ └── 2026-12-11.md
│
└── knowledge/
├── concepts/
├── gcp/
├── gke/
├── kubernetes/
└── networking/

这里的 inbox 是原始输入，reports 是 AI 生成的结果，knowledge 是经过整理的长期知识。

2. 每日报告应该包含什么？

不要只是让 AI 生成一段简单摘要。

我建议固定成以下结构：

Daily Intelligence Report

示例模板

2026-12-10

1. Today’s Activities

- 研究 GKE 多网卡网络架构。
- 分析 Exchange 网络授权需求。
- 讨论 GCP MIG 固定 IP 设计。

2. Technical Knowledge

概念 核心理解
Source NAT 改变流量的源 IP
Static IP 固定网络地址，便于授权
Idempotency 重复执行不会产生额外副作用

3. Important Findings

- 网络授权应该区分源地址池和目标服务地址。
- MIG 的 IP 稳定性需要结合 NIC 和实例生命周期考虑。

4. New Knowledge

- NAT 地址池设计
- GCP MIG 实例网络配置
- Kubernetes 网络路径

5. Open Questions

- 如何保证实例重建后 IP 不变化？
- 如何验证不同 NIC 的路由优先级？

6. Tomorrow’s Suggestions

- 整理 MIG 固定 IP 方案。
- 将网络设计沉淀为标准 Markdown 文档。

我特别建议保留两个部分：

- Important Findings：当天真正得到的技术结论。
- Open Questions：当天没有解决的问题。

这会让每天的报告不仅是历史记录，还能成为第二天工作的入口。

3. 每日处理流程

flowchart TD
A["夜间任务启动"] --> B["读取当天 Inbox"]
B --> C["读取 Git 变更记录"]
C --> D["读取新增知识文档"]
D --> E["文本清洗与去重"]
E --> F["本地 LLM 分析"]
F --> G["提取活动与技术概念"]
G --> H["生成 Daily Report"]
H --> I["保存 Markdown"]
I --> J["更新 SQLite 处理状态"]
J --> K["第二天发送报告"]

这里不需要把整个目录全部交给 LLM。

Python 先做文件扫描、过滤、去重和内容提取，然后只把有价值的内容交给模型。

这样可以大幅减少本地模型的推理时间。

四、需求二：知识库自动整理 Knowledge Curation

这个需求比每日总结更有长期价值。

我建议把它设计成一个独立的知识管理系统，而不是简单地让 AI 每天重新扫描所有 Markdown。

1. 自动分类

假设你目前有大量技术知识：

knowledge/
├── GCP/
├── GKE/
├── Kubernetes/
├── Kong/
├── Linux/
├── Networking/
├── Development/
└── Others/

AI 可以对新增文件进行分析，自动提取：

document:
title: "GKE Multi-NIC Network Design"
category: "GKE"
subcategory: "Networking"
concepts: - Multi-NIC - Shared VPC - Routing - Source NAT
technologies: - GCP - GKE - Linux
document_type: "Architecture"
summary: "GKE 多网卡网络架构及路由设计"
status: "review_required"

这里有个设计原则：

AI 可以自动分类，但不要一开始就允许 AI 自动移动、重命名或覆盖原始文档。

建议先将分类结果写入 Metadata，由你审核后再执行目录调整。

2. 自动提取知识概念

这是我认为最有价值的部分。

例如，你当天研究了：

- Kubernetes NetworkPolicy
- GKE Gateway
- Internal Load Balancer
- Proxy Protocol
- NAT

AI 不应该仅仅把这些词汇列出来，而是应该识别它们之间的关系。

例如：

graph TD
A["GKE Networking"] --> B["Internal Load Balancer"]
A --> C["NetworkPolicy"]
A --> D["Gateway API"]
B --> E["Proxy Protocol"]
C --> F["Pod Traffic Control"]
D --> G["HTTPRoute"]
D --> H["Gateway"]
E --> I["Source Address Preservation"]

这样你的知识库就不只是文件集合，而是逐步形成一个知识体系。

3. 自动发现重复知识

例如：

gke-network-design-v1.md
gke-network-design-new.md
gke-network-design-final.md
gke-network-design-final-2.md

AI 可以利用 Embedding 相似度找到高度相似的文档，然后生成：

# Duplicate Knowledge Review

## Possible Duplicates

- gke-network-design-v1.md
- gke-network-design-final.md
  Similarity: High

## Recommendation

建议将两份文档进行内容对比，
识别新增的设计和已经失效的配置。
不建议直接删除任何一个文件。

ChromaDB 的 Metadata Filter 可以帮助你根据技术类别、文件类型、更新时间等条件筛选文档。GitHub +1

4. 自动整理知识库的最终结构

我比较推荐下面这种结构：

knowledge/
│
├── inbox/
│ └── daily/
│
├── reports/
│ ├── daily/
│ ├── weekly/
│ └── monthly/
│
├── concepts/
│ ├── networking/
│ ├── kubernetes/
│ ├── distributed-systems/
│ └── software-engineering/
│
├── domains/
│ ├── gcp/
│ ├── gke/
│ ├── kong/
│ ├── linux/
│ └── networking/
│
├── architecture/
│ ├── designs/
│ └── decisions/
│
├── index/
│ ├── knowledge-index.json
│ ├── topic-index.md
│ └── knowledge-graph.json
│
└── archive/

注意：这里的 concepts 和 domains 有不同用途：

- concepts：解释一个技术概念是什么、为什么、怎么工作。
- domains：存放某个技术领域的具体实践和配置。
- architecture：存放完整架构设计和决策。

例如：

concepts/networking/idempotency.md

解释幂等性的通用概念。

domains/gke/networking/multi-nic.md

记录 GKE 多网卡的实际配置和使用经验。

这样可以避免一个概念在多个技术文档中重复解释。

五、需求三：让 AI 真正学习整个知识库

这里需要区分两个概念：

- RAG 检索：根据问题找到相关知识。
- 知识库学习：对知识进行归纳、比较、抽象，形成新的知识总结。

RAG 并不意味着模型已经学会了你的知识。Embedding 也不会自动让模型掌握文档中的内容。

我建议增加一个 Nightly Knowledge Learning 流程。

1. 不要每天重复学习整个知识库

假设你有 2,000 份 Markdown 文档。

如果每天让模型重新读取 2,000 份文档，不仅耗时，而且会产生大量重复计算。

建议采用增量学习机制：

文件状态 AI 处理方式
新增文件 完整解析、分类、总结
修改文件 重新解析、更新摘要和向量
未修改文件 跳过
删除文件 标记失效并更新索引
相似文件 生成重复内容审核报告

建议 SQLite 保存文件处理状态：

CREATE TABLE document_registry (
document_id TEXT PRIMARY KEY,
file_path TEXT NOT NULL,
file_hash TEXT NOT NULL,
category TEXT,
summary TEXT,
last_processed_at TEXT,
status TEXT
);

通过 SHA256 判断文件是否发生变化：

shasum -a 256 document.md

只有 Hash 发生变化，才重新处理。

2. 建立知识主题学习任务

这是一个非常值得长期投入的功能。

例如，你的知识库中有很多 GKE 相关文档。

AI 可以定期执行：

Task: Learn GKE Networking
Input:

- GKE Gateway documents
- GKE Multi-NIC documents
- Internal Load Balancer documents
- NetworkPolicy documents
- NAT documents
  Processing:

1. Read existing knowledge
2. Identify common concepts
3. Compare different architectures
4. Identify contradictions
5. Extract reusable design patterns
   Output:

- GKE Networking Overview
- GKE Networking Best Practices
- GKE Networking FAQ
- GKE Networking Knowledge Map

最终生成：

knowledge/
└── learning/
├── gcp/
│ ├── gcp-overview.md
│ └── gcp-best-practices.md
│
├── gke/
│ ├── gke-overview.md
│ ├── gke-networking.md
│ ├── gke-security.md
│ └── gke-best-practices.md
│
└── networking/
├── tcp-ip.md
├── http-https.md
└── network-architecture.md

我建议这类主题学习不要每天都运行。

可以采用：

- 每天：处理新增文档。
- 每周：重新归纳主题知识。
- 每月：进行全局知识库审查。

3. 增加知识质量检查

AI 总结技术文档有一个风险：它可能把不同时间、不同版本的技术结论混在一起。

例如：

- GKE 某个版本支持的能力。
- 某个版本已经废弃的参数。
- 你自己的架构实践。
- Google 官方推荐的最佳实践。

这些内容不能混为一谈。

建议每个知识条目都记录：

source:
file: "gke-multi-nic.md"
source_type: "personal_architecture"
last_updated: "2026-12-10"
knowledge:
category: "GKE"
topic: "Networking"
summary: "..."
verification:
source_verified: false
version_sensitive: true
human_review_required: true

尤其是 GCP、GKE、Kubernetes 这类版本敏感的技术知识，AI 应当区分：

- 官方文档确认的事实。
- 从已有资料归纳出的结论。
- 个人实践和经验。
- 尚未验证的推断。

本地知识库学习的目标是提高知识的组织能力，而不是让 AI 自动把推测变成事实。

六、macOS 夜间自动执行设计

你的 Mac mini 非常适合通过 macOS 原生 launchd 完成调度。

Apple 官方推荐使用 launchd 管理定时后台任务，而不是新建 cron 任务。Apple Developer +1

我建议把晚上 10 个小时分配如下：

Nightly AI Schedule

示例：22:00 至次日 08:00

数据收集

22:00–22:30

扫描 Inbox、Git、Markdown，生成增量任务清单

Daily Intelligence

22:30–23:30

生成当天工作报告和知识点总结

Knowledge Curation

23:30–02:00

分类、摘要、去重、更新 Embedding

Knowledge Learning

02:00–05:00

按主题学习和生成知识体系

Quality Check

05:00–06:00

检查来源、重复内容、生成待审核清单

Final Report

06:00–07:00

汇总执行结果，生成次日阅读报告

预留时间

07:00–08:00

失败重试、模型卸载、等待用户查看

这里的时间是建议的初始排程，不是要求每个任务固定占用这么久。实际应该根据模型性能和文档数量动态调整。

1. launchd 配置示例

例如每天晚上 22:00 启动任务：

文件：

~/Library/LaunchAgents/com.lex.nightly-ai.plist

内容：

<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC
  "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.lex.nightly-ai</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Users/lex/python/weixin/bin/python</string>
        <string>/Users/lex/git/knowledge/scripts/nightly_ai.py</string>
    </array>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>22</integer>
        <key>Minute</key>
        <integer>0</integer>
    </dict>
    <key>StandardOutPath</key>
    <string>/Users/lex/git/knowledge/logs/nightly.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/lex/git/knowledge/logs/nightly-error.log</string>
</dict>
</plist>

加载：

mkdir -p ~/Library/LaunchAgents
mkdir -p ~/git/knowledge/logs
plutil -lint ~/Library/LaunchAgents/com.lex.nightly-ai.plist
launchctl bootstrap gui/$(id -u) \
 ~/Library/LaunchAgents/com.lex.nightly-ai.plist

手动测试：

launchctl kickstart -k \
 gui/$(id -u)/com.lex.nightly-ai

查看日志：

tail -f ~/git/knowledge/logs/nightly.log

注意：

- 上述配置是用户登录后的 LaunchAgent。
- Mac 必须处于开机状态；睡眠时任务不会实时运行，唤醒后 launchd 可以补执行错过的日历任务。
- 如果机器关机，不能保证任务按时执行。
- 要保证夜间执行，建议 Mac mini 接通电源并配置合适的睡眠策略。
- 检查 Ollama 服务是否在任务执行前可用。

2. Python 主任务设计

我建议不要把所有逻辑塞进一个巨大的 Python 文件。

knowledge/
└── scripts/
├── nightly_ai.py
│
├── collectors/
│ ├── collect_markdown.py
│ ├── collect_git.py
│ └── collect_chat.py
│
├── processors/
│ ├── classify.py
│ ├── summarize.py
│ ├── extract_concepts.py
│ ├── deduplicate.py
│ └── build_embeddings.py
│
├── learning/
│ ├── learn_topics.py
│ └── build_knowledge_map.py
│
└── reports/
├── daily_report.py
└── learning_report.py

nightly_ai.py 只负责调度：

def main():
collect_daily_data()
process_new_documents()
generate_daily_report()
update_embeddings()
run_knowledge_curation()
run_topic_learning()
run_quality_checks()
generate_final_report()
if **name** == "**main**":
main()

每个阶段都应该记录状态、执行时间和错误，支持失败重试，避免某个任务失败导致整晚的工作全部中断。

七、第二天如何把报告发送给你？

这里我建议分成两个阶段。

第一阶段：先生成本地 Markdown 报告。

例如：

knowledge/reports/daily/
└── 2026-12-11.md

然后通过 macOS 通知中心提醒：

osascript -e \
 'display notification "Daily AI report is ready" with title "Nightly AI"'

第二阶段：再考虑自动发送。

可以考虑：

- Gmail：发送邮件。
- Telegram Bot：推送消息。
- 微信：通过你已有的消息同步方案。
- ChatGPT / Hermes：第二天主动读取报告并继续讨论。

我建议第一阶段先不要引入额外的消息服务，避免增加维护成本。

八、我建议最终采用的实施路线

不要一次性把三个需求全部做完。我建议分成三个阶段。

Phase 1 — Daily Intelligence

优先实施

目标：让 AI 每天晚上自动生成报告。

- 扫描当天新增的 Markdown。
- 收集 Git Commit。
- 导入当天的 AI 对话。
- Ollama 总结技术概念。
- 生成 Daily Report。
- 第二天早上通知。

先验证数据采集和总结质量。

Phase 2 — Knowledge Curation

目标：让 AI 自动整理新增知识。

- 增量文档扫描。
- 自动分类。
- 自动生成 Metadata。
- Embedding 更新。
- 重复文档检测。
- 知识审核报告。

先只生成建议，不自动修改原始文件。

Phase 3 — Knowledge Learning

目标：让 AI 建立长期知识体系。

- 每周主题学习。
- 自动生成技术专题。
- 构建知识关联。
- 识别知识缺口。
- 自动生成 FAQ。
- 每月生成知识库总览。

最终形成可以长期积累的个人技术知识系统。

九、几个我认为必须提前考虑的问题

1. 不要让本地模型无限制读取所有文件

建议配置白名单：

input:
allowed: - "_.md" - "_.yaml" - "_.json" - "_.txt"
excluded: - ".git/" - "node_modules/" - ".venv/" - "secrets/" - "_.pem" - "_.key" - "\*.env"
processing:
max_file_size_mb: 10
incremental: true
preserve_original: true

特别是你有 GCP、Kong、网络架构相关资料，可能包含内部 IP、证书信息和敏感配置。不要把本地模型自动访问权限扩大到整个 Home 目录。

2. 原始知识与 AI 生成知识必须分离

这是我最推荐的一条原则：

- 原始文件：只读。
- AI 总结：独立目录。
- AI 分类：先写入 Metadata。
- AI 修改：必须经过审核。
- 删除文件：必须人工确认。

3. 夜间任务应该有资源控制

如果 Mac mini 还运行 Hermes、Ollama、ChromaDB 等服务，需要避免夜间多个模型同时占用统一内存。

建议：

- 同一时间只运行一个主要 LLM 推理任务。
- Embedding 批量处理，避免一次性载入全部文档。
- 设置单任务超时和最大重试次数。
- 保存断点，第二天可以继续未完成的任务。
- 完成后释放不再使用的模型。

十、我的最终建议

我认为你最终要建立的不是一个简单的 AI 自动总结工具，而是一个：

Personal Knowledge Intelligence System（个人知识智能系统）

它有三个层次：

层次 能力 最终价值
Daily Intelligence 知道你每天做了什么 不丢失每天的知识
Knowledge Curation 知道你的知识库有什么 让知识库越来越有条理
Knowledge Learning 理解不同知识之间的联系 建立长期知识体系

还有一个值得考虑的方向：

以后你可以让本地 AI 每周给你出一份技术学习报告，例如：

- 本周学习了哪些 GKE 知识？
- 哪些 Kubernetes 概念还没有完全理解？
- 哪些网络知识在不同文档中反复出现？
- 哪些架构设计存在矛盾？
- 哪些知识值得整理成正式的技术规范？

这就从单纯的文档管理，变成了一个持续帮助你积累技术能力的系统。

我建议先用你现有的 Hermes + Ollama + EmbeddingGemma + ChromaDB + SQLite 实现 Phase 1，不急着增加新组件。 现有环境已经足够做一个可用的 MVP。

十一、下一步：确认 Mac mini 的硬件条件

有一个信息会直接影响本地模型的选择：Mac mini 的统一内存（RAM）是多少？

1. Mac mini 配置

16GB

24GB

32GB

64GB

128GB

其他 / 不确定

2. 芯片型号

3. 报告接收方式

本地 Markdown + macOS 通知

Gmail 邮件

Telegram 消息

先本地保存，后续再扩展

4. 实施范围

先做每日报告，再逐步扩展

三个功能一次性设计完整架构

提交配置，继续设计

确认之后，我可以进一步给你设计一套完整的本地实施方案，包括模型选择、目录结构、Python 脚本、SQLite Schema、Ollama API 调用、launchd 配置，以及完整的夜间任务执行流程。

Mac mini M4 16GB：本地 AI 夜间自动工作系统实施方案

根据你确认的配置，我建议采用一个比较务实的方案：

目标架构

MVP

Local Nightly AI Worker

硬件

Apple M4

16GB Unified Memory

执行模式

100% Local

不依赖付费 API

AI 引擎

Ollama

本地 LLM

任务调度

launchd

macOS 原生调度

第一阶段只实现：

- 收集当天工作记录。
- 使用本地模型分析和总结。
- 提取技术概念和重要结论。
- 生成 Markdown 报告。
- 第二天通过 macOS 通知提醒。

这里我有一个重要建议：

第一阶段不要急着运行完整的 RAG 学习流程。

你的 M4 只有 16GB 统一内存，既要运行 macOS，又可能运行 Hermes、Ollama、ChromaDB 等服务。我们应该优先保证稳定性。

先让本地 AI 成为一个可靠的夜间报告生成器，再逐步升级成知识库管理 Agent。

一、最终技术架构

我建议保留你现有的所有组件，但重新划分职责。

组件 第一阶段职责 是否必须
Hermes Agent 可选任务入口，不参与核心执行 否
Ollama 本地 LLM 推理 是
Gemma / Qwen 总结、概念提取 是
EmbeddingGemma 暂时不启用 否
ChromaDB 暂时不启用 否
SQLite 文件状态、任务记录 是
Python 数据采集、处理、报告生成 是
launchd 夜间定时启动 是

为什么暂时不启用 ChromaDB？

因为第一阶段只需要知道：

- 今天新增了哪些文件？
- 今天修改了哪些文件？
- 今天 Git 做了哪些提交？
- 今天讨论了哪些技术问题？
- 这些内容的核心知识是什么？

这些工作通过 Python + SQLite + 本地 LLM 就能完成。

等积累了一定数量的每日报告后，再引入 Embedding 和 ChromaDB，效果会更好。

二、模型选择：16GB 内存应该怎么安排？

这是整个设计中最需要谨慎的地方。

M4 的统一内存同时供 CPU、GPU、macOS 和模型使用，不能把 16GB 全部分配给 Ollama。

1. 推荐配置

建议优先复用现有模型

模型 用途 建议
现有 gemma4:e4b 每日总结、知识提取 优先测试
qwen3:4b 备选总结模型 可对比测试
embeddinggemma:300m 文档向量化 第二阶段启用

我建议先不下载新的大型模型。

如果现有 Gemma 4 E4B 能够稳定处理你的 Markdown 文档，就继续使用它。

如果发现中文技术总结质量不够，再比较 Qwen 3 4B。

16GB 环境下建议：

- 同时只运行一个生成模型。
- 将上下文窗口先设为 4096～8192 tokens。
- 单次输入控制在合理范围内，长文档分块。
- 不要让 Embedding 和 LLM 同时大量处理数据。
- 给 macOS 和其他常驻服务留出内存空间。

Ollama 官方 API 支持结构化 JSON 输出和模型驻留时间控制，可以让 Python 程序直接获取可解析的报告数据。GitHub +1

另外，Ollama 在 Apple Silicon 上的 MLX 加速方案有独立的硬件要求，当前公开的相关预览方案针对超过 32GB 统一内存的设备。因此，你的 16GB M4 不需要追逐这类大模型优化方案，先使用普通 Ollama 稳定运行即可。Ollama Blog +1

2. 先检查本地模型

在 Mac Terminal 执行：

# 检查 Ollama

ollama --version

# 检查已经下载的模型

ollama list

# 检查运行中的模型

ollama ps

# 检查 API

curl -s <http://localhost:11434/api/version>

# 查看 Mac 内存

sysctl hw.memsize

# 查看系统内存使用

memory_pressure

再测试现有模型：

ollama run gemma4:e4b

输入：

请用中文解释 Kubernetes NetworkPolicy。
要求：

1. 解释核心概念。
2. 解释它解决什么问题。
3. 举一个 GKE 实际使用场景。
4. 区分事实与推断。
5. 输出 Markdown。

先检查输出质量、响应时间和内存压力。

如果模型名称和你当前实际安装的版本不一致，以 ollama list 的结果为准。

三、目录设计：基于现有 Knowledge 仓库

我建议继续使用你现有的：

/Users/lex/git/knowledge

不另外创建一个新的知识库。

新增以下目录：

/Users/lex/git/knowledge/
│
├── inbox/
│ └── daily/
│ └── 2026-12-11/
│ ├── notes.md
│ ├── chat.md
│ └── activities.md
│
├── reports/
│ └── daily/
│ └── 2026-12-11.md
│
├── ai-generated/
│ ├── summaries/
│ ├── concepts/
│ └── review/
│
├── state/
│ └── nightly-ai.db
│
├── logs/
│ ├── nightly.log
│ └── nightly-error.log
│
├── scripts/
│ ├── nightly_ai.py
│ ├── config.yaml
│ ├── requirements.txt
│ │
│ ├── collectors/
│ │ ├── collect_files.py
│ │ └── collect_git.py
│ │
│ ├── processors/
│ │ ├── llm_client.py
│ │ ├── summarize.py
│ │ └── document_registry.py
│ │
│ └── reports/
│ └── daily_report.py
│
└── LaunchAgents/
└── com.lex.nightly-ai.plist

这里有三个重要目录：

目录 职责 是否允许 AI 修改
inbox/ 当天原始输入 否
reports/ 每日报告 只允许生成新报告
ai-generated/ AI 总结及待审核内容 允许生成，不自动覆盖

我建议把 AI 生成内容与原始知识库严格隔离。

四、第一阶段：实现每日数据采集

这是第一阶段最重要的工程工作。

1. 数据源设计

我建议 MVP 先支持三个数据源：

数据源 采集内容 实施方式
Markdown 当天新增和修改的知识文档 Python 扫描
Git Commit、变更文件、提交说明 Git Log
Daily Inbox 当天手动记录、导入的对话 Markdown

这里需要特别说明：

Git Log 和 Markdown 扫描无法自动知道你在 ChatGPT 中讨论了什么。

ChatGPT 对话需要另外同步到 inbox/daily/，例如导出对话或通过你已有的 Hermes 工作流沉淀。第一版先不要把 ChatGPT 历史记录自动化当成前置条件。

2. 配置文件

创建：

/Users/lex/git/knowledge/scripts/config.yaml

project:
name: nightly-ai
timezone: Asia/Tokyo
paths:
knowledge_root: /Users/lex/git/knowledge
inbox: /Users/lex/git/knowledge/inbox/daily
reports: /Users/lex/git/knowledge/reports/daily
generated: /Users/lex/git/knowledge/ai-generated
database: /Users/lex/git/knowledge/state/nightly-ai.db
logs: /Users/lex/git/knowledge/logs
ollama:
base_url: <http://127.0.0.1:11434>
model: gemma4:e4b
temperature: 0.2
num_ctx: 4096
keep_alive: 0
collection:
include: - "_.md" - "_.yaml" - "_.yml" - "_.txt"
exclude_dirs: - ".git" - ".venv" - "node_modules" - "secrets" - "inbox" - "reports" - "ai-generated" - "archive"
max_file_size_mb: 2
report:
language: zh-CN
preserve_source_paths: true
include_git_history: true
include_technical_concepts: true
include_open_questions: true
execution:
max_documents_per_run: 50
max_retries: 2

注意：这里先只扫描你指定的知识库目录，不扫描整个 Mac。

keep_alive: 0 是为了完成任务后释放模型驻留资源，实际执行时可以根据 Ollama 版本测试其行为。

3. Python 环境

使用你现有的 Python 虚拟环境：

source /Users/lex/python/weixin/bin/activate
pip install requests pyyaml

创建目录：

cd /Users/lex/git/knowledge
mkdir -p \
 inbox/daily \
 reports/daily \
 ai-generated/summaries \
 ai-generated/concepts \
 ai-generated/review \
 state \
 logs \
 scripts/collectors \
 scripts/processors \
 scripts/reports \
 LaunchAgents

五、核心处理引擎

我建议 MVP 使用 SQLite 做增量处理，而不是每次重新读取所有文档。

1. SQLite 数据结构

先建立两张表：

CREATE TABLE IF NOT EXISTS documents (
path TEXT PRIMARY KEY,
sha256 TEXT NOT NULL,
modified_at TEXT,
processed_at TEXT,
status TEXT DEFAULT 'pending'
);
CREATE TABLE IF NOT EXISTS daily_runs (
run_date TEXT PRIMARY KEY,
started_at TEXT,
completed_at TEXT,
status TEXT,
document_count INTEGER DEFAULT 0,
error_message TEXT
);

工作逻辑：

- 扫描文件。
- 计算 SHA256。
- 与 SQLite 中的 Hash 比较。
- 新文件或变化文件进入处理队列。
- 未变化文件直接跳过。
- 处理成功后更新数据库。

这可以避免每天重复处理整个知识库。

2. Ollama 调用模块

创建：

scripts/processors/llm_client.py

import requests
import json
class LocalLLM:
def **init**(self, base_url, model):
self.base_url = base_url.rstrip("/")
self.model = model
def generate(self, prompt):
response = requests.post(
f"{self.base_url}/api/generate",
json={
"model": self.model,
"prompt": prompt,
"stream": False,
"format": "json",
"keep_alive": 0,
"options": {
"temperature": 0.2,
"num_ctx": 4096
}
},
timeout=(10, 900)
)
response.raise_for_status()
result = response.json()
return json.loads(result["response"])

这里使用 JSON 输出而不是让模型自由生成整份 Markdown。

原因是 JSON 更容易做字段校验，也方便以后扩展 SQLite 和 ChromaDB。

3. 每日总结 Prompt

创建：

scripts/processors/summarize.py

import json
def build_daily_prompt(documents, git_summary):
content = json.dumps(
documents,
ensure_ascii=False
)
return f"""
你是一个本地技术知识整理助手。
请分析用户今天的工作记录。
Git Activity:
{git_summary}
Documents:
{content}
请严格输出 JSON，包含以下字段：
{{
  "activities": [
    "今天完成的事情"
  ],
  "technical_concepts": [
    {{
      "name": "技术概念",
      "explanation": "核心解释",
      "scenario": "实际应用场景"
    }}
],
"important_findings": [
"今天得到的重要结论"
],
"open_questions": [
"尚未解决的问题"
],
"knowledge_candidates": [
{{
      "title": "知识标题",
      "category": "技术分类",
      "summary": "知识总结",
      "source_files": []
    }}
],
"tomorrow_suggestions": [
"建议后续处理的事情"
]
}}
要求：

1. 只根据输入资料总结。
2. 不允许编造用户没有做过的工作。
3. 区分已确认结论与推断。
4. 保留重要技术细节。
5. 使用中文。
6. 如果没有某项内容，返回空数组。
7. source_files 必须引用实际输入文件。
   """

这里我建议给模型一个明确的角色：

它不是来替你创造新知识的，而是来整理你已经产生的知识。

六、报告生成模块

模型返回 JSON 后，Python 将其转换成 Markdown。

创建：

scripts/reports/daily_report.py

from pathlib import Path
from datetime import datetime
def render_report(data, report_date):
lines = [
f"# Daily Intelligence Report - {report_date}",
"",
"## 1. Today's Activities",
""
]
for item in data.get("activities", []):
lines.append(f"- {item}")
lines += [
"",
"## 2. Technical Concepts",
""
]
for item in data.get("technical_concepts", []):
lines += [
f"### {item['name']}",
"",
item.get("explanation", ""),
"",
f"**Scenario:** {item.get('scenario', '')}",
""
]
sections = [
("3. Important Findings", "important_findings"),
("4. Open Questions", "open_questions"),
("5. Knowledge Candidates", "knowledge_candidates"),
("6. Tomorrow's Suggestions", "tomorrow_suggestions")
]
for title, key in sections:
lines += ["## " + title, ""]
for item in data.get(key, []):
if isinstance(item, dict):
lines.append(f"### {item.get('title', 'Untitled')}")
lines.append("")
lines.append(item.get("summary", ""))
lines.append("")
lines.append(
f"Category: {item.get('category', '')}"
)
else:
lines.append(f"- {item}")
lines.append("")
lines += [
"---",
"",
f"Generated at: {datetime.now().astimezone().isoformat()}",
"",
"Generated by Local Ollama"
]
return "\n".join(lines)
def save_report(data, report_date, output_dir):
output_dir = Path(output_dir)
output_dir.mkdir(parents=True, exist_ok=True)
output_file = output_dir / f"{report_date}.md"
output_file.write_text(
render_report(data, report_date),
encoding="utf-8"
)
return output_file

这样每天都会生成一份独立的报告。

例如：

reports/daily/
├── 2026-12-10.md
├── 2026-12-11.md
└── 2026-12-12.md

建议报告文件采用日期作为唯一标识，重复执行时先生成临时文件，验证成功后再原子替换正式报告。

七、任务调度和通知

1. 为什么使用 launchd？

你的目标是 macOS 本地运行，因此没有必要引入 Docker Cron、Kubernetes CronJob 或额外的调度服务。

使用 LaunchAgent 就够了。

Apple 对用户级后台任务推荐使用 launchd，日历任务也支持睡眠期间错过的任务在唤醒后执行。Apple Developer +1

2. LaunchAgent

创建：

/Users/lex/git/knowledge/LaunchAgents/com.lex.nightly-ai.plist

<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC
 "-//Apple//DTD PLIST 1.0//EN"
 "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.lex.nightly-ai</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Users/lex/python/weixin/bin/python</string>
        <string>/Users/lex/git/knowledge/scripts/nightly_ai.py</string>
    </array>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>22</integer>
        <key>Minute</key>
        <integer>0</integer>
    </dict>
    <key>WorkingDirectory</key>
    <string>/Users/lex/git/knowledge</string>
    <key>StandardOutPath</key>
    <string>/Users/lex/git/knowledge/logs/nightly.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/lex/git/knowledge/logs/nightly-error.log</string>
</dict>
</plist>

3. macOS 通知

在任务成功之后执行：

import subprocess
def notify(message):
subprocess.run(
[
"/usr/bin/osascript",
"-e",
f'display notification "{message}" '
'with title "Nightly AI"'
],
check=False,
timeout=10
)

正式版本建议对通知文字进行转义，避免特殊字符影响 AppleScript。

通知内容例如：

Nightly AI
Daily report is ready.
Documents processed: 8
Technical concepts: 5
Important findings: 3

4. 加载和测试

先检查 plist：

plutil -lint \
 /Users/lex/git/knowledge/LaunchAgents/com.lex.nightly-ai.plist

安装：

mkdir -p ~/Library/LaunchAgents
cp \
 /Users/lex/git/knowledge/LaunchAgents/com.lex.nightly-ai.plist \
 ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) \
 ~/Library/LaunchAgents/com.lex.nightly-ai.plist

手动触发：

launchctl kickstart -k \
 gui/$(id -u)/com.lex.nightly-ai

查看任务：

launchctl print \
 gui/$(id -u)/com.lex.nightly-ai

八、第一阶段的完整执行流程

把以上模块连接起来，最终 nightly_ai.py 应该是这样的：

def main(): # 1. 获取今天的日期
today = get_local_date() # 2. 初始化 SQLite
initialize_database() # 3. 检查 Ollama
check_ollama_health() # 4. 扫描新增和修改的 Markdown
documents = collect_changed_documents() # 5. 获取 Git 活动
git_summary = collect_git_activity() # 6. 获取当天 Inbox
daily_notes = collect_daily_inbox(today) # 7. 合并输入
inputs = merge_inputs(
documents,
daily_notes
) # 8. 调用本地模型
result = generate_daily_summary(
inputs,
git_summary
) # 9. 校验模型结果
validate_result(result) # 10. 生成报告
report = save_daily_report(
result,
today
) # 11. 更新 SQLite
update_document_status() # 12. 记录运行结果
record_run_success() # 13. macOS 通知
notify("Daily report is ready")
if **name** == "**main**":
main()

这里的函数是模块接口设计，仍需要按前面的模块逐一实现，并加入异常处理和运行锁，不能直接把这段当成已经完成的可执行程序。

建议的流程图

flowchart TD
A["launchd 启动"] --> B["检查 Ollama"]
B --> C{"服务正常？"}
C -->|"否"| D["记录错误并退出"]
C -->|"是"| E["扫描本地文档"]
E --> F["读取 Git 和 Daily Inbox"]
F --> G["SQLite 增量检查"]
G --> H["构建总结输入"]
H --> I["调用本地 LLM"]
I --> J["JSON 结果校验"]
J --> K{"校验成功？"}
K -->|"否"| L["有限重试并记录错误"]
K -->|"是"| M["生成 Markdown"]
M --> N["更新 SQLite"]
N --> O["发送 macOS 通知"]

九、实际运行时间安排

这里我想调整一下之前的排程。

你希望第二天早上看到完整的前一天报告，所以不建议晚上 22:00 就立即生成最终报告。

因为 22:00 之后你可能还有工作记录。

我建议：

时间 任务
22:00 扫描当天已有资料，执行初步整理
23:00–05:00 处理新增文档、总结知识
05:00–06:00 合并当天结果、质量检查
06:00 生成完整的前一天报告
06:05 macOS 通知

MVP 阶段可以更简单：每天早上 06:00 执行一次，分析前一个自然日的数据。

这样可以避免重复处理，也能保证报告包含完整的一天。

将之前的 plist 时间调整为：

<key>Hour</key>
<integer>6</integer>
<key>Minute</key>
<integer>0</integer>

同时，Python 中的报告日期必须使用昨天，而不是任务执行当天。

十、第二阶段和第三阶段如何扩展？

第一阶段运行稳定之后，再逐步启用你现有的 RAG 组件。

Phase 2：Embedding + ChromaDB

第二阶段

工作流程：

flowchart TD
A["新增 Markdown"] --> B["文件 Hash 检查"]
B --> C["文本分块"]
C --> D["EmbeddingGemma"]
D --> E["ChromaDB"]
E --> F["相似文档检索"]
F --> G["自动分类"]
G --> H["生成知识整理建议"]

建议配置：

项目 建议
Embedding EmbeddingGemma 300M
Vector DB ChromaDB
Chunk Size 500–800 tokens 起步
Overlap 50–100 tokens
Metadata path、category、modified_at、hash
更新机制 增量更新

这些 Chunk 参数只是初始实验值，需要根据实际文档类型调整。

Ollama 提供 /api/embed 接口，可以批量生成 Embedding。GitHub +1

Phase 3：知识库深度学习

长期目标

每周执行一次：

Weekly Knowledge Learning

1. Retrieve all GKE-related documents.
2. Group documents by topic.
3. Identify common concepts.
4. Compare different architecture designs.
5. Detect contradictory statements.
6. Generate a unified knowledge summary.
7. Save the result for human review.

最终可以建立：

ai-generated/
├── weekly/
│ ├── gcp-weekly-summary.md
│ ├── gke-weekly-summary.md
│ └── networking-weekly-summary.md
│
├── concepts/
│ ├── idempotency.md
│ ├── atomicity.md
│ └── proxy-protocol.md
│
└── review/
├── duplicate-documents.md
└── knowledge-conflicts.md

这时候你的 RAG 就不再只是一个搜索引擎，而是一个可以持续整理知识的系统。

十一、实施前检查清单

我建议先不要一次性执行所有操作。

先完成下面这些检查：

MVP Preflight Checklist

0/7

确认 Ollama 当前版本及 API 正常

确认 gemma4:e4b 已经安装且能稳定运行

确认 /Users/lex/git/knowledge 目录结构

确认 Python 虚拟环境可以导入 requests 和 yaml

确认本地 Git 仓库可以读取 Commit

确认没有将 secrets、证书和密钥目录加入扫描范围

确认 Mac mini 夜间不会进入睡眠

十二、最终实施建议

我把这个项目的第一阶段范围明确一下：

MVP — Nightly AI Daily Report

第一阶段实施范围

保留现有技术栈

- Hermes Agent
- Ollama
- Gemma 4 E4B
- SQLite

暂时不引入

- 新的 Agent 框架
- 新的向量数据库
- 云端 AI API
- 自动修改原始知识库

最终交付物

- 一套 Python 夜间处理程序
- 一套 SQLite 数据状态管理
- 一套 Markdown 每日报告模板
- 一套 macOS LaunchAgent 配置
- 一套执行日志和错误恢复机制
- 一套 macOS 通知机制

我建议接下来不要再停留在架构讨论，而是直接进入代码实施。

下一步我可以帮你生成一套完整的 MVP 项目文件，放在你现有的 /Users/lex/git/knowledge/scripts/ 规划目录中，包含完整的 Python 实现、配置文件、SQLite 初始化、Ollama 调用、报告生成和 launchd 配置。

考虑到我不能直接操作你 Mac mini 上的本地文件系统，这套文件可以先生成给你检查，再由你在 Mac 上执行安装和测试。
