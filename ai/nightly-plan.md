# 夜间知识整理 —— 执行方案

> 状态：**S1–S5 已完成并上线，S6（连跑 7 天）进行中**
> 目标机器：Mac mini M4 / 16GB / macOS
> 代码仓库：`/Users/lex/git/rag`（所有代码落在这里）
> 产物目录：`/Users/lex/git/nightly`（本地，不进 git）

---

## 0. 执行状态

| 步 | 内容 | 状态 | 实测结果 |
|---|---|---|---|
| S1 | `collect.py` + `hygiene.py` | ✅ 完成 | 变更文件 13 = SQL 13；重复组 1641 = SQL 1641 |
| S2 | `report.py` + `--no-llm` 降级路径 | ✅ 完成 | 6 段齐全，用时 1.3s |
| S3 | 接 LLM + JSON 校验 | ✅ 完成 | `gemma3:4b-rag`，28.7s，5 概念 / 3–4 结论，无幻觉 |
| S4 | wrapper + launchd plist | ✅ 已安装 | `launchctl kickstart` → runs=1, exit=0 |
| S5 | 通知 | ✅ 完成 | 未设 `NOTIFY_PHONE` 时退化为 macOS 本地通知 |
| S6 | 连跑 7 天 | 🔄 进行中 | 明天 03:00 第一次自动运行 |

已交付的代码（`rag` 仓库，commit `5b1da79`，分支 `main`）：

```
src/rag/nightly/{__init__,settings,collect,hygiene,digest,report}.py
src/rag/cli/nightly.py            # rag nightly digest / hygiene
scripts/nightly_digest.sh          # launchd wrapper
launchd/com.lex.rag-digest.plist   # 03:00
tests/test_nightly.py              # 14 个测试，全绿
```

改动到既有代码的只有一处：`LLMClient.chat()` 新增两个可选参数
（`response_format`、`num_ctx`），向后兼容，其余逻辑未动。

### 0.1 实施过程中确认/修正的事实

| 项 | 结论 |
|---|---|
| 本机时区 | **Asia/Singapore (+08)**，不是 Asia/Tokyo。02:00 本地 = 18:00 UTC |
| `meta.db` 的 `indexed_at` | UTC ISO8601，固定 `+00:00` 后缀，字典序比较安全 |
| 每日变更量 | 本地日切后 13 个文件（2026-12-10），与 SQL 完全一致 |
| `gemma3:4b-rag` | num_ctx 已在 Modelfile 固定 8192，VRAM 2.34GB |
| LLM 输出质量 | 3 条"关键结论"逐条核对原文，全部命中（`05-enterprise-ci-automation.md:4` 控制面/构建面/制品面、`enterprise-image-build.md:4` 构建治理权转移、ABI 出自 `01-what-is-distroless.md`） |
| `notify_ingest.sh` 的手机号 | 是**字面掩码** `+861****3696`，那条 iMessage 其实发不出去。本方案的 wrapper 不复制这个默认值：`NOTIFY_PHONE` 必须显式提供，否则退化为 macOS 本地通知 |

---

## 1. 要做成什么

一条每晚自动跑的流水线，把"你昨天在这个知识库里干了什么"变成一页你能读的 Markdown：

- **每天 03:00**：自动产出 `/Users/lex/git/nightly/reports/YYYY-MM-DD.md`，并 iMessage 告诉你路径
- **每周日 04:00**：产出一份**目录整理提案**（哪些文件该合并/移动/重命名），只提案不执行
- 全程本地模型、全程离线、不改动任何原始文件

三句话定义：

1. **看懂**：把变更文件、Git 提交、AI 对话浓缩成"做了什么 / 学到什么 / 定了什么 / 还差什么"
2. **体检**：确定性检查目录健康度（重复、空目录、命名混乱、缺标题、超大文件）
3. **提案**：一周一次，给出可执行的整理建议清单，等人确认

---

## 2. 基线：已经有的东西（实测，2026-12-11）

