# Rex

Rex（Superlogical 的 macOS 终端工作区）相关的笔记、自建脚本与插件。

> 本文件是**唯一入口**：目录结构 + 分类规范 + 全部文档/脚本索引。
> 2026-12-26 完成目录重构（原先 15 个文档平铺在根目录），迁移记录见文末。

## 一、目录结构

```
Rex/
├── README.md            # 本文件：总索引 + 规范
├── docs/                # 说明文档，按主题分三类
│   ├── markdown/        # ① Markdown 预览与 Pi 集成
│   ├── features/        # ② Rex 工作区能力
│   └── tools/           # ③ 外部终端工具
├── scripts/             # 可执行脚本（~/.local/bin 的软链都指向这里）
├── plugins/             # 要装进 ~/.config/rex/ 的 Rex 原生插件
│   ├── pi-usage/         #   pi 会话 token 实时面板（终端分屏）
│   └── rex-tree/
└── articles/            # 对外稿件 + 配图素材
```

## 二、分类规范

| 目录 | 放什么 | 不放什么 |
| --- | --- | --- |
| `docs/markdown/` | Markdown 的读/预览/渲染方案，含 Pi 侧集成与排障 | 与 Markdown 无关的终端工具 |
| `docs/features/` | **Rex 自身**的能力：目录树、分屏网格、图形协议 | 外部工具的使用手册 |
| `docs/tools/` | 同属终端工作流、但**不是 Rex 自带**的外部工具（Yazi 等） | Rex / Pi 集成 |
| `scripts/` | 可执行脚本（bash），自带定位逻辑、不写死本机路径 | 说明文档、素材 |
| `plugins/` | 要装进 `~/.config/rex/` 的 Rex 原生插件（Lua） | shell 脚本 |
| `articles/` | 对外发布的稿件、配图与发布包 | 说明性文档 |

判断归属的顺序：**是 Rex 自己的功能吗？** → `docs/features/`；**是 Pi / Markdown 相关吗？** → `docs/markdown/`；**是别的工具吗？** → `docs/tools/`。

## 三、命名与引用规范

1. **目录名**：小写 kebab-case，**不加数字前缀**（分类靠层级，不靠序号；顺序由本文件的索引表决定）。
2. **文档名**：`<主题>-<子主题>.md`；同一主题的文档用**相同前缀**成组，便于成组检索：
   - `Rex-Markdown-*` = Rex 的 Markdown / Pi 集成
   - `mdview-*` = `mdview` 命令本身
   - `Rex-*`（其余）= Rex 工作区功能
   - `Yazi-*` = Yazi 工具
3. **脚本名**：小写 kebab-case，一律放 `scripts/`，并 `chmod +x`。
4. **插件**：一个插件一个目录，目录内必须自带 `README.md`。
5. **引用写法**（移动文件不会失效的关键）：
   - Markdown 链接用**相对路径**：`[mdview](./scripts/mdview)`（本文件在 `Rex/` 根，docs/ 下的文档用 `../../scripts/mdview`）；
   - 正文/命令示例里提到脚本，用**仓库根相对路径**：`scripts/mdview-doctor`（从仓库根执行）；
   - 指向本目录总索引的链接用 `../../README.md`。
6. **移动文件后必做**：更新所有引用，并跑一次链接自查（见下）。

### 链接自查（改完目录跑一次）

```bash
# 从仓库根执行：列出所有解析不了的相对链接
python3 bin/check-relative-links.py macos/terminal/Rex
```

## 四、文档索引

### ① docs/markdown/ —— Markdown 预览与 Pi 集成

