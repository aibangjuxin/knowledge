# Git ref / tag / branch / commit 概念速查表

> 配套主文档：[../How-to-understand-git-tag-branch-and-cicd-trigger.md](../How-to-understand-git-tag-branch-and-cicd-trigger.md)
> 这一页只放表，**想看推导和反例请看主文档**。

---

## 1. 两层世界观：对象 vs 引用

| 层 | 成员 | 可变性 | 存储位置 |
| --- | --- | --- | --- |
| **对象 Object（内容）** | blob / tree / commit / tag object | **不可变**，改内容 = 新对象 + 新 hash | `.git/objects/` |
| **引用 Ref（名字）** | branch / tag / remote-tracking / HEAD / notes / stash | **可变**，force push / -f 都能改 | `.git/refs/`、`.git/packed-refs`、`.git/HEAD` |

**branch 与 tag 是同一层的东西**，只是命名空间与语义约定不同。

---

## 2. ref 命名空间总表

| 完整 ref 名 | 常用简称 | 指向 | 谁会更新它 | `git push` 会同步吗 |
| --- | --- | --- | --- | --- |
| `refs/heads/<name>` | `main` | commit | commit / merge / rebase | ✅ |
| `refs/tags/<name>` | `v1.0.0` | commit 或 tag object | `git tag` / `git tag -f` | ❌ 需显式推 |
| `refs/remotes/<remote>/<name>` | `origin/main` | commit | `git fetch` | ❌ 本地概念 |
| `HEAD` | — | 当前分支（或 detached 时的 commit） | `git switch` / `git checkout` | ❌ |
| `ORIG_HEAD` | — | 上一次 HEAD 位置 | merge / rebase / reset 前 | ❌ |
| `FETCH_HEAD` | — | 最近一次 fetch 到的对象 | `git fetch` | ❌ |
| `MERGE_HEAD` | — | 合并中的对方 commit | `git merge` | ❌ |
| `refs/notes/<ns>` | — | 任意对象（git notes） | `git notes` | 可选 |
| `refs/stash` | `stash@{0}` | commit（工作区快照） | `git stash` | ❌ |
| `refs/pull/<n>/head`（GitHub） | — | PR 的 head commit | 平台 | ❌ 平台内部 |

---

## 3. commit / branch / tag 对照表

| 维度 | commit | branch | tag |
| --- | --- | --- | --- |
| 类别 | 对象 | 引用 | 引用 |
| 名字形式 | 40 位十六进制 SHA | `refs/heads/*` | `refs/tags/*` |
| 自己会动吗 | 不会 | **会** | 不会 |
| 有排序吗 | 无 | 无 | **无**（需 `--sort`） |
| 可 force push | 否 | 是 | 是（应禁止） |
| 可删（远端） | 否 | ✅ | ✅ |
| CI 对应 | run 的 `sha` | branch/PR pipeline | tag/release pipeline |
| 有 PR 上下文 | — | ✅ | ❌ |
| 典型用途 | 快照 | 开发线 | 发布版本 |

---

## 4. 两种 tag

| | 轻量 lightweight | 附注 annotated |
| --- | --- | --- |
| 有 tag 对象 | ❌ | ✅ |
| `git cat-file -t <tag>` | `commit` | `tag` |
| 带说明 / tagger / 时间 | ❌ | ✅ |
| 可 GPG 签名 | ❌ | ✅ |
| `git show <tag>` | 直接显示 commit | 先显示 tag 信息 |
| 建议 | 个人临时标记 | **发布一律用这个** |

---

## 5. 「最新 tag」的四种算法

| 意图 | 命令 |
| --- | --- |
| semver（发版推荐） | `git tag --sort=-v:refname \| head -1` |
| 创建时间 | `git tag --sort=-creatordate \| head -1` |
| 拓扑最近 | `git describe --tags --abbrev=0` |
| 平台 latest release | GitHub Release 的 *Latest* 标记（**手动**） |

> ⚠️ `git tag` 默认**字典序**：`v1.9.0` 排在 `v1.10.0` 后面。别用 `git tag | tail -1` 取最新。

---

## 6. ref 相关命令速查