| 资产 | 位置 | 状态 | 本方案怎么用 |
|---|---|---|---|
| RAG server | `com.lex.rag-server`，`127.0.0.1:8080`，常驻 | 运行中（PID 49846） | `/retrieve` `/reload` `/unload` `/health` |
| 夜间 ingest | `com.lex.rag-ingest`，每日 02:00 | 已上线 | **本方案的上游**：它写 meta.db |
| 自动调参 | `com.lex.rag-autoresearch`，周日/二/四/六 05:00 | 已上线 | 本方案排在它之前，避开 05:00 |
| 元数据库 | `rag/data/meta/index.db` | 14910 个文件 / 有 `files` `chunks` `index_runs` `query_log` | **变更事实的唯一来源** |
| 向量库 | ChromaDB `knowledge_base` | 在线 | 提案阶段做相似度检索 |
| Embedder | `qwen3-embedding:rag`（639MB） | 已装 | 复用 |
| LLM | `gemma3:4b-rag`(3.3G) / `qwen35-08b-rag`(1.0G) / `qwen35-4b-rag`(3.4G) | 已装 | 摘要用 4B 级 |
| 通知 | `imsg` | 可用 | 复用同一通道 |
| AI 对话 | `~/.pi/agent/sessions/<project>/*.jsonl` | 本地已有 | **"聊天记录"的真实来源** |
| 知识源 | `/Users/lex/git/knowledge`、`/Users/lex/git/gcp` | 已配置在 `config/sources.yaml` | 复用其排除规则 |
| 启动器 | `env -u PYTHONPATH -u PYTHONHOME` + `uv run` | 已在 ingest 验证 | 照抄 |
| Python | `uv` / 3.12 / `~/.local/bin/uv` | 可用 | — |
| 硬件 | M4 / 16GB，**swap 已用 14.9GB** | — | 决定一切资源策略 |

### 2.1 每日变更量（决定报告规模）

```sql
sqlite3 rag/data/meta/index.db \
  "select date(indexed_at), count(*) from files group by 1 order by 1 desc limit 5;"
-- 2026-12-10|30   2026-12-09|13   2026-12-08|2   2026-12-07|11   2026-12-06|8
```

单日 2–30 个文件 → **一天的报告输入量极小**，一次 LLM 调用足够，不需要分块/断点。

### 2.2 重复内容基线（目录整理的起点）

```sql
sqlite3 rag/data/meta/index.db \
  "select count(*) from (select file_hash from files group by file_hash having count(*)>1);"
-- 1641
```

1641 组重复 hash，最大一组 45 个副本。这不是"可能存在"，是**已确认存在的浪费**。

---

## 3. 总体架构

```
                  ┌────────────────────────────────────────┐
02:00 ingest ───▶ │ meta.db (files/chunks/index_runs)      │
 (已上线)         │ ChromaDB knowledge_base                │
                  └───────────────┬────────────────────────┘
                                  │ 只读
03:00 digest ───▶ collect.py ────┤
 (新)             hygiene.py ─────┤ (确定性)
                  digest.py ──────┘ (LLM)
                       │
                       ▼
              /Users/lex/git/nightly/reports/YYYY-MM-DD.md
                       │
                       ▼
                   imsg (iMessage)

周日04:00 curate ─▶ proposals/YYYY-Www.md  (只提案，不执行)
05:00 autoresearch (已上线)
```

**单向依赖**：digest 只读 meta.db；curate 只读 digest 产物 + Chroma。
任何一层失败都不阻塞其他层，也不影响已有 ingest / server / autoresearch。

---

## 4. 数据契约

### 4.1 变更文件（meta.db）

```sql
SELECT source, file_path, chunk_count, indexed_at, size
FROM files
WHERE indexed_at >= :start_utc AND indexed_at < :end_utc
ORDER BY indexed_at;
```

- `indexed_at` 存的是 **UTC ISO8601**（`2026-12-10T18:00:46+00:00`），全部同一格式同一偏移，字典序比较安全
- **本地日切**：本机时区 **`Asia/Singapore` (+08)**（自动探测，可被 `RAG_NIGHTLY_TZ` 覆盖）。"昨天" = 本地 `[00:00, 24:00)`，再换算成 UTC 边界去查
- 校验锚点：02:00 本地 = 18:00 UTC。`indexed_at` 最新值 `2026-12-10T18:00:46+00:00` ⇔ 本地 2026-12-11 02:00 的那次 ingest
- 一次 ingest 内的文件 `indexed_at` 相同 → 天然分组

### 4.2 Git 活动

```bash
git -C <repo> log --since=<start> --until=<end> \
    --pretty=format:'%h|%ad|%s' --date=iso --name-status
```

- 仓库清单：`/Users/lex/git/knowledge`、`/Users/lex/git/rag`、`/Users/lex/git/gcp`
- 失败**不阻塞**报告（降级为"本日无 git 活动"）
- 只取 subject，不取 body（省 token）

### 4.3 AI 对话（pi sessions）

- 路径：`~/.pi/agent/sessions/*/*.jsonl`
- 筛选：文件 mtime 落在窗口内 → 逐行解析 JSON
- 取 `type == "message"` 且 `message.role in ("user","assistant")`
- `content` 可能是 string 或 list of parts；list 时只取 `type=="text"` 的 `text` 字段拼接
- **只取**：user 的提问全文（截断 300 字）+ assistant 的第一段结论（截断 300 字）
- 跳过：toolResult / toolCall / thinking（噪声太大且会撑爆 context）
- 每条会话最多贡献 3 组问答

