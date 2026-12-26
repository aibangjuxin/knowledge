# rex-tree —— Rex 原生浮层目录树

Rex 没有内置文件树。这份 Lua 插件用 Rex 自己的 API 画了一棵**浮在当前 session 上面的目录树**：

- 一个 floating layer（浮层）里放一个 program 是 `cat` 的 terminal block；
- 插件把树用 ANSI 转义序列**写进那个 terminal**，所以它长得就像普通 Rex 窗格；
- 键盘操作走 Rex 的 **key mode**（模式名 `tree`），模式是 *exclusive* 的，你敲的键不会漏到树底下那个终端。

对比 [treeview](../../docs/features/Rex-directory-tree.md)：treeview 是**只读的静态树**（`tree` 命令输出，开在右侧分屏）；
rex-tree 是**可交互**的（上下移动、展开折叠、过滤、打开文件、cd 回原窗格），但只管目录树本身，不管文件编辑。

---

## 一、安装

插件只有一个文件：[rex-tree.lua](./rex-tree.lua)。装到 `~/.config/rex/init.lua`：

```lua
-- rex-tree: a floating directory tree drawn by Rex itself.
-- Toggle it with <C-space>; see rex-tree/README.md for the keys it uses.
dofile("/Users/lex/git/knowledge/macos/terminal/Rex/rex-tree/rex-tree.lua").setup{}
```

然后让 Rex 重载配置：

```bash
rex config reload
```

验证（两条命令都要有输出才算装好）：

```bash
# 1) keymap 里应该出现 tree 模式的一堆绑定 + 一条全局 ctrl+space
rex api call -C "Mac mini" client.keymap | python3 -c 'import json,sys; d=json.load(sys.stdin); d=d.get("result",d); d=d.get("bindings",d) if isinstance(d,dict) else d; print(sum(1 for b in d if b.get("mode")=="tree"), "tree bindings")'

# 2) action 列表里应该有 rex_tree_*
rex actions | grep rex_tree
```

> `-C "Mac mini"` 是本机 Rex.app 客户端的 label。如果你的 Rex 客户端名字不同，先用 `rex clients` 查一下。

装好后**在任何 session 里按 `Ctrl+Space`** 就会浮出目录树。

### 开机自启 / 换机器

把 `dofile(...).setup{}` 那行放进 `~/.config/rex/init.lua` 就够了 —— Rex 启动时会读这个文件。
换机器时只要把这个仓库同步过去，路径改一下即可（路径是绝对路径，写死在 init.lua 里）。

---

## 二、日常用法

1. 在某个 pane 里 `cd` 到你想浏览的目录（**树以当前焦点窗格的 cwd 为根**）；
2. 按 `Ctrl+Space` → 左侧浮出目录树，焦点进到树里；
3. 上下键移动选中行，`Enter` 展开/折叠目录、对文件则用系统 `open` 打开；
4. `Ctrl+D` 把选中的目录 `cd` 回刚才那个 pane（树不会关闭，可以接着挑）；
5. `Esc` 或 `Ctrl+Space` 关掉树，焦点回到原窗格。

### 2.1 想"看效果"：一条命令跑通（终端里就能看）

树**只画在 Rex.app 的窗口里**（它是一个 floating layer），所以有两种看法：

- **图形**：在 Rex.app 里任意终端 pane 按 `Ctrl+Space` —— 树立刻浮在那个窗口左侧，键盘直接可用。
- **图形（CLI 触发）**：CLI 开的树落在**目标 session 的窗口**里，在 Rex.app 里切到那个
  session 标签就能看到浮层。
- **纯文本（可脚本化 / 远程 / CI）**：用 `rex do` 触发动作，再用 `rex capture` 把树的文字内容打印出来。

实测可用的完整序列（每条都验证过）：

```bash
# 1) 新建一个专用 session（树会开在这个 session 的窗口上）
rex new treedemo --cwd /Users/lex/git/knowledge/macos/terminal/Rex --json

# 2) 让 Rex.app 客户端在那个 session 里打开树
#    -C "Mac mini" 必须给：这是"由哪个客户端执行"，
#    少了它会报: no client is targeted. Use -C.
#    root=... 必须给：CLI 触发时取不到"焦点窗格的 cwd"，
#    不给就退回 $HOME（下面输出才是 Rex 目录）
rex do -C "Mac mini" -s treedemo rex_tree_toggle root=/Users/lex/git/knowledge/macos/terminal/Rex --json

# 3) 看效果：把树的内容打印出来（纯文本，带 ANSI 高亮）
rex capture -s treedemo --trim
```

