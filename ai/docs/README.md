# AI (Artificial Intelligence) 知识库

## 目录描述
本目录包含关于人工智能、AI代理、提示工程、OCR、Embedding 模型、本地 LLM 推理等相关知识和实践记录。

## 目录结构
```
ai/
├── agent-tree.md                       # AI代理树结构相关知识
├── ai-agent.md                         # ★ AI Agent 概念地图(模型/指令/工具/回路/状态/护栏)
├── ai-agent-raw-notes.md              # AI 早期抓取笔记(原始素材,含 Ollama/LM Studio 本地实践)
├── prompt.md                           # 提示工程相关知识
├── Python-ocr.md                       # Python OCR 实践笔记
├── debug-ollama.md                     # Ollama 调试技巧
├── ollama.md                           # Ollama 综合使用笔记
├── ollama-warmup-pattern.md            # Ollama /v1/embeddings 冷启动 hang 的 warmup 防御模式
├── embedder-batch-size-tuning.md       # Embedder batch_size 调优 (32→40) 实测数据
├── llam-server.md                      # llama-server (llama.cpp) 本地推理笔记
├── llama-server-install-macos.md        # macOS 上装 llama-server: brew bottle 坏了 → 源码自编译
├── chunk_size_overlap_batch_size_explorer.md  # chunk/batch/context 关系探索 + 文件大小决策树
├── api-docs-to-skills.md                   # 从 API 文档生成可复用 Skill 的方案探索(contract / 决策表 / 回归集)
├── skill-authoring-playbook.md             # Skill 写作技巧手册 + 可投喂 AI 的深化加工任务书
├── pi-autoresearch.md                       # pi 扩展 pi-autoresearch 使用手册(自主实验回路)
├── pi-autoresearch-internals.md             # ★ pi-autoresearch 原理与内部实现(状态机/判定算法/git 账本协议)
├── opencode-autoresearch-migration.md       # ★ 把 autoresearch 方法论迁移到 OpenCode(可行性方案+原语映射)
├── vscode-copilot-api-gateway/        # ★ VS Code 暴露本地 Copilot 网关的可行性评估
├── .claude/                            # Claude相关配置或工具
└── README.md                           # 本说明文件
```

