# VS Code Agent 迁移设计（从 pi / OpenCode 迁到 VS Code）

> 目标：**在不违反公司“禁用 pi / OpenCode / 独立 AI CLI”规定的前提下**，把已有的
> skills、agents、指令、MCP、模型接入能力，平滑迁移到 **公司允许的 VS Code Agent**
> （GitHub Copilot Chat / Agents window / Agent mode），并让 Agent 能够
> **登录/访问 GCP Project 与 GKE 集群、执行 gcloud / kubectl 命令**。
>
> 本目录是**设计与执行手册**：只做方案设计与模板准备，不改动你机器上的任何现网配置。

---

## 0. 一页速览（TL;DR）

| 问题 | 结论 |
| --- | --- |
| pi/OpenCode 的 skill 能不能直接用？ | **能**。VS Code 的 Agent Skills 是开放标准（agentskills.io），`SKILL.md` 格式与 pi/OpenCode 基本一致，只需修 frontmatter 字段名与目录名。 |
| 要改代码吗？ | **基本不用**。绝大多数 skill 是纯 Markdown 指令，复制/软链即可。 |
| 放在哪里？ | Copilot harness：项目级 `.github/skills/<name>/SKILL.md`，用户级 `~/.copilot/skills/<name>/SKILL.md`。 |
| 公司机器上 VS Code 版本旧、找不到新特性怎么办？ | 有**三代降级路径**（原生目录 → 编辑器转发 `chat.agentSkillsLocations` → 换 harness），见 [01 章](01-迁移总览与概念映射.md)。 |
| Agent 能不能跑 gcloud / kubectl？ | **能**，主路径就是终端工具（shell tool）+ 一个“只读优先”的 GCP skill。 |
| 登录 GCP 集群需要把 token 交给 Agent 吗？ | **不需要**。用 ADC（`gcloud auth application-default login`）+ `~/.kube/config`，凭据留在磁盘上，Agent 只调用 CLI。 |
| `.zshrc` 里的环境变量会不会丢？ | **会，而且这是最常见的坑**：VS Code 从 Dock 启动时不读 `.zshrc`；Agent 的 shell 工具默认也**不读** `.zshrc`。详见 [05 章](05-环境变量与密钥影响评估.md)。 |
| 能不能让 Agent **自己从本机文件里取凭据**？ | **能，这正是推荐做法**：用 `with-agent-env.sh` 把凭据文件注入子进程，值在子进程内展开、不回显到对话。详见 [05 章 `4.9](05-环境变量与密钥影响评估.md)。 |
| 公司合规风险？ | 提供了[沙箱、审批规则、只读白名单、密钥不入上下文](04-GCP与Kubernetes实操方案.md)四条控制线，可直接交给 IT/安全复核。 |

---

## 1. 文档地图

| 文档 | 读者 | 内容 |
| --- | --- | --- |
| [01-迁移总览与概念映射.md](01-迁移总览与概念映射.md) | 决策者 / 实施者 | pi/OpenCode 概念 → VS Code 概念映射表；目录位置权威表；harness 选择；版本适配与降级路径 |
| [02-Skills迁移规范.md](02-Skills迁移规范.md) | 实施者 | SKILL.md 规范与校验规则、批量迁移流程、软链农场方案、迁移自检脚本 |
| [03-指令与自定义Agent与Hooks.md](03-指令与自定义Agent与Hooks.md) | 实施者 | `APPEND_SYSTEM.md` / AGENTS.md / `.instructions.md` 迁移；`agents/*.md` → `.agent.md` 迁移；pi 扩展（TypeScript）如何降级重写 |
| [04-GCP与Kubernetes实操方案.md](04-GCP与Kubernetes实操方案.md) | 实施者 / IT | GCP 项目切换、GKE 登录、kubectl 运维三层方案；认证链路；审批规则；MCP 备选；合规基线 |
| [05-环境变量与密钥影响评估.md](05-环境变量与密钥影响评估.md) | **必读** | `.zshrc` 里的 token/密码在 VS Code Agent 下是否还生效：三个执行平面逐一评估 + 5 套解决方案 + 验证方法 |
| [06-迁移执行手册.md](06-迁移执行手册.md) | **给“公司里的 AI”** | 6 个 Phase 的可执行步骤、命令、验收标准；开篇有可直接粘贴的执行提示词 |
| [07-验收清单与故障排查.md](07-验收清单与故障排查.md) | 实施者 / 验收人 | 迁移前后对照验收清单；常见故障的现象→原因→修复 |
| [templates/](templates/) | 实施者 | 可直接复制的模板：GCP skill、GKE skill、custom agent、指令文件、MCP 配置、VS Code 设置片段、校验/软链/环境预检脚本 |

---

## 2. 五分钟跑通（个人机器自测，不涉及公司资产）

```bash
# 1) 建用户级技能目录
mkdir -p ~/.copilot/skills

# 2) 把 pi 的 skill 软链过去（不复制、不污染源）
ln -s ~/.pi/agent/skills/code-simplifier ~/.copilot/skills/code-simplifier

# 3) 校验所有 skill 是否符合 VS Code 的 frontmatter 规范
python3 templates/scripts/validate_skills.py ~/.copilot/skills

# 4) 打开 VS Code → Chat → 输入 / ，看 code-simplifier 是否出现在列表里
```

能出现在 `/` 菜单里并成功执行一次，就说明**迁移机制成立**，剩下的都是内容搬运。

---

## 3. 给“公司里那台电脑上的 AI”的执行入口

把 [06-迁移执行手册.md](06-迁移执行手册.md) 整篇读进去，然后按手册里的 **执行提示词（Phase 0 开场白）** 开工。
手册内含：每一步的命令、预期输出、失败回滚、以及“完成定义（DoD）”。

---

## 4. 关键事实来源（本文档结论的出处）

本文档基于以下**实际抓取**的一手资料（2026-12 抓取）：

- VS Code 官方文档 `code.visualstudio.com/docs/agent-customization/*`（skills / custom agents / MCP / hooks / prompts / model providers）
- VS Code 官方文档 `code.visualstudio.com/docs/agents/reference/*`（各格式引用页）
- 本机实测：VS Code **1.141.0** + GitHub Copilot 扩展 **1.388.0**（部分新特性不可用，见 01 章“版本适配”）
- 本机现状盘点：`~/.pi/agent/`、`~/.config/opencode/`、`/Users/lex/git/knowledge/skills/`（含 1551 个 `SKILL.md` 的技能库）

> 官方文档快照已抓取到 `/tmp/vscdocs/`，需要复核时可直接重抓对应 URL。