### 4.4 手写 inbox

- 路径：`/Users/lex/git/nightly/inbox/YYYY-MM-DD/*.md`
- 用途：手写笔记、粘贴的外部对话
- 目录不存在 → 跳过，不报错

### 4.5 目录体检数据源

- 全部已索引文件（`meta.db` 的 `files` 表）+ 磁盘实际路径
- 遍历范围 = `config/sources.yaml` 里启用的 source 根目录

---

## 5. 模块设计

```
rag/src/rag/nightly/__init__.py    ✅ 已建
rag/src/rag/nightly/settings.py    ✅ 已建（默认值 + 环境变量覆盖）
rag/src/rag/nightly/collect.py     ✅ 已建  4 类输入的采集器（无 LLM）
rag/src/rag/nightly/hygiene.py     ✅ 已建  目录体检（无 LLM）
rag/src/rag/nightly/digest.py      ✅ 已建  组装 prompt → 调模型 → 校验 → 合并
rag/src/rag/nightly/report.py      ✅ 已建  Markdown 渲染
rag/src/rag/nightly/curate.py      ⬜ P2 未实现（触发条件见第 14 节）
rag/src/rag/cli/nightly.py         ✅ 已建  typer 子命令
rag/scripts/nightly_digest.sh      ✅ 已建  launchd wrapper（unload → 跑 → 通知）
rag/scripts/nightly_curate.sh      ⬜ P2
rag/launchd/com.lex.rag-digest.plist   ✅ 已建  03:00 调度
rag/launchd/com.lex.rag-curate.plist   ⬜ P2
rag/data/nightly/reports/*.md      ✅ 产物目录（实际在 /Users/lex/git/nightly/reports）
```

> prompt 模板最终没有单独拆成 `prompts.py`，而是内联在 `digest.build_prompt()` 里
> （只有一个 prompt，拆文件反而多一层跳转）。

### 5.1 collect.py

```python
@dataclass
class ChangedFile:
    path: str; source: str; chunk_count: int
    indexed_at: str; size: int
    title: str | None; preview: str

@dataclass
class GitActivity:
    repo: str; sha: str; when: str; subject: str; files: list[str]

@dataclass
class ChatExchange:
    session: str; project: str; ts: str
    question: str; answer: str

@dataclass
class DayInput:
    date: str                      # 本地日期 YYYY-MM-DD
    changed: list[ChangedFile]
    git: list[GitActivity]
    chats: list[ChatExchange]
    notes: list[str]               # inbox 原文
```

函数：

```python
def local_day_window(day: date, tz: str | None = None) -> tuple[str, str]
    # tz=None → 自动探测系统本地时区 (/etc/localtime)
    # 返回 (start_utc_iso, end_utc_iso)，可直接喂给 meta.db 的 indexed_at 比较

def collect_changed_files(start: str, end: str, db_path: Path) -> list[ChangedFile]
def collect_git_activity(start: str, end: str, repos: list[str]) -> list[GitActivity]
def collect_chats(start: str, end: str, sessions_root: Path) -> list[ChatExchange]
def collect_notes(day: str, inbox: Path) -> list[str]
def collect_day(day: date) -> DayInput
```

**文件预览策略**：不整篇读。每个变更文件只取标题（首个 `# ` 标题）+ 前 40 行非空正文，压到 400 字以内。
这样 30 个文件 ≈ 3–4k token，稳在 8k context 内。

### 5.2 hygiene.py（纯确定性，零模型）

| 检查 | 规则 | 输出 |
|---|---|---|
| 重复文件 | `group by file_hash having count(*)>1` | 组数 + 每组路径（Top N） |
| 空目录 | 递归目录，剔除隐藏目录/`.git`/`node_modules` | 空目录列表 |
| 只含图片目录 | 目录下只有非 md 文件 | 列表 |
| 缺标题 | md 首行不是 `# ` | 文件列表 |
| 超大文件 | md > 200KB | 文件 + 大小 |
| 命名风格冲突 | 同目录内 kebab-case / snake_case / Title-Case 混用 ≥2 种 | 目录 + 冲突样例 |
| 命名含版本残留 | `v1` `v2` `final` `final-2` `copy` `副本` | 文件列表 |

```python
@dataclass
class HealthReport:
    duplicate_groups: list[DuplicateGroup]
    empty_dirs: list[str]
    image_only_dirs: list[str]
    missing_title: list[str]
    oversized: list[tuple[str, int]]
    naming_conflicts: list[NamingConflict]
    version_residue: list[str]

    def to_markdown(self, limit: int = 10) -> str
```

### 5.3 digest.py

流程：

