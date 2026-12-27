# 知识库目录结构评估与整理方案

> 生成时间：2026-12-27 ｜ 范围：`/Users/lex/git/knowledge`
> 原则：**只移动，不删除**；凡是仍被 crontab / shell alias / LaunchAgent / 外部软链引用的路径一律冻结。

---

## 1. 评估结论（TL;DR）

| 结论 | 说明 |
| --- | --- |
| 真正被外部「锁死」的路径只有 6 个 | 仓库根目录本身 + `.zshrc` 里 4 条 alias 指向的 6 个具体路径 |
| LaunchAgent 完全不依赖本仓库 | 没有任何 plist 引用 `~/git/knowledge` |
| crontab 只有 2 条活规则依赖本仓库 | ① 整树 rsync 到局域网 NAS ② `bin/sync-skills.py --prune` |
| 结构混乱集中在 3 个「垃圾桶目录」 | `other/`（29 文件）、`md/`（4 文件）、`knowledge/`（9 文件，与仓库同名极易混淆） |
| 根目录散落 10 个散装脚本/文档 | 其中 4 个脚本无人引用，可安全归位到 `bin/` |
| README 的目录表基本过期 | 列出的 `gke/ k8s/ dns/ network/ ssl/ prompt/ java/ node/` 等 14 个根目录**实际不存在** |
| 相对链接基线：318 处断链 | 整理后不得新增（移动导致的断链必须修复） |

---

## 2. 冻结清单（禁止移动 / 改名）

### 2.1 被 shell alias 引用（`~/.zshrc`）

| alias | 指向 | 结论 |
| --- | --- | --- |
| `pushc` | `cd /Users/lex/git/knowledge && bash -x push-llama.sh` | `push-llama.sh` **必须留在仓库根** |
| `merge` | `/Users/lex/git/knowledge/test-merge.sh` | `test-merge.sh` **必须留在仓库根** |
| `rp` | `/Users/lex/git/knowledge/bin/rp.sh` | `bin/` 目录 **必须留在原位** |
| `kbq` / `kbs` | `/Users/lex/git/knowledge/ai/concept/kbq|kbs` | `ai/concept/` **必须留在原位** |

### 2.2 被 crontab 引用

| 任务 | 引用 | 结论 |
| --- | --- | --- |
| 每日同步到 NAS | `rsync -av /Users/lex/git/knowledge/* <LAN-host>:<share-path>/knowledge/` | 整树同步，**目录内部重排无影响**；仓库根路径不能变 |
| 每日同步 skills | `python3 /Users/lex/git/knowledge/bin/sync-skills.py --prune` | `bin/sync-skills.py` **必须留在 `bin/`** |
| （已注释）HTML 同步 | `bash -x .../bin/sync-html-to-docs.sh` | `bin/sync-html-to-docs.sh` 留在 `bin/` |

### 2.3 被外部软链引用

| 软链 | 目标（仓库内） |
| --- | --- |
| `~/.local/bin/pi-usage` | `macos/terminal/Rex/plugins/pi-usage/pi-usage.py` |
| `~/.local/bin/treeview` | `macos/terminal/Rex/scripts/treeview` |
| `~/.local/bin/mdview` | `macos/terminal/Rex/scripts/mdview` |
| `/usr/local/bin/notes-cli` | `apple/notes-cli` ⚠️ **该路径已不存在，软链当前就是断的**（与本次整理无关，顺手记录） |

### 2.4 被仓库内部脚本引用

| 引用方 | 依赖 | 结论 |
| --- | --- | --- |
| `push.sh` / `push-llama.sh` | `$REPO_ROOT/scripts/sanitize-check.sh`、`sanitize-replace.sh` | `scripts/` **必须留在仓库根** |
| `AGENTS.md` 描述的推送流程 | `bash push-llama.sh` / `push.sh`（仓库根相对路径） | 两个 push 脚本留在仓库根 |
| `bin/sync-html-to-docs.sh` | `SRC=/Users/lex/git/knowledge` → `DST=.../docs` | `docs/` 为**自动生成的 HTML 镜像**，不手工维护 |

