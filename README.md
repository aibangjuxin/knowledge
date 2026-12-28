# Knowledge

> Lex's personal knowledge base — cloud architecture, AI, developer tools, and everything in between.

![Knowledge Workspace](https://img.shields.io/badge/Workspace-Knowledge-blue)
![Platform-macOS](https://img.shields.io/badge/Platform-macOS-purple)
![AI-GCP%20focused](https://img.shields.io/badge/Focus-GCP%20%7C%20AI%20%7C%20K8s-green)

---

## 🗂️ Workspace Structure

> 目录按「领域」组织：同一领域的笔记、脚本、素材放在一起，跨领域主题用顶层目录收敛。
> 详细的整理评估与移动记录见 [REPO-STRUCTURE-PLAN.md](./REPO-STRUCTURE-PLAN.md)。

### 基础设施与云

| Path            | Description                                                             |
| --------------- | ----------------------------------------------------------------------- |
| `gcp/`          | GCP 架构（主线）：按 10 大技术域分类 —— 计算 / 数据 / 网络 / 网格 / 平台 / 安全 / 可观测 / 运维 / 迁移 / ADR |
| `cloud/`        | 通用云实践：aws、ali、docker、k8s（含 `cloud/k8s/Mytools/`）            |
| `OPA-Gatekeeper/` | OPA Gatekeeper 准入控制：Rego 策略、PolicyController 对比              |
| `devops/`       | 交付与自动化：CI/CD、GitOps、Buildpacks、应用生命周期、Helm 迁移         |
| `sre/`          | SRE 实践：SLO、故障响应、监控、日志与 Header 追踪                        |
| `safe/`         | 安全：CVE/CWE 修复、证书、跨站、密钥与合规                                |

### 开发与工程

| Path            | Description                                                     |
| --------------- | --------------------------------------------------------------- |
| `develop/`      | 语言与工具链：go、java、node、python、rust、React、shell-review、xml |
| `bin/`          | 可执行工具脚本：git 辅助、fm、链接检查、索引生成器               |
| `scripts/`      | 仓库闸门脚本：脱敏检查 / 替换 / 钩子安装                        |
| `database/`     | 数据库：SQL、Redis、数据建模                                    |
| `system-design/` | 系统设计：权衡与 cheatsheet                                    |
| `vscode/`       | VS Code 插件与离线安装包                                       |

### AI 与 Agent

| Path            | Description                                |
| --------------- | ------------------------------------------ |
| `ai/`           | AI 工具与用法：prompt、mindmap、docs、concept |
| `OpenAI/`       | OpenAI API 与用法笔记                      |
| `skills/`       | Agent 技能定义（SKILL.md 格式）            |
| `ai-newsletter/` | AI 趋势通讯稿                              |

### 概念与架构

| Path           | Description                                              |
| -------------- | -------------------------------------------------------- |
| `concept/`     | 概念与方法论：`api-service/`、`docs/`（mindmap 范例、知识库管理） |
| `gateway/`     | 网关体系：kong、higress、etna、「无网关」方案             |
| `webservice/`  | Web 服务：nginx、apache、squid、pdf 资料                  |
| `flow/`        | 流量链路与架构图集：Mermaid、Excalidraw                   |
| `linux/`       | Linux：systemd、网络、dns、`howgit/`、shell              |
| `macos/`       | macOS 与 Apple 生态：终端工具、脚本、native-tools          |

### 个人与素材

| Path             | Description                                    |
| ---------------- | ---------------------------------------------- |
| `English/`       | 英文学习：词汇积累与职场话术模板               |
| `presentations/` | PPT 演示文稿：AppDynamics、reCAPTCHA           |
| `misc/`          | 个人杂项 + 已解散目录的历史说明                |
| `docs/`          | 站点文档（GitHub Pages 渲染产物与源文件）      |
| `gif/`           | 图片素材                                       |
| `shortcut/`      | Apple Shortcuts 与 CLI 快捷流程                |
| `best-practices/` | 通用最佳实践                                  |

### 根目录文件（位置固定，请勿移动）

| Path                    | 说明                                                     |
| ----------------------- | -------------------------------------------------------- |
| `push-llama.sh` / `push.sh` | 脱敏推送流程入口，`alias pushc` 依赖其原位       |
| `AGENTS.md`            | AI Agent 在本仓库的工作约定                              |
| `knowledge-mindmap.md` | 全库思维导图索引                                        |
| `REPO-STRUCTURE-PLAN.md` | 目录整理评估与执行记录                                 |
| `verify-search.md`     | 检索索引（由 `bin/gen-verify-search.py` 生成）          |
| `test-merge.sh` / `skills-lock.json` | `alias merge` 与技能锁文件                 |

## 💡 Core Philosophy

> **From command-driven to model-driven.**

```
Concept → Resource Model → Dependencies → Command
```

When working with complex systems (GCP, Kubernetes, Linux), the natural tendency is:

```
Find a command → Change parameters → Execute → Error → Repeat
```

The better approach:

```
Understand the resource model → Map dependencies → Then execute.
```

### The Four Layers

1. **Concept** — What is this resource? What problem does it solve?
2. **Resource Model** — What are its required/optional/read-only fields?
3. **Dependencies** — What must exist before this resource can be created?
4. **Command** — Only after understanding 1–3 does the command make sense.

### The Three Self-Checks

Before creating any resource, ask:

1. **Position** — Where does this resource sit in the architecture?
2. **Dependencies** — What other resources does it depend on?
3. **Abstraction** — Which layer of the API does my command target? (REST / Terraform / gcloud / Console)

> Command is not a design tool — it is only an execution tool.

---

## 🚀 Quick Start

```bash
# Navigate to workspace
cd ~/git/knowledge

# Pick a topic
cd gcp && cat README.md
cd cloud/k8s
cd ai/docs

# Run a utility
./bin/git-auto-commit.sh   # 自动提交并推送
./bin/fm.sh                 # 文件管理小工具
```

---

## 🔧 AI Agent Integration

This workspace includes `AGENTS.md` — designed for AI coding agents
(Claude Code, Codex, Hermes Agent, etc.).

```
knowledge/
├── AGENTS.md          # Agent instructions (this workspace's contract)
├── skills/            # Skill definitions (SKILL.md format)
│   ├── architectrue/  # GCP/GKE architecture partner
│   ├── mac-stats/     # Mac system stats
│   └── ...
└── ai/prompt/         # Prompt templates
```

When an AI agent operates in this workspace, it reads `AGENTS.md` and the
corresponding skill files to understand context, conventions, and constraints.

---

## 📊 Workspace Stats

```bash
find ~/git/knowledge -maxdepth 1 -type d | wc -l   # directories
find ~/git/knowledge -name "*.md" | wc -l           # markdown files
find ~/git/knowledge -name "*.sh" | wc -l           # shell scripts
```

---

## 📝 Contributing

This is a personal knowledge base. Structure conventions:

- One topic → one directory
- `README.md` inside each directory explains the topic
- Scripts in `bin/` are executable utilities
- Skills in `skills/` follow the `SKILL.md` format

---

> **Knowledge compounds. Document what you learn, and it becomes searchable forever.**