输出长这样：

```
/Users/lex/git/knowledge/macos/terminal/Rex  — r
☾ Rex
  ☸ bash
  ☸ rex-tree
      ./README.md
      ./rex-tree.lua
    fix-pi-tools.sh
    How-to-view-markdown.md
ctrl+space close — type to filter — enter open — space fold
```

### 2.2 从命令行驱动树（把 GUI 键位换成 `rex do` 调用）

所有 `rex_tree_*` 动作都能用 `rex do -C "<客户端label>" -s <session> <动作> key=value` 触发，
键值必须是 `key=value` 形式（`--args '{"ch":"r"}'` 那种 JSON 形式会卡住，别用）：

| 想干什么 | 命令 |
| --- | --- |
| 开 / 关树 | `rex do -C "Mac mini" -s treedemo rex_tree_toggle --json` |
| 指定根目录 | `rex do -C "Mac mini" -s treedemo rex_tree_toggle root=/Users/lex --json` |
| 过滤（只留含某字符的） | `rex do -C "Mac mini" -s treedemo rex_tree_filter ch=r --json` |
| 光标下移一行 | `rex do -C "Mac mini" -s treedemo rex_tree_move amount=1 --json` |
| 跳到顶 / 底 | `rex do -C "Mac mini" -s treedemo rex_tree_goto where=top --json` |
| 展开 / 折叠 | `rex do -C "Mac mini" -s treedemo rex_tree_fold direction=in --json` |
| 显示隐藏文件 | `rex do -C "Mac mini" -s treedemo rex_tree_hidden --json` |
| 重画（磁盘变了） | `rex do -C "Mac mini" -s treedemo rex_tree_refresh --json` |
| 把选中目录 cd 回原窗格 | `rex do -C "Mac mini" -s treedemo rex_tree_cd --json` |
| 打开选中项 | `rex do -C "Mac mini" -s treedemo rex_tree_open_selected --json` |
| 关树 | `rex do -C "Mac mini" -s treedemo rex_tree_close --json` |

几个实测要点：

- **必须带 `-C "<客户端label>"`**：不带会报 `no client is targeted. Use -C.`。
  客户端 label 用 `rex client ls` 查（本机是 `Mac mini`）。
- **必须带 `-s <session>`**：动作要作用到具体 session；`-s` 接 label 或 ID 都行。
- **树开在哪个 session，就用哪个 session 去 `rex capture`**。
- `rex_tree_close` 从 CLI 触发时通常会附带一句
  `client.mode.exit, failed: "Exit Mode" isn't available here right now.` ——
  这是因为 exclusive mode 是**客户端**状态、CLI 退不掉 GUI 的模式；**树本身已经正确关掉了**
  （`rex capture` 里不再有树，`session.view` 里 floating layer 也消失了）。可以忽略。
- **从 CLI 触发时根目录会退回 `$HOME`**：CLI 触发的 action 没有"焦点窗格"可取 cwd，
  所以除非你显式给 `root=...`，否则树根是 `/Users/lex` 这样的 home 目录。
  在 GUI 里按 `Ctrl+Space` 则会用焦点窗格的 cwd。
- 想彻底收工：`rex kill treedemo`（树就在那个 session 的 floating layer 里）。
  杀完 session 再开新 session 调 `rex_tree_toggle` 也能正常开（插件会检查树是不是还活着）。

---

## 三、键位表

下面是 `rex api call -C "Mac mini" client.keymap` 里 **tree 模式**的实际绑定（57 条）。
键名以 keymap 里的写法为准（例如 `esc` 不是 `escape`、`backspace` 不是 `back_space`）。

### 3.1 全局（树没开时也生效）

| 键 | 动作 | 说明 |
| --- | --- | --- |
| `Ctrl+Space` | `rex_tree_toggle` | 开 / 关目录树（唯一一条非模式绑定） |

### 3.2 tree 模式（树开着时才生效）

