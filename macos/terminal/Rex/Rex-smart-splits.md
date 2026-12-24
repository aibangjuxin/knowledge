# Rex × Neovim：smart-splits 打通窗口网格（安装 + 使用）

> **要解决的问题**：Rex 里有多个 pane，Neovim 里又有多个 window，**两套窗口各管各的**，按 `<C-h>` 只会在 Neovim 内部跳，跳到边界就没了。
>
> 结论先给：装上 **smart-splits.nvim v3 + smart-splits-backend-rex**，Neovim 的 window 和 Rex 的 pane 就被当成**同一个网格**——
> 在 Neovim 里按 `<C-h>` 到了左边界，会自动跳到左边相邻的 Rex pane；反过来在 Rex 里按 `<C-h>` 也能进 Neovim 的左边 window。
>
> 关联文档：[README.md](./README.md)（Rex 笔记索引）· [Rex-Kitty-Graphics.md](./Rex-Kitty-Graphics.md)（Rex 图形能力）

---

## 〇、一句话结论

| 问题 | 答案 |
| --- | --- |
| 装在哪 | **两端都要装**：Neovim 端（lazy.nvim 插件）+ Rex 端（`.config/rex/init.lua` 注册 action） |
| Neovim 端装什么 | `smart-splits.nvim` `v3.0.0` + `rawnly/smart-splits-backend-rex`（后者是前者的 backend） |
| Rex 端装什么 | 仓库 clone 到 `~/.local/share/rex/plugins/smart-splits-backend-rex`，在 `~/.config/rex/init.lua` 里 `dofile(...).setup({})` |
| 谁负责跨端移动 | backend 是个**薄封装**，调 `rex do -e <script>` 让 Rex 服务端执行 `rex.session.focus_direction` / `rex.session.resize_pane` |
| 怎么验证 | `:checkhealth smart-splits` 全绿；`rex config check` 显示 `actions: 2` |
| 最大的坑 | **macOS Option 必须发成 Alt**，否则 `<A-h>` 在 Neovim 里永远不触发（详见 §5.1） |
| 第二个坑 | Rex 端的 `ctrl+h/j/k/l` 绑定会**拦掉所有面板**的这些键，shell 里的 `ctrl+h` 会失效（详见 §5.2） |

---

## 一、原理：backend 到底做了什么

`smart-splits.nvim` v3 把"多路复用器（mux）"抽象成 backend 协议，Neovim 只管发"往左/往右移动、缩放"，
**具体怎么落到 Rex 的 pane 上，取决于挂的哪个 backend**。

`smart-splits-backend-rex` 的实现思路很直接：**Rex 开的每个终端里 `PATH` 上都有 `rex`，并且设了 `REX_BLOCK`**，
所以 CLI 天生就知道"自己所在的那个 pane"是谁，不需要额外配置。

| smart-splits 的动作 | backend 转成的 Rex 调用 |
| --- | --- |
| `detect()` | `REX_BLOCK` 有值 + `rex` 可执行 |
| `move(direction)` | `rex do -e <script>` → `rex.session.focus_direction` |
| `move(direction, { at_edge = 'wrap' })` | 同上，脚本里带 `wrap = true` |
| `move(direction, { at_edge = 'split' })` | `rex split --split=<right\|left\|above\|below>` |
| `resize(direction, { amount })` | `rex do -e <script>` → `rex.session.resize_pane` |

两个容易忽略的细节（源码注释里写明的）：

- `rex focus` **即使已经在布局边缘也会 exit 0**，所以"移动"不能直接用 `rex focus`；
  backend 改成跑一小段 Lua，比较 session 的 structural revision 前后是否变化，没变就返回 `false`，让 smart-splits 核心去处理边缘情况。
- `resize` **不需要 Rex app 或 Remote Control**，所以多端连着也能用；`amount` 会按 block 尺寸把"格子数"换算成比例，
  同轴上的嵌套分割会一起调整，保证其它 pane 不变形。窗口被 zoom 时 resize 不生效。

---

## 二、Neovim 端安装

### 2.1 新建插件声明

文件：`~/.config/nvim/lua/plugins/smart-splits.lua`