| 文档 | 说明 |
| --- | --- |
| [How-to-view-markdown.md](./docs/markdown/How-to-view-markdown.md) | 不开 Pi，直接在终端里读 / 预览 Markdown：glow、bat、fzf 实时预览，以及自建 `mdview`（Rex 右侧分屏渲染 + 目录浏览） |
| [mdview.md](./docs/markdown/mdview.md) | `mdview` 命令的技术说明：它是我写的胶水脚本，底层调用 Rex CLI + terminal-browser，附逐段执行流程、完整命令、安全模型、排错 |
| [mdview-setup-and-dependencies.md](./docs/markdown/mdview-setup-and-dependencies.md) | **换一台 macOS 跑通 `mdview` 要装什么**：必需/可选依赖清单、终端图形协议要求、`rex` CLI 的解析逻辑、完整安装步骤、验证清单与排错表 |
| [mdview-zoom-control.md](./docs/markdown/mdview-zoom-control.md) | `mdview` 打开 Markdown 的**默认放大率是多少、怎么改**：默认 100%（zoom factor 1.0）的源码级证据链、为什么正文大小跟终端字号走（`rem = basePx`）、快捷键 `cmd+=`/`-`/`0`、以及 terminal-browser 没有 zoom 配置项这回事 |
| [Rex-Markdown-for-pi.md](./docs/markdown/Rex-Markdown-for-pi.md) | 安装 Rex Markdown for Pi：Pi 里点击本地 Markdown 链接 → Rex 右侧分屏渲染预览。含完整安装步骤、路径适配、验证、故障排查与卸载；**第十五节**：Pi 升到 1.11.0 后链接不再可点的根因与补丁 |
| [Rex-Markdown-html-preview.md](./docs/markdown/Rex-Markdown-html-preview.md) | 让 Pi 消息里的 **HTML 链接也能在 Rex 里预览**（放宽 bridge 白名单 + bridge 加载 cache-buster）：根因、两处正则、Node ESM 缓存这个坑、验证清单与回滚 |
| [Rex-Markdown-tools-migration.md](./docs/markdown/Rex-Markdown-tools-migration.md) | 把运行时从 Pi 已废弃的 `~/.pi/tools/` 迁到 `~/.local/share/rex-markdown/`：两个症状的源码级根因、五个关键坑、执行流水与验证清单、回滚方法 |
| [Rex-Markdown-pi-upgrade-link-fix.md](./docs/markdown/Rex-Markdown-pi-upgrade-link-fix.md) | **Pi 升级后链接又不可点了**：诊断动作清单、**三层自动恢复**（`selfUpdateCommand` 升级钩子 + 扩展启动自检 + 手工入口）、老脚本两个 bug（备份被污染 / `--check` 误报）、可复现的验证方法、操作守则 |

### ② docs/features/ —— Rex 工作区能力

| 文档 | 说明 |
| --- | --- |
| [Rex-directory-tree.md](./docs/features/Rex-directory-tree.md) | **在 Rex 里预览目录结构**：Rex 没有内置文件树，用自建 `treeview` 脚本在右侧开分屏展示目录树，并**实时跟随源终端的 `cd`**；含安装、完整命令表、面板长什么样、`--close` 收面板、开分屏的原理（`session.new_split` + OSC7 cwd 上报）、故障排查，以及 **Rex 原生浮层树 rex-tree 插件** |
| [Rex-smart-splits.md](./docs/features/Rex-smart-splits.md) | **（当前已停用）** 用 **smart-splits.nvim v3 + smart-splits-backend-rex** 把 Neovim 的 window 和 Rex 的 pane 合成**同一张网格**：backend 原理、两端安装步骤（Neovim 插件 / `~/.config/rex/init.lua` 注册 action）、**§四 使用指南**（键位速查 / 行为矩阵 / 日常场景 / 命令行用法 / 可调旋钮 / FAQ）、checkhealth 验证、macOS Option→Alt 与键位被抢这两个坑、卸载回滚 |
| [Rex-custom-block.md](./docs/features/Rex-custom-block.md) | **Rex 的 block 机制与「custom block」**：澄清 Rex 里没有 "custom block" 这个功能项（真正的可扩展入口叫 **plugin**），讲清 block / block creator / plugin 三层概念、5 个内置 flavor、Lua 插件加载与管理命令，**并以 pi-usage token 面板为完整实例**（`session.new_split` + `layout.block` + label 找回面板 + ratio 语义 + 验证与坑位清单） |
| [Rex-block-new-exploration.md](./docs/features/Rex-block-new-exploration.md) | **「造 block」全景**：`rex block new` 到底能做什么。① 先澄清 **pi-usage 不是用 `rex block new` 做的**（它是客户端 Lua 插件 + 复用内置 `com.superlogical.terminal.shell` flavor）；② **四层地图**（Lua `new_split` / API `session.new_block` / 服务端 block plugin / 纯 Lua `rex.tui` 自定义块）与各自需要的 Rex 版本；③ **本机 1.0.1 实测**：`rex block new` 未实现，但 API 全流程（`new_block` → `move_block` → `format` → `close`）跑通，附 `anchor_block_id`、`options.shell="none"` 不生效等坑；④ **能做的新功能清单**（面板工厂 / 事件驱动面板 / 窗格编排 / 块内文件下载 / dev server 端口转发 / 自定义 flavor 设计）与三步落地路线 |
| [Rex-Kitty-Graphics.md](./docs/features/Rex-Kitty-Graphics.md) | 用 Kitty 图形协议往 Rex 窗格里画图：Rex 支不支持图形协议的验证过程、协议要点、安装步骤、用法（消音词卡 / 任意 PNG）、故障排查 |

