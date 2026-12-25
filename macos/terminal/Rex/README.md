# Rex

Rex（Superlogical 的 macOS 终端工作区）相关笔记。

| 文档 | 说明 |
| --- | --- |
| [Rex-Markdown-for-pi.md](./Rex-Markdown-for-pi.md) | 安装 Rex Markdown for Pi：Pi 里点击本地 Markdown 链接 → Rex 右侧分屏渲染预览。含完整安装步骤、路径适配、验证、故障排查与卸载；**第十五节**：Pi 升到 1.11.0 后链接不再可点的根因与补丁 |
| [Rex-Markdown-html-preview.md](./Rex-Markdown-html-preview.md) | 让 Pi 消息里的 **HTML 链接也能在 Rex 里预览**（放宽 bridge 白名单 + bridge 加载 cache-buster）：根因、两处正则、Node ESM 缓存这个坑、验证清单与回滚 |
| [Rex-Markdown-tools-migration.md](./Rex-Markdown-tools-migration.md) | 把运行时从 Pi 已废弃的 `~/.pi/tools/` 迁到 `~/.local/share/rex-markdown/`：两个症状的源码级根因、五个关键坑、执行流水与验证清单、回滚方法 |
| [How-to-view-markdown.md](./How-to-view-markdown.md) | 不开 Pi，直接在终端里读 / 预览 Markdown：glow、bat、fzf 实时预览，以及自建 `mdview`（Rex 右侧分屏渲染 + 目录浏览） |
| [mdview.md](./mdview.md) | `mdview` 命令的技术说明：它是我写的胶水脚本，底层调用 Rex CLI + terminal-browser，附逐段执行流程、完整命令、安全模型、排错 |
| [mdview-setup-and-dependencies.md](./mdview-setup-and-dependencies.md) | **换一台 macOS 跑通 `mdview` 要装什么**：必需/可选依赖清单、终端图形协议要求、`rex` CLI 的解析逻辑、完整安装步骤、验证清单与排错表 |
| [mdview-zoom-control.md](./mdview-zoom-control.md) | `mdview` 打开 Markdown 的**默认放大率是多少、怎么改**：默认 100%（zoom factor 1.0）的源码级证据链、为什么正文大小跟终端字号走（`rem = basePx`）、快捷键 `cmd+=`/`-`/`0`、以及 terminal-browser 没有 zoom 配置项这回事 |
| [Rex-smart-splits.md](./Rex-smart-splits.md) | **（当前已停用）** 用 **smart-splits.nvim v3 + smart-splits-backend-rex** 把 Neovim 的 window 和 Rex 的 pane 合成**同一张网格**：backend 原理、两端安装步骤（Neovim 插件 / `~/.config/rex/init.lua` 注册 action）、**§四 使用指南**（键位速查 / 行为矩阵 / 日常场景 / 命令行用法 / 可调旋钮 / FAQ）、checkhealth 验证、macOS Option→Alt 与键位被抢这两个坑、卸载回滚 |
| [Rex-directory-tree.md](./Rex-directory-tree.md) | **在 Rex 里预览目录结构**：Rex 没有内置文件树，用自建 `treeview` 脚本在右侧开分屏展示目录树，并**实时跟随源终端的 `cd`**；含安装、完整命令表、面板长什么样、`--close` 收面板、开分屏的原理（`session.new_split` + OSC7 cwd 上报）、故障排查，以及 **Rex 原生浮层树 rex-tree 插件** |
| [Yazi-terminal-file-manager.md](./Yazi-terminal-file-manager.md) | **Yazi 终端文件管理器**（Rust，三栏：父目录 / 当前目录 / 预览，不是目录树）：和 treeview / rex-tree 的分工、本机依赖实测（可选依赖已补齐，zoxide 需 init 积累历史）、`y` shell wrapper、必会键位、三个日常场景、配置与排错 |
| [Yazi-wechat-article.md](./Yazi-wechat-article.md) | 基于上篇改写的**微信公众号初稿**《我把 Finder 搬进了终端：Yazi 初体验》：含备选标题、摘要、阅读原文链接；封面（1800×766 + 方形）、2 张正文示意图（已插入正文）、绘图脚本与发布包在 [yazi-wechat/](./yazi-wechat/)，未发布 |
| [rex-tree/README.md](./rex-tree/README.md) | **Rex 原生浮层目录树插件**（自写 Lua）：`Ctrl+Space` 浮出可交互文件树，方向键移动 / `Enter` 展开折叠或打开文件 / 直接打字过滤 / `Ctrl+D` 把选中目录 cd 回原窗格。含安装、**完整键位表**（照抄 keymap 实测）、**§2.1-2.2 命令行怎么执行/怎么看效果**（`rex do` + `rex capture`，可脚本化）、可调旋钮、原理与排错 |
| [Rex-Kitty-Graphics.md](./Rex-Kitty-Graphics.md) | 用 Kitty 图形协议往 Rex 窗格里画图：Rex 支不支持图形协议的验证过程、协议要点、安装步骤、用法（消音词卡 / 任意 PNG）、故障排查 |

## 脚本

| 文件 | 说明 |
| --- | --- |
| [`mdview`](./mdview) | 终端里看 Markdown 的胶水脚本（`~/.local/bin/mdview` 是它的软链） |
| [`mdview-doctor`](./mdview-doctor) | 依赖自检脚本：一条命令核对本机能否跑通 `./mdview-doctor` |
| [`treeview`](./treeview) | 在 Rex 右侧开分屏预览目录树，**实时跟随源终端的 `cd`**（`~/.local/bin/treeview` 是它的软链），详见 [目录树文档](./Rex-directory-tree.md) |
| [`rex-tree/rex-tree.lua`](./rex-tree/rex-tree.lua) | Rex 原生浮层目录树插件（装进 `~/.config/rex/init.lua`），说明见 [rex-tree/README.md](./rex-tree/README.md) |
| [`fix-pi-tools.sh`](./fix-pi-tools.sh) | 把 Rex Markdown 运行时从 Pi 已废弃的 `~/.pi/tools/` 迁到 `~/.local/share/rex-markdown/`：幂等，支持 `--dry-run`，详见 [迁移文档](./Rex-Markdown-tools-migration.md) |
| [`patch-pi-link-scheme.sh`](./patch-pi-link-scheme.sh) | 给 **Pi 1.11+** 打补丁：把 `rex-md:` 加进 Markdown 链接的 scheme 白名单，恢复 Rex 分屏预览。幂等，升级 Pi 后重跑 + 重启 Pi，详见 [第十五节](./Rex-Markdown-for-pi.md) |

## 快速开始

```bash
# 1) 自检：缺什么一目了然
./mdview-doctor

# 2) 用
mdview FILE.md      # Rex 右侧开分屏预览（焦点留在当前 pane）
mdview DIR/         # fzf 浏览目录下所有 .md
mdview -c FILE.md   # 当前 pane 用 glow 排版渲染
mdview -l DIR/      # 只列出 .md 路径

# 3) 看目录结构（Rex 右侧开分屏）
treeview                 # 右侧分屏显示当前目录树，实时跟随 cd
treeview --left          # 面板开在左侧
treeview -l .            # 不开分屏，直接在当前 pane 打印一棵树
treeview --close         # 关掉本 session 的树面板
```
