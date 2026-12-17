# Git 引用体系扫盲：commit / branch / tag / ref，以及「CI/CD 会自动拉起最新 Tag 吗」

> **一句话结论：这个说法默认不成立。**
> CI/CD 是**事件驱动**的，它监听的是「**某个 ref 被 push 了这个事件**」，而不是「**仓库里现在最新的那个 tag**」。
> 仓库里存在两个 Tag，本身不会让任何系统自动去构建「最新」那个；
> 只有当 **① 你配置了 tag 触发的规则**、**② 那个 tag 真的被 push 到了远端**、**③ 触发时恰好处理的就是这个 tag** 时，流水线才会跑起来。
> 而「最新」这个词更是薛定谔的 —— **Git 里没有内建的 tag 排序**，必须由你显式指定「按 semver 还是按时间」。

---

## 目录

1. [先把地基打好：Git 里到底有几种「东西」](#1-先把地基打好git-里到底有几种东西)
2. [对象 vs 引用：最容易搞混的一组概念](#2-对象-vs-引用最容易搞混的一组概念)
3. [commit / branch / tag 三者本质对比](#3-commit--branch--tag-三者本质对比)
4. [Tag 详解：轻量 tag、附注 tag、排序、推送](#4-tag-详解轻量-tag附注-tag排序推送)
5. [Branch 详解：分支就是 ref，upstream 与远端跟踪分支](#5-branch-详解分支就是-refupstream-与远端跟踪分支)
6. [Commit ID 速览](#6-commit-id-速览)
7. [Reflog：引用是可以「后悔」的](#7-reflog引用是可以后悔的)
8. [正题：「有两个 Tag，CI/CD 会自动拉起最新的 Tag 做 Build + Deploy 吗」](#8-正题有两个-tagcicd-会自动拉起最新的-tag-做-build--deploy-吗)
9. [如果它成立，需要掌握哪些概念](#9-如果它成立需要掌握哪些概念)
10. [概念总表（一页速查）](#10-概念总表一页速查)
11. [排查清单：这个 Tag 为什么没触发流水线](#11-排查清单这个-tag-为什么没触发流水线)
12. [记忆要点](#12-记忆要点)

---

## 1. 先把地基打好：Git 里到底有几种「东西」

很多人对 Git 的困惑来自一件事：**Git 里同时存在「内容」和「名字」两套体系，但日常命令把它们混在一起说。**

```mermaid
graph LR
  subgraph OBJ["对象层 Object（内容，不可变）"]
    B["blob<br/>文件内容"]
    T["tree<br/>目录结构"]
    C["commit<br/>快照 + 父提交 + 作者/时间/消息"]
    A["tag<br/>标签对象<br/>（可选，带 tagger/说明/签名）"]
  end

  subgraph REF["引用层 Ref（名字，可变）"]
    H["HEAD<br/>当前指向"]
    BR["refs/heads/*<br/>本地分支"]
    BT["refs/tags/*<br/>标签"]
    RT["refs/remotes/*<br/>远端跟踪分支"]
    NH["refs/notes/*<br/>git notes"]
    ST["refs/stash<br/>stash 栈"]
  end

  B --> T
  T --> C
  C -.->|"tag 可指向 commit"| A
  C --> BR
  C --> BT
  C --> RT
  A --> BT
  BR --> H
  BT -.->|"checkout 时 peel 成 commit"| C
```

一句话拆解：

| 层 | 是什么 | 变不变 |
| --- | --- | --- |
| **对象（object）** | blob / tree / commit / tag，是**内容**，由 SHA-1（或 SHA-256）唯一标识 | **不可变**（内容变了 hash 就变，是新对象） |
| **引用（ref）** | `refs/heads/main`、`refs/tags/v1.0`、`HEAD` 等，是**指向对象的指针** | **可变**（`git tag -f`、`git branch -f`、force push 都能改指向） |

**分支和 tag 是同一层的东西**：它们都是 ref，都是「名字」，都不是内容。
唯一区别是**语义约定**：

- `refs/heads/*` → 「会往前走的线」（分支）
- `refs/tags/*` → 「钉死在那里的快照」（标签）

这个「约定」是 Git 自己在**传输层**强制的（`git push` 默认只推 `refs/heads/*`），但在**存储层**两者几乎一样。

---

## 2. 对象 vs 引用：最容易搞混的一组概念

| 概念 | 类别 | 本质 | 存在哪 | 会被 `git push` 自动同步吗 |
| --- | --- | --- | --- | --- |
| **blob** | 对象 | 文件内容 | `.git/objects/` | 是（作为 commit 的一部分） |
| **tree** | 对象 | 目录项清单（文件名 → blob/tree 的 hash + 模式） | `.git/objects/` | 是 |
| **commit** | 对象 | 一次快照：tree + parent + author/committer + message | `.git/objects/` | 是 |
| **tag 对象** | 对象 | 指向 commit/tree/blob，带 tagger、日期、说明、可选 GPG 签名 | `.git/objects/` | 随对应 ref 一起推 |
| **branch** | 引用 | `refs/heads/<name>` → 一个 commit | `.git/refs/heads/` 或 `.git/packed-refs` | ✅ **是** |
| **tag** | 引用 | `refs/tags/<name>` → 一个 commit 或一个 tag 对象 | `.git/refs/tags/` 或 `.git/packed-refs` | ❌ **否！要显式推** |
| **远端跟踪分支** | 引用 | `refs/remotes/<remote>/<name>` | `.git/refs/remotes/` | ❌ 本地概念，不上传 |
| **HEAD** | 符号引用 | 指向当前分支（`ref: refs/heads/main`）或直接指向 commit | `.git/HEAD` | ❌ |
| **reflog** | 日志 | 每次 ref 移动的记录 | `.git/logs/` | ❌ |
| **origin/main（远端真实分支）** | 引用 | 存在**服务器**上的 `refs/heads/main` | 远端仓库 | — |

> ⚠️ 表格里「tag 不会被 `git push` 自动同步」是初学者最常踩的坑之一，展开见 [4.4 tag 的推送规则](#44-tag-的推送规则推送与拉取)。

### 几个必须分清的「同名不同物」

- **`origin/main`**（远端跟踪分支）：本地对「远端 main 长什么样」的**缓存快照**，只有 `git fetch` 才更新。
- **远端的 `main`**（真身）：只有 `git push` 才更新。
- **`HEAD`**：不是 commit，是「我现在在哪」的指针。
- **commit ID**：不是「版本号」，是内容的**哈希地址**（详见 [6. Commit ID 速览](#6-commit-id-速览)）。

---

## 3. commit / branch / tag 三者本质对比

| 维度 | **commit** | **branch** | **tag** |
| --- | --- | --- | --- |
| 本质 | **对象**（内容快照） | **引用**（可移动指针） | **引用**（指针，约定为钉死） |
| 指向 | — | 总是指向 commit | 指向 commit，或指向 tag 对象（再 peel 到 commit） |
| 会不会自己动 | 不会 | **会**（commit 后自动前移） | **不会**（除非 `-f` 强推） |
| 命名空间 | SHA-1 哈希（40 位十六进制） | `refs/heads/*` | `refs/tags/*` |
| 有没有排序 | 无 | 无 | **无**（要自己定规则，见 4.3） |
| 典型用法 | 一次提交的快照 | 正在进行的开发线 | 发布版本 / 里程碑 |
| force push | 不可（只能改历史产生新 commit） | **可以**（会覆盖远端） | **可以**（危险，通常应禁止） |
| 对应 CI 概念 | 流水线 run 的 `sha` | branch pipeline / PR pipeline | **tag pipeline / release pipeline** |
| 删除远端 | 不可（只能 gc） | `git push origin --delete <b>` | `git push origin --delete <tag>` |

### 一句话记忆

- **commit 是「快照」**：某一时刻文件的完整状态，不可变。
- **branch 是「进度条」**：指向某个 commit，随开发往前挪。
- **tag 是「书签」**：指着某个 commit，约定不动。

> 「tag 本质上就是一个永远不会自己往前走的 branch」—— 这句在早期 Git 里几乎成立；
> 但实现上 branch 和 tag 存在**不同的 ref 命名空间**，因此可以**同名共存**
>（`refs/heads/v1.0` 和 `refs/tags/v1.0` 可以同时存在，互不干扰），
> 但 `git checkout v1.0` 会优先命中 tag。

---

## 4. Tag 详解：轻量 tag、附注 tag、排序、推送

### 4.1 两种 tag 的本质区别

| | **轻量 tag（lightweight）** | **附注 tag（annotated）** |
| --- | --- | --- |
| 底层对象 | **没有 tag 对象**，ref 直接指向 commit | **有 tag 对象**，ref → tag 对象 → commit |
| 能不能写说明 / 带 tagger / 时间 | ❌ 不能 | ✅ 能（`-m`、`--message`） |
| 能不能 GPG 签名 | ❌ 不能 | ✅ 能（`-s`） |
| `git cat-file -t <tag>` 输出 | `commit` | `tag` |
| `git show <tag>` 输出 | 直接显示 commit | **先显示 tag 信息**，再显示 commit |
| 记录的是「谁在什么时候打的标」 | ❌ | ✅（tagger 字段） |
| 建议 | 仅个人临时标记 | ✅ **发布/发布流水线一律用这个** |

```bash
git tag v1.0.0                        # 轻量：直接指 commit
git tag -a v1.0.0 -m "release 1.0.0"  # 附注：带 tagger + 说明
git tag -s v1.0.0 -m "signed"         # 附注 + GPG 签名

git cat-file -t v1.0.0       # commit → 轻量；tag → 附注
git cat-file -p v1.0.0       # 打印附注 tag 的完整内容（object/type/tag/tagger/message）
git rev-parse v1.0.0^{commit}  # 无论哪种都 peel 到 commit SHA（最稳的写法）
```

### 4.2 附注 tag 对象长什么样

```
object <commit-sha>        # 指向哪个 commit
type commit
tag v1.0.0                 # 标签名
tagger Someone <a@b.c> 1735689600 +0800   # 谁打的、什么时候、时区
message
release 1.0.0
```

注意：**tagger 的时间 ≠ commit 的时间**。
所以「按时间排 tag」和「按 commit 时间排 tag」结果可能不一样。

### 4.3 「最新 tag」到底怎么算 —— Git 没有内建排序

这是整个问题里最容易出错的一环。**Git 的 ref 没有「最新」这个概念**，必须显式给出排序规则。常见四种：

| 排序意图 | 命令 | 说明 |
| --- | --- | --- |
| **按 semver 版本号**（推荐用于发版） | `git tag --sort=-v:refname \| head -1` | 版本号语义排序：v2.0.0 > v1.10.0 > v1.9.0 |
| **按创建时间**（轻量 tag 用的是目标 commit 的 committer date） | `git tag --sort=-creatordate \| head -1` | 时间倒序 |
| **按拓扑距离**（离 HEAD 最近的可达 tag） | `git describe --tags --abbrev=0` | 沿提交历史往回找，**不是**按时间 |
| 平台上的「latest release」 | GitHub Release 的 *Latest* 标记 / GitLab `latest` | **由人手动标记**，不是自动按 semver |

> ⚠️ **默认排序是字典序（lexicographic）**，这是个经典坑：
> `git tag` 默认输出顺序下，`v1.9.0` 排在 `v1.10.0` **后面**（因为 `"9" > "1"`）。
> 所以**直接 `git tag | tail -1` 取「最新」是错的**。

```bash
# 反例：字典序
$ git tag
v1.10.0
v1.9.0

# 正例：semver 排序
$ git tag --sort=-v:refname
v1.10.0
v1.9.0
```

### 4.4 tag 的推送规则（推送与拉取）

```bash
git push                       # ❌ 不推 tag！只推分支
git push origin v1.0.0         # ✅ 显式推某一个 tag
git push origin --tags         # ✅ 推所有 tag（危险：会推本地的历史 tag）
git push origin --follow-tags  # ✅ 只推「可从被推 commit 到达的附注 tag」
git push origin --delete v1.0.0   # 删除远端 tag
```

拉取侧：

```bash
git fetch                # 只自动跟随「指向已拉取历史的 tag」，不是全部
git fetch --tags         # 拉取所有 tag
git fetch origin tag v1.0.0   # 精确拉一个
```

> 💡 结论：**「本地打了 tag」和「远端有这个 tag」是两件事。**
> CI 只看得到**远端**上的 ref，所以本地 `git tag -a` 完不做 push，流水线永远不会响。

### 4.5 附注 tag 在 CI 里最稳的取值方式

```bash
# 永远用 ^{commit} peel，兼容轻量/附注两种 tag
git rev-parse "${GITHUB_REF}^{commit}"
git rev-parse "${CI_COMMIT_TAG}^{commit}"
```

不要在附注 tag 场景下过度依赖平台的 `GITHUB_SHA` 取值：
不同平台 / 事件类型对「附注 tag 的 SHA」的暴露方式不完全一致，**显式 peel 最保险**。

### 4.6 tag 的「不可变」是约定，不是保证

- `git tag -f v1.0.0 <other-commit>` 可以强行改本地指向；
- `git push --force origin v1.0.0` 可以改远端；
- 平台侧的正确做法是 **protected tag / tag ruleset**（禁止删除与更新）。

一旦 tag 被移动，**所有按这个 tag 构建出来的产物都会失去可追溯性**，
所以「发布用的 tag 只能建一次」是硬纪律，不是建议。

---

## 5. Branch 详解：分支就是 ref，upstream 与远端跟踪分支

### 5.1 三层「分支名」

| 名字 | 存在于 | 更新方式 | 完整 ref 名 |
| --- | --- | --- | --- |
| `main` | 本地 | commit / merge / rebase 自动前移 | `refs/heads/main` |
| `origin/main` | 本地（缓存） | `git fetch` / `git pull` | `refs/remotes/origin/main` |
| `main`（远端真身） | 服务器 | `git push` | 服务器上的 `refs/heads/main` |

### 5.2 upstream（上游）是什么

```bash
git branch -vv              # 看每个本地分支跟踪谁、上领先/落后多少
git push -u origin feature  # -u = --set-upstream，建立跟踪关系
git rev-parse --abbrev-ref --symbolic-full-name @{u}   # 打印当前分支的 upstream
```

有了 upstream，`git push` / `git pull` 才不用每次写远端名和分支名。

### 5.3 分支与 tag 在 CI 里的分水岭

| | 分支流水线 | Tag 流水线 |
| --- | --- | --- |
| 触发 ref | `refs/heads/*` | `refs/tags/*` |
| 常见事件 | push / PR | push tag / release published |
| 有没有 PR 上下文 | ✅ 有（可做 review、CODEOWNERS、checks） | ❌ **没有**（tag 直接落到 commit 上） |
| 是否该跑全量测试 | 通常是 | 通常是（更该跑） |
| 是否该自动部署生产 | ❌ 一般不行 | ⚠️ 常见做法是「构建自动、生产需审批」 |
| 幂等性要求 | 低 | **高**（同一个 tag 不该被构建两次却产出不同结果） |

> 💡 **tag 触发的流水线没有 PR 上下文**，所以 tag 是「绕过 review 直接发布」的经典路径 ——
> 这也是为什么很多团队要求「只有从受保护分支产生的 commit 才能打 tag」。

---

## 6. Commit ID 速览

- commit id = commit 对象的 SHA-1（40 位十六进制），**由内容决定**：tree hash + parent hash + author/committer + message + 时间戳。
- 改 message、改时间、rebase → **commit id 全变**，内容完全一样也是新 id。
- `git rev-parse HEAD`、`git rev-parse --short HEAD`（缩写）、`git rev-parse HEAD^{commit}`。
- 完整字节级解释见 [How-to-understand-tree-id-and-commit-id.md](How-to-understand-tree-id-and-commit-id.md)；
  拿到 PR 最新 commit id 的实操见 [How-to-get-commitid.md](How-to-get-commitid.md)。

**与本主题的关系**：tag 只是一个「指向 commit id 的名字」。
CI 记录的是 commit id（保证可复现），人看到的是 tag 名（保证可读）。
**部署回滚的正确姿势是「重新部署旧 tag」，而不是「把 tag 挪回旧 commit」。**

---

## 7. Reflog：引用是可以「后悔」的

```bash
git reflog                          # HEAD 的移动历史
git reflog show main                # 某个 ref 的移动历史
git reset --hard HEAD@{2}           # 回到第 2 步之前的状态
git branch recover-from-reflog      # 找回被删的分支
```

- **tag 也有 reflog**（`git reflog show v1.0.0`），但 tag 默认不会在被删后自动保留 —— 需要手动恢复。
- branch 被删了可以靠 reflog 找回；**tag 被删了同样可以**，但很多人不知道。
- reflog **只存在本地**，不会 push；**本地重新 clone 后 reflog 全没了**。

---

## 8. 正题：「有两个 Tag，CI/CD 会自动拉起最新的 Tag 做 Build + Deploy 吗」

### 8.1 结论

> **不成立（默认情况下）。** 正确表述应该是：
>
> **「当某个 Tag 被 push 到远端时，若流水线配置了 tag 触发规则，就会为**那个** Tag 启动一次构建。
> 系统不会去仓库里挑一个『最新的』Tag 来构建。」**

三个动作是**三件独立的事**，必须逐个成立：

```mermaid
graph LR
  A["① 有 tag 被 push 到远端<br/>（事件发生）"] --> B["② 流水线配置了 tag 触发规则<br/>（on: push: tags / CI_COMMIT_TAG）"]
  B --> C["③ 该规则命中<br/>（名字匹配 / 过滤条件通过）"]
  C --> D["④ 跑 Build"]
  D --> E["⑤ Deploy？<br/>（通常还要过环境门禁 + 人工审批）"]
```

### 8.2 逐条拆解错误点

| # | 常见说法 | 问题在哪 | 正确说法 |
| --- | --- | --- | --- |
| 1 | 「仓库里有两个 Tag，所以 CI 会去构建最新的那个」 | **CI 是事件驱动，不是状态轮询。** 没有 push 事件，就什么都不会发生 | 每个 tag push 触发**一次**针对**那个 tag** 的构建；两个 tag → 可能两次构建 |
| 2 | 「CI 会自动拉『最新』的 tag」 | **Git 里没有内建的 tag 顺序**；「最新」要么按 semver、要么按时间、要么按拓扑，必须显式指定 | 由你（或流水线脚本）显式算出：`git tag --sort=-v:refname \| head -1` |
| 3 | 「两个 tag ⇒ 两个流水线」 | 还要看**触发规则**：`on: push`（不带 filters）会匹配所有分支；`on: push: branches: [main]` 根本不收 tag；`tags: ['v*']` 只收 v 开头 | 先确认 trigger 到底匹配了什么 |
| 4 | 「我 `git tag` 了，流水线怎么没动」 | **`git push` 默认不推 tag**；tag 只存在于你本地 | 必须 `git push origin <tag>`（或 `--tags` / `--follow-tags`） |
| 5 | 「tag push ⇒ 自动 Build **并 Deploy**」 | **build 自动、deploy 手动**是常态：GitHub Environment required reviewers / GitLab protected environment + manual approval / Argo CD 同步窗口与自动同步开关 | 部署到生产通常需要显式审批；「tag 一推就上生产」是危险配置 |
| 6 | 「tag 是不可变的，所以安全」 | **不可变是约定**：`git tag -f` + force push 可以改；平台需要 protected tag / ruleset 强制 | 用 protected tag + 禁止 force push |
| 7 | 「两个 tag 会互相覆盖」 | 不会。每个 tag 是独立 ref、独立事件、独立 run；除非你显式写「只取最新」 | 默认是「各构建各的」 |
| 8 | 「Docker 的 `latest` tag 就是最新版本」 | 那是**容器镜像仓库**的约定，跟 Git tag 无关；`latest` 只是「最后一次 push 覆盖上去」的可变别名 | 别把镜像 tag 语义和 Git tag 语义混用 |
| 9 | 「两个 tag 会同时部署两个版本到生产」 | 是否同时部署取决于 deploy 阶段是否并发 / 是否幂等；生产通常串行 + 审批 | 明确 deploy 的并发策略与幂等键 |

### 8.3 「如果它成立」需要的前提条件清单

| 前提 | 具体要做到 | 验证方法 |
| --- | --- | --- |
| ① tag 推到远端了 | `git push origin v1.0.0` | `git ls-remote --tags origin` |
| ② 触发规则认 tag | GH Actions: `on: push: tags: ['v*']`；GitLab: `rules: - if: `CI_COMMIT_TAG` | 看 workflow 文件 / `.gitlab-ci.yml` |
| ③ 名字匹配规则 | 你的 tag 名要符合 glob（`v*`）或 GitLab `tags:` 里的正则 | `git tag` 对照规则 |
| ④ 权限足够 | push tag 的 token 有 `contents: write` / `repo` 权限 | 看 push 报错 / run 里的 actor |
| ⑤ 选了正确的 tag | 若是「取最新」，脚本里显式排序 | `git tag --sort=-v:refname \| head -1` |
| ⑥ deploy 有门禁 | environment + 审批（或明确接受自动部署的风险） | 看 environment 保护规则 |
| ⑦ 幂等 | 同一个 tag 重复触发不产生不同结果 | 记录 build 元数据（tag + commit sha） |

### 8.4 三种主流平台的具体写法（对照）

**GitHub Actions** —— 按 tag 触发：

```yaml
on:
  push:
    tags:
      - 'v*'          # glob：v 开头的 tag
  # 注意：只写 tags 时，push 分支不会触发这个 workflow
  workflow_dispatch:  # 允许手动跑（配合"取最新 tag"的场景）

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.ref }}
      - name: 打印被构建的 commit
        run: echo "${{ github.ref }} -> $(git rev-parse "${{ github.ref }}^{commit}")"
```

> ⚠️ **常见错误**：在同一个 `on:` 下面写两个 `push:`（YAML 重复键）—— 只有最后一个生效。
> 另外，写了 `branches:` 就**不再匹配 tag**，写了 `tags:` 就**不再匹配分支**（两者是并列的过滤维度，不是「或」）。
> 想同时匹配分支和 tag，正确写法是**一个** `on: push` 下并列 `branches:` 与 `tags:`。

**GitLab CI**：

```yaml
build:
  rules:
    - if: $CI_COMMIT_TAG          # tag 推送时命中
  script:
    - echo "building $CI_COMMIT_TAG at $CI_COMMIT_SHA"

deploy-prod:
  rules:
    - if: $CI_COMMIT_TAG
      when: manual                # 生产部署需手动点
  environment:
    name: production
    url: https://example.com
```

**Jenkins**（Git plugin）：勾选 *Build when a change is pushed to a branch*，分支规格填 tag 正则 `refs/tags/.*`。

### 8.5 「取最新 tag」的正确实现范式

如果你真的想要「每次都构建最新 tag」（而不是「tag 推上来才构建」），那是一个**定时 / 手动触发 + 显式排序**的流程，而不是 push 触发：

```bash
# 1) 拉全量 tag
git fetch --tags --force --prune

# 2) 按 semver 取最新
LATEST=$(git tag --sort=-v:refname | head -1)

# 3) 按创建时间取最新
LATEST=$(git tag --sort=-creatordate | head -1)

# 4) peel 到 commit，交给构建
git checkout "$LATEST"
git rev-parse HEAD^{commit}
```

配合 GH Actions 的 `schedule:`（cron）就是「定时检查有没有新 tag，有就构建」。
但**注意**：这种模式下同一个 tag 会被反复构建，必须靠幂等（tag + commit sha 作为版本标识）来保证产物一致。

### 8.6 一次完整的正确心智模型

| 层级 | 谁负责 | 关键事实 |
| --- | --- | --- |
| **Git（存储层）** | Git 本身 | tag 只是 ref；没有顺序；push 默认不带 tag |
| **平台（事件层）** | GitHub / GitLab / Jenkins | 收到 webhook 事件（`push` / `create` / `release`），按**触发规则**决定要不要起 run |
| **触发规则（Trigger / Rule）** | 你的配置 | 决定「什么事件 + 什么 ref + 什么名字」才起流水线 |
| **流水线（Job）** | 你的脚本 | 决定构建哪个 ref、产出什么、幂等吗 |
| **环境与审批（Gate）** | 平台 + 人 | 决定能不能真的部署到生产 |
| **部署系统** | Argo CD / Helm / k8s | 决定把哪个版本推上去 |

**「自动拉起最新 tag」这句话，把上面 5 层压成了 1 层，所以必然不成立。**

---

## 9. 如果它成立，需要掌握哪些概念

按「必须掌握 → 选学」排序：

**必须掌握（Tier 1）**

1. **ref / refspec / 命名空间**：`refs/heads/*`、`refs/tags/*`、`refs/remotes/*`、`HEAD`、`ORIG_HEAD`、`FETCH_HEAD`、`MERGE_HEAD`
2. **object vs ref**：内容与名字的分离（本文第 1–2 节）
3. **commit id / SHA**：不可变的内容地址
4. **branch**：可移动指针 + upstream 跟踪关系
5. **tag**：轻量 vs 附注、peel（`^{commit}`）、排序规则、推送规则
6. **push 事件 vs 仓库状态**：CI 是事件驱动（这一点是本题的题眼）
7. **trigger / rules / filters**：平台如何决定「起不起 run」

**进阶（Tier 2）**

8. **webhook 事件类型**：`push` / `create` / `delete` / `release` / `deployment` / `workflow_run`
9. **分支保护与 ruleset**：谁能推、能不能 force push、tag 保护（与 [codeowners-guide.md](codeowners-guide.md) 联动）
10. **environment / approval / promotion**：build 与 deploy 分离
11. **幂等性与可复现**：tag + commit sha 作为版本键
12. **semver 与排序**：版本号的字典序陷阱

**了解即可（Tier 3）**

13. **reflog 与引用恢复**
14. **notes / stash / worktree**：其他 ref 命名空间
15. **submodule（gitlink 160000）**、**SHA-256 仓库**
16. **镜像 / fork / pull mirror 同步**（见 [why-to-using-githubapps.md](why-to-using-githubapps.md)）

---

## 10. 概念总表（一页速查）

### 10.1 Git 侧概念

| 概念 | 英文 / 命令 | 类别 | 本质一句话 | 关键命令 |
| --- | --- | --- | --- | --- |
| 提交 | commit | 对象 | 一次快照（tree+parent+作者+消息） | `git log`, `git show` |
| 提交 ID | commit id / SHA | 标识 | 内容哈希，改一点就全变 | `git rev-parse HEAD` |
| 树 | tree | 对象 | 目录清单 | `git ls-tree` |
| 文件对象 | blob | 对象 | 文件内容 | `git cat-file -p` |
| 标签对象 | tag object | 对象 | tagger + 说明 + 签名，peel 到 commit | `git cat-file -p <tag>` |
| 引用 | ref | 引用 | 指向对象的**名字** | `git show-ref`, `git for-each-ref` |
| 分支 | branch | 引用 | `refs/heads/*`，会往前走的线 | `git branch`, `git switch` |
| 标签 | tag | 引用 | `refs/tags/*`，钉死的书签 | `git tag`, `git describe` |
| 远端跟踪分支 | remote-tracking | 引用 | `refs/remotes/*`，远端的本地缓存 | `git branch -r`, `git fetch` |
| HEAD | HEAD | 符号引用 | 「我现在在哪」 | `git symbolic-ref HEAD` |
| 上游 | upstream | 关系 | 本地分支跟踪哪个远端分支 | `git branch -vv`, `git push -u` |
| 引用日志 | reflog | 日志 | ref 的移动历史，可撤销 | `git reflog` |
| 变基 | rebase | 操作 | 换一批 commit（**commit id 全变**） | `git rebase` |
| 合并 | merge | 操作 | 造一个有两个 parent 的 commit | `git merge` |
| 拣选 | cherry-pick | 操作 | 把某个 commit 复制到别处（新 id） | `git cherry-pick` |
| 暂存区 | index / staging | 状态 | 下次 commit 的内容快照 | `git add`, `git diff --cached` |
| 稀疏检出 | sparse-checkout | 特性 | 只 checkout 部分目录 | `git sparse-checkout set` |

### 10.2 CI/CD 侧概念

| 概念 | 英文 | 属于哪一层 | 一句话 |
| --- | --- | --- | --- |
| 触发器 | trigger | 平台 | 「什么事件起这条流水线」（push / PR / 手动 / 定时 / release） |
| 过滤器 | filter | 平台 | 「事件发生时，什么 ref / 什么名字才算数」（branches / tags / paths / types） |
| 规则 | rule | 平台 | 一组条件 + 动作（如 `rules: if/when`） |
| 流水线 | pipeline / workflow | 平台 | 一串 job 的编排 |
| 作业 | job / stage | 平台 | 流水线里的一步 |
| 构建 | build / run | 平台 | 一次 job 的实际执行记录 |
| 制品 | artifact | 平台 | build 产出的二进制 / 镜像，**应与 commit sha 绑定** |
| 环境 | environment | 平台 | 部署目标（prod/staging）+ 保护规则 + 审批 |
| 晋级 | promotion | 平台 | 同一个制品从 staging 升到 prod（**不重新构建**） |
| 幂等 | idempotency | 工程 | 同一个 tag/commit 重复跑，产物不变 |
| 部署门禁 | gate | 平台 | 审批 / 变更窗口 / 检查通过才允许部署 |
| 制品库 | registry | 基建 | 存镜像 / 包，`latest` 只是可变别名 |
| 语义化版本 | semver | 约定 | `MAJOR.MINOR.PATCH`，决定了「最新」怎么算 |

### 10.3 三组高频混淆对照

| A | 容易误以为是 | 真相 |
| --- | --- | --- |
| `git tag`（本地命令） | 上传了 tag | 只在本地建 ref，**要另外 push** |
| `main` / `origin/main` | 同一个东西 | 前者本地可动、后者是远端快照（只读缓存） |
| 镜像 `latest` | Git 的最新 tag | 容器仓库的可变别名，与 Git tag 无关 |
| branch push | 也会跑 tag 流水线 | 取决于 filter；`on: push` 不带 filters 时分支和 tag 都会触发 |
| tag push | 一定部署生产 | build 通常自动，deploy 多数要过 environment/approval |
| commit id 变了 | 代码变了 | rebase / amend / 改 message 都会变 id，代码可能一模一样 |

---

## 11. 排查清单：这个 Tag 为什么没触发流水线

按顺序逐条排：

1. `git ls-remote --tags origin` —— 远端真的有这个 tag 吗？（**最常见原因：忘了 push**）
2. tag 名字符合触发规则吗？（`v*` vs `1.0.0`；大小写；有无 `v` 前缀）
3. workflow 的 `on:` 里 **tags filter 是不是被 branches filter 覆盖了**？
4. push 的身份有权限吗？（PAT 缺 `contents: write` / fork PR 的 `GITHUB_TOKEN` 只读）
5. 平台是不是收到了事件？（看 Actions run 列表 / GitLab pipeline 列表 / Jenkins build queue）
6. 若是「取最新 tag」逻辑：`git tag --sort=-v:refname | head -1` 的结果是不是你期望的那个？排序对了吗？
7. `git fetch --tags` 后本地看得到吗？（CI 里浅克隆 `--depth=1` **默认不拉 tag**，需 `fetch-depth: 0`）
8. job 被 environment / approval 挡住了吗？（**build 成功但没部署**）
9. 是不是命中了 `paths` / `paths-ignore` 过滤（改了代码但路径不匹配）？
10. 是不是被并发组（`concurrency`）把新 run 取消掉了？
11. 是不是被 branch protection / ruleset 拦住了 force push 或直接 push？
12. 是不是 `if:` 条件里用了错误的上下文（`github.ref` vs `github.ref_name` vs `CI_COMMIT_TAG`）？

---

## 12. 记忆要点

1. **Git 里只有「内容（object）」和「名字（ref）」两样东西**；branch 和 tag 都是名字（ref），commit 才是内容。
2. **分支会自己走，标签不会** —— tag 是钉死的书签，best practice 是只建一次、禁止 force push。
3. **Git 没有内建的 tag 排序**；`git tag` 默认字典序，`v1.9.0` 会排在 `v1.10.0` 后面。取「最新」必须显式 `--sort=-v:refname` 或 `--sort=-creatordate`。
4. **`git push` 不带 tag**；tag 必须显式 push 才到远端。
5. **CI/CD 是事件驱动的**：它响应「某个 ref 被 push」，而不是「扫描仓库当前状态」。仓库里有几个 tag 本身不构成任何触发。
6. **「拉起最新 tag 自动 Build + Deploy」这句话里，通常 build 那半句成立、deploy 那半句不成立** —— 生产部署一般还有 environment/approval 门禁。
7. **tag 触发的流水线没有 PR 上下文**，review / CODEOWNERS 都在更早的分支阶段完成。
8. **部署记录要同时记 tag 名 + commit sha**：tag 给人看，sha 给机器用，且 sha 是唯一可复现的依据。
9. **回滚 = 重新部署旧 tag**，不是把 tag 挪走。

---

## 相关文档

- [How-to-understand-tree-id-and-commit-id.md](How-to-understand-tree-id-and-commit-id.md) —— blob / tree / commit id 的字节级结构，commit 为什么一改就全变
- [How-to-get-commitid.md](How-to-get-commitid.md) —— 实际流程里怎么拿到最新 commit id（gh CLI / REST API / GitLab）
- [How-to-understand-git-pull-rebase.md](How-to-understand-git-pull-rebase.md) —— rebase 为什么会换掉 commit id
- [How-to-understand-git-diff-a-b-prefix.md](How-to-understand-git-diff-a-b-prefix.md) —— diff 输出里那些 hash 到底是什么
- [codeowners-guide.md](codeowners-guide.md) —— 谁审、ruleset 门禁，和 tag 保护是同一套机制的两面
- [why-to-using-githubapps.md](why-to-using-githubapps.md) —— webhook / App 身份，CI 拿到的 push 事件从哪来
- [gh-user-guide.md](gh-user-guide.md) —— 用 gh CLI 查 run、看 tag、看 release
- [docs/git-sheet.md](docs/git-sheet.md) —— 命令速查（tag/branch 部分）
- [docs/git-flow.md](docs/git-flow.md) —— 分支模型与 release 分支 → tag 的位置
- [docs/git-ref-concept-table.md](docs/git-ref-concept-table.md) —— 本文的概念总表单独抽出的速查版
