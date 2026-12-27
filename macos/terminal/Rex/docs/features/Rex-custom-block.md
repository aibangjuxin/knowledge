# Rex 的 block 机制：什么才是「custom block」

> 一句话：**Rex 里没有叫 "custom block" 的功能项**；所谓「自定义 block」，
> 真正指的是——**你写一个 Rex Lua 插件，注册自己的 action / 快捷键，
> 再用 `rex.session.new_split` + `rex.layout.block{ flavor = ... }`
> 在会话里开出一个自定义面板**（flavor 可以复用内置的 shell creator，
> 也可以由服务端 block plugin 声明新的 creator）。
>
> 本文：概念澄清 → 插件机制 → 一个能跑的完整实例（pi 会话 token 实时面板）。

---

## 一、先排掉误解：Rex 没有 "custom block" 这个东西

| 检索位置 | 结果 |
| --- | --- |
| `rex actions` / `rex keymap` / `rex config check` | 没有任何 "custom block" 条目 |
| Rex.app / Rex Server 二进制字符串 | "custom" 只出现在 **SSH agent socket 路径**配置（`remoteHosts.ssh.agent = custom-path`），与 block 无关 |
| `rex block types --json` | 只有 5 个**内置** flavor，且 `plugin` 字段全为 `null`（说明本机没装服务端 block plugin） |
| 官方文档（`llms-full.txt`） | 概念词是 **block / block creator / plugin**，没有 custom block |

**结论**：custom 是二进制里的噪音词；Rex 真正可扩展的入口叫 **plugin**。

---

## 二、三层概念（搞清这层，后面都是照抄）

| 概念 | 含义 |
| --- | --- |
| **block** | 会话里的一个窗格/容器，终端、文件树、浮层都是 block |
| **block creator** | 能创建某类 block 的「flavor」，带一套 options schema 和 block methods |
| **plugin** | 提供扩展的两条路：① 客户端 **Lua 插件**（`~/.config/rex/init.lua`）② 服务端 **block plugin**（提供新的 creator + block methods） |

### 内置 creator（本机 `rex block types` 实测）

```text
FLAVOR                                  TITLE          DESCRIPTION
com.superlogical.fs.fs                  Filesystem     以 block 所在机器的文件系统为接口
com.superlogical.onboarding.onboarding  Onboarding     初始设置引导
com.superlogical.terminal.shell         Shell          跑用户 shell 或指定命令的终端
com.superlogical.tunnel.dial            Dial tunnel    类似 ssh -L
com.superlogical.tunnel.listen          Listen tunnel  类似 ssh -R
```

### 服务端 block plugin（进阶，本机未装）

- Rex Server 支持 `--block-plugin-reload` 参数；
- 插件被 server 加载/重启时会发 `server.plugin_restart`、`plugins_changed` 事件；
- 插件加载失败时，block 会带上 `plugin_crashed` 之类的可用性原因；
- 客户端通过 `block_creator.list` 拿到 creator 列表，**creator 名字里的 `plugin` 字段**指明它属于哪个插件。

> 日常需求（开个面板、绑个键、读个终端）**不需要**写服务端插件，
> 客户端 Lua 插件 + 复用 `com.superlogical.terminal.shell` 这个 creator 就够了。

---

## 三、Lua 插件怎么加载、怎么管

### 加载

Rex 客户端启动时执行 `~/.config/rex/init.lua`。典型写法：

```lua
local rex_plugins = os.getenv("HOME") .. "/git/knowledge/macos/terminal/Rex/plugins"
dofile(rex_plugins .. "/pi-usage/pi-usage.lua").setup{}
```

### 常用命令

```bash
rex config reload      # 重新加载 init.lua（改完必做）
rex config check       # 自检：bindings / actions / modes / settings 数量，配置报错会在这里暴露
rex keymap             # 看所有快捷键及其来源文件:行号
rex actions            # 看所有 action
rex block types        # 看当前可用的 creator / flavor
rex do <action>        # 以脚本方式触发一个 action（无按键上下文）
rex capture            # 抓当前屏幕内容
```

> ⚠️ 本机踩过的坑：`init.lua` 里 rex-tree 的路径失效（文件挪进 `plugins/` 后没改），
> 导致**整份配置加载失败**（`rex config check` 报 "The file failed before it finished"），
> 所有快捷键一起失效。**改完 init.lua 一定先跑 `rex config check`。**

