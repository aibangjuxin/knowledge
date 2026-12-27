# Rex「造 block」全景：`rex block new` 到底能做什么

> 写给：**想在 Rex 里开新窗格 / 做新面板 / 想写自己的 block 类型**的人。
> 结论先行：
>
> 1. **pi-usage 面板不是用 `rex block new` 实现的**——它是**客户端 Lua 插件**，
>    复用**内置**的 `com.superlogical.terminal.shell` 这个 flavor，
>    靠 `rex.session.new_split` + `rex.layout.block{}` 开分屏。
>    它**没有**创造新的 block 类型。
> 2. `rex block new` 是 **Rex 1.1** 才有的 CLI 命令；**本机 1.0.1 上它没实现**，
>    但它背后的 API（`session.new_block`）**是通的**，本机已实测跑通全流程。
> 3. 真正能"创造新 block 类型"的是 **block plugin**（1.1 preview，服务端）
>    和**纯 Lua 自定义 block**（1.1 preview.2，实验性、未文档化）。
>
> 本文：概念地图 → 本机实测 → 能做的功能清单 → 落地路线 → 验证手册。

---

## 一、先回答你的问题：pi-usage 是"怎么造 block"的

### 1.1 它走的是哪条路

```text
~/.config/rex/init.lua
  └─ dofile(...).setup{}          →  pi-usage.lua（客户端 Lua 插件）
        ├─ rex.action{ pi_usage_panel / open / close }
        ├─ rex.bind("ctrl+alt+u", "pi_usage_panel")
        └─ rex.session.new_split{ session_id, anchor_id, direction, side, ratio,
        │                          layout = rex.layout.block{
        │                              flavor  = "com.superlogical.terminal.shell",  ← 内置 flavor
        │                              label   = "pi-tokens",
        │                              options = { command = {...}, shell = "none",
        │                                          exit = { on_completion = true } } } }
        ▼
     session 里多出一个 **shell 类型的窗格**，pty 里跑 pi-usage.py
```

关键点：

| 维度 | pi-usage 的做法 | 是不是"新 block 类型" |
| --- | --- | --- |
| block 的**类型（flavor）** | 复用内置 `com.superlogical.terminal.shell` | ❌ 不是 |
| block 的**内容** | 自己写的 Python 脚本 + 参数 | — |
| block 的**身份** | `label = "pi-tokens"` | — |
| 扩展点 | **客户端 Lua 插件**（`rex.action` / `rex.bind` / `rex.session.*`） | — |

所以：**它是一个"用现成 block 类型装出来的自定义面板"**，
而不是"用 `rex block new` 造出来的新 block"。

### 1.2 三种"造 block"别混了

| 说法 | 指什么 | pi-usage 属于？ |
| --- | --- | --- |
| **开一个窗格** | 在会话里多一个 block（任何 flavor 都行） | ✅ 就是这个 |
| **用新 flavor 开窗格** | `rex block new FLAVOR`，FLAVOR 可能是别人写的插件提供的 | ❌ |
| **创造一种新 flavor** | 写 **block plugin**（服务端）或纯 Lua `rex.block_type` | ❌ |

---

## 二、「造 block」的四层地图

| 层 | 手段 | 需要的版本 | 本机（1.0.1）状态 | 能力 |
| --- | --- | --- | --- | --- |
| **L1** | `rex.session.new_split` + `rex.layout.block{}`（客户端 Lua） | 1.0 就有 | ✅ **pi-usage 就在这层** | 复用内置 flavor 开窗格，任意命令、任意位置比例 |
| **L2** | `rex block new FLAVOR [OPTIONS]`（CLI）/ `session.new_block`（API） | CLI 要 1.1；API 1.0 就有 | ⚠️ **CLI 未实现**，API ✅ 已实测 | 从**任何已注册的 flavor** 建块，可指定 host |
| **L3** | **block plugin**（服务端，`rex.plugin`） | 1.1 preview.1 | ❌ 未装 | 提供**新 flavor** + 自己的 methods/actions |
| **L4** | **纯 Lua 自定义 block**（`rex.block_type` + `rex.tui`） | 1.1 preview.2（实验性、官方明说"还没写文档"） | ❌ | 用 Lua 画原生终端 UI（列表/文本框/换行文本/按键提示/图片） |

> L3/L4 的官方描述见 changelog（<https://superlogical.com/rex/changelog>），
> 官方文档站**至今没有**对应的 Block Plugins 页面——所有细节只存在于 changelog 里。

