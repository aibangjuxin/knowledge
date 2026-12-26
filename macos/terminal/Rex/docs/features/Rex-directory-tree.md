# Rex 里预览目录结构（treeview）

> 一句话：**在 Rex 终端里敲 `treeview`，右侧立刻开一个分屏面板，显示当前目录的彩色目录树，并且实时跟着你的 `cd` 走。**
>
> `treeview -l` 则是不开分屏、直接在当前 pane 打印一棵树。
>
> 脚本本体：[treeview](../../scripts/treeview)（bash，零依赖）· 软链：`~/.local/bin/treeview`

---

## 一、能力边界（先搞清楚哪些是现成的）

| 想要的东西 | Rex 自带？ | 本机现成工具？ | 结论 |
| --- | --- | --- | --- |
| 目录树（只读浏览结构） | ❌ 无内置树 | ✅ `tree` | `treeview` 直接能做 |
| 目录树**跟着 cd 走** | ❌ | ✅ OSC7 cwd 上报 + Rex API | `treeview` 面板（本文主角） |
| 交互式文件树（折叠/跳转/预览） | ❌ | ✅ nvim+neo-tree（已装）、yazi（2026-12-25 已装） | 浮层树见 §六 [rex-tree](../../plugins/rex-tree/README.md)；Yazi 是三栏文件管理器而非树，见 [Yazi-terminal-file-manager.md](../tools/Yazi-terminal-file-manager.md) |
| 模糊搜索文件 | ❌ | ✅ `fzf`（已装） | 自己写（`treeview -s` 未实现） |
| 浮层（非分屏）目录树 | ⚠️ 有 API：`session.new_layer` / `session.resize_layer` / `session.set_layer_state` | — | rex-tree 插件已实现 |
| 读目录内容的 API | ✅ `com.superlogical.terminal.list_dir`（block method） | — | 自建插件时用 |

Rex 客户端侧跟"文件"相关的动作只有这几个，都不是文件树：

- `pane.go_to_directory`（Go to Directory…）
- `pane.go_to`（Go to Anything…，按名字跳文件）
- `pane.insert_file`
- `client.quick_look`（预览单个文件）
- `client.setting.terminal.links.custom_schemes`（自定义 URL scheme 交给别的 App 打开）

---

## 二、安装

```bash
# 依赖：tree（画树）、rex（Rex 自带 CLI）
brew install tree

# 脚本本体在知识库里，做个软链就能用
ln -sf /Users/lex/git/knowledge/macos/terminal/Rex/treeview ~/.local/bin/treeview
treeview --help
```

- `rex` CLI 不在普通 PATH 里（Rex 放在
  `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/`），
  脚本内部按 `PATH → $REX_BIN_DIR → 绝对路径` 三级回退去找，不用手动 export。
- `tree` 也不一定在面板的 PATH 里（面板用 `shell:none` 启动，环境很干净），
  所以脚本里的 `tree_bin()` 会依次找 `PATH → /opt/homebrew/bin/tree → /usr/local/bin/tree → /usr/bin/tree`。
  实在没有 `tree`，会退化成 `find` 输出（没有树枝符号的平铺列表）。

---

## 三、用法

```bash
treeview [DIR]        # 右侧开分屏面板，实时跟随源终端的 cwd（最常用）
treeview --left       # 面板开在左侧
treeview --right      # 面板开在右侧（默认）
treeview -l [DIR]     # 不开分屏：直接在当前 pane 打印目录树
treeview --close      # 关掉本 session 的树面板
treeview --no-follow  # 面板固定在启动时的目录，不跟随 cd
treeview --level N    # 树的最大层级（默认 3）
treeview --ignore RE  # 覆盖忽略规则（tree -I 正则语法）
treeview --width N    # 面板宽度百分比（默认 30）
treeview --help
```

### 面板长什么样

```
▾ TREE  /Users/lex/git/knowledge/macos/terminal/Rex  00:02:57
├── bash
├── rex-tree
│   ├── README.md
│   └── rex-tree.lua
├── scripts/fix-pi-tools.sh
├── mdview
└── ...

[跟随源终端目录 · treeview --close 关面板]
```

- 第一行是**当前目录 + 时间戳**，每 2 秒刷新一次（`TREE_INTERVAL` 可调）。
- 目录是青色，文件是红色，执行文件加粗 —— 这是 `tree -C` 的默认配色。
- 面板是一个**只读展示区**（由一个专门跑 watcher 的终端承载），不是可交互的文件管理器：
  不能折叠、不能方向键移动。要交互式树用 §六 的 rex-tree 插件。

### 跟着 cd 走

面板每 2 秒问一次源终端"你在哪个目录"（读终端的 OSC7 cwd 上报），
所以你在左边敲 `cd ../..`，右边面板 2 秒内就换成新的树。
`--no-follow` 可以钉住启动时的目录不动。

> 小提示：macOS 上 `cd /tmp` 面板会显示 `/tmp`（脚本把系统的 `/private/tmp` 还原回 `/tmp`）。

### 关闭面板

```bash
treeview --close
```

或者直接用 Rex 自己的关闭分屏快捷键。面板的 block id 记在
`~/.cache/treeview/<session_id>.pane`，`--close` 按这个文件逐个 `block.close`。

### 环境变量

| 变量 | 默认 | 作用 |
| --- | --- | --- |
| `TREE_LEVEL` | `3` | 树的最大层级 |
| `TREE_WIDTH` | `30` | 面板宽度百分比（右侧 30%） |
| `TREE_HIDE` | 见下 | 覆盖忽略规则（`tree -I` 正则语法） |
| `TREE_INTERVAL` | `2` | 面板刷新间隔（秒） |

