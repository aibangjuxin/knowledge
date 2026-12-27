---
name: kb-search
description: Search the local knowledge base (~/git/knowledge and sibling repos) efficiently before answering questions about what I wrote before, prior designs, past incidents, runbooks, or internal conventions. Provides a three-tier retrieval chain — trigram-indexed keyword search (tgrep, ~20ms) -> local RAG semantic search (~1s) -> generated topic index — plus the discipline for choosing high-selectivity keywords and reading only the few files that matter. Use when the answer likely already exists in local notes, when asked 「我之前写过什么 / 上次那个 XX 是怎么解决的 / 之前那份方案在哪」, when a task mentions finding existing docs, or when a broad repo-wide grep would otherwise be run. Triggers on mentions of kb-search, tgrep, knowledge base search, RAG retrieval, verify-search.md, or 「查一下我本地有没有写过」.
---

# kb-search — 本地知识库检索

> 目标：**用最少的读取，命中已有的沉淀**。全库 9486 个 md，靠 grep 全扫既慢又全是噪声。

## 0. 什么时候用

| 场景 | 用法 |
| --- | --- |
| 「我之前写过关于 X 的笔记吗」 | `bin/kb-search.sh "X 的高区分度关键词"` |
| 「上次那个 XX 的问题怎么解决的」（语义描述，关键词抓不到） | `bin/kb-search.sh -m semantic "自然语言问题"` |
| 「这仓库/这个主题都有哪些文档」 | `bin/kb-search.sh -m index "主题词"` 或直接看该目录的 `README.md` |
| 要动某个文件但不知道现状 | 先 `kb-search.sh` 定位，再**只读**目标段落 |

## 1. 三级检索链（脚本已封装）

```bash
cd ~/git/knowledge

# 默认：关键词优先，命中为 0 或噪声 >300 条时自动回落语义
bin/kb-search.sh -n 10 "rex-md 预览"

# 只出文件路径（喂给别的工具）
bin/kb-search.sh -f "SecretProviderClass"

# 带上下文行（省一次 read）
bin/kb-search.sh -c 3 "secrets-store-gke.csi.k8s.io"

# 机器可读
bin/kb-search.sh -j -n 5 "rex-md"

# 强制语义 / 强制索引
bin/kb-search.sh -m semantic "怎么解决密钥轮换"
bin/kb-search.sh -m index "Secret Manager"
```

| 层 | 引擎 | 典型耗时 | 适用 |
| --- | --- | --- | --- |
| 1 关键词 | `tgrep`（trigram 索引，覆盖 `~/git`，18921 文件） | **0.02s** | 知道确切字符串（协议名、字段名、脚本名） |
| 1' 兜底 | `rg` | 0.2s | tgrep 索引没覆盖的路径 |
| 2 语义 | 本地 RAG 服务 `http://127.0.0.1:8080/query`（`no_rerank`，不合成） | **0.9s** | 只记得意思，不记得词 |
| 3 索引 | `verify-search.md`（`bin/gen-verify-search.py` 自动生成的主题路由表） | 0.04s | 按主题枚举「这个方向有哪些文档」 |

> RAG 带 rerank（cross-encoder）要 **20s**，默认走 `--no-rerank`，需要精排时再手工加。

## 2. 关键词选择的硬规则

**关键词必须选「文档里独有的字符串」，不是主题词。** 实测差距：

| 写法 | 耗时 | 命中 | 可用性 |
| --- | --- | --- | --- |
| ❌ `grep -ril 'secret' --include='*.md' .` | 2.06s | 1218 | 噪声淹没，等于没找 |
| ✅ `rg -l 'rex-md\|SecretProviderClass'` | 0.07s | 34 | 直接可用 |

| 类别 | ✅ 该用的 | ❌ 别用的 |
| --- | --- | --- |
| 协议 / 字段 / 命令 | `rex-md://`、`SecretProviderClass`、`secrets-store-gke.csi.k8s.io` | `secret`、`markdown`、`部署` |
| 文件名片段 | `patch-pi-link-scheme`、`ADR-006` | `docs`、`note` |
| 错误信息 | `Invalid Rex Markdown link` | `error`、`failed` |
| 中文 | 完整词组（`密钥迁移`） | 单字（`密`） |

## 3. 命中之后怎么读（省 token 的纪律）

1. **先看目录 README 路由**：仓库里 `README.md` 常常已经是「文档 → 用途」映射表
   （例：`gcp/security/secret-manager/migrate-k8s-secret-to-sm/README.md` 的「1. 文档索引」），按表挑 2~4 篇，**不要逐篇读**。
2. **分段读**：`sed -n '1,80p' file.md` 先看目录结构，再决定读哪一段；不要整篇 `cat` 拉进上下文。
3. **一次 exec 编排多步**：读 → 判断 → 改 → 校验 放在同一个 `exec` 里（codemode），把多轮工具往返压成一轮。
4. **只读改得到的文件**：不相关的候选文件只留路径，不进上下文。

## 4. 反例（别这么干）

| ❌ 反例 | 后果 | ✅ 改成 |
| --- | --- | --- |
| `grep -ril '<主题词>' .` | 2s + 上千条噪声 | `kb-search.sh "<独有字符串>"` |
| 一次 `cat` 5 篇 1000 行文档 | 上下文爆炸 | `sed -n '1,80p'` 分段 + 只读 2~4 篇 |
| 凭记忆猜路径直接读 | 大概率读错 / 读不存在 | 先 `kb-search.sh -f`，再读 |
| 用 RAG 的合成答案当事实 | 摘要可能失真 | RAG 只用来**定位文件**，事实必须回原文核对 |

## 5. 依赖与降级

| 依赖 | 缺失时 | 检查 |
| --- | --- | --- |
| `tgrep` | 自动降级到 `rg` | `tgrep status`（看索引文件数 / 更新时间） |
| `rg` | 关键词层不可用 | `rg --version` |
| RAG 服务 | 语义层不可用 → 只剩关键词 | `curl -s http://127.0.0.1:8080/health` |
| `verify-search.md` | 索引层不可用 | `python3 bin/gen-verify-search.py --check`（查是否过期） |

环境变量：`RAG_URL`（默认 `http://127.0.0.1:8080`）、`KB_REPO_ROOT`、`KB_INDEX`。

## 6. 维护

- 脚本本体：仓库 `bin/kb-search.sh`（本 skill 的命令都指向它）
- 索引重建：`python3 bin/gen-verify-search.py`
- tgrep 索引重建：`cd ~/git && tgrep index`（大改动后跑一次）
- 索引层文件：`verify-search.md`（自动生成，勿手改）
