# 02 · Skills 迁移规范

> 读者：负责把 `SKILL.md` 从 pi/OpenCode 搬到 VS Code 的人。
> 目标：**搬运成本 ≈ 0，同时保证 VS Code 能加载、能被模型正确触发**。

---

## 1. 格式规范（VS Code Agent Skills）

### 1.1 目录结构

```
<skill-root>/
└── <skill-name>/                # 目录名 == frontmatter 的 name
    ├── SKILL.md                 # 必需
    ├── references/              # 可选：参考资料
    ├── scripts/                 # 可选：可执行脚本
    ├── assets/                  # 可选：模板/图片
    └── examples/                # 可选：示例
```

- skill 是一个**目录**，不是一个文件。搬的时候要搬整个目录。
- skill 内部文件用 **Markdown 链接** 或 `#file:` 引用，路径**相对于 SKILL.md**：
  ``test script` (./scripts/test-template.js，示例)`、`#file:./scripts/x.sh`。
- 引用用户主目录用 `~` 或 `~/`：`#file:~/skills/xxx/SKILL.md`。
- 路径统一用 `/` 分隔符（跨平台可移植）。

### 1.2 frontmatter 字段

| 字段 | 必填 | 约束 | 说明 |
| --- | --- | --- | --- |
| `name` | ✅ | 只允许小写字母、数字、连字符；必须等于父目录名；≤64 字符 | 违规 → **静默不加载** |
| `description` | ✅ | ≤1024 字符 | 决定“模型何时自动加载”，是**最重要**的字段 |
| `argument-hint` | — | 字符串 | 作为 `/命令` 时的输入提示 |
| `user-invocable` | — | 默认 true | false = 不出现在 `/` 菜单，仅模型自动加载 |
| `disable-model-invocation` | — | 默认 false | true = 只能手动 `/` 调用 |
| `context` | — | 默认 inline；`fork` = 在独立子代理上下文执行 | fork 需开启 `github.copilot.chat.skillTool.enabled`（实验） |

四种“可见性”组合：

| 配置 | `/` 菜单 | 模型自动加载 | 用途 |
| --- | --- | --- | --- |
| 都不写（默认） | ✅ | ✅ | 通用 skill |
| `user-invocable: false` | ❌ | ✅ | 纯背景知识（长、只在相关时读） |
| `disable-model-invocation: true` | ✅ | ❌ | 只想手动触发的流程（如变更类操作） |
| 两个都设 | ❌ | ❌ | 停用 |

> **对 GCP 场景的直接含义**：所有会**改动生产环境**的 skill（kubectl apply / delete / gcloud 修改类）
> 一律加 `disable-model-invocation: true`，避免模型自作主张调用。

### 1.3 description 写法规范

模型是**靠 description 做自动匹配**的。差评 skill = 模型永远不加载它。

推荐句式（动作 + 触发条件 + 关键词）：

```yaml
description: >
  Switch the active Google Cloud project, list GKE clusters, and fetch cluster
  credentials. Use when the user mentions GCP project switching, gcloud config,
  cluster login, get-credentials, or "connect to cluster". Covers gcloud and
  kubectl context setup; read-only by default.
```

必须包含：
1. **做什么**（动词开头）；
2. **什么时候用**（Use when …）；
3. **关键词**（gcloud / kubectl / GKE / project / cluster …，中英文都写，模型匹配更稳）。

避免：
- 只写“某某工具的使用说明”（没有触发条件）；
- 把操作手册整段塞进 description（应放正文，按需加载）。

---

## 2. 迁移流程（批量）

### 2.1 Step 1 · 盘点

```bash
# 找出所有候选 skill 根
ls -d ~/.pi/agent/skills/*/ 2>/dev/null
ls -d ~/.config/opencode/skills/*/ 2>/dev/null
ls -d /Users/lex/git/knowledge/skills/*/ 2>/dev/null | head -50
```

### 2.2 Step 2 · 批量校验（不改文件，先看问题）

```bash
python3 templates/scripts/validate_skills.py ~/.pi/agent/skills
python3 templates/scripts/validate_skills.py /Users/lex/git/knowledge/skills/.agents/skills
```

脚本会检查：
- frontmatter 是否存在、是否有 `name`/`description`；
- `name` 是否匹配目录名、是否含非法字符、是否超长；
- `description` 是否超长、是否为空；
- 是否残留 pi/OpenCode 私有字段（如 `mode:`、`allowed-tools:`）；
- 是否引用了不存在的相对路径（脚本/参考文件）。

输出分级：**ERROR**（必须改，否则不加载）/ **WARN**（建议改）/ **INFO**（可选优化）。

### 2.3 Step 3 · 建立软链农场（推荐，不复制）

理由：
- 源 skill 仍在 pi / 知识库里更新，VS Code 侧自动同步；
- 不产生副本，不会出现“两份内容不一致”；
- 一份资产同时喂给 Copilot / Claude / Codex 三个 harness。

```bash
# 单个
ln -s ~/.pi/agent/skills/code-simplifier ~/.copilot/skills/code-simplifier

# 批量（脚本）
bash templates/scripts/link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills --dry-run
bash templates/scripts/link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills
```

> **软链是否被 VS Code 跟随**：官方文档没有明说目录软链的跟随行为，
> 因此脚本提供 `--copy` 模式作为兜底（复制而非链接）。落地时**先验证软链**，
> 不行再改复制。验证方法见 07 章 “skill 出现在 / 菜单但内容不对”。

### 2.4 Step 4 · 修 frontmatter

典型改动：