默认忽略：`.git|node_modules|.venv|__pycache__|.mypy_cache|.pytest_cache|dist|build|.next|target|.DS_Store|.cache`

---

## 四、原理（为什么能开分屏 + 怎么拿到 cwd）

1. `rex whoami --json` 拿到当前终端的 `session_id` 和 `block_id`
   （Rex 0.1.0-preview.25 起不再注入 `REX_SESSION`，仍注入 `REX_BLOCK`，所以只能走 whoami）。
2. 取当前目录：`rex api call block.method '{"method":"pwd"}'` → 终端回 OSC7 的 `file://host/path`，
   脚本用 python `urllib` 解析成路径；拿不到时退回 `list_dir`（`path:""`）返回的 `path` 字段。
3. 开分屏（**必须用 API，`rex run` 会另开窗口**）：

   ```bash
   rex api call session.new_split '{"session_id":"...","anchor_id":"<源 block>","direction":"horizontal",
     "side":"after","ratio":0.7,"focus":false,
     "layout":{"block":{"flavor":"com.superlogical.terminal.shell",
       "options":{"cwd":"<目录>","shell":"none",
                  "command":["/bin/bash","<treeview 路径>","--pane-watch","<sid>","<bid>","<fixed>"],
                  "env":{"TREE_LEVEL":"3","TREE_HIDE":"..."},
                  "path_prepend":["/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin"]},
                  "label":"TREE"}}}'
   ```

   - `shell:none` + `command` 直接跑 watcher：面板不跟 shell 抢输入，也就没有"命令打早了被吃掉"的竞态
     （早期版本先 `write` 命令再启动 watcher，zsh 还没起来，命令直接丢了）。
   - `path_prepend`：给面板的 PATH 前面塞上 homebrew，`tree` 才找得到（Rex 服务端 schema 里的字段）。
   - `focus:false`：焦点留在你原来的 pane。
   - `side:"after"` = 右侧，`"before"` = 左侧；`ratio` 是**源 pane** 的占比，面板宽度 = `1 - ratio`。
4. 面板里的 watcher 循环：拉源终端 cwd → `printf '\033[H\033[2J\033[H'` 清屏重绘 → `sleep 2`。

---

## 五、故障排查

| 症状 | 原因 / 解法 |
| --- | --- |
| `treeview: 不在 Rex 终端里跑（拿不到 session/block id）` | 在普通 Terminal.app 里跑的；换个 Rex pane 跑，或用 `treeview -l` |
| `treeview: 找不到 rex CLI` | Rex 版本变了路径；脚本内置三级回退，手动查：`ls "$REX_BIN_DIR"` |
| 面板里是一堆绝对路径、没有树枝符号 | 没装 `tree`（退化成 `find`）；`brew install tree` 后重开面板 |
| 面板开不出来 / "开分屏失败" | 服务端没跑：`rex server status`；另外必须用 `session.new_split`，用 `rex run` 会另开窗口 |
| 面板不跟着 cd 变 | 源终端没上报 OSC7 cwd；再等 2 秒（`TREE_INTERVAL`），或用 `--no-follow` 固定目录 |
| 树里出现 `.DS_Store` 等噪音 | `--ignore` 覆盖规则，或设 `TREE_HIDE` |
| 面板一开就闪没 | 早期版本用 `tree | less -R`，less 读到 EOF 会立刻退出；现在面板是常驻 watcher，不会自己退 |

---

## 六、"Rex 原生"浮层树：rex-tree 插件（已实现）

另一条路也走通了，做成了一个插件：[rex-tree](../../plugins/rex-tree/README.md)。

Rex 服务端 API 够用：

- `session.new_layer`（浮层，bounds 是窗口比例 `[x, y, w, h]`）
- `session.resize_layer`、`session.set_layer_state`（最小化/还原）、`session.view`
- block method `com.superlogical.terminal.list_dir`（args: `path/files/limit/prefix`，返回 entries 数组，目录项没有 `file` 字段）

调用姿势（已验证）：

```bash
rex api call block.method '{"session_id":"...","block_id":"...","method":"list_dir","args":{"path":"/some/dir"}}'
rex api describe METHOD    # 查 schema
```

**已实现的方案**（`../../plugins/rex-tree/rex-tree.lua`，约 660 行 Lua）：

1. `session.new_layer` 开一个浮层，里面放一个 program 是 `cat` 的 terminal block；
2. 用 `terminal.list_dir` 递归读目录，自己排版出缩进树；
3. 用 `terminal.write` 把整帧（`\27[H\27[J` + 各行 + `\n`）写进那个 terminal —— 树因此"看起来就像"普通窗格；
4. 键盘全部交给 Rex 的 **key mode** `tree`（exclusive），每个键背后是一个 `rex.action`（Rex 不允许在模式里绑 Lua 函数）。

用法一句话：`Ctrl+Space` 开关，方向键移动，`Enter` 展开/折叠或打开文件，直接打字即过滤。
完整键位表、旋钮、原理和排错见 [rex-tree/README.md](../../plugins/rex-tree/README.md)。

> 对比：`treeview` = 轻量、跟随 cd、纯展示；`rex-tree` = 浮层、可交互、有过滤。两者可以同时用。

---

## 七、卸载

```bash
rm ~/.local/bin/treeview        # 只是软链，脚本本体还在知识库里
rm /Users/lex/git/knowledge/macos/terminal/Rex/treeview
```

已开的分屏面板用 `treeview --close` 或 Rex 的关闭快捷键关掉即可。