### ③ docs/tools/ —— 外部终端工具

| 文档 | 说明 |
| --- | --- |
| [Yazi-terminal-file-manager.md](./docs/tools/Yazi-terminal-file-manager.md) | **Yazi 终端文件管理器**（Rust，三栏：父目录 / 当前目录 / 预览，不是目录树）：和 treeview / rex-tree 的分工、本机依赖实测（可选依赖已补齐，zoxide 需 init 积累历史）、`y` shell wrapper、必会键位、三个日常场景、配置与排错 |

### ④ plugins/ —— Rex 原生插件

| 文档 | 说明 |
| --- | --- |
| [plugins/pi-usage/README.md](./plugins/pi-usage/README.md) | **pi 会话 token 实时面板**（自写 Lua + Python）：`<C-Alt-U>` 在当前窗格右侧开一个小分屏，实时显示**你正在用的那个 pi 会话**的 context / paid / cache read / total sent / 估算花费（会话按 cwd 匹配，不会串台），外加 **MiniMax general 配额余量**（5h 窗口余量 + weekly 余量与重置倒计时，后台线程拉取，不阻塞面板刷新）；**焦点切到面板后按 `q` / `Ctrl+Q` / `Esc` 直接关掉面板**（同 mdview 预览窗格的手感）。含安装、快捷键与 `rex do` 命令、字段含义、**原理**（`session.new_split` + session jsonl 解析 + `options.exit` 语义 + `Ctrl+Q` 与 XOFF 流控的坑）、可调旋钮、故障排查 |
| [plugins/pi-usage/DEVELOPMENT.md](./plugins/pi-usage/DEVELOPMENT.md) | **pi-usage 插件的开发与调试文档**：架构图、Lua↔Python 数据流、旋钮表、用到的 Rex API 清单、**不开 GUI 的自动化验证手段**（`rex api call` 直接读/写面板 pty 注入按键）、已知坑位表（termios 标志位下标、`Ctrl+Q` 与 XOFF、配额 unavailable / boost 系数）、配额拉取链路（HTTP → mmx CLI 兜底）、扩展指南与回归清单 |
| [plugins/rex-tree/README.md](./plugins/rex-tree/README.md) | **Rex 原生浮层目录树插件**（自写 Lua）：`Ctrl+Space` 浮出可交互文件树，方向键移动 / `Enter` 展开折叠或打开文件 / 直接打字过滤 / `Ctrl+D` 把选中目录 cd 回原窗格。含安装、**完整键位表**（照抄 keymap 实测）、**§2.1-2.2 命令行怎么执行/怎么看效果**（`rex do` + `rex capture`，可脚本化）、可调旋钮、原理与排错 |

### ⑤ articles/ —— 对外稿件与素材

| 文档 | 说明 |
| --- | --- |
| [articles/Yazi-wechat-article.md](./articles/Yazi-wechat-article.md) | 基于上篇改写的**微信公众号初稿**《我把 Finder 搬进了终端：Yazi 初体验》：含备选标题、摘要、阅读原文链接；封面（1800×766 + 方形）、2 张正文示意图（已插入正文）、绘图脚本与发布包在 [articles/yazi-wechat/](./articles/yazi-wechat/)，未发布 |

## 五、脚本