---

## 三、`rex block new` 的语义（官方 CLI，1.1）

```bash
rex block new [flags] FLAVOR [OPTIONS]
```

- **FLAVOR**：来自 `rex block types` 的全名（如 `com.superlogical.terminal.shell`）。
- **OPTIONS**：JSON 对象；可以直接给、`@path` 读文件、`-` 读 stdin；省略则用 creator 默认值。
  → `rex block types --json` 能看到每个 flavor 的 `options_schema` 和 methods 的 input/output schema。
- **位置**：默认在**当前聚焦块右侧**开分屏。
- **flags**：

| flag | 作用 |
| --- | --- |
| `--split DIRECTION` | `right`（默认）/ `left` / `above` / `below` |
| `--ratio PCT` | 新块占的百分比（默认 50） |
| `-b, --block BLOCK` | 换锚点（默认当前聚焦块） |
| `-s, --session` / `-w, --window` | 指定会话/窗口 |
| `-H, --host HOST` | 块跑在 server 的另一台 host 上，但**显示在你这个 session** |
| `--label TEXT` | 给块起名字（= 我们说的 label） |
| `--focus` | 默认 true；`--focus=false` 保留焦点 |
| `--json` | 打印完整回复 |

官方例子：

```bash
rex block new com.example.notes.page
rex block new com.example.notes.page '{"file":"todo.md"}'
rex block new --split=below --ratio 30 com.example.notes.page @notes.json
rex block new -b editor --split=left --label notes com.example.notes.page
rex block new --host studio com.example.notes.page          # 块跑在另一台机器，显示在本 session
```

> 官方特意提醒：**要开终端请用 `rex split`**（它按当前目录起 shell，自带 `--cwd`/`--env` 等终端专属 flag）；
> `rex block new` 只发你给的 OPTIONS，更底层。

### 三条路的对照

| | `rex session.new_split`（L1，Lua） | `session.new_block`（L2，API） | `rex block new`（L2，CLI） |
| --- | --- | --- | --- |
| 建块时机 | 一次调用建 + 布局 + 落位 | 建块（detached），再 `session.move_block` 落位 | 建块 + 落位一条命令 |
| 能用内置 flavor | ✅ | ✅ | ✅ |
| 能用插件的新 flavor | ✅（只要 server 装了 plugin） | ✅ | ✅ |
| `options.shell="none"` 等终端专属选项 | ✅ **生效** | ⚠️ **实测不生效**（见 §四） | 视版本 |
| 适合场景 | 写插件、要精细控制 | 脚本自动化、CI | 手动敲命令 / shell 脚本 |

---

## 四、本机实测：API 版"造 block"全流程（1.0.1 就能跑）

> 本节全部是本机实测输出（rex 1.0.1）。session id 取自
> `rex block inspect <id>` 的 `session:` 字段。

### 4.1 `rex block new` 本机不可用

```bash
$ rex block new com.superlogical.terminal.shell '{"command":["/bin/sh","-c","echo hi"]}'
Error: command "rex block new" is not implemented
```

`rex block --help` 里**列得出**这个子命令（连 `new` 的 usage 都有），
但 1.0.1 的 CLI **没有实现**它——**别被 help 误导**。

### 4.2 走 API：建块 → 落位 → 读内容 → 关掉

```bash
SID=session:01a2b512-267c-7534-95a9-3a2d0ab849cf

# 1) 建块（detached，不占屏幕）
$ rex api call -s "$SID" session.new_block \
    '{"flavor":"com.superlogical.terminal.shell",
      "options":{"command":["/bin/sh","-c","echo rex-block-api-test; sleep 120"],
                 "shell":"none"},
      "label":"probe-test"}'
{"block_id":"block:01a2b690-f2fa-777a-9ca3-6580511f77fd","revision":286}

# 2) 落位：字段名是 anchor_block_id（不是 anchor_id！）
$ rex api call -s "$SID" session.move_block \
    "{\"session_id\":\"$SID\",\"block_id\":\"$BID\",
      \"anchor_block_id\":\"$ANCHOR\",
      \"direction\":\"horizontal\",\"side\":\"after\",\"ratio\":0.6}"
{"created_split_id":"split:01a2b691-1240-7a1d-8856-a8006bd9633b","revision":287}

# 3) 读块里的屏幕内容
$ rex api call -s "$SID" com.superlogical.terminal.format \
    "{\"block_id\":\"$BID\",\"format\":\"text\"}"
{"content":"Last login: Sun Dec 27 14:09:14 on ttys004\nYou have mail.\nrex-block-api-test"}

# 4) 关掉
$ rex api call -s "$SID" block.close "{\"session_id\":\"$SID\",\"block_id\":\"$BID\"}"
{"block_id":"block:01a2b690-f2fa-777a-9ca3-6580511f77fd","revision":291}
```