| 键 | 动作 | 说明 |
| --- | --- | --- |
| `Esc` / `Ctrl+C` | `rex_tree_close` | 关闭树，退出模式 |
| `Ctrl+Space` | `rex_tree_toggle` | 关闭树（模式内也能关） |
| `↑` / `Ctrl+K` | `rex_tree_move` | 选中行上移一行 |
| `↓` / `Ctrl+J` | `rex_tree_move` | 选中行下移一行 |
| `PageUp` | `rex_tree_move` | 上移 10 行 |
| `PageDown` | `rex_tree_move` | 下移 10 行 |
| `Home` | `rex_tree_goto` | 跳到顶部 |
| `End` | `rex_tree_goto` | 跳到底部 |
| `←` | `rex_tree_goto` | 跳到父目录（选中行的上一级） |
| `→` / `Space` | `rex_tree_fold` | 展开选中的目录 |
| `Enter` | `rex_tree_activate` | 目录 → 展开/折叠切换；文件 → 用 `open` 打开 |
| `Ctrl+O` | `rex_tree_open_selected` | 总是用 `open` 打开选中项（目录也当文件打开） |
| `Ctrl+D` | `rex_tree_cd` | 把原窗格的 cwd 改成选中目录（树保持打开） |
| `Ctrl+H` | `rex_tree_hidden` | 显示/隐藏 `.` 开头的隐藏文件 |
| `Ctrl+R` | `rex_tree_refresh` | 重画一遍（磁盘变了但树没更新时用） |
| `Backspace` | `rex_tree_filter_backspace` | 过滤词删一个字符 |
| `Ctrl+U` | `rex_tree_filter_clear` | 清空过滤词 |
| `a`–`z`、`0`–`9` | `rex_tree_filter` | **直接打字就是过滤**，不是输入到终端 |

### 3.3 行为要点（容易踩的）

- **模式是 exclusive 的**：树开着时你按的普通字符只会被当成过滤词，绝不会漏进底下的终端。
- **过滤是"边打字边筛"**：过滤非空时会**递归走完整个根目录**（深度上限 `max_depth=12`），所以折叠的目录里的文件也能被搜出来；命中部分会高亮。
- **过滤只有小写字母和数字**：`A-Z`、`-`、`.`、`/` **没有绑定**，按了没反应。想搜大写名字只能先 `Ctrl+U` 清掉重来，或改插件（见下）。
- **`Space` 只能展开，不能折叠**：折叠用 `Enter`（在目录上再按一次就收起）。
- **树开着时 `Ctrl+C` 是"关树"而不是"中断进程"**。
- **根目录 = 焦点窗格的 cwd**，不是插件配置里的固定路径；焦点不在终端上时退回 `$HOME`。

---

## 四、可调旋钮

`setup{...}` 里能改的字段（改完 `rex config reload`）：

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `toggle_key` | `"ctrl+space"` | 全局开关键。想换成别的就改这里，插件会用它重新绑定。 |
| `root` | `nil` | 固定根目录。`nil` = 用焦点窗格的 cwd。 |
| `open` | `{ "open" }` | 打开文件用的命令（argv 数组，路径追加在最后）。想用别的编辑器就改这个，比如 `{ "code" }`；也可以写成 Lua 函数 `function(path) ... end`。 |
| `x`, `y` | `0.02`, `0.06` | 浮层左上角位置（窗口比例）。 |
| `w`, `h` | `0.34`, `0.80` | 浮层宽高（窗口比例）。 |
| `hidden` | `false` | 是否默认显示隐藏文件。 |
| `max_entries` | `2000` | 每个目录最多读多少条目。 |
| `max_depth` | `12` | 过滤时递归的最大深度。 |

例子：

```lua
dofile("/Users/lex/git/knowledge/macos/terminal/Rex/rex-tree/rex-tree.lua").setup{
  toggle_key = "ctrl+space",
  open = { "code" },        -- 用 VS Code 打开
  w = 0.45, h = 0.9,        -- 宽一点
}
```

---

## 五、原理（想知道为什么能这么干）

- **浮层**：`rex.session.new_layer{bounds={x,y,w,h}, layout=rex.layout.block{flavor="com.superlogical.terminal.shell", options={shell="none", login=false, command={"/bin/sh","-c","stty -echo -icrnl opost onlcr 2>/dev/null; exec cat"}, cwd=root}}, focus=true}`。
  底层程序是 `cat`，所以它只是个"会回显输入的哑终端"——插件往里写什么就显示什么。