| 源（pi/OpenCode） | 目标（VS Code） |
| --- | --- |
| `name: MySkill`（大写） | `name: my-skill`（并把目录改成 `my-skill`） |
| `name: org/tool` | `name: tool`（去掉命名空间） |
| `mode: subagent` | 删除（subagent 语义改用 custom agent） |
| `allowed-tools: [Bash, Read]` | 删除；工具限制放到 custom agent 的 `tools:` |
| `metadata: {...}` | 可保留（不参与匹配），但建议删 |
| 无 description | 必须补 |

### 2.5 Step 5 · 验证（三层）

1. **发现层**：`Chat: Open Customizations` → Skills 页 → 能看到该 skill，无 file error。
2. **调用层**：新开会话 → 输入 `/` → 能看到 → 手动跑一次小任务。
3. **自动层**：用一句匹配 description 的自然语言请求，看模型是否**主动**加载了它
   （展开工具/上下文调用可确认）。

> 官方提醒：**“能被安装/发现” ≠ “模型每次都会选它”**。自动触发必须单独测。

---

## 3. 知识库接入策略（1551 个 SKILL.md 怎么办）

### 3.1 三层模型

| 层 | 内容 | 位置 | 数量 |
| --- | --- | --- | --- |
| **常驻层** | 高频、GCP 运维、代码质量、写作 | `~/.copilot/skills/`（软链） | 10~30 |
| **按需层** | 其余全部 | 留在 `knowledge/skills/`，被常驻 skill 以 `#file:` 引用 | 1500+ |
| **临时层** | 一次性任务所需 | 任务开始时软链，任务后清理 | 0~5 |

### 3.2 推荐的常驻清单（GCP 运维视角）

| skill | 来源 | 作用 |
| --- | --- | --- |
| `gcp-project-switch` | 本目录 `templates/skills/gcp-project-switch` | 项目/账号切换、当前上下文自检 |
| `gke-cluster-ops` | 本目录 `templates/skills/gke-cluster-ops` | 集群列举、取凭据、kubectl 排障 |
| `gcloud` | `knowledge/skills/.agents/skills/gcloud` | gcloud 命令族（官方 google/skills 出品，含 `gcloud help` 强制校验纪律） |
| `gke-observability` | `knowledge/skills/.agents/skills/gke-observability` | GKE 可观测性 |
| `gke-cluster-autoscaler` | `knowledge/skills/.agents/skills/gke-cluster-autoscaler` | 弹性伸缩 |
| `bigquery-optimization` | `knowledge/skills/.agents/skills/bigquery-optimization` | BigQuery 优化 |
| `code-simplifier` | `~/.pi/agent/skills/code-simplifier` | 代码简化（原 pi 资产） |
| `gcp`（伞形） | `knowledge/skills/gcp` | GCP/GKE 专家人格 + 子主题索引 |

> `knowledge/skills/gcp/SKILL.md` 本身是**伞形索引**（内含 `gcp-iap-tunnel`、`gke-ipam`、
> `cloud-sql-psc-ports` 等子主题的摘要），适合做“入口 skill”，
> 子主题的完整内容仍在 `knowledge/skills/gcp/<子主题>/`。

### 3.3 用 description 里的关键词提升命中率

知识库里很多 skill 的 description 是中文或过于抽象。对**常驻层**的 skill，
建议把 description 改写成“中文语义 + 英文命令关键词”的双语形式，例如：

```yaml
description: >
  GCP/GKE 运维专家：GKE 集群排障、Gateway API、IAP 隧道、Cloud SQL PSC 端口映射、
  Gatekeeper 策略审计。Use when the user mentions GKE, kubectl, gcloud, cluster,
  ingress, gateway, psc, iap tunnel, or policy audit.
```

---

## 4. 需要“改写”而不是“搬运”的 skill（典型）

| skill | 问题 | 处理 |
| --- | --- | --- |
| `rex-md-links`（pi 资产） | 依赖 Pi 的 “Rex Markdown” 扩展做链接改写；VS Code 没有这个扩展 | 拆成两部分：① `~/.copilot/copilot-instructions.md` 里保留“输出 .md 引用用 Markdown 链接”的规范；② skill 正文保留判定的 4 条规则 + `check.sh` 脚本（作为普通脚本调用） |
| 任何绑定 pi 工具名的 skill（如 `pi_read`、`bash(cmd=...)`） | 工具名不存在 | 改成通用终端命令描述 |
| 任何引用 `~/.pi` 绝对路径的 skill | 路径在别的机器不存在 | 改成 `#file:~/...` 或相对链接 |
| 任何 `allowed-tools` 风格字段 | 字段不识别 | 删除，改由 custom agent 的 `tools:` 控制 |

---

## 5. 与其它 harness 共存的目录规划

```
~/.copilot/skills/      # Copilot harness（公司主用）
~/.claude/skills/       # Claude harness（备选）
~/.agents/skills/       # Codex harness（备选）
```

同一份 skill 用软链同时指向上面三处即可“一源三用”。
注意：**不要**把 skill 放进 `.github/skills/` 提交到公司仓库，除非你确认团队都需要它
（仓库内 skill 会随仓库分发给所有同事，并可能被企业策略扫描）。

---

## 6. 验收标准

- [ ] 校验脚本对常驻层 skill 报告 **0 ERROR**。
- [ ] 每个常驻 skill 在 `/` 菜单可见，手动执行成功。
- [ ] 至少 2 个 skill 的**自动触发**被验证过（用自然语言请求，不用 `/`）。
- [ ] 变更类 skill 均已设置 `disable-model-invocation: true`。
- [ ] 软链模式下源目录更新后，VS Code 新会话能看到更新（或已切换为复制模式并接受同步成本）。