---

## 四、完整实例：pi 会话 token 实时面板（一个"自定义 block"）

> 源码：[pi-usage.lua](../../plugins/pi-usage/pi-usage.lua) ·
> 面板脚本：[pi-usage.py](../../plugins/pi-usage/pi-usage.py) ·
> 使用说明：[plugins/pi-usage/README.md](../../plugins/pi-usage/README.md)

### 骨架

```lua
local TERM   = "com.superlogical.terminal"
local FLAVOR = "com.superlogical.terminal.shell"
local LABEL  = "pi-tokens"          -- 面板的 label，用来事后找回它

-- 1) 注册 action（能被快捷键和 rex do 调）
rex.action{
  name = "pi_usage_panel",
  title = "Pi: Token Usage Panel",
  description = "Toggle the live token-usage panel next to the focused pane",
  run = function(ctx)
    return toggle_panel(ctx)
  end,
}

-- 2) 绑快捷键
rex.bind("ctrl+alt+u", "pi_usage_panel")

-- 3) 开面板：在当前聚焦窗格右边开一个 shell block，跑我们的脚本
local res = rex.session.new_split{
  session_id = ctx.session_id,
  anchor_id  = focused_block_id(ctx),   -- 从 ctx 或 rex.session.view() 拿
  direction  = "horizontal",
  side       = "after",
  ratio      = 0.68,                    -- 「前一块」的占比 → 面板拿剩下的 0.32
  focus      = false,
  layout = rex.layout.block{
    flavor = FLAVOR,
    label  = LABEL,
    options = {
      command = { "/bin/sh", "-c", "exec ~/.local/bin/pi-usage --interval 2" },
      cwd     = cwd,
      -- "none" = 直接跑命令，不走 login shell、不加载启动脚本
      shell   = "none",
      -- 脚本退出时窗格跟着关（这是面板能被快捷键关掉的前提）
      exit    = { on_completion = true, quick_exit_threshold_ms = 1000 },
    },
  },
}

-- 4) 关面板：按 label 找回来再关
rex.call("block.close", { session_id = session_id, block_id = block_id })
```

### 关键点

1. **flavor 可以直接复用内置的 shell creator**——「自定义」的是
   *标签、命令、位置、行为*，不是必须写服务端插件。
2. **label 是面板的身份证**：server 重启后插件的内存态就没了，
   必须靠 `rex.session.list_blocks` 按 `label == "pi-tokens"` 把遗留面板捞回来，
   否则 toggle 会开出第二个面板。
3. **ratio 语义容易反**：它是 **before（anchor）那一块**的占比。
4. **action 有 ctx，`rex do` 没有**：脚本触发时 `ctx.block_id` 为空，
   要用 `rex.session.view()` 找当前聚焦的 block 兜底。
5. **cwd 要跟着 shell 的 `cd` 走**：用
   `rex.block.call(TERM, "list_dir", { block_id = ... })`（不带 path 即问 block 自己），
   `pwd` 只作兜底。
6. **`options.exit` 决定窗格什么时候消失**：
   - `on_completion = false`（默认）：命令跑完**窗格留着**，输出定格，可继续看；
   - `on_completion = true`：命令一退出**窗格自动关**——想做成「按个键就消失」的
     面板（像 mdview 预览窗格）必须用这个；
   - `quick_exit_threshold_ms = 1000`：命令在 1 秒内挂掉也关窗格，避免留空壳。
7. **`options.shell = "none"`**：直接执行 argv，不经过 login shell。
   省掉启动脚本的开销与它们打印的杂字符（面板第一屏最容易被这些字符污染）。
8. **面板内容可以任意扩展**：面板只是个 shell block，脚本想显示什么都行。
   现在的 `pi-usage.py` 就同时显示了 **pi 会话 token 用量** 和 **MiniMax general 配额余量**
   （后者由后台线程拉 HTTP，token 过期时退回 `mmx quota show --output json` 兜底，
   网络慢不会卡住面板刷新）。
9. **面板内的快捷键关闭**：Rex 层面没给 shell block 绑 `ctrl+q`，键会落到窗格的 pty。
   但 `Ctrl+Q` 是 XOFF 流控字符，默认会被 tty 吞掉，脚本必须先
   `tcsetattr` 关掉 `IXON`（`tcgetattr()` 返回值的**下标 0** = input flags），
   再 `ICANON|ECHO`（下标 3 = local flags），才能自己收到按键。
   收到 `q` / `Ctrl+Q` / `Esc` 后退出脚本，配合 `exit.on_completion=true` 窗格即消失。