---

## 3. 现状问题清单

1. **同名嵌套**：仓库 `knowledge/` 里还有一个 `knowledge/`，含横向笔记和 1 个 PDF，与仓库本身概念冲突。
2. **语义不明的垃圾桶目录**：`other/`（含 `docs/` `ppt/` `scripts/`）与 `md/` 里的内容其实都属于明确的领域（网关、Web、Java、SRE、安全、VS Code…）。
3. **根目录散装**：`fm.sh` `git.sh` `git-push.sh` `rais.sh` `gh-weekly-dashboard.sh` 与它们的说明文档散落在根。
4. **PPT 素材散在 `other/ppt/`**：既有 .pptx 演示文稿，也有对应的 one-pager 文稿（AppDynamics / reCAPTCHA / SVG），文稿应归入对应领域。
5. **README 结构表过期**：列了 14 个不存在的根目录，且漏掉 17 个真实存在的目录。
6. **`verify-search.md` 索引规则落后**：新目录（`presentations/` `misc/` `cloud/docs/`）会全部掉进兜底桶 `General Documentation`。

---

## 4. 目标结构（Phase 1 之后）

```
knowledge/
├── AGENTS.md                 # 冻结
├── README.md                 # 入口，重写目录表
├── REPO-STRUCTURE-PLAN.md    # 本文档
├── knowledge-mindmap.md      # 全局思维导图（需同步链接）
├── verify-search.md          # 自动生成（bin/gen-verify-search.py）
├── skills-lock.json
│
├── push.sh / push-llama.sh / test-merge.sh   # 冻结：alias 入口
├── scripts/                  # 冻结：脱敏钩子（sanitize-*.sh）
├── bin/                      # 冻结：单文件工具（rp.sh / sync-*.py / gen-verify-search.py …）
├── docs/                     # 冻结：自动生成 HTML 镜像
├── skills/                   # 冻结：agent skills
│
├── misc/                     # 新增：个人杂项 + 被解散目录的历史 README
├── presentations/            # 新增：PPT 演示文稿
│
├── ai/ ai-newsletter/ best-practices/ cloud/ concept/ database/ develop/ devops/
├── English/ flow/ gateway/ gcp/ gif/ linux/ macos/ OPA-Gatekeeper/ OpenAI/
├── safe/ shortcut/ sre/ system-design/ vscode/ webservice/
```

---

## 5. 移动清单（Phase 1：只移动，不删除）

> 命名统一：目标文件名使用小写 + 连字符（消除 `枚举.md` / `anaylize-*` / `temp.todo` 这类不规范名）。

### 5.1 `other/` → 各领域目录