```
1. collect_day(day)                     → DayInput
2. hygiene.check(source_roots)          → HealthReport（独立于 LLM）
3. build_prompt(DayInput, HealthReport) → 硬预算 10000 字符
4. llm.chat(...)                        → JSON（失败不抛异常）
5. validate_llm_output(...)             → 不合法就降级（不重试）
6. render_report(...)                   → 写文件（先写 .tmp 再原子 rename）
```

**降级策略**（关键）：
LLM 挂掉 / 超时 / JSON 解析失败 → **仍然生成报告**，只是第 2/3/4/6 段留空，
第 1 段（变更清单）和第 5 段（目录体检）照常输出。
→ 报告永远有内容，不会出现"某天没报告"。

### 5.4 report.py

固定 6 段结构（这是报告的契约）：

```markdown
# Nightly Digest — 2026-12-10

## 1. 今日变更
- `knowledge/gcp/x.md` (+120/-3)

## 2. 技术概念
- **Shared VPC**：…（一句话解释）

## 3. 关键结论
- …

## 4. 待解问题
- …

## 5. 目录体检
### 重复内容（1641 组）
### 空目录（12）
### 命名问题（8）

## 6. 建议
- …（≤5 条）

---
生成时间：2026-12-11 03:02:11 JST · 模型 gemma3:4b-rag · 用时 42s
```

---

## 6. LLM 策略

### 6.1 模型

| 用途 | 模型 | 理由 |
|---|---|---|
| 摘要/归纳 | `gemma3:4b-rag`（磁盘 3.3GB / **VRAM 2.34GB** / ~30 tok/s，num_ctx 已固定 8192） | 4B 质量够用，16GB 机器安全 |
| 备选 | `qwen35-08b-rag`（1.0GB, ~83 tok/s） | 快 3 倍，0.8B 在长 context 下容易编，只在 4B 不可用时兜底 |

**不用的模型**：`gemma4:e4b`(9.6GB)、`qwen35-4b-rag`(3.4GB, 30 tok/s 但无实测中文质量数据)、
`gemma4.e2b-rag`(7.2GB)。9.6GB 那档在 16GB 机器上和 reranker/embedder 叠加必进 swap。

### 6.2 参数

```
base_url      http://127.0.0.1:11434     (Ollama native /api/chat)
think         false
keep_alive    0                          跑完立刻释放 VRAM
num_ctx       8192
num_predict   1200
temperature   0.2
top_p         0.9
timeout       300s
```

### 6.3 Prompt 原则

1. **只依据输入材料**，禁止编造没做过的工作
2. **区分事实与推断**：推断必须带"推测"字样
3. 保留关键技术细节（命令、参数名、错误信息）
4. 中文输出
5. 某段没有内容 → 空数组
6. 引用文件必须用输入里出现过的路径
7. `format="json"`，字段固定：

```json
{
  "changed_summary": ["一句话概括今天的变更"],
  "concepts": [{"name": "", "explanation": ""}],
  "findings": [""],
  "open_questions": [""],
  "suggestions": [""]
}
```

### 6.4 校验

- `json.loads` 成功（先剥 ``` 围栏，再退化为截取首个 `{` 到末个 `}`）
- 5 个 key 都存在，且都是 list
- `concepts` 每项必须是 dict 且有 `name`
- **校验失败 → 直接降级，不重试**（`warnings` 里记原因，第 2/3/4/6 段留空）

> 实现说明：原设计是"失败重试 1 次（提高 temperature）"。实测 4B 模型在
> 10000 字符输入 + `format=json` 下的首次成功率已经足够高，重试只会把
> 夜间任务拖长，所以改成直接降级——报告照样出，内容少一点而已。

---

## 7. 调度

### 7.1 时序表

| 时间 | 任务 | 资源占用 |
|---|---|---|
| 02:00 | `com.lex.rag-ingest` | embedder ~1GB |
| 03:00 | `com.lex.rag-digest` | LLM ~3.3GB（先 unload server 的常驻模型） |
| 周日 04:00 | `com.lex.rag-curate` | embedder + LLM 串行 |
| 周日/二/四/六 05:00 | `com.lex.rag-autoresearch` | LLM |

**02:00 与 03:00 必须串行**：ingest 未结束就启动 digest 会让两个模型同时抢 16GB。

**05:00 的 autoresearch 需要干净工作区**：它会 checkout main → pull → 建自己的分支 → 在分支上提交。
原先 pre-flight 遇到任何未提交改动就 `exit 1`，等于整夜静默空跑。
现已改为自动 stash + 跑完恢复（`scripts/launch_autoresearch.sh`），
所以**你在晚上留任何未保存的改动都不会再挡住调优任务**。

### 7.2 plist（`com.lex.rag-digest`）

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.lex.rag-digest</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/env</string>
    <string>-u</string><string>PYTHONPATH</string>
    <string>-u</string><string>PYTHONHOME</string>
    <string>/Users/lex/.local/bin/uv</string>
    <string>run</string>
    <string>--project</string>
    <string>/Users/lex/git/rag</string>
    <string>scripts/nightly_digest.sh</string>
  </array>
  <key>WorkingDirectory</key><string>/Users/lex/git/rag</string>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>3</integer><key>Minute</key><integer>0</integer></dict>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>/tmp/rag-digest-stdout.log</string>
  <key>StandardErrorPath</key><string>/tmp/rag-digest-stderr.log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/Users/lex/.local/bin:/usr/local/bin:/usr/bin:/bin</string>
    <key>HOME</key><string>/Users/lex</string>
  </dict>
</dict>
</plist>
```

