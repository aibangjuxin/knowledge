# 读懂 `git log --graph --oneline --decorate --all`

> 一句话：**commit history 是足够的**——只要你会读那张 ASCII 图，
> `git log --graph` 一个命令就能回答「这个分支从哪来、谁合了什么、哪个 commit 在哪条线上」。

本文对应本机已配置好的别名：

```bash
git config --global alias.lg "log --graph --oneline --decorate --all"
```

之后直接 `git lg`（等价于上面那条完整命令）。

---

## 0. 先装上这个别名

```bash
# 装（写入 ~/.gitconfig 的 [alias] 段）
git config --global alias.lg "log --graph --oneline --decorate --all"

# 验证
git config --global --get alias.lg
# → alias.lg log --graph --oneline --decorate --all

# 直接用
git lg
```

**为什么用 alias 而不是每次敲全参数**：

- 四个参数背下来不难，但**天天要敲**就会烦；alias 把「常用姿势」固化下来；
- alias 的参数是**追加**的，写完 alias 仍可以再加参数：

  ```bash
  git lg -n 20                    # 只看最近 20 条
  git lg --stat                   # 带文件改动统计
  git lg --grep="AGENTS"          # 按 commit message 过滤
  ```

- alias 只影响你本机（`--global` 写在 `~/.gitconfig`），不进仓库、不影响同事。

> ⚠️ 别名不要和 git 内置子命令同名（`git log` / `git status` 会被覆盖且不生效）。
> `lg` / `la` / `lga` 这类短名最安全。

---

## 1. 四个开关分别干了什么

| 参数 | 作用 | 不加会怎样 |
|:--|:--|:--|
| `--graph` | 用 ASCII 画分支拓扑 | 只有一列平铺的 commit，看不出分叉 |
| `--oneline` | 每个 commit 压成一行：短 hash + subject | 每个 commit 一大坨（author / date / message 全展开） |
| `--decorate` | 在 commit 后面标出**指向它的 ref**（分支 / tag / 远端分支） | 不知道哪条线是主线、哪个是 feature |
| `--all` | 遍历**所有 ref**（本地分支 + 远端分支 + tag + stash…） | 只看当前分支，别的分支上的 commit 全部看不见 |

四个合起来 = 「**一张图 + 每行一个 commit + 标出所有指针位置 + 覆盖所有分支**」。

### `--all` 的范围细节（最容易误解的地方）

- `--all` = `refs/` 下所有 ref + `HEAD`，**包括 `refs/stash`**（所以 stash 里的 commit 也会出现在图里）；
- **不包括 reflog**——被 reset 掉、还没被任何 ref 指着的 commit，图里看不到；
- **不包括远端「最新」状态**——`origin/main` 是你**上次 fetch 时**记录的快照，
  远端有别人的新 commit 时，本地 `git lg` 是看不到的，必须先：

  ```bash
  git fetch --all --prune    # 更新远端引用 + 清理已删除的远端分支
  git lg
  ```

---

## 2. 怎么读那张图

### 2.1 字符含义

```
*   当前这条线上的 commit
|   竖线：这条线的「主干」，下面的 commit 属于这条线
|\  竖线 + 反斜线：分叉点，从这里拉出一条新线（合并 / 分支）
| * 另一条线上的 commit（* 前面有 | 和空格，表示它在第 2 列）
|/  支线在这里收束回主干
/   斜线：线从上方下来
\   反斜线：线往上收束回主干
_   横线：分支线水平延伸
```

**核心读法**：

1. **竖直方向 = 一条线的祖先链**，从上到下 = 从新到旧；
2. **列（缩进）位置 = 这条线在图上的横向位置**，往右 = 越晚分出去的分支；
3. **出现「竖线 + 斜杠」的收束 = 有过合并**；
4. **缩进越深 = 越晚才分出去的支线**（离主干越远）。

### 2.2 一条最常见的合并长什么样

```
*   6048d42 (HEAD -> main, origin/main, origin/HEAD) docs: update develop, knowledge-mindmap, linux
*   d309c6a docs: update devops, safe
*   1fd21e4 chore(english): remove legacy English dir migrated to standalone repo
|\
| * daca528 index on main: 406e972 docs: add AGENTS.md ...
|/
*   406e972 docs: add AGENTS.md with content-sanitization conventions
```

