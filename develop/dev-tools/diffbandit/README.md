# diffbandit 使用手册

**Date:** 2027-01-01
**Source:** https://github.com/CoreyKaylor/diffbandit · https://github.com/CoreyKaylor/diffbandit.nvim
**Status:** ✅ 本机已安装（macOS 27.3 / arm64）：TUI `diffbandit 0.3.0` + Neovim 插件 `diffbandit.nvim`（原生 FFI 核心 v0.3.0）

> 这份是**怎么用**的操作手册。概念模型（IntelliJ 式连线）、与 delta 的区别、0.3.0 的已知限制，
> 见同级笔记 [../diffbandit.md](../diffbandit.md)。

## 30 秒上手

```bash
# 1) 仓库根目录，直接看当前工作区改动 + 提交面板
diffbandit

# 2) 比较两个分支（左侧 = BASE，右侧 = 目标）
diffbandit compare main

# 3) 看某个提交
diffbandit show HEAD

# 4) 当 pager 用（管道进来的 unified diff）
git diff | diffbandit pager
```

终端里 `?` 随时看按键帮助，`q` 退出。

## 命令速查

### TUI 子命令（实测 `diffbandit --help`，v0.3.0）

| 命令 | 作用 |
|---|---|
| `diffbandit` | 工作区改动 + 提交面板（默认视图） |
| `diffbandit --staged` / `--cached` | 只看已暂存的改动 |
| `diffbandit compare [BASE]` | 当前分支 vs BASE（`--direct` 换对齐方式） |
| `diffbandit show <REV>` | 看某个提交 |
| `diffbandit log` | 提交历史面板 |
| `diffbandit <A>..<B>` / `<A>...<B>` | 两点 / 三点比较 |
| `diffbandit diff <LEFT> <RIGHT>` | 比较两个文件或目录 |
| `diffbandit folder <L> <R>` | 递归目录对比 |
| `diffbandit edit <L> <R>` | 可编辑 diff（适合 `jj split` / `jj squash -i`） |
| `diffbandit merge <FILE>` | 打开合并视图 |
| `diffbandit merge <B> <L> <R> [OUT]` | 三路合并（简单冲突可自动解决） |
| `diffbandit reflog` | Git reflog 时光机 |
| `diffbandit ops` | jj op-log 时光机 |
| `diffbandit pr [NUMBER]` | GitHub PR 评审（需要 `gh` 已登录） |
| `diffbandit pager` | 当 pager 用（读 stdin） |
| `diffbandit ext-diff` | 当 `GIT_EXTERNAL_DIFF` 用 |

### 常用选项

```
--renderer auto|kitty|cells   渲染器（auto 自动探测终端能力）
--cells                        强制 Unicode / Powerline 字符渲染
--kitty                        强制 Kitty Graphics 渲染
--cell-wedges                  单元模式下用楔形字符画连线
--p3 / --srgb                  macOS 色彩空间（Display P3 / sRGB）
--cell-px WxH                  单元模式下每格像素尺寸
--fold / --fold-context N      折叠未改动的大块内容
-b / --ignore-whitespace       忽略空白差异
```

### Neovim 命令（`diffbandit.nvim`）

```
:DiffBandit diff                当前 buffer vs 工作区
:DiffBandit buffers             两个 buffer 对比
:DiffBandit from-diff           选一段 diff 文本直接进视图
:DiffBandit orig <file>         对比原始文件
:DiffBandit folder              目录对比
:DiffBandit git                 Git 工作区视图
:DiffBandit current             当前提交
:DiffBandit commit              某次提交
:DiffBandit log / branches / stashes / reflog
:DiffBandit rebase / ops        可视化 rebase / jj op-log
:DiffBandit pr                  PR 评审
:DiffBandit structured          结构化数据（JSON/TOML/YAML/CSV）对比
:DiffBandit move                代码块移动检测视图
:DiffBandit native install      安装与插件匹配的原生核心
:DiffBandit help
```

TUI 里按 `E` → 交回 Neovim 继续编辑同一会话。

## 典型工作流

### 1. 评审未提交的改动

```bash
diffbandit              # 默认视图：左侧工作区、右侧文件
# 视图内：j/k 移动，]c/[c 跳 hunk，]f/[f 跳文件
#         Space 暂存该 hunk / 该文件，>> 应用左侧 hunk
#         cc 打开提交弹窗，gf 用 $EDITOR 打开
#         gzp 面板 / gzk 渲染器 / gzf 折叠
```

### 2. 比较两个分支

```bash
diffbandit compare main        # 当前分支 vs main
diffbandit main...feature/x    # 三点比较（含共同祖先）
```

### 3. 解决合并冲突

```bash
git merge feature/x
diffbandit merge path/to/file  # 三路合并视图，简单冲突自动解决
# 或走 git mergetool（见下方集成）
```

### 4. PR 评审并把意见交给 coding agent

```bash
gh auth login                 # 前提
diffbandit pr 42               # 打开 PR 42 的评审视图
# 评审意见可导出成 Markdown / JSON，直接喂给 coding agent
```

### 5. 目录级对比

```bash
diffbandit folder ~/proj-a ~/proj-b
diffbandit edit ~/proj-a/x.md ~/proj-b/x.md   # 可编辑版本
```

### 6. 图片对比