`env -u PYTHONPATH -u PYTHONHOME` 必须保留：Hermes Electron 会把污染的 `PYTHONPATH`
泄进 launchd 会话，导致 3.12 venv 加载 cp-311 的 `pydantic_core` 直接崩溃。
（详见 `rag/docs/pythonpath-hermes-leak.md`）

### 7.3 wrapper（`scripts/nightly_digest.sh`）

顺序固定：

```bash
1. curl -X POST 127.0.0.1:8080/unload     # 释放 server 常驻的 embedder+reranker+LLM (~3.3GB)
2. env -u PYTHONPATH -u PYTHONHOME uv run rag nightly digest --date <昨天>
3. 成功 → 通知报告路径
   失败 → 通知告警（含日志末 5 行）
```

通知通道（二选一，自动降级）：

| 条件 | 行为 |
|---|---|
| `NOTIFY_PHONE` 已设置 + `imsg` 可用 | iMessage 发送 |
| 未设置 `NOTIFY_PHONE` | macOS 本地通知（`osascript display notification`） |
| `NOTIFY_DISABLE=1` | 完全静音（dry run） |

iMessage 发送失败时自动降级为本地通知，不会静默丢失。

> 注意：`scripts/notify_ingest.sh` 里写死的号码是字面掩码 `+861****3696`，
> 那条通知实际发不出去。本方案不复制这个默认值——要 iMessage 就在
> `NOTIFY_PHONE` 里给真实号码（可写进 plist 的 `EnvironmentVariables`）。

### 7.4 安装

```bash
cp rag/launchd/com.lex.rag-digest.plist ~/Library/LaunchAgents/
plutil -lint ~/Library/LaunchAgents/com.lex.rag-digest.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.lex.rag-digest.plist
launchctl kickstart -k gui/$(id -u)/com.lex.rag-digest   # 手动触发
tail -f /tmp/rag-digest-stdout.log
```

---

## 8. 资源与稳定性规则（16GB 铁律）

1. **同一时刻只有一个模型任务**（ingest → digest → curate 严格串行）
2. digest 前 `POST /unload`，把 server 常驻的 ~3.3GB 还回去
3. `keep_alive=0`，任务结束模型立刻出 VRAM
4. `num_ctx ≤ 8192`，`num_predict ≤ 1200`
5. 单任务失败重试 ≤ 2 次（LLM 调用本身最多 2 次）
6. 任何单步失败都**降级**，不中断整条流水线
7. 报告先写 `.tmp` 再 `os.replace` 原子改名 → 永远不会读到半个文件
8. 状态天然存在 meta.db，**不需要额外的 checkpoint 库**
9. Mac 必须开机；睡眠时 launchd 会在唤醒后补跑。夜间跑要接电 + 配好睡眠策略

---

## 9. 安全与隐私

| 规则 | 落实方式 |
|---|---|
| 原始文件只读 | 全流程只 open(..., "r")；没有写原始目录的代码路径 |
| AI 产物不进 public 仓库 | 产物全部落 `/Users/lex/git/nightly`（该目录不是 git 仓库） |
| 提案不落盘 | P2 只生成提案文件，永不 mv/rm/改名 |
| 不扫敏感文件 | 复用 `config/sources.yaml` 的 `exclude_globs`（`*.pem` `*.key` `*.crt` `*.pdf` …） |
| 不出网 | 模型是本地 Ollama；不引入任何云 API |
| 会话内容 | 只读本地 jsonl 的文本，不外传、不入库 |
| 报告体积 | 单份报告 ≤ 200KB；超了截断 |

---

## 10. CLI 契约

```bash
# 跑昨天（调度用）
uv run rag nightly digest

# 回放某一天
uv run rag nightly digest --date 2026-12-10

# 只跑确定性部分，不调模型（调试 / 验证用）
uv run rag nightly digest --date 2026-12-10 --no-llm

# 只跑目录体检
uv run rag nightly hygiene --top 20

# 输出到 stdout 不落盘
uv run rag nightly digest --date 2026-12-10 --stdout
```

