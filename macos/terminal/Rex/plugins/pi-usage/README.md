# pi-usage —— Rex 里的 pi 会话 token 实时面板

> 一个 Rex 原生 Lua 插件：在**当前聚焦窗格的右边**开一个小分屏，
> 里面跑 `pi-usage.py`，每 2 秒刷新一次，实时显示**你正在用的那个 pi 会话**的
> token 用量、缓存命中和估算花费，外加 **MiniMax 套餐配额余量**。

## 一、它解决什么问题

pi 本身不会把当前会话的 token 账单摆在眼前；`/session` 之类的命令要么要手敲，
要么给的是原始 JSON、没有“这次上下文花了多少、缓存省了多少”这种一眼能看的汇总。

这个插件把汇总放到你手边：**按一下快捷键**，旁边弹出一块面板：

```
pi token usage 01a2b27a
updated 3s ago · via cwd
-----------------------------------------
  context                69K tok
  api calls              143
-----------------------------------------
  paid (in+out)          677K tok
      input                591K
      output                86K
  cache read              6M tok
  cache write              0 tok
  total sent              7M tok
-----------------------------------------
  cost                $0.2349 estimated
  model MiniMax-M3.1-Flash
---------------------------------------------
  quota minimax general
      5h       94%  reset 4h 50m
      weekly   122%  reset 13h 50m
      quota updated 12s ago
  q / ctrl+q 关闭面板
```

字段含义：

| 字段 | 含义 |
| --- | --- |
| `context` | **当前上下文窗口**里已占用的 token（≈ 下一次请求要重发的量） |
| `api calls` | 本次会话累计发起的模型请求次数 |
| `paid (in+out)` | 真正计费的输入 + 输出 token |
| `input` / `output` | 计费输入 / 输出（拆开看） |
| `cache read` | **命中缓存**读回来的 token（便宜，不重复计费） |
| `cache write` | 为下次命中而写入缓存的 token |
| `total sent` | 请求里实际携带的总量（input + output + cache read + cache write） |
| `cost` | 估算花费（`$` + 模型单价推算，不是账单） |
| `model` | 本次会话使用的模型 |
| `quota` | **MiniMax 套餐配额余量**（见 §二） |

> 第二行的 `via xxx` 说明这个会话是**怎么找到的**：`via cwd` = 按工作目录匹配到，
> `via PI_SESSION_FILE` = 直接命中了环境变量指定的会话文件，
> `via newest` = 没指定，只能取最新的一个（说明面板可能对着错的会话）。

## 二、MiniMax 配额余量（quota 区块）

面板底部多了一块配额：

```
  quota minimax general
      5h       94%  reset 4h 50m
      weekly   122%  reset 13h 50m
      quota updated 12s ago
```

| 字段 | 含义 |
| --- | --- |
| `5h` | 当前计费窗口（长度自动识别：`5h` / `1d` / `1w`），后面是**这个窗口里还剩**的百分比 |
| `reset 4h 50m` | 距离该窗口重置还有多久 |
| `weekly` | 周配额余量；`reset` 是周窗口的重置倒计时 |
| `quota updated Ns ago` | 这组数字是什么时候抓的 |

要点：

- **只看 `general`（通用）一个模型**。video 是另一套套餐，当前套餐里恒为
  “不在套餐中”，不显示。
- 周配额的百分比乘了套餐的 boost 系数（`weekly_boost_permille`），所以可能
  大于 100%；这跟 `mmx quota` 命令里看到的数字一致，可以直接对比。
- **数据来源和 `mmx quota show` 一样**：`GET {resource_url}/v1/token_plan/remains`，
  `resource_url` 和 access token 来自 `~/.mmx/config.json`。直连被拒（token 过期 /
  401 / 403）时自动退回 `mmx quota show --output json`，由 mmx CLI 负责刷新 token。
- **刷新节奏**：面板每 2 秒重画一次，但配额每 30 秒才拉一次
  （`--quota-interval`），不频繁打接口。
- **前置条件**：机器上有 `~/.mmx/config.json`（跑过一次 `mmx quota` 就会有）。
  没有的话这一块显示 `quota unavailable: ...`，其余区块照常工作。

## 三、安装

仓库里的 `plugins/pi-usage/` 就是要装进 `~/.config/rex/` 的东西。