在图片对比视图里：`1` 并排、`2` 滑动卷帘、`3` 洋葱皮与闪烁、`4` 感知像素差异（带边框标注）、
`5` `|A − B|` 差值；`x` 在原始 SVG XML / 十六进制之间切换。

## 键位速查（TUI）

```
j / k            上下移动
]c / [c          下一个 / 上一个 hunk
]f / [f          下一个 / 上一个文件
Space            按 hunk 或文件暂存
>>               应用左侧 hunk
gzp / gzk / gzf  面板 / 渲染器 / 折叠
cc               提交弹窗
gf               用 $EDITOR 打开当前文件
E                交回 diffbandit.nvim
R                刷新
?                帮助
q                退出

工作区视图：1 Files / 2 Log / 3 Branches / 4 Stash / O Reflog
```

## 渲染模式：什么时候有连线

| 模式 | 条件 | 效果 |
|---|---|---|
| `kitty` | 终端支持 Kitty Graphics Protocol（Ghostty / Kitty / Rex / libghostty）；tmux 需 3.3+ 且 `set -g allow-passthrough on` | 抗锯齿贝塞尔连线、两侧滚动锁定、像素级缩略图、提交与分支分叉图、Display P3 色彩转换 |
| `cells` | 普通终端自动回退，或显式 `--cells` / `gzk` | Unicode / Powerline 字符连线，功能不缺失，只是没有像素级曲线 |

临时切渲染器：`gzk` 循环切换；或 `export DIFFBANDIT_CONNECTOR_RENDERER=cells`。

## 配置

环境变量：

```
DIFFBANDIT_CONNECTOR_RENDERER=auto|kitty|cells
DIFFBANDIT_CELL_WEDGES=1
DIFFBANDIT_THEME=<name|path>       # dark/light/terminal/nvim/tokyo-night/nord/dracula/...
DIFFBANDIT_TRANSPARENT=1
DIFFBANDIT_CONFIG=/path/to/config.toml
DIFFBANDIT_VCS=auto|git|jj|hg
```

配置文件 `~/.config/diffbandit/config.toml`，优先级：CLI > 环境变量 > config.toml > 默认值。

> ⚠️ v0.3.0 的二进制**不支持** `--theme` / `--transparent` / `--list-themes`（报 `unknown option`），
> 主题与透明背景只能走环境变量或 config.toml。

## 集成到现有工具链

### Lazygit（需 v0.64+）

```yaml
# ~/.config/lazygit/config.yml
git:
  diffRenderers:
    - type: stdinFilter
      name: diffbandit
      colorArg: never
      command: diffbandit pager --{{colorScheme}} --width={{width}}
    - type: extDiff
      name: diffbandit ext-diff
      command: diffbandit ext-diff --{{colorScheme}} --width={{width}} --context={{diffContext}}
```

### Git mergetool / difftool

```bash
git config --global mergetool.diffbandit.cmd 'diffbandit merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
git config --global mergetool.diffbandit.trustExitCode true
git config --global difftool.diffbandit.cmd 'diffbandit diff "$LOCAL" "$REMOTE"'
```

### Jujutsu

```toml
# ~/.config/jj/config.toml
[merge-tools.diffbandit]
program = "diffbandit"
diff-args = ["--color=always"]
[ui]
merge-editor = "diffbandit"
```

### git 子命令

brew 安装不含 `git diffbandit` shim，需要就自己软链：

```bash
ln -s "$(command -v diffbandit)" /opt/homebrew/bin/git-diffbandit
```

## 和 delta 的分工

| | delta | diffbandit |
|---|---|---|
| 定位 | CLI 语法高亮 pager，看 `git diff` / `git log` | 交互式对比 / 合并 / 评审工作台，顺带兼职 pager |
| 交互 | 几乎无 | 暂存 hunk、可视化 rebase、三路合并、reflog、PR 评审 |
| 建议 | 继续当 `core.pager` | 挂在需要交互的场景（lazygit / mergetool / Neovim） |

## 故障排查

| 现象 | 原因 / 处理 |
|---|---|
| `Device not configured (os error 6)` | 当前没有 TTY（无 `/dev/tty`），脚本/CI 里跑属正常 |
| 看不到曲线连线 | 终端不支持 Kitty Graphics → 用 `--cells`；或检查 tmux `allow-passthrough on` |
| `unknown option: --theme` | v0.3.0 不支持该参数，改用 `DIFFBANDIT_THEME` 环境变量 |
| Neovim 里没走原生核心 | 查 `require("diffbandit.native")` 是否报错；库应在 `<plugin>/lib/libdiffbandit_ffi.dylib`；或 `DIFFBANDIT_FFI_LIB` 指定 |
| `:DiffBandit` 命令不存在 | lazy spec 必须 `return { ... }`；执行 `Lazy! sync diffbandit.nvim` |
| `completions bash` 进 TUI | v0.3.0 未实现补全子命令；brew 也不装补全 |
| 机器没装 jj / hg | 对应子命令不可用；本机目前只有 git + gh + delta + lazygit |

## 相关文档

- [../../diffbandit.md](../../diffbandit.md) — 概念模型、渲染层、与 delta 的区别、已知限制
- https://github.com/CoreyKaylor/diffbandit
- https://github.com/CoreyKaylor/diffbandit.nvim