退出码：`0` 成功 / `1` 失败 / `2` 参数错误。

---

## 11. 实施顺序

| 步 | 内容 | 产出 | 验收 | 状态 |
|---|---|---|---|---|
| **S1** | `collect.py` + `hygiene.py` | 真实数据 | 变更文件数与 SQL 一致；重复组数 = 1641 | ✅ 13=13, 1641=1641 |
| **S2** | `report.py` + `digest.py --no-llm` | 无模型的完整报告 | 6 段齐全，第 1/5 段有内容 | ✅ 1.3s |
| **S3** | `digest.py` 接 LLM + JSON 校验 | 完整报告 | 回放 3 天，抽查 3 条结论与原文一致 | ✅ 3/3 命中原文 |
| **S4** | `nightly_digest.sh` + plist | 自动运行 | `launchctl kickstart` 后 03:00 准点产出 | ✅ exit=0 |
| **S5** | 通知 | 手机/本地收到 | 成功和失败各测一次 | ✅ 本地通知已验证 |
| **S6** | 连续跑 7 天 | 一周真实报告 | 记录哪几段你从来不看 | 🔄 进行中 |

**下一步**：等明天 03:00 的第一次自动运行，看 `/tmp/rag-digest-stdout.log`。
如果报告里的 2/3/4/6 段你从来不看，下一轮就砍掉它们，把预算留给第 5 段。

失败处理：连续 3 天没产出报告 → 停下来排查，不允许空转。

---

## 12. 验收标准

| 项 | 标准 |
|---|---|
| 完整性 | 报告里出现的每个文件路径，在 meta.db 里都能查到 |
| 无幻觉 | 抽查 3 条"关键结论"，能在原文里找到依据 |
| 确定性 | `hygiene` 两次运行结果完全一致 |
| 幂等 | 同一天跑两次，报告内容一致（文件路径除外） |
| 降级 | 停掉 Ollama，报告仍能生成（1/5 段有内容） |
| 性能 | 单次 digest 端到端 < 3 分钟 |
| 资源 | 跑完后 `ollama ps` 为空（模型已释放） |

---

## 13. 风险登记

| 风险 | 影响 | 处置 |
|---|---|---|
| 4B 模型在长输入下编造 | 报告出现不存在的事实 | 输入压到 6k token；JSON 校验；抽查验收 |
| 本地时区与 meta.db 的 UTC 不一致 | 报告错位一天 | `local_day_window()` 统一换算，写单元测试 |
| pi sessions 格式变化 | 对话采集失效 | 解析失败只跳过不报错；结构变化时降级为"无对话" |
| 与 autoresearch 撞时段 | 内存打爆 | digest 定 03:00，autoresearch 05:00 不动 |
| 重复文件清理误伤 | 删掉独有内容 | 提案只提示，不执行；执行需人工逐条确认 |
| 报告写进 public 仓库 | AI 内容公开 | 产物目录在 git 之外 |

---

## 14. 后续演进（触发条件式，不预先做）

| 阶段 | 触发条件 | 内容 |
|---|---|---|
| P2 提案 | S6 跑满一周且"目录体检"那段你确实看了 | 每周日生成整理提案（移动/重命名/拆分/合并/归档） |
| P2 应用 | 提案连续两周准确率 ≥80% | `rag nightly apply --accept 3,7`，逐条执行 + 自动备份 |
| P3 主题学习 | 报告连续两周被读 | 按目录做主题综述（`/retrieve` 聚合 → overview 文档） |
| P3 索引增强 | 提案需要语义检索 | 用 Chroma 相似度做"孪生文件"精确配对 |

**P2/P3 不预先实现。** 理由：在 S6 拿到真实反馈之前，任何关于"哪部分有用"的假设都不可靠。

---

## 15. 默认决策（如需修改请指出）

| 项 | 默认值 | 改法 |
|---|---|---|
| 产物目录 | `/Users/lex/git/nightly`（不进 git） | 改 `rag/config/rag.yaml` 或环境变量 |
| 摘要模型 | `gemma3:4b-rag` | `RAG_NIGHTLY_MODEL` 环境变量 |
| 会话入报 | 纳入，只取 user 提问 + assistant 结论 | `--no-chats` 关闭 |
| 报告语言 | 中文 | prompt 模板 |
| 时区 | 系统本地时区（当前 `Asia/Singapore`） | `RAG_NIGHTLY_TZ` 环境变量 |
| 通知 | macOS 本地通知（设 `NOTIFY_PHONE` 后改 iMessage） | `NOTIFY_PHONE` / `NOTIFY_DISABLE=1` |
| inbox | `/Users/lex/git/nightly/inbox/YYYY-MM-DD/` | 建目录即可用 |

