# templates · 可直接复制的模板与脚本

这些是**设计与样例**，不作用于任何现网配置；按需复制到目标位置后再使用。

## 目录

| 路径 | 用途 | 目标位置 |
| --- | --- | --- |
| `skills/gcp-project-switch/SKILL.md` | GCP 项目/账号/配置切换（只读优先，切换需确认） | `~/.copilot/skills/gcp-project-switch/` |
| `skills/gke-cluster-ops/SKILL.md` | GKE 集群发现、取凭据、kubectl 只读排障 | `~/.copilot/skills/gke-cluster-ops/` |
| `agents/code-simplifier.agent.md` | 由 pi/OpenCode 的 code-simplifier 转成的 custom agent | `~/.copilot/agents/` |
| `agents/gcp-operator.agent.md` | 只读型 GCP/GKE 运维 agent | `~/.copilot/agents/` |
| `instructions/copilot-instructions.md` | 用户级全局指令样例（对应 pi 的 APPEND_SYSTEM.md） | `~/.copilot/copilot-instructions.md` |
| `instructions/gcp.instructions.md` | 按文件 glob 生效的项目级指令样例 | `.github/instructions/gcp.instructions.md` |
| `mcp/mcp-config.json` | MCP server 配置样例（Kubernetes） | `~/.copilot/mcp-config.json` |
| `settings/user-settings.snippet.json` | 终端自动放行规则 + 沙箱 + shell profile 初始化 | `~/.config/Code/User/settings.json`（合并） |
| `scripts/validate_skills.py` | 校验 skill 是否符合 VS Code / agentskills.io 规范 | 任意位置 |
| `scripts/link-skills-to-copilot.sh` | 建立软链农场（symlink farm），把外部 skill 接入 VS Code | 任意位置 |
| `skills/gcp-agent-credentials/SKILL.md` | 让 Agent 用本机凭据文件但**值不回显**的取用协议 | `~/.copilot/skills/gcp-agent-credentials/` |
| `scripts/with-agent-env.sh` | 把凭据文件注入子进程；`--list-names` 只列变量名 | `~/.agent/with-agent-env.sh` |
| `scripts/env-preflight.sh` | 环境与凭据存在性预检（只报存在性，不打印密钥值） | 任意位置 |

## 脚本用法速查

```bash
# 1) 校验
python3 scripts/validate_skills.py ~/.copilot/skills

# 2) 建软链农场（先 dry-run）
bash scripts/link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills --dry-run
bash scripts/link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills

# 只接入指定几个（推荐，避免污染 / 菜单）
bash scripts/link-skills-to-copilot.sh \
  --from ~/git/knowledge/skills/.agents/skills --to ~/.copilot/skills \
  --include gcloud --include gke-observability

# VS Code 不跟随目录软链时改用复制
bash scripts/link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills --copy --force

# 3) 环境预检
bash scripts/env-preflight.sh
```

## 注意

- 所有 skill 的 `name` 必须与目录名一致，且只含小写字母/数字/连字符，否则 **VS Code 会静默跳过**。
- 模板里的 `gcp-project-switch` 设置了 `disable-model-invocation: true`（只能手动 `/` 调用），
  因为它会改变全局 gcloud 配置。
- `gke-cluster-ops` 允许模型自动触发，但正文里把变更类命令列为硬性禁止（需人工确认）。
- 脚本只读源目录，永不修改或删除 pi / OpenCode 的原始资产。