```lua
-- smart-splits.nvim v3 with the Rex backend.
-- The backend moves between Neovim windows and Rex panes as one grid.
-- Verify with: :checkhealth smart-splits
return {
  "smart-splits-nvim/smart-splits.nvim",
  version = "^3.0.0",
  dependencies = {
    {
      "rawnly/smart-splits-backend-rex",
      opts = {
        -- bin = "rex",     -- name or path of the rex executable
        -- timeout = 2000,  -- ms to wait for a rex command
      },
    },
  },
  opts = {
    mux = {
      backend = "smart-splits-backend-rex",
    },
  },
  keys = function()
    local ss = require("smart-splits")
    return {
      { "<C-h>", ss.move_cursor_left },
      { "<C-j>", ss.move_cursor_down },
      { "<C-k>", ss.move_cursor_up },
      { "<C-l>", ss.move_cursor_right },
      { "<A-h>", ss.resize_left },
      { "<A-j>", ss.resize_down },
      { "<A-k>", ss.resize_up },
      { "<A-l>", ss.resize_right },
    }
  end,
}
```

要点：

- `version = "^3.0.0"` —— v3 才有 `mux.backend` 这套接口，v1/v2 不一样。
- `opts.mux.backend` 指向 backend 插件名，`smart-splits.nvim` 会去 runtimepath 里找 `smart-splits-backend-rex`。
- `keys` 用的是 `require("smart-splits")` 的函数，**不是** `smart-splits-lual`（那是 v1 老插件）。
- LazyVim 默认把 `<C-h>` 之类映射成"切换窗口"，这里会**被覆盖掉**（`lua/plugins/` 里的 spec 在 `lazyvim.plugins` 之后加载）。

### 2.2 安装并锁定版本

```bash
# 安装 / 更新 / 同步全部插件
nvim --headless "+Lazy! sync" +qa

# 确认装上了、版本对不对
ls ~/.local/share/nvim/lazy | grep -i smart
grep -i smart ~/.config/nvim/lazy-lock.json
cd ~/.local/share/nvim/lazy/smart-splits.nvim && git describe --tags   # 期望 v3.0.0
```

装好后 `lazy-lock.json` 里会多两行：

```json
"smart-splits-backend-rex": { "branch": "master", "commit": "66b483d6b04adddc0dc6341adb81396c64e8f1d5" },
"smart-splits.nvim": { "branch": "master", "commit": "5fd4fe53c2df2009e689f61511e3c474a9eccbaf" },
```

---

## 三、Rex 端安装

### 3.1 取代码

Rex 端的 module 在仓库的 `rex/lua/smart-splits-rex/init.lua`，**不在** Neovim 插件的 runtimepath 里，
所以 Neovim 装一遍还不够，Rex 服务端也得有一份。

```bash
mkdir -p ~/.local/share/rex/plugins
cd ~/.local/share/rex/plugins
git clone --depth 1 https://github.com/rawnly/smart-splits-backend-rex.git
```

> 用 `--depth 1` 是为了省空间；代价是这份 clone **不能直接 `git pull`**（浅克隆无上游历史）。
> 需要更新时删掉重 clone，或者 `git fetch --unshallow`。

### 3.2 写 Rex 配置

Rex 每个账号读一个 `init.lua`：路径是 `$XDG_CONFIG_HOME/rex/init.lua`，
macOS / Linux 上默认 `~/.config/rex/init.lua`（也可以用 `REX_CONFIG` 环境变量指定别的路径）。

文件：`~/.config/rex/init.lua`

```lua
-- Rex configuration (loaded by the Rex server; reload with: rex config reload)
--
-- smart-splits-backend-rex: registers the smart_splits_focus / smart_splits_resize actions.
-- It registers actions only; key bindings are configured below.

local backend = os.getenv('HOME') .. '/.local/share/rex/plugins/smart-splits-backend-rex'
dofile(backend .. '/rex/lua/smart-splits-rex/init.lua').setup({ resize_amount = 3 })

-- Key bindings. These are intercepted by Rex in every pane, so pick keys you are
-- willing to reserve. Remove a line to give the key back to the terminal app.
for key, direction in pairs({ h = 'left', j = 'down', k = 'up', l = 'right' }) do
  rex.bind('ctrl+' .. key, 'smart_splits_focus', { direction = direction, key = 'ctrl+' .. key })
  rex.bind('alt+' .. key, 'smart_splits_resize', { direction = direction, key = 'alt+' .. key })
end
```

这段配置干两件事：

1. `setup({ resize_amount = 3 })` —— **只注册 action，不注册任何键位**。
   注册出来的两个 action：
   - `smart_splits_focus`：参数 `direction`（`left|right|up|down`）、可选 `key`
   - `smart_splits_resize`：参数 `direction`、可选 `amount`、可选 `key`
2. `rex.bind(...)` —— 把键绑到上面两个 action 上。**这一步是可选的**，见 §3.4。

### 3.3 让服务端重新读配置

