# autoresearch 参考素材（OpenCode）

> ⚠️ **这是参考素材，不是成品集成。**
> 这些文件**没有在任何 OpenCode 环境里安装过，也没有跑通过一次完整循环**。
> 放在这里只是让你的 OpenCode 少走弯路——按 
> `../opencode-autoresearch-migration.md` 的契约**改写**，而不是照抄。
> 完全可以只用迁移文档的正文、由你的 OpenCode 从零写。

方法论与原理见 `../opencode-autoresearch-migration.md`。

## 拷进你的项目

```bash
cp -r <此目录>/. /path/to/your/project/
```

得到：

```text
AGENTS.autoresearch.md                     → 合并进项目的 AGENTS.md（必做）
.opencode/commands/autoresearch.md          → /autoresearch 命令（必做）
.opencode/agents/autoresearch.md            → 实验员 agent（必做）
.opencode/skills/autoresearch/SKILL.md      → "怎么建会话"的 skill（必做）
.opencode/plugins/autoresearch.ts           → 裁判 + 账本 + 续跑（L1，可选但强烈建议）
.auto/measure.sh                            → 基准脚本（必改：换成你的）
.auto/prompt.md                             → 会话剧本（必改：换成你的）
.auto/config.json                           → 预算与噪声阈值（按需调）
```

## 落地顺序

1. **改 `.auto/measure.sh`**：换成你的基准，输出 `METRIC <name>=<number>`。
   ```bash
   chmod +x .auto/measure.sh
   ./.auto/measure.sh    # 必须看到 METRIC 行
   ```
2. **改 `.auto/prompt.md`**：目标 / 指标（**方向别搞反**）/ 作用域 / 禁改清单 / 约束。
3. **合并 `AGENTS.autoresearch.md`** 到项目 `AGENTS.md` 末尾。
4. **确保 `.auto/` 不进 git**：
   ```bash
   grep -qxF '.auto/' .git/info/exclude 2>/dev/null || echo '.auto/' >> .git/info/exclude
   ```
5. **在 OpenCode 里跑**：
   ```text
   /autoresearch <一句话说清目标>
   ```

## L1（可选）：装上插件

把 `.opencode/plugins/autoresearch.ts` 放好，`/reload`，然后确认 agent 能看到
`experiment` / `experiment_set` 两个工具。插件提供：

- `experiment_set`：记录指标名 / 单位 / 方向 / 噪声阈值
- `experiment`：跑基准 → 解析 METRIC → 判定 keep/discard → git 提交或归档回滚 → 落日志
- `session.idle` 钩子：满足条件时自动续下一轮
- 确定性压缩钩子：上下文压缩后从 `.auto/` 重建状态
- `permission.ask` 钩子：无人值守时免审批

> 插件已在 OpenCode v2.6.3 + bun 下通过 `bun build` 与 import 验证。
> 它是**骨架**：`checks.sh` 背压、多目标 Pareto、MAD 置信度、frontier 分支等
> 高级特性按需再加（pi-autoresearch 的对应实现见 `../../pi-autoresearch-internals.md`）。

## 安全（重要）

- **用专用分支或 worktree**。discard 会执行 `git clean -fdq`，**删掉所有未跟踪文件**。
- 跑之前把工作区 commit 干净。
- `keep` 时是 `git add -A`（排除 `.auto/`），工作区里其他未提交文件会被**卷进实验 commit**。

## 闲时跑

见迁移文档 §5：OpenCode 的 Automations（experimental REST）、cron + `opencode run`、
或插件里的 `session.prompt()` 自续。