逐行读：

| 行 | 含义 |
|:--|:--|
| `* 6048d42 (HEAD -> main, ...)` | 最新 commit；括号里 = 指向它的 ref（见 2.3） |
| `* d309c6a` | 6048d42 的父提交 |
| 竖线 + 反斜线 | 到这里**分出一条支线**（右边那条） |
| `| * daca528 ...` | 支线上的 commit（stash 暂存的那份工作，stash 也是一条真实 ref） |
| `|/` | 支线在这里**收束回主干** |
| `* 406e972 ...` | 主干继续往下 |

> 本仓库里这条支线来自 `stash@{0}: fast-import`——因为 `--all` 含 `refs/stash`，
> stash 的内容也会画进图里。**看到奇怪的支线，先 `git stash list` 对一下。**

### 2.3 括号里的装饰标记（`--decorate`）

| 标记 | 含义 |
|:--|:--|
| `HEAD -> main` | 当前 HEAD 指向本地分支 `main` |
| `HEAD` | HEAD 直接指向某个 commit（**detached HEAD**） |
| `main` | 本地分支 `main` 指向这里 |
| `origin/main` | 远端跟踪分支指向这里（= 上次 fetch 时的远端状态） |
| `origin/HEAD -> origin/main` | 远端默认分支的**符号引用**，不是独立分支 |
| `tag: v1.0` | tag 指向这里 |
| `(HEAD detached at 406e972)` | checkout 了具体 commit，处于游离状态 |

**为什么紧盯 `HEAD -> main` 和 `origin/main` 是否同一个 commit**：

- 两者**同一个 commit**（像本仓库现在这样）→ 本地已和远端同步；
- `origin/main` 在**更上面**（更新）→ 远端有别人的新 commit，需要 `git pull`；
- 本地 `main` 在**更上面**、`origin/main` 在下面 → 你有**没 push 的本地提交**。

### 2.4 一个 commit 只会出现一次

`git log` 对 commit **去重**——即使它同时被 5 个分支指到，图里也只画一次，
不会像某些工具那样重复刷屏。

---

## 3. 本仓库里的实战用法

本仓库（knowledge）历史被 squash 过，`main` 基本是**一条直线**，
所以 `git lg` 平时看到的是：

```
* 6048d42 (HEAD -> main, origin/main, origin/HEAD) docs: update develop, knowledge-mindmap, linux
* d309c6a docs: update devops, safe
* 1fd21e4 chore(english): remove legacy English dir migrated to standalone repo
* 6ac3ffe feat(sandbox): 新增 08 角色清单文档与可运行的 OPA 准入策略 bundle
...
```

**看到全是竖直线 = 线性历史，没有分叉**。想确认「有没有别的分支 / 远端有东西」：

```bash
git fetch --all --prune
git branch -a          # 本地 + 远端分支一览
git lg                 # 有分叉就会画出来
```

### 常用组合（本仓库日常够用）

```bash
# 最近 20 条
git lg -n 20

# 只看主线（过滤掉所有支线，merge 场景下特别好用）
git lg --first-parent

# 按关键词过滤 commit message
git lg --grep="AGENTS"
git lg --grep="sandbox" -n 10

# 看某个文件被改过几次（文件历史）
git lg --follow linux/howgit/docs/git-log.md

# 按内容搜（某行代码是哪个 commit 引入的）
git lg -S "alias.lg"          # 找增删过该字符串的 commit
git lg -G "sanitize-check"    # 正则版

# 带统计 / 带补丁
git lg --stat
git lg -p -n 3

# 谁改的 / 什么时候
git lg --author=lex
git lg --since="2 weeks ago" --until="1 week ago"

# 只看合并 / 只看非合并
git lg --merges
git lg --no-merges

# 每个 commit 改了哪些文件 + 谁在什么时候
git lg --name-status --pretty=format:"%h %an %ad %s" --date=short
```

### 一条组合技：图 + 统计 + 作者放在一起