| 源 | 目标 | 理由 |
| --- | --- | --- |
| `other/docs/F5.md` | `gateway/docs/F5.md` | F5 GTM/LTM 属流量网关 |
| `other/docs/proxy.md` | `webservice/docs/proxy.md` | 反向/正向代理 + CONNECT |
| `other/docs/svg.md` | `webservice/docs/svg.md` | 前端图形格式 |
| `other/docs/mermaid.md` | `flow/docs/mermaid.md` | Mermaid 图表语法（flow/ 已有 mermaid 图） |
| `other/docs/vscode.md` | `develop/vscode/vscode-shortcuts.md` | VS Code 快捷键 |
| `other/docs/jira-update.md` | `develop/dev-tools/jira-update.md` | Insomnia + Jira API 工具链 |
| `other/docs/枚举.md` | `develop/java/general/enum.md` | 枚举类型（Java 目录已有 general/） |
| `other/docs/git-cherry-pick.txt` | `linux/howgit/docs/git-cherry-pick.txt` | Git 操作 |
| `other/docs/java-cert.txt` | `safe/cert/java-keytool-list.txt` | 证书/keytool |
| `other/docs/copilot.json` | `develop/vscode/copilot-chat-history.json` | VS Code Copilot 聊天历史导出 |
| `other/neofetch.md` | `macos/neofetch/neofetch.md` | 与 `neofetch.sh` 同目录 |
| `other/coff.md` | `misc/coffee-recipes.md` | 个人生活类 |
| `other/explorer-knowledge.md` | `concept/docs/explorer-knowledge.md` | 知识库管理方法论 |
| `other/other-mindmap.md` | `concept/docs/other-mindmap.md` | mindmap 范例 |
| `other/pr-knowledge-mindmap.md` | `concept/docs/pr-knowledge-mindmap.md` | mindmap 范例（被全局 mindmap 引用） |
| `other/anaylize-git-log-2026-02-23.md` | `linux/howgit/docs/git-log-analysis-2026-02-23.md` | Git 日志分析周报 |
| `other/scripts/git.sh` | `bin/git-iphone-push.sh` | 手机一键 git add/commit/push 模板 |
| `other/ppt/docs/appd.md` | `sre/docs/appd.md` | AppDynamics APM → SRE |
| `other/ppt/docs/appd-bt.md` | `sre/docs/appd-bt.md` | 同上 |
| `other/ppt/docs/appd-why-custom.md` | `sre/docs/appd-why-custom.md` | 同上 |
| `other/ppt/docs/recaptcha.md` | `safe/cross-site/recaptcha.md` | reCAPTCHA → 安全 |
| `other/ppt/presentations/*.pptx` | `presentations/*.pptx` | 演示素材单独成册 |
| `other/ppt/README.md` | `presentations/README.md` | 随目录迁移 |
| `other/README.md` | `misc/legacy-other-README.md` | 目录解散后保留历史说明 |

### 5.2 `md/` → 各领域目录

| 源 | 目标 | 理由 |
| --- | --- | --- |
| `md/markdown.md` | `concept/docs/markdown-syntax.md` | Markdown 语法速查 |
| `md/gante.md` | `flow/docs/gantt-example.md` | 甘特图示例 |
| `md/push.md` | `ai/docs/ollama-commit-message.md` | Ollama 生成 commit message |
| `md/temp.todo` | `develop/vscode/todo-extension-commands.md` | VS Code Todo 扩展命令 |

### 5.3 `knowledge/`（内层）→ 各领域目录

| 源 | 目标 | 理由 |
| --- | --- | --- |
| `knowledge/docs/akamai.md` | `cloud/docs/akamai.md` | CDN 厂商 |
| `knowledge/docs/aws-gcp.md` | `cloud/docs/aws-vs-gcp.md` | 云计算厂商对比 |
| `knowledge/docs/data.md` | `concept/docs/data-types.md` | 数据类型概念 |
| `knowledge/docs/endpoint.md` | `concept/api-service/docs/endpoint.md` | API Base URL vs Endpoint |
| `knowledge/docs/gante.md` | `flow/docs/gantt-syntax.md` | Mermaid 甘特图语法 |
| `knowledge/docs/purl-and-artifact.md` | `safe/docs/purl-and-artifact.md` | 软件供应链安全 |
| `knowledge/docs/system-design-tradeoffs.md` | `system-design/system-design-tradeoffs.md` | 系统设计权衡 |
| `knowledge/pdf/Understanding GPRC_ General Purpose Remote Control.pdf` | `webservice/pdf/grpc-overview.pdf` | gRPC 资料 |
| `knowledge/README.md` | `misc/legacy-knowledge-README.md` | 目录解散后保留历史说明 |

### 5.4 根目录散装文件