```bash
rex config check     # 看解析结果：bindings / actions 数量
rex config reload    # 生效（会打印 generation: N）
```

期望输出：

```
path: /Users/lex/.config/rex/init.lua
exists: yes
bindings: 8
actions: 2
...
generation: 2
```

也可以直接确认 action 已经注册到服务端：

```bash
rex actions | head
# NAME                     TITLE                        ARGS
# smart_splits_focus       Smart Splits: Focus Pane     direction, key?
# smart_splits_resize      Smart Splits: Resize Pane    direction, amount?, key?
```

### 3.4 键位绑定的取舍（重要）

Rex 的键绑定**在终端看到按键之前就拦截**，所以：

- **绑了 `ctrl+h/j/k/l`**：Rex 端移动 pane 可以了，但**普通 shell 里的 `ctrl+h`（zsh 后退删词）会失效**。
- **不绑**：Neovim 端照样能用（backend 自己调 `rex` CLI 移动 pane），只是**从非 Neovim 的 pane 里没法用 `ctrl+h` 跳到 Neovim**。

action 内部会根据**前台进程是不是 Neovim** 决定行为：

- 前台是 Neovim → 把 `key` **转发给 Neovim**（`rex.client.queue('pane.send_key', ...)`），
  于是 Neovim 收到 `ctrl+h` 后，smart-splits 先在 window 之间移动，到边缘再交给 backend 跳 pane。
- 前台不是 Neovim → 直接 `rex.session.focus_direction` 移动 Rex pane。

> 转发和 resize 走 `rex.client.queue`，**需要有一个 app 类型的客户端连着**（`rex client list` 里能看到），纯 CLI 连不上时这些动作会失败。

### 3.5 用 Amber 管理（可选）