```bash
# 1) 脚本本体：做成全局命令（软链到仓库里的唯一来源）
ln -sf ~/git/knowledge/macos/terminal/Rex/plugins/pi-usage/pi-usage.py ~/.local/bin/pi-usage

# 2) Rex 插件：在 ~/.config/rex/init.lua 里加载
#    （init.lua 里已有 rex_plugins 变量就只加最后一行）
cat >> ~/.config/rex/init.lua <<'LUA'

dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{}
LUA

# 3) 生效
rex config reload
rex keymap | grep pi_usage   # 应该能看到 ctrl+alt+u -> pi_usage_panel
```

`setup{}` 里可以传参覆盖默认值（见 §六）。

## 四、用法

### 快捷键

| 键 | 作用 | 作用域 |
| --- | --- | --- |
| `<C-Alt-U>` | **开 / 关**面板（在当前聚焦窗格旁边） | Rex 全局（焦点在哪个窗格都行） |
| `q` | 关闭面板 | 面板获得焦点后（在面板里敲） |
| `<C-Q>` | 关闭面板 | 面板获得焦点后（在面板里敲） |
| `Esc` | 关闭面板 | 面板获得焦点后（在面板里敲） |

### `<C-Alt-U>` 到底按哪几个键（macOS）

| 写法 | macOS 物理按键 | 说明 |
| --- | --- | --- |
| `<C-Alt-U>` / Rex 里的 `ctrl+alt+u` | **⌃ Control + ⌥ Option + U**（三个键一起按） | `alt` = **Option（⌥）**，**不是** ⌘ Command |
| 同一个键写成 `ctrl+option+u` | 完全等价 | Rex 的修饰键名 `option` / `super` / `command` / `control` 都认，`alt` 是沿用 X11 / 终端传统的写法 |

- 物理键盘上 Mac 没有单独的 Alt 键，**Option（⌥）就是 Alt**（Rex 设置里的
  `terminal.keyboard.option` 问的就是「Option 键发 Alt 还是打特殊字符」）。
- Rex 自己的默认键位里 `cmd+alt+shift+left` 这类写法把 `cmd`（⌘）和 `alt`（⌥）并列，
  可以佐证二者不是同一个键。
- 按 `⌥` + 字母时，**终端输入**默认会变成特殊字符（如 `⌥u` → `˘`）；但本插件的
  开关键由 Rex 的 `rex.bind` **在终端之前拦截**，所以照样触发面板，不受这个影响。
- 想确认当前绑的是哪个键：`rex keymap | grep pi_usage`。

> 后三个键是**面板自己的**快捷键，行为跟 mdview 预览窗格一致：
> 焦点切到面板窗格后直接按 `q` / `Ctrl+Q` / `Esc`，面板立刻消失。
> 面板没获得焦点时这些键会照常发给下面的 shell，不会误关。

### 命令行（可脚本化）

```bash
rex do pi_usage_panel    # 切换：没开就开，开了就关
rex do pi_usage_open     # 总是开（若已存在同名面板，会先关掉再开，不会叠加）
rex do pi_usage_close    # 关掉
```

默认开在**当前聚焦窗格**旁边。要指定开在某个窗格（例如 AI 聊天窗格）旁边：

```bash
# -b 指定目标块，--args 给 action 传参（anchor / session_file）
rex do pi_usage_open -b "$REX_BLOCK"   --args '{"anchor":"'"$REX_BLOCK"'","session_file":"'"$PI_SESSION_FILE"'"}'
```

| action 参数 | 含义 |
| --- | --- |
| `anchor` | 面板分屏的锚点 block id；不给就用当前聚焦块 |
| `session_file` | 面板要显示的 pi 会话 jsonl 绝对路径；不给就按 cwd / 环境变量猜 |

### 在 AI 聊天窗格里一键打开：`/piusage`

在 pi 里直接敲 `/piusage`（pi 扩展 `~/.pi/agent/extensions/pi-usage-panel.ts`），
面板就开在**当前这个 AI 聊天窗格的右边**，并绑定**本会话**的 session 文件：

```text
/piusage          # 切换（没开就开，开了就关）
/piusage open     # 总是开
/piusage close    # 关掉
```