| 源 | 目标 | 理由 |
| --- | --- | --- |
| `fm.sh` | `bin/fm.sh` | 单文件工具（只接受 `-c <file>` 参数，不依赖自身路径） |
| `gh-weekly-dashboard.sh` | `bin/gh-weekly-dashboard.sh` | 用 `gh repo view` 判定当前仓库，不依赖自身路径 |
| `gh-weekly-dashboard.README.md` | `bin/gh-weekly-dashboard.README.md` | 与脚本同目录 |
| `git.sh` | `bin/git-auto-commit.sh` | 自动 commit 脚本 |
| `git-push.sh` | `bin/git-push.sh` | push 脚本 |
| `rais.sh` | `bin/git-template-push.sh` | push 模板脚本 |
| `git-analysis-weekly.md` | `linux/howgit/docs/git-analysis-weekly.md` | Git 周报 |
| `merge-usage.md` | `develop/shell-review/merge-usage.md` | 合并脚本用法（与 `test-merge.sh` 配套） |
| `merged-file.md` | `develop/shell-review/merged-file.md` | 合并脚本片段 |

**保留在仓库根（冻结）**：`push.sh` `push-llama.sh` `test-merge.sh` `README.md` `AGENTS.md` `knowledge-mindmap.md` `verify-search.md` `skills-lock.json`。

---

## 6. 引用修复清单

| 文件 | 修复内容 |
| --- | --- |
| `README.md` | 重写「Workspace Structure」表（改为真实目录）；`./fm.sh` → `./bin/fm.sh`；`git.sh` → `bin/git-auto-commit.sh` |
| `knowledge-mindmap.md` | `other/` 统计行、`knowledge/docs/` 统计行、`./other/other-mindmap.md`、`./knowledge/docs/system-design-tradeoffs.md` |
| `concept/docs/other-mindmap.md` | 原 `../knowledge-mindmap.md` 等相对链接重写为新层级 |
| `misc/coffee-recipes.md` | 图片 `./gif/coff.JPG` → `../gif/images/coff.JPG`（原链接本来就是断的） |
| `ai/docs/api-docs-to-skills.md` | 指向 `other/docs/jira-update.md` 的 2 处引用 → `develop/dev-tools/jira-update.md` |
| `bin/gen-verify-search.py` | `DOC_RULES` 增补 `cloud` / `presentations` / `misc` 前缀，然后重新生成 `verify-search.md` |
| 移动后的文档 | 逐个重写文内相对链接（`../` 层级变化） |

---

## 7. 校验与回滚

1. **断链基线**：`python3 bin/check-relative-links.py` 整理前 **318** 处断链；整理后必须 **≤ 318**（不新增）。
2. **索引一致性**：`python3 bin/gen-verify-search.py --check` 必须通过。
3. **别名/定时任务**：`which pushc merge rp kbq kbs` 全部可解析；`crontab -l` 三条规则路径均存在。
4. **软链**：`~/.local/bin/{pi-usage,treeview,mdview}` 指向的文件仍存在。
5. **回滚**：全部使用 `git mv`（保留历史），出问题执行 `git reset --hard <整理前 commit>` 即可整体还原。

---

## 8. Phase 2 建议（本次不做，留待后续）

| 建议 | 风险 |
| --- | --- |
| `gif/` → `media/`（图片与视频脚本） | 低，但会改动 `gif/docs/git.sh` 内部路径 |
| `vscode/`（插件二进制）合并进 `develop/vscode/` | 中，`develop/vscode/README.md` 需重写 |
| 统一大写目录名（`English/` `OpenAI/` `OPA-Gatekeeper/`） | 高，涉及大量相对链接与 GitHub Pages URL |
| `docs/` HTML 镜像改名 | 高，涉及公开站点 URL |
| 补齐每个目录的 `README.md`（仓库约定「一个主题一个目录 + README」） | 低，可脚本化生成 |

---

## 9. 执行结果（2026-12-27）

Phase 1 已执行完毕：所有移动均使用 `git mv`（保留文件历史），**未删除任何文件**，
只清理了移动后残留的**空目录**。

### 9.1 已解散的目录