要点：

- `session.new_block` 只要求 `flavor`（少给会报
  `required: missing properties: ["flavor"]`），`options` / `label` 可选。
- 新建出来的块 `placement = "detached"`，**不落位就不显示**；
  `session.list_blocks` 里能看到它（带 label）。
- `session.move_block` **必须**给 `block_id` + `anchor_block_id`；
  写成 `anchor_id` 会报 `missing properties: ["anchor_block_id"]`。
- ⚠️ **本机 1.0.1：`options.shell = "none"` 经 API 建块时不生效**——
  实测内容里仍然有 login shell 的横幅（`Last login: ...` + `You have mail.`），
  而 `options.command` **是生效的**（命令跑起来了）。
  → **想要干净环境（无启动脚本杂字符），请走客户端 Lua 的 `rex.session.new_split` 路径**，
  pi-usage 就是这么做的。
- 收尾：别忘了 `block.close`。**detached 的块会留在 `session.list_blocks` 里**。

### 4.3 手上的牌：终端 block 的 20 个 methods / 15 个 events

`rex block inspect <block_id>` 实测输出里有这些（节选）：

| method | 用途（造新功能时会用到） |
| --- | --- |
| `format` | 取屏幕内容（text / HTML / escape 序列） |
| `list_dir` | 列目录（**相对路径按块自己的 cwd 解析**，能跟随 `cd`） |
| `download_begin` | 打开块所在机器的文件，取 `rex.data.bytes.v1` 数据流 ticket |
| `ports` | 列块内程序在听的 TCP 端口（dev server 探测神器） |
| `process` | 块内进程列表与退出情况 |
| `modes` | alternate screen / bracketed paste / mouse reporting 等终端模式 |
| `input_mode` | 输入是否回显 |
| `clipboard_read` | 读块内程序复制到剪贴板的文本 |
| `blob_read` | 取回上一次**太大**的结果（server 保留约 5 分钟） |
| `clear` | 清屏（还有同名 action `clear`） |
| `program_resume_records` | OSC 7577 记录的可恢复命令（可能含敏感信息，谨慎） |

---

## 五、用"造 block"能做的新功能

### A. 今天就能做（不升版本，L1/L2）

| # | 功能 | 怎么造 | 收益 / 备注 |
| --- | --- | --- | --- |
| A1 | **面板工厂**：任意脚本 → 一个可开关的窗格 | L1：`new_split` + `layout.block{flavor=shell, options.command=argv}` | pi-usage / treeview / mdview 都是这个模式，已验证 |
| A2 | **同源多实例**：多个窗格各带不同 `label` | L1 + `session.list_blocks` 按 label 找回 | 例如"左面板/右面板"、多个项目各自的树 |
| A3 | **仪表盘布局**：左树 + 中预览 + 右仪表 | L1：`rex.layout.horizontal/vertical(ratio, a, b)` 组合 | 一次开 3 个块，占比可控 |
| A4 | **事件驱动面板**（替代轮询） | L1：订阅 block 的 events（终端 block 有 15 个） | 面板按事件刷新，不靠 `--interval 2` 空转 |
| A5 | **窗格编排工具**：批量关 / 换位 / 放大 / 存档 | CLI：`rex block move/swap/zoom/capture/rename/close` | `capture --format=html` 可把窗格存成 HTML 快照 |
| A6 | **块内文件下载**：把窗格里的产物拉回本机 | `download_begin` → `rex.data.bytes.v1` 数据流 | `com.superlogical.fs` flavor 的 `download_begin` 同理 |
| A7 | **dev server 一键暴露**：发现块内端口并转发 | `ports` 方法 + `rex forward open` | 块里跑 `npm run dev`，端口直接映射到本机 |
| A8 | **自动化回归**：注入按键验证面板 | `com.superlogical.terminal.write`（参数要包在 `args` 里） | pi-usage 的 Ctrl+Q 测试就是这么做的 |
| A9 | **远程执行窗格**（1.1）：块跑在另一台机器，显示在本 session | 官方 `--host` | 本机 1.0.1 没有这个 flag |