| 文件 | 说明 |
| --- | --- |
| [scripts/mdview](./scripts/mdview) | 终端里看 Markdown 的胶水脚本（`~/.local/bin/mdview` 是它的软链） |
| [scripts/mdview-doctor](./scripts/mdview-doctor) | 依赖自检脚本：一条命令核对本机能否跑通 `mdview` |
| [scripts/treeview](./scripts/treeview) | 在 Rex 右侧开分屏预览目录树，**实时跟随源终端的 `cd`**（`~/.local/bin/treeview` 是它的软链），详见 [目录树文档](./docs/features/Rex-directory-tree.md) |
| [scripts/fix-pi-tools.sh](./scripts/fix-pi-tools.sh) | 把 Rex Markdown 运行时从 Pi 已废弃的 `~/.pi/tools/` 迁到 `~/.local/share/rex-markdown/`：幂等，支持 `--dry-run`，详见 [迁移文档](./docs/markdown/Rex-Markdown-tools-migration.md) |
| [scripts/patch-pi-link-scheme.sh](./scripts/patch-pi-link-scheme.sh) | 给 **Pi 1.11+** 打补丁：把 `rex-md:` 加进 Markdown 链接的 scheme 白名单，恢复 Rex 分屏预览。幂等；支持 `--check`（0=已打 / 1=未打 / 2=不认识）。升级 Pi 后重跑 + 重启 Pi，详见 [第十五节](./docs/markdown/Rex-Markdown-for-pi.md) 与 [自动修复方案](./docs/markdown/Rex-Markdown-pi-upgrade-link-fix.md) |
| [scripts/pi-selfupdate.sh](./scripts/pi-selfupdate.sh) | `pi update` 的包装脚本：先按 pi 默认方式装新版本，再重打 scheme 补丁。由 `~/.pi/agent/settings.json` 的 `selfUpdateCommand` 调用，详见 [自动修复方案](./docs/markdown/Rex-Markdown-pi-upgrade-link-fix.md) |

## 六、快速开始

```bash
# 1) 自检：缺什么一目了然（从仓库根执行）
scripts/mdview-doctor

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

# 4) 看当前 pi 会话的 token 用量（Rex 右侧实时面板）
<Ctrl-Alt-U>              # 开 / 关 token 面板（也可以 rex do pi_usage_panel）
pi-usage                  # 在终端里直接打印一次当前会话的用量
```

## 七、迁移记录（2026-12-26 目录重构）

原先所有文档/脚本平铺在本目录根下，现按「文档 / 脚本 / 插件 / 稿件」四类归位。
**旧路径 → 新路径**（本机软链与仓库内引用均已同步）：

| 旧路径 | 新路径 |
| --- | --- |
| `How-to-view-markdown.md` | `docs/markdown/How-to-view-markdown.md` |
| `mdview.md` | `docs/markdown/mdview.md` |
| `mdview-setup-and-dependencies.md` | `docs/markdown/mdview-setup-and-dependencies.md` |
| `mdview-zoom-control.md` | `docs/markdown/mdview-zoom-control.md` |
| `Rex-Markdown-for-pi.md` | `docs/markdown/Rex-Markdown-for-pi.md` |
| `Rex-Markdown-html-preview.md` | `docs/markdown/Rex-Markdown-html-preview.md` |
| `Rex-Markdown-tools-migration.md` | `docs/markdown/Rex-Markdown-tools-migration.md` |
| `Rex-Markdown-pi-upgrade-link-fix.md` | `docs/markdown/Rex-Markdown-pi-upgrade-link-fix.md` |
| `Rex-directory-tree.md` | `docs/features/Rex-directory-tree.md` |
| `Rex-smart-splits.md` | `docs/features/Rex-smart-splits.md` |
| `Rex-Kitty-Graphics.md` | `docs/features/Rex-Kitty-Graphics.md` |
| `Yazi-terminal-file-manager.md` | `docs/tools/Yazi-terminal-file-manager.md` |
| `Yazi-wechat-article.md` | `articles/Yazi-wechat-article.md` |
| `yazi-wechat/` | `articles/yazi-wechat/` |
| `mdview` / `mdview-doctor` / `treeview` | `scripts/` 下同名文件 |
| `fix-pi-tools.sh` / `patch-pi-link-scheme.sh` / `pi-selfupdate.sh` | `scripts/` 下同名文件 |
| `rex-tree/` | `plugins/rex-tree/` |
| `mdview.bak-20261127` | 已删除（陈旧备份） |

本机软链（`~/.local/bin/mdview`、`~/.local/bin/treeview`）已指向新位置。