| 原目录 | 处理 | 内容去向 |
| --- | --- | --- |
| `other/` | 解散（18 篇文档 + 4 个 PPT） | `gateway/`、`webservice/`、`flow/`、`develop/`、`sre/`、`safe/`、`concept/`、`linux/`、`macos/`、`bin/`、`presentations/`、`misc/` |
| `md/` | 解散（4 篇） | `concept/docs/`、`flow/docs/`、`ai/docs/`、`develop/vscode/` |
| `knowledge/` | 解散（8 篇 + 1 PDF） | `cloud/docs/`、`concept/`、`flow/docs/`、`safe/docs/`、`system-design/`、`webservice/pdf/`、`misc/` |

### 9.2 同步更新的引用

| 文件 | 改动 |
| --- | --- |
| `README.md` | 重写「Workspace Structure」为真实目录；Quick Start 与 Agent 目录树同步 |
| `knowledge-mindmap.md` | 目录统计表、mindmap 节点与文末链接同步到新路径 |
| `concept/docs/other-mindmap.md` | 标注为「整理前的 `other/` 全貌」，逐条给出每篇文档的新位置 |
| `ai/docs/api-docs-to-skills.md` | `other/docs/jira-update.md` → `develop/dev-tools/jira-update.md` |
| `cloud/k8s/Mytools/Readme.md` | 示例 alias `git.sh` → `bin/git-auto-commit.sh` |
| `misc/coffee-recipes.md` | 图片 `./gif/coff.JPG` → `../gif/images/coff.JPG` |
| `presentations/README.md` / `misc/README.md` | 新写 / 重写，说明用途与来源 |
| `bin/gen-verify-search.py` | `DOC_RULES` 新增 `cloud`、`flow`、`presentations`、`misc`、`system-design`、`OpenAI`、`English`、`docs` 等前缀分类 |

### 9.3 校验结果

| 校验项 | 结果 |
| --- | --- |
| 断链 `python3 bin/check-relative-links.py` | **317**（整理前基线 318，未新增） |
| 索引 `python3 bin/gen-verify-search.py --check` | 通过（477 脚本 / 2794 文档） |
| 别名 `rp` / `pushc` / `merge` / `kbq` / `kbs` | 目标文件全部存在，行为不变 |
| crontab 3 条规则（rsync / sync-html-to-docs.sh / sync-skills.py） | 路径全部存在 |
| 软链 `~/.local/bin/{pi-usage,treeview,mdview}` | 全部存在 |
| 脱敏闸门 `bash scripts/sanitize-check.sh --staged` | 通过（exit 0） |

---

## 10. Phase 2：`gcp/` 目录按技术域重排（2026-12-27 已执行）

> 原则不变：**只移动，不删除**；同一类文件收敛到同一分类；所有移动用 `git mv` 保留历史。

### 10.1 重排动机

`gcp/` 原本按 **GCP 产品名** 平铺（41 个一级目录：`asm/` `gke/` `network/` `ucp/` `mtls/` `sa/` …）。
问题是**同一技术主题被拆散到多个产品目录**（例如「入口」散在 `ingress/` `glb/` `lb/` `cross-project/` `psa-psc/`；
「交付」散在 `ucp/` `Release/` `terraform/`；「身份与密钥」散在 `iam/` `sa/` `mtls/` `secret-manage/` `recaptcha/`），
找一篇笔记要先知道它属于哪个产品，而不是先知道它属于哪个技术问题。

### 10.2 新结构：10 个技术域