原理：pi 扩展拿环境变量里的 `REX_BLOCK` / `PI_SESSION_FILE`，
调用 `rex do pi_usage_open -b $REX_BLOCK --args '{"anchor":...,"session_file":...}'`。

> 首次使用需要 `/reload` 让 pi 加载扩展。

### 直接在终端里跑脚本

```bash
pi-usage                 # 打印一次
pi-usage --interval 2    # 每 2 秒刷新（Ctrl-C 退出）
pi-usage --no-quota      # 不显示 MiniMax 配额区块
```

脚本参数：`--once`（打印一次就退出）、`--no-clear`（不清屏）、`--no-keys`（不监听按键）、
`--interval N`（刷新秒数，默认 2）、`--no-quota`（不显示配额）、
`--quota-interval N`（配额刷新秒数，默认 30）。

## 五、原理

> Rex 插件机制（block / creator / flavor / `session.new_split`）的完整说明见
> [Rex-custom-block.md](../../docs/features/Rex-custom-block.md)。

1. **找到“我正在用的那个会话”**：
   插件先取当前聚焦 block 的 **cwd**（`com.superlogical.terminal.list_dir`，
   会跟随你在 shell 里敲的 `cd`），把 cwd 传给脚本；
   脚本在 `~/.pi/agent/sessions/**/` 里挑 **cwd 相同（或以其为前缀）且最新**的
   session jsonl。解析优先级：
   `$PI_SESSION_FILE` → `$PI_PANEL_SESSION_FILE` → `$PI_PANEL_CWD` → 最新的一个。
2. **算数字**：读 jsonl 里的 usage / cost 记录，累加；`context` 取最后一条的
   `input + cache_read + cache_write`。缓存相关字段由 pi 的 usage cache
   统计给出（`cache_read` / `cache_write`）。
3. **开分屏**：`rex.session.new_split{ anchor_id = <聚焦 block>, direction="horizontal",
   side="after", ratio=0.68 }`，再配 `rex.layout.block{ flavor="com.superlogical.terminal.shell",
   label="pi-tokens", options={ command={"/bin/sh","-c", "<跑 pi-usage>"},
   shell="none", exit={ on_completion=true, quick_exit_threshold_ms=1000 } } }`。
   `ratio` 是**前一块**的占比，所以 0.68 = 主窗格 68%、面板 32%。
   - `shell="none"`：**不走 login shell**，不加载任何启动脚本，省掉几百毫秒，也避免
     启动脚本里输出的杂字符污染面板。
   - `exit={ on_completion=true }`：脚本自己退出时**窗格跟着关**——这是快捷键能关面板的前提。
     `quick_exit_threshold_ms=1000` 表示脚本在 1 秒内挂掉（比如报错）时也关窗格，
     免得留一个空壳窗格。
4. **关面板（快捷键路径）**：`pi-usage.py` 自己把 stdin 设成 raw 模式并监听按键，
   收到 `q` / `Ctrl+Q` / `Esc` 就 `return 0` 退出；Rex 看到进程结束就关掉窗格。
   - **坑**：`Ctrl+Q` 在终端里是 **XOFF 流控字符**，如果 tty 还开着 `IXON`
     （`tcgetattr()` 返回值的**下标 0**，即 input flags），它会被内核吞掉，
     表现为“按了没反应、输出还冻住了”。所以必须先关掉流控：
     ```python
     new[0] &= ~(termios.IXON | termios.IXOFF)   # input flags：关流控
     new[3] &= ~(termios.ICANON | termios.ECHO)  # local flags：关行缓冲/回显
     new[6][termios.VMIN] = 0                    # cc[6] = VMIN
     new[6][termios.VTIME] = 0                   # cc[6] = VTIME
     ```
     `tcgetattr()` 的返回顺序是 `[iflag, oflag, cflag, lflag, ispeed, ospeed, cc]`，
     **别把 IXON 写到 `new[3]`**（那是 `ICANON/ECHO` 所在的下标），写错就完全没效果。
   - `Esc` 要和方向键区分：读到 `\x1b` 后再等 60ms 看有没有后续字节，
     有就当方向键序列吞掉，没有才当 Esc 处理。
   - 脚本退出前必须 `_tty_restore(old)` 还原终端标志，否则窗格里的 shell 会变成 raw 模式。