[Rex Amber](https://github.com/rawnly/amber) 是 Rex 的插件管理器。装好 Amber 后，在 Rex 配置里：

```lua
local amber = dofile(os.getenv('HOME') .. '/.local/share/rex/amber/amber.lua')
amber.setup({
  plugins = {
    {
      'rawnly/smart-splits-backend-rex',
      main = 'smart-splits-rex',
      ---@type SmartSplitsRexOptions
      opts = { resize_amount = 3 },
    },
  },
})
```

然后**显式安装**（Amber 不会在配置加载/check 时自动装）：

```bash
rex config check
rex config reload
rex do amber_install plugin=rawnly/smart-splits-backend-rex
rex config reload
```

- 更新：`rex do amber_update plugin=rawnly/smart-splits-backend-rex`，之后 `rex config reload`
- 回滚到锁定 commit：`rex do amber_restore plugin=rawnly/smart-splits-backend-rex`，之后 `rex config reload`
- 开发期可以写 `path = '/absolute/path/to/smart-splits-backend-rex'`（路径必须在 **Rex 服务端**那台机器上；Amber 只 load，不 install / 不锁 commit）

---

## 四、验证

### 4.1 Neovim 侧：checkhealth

```
:checkhealth smart-splits
```

全绿的期望输出：

```
smart-splits:                                                               ✅

smart-splits.nvim ~
- ✅ OK Neovim 0.12.6
- ✅ OK config is valid
- move.at_edge: "wrap"
- resize.amount: 3
- ✅ OK log file: ~/.local/state/nvim/smart-splits.log

smart-splits.nvim: backends ~
- supported protocol version range: 3.0.0 - 4.0.0
- ✅ OK smart-splits-backend-rex: in use, protocol version 3.0.0

smart-splits.nvim: backend 'smart-splits-backend-rex' ~
- ✅ OK `rex` executable found
- ✅ OK Running inside a Rex terminal
- ✅ OK Connected to Rex server 1.0.1
```

注意 `Running inside a Rex terminal` 这一条：**只有在 Rex 开的终端里跑 nvim 才会 OK**，
在普通 Terminal.app 里跑会失败（因为没有 `REX_BLOCK`）。

无头模式下想把结果落盘：

```bash
nvim --headless "+checkhealth smart-splits" "+silent! w! /tmp/ss-health.txt" +qa
sed -e 's/\x1b\[[0-9;]*m//g' /tmp/ss-health.txt
```

### 4.2 映射是否被覆盖

```bash
nvim --headless "+lua print(vim.inspect(vim.fn.maparg('<C-h>','n')))" +qa
# 期望指向 smart-splits.nvim 的 lua 文件，而不是 LazyVim 默认的窗口切换
```

### 4.3 手动验收

在 Rex 里开两个 pane，都跑 `nvim`：

1. 在 pane A 的 Neovim 里开两个 window（`<C-w>v`），按 `<C-h>`：应先在两个 window 之间跳；
2. 再按一次 `<C-h>`：应**跳出 Neovim**，焦点落到 Rex 的相邻 pane；
3. 在 Rex 的空 pane 里按 `<C-h>`：焦点应落到 Neovim 那边。

---

## 五、故障排查

### 5.1 macOS：Option 必须发成 Alt（最容易踩）

macOS 上默认按 Option+h 打出来的是 `˙`，**不是** Alt+h，所以 Neovim 的 `<A-h>` 永远不触发。

- 自检：`nvim` 里执行 `:lua print(vim.fn.getcharstr())`，然后按 Option+h，**应该打印 `<M-h>`**；
  打印 `˙` 就是没配成。
- 修法：在 **Rex 客户端**的键盘设置里把 Option 键设为发送 `Esc+`（或等价项），而不是 Unicode 字符。
- 补充：`<A-h>` 这些**不需要**在 Rex 端绑键就能缩放——Rex 会把没绑定的键透传给终端，
  smart-splits 收到后在窗口贴边时才调 backend 去缩放 Rex pane。

### 5.2 Rex 端的键绑定抢走了 shell 的按键

现象：shell 里按 `ctrl+h` 没反应（zsh 的"向后删词"没了）。

原因：Rex 的 `rex.bind` **在终端之前拦截**，所有 pane 一律生效。

修法：编辑 `~/.config/rex/init.lua`，删掉对应那行，再 `rex config reload`。
想彻底不抢，把整个 `for` 循环删掉即可——Neovim 端的功能不受影响（见 §3.4）。

### 5.3 `checkhealth` 说不在 Rex 终端里

- 在 Rex 的 pane 里跑 nvim，而不是在 Terminal.app / iTerm 里；
- 或者环境变量被清了：`REX_BLOCK` 必须由 Rex 设置并透传进来。

### 5.4 `rex` 命令找不到

backend 默认 `bin = 'rex'`，靠 `PATH`。Rex 客户端会把它放进终端的 `PATH`；
手动跑 nvim（不在 Rex 里）就找不到。把可执行文件的绝对路径写进插件 `opts.bin`。

### 5.5 resize 没反应

- 窗口被 **zoom** 了（放大状态下不能 resize）；
- 没有 app 类型客户端连着（`rex client list` 看不到 app 客户端）；
- `<A-h>` 本身没发成 Alt（见 §5.1）。

### 5.6 Rex 端 `dofile` 报找不到文件

`~/.config/rex/init.lua` 里的路径要和 §3.1 clone 的位置一致。
先在**服务端那台机器**上 `ls` 一下；同时注意 `os.getenv('HOME')` 在服务端进程里指向谁的 HOME。

---

## 六、卸载 / 回滚

### 6.1 Neovim 端

```bash
rm ~/.config/nvim/lua/plugins/smart-splits.lua
nvim --headless "+Lazy! clean" +qa      # 清掉不再被 spec 引用的插件目录
```

### 6.2 Rex 端

```bash
# 删掉注册与绑定
rm ~/.config/rex/init.lua
rex config reload

# 删掉 clone
rm -rf ~/.local/share/rex/plugins/smart-splits-backend-rex
```

### 6.3 只回滚某一侧

- 只回滚 **Rex 端**（保留 Neovim 里的 smart-splits）：删 `~/.config/rex/init.lua` 后 `rex config reload`。
  Neovim 里的 `<C-h>` 仍能在**自己 window 之间**跳，但到边缘就不会跳 Rex pane 了。
- 只回滚 **Neovim 端**（保留 Rex 的键位）：删 `lua/plugins/smart-splits.lua` 后 `Lazy! clean`；
  Rex 端的 `ctrl+h/j/k/l` 仍然移动 pane。

---

## 七、版本与前提

| 项 | 版本 / 值 |
| --- | --- |
| `smart-splits.nvim` | v3.0.0（commit `5fd4fe5`） |
| `smart-splits-backend-rex` | commit `66b483d` |
| backend 协议版本 | 3.0.0（smart-splits 支持 3.0.0 - 4.0.0） |
| Neovim | 0.12.6（LazyVim + lazy.nvim） |
| Rex Server | 1.0.1，配置 `~/.config/rex/init.lua` |
| 平台 | macOS（Option/Alt 差异见 §5.1） |

安装时的实际 commit 已写进 `~/.config/nvim/lazy-lock.json`；
Rex 端那份 clone 的 commit 用 `git -C ~/.local/share/rex/plugins/smart-splits-backend-rex rev-parse HEAD` 查。
