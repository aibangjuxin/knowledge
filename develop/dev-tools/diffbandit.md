# diffbandit — IntelliJ 风格的终端 Diff / Git 工作台

**Date:** 2027-01-01
**Source:** https://github.com/CoreyKaylor/diffbandit (Apache-2.0, 206★) · https://github.com/CoreyKaylor/diffbandit.nvim
**Tagline:** "把 IntelliJ IDEA 的 diff 管线搬进终端：左右两侧保留原始行号与形状，中间一条连接槽用曲线把增/删/改连起来。"
**Status:** ✅ 本机已安装（macOS 27.3 / arm64）：TUI `diffbandit 0.3.0`（Homebrew）+ Neovim 插件 `diffbandit.nvim`（含原生 FFI 核心 v0.3.0）

## 一句话

`diffbandit` 不是普通的 diff pager，而是把 **对比 / 合并 / 评审** 做成一个可交互的终端工作台：
原生 Rust TUI（独立二进制）负责渲染与 Git/jj/hg 操作，Neovim 插件 `diffbandit.nvim` 通过 **FFI 复用同一套核心**，
所以在 TUI 里按 `E` 可以把当前会话交回 Neovim 继续编辑。

## 核心模型（与 IntelliJ 一致）

```
┌────────── 左（原文行号 / 形状）──────────┬── 连接槽 ──┬────────── 右（新文行号 / 形状）──────────┐
│ 上下文行（保留原行号、保留缩进 / 空行形状）            │  ╭─╮     │ 上下文行                                │
│ 删除行 ────────────────────────────────┼─╯  ╰──────┼─▶ 新增行（紫色交叉连线 = 代码块移动）        │
└──────────────────────────────────────────┴────────────┴─────────────────────────────────────────┘
```

- 双向 Myers LCS + 空白无关对齐 + 边界滑动 + 行内词级切分（纯 Rust 移植自 IntelliJ 引擎）
- **代码块移动检测**：函数挪位置（甚至挪完顺手改几行）用紫色交叉连线标出，并突出行内字词改动，
  避免满屏"删了又加"的噪音
- **结构化数据 diff**：`Cargo.lock` / `package-lock.json` / `pnpm-lock.yaml` / `yarn.lock` /
  `uv.lock` / `poetry.lock` / `go.sum` 整理成依赖变更视图；JSON / TOML / YAML / CSV 规范化对比，
  按 `x` 切回原文
- **图片对比**：终端内直接比图，5 种模式 —— 并排(1) / 滑动卷帘(2) / 洋葱皮与闪烁(3) /
  感知像素差异带边框标注(4) / `|A − B|` 差值(5)，按 `x` 切回原始 SVG XML 或十六进制

## 渲染层：Kitty Graphics vs 单元格回退

| 模式 | 触发条件 | 效果 |
|---|---|---|
| `kitty` | 终端支持 Kitty Graphics Protocol（Ghostty / Kitty / Rex / libghostty）；tmux 需 3.3+ 且 `set -g allow-passthrough on` | 抗锯齿三次贝塞尔曲线连线（三路合并带双侧连线）、两侧滚动锁定、像素级全局概览缩略图、贝塞尔提交与分支分叉图、macOS Display P3 色彩转换（`--p3` / `--srgb` 手动切换） |
| `cells` | 普通终端自动回退，或显式 `--cells` / `gzk` | Unicode / Powerline 字符渲染，功能不缺失，只是没有像素级曲线 |

本机终端是 **Rex**（支持 Kitty Graphics），理论上走 kitty 渲染；
但无头 shell 里没有 `KITTY_WINDOW_ID` / `GHOSTTY_RESOURCES_DIR`，需要人工在真实终端里确认一次。

## 与 delta 的区别（作者原话要点）

| | delta | diffbandit |
|---|---|---|
| 定位 | 专注 CLI **语法高亮 pager**，看 `git diff` / `git log` 很轻快 | 偏**交互式对比 / 合并 / 评审工作台**，顺手兼职 pager |
| 交互 | 几乎无交互，只管渲染 | 按 hunk 暂存、可视化 rebase、三路合并、reflog 时光机、PR 评审导出 |
| 适合 | 日常刷 diff、想要好看的颜色 | 做代码评审、冲突解决、多分支比较 |

两者可以共存：delta 继续当 `core.pager`，diffbandit 挂在需要交互的场景（lazygit / mergetool / neovim）。

## 本机安装

### 1. TUI 二进制（Homebrew）

```bash
brew install coreykaylor/tap/diffbandit
# 结果：coreykaylor/tap/diffbandit 0.3.0 (8 files, 3.6MB)
# 可执行文件：/opt/homebrew/bin/diffbandit -> /opt/homebrew/Cellar/diffbandit/0.3.0/bin/diffbandit
diffbandit --version   # -> diffbandit 0.3.0
```

Cellar 里附带 `include/diffbandit.h` 与 `lib/libdiffbandit_ffi.dylib`（供 Neovim FFI 复用）。
注意：**brew formula 不安装 shell 补全**（`completions bash/zsh/fish` 子命令在 0.3.0 里也没实现）。

### 2. Neovim 插件（lazy.nvim）

```lua
-- ~/.config/nvim/lua/plugins/diffbandit.lua
return {
  "CoreyKaylor/diffbandit.nvim",
  build = ":DiffBandit native install",      -- 下载与插件版本匹配的原生核心
  cmd = { "DiffBandit", "DiffBanditLaunch" },
  opts = {},
}
```