5. **关面板（命令路径）**：按 `label="pi-tokens"` 在 session 里找（能捡回上一轮遗留的面板），
   再 `rex.call("block.close", { session_id=..., block_id=... })`。
6. **抓配额**：**另开一个后台线程**去拉 MiniMax 配额，主线程只负责画面板，
   所以网络慢也不会卡住刷新。轮询周期默认 30 秒（`--quota-interval`）。
   线程里先直连 HTTP（用 `~/.mmx/config.json` 里的 access token），
   被拒了就退回 `mmx quota show --output json`（mmx CLI 会顺手刷新 token）。

## 六、可调旋钮

```lua
dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{
  toggle_key = "ctrl+alt+u",                     -- 快捷键：macOS 上 = ⌃ Control + ⌥ Option + U
  script     = os.getenv("HOME").."/.local/bin/pi-usage", -- 脚本路径
  ratio      = 0.68,                              -- 主窗格占比（面板 = 1 - ratio）
  interval   = 2,                                 -- 刷新秒数
}
```

## 七、故障排查

| 现象 | 原因 / 解法 |
| --- | --- |
| 面板显示的是**别的**会话 | cwd 没匹配上（换过目录）；面板标题里的 `via cwd` 会提示；也可以直接 `PI_PANEL_SESSION_FILE=<path> pi-usage` 指定；用 `/piusage` 打开则由 pi 扩展直接传 `session_file`，不会错配 |
| 面板写着 `no session file found` | `~/.pi/agent/sessions` 下没找到对应 cwd 的 jsonl；先在目标窗格里跑一次 pi |
| `<C-Alt-U>` 没反应 | 这是 **⌃ Control + ⌥ Option + U**（`alt` = Option，不是 ⌘）；先确认 Option 键按对了；再查快捷键被系统/别的 App 抢了、或 focus 不在 Rex 窗格；换键（如 `ctrl+alt+i`）或用 `rex do pi_usage_panel` |
| 面板里数字不动 | 面板是独立进程，看的是 jsonl 的最新记录；确认 pi 会话在写同一个 jsonl |
| 面板里按 `q` / `Ctrl+Q` 没反应 | 焦点不在面板窗格（键发给了下面的 shell）；先用 `Cmd+\` 切到面板再按；`Ctrl+Q` 若是“输出卡住”，说明 tty 的 `IXON` 没关掉，见 §五 第 4 步 |
| 面板关不掉 / 关了还留个空窗格 | 检查 `pi-usage.lua` 里 `options.exit.on_completion` 是否为 `true`；`rex config reload` 后再试 |
| quota 那块显示 `unavailable` | 没登录过 mmx（缺 `~/.mmx/config.json`）；跑一次 `mmx quota` 即可。或面板所在 shell 的 PATH 太干净导致找不到 mmx CLI（脚本会自己补 `~/.local/bin` 等路径） |
| quota 那块显示 `not in plan` | 当前套餐不含 general 模型 |
| `rex config check` 报配置失败 | `~/.config/rex/init.lua` 里有语法/路径错误（改完记得 `rex config reload`） |

## 八、文件

| 文件 | 说明 |
| --- | --- |
| `pi-usage.lua` | Rex 插件：开 / 关面板、快捷键、三个 action |
| `pi-usage.py` | 脚本本体：解析 pi session jsonl，渲染面板内容 |
| `~/.pi/agent/extensions/pi-usage-panel.ts` | pi 扩展：注册 `/piusage` 命令，把面板开在当前 AI 聊天窗格旁 |
| `~/.local/bin/pi-usage` | 指向 `pi-usage.py` 的软链（全局命令） |
| `~/.config/rex/init.lua` | 加载插件的地方（`dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{}`） |
| [DEVELOPMENT.md](./DEVELOPMENT.md) | **开发与调试文档**：架构、数据流、API 清单、排错、扩展指南 |

---

## 九、延伸

- [DEVELOPMENT.md](./DEVELOPMENT.md) —— **开发与调试文档**（改代码、加字段、排错、自动化验证）
- [Rex-custom-block.md](../../docs/features/Rex-custom-block.md) —— Rex 的 block / plugin / flavor 机制
- [plugins/rex-tree/README.md](../rex-tree/README.md) —— 另一个 Rex Lua 插件（浮层文件树）