---

## 五、API 速查（写插件时用得到）

| API | 用途 | 备注 |
| --- | --- | --- |
| `rex.action{name=..., run=function(ctx) end}` | 注册一个动作 | `ctx` 含 `session_id` / `block_id` |
| `rex.bind("ctrl+alt+u", "action_name")` | 绑快捷键 | 也可用 `rex.bindings{ action = ... }` |
| `rex.mode("resize", { exclusive = true })` | 切换输入模式 | 独占模式 |
| `rex.session.new_split{...}` | 开分屏 | `anchor_id` / `direction` / `side` / `ratio` / `layout` |
| `rex.layout.block{ flavor=..., label=..., options=... }` | 描述一个 block 布局 | `options.command` 是 argv 数组；`options.shell="none"` 不走 login shell；`options.exit.on_completion` 决定退出后窗格是否自动关 |
| `rex.layout.horizontal(ratio, a, b)` | 组合多个 block | 也可 `vertical` |
| `rex.block.call(TERM, "list_dir", { block_id=... })` | 调 block method | 读 cwd / 读目录 / 终端尺寸 |
| `rex.session.list_blocks{ session_id=... }` | 列出会话里的 block | 用来按 label 找回面板 |
| `rex.session.view()` | 取当前视图（窗口、焦点 block） | `rex do` 无 ctx 时的兜底 |
| `rex.call("block.close", { session_id=..., block_id=... })` | 关 block | 核心方法 |
| `rex.exec{ argv = {...} }` | 跑一条命令 | Lua 里**没有** `os.execute` / `io.popen` |
| `rex.mode` / `rex.layout.*` | 见上 | — |

---

## 六、怎么验证自己造的东西

```bash
rex config check                                   # 配置加载成功？
rex keymap | grep pi_usage                        # 快捷键在不在
rex actions | grep pi_usage                       # action 在不在
rex do pi_usage_panel                             # 触发一次（返回 JSON: opened / closed）
```

读回面板内容（**必须带 session_id**）：

```bash
rex api call -s <session_id> com.superlogical.terminal.format \
  '{"block_id":"block:xxxx","format":"text"}'
```

两个常见报错：

| 报错 | 原因 |
| --- | --- |
| `decoding args for "session.list_blocks": session_id is required (status=400 code=bad_request)` | 忘了 `-s <session_id>` |
| `API method "com.superlogical.terminal.read" not found` | 没有 `read` 方法，终端内容用 `com.superlogical.terminal.format` |

---

## 七、坑位清单

1. **`init.lua` 一处语法错 = 全部快捷键失效**，改完先 `rex config check`。
2. **`rex do` 触发的 action 没有 `ctx.block_id`**，要靠 `rex.session.view()` 兜底。
3. **`ratio` 是 anchor 的占比**，不是新面板的占比。
4. **面板要靠 label 找回**，否则开关会变成"越开越多"。
5. **Lua 5.1 环境**：有 `io` / `os` 但**没有** `io.popen` / `os.execute`，跑命令一律用 `rex.exec` 或直接开一个 shell block。
6. **shell block 的环境很干净**：PATH 里常常没有 homebrew，脚本里要找绝对路径或自带回退。

---

## 八、延伸阅读

- [plugins/pi-usage/README.md](../../plugins/pi-usage/README.md) —— 本文的实例，完整用法与排错
- [plugins/pi-usage/DEVELOPMENT.md](../../plugins/pi-usage/DEVELOPMENT.md) —— 该实例的**开发与调试文档**：API 清单、自动化验证、坑位与扩展指南
- [Rex-block-new-exploration.md](./Rex-block-new-exploration.md) —— 接着本文往下走：`rex block new` / `session.new_block` 的四层「造 block」地图、本机实测与能做的新功能清单
- [plugins/rex-tree/README.md](../../plugins/rex-tree/README.md) —— 另一个 Lua 插件：浮层文件树
- [Rex-directory-tree.md](./Rex-directory-tree.md) —— 用脚本 + `session.new_split` 开面板（不用插件也能开）
- [Rex-smart-splits.md](./Rex-smart-splits.md) —— Neovim 与 Rex 窗格合成一张网格（已停用）