- **写帧**：每次重画都是 `\27[H\27[J`（清屏+回原点）+ 若干行 + `\n`，通过 `rex.block.call("com.superlogical.terminal","write",{block_id=...,data=...})` 分 256 字节一小块写进去。
  帧比屏幕**少一行**，否则末尾的换行会把树顶上去一格。
- **读目录**：`rex.block.call("com.superlogical.terminal","list_dir",{block_id=...,path=...,files=true,limit=max_entries})`。
- **等待回显关闭**：终端在 `stty -echo` 生效前会把你写的东西原样回显出来（变成一串转义序列乱码），所以插件先用 `terminal.input_mode` 轮询等 `echo=false` 再写第一帧。
- **模式**：`rex.mode("tree", {exclusive=true})` + `rex.bind("tree/<key>", "<action>", args)`。
  **Rex 不允许在模式里绑定 Lua 函数，只能绑 action**，所以每个键背后都是一个 `rex.action{...}`（`rex_tree_move`、`rex_tree_fold` 等 14 个）。
- **开关是全局绑定 + 模式绑定各一条**：`Ctrl+Space` 既在全局 `rex.bind` 里，也在 tree 模式里，所以树开着时按它能关树。

---

## 六、故障排查

| 症状 | 原因 / 处理 |
| --- | --- |
| 按 `Ctrl+Space` 没反应 | 配置没重载：`rex config reload`。确认 `~/.config/rex/init.lua` 里那行 `dofile(...)` 没被注释。 |
| 只有 GUI 客户端能用 | 模式是**客户端**概念，键由 Rex.app 派发。终端里的 `rex` CLI 只是客户端之一，CLI 里发键不会进模式（实测 `client.key` 返回 `handled:false`）。 |
| 树是空的 / 没有目录 | 根目录就是焦点窗格的 cwd。先 `cd` 到有内容的目录再开树；或 `setup{root="/Users/lex"}` 固定。 |
| 打开树是一堆乱码（转义序列） | `stty -echo` 没生效就写帧了。插件里 `wait_for_echo_off` 最多等 80 次；机器太慢时把那段轮询次数调大。 |
| 树内容不更新 | 磁盘变了树没变：按 `Ctrl+R` 重画。 |
| 大写/符号搜不到 | 只绑了 `a-z` 和 `0-9`。改 `setup_mode()` 里那两个 for 循环，把 `A-Z` 也加上。 |
| 树关不掉 | `Esc` / `Ctrl+C` / `Ctrl+Space` 都试一遍；还不行就 `rex kill <session>` 收工（树在那个 session 的 floating layer 里）。 |
| 杀过 session 之后 `rex_tree_toggle` 没反应 | 已修：插件现在会用 `alive()` 检查树是不是还活着，死了就当没开过、正常开新树。旧版本会拿着过期的 block id 去"关"一棵不存在的树。 |
| CLI 里 `rex_tree_toggle` 报 `client.mode.exit ... isn't available here right now` | 无害。exclusive mode 是**客户端**状态，CLI 退不出 GUI 的模式；树本身已经关好了（`rex capture` 里没有树了）。 |
| CLI 里树的根目录变成 `/Users/lex` | CLI 触发的 action 没有"焦点窗格"可取 cwd，只能退回 `$HOME`。想指定目录就加 `root=/path/to/dir`。 |
| 树跑到屏幕外 | `setup{x=...,y=...,w=...,h=...}` 改 bounds（都是窗口比例）。 |
| 找不到日志 | 插件用 `rex.log` 打前缀 `[rex-tree]` 的日志。 |

---

## 七、卸载

```bash
# 1) 从 init.lua 删掉/注释掉 rex-tree 那行
# 2) 重载
rex config reload
```

插件不写任何外部状态、不装依赖，删掉文件即可完全移除（`~/.config/rex/plugins/` 本来就不需要创建）。

---

## 八、相关文档

- [Rex-directory-tree.md](../../docs/features/Rex-directory-tree.md) —— 四种"在 Rex 里看目录"的方案取舍（静态 tree / neo-tree / fzf / yazi），以及本插件诞生的那段背景（§六）。
- [Rex-smart-splits.md](../../docs/features/Rex-smart-splits.md) —— 把 Neovim window 和 Rex pane 合成同一张网格（**当前已停用**，见该文档开头）。