| 目的 | 命令 |
| --- | --- |
| 列出所有 ref | `git show-ref` / `git for-each-ref refs/tags` |
| 看某个 ref 指向什么 | `git rev-parse refs/tags/v1.0.0` |
| peel 到 commit | `git rev-parse v1.0.0^{commit}` |
| 当前 HEAD 是哪个分支 | `git symbolic-ref --short HEAD` |
| 分支 + upstream | `git branch -vv` |
| 看 tag 是轻量还是附注 | `git cat-file -t v1.0.0` |
| 看 tag 对象内容 | `git cat-file -p v1.0.0` |
| 找最近可达 tag | `git describe --tags --abbrev=0` |
| ref 移动历史 | `git reflog` / `git reflog show main` |
| 找回被删分支 | `git branch recover-from-reflog` |
| 远端有哪些 tag | `git ls-remote --tags origin` |
| 推 tag | `git push origin v1.0.0`（`--tags` / `--follow-tags`） |
| 拉 tag | `git fetch --tags` |

---

## 7. CI/CD 触发器速查

| 平台 | 「按 tag 触发」写法 | 关键上下文变量 |
| --- | --- | --- |
| GitHub Actions | `on: push: tags: ['v*']` | `github.ref` / `github.ref_name` / `github.sha` |
| GitLab CI | `rules: - if: $CI_COMMIT_TAG` | `CI_COMMIT_TAG` / `CI_COMMIT_SHA` / `CI_COMMIT_REF` |
| Jenkins（Git plugin） | 勾 *Build when a change is pushed*，规格 `refs/tags/.*` | `GIT_COMMIT` / `GIT_TAG` |
| Argo CD | 镜像 tag / helm values + image-updater | — |

### 术语对照

| 中文 | 英文 | 一句话 |
| --- | --- | --- |
| 触发器 | trigger | 什么事件起这条流水线（push / PR / 手动 / 定时 / release） |
| 过滤器 | filter | 事件发生时什么 ref、什么名字才算数（branches / tags / paths / types） |
| 规则 | rule | 一组条件 + 动作 |
| 流水线 | pipeline / workflow | 一串 job 的编排 |
| 构建 | build / run | 一次 job 的实际执行记录 |
| 制品 | artifact | build 产物，**必须与 commit sha 绑定** |
| 环境 | environment | 部署目标 + 保护规则 + 审批 |
| 晋级 | promotion | 同一制品从 staging 升 prod，**不重新构建** |
| 幂等 | idempotency | 同一 tag/commit 重复跑产物不变 |
| 门禁 | gate | 审批 / 变更窗口 / 检查通过才允许部署 |

---

## 8. 高频混淆速查

| 现象 | 真相 |
| --- | --- |
| `git tag` 之后流水线没反应 | `git push` **默认不推 tag** |
| `main` 和 `origin/main` 一样吗 | 一样只在你刚 fetch 过；前者本地可动，后者是远端快照 |
| 镜像 `latest` = 最新版本？ | 不等于，只是「最后一次 push 覆盖上去」的可变别名 |
| tag push = 自动上生产？ | build 通常自动，deploy 多数要过 environment / approval |
| commit id 变了 = 代码变了 | rebase / amend / 改 message 都会改 id，代码可能一模一样 |
| tag 能改吗 | 能（`-f` + force push），靠 protected tag / ruleset 约束 |
| CI 会挑「最新」tag 吗 | 不会，CI 是事件驱动，构建的是**被推的那个** tag |

---

## 9. 排查 tag 流水线不触发的 12 步

1. `git ls-remote --tags origin` —— 远端有吗
2. tag 名匹配规则吗（`v*` / 正则）
3. `on:` 里 tags filter 被覆盖了吗
4. push 身份有写权限吗
5. 平台收到事件了吗
6. 「取最新」排序对吗（semver vs 字典序）
7. CI 里 `--depth=1` 浅克隆要加 `fetch-depth: 0` 才能看到 tag
8. 被 environment / approval 挡住？
9. 命中了 `paths` 过滤？
10. 被 `concurrency` 取消？
11. 被 ruleset / branch protection 拦？
12. `if:` 上下文变量用对了吗