### B. 升到 1.1 preview 后（官方新块 + 自定义插件）

官方在 1.1 里加的**内置块**，直接就能当"新 flavor"用：

| flavor | 是什么 | 对我们的用处 |
| --- | --- | --- |
| `com.superlogical.viewer.file` | 类 Quick Look：文本/hex/CSV/TSV 表格/JSON 着色/图片；能列 zip、tar、tar.gz 内容 | **mdview 的加速替代**：Markdown/JSON/CSV 不用再靠 terminal-browser |
| `com.superlogical.fs.browser` | 键盘/鼠标文件浏览器，支持重命名、拖放 | **rex-tree 的原生替代**：浮层树不再要自己写 |
| `open.handlers` 设置 | 决定各文件类型用哪个 flavor 打开 | 例：`rex.set("open.handlers.text/csv", "com.superlogical.viewer.file")` |

再加上 **block plugin**（L3）——自己声明新 flavor 与自己的 methods/actions，
官方示例口味是 `com.example.notes.page`。**我们可以自己写一套**：

| 设想 flavor | 形态 | 依赖 | 收益 | 风险 |
| --- | --- | --- | --- | --- |
| `com.lex.piusage` | 原生 token 面板：列表 + 进度条 + 按键提示 | L3 / L4 | 干掉 Python + termios hack（关面板不用再关 `IXON`），支持鼠标/键盘提示 | preview API 未文档化 |
| `com.lex.mdpreview` | Markdown 渲染块（可嵌图） | L3 / L4 | 比 terminal-browser 更快、可复用 `rex.text` 测宽 | 与 `viewer.file` 功能重叠 |
| `com.lex.palette` | 命令面板：模糊搜 actions / 文件 / 会话 | L3 / L4 | 一块面板统管所有入口 | 需要事件/索引数据源 |
| `com.lex.gitdiff` | 交互式 diff 审阅块（hunk 跳转、accept/reject） | L3 / L4 | 审代码不用离开终端 | 状态管理复杂 |
| `com.lex.logwatch` | 日志 tail 块（`rex.fs` + `rex.exec`） | L3 | 多源日志聚合 | 需要 `rex.after` / `rex.sleep` 心智模型 |
| `com.lex.snapshot` | 抓当前窗口快照并存档 | L2 + `rex block capture --format=html` | 工单/复盘留证 | 无 |

### C. 纯 Lua 自定义 block（L4）能省掉什么

1.1 preview.2 的 `rex.tui` 提供：**列表、文本框、自动换行文本、按键提示、图片**。
配套 API：`rex.after(0, fn)`（server 启动与每次 reload 后各跑一次）、`rex.sleep`
（只暂停当前 action，按键仍可用）、`rex.time_left()`、`rex.fs`（读/列/写文件）、
`rex.text`（按终端字符测宽/截断）、`rex.time`、`rex.lock`、`rex.json.array`。

对 pi-usage 的直接影响：

- 现在的面板是「shell block + Python 脚本 + 自己管 termios」，**关面板必须先关 `IXON`**，
  还得自己处理 `Esc` 的转义序列歧义；
- 换成 L4 原生块后：面板是**结构化 UI**，按键提示写在界面上，退出就是退出，**不再需要 XOFF 那一套**；
- 甚至 `rex.exec.login_path()` 能解决「shell block 的 PATH 很干净、找不到 homebrew / ~/.local/bin」的老问题
  （现在得在 py 里自己补 `MMX_PATH_HINTS`）。

> ⚠️ L4 官方原话是 "This isn't documented yet"，属于**实验性**。
> 别把它当稳定 API 写进生产插件——建议只当"尝鲜分支"，主线路径仍走 L1。

---

## 六、推荐路线（三步，每步可独立验证）