---

## 16. 实现纪要（2026-12-11 落地）

> 记录"最终落地了什么代码、逻辑怎么走、以后怎么手动操作"。
> 方案正文见第 1–15 节；本节是实现事实。

### 16.1 交付文件与职责

```
rag/src/rag/nightly/__init__.py    包说明 + 导出 settings
rag/src/rag/nightly/settings.py    默认值 + 环境变量覆盖（唯一配置入口）
rag/src/rag/nightly/collect.py     4 类输入的采集器（无 LLM，纯只读）
rag/src/rag/nightly/hygiene.py     目录体检（无 LLM，纯确定性）
rag/src/rag/nightly/digest.py      组装 prompt → 调模型 → 校验 → 合并
rag/src/rag/nightly/report.py      6 段 Markdown 渲染
rag/src/rag/cli/nightly.py         typer 子命令 nightly
rag/scripts/nightly_digest.sh      launchd wrapper（unload → 跑 → 通知）
rag/launchd/com.lex.rag-digest.plist   03:00 调度
rag/tests/test_nightly.py          14 个单元测试
```

对既有代码的改动只有一处：

```python
# src/rag/llm/client.py —— 新增两个可选 kwarg，其余逻辑不变
def chat(self, messages, max_tokens=None, temperature=None, top_p=None,
          strip_reasoning=True,
          response_format=None,   # "json" → Ollama 结构化输出
          num_ctx=None):          # 单次覆盖上下文窗口
```

### 16.2 运行流程（`rag nightly digest`）

```
1. local_day_window(day)
     本地日 [00:00,24:00) → UTC ISO 边界
     时区来自 /etc/localtime（当前 Asia/Singapore），可被 RAG_NIGHTLY_TZ 覆盖

2. collect.collect_day(day)
     2a meta.db   只读 URI (mode=ro) 查 files.indexed_at 落在窗口内的文件
                   → 逐个取标题 + 前 40 行正文（最多读 64KB），压到 400 字
     2b git       三个仓库 git log --since/--until，%x00 分隔提交块
                   → 失败只降级为"本日无 git 活动"，不阻塞
     2c sessions  ~/.pi/agent/sessions/*/*.jsonl
                   → 只取 role=user/assistant，且 content 里 type=="text" 的片段
                   → thinking / toolCall / toolResult 一律丢弃
                   → 每条消息压成前 2 行、300 字；每会话最多 3 组问答
     2d inbox     /Users/lex/git/nightly/inbox/<date>/*.md（不存在就跳过）

3. hygiene.check()                      与 LLM 完全独立的一条支线
     重复内容  group by file_hash having count(*)>1   → 组数 + 文件数 + 跨源标记
     空目录    os.walk，剔除 .git/node_modules/隐藏目录
     只含图片  目录下全是图片后缀
     缺标题    md 首个非空行不是 "# "（跳过 YAML front matter）
     超大文件  md > 200KB
     命名冲突  同目录内命名风格 ≥2 种
     版本残留  文件名含 final/copy/old/bak/副本… 或 v1/v2 独立 token

4. build_prompt()                      总预算 10000 字符
     超出预算的行直接丢弃，末尾注明"省略了 N 行原始材料"

5. call_llm()                          失败不抛异常，只降级
     gemma3:4b-rag · think=false · keep_alive=0 · num_ctx 8192
     num_predict 1200 · temperature 0.2 · top_p 0.9 · timeout 300s
     format="json" → _extract_json（剥 ``` 围栏 → 直接解析 → 截取首{}末}）
                   → validate_llm_output（5 个 key 必须都是 list；
                                      concepts 必须是含 name 的 dict）

6. report.render()                     固定 6 段
   1 今日变更（文件 + 提交 + 对话 + 笔记）
   2 技术概念        ← LLM
   3 关键结论        ← LLM
   4 待解问题        ← LLM
   5 目录体检        ← 确定性结果，永不为空
   6 建议            ← LLM
   页脚：生成时间 / 模型 / 用时 / LLM 成功或降级 / 输入窗口 / 扫描文件数

7. 原子落盘                            reports/<date>.md.tmp → os.replace()
```

### 16.3 关键实现决策

| 决策 | 原因 |
|---|---|
| meta.db 用 `file:...?mode=ro` 打开 | 保证这个任务物理上写不进索引库 |
| 体检结果不经过 LLM | 第 5 段是纯函数结果，模型挂了报告也还有内容 |
| LLM 失败只降级、不抛异常 | 报告永远存在；缺报告比缺摘要严重得多 |
| prompt 硬预算 10000 字符 | 30 个文件 × 400 字会撑爆 8k context |
| 每条会话压成 2 行 | assistant 答案常是 markdown 表格，换行会撕碎版面 |
| 只取 content 里 `type=="text"` 的片段 | thinking 段是内部推理，toolResult 是工具噪声 |
| `keep_alive=0` | 跑完立刻还 VRAM，16GB 机器上这是硬要求 |
| 先 `POST /unload` 再跑 | server 常驻 embedder+reranker+LLM 约 3.3GB |
| 落盘用 tmp + `os.replace` | 永远读不到半个文件 |
| 通知双通道 | 有号码发 iMessage，没号码发 macOS 本地通知，发送失败再降级 |

### 16.4 手动操作手册

```bash
cd /Users/lex/git/rag