```bash
git log --graph --oneline --decorate --all --stat \
    --pretty=format:"%h %an %ad %s" --date=short
```

---

## 4. 常见坑

### 坑 1：图上没有同事的提交

```bash
git fetch --all --prune   # 忘了 fetch，origin/* 只是旧快照
```

### 坑 2：图上冒出莫名其妙的支线

多半是 **stash**（`--all` 含 `refs/stash`）或某个**临时分支**：

```bash
git stash list
git branch -a
```

本仓库尤其注意：`git stash list` 里的 `fast-import`（dns-peering 相关）是**进行中的工作**，
不要随手 `git stash drop`。

### 坑 3：把 `--all` 当成「所有远端分支的最新提交」

`--all` 展示的是**你本地记录的**所有 ref 的**完整可达历史**，不是「每个远端分支的 tip 列表」。
只想看各分支 tip：

```bash
git for-each-ref --sort=-committerdate refs/heads refs/remotes \
  --format='%(committerdate:short) %(refname:short) %(objectname:short) %(subject)'
```

### 坑 4：merge / rebase 之后 commit hash 变了

rebase / merge 会改写 commit 的 parent，**hash 全变**。想知道「我 PR 的最新 commit 是哪个」，
别盯着 hash，用 PR 编号 + `gh`：

```bash
gh pr view 67 --json headRefOid --jq '.headRefOid'
```

详见 [How-to-get-commitid.md](How-to-get-commitid.md)。

### 坑 5：在本仓库用 `git lg` 排查后想回滚

本仓库有 **push 脱敏闸门**（`scripts/sanitize-check.sh`），推送请走 `push.sh` / `push-llama.sh`，
**不要用 lazygit / 手动 `git push --force`** 绕过它。
详见 [lazygit-guide.md](lazygit-guide.md) 与仓库根目录的 [AGENTS.md](../../AGENTS.md)。

---

## 5. 想更顺手：再加几个别名

按需追加（都是可选的，不改也能用）：

```bash
# 只看本地分支的图（不带 --all，图更干净）
git config --global alias.lgb "log --graph --oneline --decorate --branches"

# 带统计
git config --global alias.lgs "log --graph --oneline --decorate --all --stat"

# 带作者和日期
git config --global alias.lgd "log --graph --oneline --decorate --all --pretty=format:%h %an %ad %s --date=short"

# 只看主线
git config --global alias.lgm "log --graph --oneline --decorate --all --first-parent"

# 列出所有分支 + 各自的跟踪状态
git config --global alias.branches "branch -vv"
```

查看 / 删除别名：

```bash
git config --global --get-regexp '^alias'
git config --global --unset alias.lgd
```

---

## 6. 一页速查

```
git lg                       # 图 + 一行一 commit + ref 标记 + 所有分支
git lg -n 20                 # 限制条数
git lg --first-parent        # 只看主线
git lg --grep="关键词"        # 按 message 过滤
git lg --follow <file>       # 单文件历史
git lg -S "字符串"            # 内容搜索（谁引入的）
git lg --stat                # 带文件改动统计
git lg -p                    # 带补丁
git fetch --all --prune      # 刷图之前先做这一步
```

---

## 相关文档

- [How-to-understand-tree-id-and-commit-id.md](How-to-understand-tree-id-and-commit-id.md) —— hash 是怎么算出来的，为什么改一行就全变
- [How-to-understand-git-pull-rebase.md](How-to-understand-git-pull-rebase.md) —— merge / rebase 对历史形状的影响
- [How-to-understand-git-tag-branch-and-cicd-trigger.md](How-to-understand-git-tag-branch-and-cicd-trigger.md) —— ref / tag 体系，`--decorate` 标的就是这些 ref
- [How-to-get-commitid.md](How-to-get-commitid.md) —— rebase 后怎么拿最新 commit ID
- [lazygit-guide.md](lazygit-guide.md) —— 想要图形界面版的历史浏览
- [How-to-understand-git-diff-a-b-prefix.md](How-to-understand-git-diff-a-b-prefix.md) —— 单个 commit 的 diff 怎么读