## 文件说明
- `agent-tree.md`: 记录AI代理的层级结构和关系
- `ai-agent.md`: **AI Agent 概念主线**——30 秒版定义、5 大组件(模型/指令/工具/回路/状态)+护栏、ReAct 回路图、12 个核心概念(Model/Instructions/Tools/Loop/State&Memory/Planning/Reflection/Multi-Agent/HITL/Guardrails/Observability/Context Engineering)、与 LLM·RAG·Workflow 的对照表、自主度 L0–L5 分级、最小可跑 Agent 代码、8 类失败模式↔防御、以及本仓库 Agent 映射表
- `ai-agent-raw-notes.md`: 早期抓取的原始素材(原理科普 / API 平台 / Ollama·LM Studio 本地 Agent / Python 排错 / 抓取脚本)
- `prompt.md`: 提示工程的最佳实践和技巧
- `Python-ocr.md`: Python OCR 库选型与实践
- `debug-ollama.md`: Ollama 常见问题排查
- `ollama.md`: Ollama 综合使用笔记
- `ollama-warmup-pattern.md`: **macOS sleep-wake 后** `/v1/embeddings` hang bug 的3层防御(warmup + retry + timeout)
- `embedder-batch-size-tuning.md`: `embeddinggemma:300m` 长 batch 负载下 batch_size 调优实测,推荐 `32→40`
- `llam-server.md`: llama.cpp `llama-server` 本地推理笔记(对比 Ollama)
- `llama-server-install-macos.md`: **macOS 上 `llama-server` 装不起来的根因与解法**——Homebrew `llama.cpp 1.0.0` 的 bottle 链接了 ggml 已废弃的拆分 dylib(`libggml-cpu.1.dylib` 等),`dyld` 直接失败;给出从上游源码编译的完整命令(含 `-DLLAMA_UI_GZIP=OFF`、`-DCMAKE_INSTALL_RPATH` 两个必须参数)、与 brew 共存、验证与升级流程
- `chunk_size_overlap_batch_size_explorer.md`: **三参数关系可视化**(context window / chunk / batch),文件大小 → 配置推荐决策树,含100KB/200KB/500KB/1MB 具体数字推导
- `api-docs-to-skills.md`: **方案探索**——把 Jira / Confluence 这类 SaaS 的 API 文档转成 Agent Skill 的完整流水线:文档采集(OpenAPI / 内网 wiki / MCP)→ 机器可读 contract → SKILL.md 决策表(FIXED/MODEL/ASK)→ 已有 Python 脚本薄封装 → 录制的回归集验证;含 Jira/Confluence 常见 API 速查与易错点
- `pi-autoresearch.md`: **pi 扩展 pi-autoresearch 使用手册**——自主实验回路(改代码→跑基准→keep/discard→回滚→循环)的完整用法：`/autoresearch` 子命令、`experiment_set`/`experiment` 工具参数、`.auto/` 会话文件(prompt.md/measure.sh/checks.sh/config.json)、多目标 Pareto 模式、置信度评分(MAD)、TIMING 计时、hooks 钩子、`finalize` 整理可评审分支、快捷键开启与故障排查、**脚本化/非交互驱动踩坑**（必须显式 `/autoresearch` 激活、与 pi-codemode-extension 冲突、两段式 `pi -p` + `pi -c` 配方）、**mp 项目实战案例**（渲染提速 5×，输出逐字节不变）
- `pi-autoresearch-internals.md`: **pi-autoresearch 原理与内部实现**——源码级拆解:Extension(基建) vs Skill(领域知识) 的分层、`loop.ts` 纯状态机(event→step→effect,三相位 off/paused/on)、**"无限循环"不是定时器而是 Pi 原生 `{continue:true}` 边界**、`experiment` 工具 18 步执行管线、`METRIC`/`TIMING` 协议与格式闸门、**git 账本协议**(keep 纯代码提交 / discard 存 `refs/autoresearch/attempts/<N>` + 回滚)、Pi 会话树为主 + `.auto/log.jsonl` 为辅的持久化、确定性压缩、MAD 置信度与 Pareto/geomean 判定;附**本机实测复盘**(RPC 模式跑通 4 轮把 Python 循环优化到 O(1))与**已知坑**(discard 时 `git clean -fdq` 会删未跟踪文件、`git add -A` 会卷进无关文件、print 模式驱动不了)
- `opencode-autoresearch-migration.md`: **把 autoresearch 方法论迁移到 OpenCode 的可行性方案**——不搬代码搬**六条不变量**(指标机器可读/判定不由 LLM 说了算/每次尝试只有 keep-discard 两种归宿/工作区永远从上一个已采纳状态出发/续跑用 harness 原生边界/中断即暂停/压缩后从文件重建状态);含 **pi 机制 → OpenCode 原语映射表**(`tool` 插件钩子当裁判、`session.idle`+`session.prompt()` 续跑、`experimental.session.compacting` 确定性压缩、`permission.ask` 免审批、**Automations** experimental REST 定时)、**三档落地路径**(L0 纯提示词 → L1 插件 → L2 闲时)、**六个必须重新设计的点**、落地清单与风险表;附 `opencode-autoresearch/templates/` 参考素材(**未在任何环境安装或跑通**)
- `vscode-copilot-api-gateway/`: **VS Code ↔ Copilot 本地网关的可行性评估**(自研插件 / 让 pi·OpenCode 调用 VS Code 里的 Copilot)——插件源码剖析(路线清单、配置项、安全模型)、自研骨架与工作量(十个候选路径对比 + 消费端能力矩阵)、消费端接入配置片段与合规风险清单
- `skill-authoring-playbook.md`: **工艺手册**——把 skill 写好的 12 条技巧(description 路由公式 / 渐进披露 / 决策表 / preflight / 错误阶梯 / 副作用闸门 / 幂等 / few-shot 边界覆盖等)、AI 当作者/审稿人/测试生成器的三种用法、24 分评审打分表、API 漂移的反脆弱手段,以及一份**可直接投喂 AI 的分阶段深化加工任务书**