- lazy spec 文件必须 `return { ... }`（直接写裸 table 会报 `unexpected symbol near '{'`）
- `build` 步骤把 `libdiffbandit_ffi.dylib` 放到插件目录 `lib/` 下
  （本机：`~/.local/share/nvim/lazy/diffbandit.nvim/lib/`，`.version` = `v0.3.0`）
- 插件已验证可加载：`require("diffbandit.native")` 正常，`:DiffBandit` 命令存在

**原生库查找顺序**（`lua/diffbandit/native.lua`）：

1. `$DIFFBANDIT_FFI_LIB` 或 `vim.g.diffbandit_ffi_lib`
2. `<plugin_root>/lib/libdiffbandit_ffi.<ext>` ← 本机走这条
3. `stdpath("data")/diffbandit/lib/libdiffbandit_ffi.<ext>`
4. `<plugin_root>/target/release/...`
5. `<plugin_root>/../diffbandit/target/release/...`
6. 系统库路径 `diffbandit_ffi`

ABI 约束：`MIN_ABI_VERSION=2`、`ABI_VERSION=4`；版本不匹配会自动退回纯 Lua 实现。
强制纯 Lua：`DIFFBANDIT_NATIVE=0` 或 `vim.g.diffbandit_native=false`。

常用命令：`:DiffBandit diff|buffers|from-diff|orig|folder|git|current|commit|log|branches|stashes|reflog|rebase|ops|pr|help|structured|move|native install`

## 0.3.0 的 CLI（实测 `diffbandit --help`）

```
diffbandit [OPTIONS]                    # 工作区改动 + 提交面板
diffbandit --staged|--cached
diffbandit compare [--direct] [BASE]
diffbandit show <REV>
diffbandit log
diffbandit pr [NUMBER]                  # 需要 gh
diffbandit reflog
diffbandit ops                           # jj op-log
diffbandit <A>..<B> / <A>...<B>
diffbandit diff <LEFT> <RIGHT>
diffbandit folder <L> <R>
diffbandit edit <L> <R>
diffbandit merge <FILE>
diffbandit merge <B> <L> <R> [OUT]
diffbandit pager [OPTIONS]              # 当 pager 用
diffbandit ext-diff [OPTIONS]           # 当 GIT_EXTERNAL_DIFF 用

选项：--renderer auto|kitty|cells  --cells  --kitty  --cell-wedges
      --p3  --srgb  --cell-px WxH  --fold  --fold-context N  -b/--ignore-whitespace
```

### 常用键位

```
j/k            上下移动           ]c / [c      下一个 / 上一个 hunk
]f / [f        下一个 / 上一个文件  Space        按 hunk 或文件暂存
>>             应用左侧 hunk       gzp / gzk / gzf   面板 / 渲染器 / 折叠
cc             提交弹窗           gf            用 $EDITOR 打开
E              交回 diffbandit.nvim  R            刷新
?              帮助               q            退出
工作区视图：1 Files / 2 Log / 3 Branches / 4 Stash / O Reflog
```

## 环境变量与配置

- `DIFFBANDIT_CONNECTOR_RENDERER=auto|kitty|cells`
- `DIFFBANDIT_CELL_WEDGES=1`
- `DIFFBANDIT_THEME=<name|path>`（dark / light / terminal / nvim / catppuccin-latte / tokyo-night /
  gruvbox-dark / gruvbox-light / nord / rose-pine / kanagawa / dracula / one-dark）
- `DIFFBANDIT_TRANSPARENT=1`
- `DIFFBANDIT_CONFIG=/path/to/config.toml`
- `DIFFBANDIT_VCS=auto|git|jj|hg`
- 配置文件 `~/.config/diffbandit/config.toml`，优先级：CLI > 环境变量 > config.toml > 默认值

> ⚠️ 0.3.0 的二进制 **不支持** `--theme` / `--transparent` / `--list-themes` 这三个 CLI 参数
> （会报 `unknown option`），主题与透明背景目前只能走环境变量 / config.toml。

## 与现有工具链集成（可选，尚未写入本机配置）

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

上游 `install.sh --git-subcommand` 会生成 `git diffbandit`；brew 安装不含这个 shim，
需要的话自己软链一个 `git-diffbandit` 到 PATH。

## 已知限制 / 注意事项

1. **0.3.0 比 README(main) 落后**：README 里描述的 `--theme`、`--transparent`、`completions <shell>`
   在发布版里都不存在（`completions bash` 甚至会直接进 TUI）。
2. **无 TTY 环境会报错**：`Device not configured (os error 6)` 是因为没有 `/dev/tty`，属预期行为。
3. **作者自述**：原 Neovim 插件与现在的 Rust TUI，很大一部分实现由生成式 AI 写就 —— 当参考实现看，
   不要当权威工具链依赖。
4. tmux 内使用 kitty 渲染需要 `allow-passthrough on`（tmux 3.3+）。
5. 机器上 **jj / hg / tmux / kitty 都没装**，只有 git + gh + delta + lazygit。

## 待人工验证

- 在真实 Rex 终端里跑一次 `diffbandit`，确认走的是 kitty 渲染（贝塞尔连线 + 缩略图）而不是 cells 回退
- 试一次 `:DiffBandit` 与 TUI 之间的 `E` 交接
- 需要的话再写 Lazygit / git mergetool / jj 的实际配置（本笔记先只给片段）

## 参考

- https://github.com/CoreyKaylor/diffbandit
- https://github.com/CoreyKaylor/diffbandit.nvim
- Homebrew tap: `coreykaylor/tap/diffbandit`