```text
第 0 步（今天，0 风险）：把"造 block"的知识收进工具箱
  └─ 写一个 rex-block-helper：封装 new_block → move_block → format → close 的四步，
     给 mdview / treeview / pi-usage 复用（现在是三个脚本各写一遍）

第 1 步（今天，1.0.1 就能做）：把 panel 统一到 L1
  └─ 统一 panel 模板：label 命名规范（<tool>-<purpose>）、统一的 open/close/toggle、
     统一用 shell="none"、统一用 exit.on_completion=true
  └─ 事件驱动替代轮询：能订阅事件的面板改事件

第 2 步（需要 1.1 preview）：试 L2/L3
  └─ 装 1.1 preview，验证 rex block new 是否实现、--host 是否可用
  └─ 用 viewer.file / fs.browser 替换 mdview 的一部分场景
  └─ open.handlers 接上 md / csv / json 的默认打开方式
  └─（可选）写第一个 block plugin：com.lex.piusage，用 rex.tui 重写面板
```

---

## 七、验证手册（可直接粘贴）

```bash
# 0) 造 block 之前先看清有哪些 flavor、每个 flavor 吃什么 options
rex block types
rex block types --json | jq '.creators[].flavors[] | {flavor, options_schema}'

# 1) 本机 rex 版本
rex version

# 2) 当前 session 里有哪些块（label 是它们的身份证）
rex block ls
rex block ls --json | jq '.blocks[] | {block_id,label,flavor,placement}'

# 3) 某个块的 methods / events（能造什么功能，先看它能干什么）
rex block inspect <block_id>

# 4) 建块 → 落位 → 读 → 关（API 全流程，见 §四）
rex api call -s "$SID" session.new_block '{"flavor":"com.superlogical.terminal.shell","label":"probe"}'
rex api call -s "$SID" session.move_block "{\"session_id\":\"$SID\",\"block_id\":\"$BID\",\"anchor_block_id\":\"$ANCHOR\",\"direction\":\"horizontal\",\"side\":\"after\",\"ratio\":0.6}"
rex api call -s "$SID" com.superlogical.terminal.format "{\"block_id\":\"$BID\",\"format\":\"text\"}"
rex api call -s "$SID" block.close "{\"session_id\":\"$SID\",\"block_id\":\"$BID\"}"

# 5) 找 session id（rex api call 要完整 session:<uuid>）
rex block inspect <block_id> | grep '^session:'

# 6) 官方 1.1 才有的 CLI（1.0.1 上会报 not implemented）
rex block new com.superlogical.terminal.shell '{"command":["/bin/sh","-c","echo hi"]}'
```

---

## 八、坑位与风险

1. **`rex block --help` 会列出未实现的子命令**——`rex block new` 在 1.0.1 上就是
   "有 usage、无实现"。判断"能不能用"要**真跑一次**，别看 help。
2. **`session.move_block` 的字段是 `anchor_block_id`**，不是 `anchor_id`。
3. **API 建块时 `options.shell="none"` 不生效**（1.0.1 实测）→ 想要干净环境走客户端 Lua。
4. **新块默认是 `detached`**：不落位就不显示，但**会留在 `session.list_blocks` 里**，
   记得 `block.close` 收尸。
5. **label 是唯一身份证**：靠它找回遗留面板、避免"越开越多"。
6. **`ratio` 语义**：`session.new_split` 里是**锚点那块的占比**；官方 `rex block new --ratio`
   是**新块的占比**——两边含义相反，别抄错。
7. **1.1 preview 的 block plugin API 未文档化**（官方 changelog 明说 "This isn't documented yet"），
   升级即可能改。
8. **1.1 起 `rex.exec` 的子进程**：exec 超时或 action 被 kill 时，它启动的程序会一起停（行为变了）。
9. **别把 block methods 当稳定 API**：`ports` / `process` / `download_begin`
   这些属于具体 creator，随版本变。

---

## 九、延伸阅读与来源

- [Rex-custom-block.md](./Rex-custom-block.md) —— block / block creator / plugin 三层概念 + pi-usage 完整实例
- [Rex-directory-tree.md](./Rex-directory-tree.md) —— 用脚本 + `session.new_split` 开面板（不用插件也能开）
- [plugins/pi-usage/DEVELOPMENT.md](../../plugins/pi-usage/DEVELOPMENT.md) —— 本机 API 的实战用法（注入按键做回归）
- [plugins/rex-tree/README.md](../../plugins/rex-tree/README.md) —— 另一个 Lua 插件（浮层文件树）
- 官方 CLI 参考：<https://www.superlogical.com/rex/docs/reference/cli>
- 官方 changelog：<https://superlogical.com/rex/changelog>
  （1.1.0-preview.1 = block plugin 首发；1.1.0-preview.2 = 纯 Lua 自定义 block + `rex.tui`）