## 快速检索
- **AI Agent 是什么(概念主线)**: 查看 `ai-agent.md`；角色人格清单看 `agent-tree.md`；早期素材看 `ai-agent-raw-notes.md`
- 怎么把能力做成 Agent 可调用的 Skill: 查看 `skill-authoring-playbook.md`
- Agent 工程落地(迁移到 VS Code / MCP / 权限): 查看 `vscode-agent-migration/README.md`
- 提示工程: 查看 `prompt.md`
- 本地 LLM / Embedding 部署: 查看 `ollama.md` + `debug-ollama.md`
- llama-server 安装/升级(macOS): 查看 `llama-server-install-macos.md`(brew 装不上时看这篇)
- Embedding 模型稳定性: 查看 `ollama-warmup-pattern.md`(cold-start)+ `embedder-batch-size-tuning.md`(稳态吞吐)
- OCR: 查看 `Python-ocr.md`
- 内部 SaaS(Jira/Confluence)接进 AI 工作流: 查看 `api-docs-to-skills.md`
- 怎么把 skill 写好 / 让 AI 加工: 查看 `skill-authoring-playbook.md`
- 把 pi / OpenCode 迁到 VS Code Agent(含 GCP/K8s 访问与 .zshrc 变量影响评估): 查看 `vscode-agent-migration/README.md`
- 让 pi 自主跑优化循环(性能/体积/训练指标): 查看 `pi-autoresearch.md`(怎么用) + `pi-autoresearch-internals.md`(原理/内部机制/实测复盘)
- 在 OpenCode 上复现同一套自主优化回路(公司环境): 查看 `opencode-autoresearch-migration.md`
- 让 pi / OpenCode 调 VS Code 里的 Copilot(本地 3030 网关、自研插件可行性): 查看 `vscode-copilot-api-gateway/README.md`

## 相关 Skill / 仓库
- 配套 RAG 实现: `~/git/rag/` (基于 Ollama 的本地 RAG pipeline)
- 实测脚本: `~/git/rag/scripts/probe_embedder_batch.py`(batch_size 调优) + `scripts/probe_chunk_tokens.py`(corpus token 分布)

## vscode-agent-migration/ (新增)

把 pi / OpenCode 的 skills / agents / 指令 / MCP / provider 配置迁移到 VS Code 的 GitHub Copilot Agent 的调研与设计。

- `vscode-agent-migration/README.md`: 总览与文档地图
- `vscode-agent-migration/01-迁移总览与概念映射.md`: pi/OpenCode → VS Code 概念与目录映射、版本降级路径
- `vscode-agent-migration/02-Skills迁移规范.md`: SKILL.md 规范、批量迁移、软链农场
- `vscode-agent-migration/03-指令与自定义Agent与Hooks.md`: 全局指令 / custom agent / hooks / pi 扩展降级
- `vscode-agent-migration/04-GCP与Kubernetes实操方案.md`: GCP 项目切换、GKE 登录、kubectl 运维三层方案与合规基线
- `vscode-agent-migration/05-环境变量与密钥影响评估.md`: .zshrc 里的 token 在 Agent 下是否生效(实测 + 5 套方案)
- `vscode-agent-migration/06-迁移执行手册.md`: 交给公司 AI 的 Phase 0-6 可执行手册
- `vscode-agent-migration/07-验收清单与故障排查.md`: 验收清单与故障排查表
- `vscode-agent-migration/templates/`: GCP/GKE skill、custom agent、指令、MCP、设置片段与校验脚本

## vscode-copilot-api-gateway/ (新增)

评估「用 VS Code 暴露本地 Copilot 服务，让 pi / OpenCode 等外部 Agent 工具调用」的可行性,
并对比「现成第三方插件 / 自研内部插件 / Copilot CLI 与 ACP / 消费端原生 provider / 统一网关 / MCP / VS Code Agent Host(AHP) / 反向 Custom Endpoint」十条路径。

- `vscode-copilot-api-gateway/README.md`: 总览、参考链接、关键事实速查
- `vscode-copilot-api-gateway/01-plugin-anatomy.md`: `github-copilot-api-vscode` 源码级拆解(架构、路由清单、配置项、安全模型、可复用部分)
- `vscode-copilot-api-gateway/02-self-build-feasibility.md`: 自研 VS Code 网关插件的 API 依赖、最小骨架、MVP 边界、10 个坑、工作量估算
- `vscode-copilot-api-gateway/03-option-comparison-and-integration.md`: 十方案对比、OpenCode/pi/Continue/aider 消费端能力矩阵、推荐路线与两周 spike 排期、pi/OpenCode 接入配置、风险合规清单
- `vscode-copilot-api-gateway/templates/`: pi `models.json`、OpenCode `opencode.jsonc`、VS Code 设置片段