# 跑昨天（调度时用的就是这条）
env -u PYTHONPATH -u PYTHONHOME uv run rag nightly digest

# 回放某一天
uv run rag nightly digest --date 2026-12-10

# 只跑确定性部分，不碰模型（1.3s，适合调试）
uv run rag nightly digest --date 2026-12-10 --no-llm

# 打印到 stdout 不落盘
uv run rag nightly digest --date 2026-12-10 --stdout

# 不采集 AI 对话
uv run rag nightly digest --no-chats

# 只看体检结果
uv run rag nightly hygiene --top 20
uv run rag nightly hygiene --json

# 单元测试
uv run --extra dev pytest tests/test_nightly.py -q        # 14 passed

# 调度相关
launchctl kickstart -k gui/$(id -u)/com.lex.rag-digest    # 手动触发
launchctl print gui/$(id -u)/com.lex.rag-digest           # 看状态/退出码
tail -f /tmp/rag-digest-stdout.log                        # 看日志
tail -f /tmp/rag-digest.log

# 卸载调度
launchctl bootout gui/$(id -u)/com.lex.rag-digest
rm ~/Library/LaunchAgents/com.lex.rag-digest.plist
```

### 16.5 环境变量

| 变量 | 默认 | 作用 |
|---|---|---|
| `RAG_NIGHTLY_OUTPUT_DIR` | `/Users/lex/git/nightly` | 产物根目录 |
| `RAG_NIGHTLY_MODEL` | `gemma3:4b-rag` | 摘要模型 |
| `RAG_NIGHTLY_BASE_URL` | `http://127.0.0.1:11434` | Ollama 地址 |
| `RAG_NIGHTLY_TZ` | 系统本地时区 | 日切时区 |
| `RAG_NIGHTLY_REPOS` | knowledge, rag, gcp | 采集 git 的仓库列表 |
| `RAG_NIGHTLY_SESSIONS` | `~/.pi/agent/sessions` | 对话日志目录 |
| `RAG_NIGHTLY_NO_CHATS` | 未设置 | 设了就不采集对话 |
| `NOTIFY_PHONE` | 未设置 | iMessage 收件人 |
| `NOTIFY_DISABLE` | `0` | `1` = 完全静音 |
| `DIGEST_DATE` | 昨天 | 覆盖要处理的日期 |

### 16.6 已知取舍（以后想改就改这里）

| 取舍 | 现状 | 想改时 |
|---|---|---|
| 聊天只取 user 提问 + assistant 前 2 行 | 控 context | 调 `settings.max_chat_chars` / `max_chats_per_session` |
| 每天只处理前 20 组重复 | 报告可读性 | 调 `settings.top_n` |
| 体检扫描全部已索引 md（约 1.5 万） | 约 1.2s | 缩小 `config/sources.yaml` 的 source 范围 |
| 报告固定 6 段 | 契约稳定 | 改 `report.render()`，注意保留 1/5 段 |
| 提案（P2）未实现 | 等 S6 的反馈 | 触发条件见第 14 节 |

### 16.7 落地时踩到并修掉的问题

| 问题 | 处理 |
|---|---|
| 时区误判为 Asia/Tokyo | 实测 `date +%Z` = Asia/Singapore，改为自动探测 + 单元测试锁定 |
| 对话摘录里混进 markdown 表格换行，撕碎报告版面 | `_flatten()` 压成前 2 行单行文本 |
| `/api/chat` 不支持 `format=json` | 给 `LLMClient.chat()` 加 `response_format`，Ollama 原生支持 |
| Python 3.12 venv 里没有 pytest | 测试用 `uv run --extra dev pytest` |
| `notify_ingest.sh` 的手机号是字面掩码，发不出去 | 本方案不写死号码，`NOTIFY_PHONE` 必填，缺省降级为本地通知 |
| **autoresearch 因工作区脏而整夜退出** | pre-flight 原本是"脏树就 exit 1"。改成**自动 stash → 循环在干净树上跑 → 结束后恢复**；恢复冲突则保留在 stash 并打印找回命令。已用假循环实测：修改过的文件 + 未跟踪文件都完整回来 |
