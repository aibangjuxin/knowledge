# pi-usage 开发与调试指南

> 这份文档写给**改这个插件的人**（以及以后想照着再做一个类似面板的人）。
> 想**用**这个面板，看 [README.md](./README.md)；想搞懂 Rex 的 block / plugin / flavor 机制，
> 看 [Rex-custom-block.md](../../docs/features/Rex-custom-block.md)。
>
> 目录约定（见 [仓库 README](../../README.md)）：插件一个目录、目录内自带 README.md；
> 本文件是这个插件的**开发文档**，与 README.md 平级。

---

## 〇、先看这个

| 你要干什么 | 看哪节 |
| --- | --- |
| 改面板显示的字段 / 数值算法 | [§二 数据流](#二数据流lua--py-之间怎么传) → [§七 扩展指南](#七扩展指南) |
| 换快捷键、改面板位置/比例 | [§三 旋钮](#三旋钮改一个值要看哪几个地方) |
| 面板不显示 / 显示不对 / 关不掉 | [§六 已知坑位](#六已知坑位症状--根因--解法) |
| 想在**不开 GUI** 的情况下验证改动 | [§五 调试工具箱](#五调试工具箱) |
| 想知道 Rex 那边能调哪些 API | [§四 Rex API 用法清单](#四rex-api-用法清单) |

---

## 一、架构总览

```text
Rex.app
  │
  ├─ init.lua  ──dofile──▶  plugins/pi-usage/pi-usage.lua   （客户端 Lua 插件）
  │                              │
  │                              ├─ rex.bind("ctrl+alt+u", "pi_usage_panel")
  │                              ├─ rex.action{ pi_usage_panel / pi_usage_open / pi_usage_close }
  │                              │
  │                              │
  │                              ├─ pi 扩展 ~/.pi/agent/extensions/pi-usage-panel.ts
  │                              │     └─ /piusage → rex do pi_usage_open -b $REX_BLOCK
  │                              │                     --args '{"anchor":...,"session_file":...}'
  │                              │
  │                              └─ rex.session.new_split{ ... layout=rex.layout.block{...} }
  │                                          │
  │                                          ▼
  │                              session 里多出一个 block
  │                              label = "pi-tokens"
  │                              flavor = com.superlogical.terminal.shell
  │                                          │
  │                                          │ 在这个 block 的 pty 里执行
  │                                          ▼
  │                              /bin/sh -c "PI_PANEL_CWD=... exec pi-usage --interval 2"
  │                                          （可选 PI_PANEL_SESSION_FILE=...）
  │                                          │
  │                                          ▼
  └──────────────────────────────▶  plugins/pi-usage/pi-usage.py
                                         │
                                         ├─ 找会话文件（PI_SESSION_FILE → PI_PANEL_CWD → newest）
                                         ├─ 解析 jsonl，累加 usage / cost
                                         ├─ render() 打印一屏
                                         ├─ 后台线程：拉 MiniMax 配额（HTTP → mmx CLI 兜底）
                                         └─ 监听按键：q / Ctrl+Q / Esc → 退出
                                                    │
                                                    ▼
                                         进程退出 → exit.on_completion=true
                                                    → Rex 自动关掉这个 block
```

### 文件职责

| 文件 | 职责 | 谁来改 |
| --- | --- | --- |
| `pi-usage.lua` | Rex 侧：注册 action / 快捷键、开分屏、找 cwd、关面板 | 改**位置、比例、快捷键、开关逻辑** |
| `pi-usage.py` | 面板侧：找会话、算数字、渲染、收按键 | 改**显示什么、怎么算、收什么键** |
| `~/.pi/agent/extensions/pi-usage-panel.ts` | pi 侧：注册 `/piusage` 命令，调 `rex do` 打开面板 | 改**命令名、参数、通知文案** |
| `README.md` | 使用文档 | 改用法/字段说明 |
| 本文件 | 开发文档 | 改架构/扩展方式/排错 |

> ⚠️ 两边**通过环境变量 + argv 通信**，没有直接函数调用：
> Lua 侧只传 `PI_PANEL_CWD` 和 `--interval`，其余全靠 py 侧自己找会话。
> 所以**单独在终端里跑 `pi-usage` 也能用**（此时退化成 "via newest"）。

---

## 二、数据流：Lua ↔ py 怎么传

### Lua → py

| 通道 | 值 | 用途 |
| --- | --- | --- |
| 环境变量 | `PI_PANEL_CWD=<锚点窗格的 cwd>` | py 侧据此挑会话（同一目录的 pi 会话） |
| 环境变量 | `PI_PANEL_SESSION_FILE=<绝对路径>` | 可选：py 侧**直接锁定**要显示的会话 jsonl（优先级高于 cwd 匹配） |
| argv | `--interval <秒>` | 刷新间隔 |

### action 参数（anchor / session_file）

`rex.action` 的 `run(ctx, args)` 里 `args` 来自 `rex do --args '<json>'`：

| 参数 | 作用 | 缺省 |
| --- | --- | --- |
| `anchor` | 分屏锚点 block id（面板开在谁右边） | `focused_block_id(ctx)`：`ctx.block_id` 优先，否则取当前聚焦块 |
| `session_file` | 面板要显示的 pi 会话 jsonl | 不传 → 只给 `PI_PANEL_CWD`，py 侧按 cwd 猜 |

Lua 侧拼命令时：

```lua
local cmd = "PI_PANEL_CWD=" .. sh_quote(cwd)
if args.session_file and args.session_file ~= "" then
  cmd = cmd .. " PI_PANEL_SESSION_FILE=" .. sh_quote(args.session_file)
end
cmd = cmd .. " exec " .. sh_quote(M.opts.script) ..
            " --interval " .. tostring(M.opts.interval)
```

> ⚠️ `rex do`（脚本调用）**没有** `ctx.block_id`，所以不传 `anchor` 时永远锚到
> “当前聚焦块”。要在 AI 聊天窗格旁开面板，必须显式传 `anchor`，或用 `rex do -b <block>`。

```lua
-- pi-usage.lua
local cmd = "PI_PANEL_CWD=" .. sh_quote(cwd) ..
            " exec " .. sh_quote(M.opts.script) ..
            " --interval " .. tostring(M.opts.interval)
```

`sh_quote()` 是单引号包裹 + `'"'\''"'` 转义，路径里有空格/引号也不会炸。

### py → 终端

只有 stdout。面板是**纯输出**，不反向写任何数据；唯一的"输入"是**按键**（stdin）。

### 配额从哪来（后台线程）

```text
QuotaPoller(后台线程, --quota-interval 秒)
  │
  ├─ 1) 直连 HTTP：GET {resource_url}/v1/token_plan/remains
  │      Authorization: Bearer {access_token}
  │      ← {oauth.resource_url, oauth.access_token} 来自 ~/.mmx/config.json
  │
  ├─ 2) 401 / 403 / URLError → 退回 mmx CLI
  │      mmx quota show --output json
  │      （mmx 会顺手刷新过期 token 并写回配置文件）
  │
  └─ quota_parse() → 只取 model_name == "general" 的一条
         窗口长度 = end_time - start_time → "5h" / "1d" / "1w"
         weekly 百分比 × weekly_boost_permille / 1000（和 mmx CLI 一致）
```

主线程只读线程里的快照（`snapshot()`），**网络慢不会卡住面板刷新**。
第一次抓取没回来时面板显示 `loading...`；`--once` 模式下会等第一次抓取完成再打印。

### py 怎么找到会话

优先级（`find_session_file()`）：

1. `$PI_SESSION_FILE` —— 在 pi 窗格里跑时 pi 自己设的，最准；
2. `$PI_PANEL_SESSION_FILE` —— 插件显式指定的会话文件；
3. `$PI_PANEL_CWD` —— 取 cwd **相同或以其为前缀**且最新的 jsonl；
4. 兜底：`$PI_CODING_AGENT_DIR/sessions/**` 下**最新的** jsonl（面板标题会显示 `via newest`，
   看到这个就说明**可能对错了会话**）。

会话的 cwd / id 来自 jsonl 的**第一行**（`{"type":"session","cwd":...,"id":...}`）。

---

## 三、旋钮：改一个值要看哪几个地方

| 旋钮 | 在哪改 | 默认 | 影响 |
| --- | --- | --- | --- |
| `toggle_key` | `pi-usage.lua` → `M.opts.toggle_key` | `"ctrl+alt+u"` | 全局开关面板的键（macOS 上 = ⌃ Control + ⌥ Option + U） |
| `script` | `pi-usage.lua` → `M.opts.script` | `~/.local/bin/pi-usage` | 跑哪个脚本 |
| `ratio` | `pi-usage.lua` → `M.opts.ratio` | `0.68` | **主窗格**占比，面板 = 1 − ratio |
| `interval` | `pi-usage.lua` → `M.opts.interval` | `2` | 刷新秒数（同时传给 py） |
| `LABEL` | `pi-usage.lua` → 顶部常量 | `"pi-tokens"` | 面板身份证，靠它事后找回面板 |
| `FLAVOR` | `pi-usage.lua` → 顶部常量 | `"com.superlogical.terminal.shell"` | 用哪个 creator |
| 退出键 | `pi-usage.py` → `main()` 里的 `ch in (b"q", b"Q", b"\x11", b"\x1b")` | q / Ctrl+Q / Esc | 面板里哪些键能关面板 |
| 渲染宽度 | `pi-usage.py` → `WIDTH` | `44` | 分隔线长度 |
| `--quota-interval` | `pi-usage.py` → `main()` | `30` | 配额轮询秒数（后台线程） |
| `--no-quota` | `pi-usage.py` → `main()` | 关 | 不显示 MiniMax 配额区块 |
| 退出语义 | `pi-usage.lua` → `options.exit` | `{on_completion=true, quick_exit_threshold_ms=1000}` | 脚本退出后窗格是否自动关 |

> `setup{...}` 传进来的参数会**覆盖** `M.opts` 的同名键（`M.setup` 里 `for k,v in pairs(opts)`），
> 所以在 `init.lua` 里就能改，不用动源码：

> **关于 `alt` 这个修饰键名**：Rex 沿用 X11 / 终端传统写法，`alt` 在 macOS 上指的是
> **Option（⌥）**键，不是 ⌘ Command（Rex 认的修饰键名有 `option` / `super` / `command` /
> `control`，`alt` 是别名）。所以 `ctrl+alt+u` = **⌃ Control + ⌥ Option + U**。
> 想确认绑定结果：`rex keymap | grep pi_usage`。

```lua
dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{
  toggle_key = "ctrl+alt+i",
  ratio      = 0.6,
  interval   = 5,
}
```

---

## 四、Rex API 用法清单

> 本插件实际用到的全部 API。完整列表见
> [Rex-custom-block.md §五](../../docs/features/Rex-custom-block.md#五api-速查写插件时用得到)。

### 客户端 Lua 侧

| API | 本插件怎么用 | 注意 |
| --- | --- | --- |
| `rex.action{name, title, description, run=function(ctx, args) end}` | 注册 3 个 action | `run` 的返回值会显示在 `rex do` 的输出里 |
| `rex.bind(key, action_name)` | `ctrl+alt+u` → `pi_usage_panel` | 绑在**哪个 action**上决定行为 |
| `rex.session.new_split{ session_id, anchor_id, direction, side, ratio, focus, layout }` | 开面板 | `ratio` 是**前一块**（anchor）的占比，方向容易反 |
| `rex.layout.block{ flavor, label, options }` | 描述要开的那个 block | `options.command` 是 **argv 数组**，不是字符串 |
| `rex.session.list_blocks{ session_id }` | 按 `label` 找回遗留面板 | **必须带 `session_id`**，否则 400 |
| `rex.session.view()` | `rex do`（无 ctx）时找聚焦窗格 | `windows[].focused_block_id` |
| `rex.block.call(TERM, "list_dir", { block_id, files, limit })` | 拿 cwd | 不带 path = 问 block 自己，**会跟随 shell 里的 `cd`** |
| `rex.block.call(TERM, "pwd", { block_id })` | cwd 兜底 | 返回可能是 `file://` URL，要剥掉 |
| `rex.block.call(TERM, "size", { block_id })` | 判 block 是否还活着 | 用来做 `alive()` |
| `rex.call("block.close", { session_id, block_id })` | 关面板 | — |

### `options` 里能填什么（踩过的）

```lua
options = {
  command = { "/bin/sh", "-c", cmd },   -- argv 数组
  cwd     = cwd,
  shell   = "none",                    -- 不走 login shell，不加载启动脚本
  exit    = { on_completion = true,    -- 脚本退出 → 窗格自动关
              quick_exit_threshold_ms = 1000 },  -- 1 秒内挂掉也关（不留空壳）
}
```

- `shell = "none"`：省掉 login shell 的启动开销，也避免启动脚本打印的杂字符污染面板首屏。
- `exit.on_completion = false`（旧值）：命令跑完**窗格留着**，输出定格。
  想做"按个键就消失"的面板**必须**改成 `true`。

---

## 五、调试工具箱

### 常用命令

```bash
rex config check        # 自检：init.lua 能不能加载完、bindings/actions 数量
rex config reload       # 改完 Lua 必做
rex keymap | grep pi_usage   # 看绑定的键及其来源文件:行号
rex actions | grep pi_usage  # 看 action 是否注册成功
rex block types         # 看可用的 creator / flavor
rex do pi_usage_open    # 以脚本方式开面板（无按键上下文）
rex capture             # 抓当前屏幕内容
ps -eo pid,command | grep 'pi-usage --interval'   # 面板进程还活着吗
```

### 直接看面板内容（不开 GUI 也能查）

```bash
rex api call -s session:<session_id> com.superlogical.terminal.format '{"block_id":"<block_id>"}'
```

### 自动注入按键（做回归测试用）

Rex 没有"模拟按键"的 CLI，但可以**直接往 block 的 pty 里写字节**：

```bash
# 注入 Ctrl+Q（XOFF = 0x11）
rex api call -s session:<sid> com.superlogical.terminal.write \
  '{"block_id":"<bid>","args":{"data":"\u0011"}}'

# 注入 q
... '"data":"q"'
# 注入 Esc
... '"data":"\u001b"'
```

> ⚠️ **参数必须包在 `args` 里**。直接写成 `{"block_id":"...","data":"q"}` 会报：
> `Error: stream response "control-3" failed: validating input: validating root: required: missing properties: ["data"] (status=400 code=bad_request)`

验证"面板真的关了"：

```bash
rex api call -s session:<sid> session.list_blocks '{"session_id":"<sid>"}'
#   → 结果里应该只剩主窗格，label="pi-tokens" 的那个消失
```

### 一键回归脚本

```bash
#!/usr/bin/env bash
# 用法: ./check-panel.sh <session_id>
set -euo pipefail
SID="${1:?need session id}"
BEFORE=$(rex api call -s "session:$SID" session.list_blocks "{\"session_id\":\"$SID\"}")
echo "before: $BEFORE"

BID=$(rex do pi_usage_open | python3 -c 'import sys,json;print(json.load(sys.stdin)["block_id"])')
sleep 2
echo "--- 面板内容 ---"
rex api call -s "session:$SID" com.superlogical.terminal.format "{\"block_id\":\"$BID\"}"

echo "--- 注入 Ctrl+Q ---"
rex api call -s "session:$SID" com.superlogical.terminal.write \
  "{\"block_id\":\"$BID\",\"args\":{\"data\":\"\\u0011\"}}"
sleep 2
rex api call -s "session:$SID" session.list_blocks "{\"session_id\":\"$SID\"}"
```

> 这套脚本就是当初加"快捷键关闭"功能时用的验证手段，**改动后建议重跑一遍**。

---

## 六、已知坑位：症状 → 根因 → 解法

| 症状 | 根因 | 解法 |
| --- | --- | --- |
| 按 `Ctrl+Q` 面板没反应，**输出还冻住了** | `Ctrl+Q` 是 XOFF 流控字符，tty 的 `IXON` 开着，内核吞掉了它 | py 侧 `tcsetattr` 关掉 `IXON|IXOFF`（见下） |
| 改了 termios 但还是没反应 | **标志位下标写错** | `tcgetattr()` 返回 `[iflag, oflag, cflag, lflag, ispeed, ospeed, cc]`：`IXON/IXOFF` 在**下标 0**（input flags），`ICANON/ECHO` 在**下标 3**（local flags），`VMIN/VTIME` 在 `new[6]` |
| 面板关不掉 / 关了留个空窗格 | `exit.on_completion` 是 `false` | 改成 `true`；`quick_exit_threshold_ms` 让"秒挂"也关 |
| 面板关了之后，下面的 shell 变成 raw 模式（打字不回显） | 脚本没还原终端标志 | `finally` 里必须 `_tty_restore(old)` |
| `Esc` 按了没反应 | 被当成方向键序列的前缀吞了 | 读到 `\x1b` 后再等 ~60ms 看有没有后续字节，有就当方向键吞掉整个序列 |
| 面板显示的是**别的**会话 | cwd 没匹配上 | 看面板第二行的 `via`：`via cwd` = 匹配到了，`via newest` = **没匹配上，可能对错会话**；可用 `PI_PANEL_SESSION_FILE=<path> pi-usage` 强制指定 |
| 面板写着 `no session file found` | `~/.pi/agent/sessions` 下没 jsonl | 先在目标窗格里跑一次 pi |
| 面板数字不动 | 面板读的是 jsonl 快照 | 确认 pi 会话在写同一个 jsonl |
| 一按 `<C-Alt-U>` 面板叠了两个 | 遗留面板没被找回 | `find_panel()` 按 `label` 找 `placement ~= "detached"` 的 block；确认 `LABEL` 没被改 |
| `rex config check` 报 "The file failed before it finished" | `init.lua` 里某个 `dofile` 路径失效 | **整个配置**都挂了、所有快捷键失效；先修路径再 reload |
| `session.list_blocks` 报 `session_id is required` | 没带 `session_id` | 调用时必须传 `session_id` |
| `rex block show --json` 报 `unknown flag: --json` | 没有这个 flag | 用 `rex block inspect` |
| quota 那块一直显示 `loading...` | 后台线程第一次抓取还没回来（网络慢 / 端点不通） | 看面板里的 `unavailable: <原因>`；直连失败时会自动退回 mmx CLI |
| quota 那块显示 `unavailable: ... config.json` | 没跑过 mmx，缺 `~/.mmx/config.json` | 跑一次 `mmx quota` 生成配置 |
| quota 那块显示 `mmx CLI not found` | 面板所在 shell 的 PATH 很干净（`shell="none"` 不加载启动脚本），找不到 mmx | 脚本用 `MMX_PATH_HINTS`（`~/.local/bin`、`~/.hermes/node/bin`、`/opt/homebrew/bin`…）补 PATH 后再找 |
| quota 的周百分比和 `mmx quota` 对不上 | 少乘了 boost 系数 | `weekly_boost_permille` / 1000 要乘进去（脚本 `quota_parse()` 里做了） |

### 关键代码：termios

```python
def _tty_setup():
    """把 stdin 设成 cbreak，好让单键即时可读。

    特意关掉 IXON：Ctrl+Q 是 XOFF 流控字符，IXON 开着的话终端驱动会
    吞掉它（还会冻住面板输出），根本到不了我们手里。

    ICANON 也关，这样按一个键就到了，不用等回车；ECHO 关，按键不会
    出现在面板输出里。

    返回旧的 termios 设置；stdin 不是 tty 时返回 None。
    """
    old = termios.tcgetattr(fd)
    new = termios.tcgetattr(fd)
    # tcgetattr() 返回 [iflag, oflag, cflag, lflag, ispeed, ospeed, cc]
    new[0] &= ~(termios.IXON | termios.IXOFF)   # input flags
    new[3] &= ~(termios.ICANON | termios.ECHO)  # local flags
    new[6][termios.VMIN] = 0
    new[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, new)
    return old
```

> `old` 必须在 `finally` 里还原，否则窗格里的终端状态被搞坏。

---

## 七、扩展指南

### 7.1 加一个新的显示字段

1. `pi-usage.py` → `scan()`：从 jsonl 里多累加一个量，放进返回的 dict；
2. `pi-usage.py` → `render()`：加一行 `out.append(...)`；
3. `pi-usage.py` → 顶部 docstring / `README.md` 的字段表同步说明。

改完直接 `pi-usage --once` 在终端里看效果，不用开面板。

### 7.2 换数据源（比如显示别的会话）

改 `find_session_file()` 的优先级即可。优先用环境变量注入：
`PI_PANEL_SESSION_FILE` 指向具体 jsonl 最直接。

### 7.3 加一个新的 action

在 `pi-usage.lua` → `setup_actions()` 里照现有模式加一条：

```lua
action("pi_usage_refresh", "Pi: Refresh Token Usage Panel",
       "Refresh the live token-usage panel",
       function(ctx) return { status = "ok" } end)
```

然后 `rex.bind("ctrl+alt+r", "pi_usage_refresh")`（或用 `rex do pi_usage_refresh` 调）。

### 7.4 换面板位置 / 左右开

改 `open_panel()` 里的 `rex.session.new_split`：
`direction = "horizontal"|"vertical"`、`side = "after"|"before"`、`ratio`。
**`ratio` 是 anchor（前一块）的占比**，别当成面板的占比。

### 7.5 加新的退出键

改 `pi-usage.py` → `main()` 的判断：
```python
if ch in (b"q", b"Q", b"\x11", b"\x1b"):
    return 0
```
加字节常量即可（如 `b"\x03"` = Ctrl+C）。**记得同步改 README 的快捷键表。**

### 7.6 换一个配额模型 / 换数据源

`quota_parse()` 里写死了 `model_name == "general"`。要改成别的模型（比如 video）
就换这个判断；要换整块数据源（不接 MiniMax）就改 `mmx_quota()` 的返回值结构，
其余（`QuotaPoller` / `quota_lines()` / `render()`）不用动。

### 7.7 做成浮层（而不是分屏）

Rex 有 `placement = "detached"` 的块（`find_panel()` 里已经过滤掉了）。
要开浮层需要服务端支持对应的 layout 选项，客户端 Lua 这层暂时只见到
`session.new_split` + `layout.block`。**先按分屏做，浮层是进阶需求。**

---

## 八、改完必跑的回归清单

```bash
# 1) Lua 侧没语法错、配置能加载
rex config reload && rex config check

# 2) action 和快捷键都注册上了
rex keymap | grep pi_usage
rex actions | grep pi_usage

# 3) 面板能开、内容对
rex do pi_usage_open
rex api call -s session:<sid> com.superlogical.terminal.format '{"block_id":"<bid>"}'

# 4) 三个退出键都能关（注入法，见 §五）
#    q / \u0011 / \u001b 各测一遍，每次都确认 list_blocks 里没有 pi-tokens 了

# 5) 关掉之后主窗格正常（没有变 raw 模式）：在主窗格里敲个 echo 看回显

# 6) 配额区块正常（改了 quota 相关代码后必跑）
pi-usage --once --no-clear | tail -6      # 应看到 quota / 5h / weekly 三行
MMX_CONFIG_DIR=/nonexistent pi-usage --once --no-clear | tail -4   # 应看到 unavailable，而不是崩

# 7) 文档同步：改了行为就改 README.md（使用）和本文件（开发）
```

---

## 九、文件与依赖

| 东西 | 位置 | 说明 |
| --- | --- | --- |
| 插件源码 | `plugins/pi-usage/pi-usage.lua` | Rex 客户端 Lua |
| 面板脚本 | `plugins/pi-usage/pi-usage.py` | Python 3（只用标准库） |
| 全局命令 | `~/.local/bin/pi-usage` | → 上面那个 py 的软链 |
| 加载入口 | `~/.config/rex/init.lua` | `dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{}` |
| pi 会话数据 | `~/.pi/agent/sessions/**/*.jsonl` | 面板的数据源（只读） |

py 侧只依赖标准库（`glob json os select shutil subprocess sys termios threading time urllib`），
不需要 pip 装东西。

配额相关的外部依赖（**都是可选的**，缺了只会让 quota 那块显示 unavailable）：

| 东西 | 位置 | 说明 |
| --- | --- | --- |
| MiniMax 凭据 | `~/.mmx/config.json`（或 `$MMX_CONFIG_DIR/config.json`） | access token + resource_url；跑一次 `mmx quota` 就有 |
| mmx CLI | `~/.local/bin/mmx`（→ node 的 mmx-cli） | access token 过期时的兜底；它顺带刷新 token |
| node | `~/.hermes/node/bin/node` / `/opt/homebrew/bin/node` | mmx CLI 的 shebang 依赖 |

---

## 十、相关文档

- [README.md](./README.md) —— 使用文档
- [Rex-custom-block.md](../../docs/features/Rex-custom-block.md) —— Rex 的 block / plugin / flavor 机制
- [plugins/rex-tree/README.md](../rex-tree/README.md) —— 另一个 Rex Lua 插件（浮层文件树），写法可对照
- [../../README.md](../../README.md) —— 目录结构与命名规范