| 新分类 | 主题 | 由哪些旧目录合并而来 |
| --- | --- | --- |
| [gcp/compute/](gcp/compute/) | 计算资源 | `artifact-registry/` `cloud-build/` `cloud-run/` `gce/` `gke/` `vertex-ai/` |
| [gcp/data/](gcp/data/) | 数据与存储 | `bigquery/` `buckets/`(→gcs) `firestore/` `pub-sub/` `sql/` `storage/` |
| [gcp/network/](gcp/network/) | 网络 | `network/`(→vpc) `cloud-armor/` `cross-project/` `glb/` `ingress/` `lb/` `psa-psc/`(→psc) |
| [gcp/mesh/](gcp/mesh/) | 服务网格 | `asm/` |
| [gcp/platform/](gcp/platform/) | 平台工程 | `ucp/`(→gitops) `Release/`(→release) `terraform/` `example-infra-gcp-release/` |
| [gcp/security/](gcp/security/) | 安全 | `iam/` `mtls/` `recaptcha/` `sa/`(→service-account) `secret-manage/`(→secret-manager) |
| [gcp/observability/](gcp/observability/) | 可观测性 | `cost/` `dashboard/` `logs/` |
| [gcp/ops/](gcp/ops/) | 运维工具 | `gcp-infor/` `housekeep/` `misc/` `tools/` |
| [gcp/migration/](gcp/migration/) | 迁移 | `migrate-gcp/` |
| [gcp/adr/](gcp/adr/) | 架构决策记录 | 原样保留 |

> `gcp/` 根下保留 `gcp-mindmap.md`、`README.md` 两个文件；原先散落在根目录的 `gsutil.md` 归入 [gcp/data/gcs/](gcp/data/gcs/)，`release-workflow-architecture.html` 归入 [gcp/platform/release/](gcp/platform/release/)。

### 10.3 同步更新的引用

| 范围 | 处理 |
| --- | --- |
| 仓库内相对链接 | 逐个重算层级（`../` 深度随目录深度变化） |
| 仓库内路径文本 | 正文中出现的 `gcp/<旧目录>/…` 改为新路径（如 `gcp/asm/istio-context.md` → `gcp/mesh/asm/istio-context.md`） |
| `gcp/gcp-mindmap.md`、`gcp/README.md` | 重写为新分类结构的导览 |
| `knowledge-mindmap.md` | 目录统计与节点链接同步到新路径 |
| `bin/gen-verify-search.py` | `SHELL_RULES` / `DOC_RULES` 的 `gcp/` 前缀改为新分类路径；重新生成 `verify-search.md` |
| `docs/`（GitHub Pages 镜像） | 由 `bin/sync-html-to-docs.sh` 重新同步，源侧与镜像逐文件一致 |
| `README.md` | 目录表中 `gcp/` 一行改为「按 10 大技术域分类」 |

**刻意不动**：`linux/howgit/docs/git-log*.md`（历史提交记录里的旧路径是事实）、
以及所有指向**外部仓库** `/Users/lex/git/gcp`（旧结构仍在）的绝对路径引用。

### 10.4 校验结果

| 校验项 | 结果 |
| --- | --- |
| 断链 `python3 bin/check-relative-links.py` | **314**（重排前基线 313；差额逐条比对后确认全部来自 `cci://` 语法误报与被 `.gitignore` 忽略的本地目录 `gcp/platform/gitops/argocd-topics/build/`，**新增回归断链 = 0**） |
| 索引 `python3 bin/gen-verify-search.py --check` | 通过（477 脚本 / 2803 文档） |
| 文件数（受版本控制） | `gcp/` 下 1804 → 1813（**+9** = 9 份新增分类级 `README.md`；`gcp/adr/README.md` 为改写原有文件），**无文件丢失**（按 `git diff --cached --name-status -M HEAD` 的 1936 条重命名映射逐个回填校验，HEAD 中每个文件都能在新结构中找到对应） |
| 分类 README | 10 个分类各一份 `README.md`，各自相对链接断链 0 |
| 脱敏闸门 `bash scripts/sanitize-check.sh --staged` | 通过 |

### 10.5 回滚方式

```bash
# 全部改动已暂存但未提交，可整体撤销（未跟踪的新文件会留在磁盘上）
git reset --hard HEAD

# 或保留历史地撤销：提交后 git revert <commit>
```
