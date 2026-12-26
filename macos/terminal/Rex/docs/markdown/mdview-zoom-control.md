# mdview 的放大率：默认值、来源与调整方法

> **要解决的问题**：`mdview FILE.md` 打开的 Markdown，**默认放大率是多少**？如果我想改成别的比例，**从哪下手**？
>
> 结论先给：**默认 100%（zoom factor = 1.0）**。`mdview` 自己不传任何缩放参数；真正的缩放由 terminal-browser 的 Electron `webContents` zoom factor 决定，
> 而 **terminal-browser 既没有配置项、也没有命令行开关可以预先指定初始缩放** —— 官方途径只有快捷键。
>
> 关联文档：[mdview.md](./mdview.md)（脚本逐段执行流程）· [mdview-setup-and-dependencies.md](./mdview-setup-and-dependencies.md)（依赖清单）· [How-to-view-markdown.md](./How-to-view-markdown.md)（怎么用）

---

## 〇、一句话结论

| 问题 | 答案 |
| --- | --- |
| 默认放大率 | **100%（zoom factor = 1.0）** |
| mdview 能不能指定 | **不能**，脚本里没有任何 zoom/font-size 参数 |
| terminal-browser 能不能指定 | **不能**（config 无 zoom 键、`open` 无 `--zoom`） |
| 唯一官方调整方式 | 快捷键：`cmd+=` / `cmd+-` / `cmd+0`（详见 §4.1） |
| 为什么"看起来不像 100%" | 正文大小由**终端字号**决定（`rem = basePx`），不是 zoom 决定的（详见 §2） |
| zoom 什么时候会偏离 100% | 你改过终端字号之后（`CellZoomFollower` 按比例缩放，详见 §3） |

---

## 一、证据链

### 1.1 脚本层：mdview 不碰 zoom

`/Users/lex/.local/bin/mdview`（软链到本目录 `mdview`）最终只做一件事：

```bash
# mdview:open_pane()
rex run --session "$REX_ID_SESSION" --split right --ratio 45 --focus=false --shell=none \
        --cwd "$dir" --label "MD" --json -- \
    /usr/bin/env "$browser" open --no-merge "$url"
#  url = terminal-browser-file://file<pathToFileURL(file)>
```

隔离环境变量只有这些（`browser_env_args()`）：

```bash
HOME=$MD_ROOT/home
TERMINAL_BROWSER_NO_TELEMETRY=1
TERMINAL_BROWSER_PRESENT=animation
TERMINAL_BROWSER_APPDATA=$MD_ROOT/profiles
TERMINAL_BROWSER_CONFIG_DIR=$MD_ROOT/config
XDG_DATA_HOME=$MD_ROOT/data  XDG_STATE_HOME=$MD_ROOT/state
XDG_CACHE_HOME=$MD_ROOT/cache  XDG_RUNTIME_DIR=$MD_ROOT/run
```

→ 没有任何 zoom / font-size / scale 相关项。

### 1.2 配置层：没有可覆盖的 zoom 设置

| 位置 | 内容 | 结论 |
| --- | --- | --- |
| `~/.local/state/rex-markdown-browser/config/settings.json` | `{"render.fps": "30"}` | 无 zoom 键 |
| profile `Preferences` → `partition.per_host_zoom_levels` | `{"13244629305302494117": {}}` | 空，即没有"按站点记住缩放" |
| `terminal-browser config list` | 只有 `shortcuts.zoom.in/out/reset`、`ui.zoom.*` 等**快捷键** | 没有"默认缩放值"这种设置 |
| `terminal-browser open --help` | `--split/--size/--ssh/--allow-clipboard-read/--transparent/--no-merge/...` | **没有 `--zoom`** |

### 1.3 源码层：默认值就是 1.0

terminal-browser 0.16.3，源码在 `/opt/homebrew/Caskroom/terminal-browser/0.16.3/terminal-browser/`：

| 位置 | 内容 |
| --- | --- |
| `cli/dist/main.js:8186` | `zoom: real("zoom").notNull().default(1)` ← DB schema 默认值 |
| `browser/dist/main.js:10182` | 运行时初始 state `zoom: 1` |
| `browser/dist/main.js:116406-116411` | 快捷键：`zoom.in=cmd+=/ctrl+=`、`zoom.out=cmd=-/ctrl=-`、`zoom.reset=cmd+0/ctrl+0`、`ui.zoom.*=cmd+shift+…` |
| `browser/dist/main.js:11795-11845` | `ZOOM_PRESETS = [0.25,0.33,0.5,0.67,0.75,0.8,0.9,1,1.1,1.25,1.5,1.75,2,2.5,3,4,5]`；`stepZoom()` 走预设，`scaleZoom()` 走任意比例（保留 3 位小数） |

源码里**只有两处**会改缩放：

```js
// browser/dist/main.js:11795 pixel/packages/pixel/dist/web/zoom.js
function stepZoom(contents, direction) { ... contents.setZoomFactor(factor); }   // 快捷键
function scaleZoom(contents, ratio)  { ... contents.setZoomFactor(factor); }   // 终端字号变化时按比例缩放
```

### 1.4 运行时层：DB 实测

```bash
DB=~/.local/state/rex-markdown-browser/data/terminal-browser-58a67c5b/terminal-browser.db
sqlite3 -header -column "$DB" "select key,pid,zoom,url,started_at from instances order by started_at desc limit 8;"
```

本机实测（2026-12-24）：

| key | zoom | 文件 |
| --- | --- | --- |
| 11343-2 | 0.875 | knowledge/gcp/secret-manage/…/19-gateway-listenserset-gsm-switchover-guide.md |
| 11343-1 | 1.0 | knowledge/gcp/secret-manage/…/20-secret-only-key-semantics-and-violation-poc.md |
| 86623-3 | 0.7 | knowledge/gcp/iam/project-iam-tighten-design-deepseek.md |
| 72712-6 | 0.766 | nightly/reports/2026-12-14.md |
| 72712-2 | 0.875 | nightly/reports/2026-12-12.md |
| 80649-1 | 0.737 | knowledge/gcp/gcp-cloud-build/how-to-autofix-cve-with-cloud-build.md |

- **0.7 / 0.737 / 0.766 / 0.875 不是任何预设档位** → 只能来自 `scaleZoom()`（§3）。
- 同一 pid 11343 下的两个 tab 是 `1.0` 和 `0.875`：后开的那个继承了"终端字号变化后"的缩放。
- `instances.zoom` 是 browser 上报、CLI 落库的状态快照；**browser 侧没有任何读回这个值的代码路径**，所以它是"历史记录"，不是"下次打开的初始值"。

---

## 二、别把两件事混在一起

| | 是什么 | 谁决定 |
| --- | --- | --- |
| **zoom factor** | Electron webContents 的整体缩放倍数，1.0 = 100% | 快捷键 / 终端字号联动（§3） |
| **rem = basePx** | Markdown 正文字号 | **终端的单元格像素高度**（`browser/dist/main.js:7938`、`12750`、`125760`） |

也就是说：**默认状态下正文大小本来就等于你终端的字号**，因为渲染层直接用终端单元格像素高度当 rem。
"想让它更大"有两个不同的诉求：

- 想让正文**相对终端**更大 → 调 zoom（`cmd+=`），这是放大倍数。
- 想让正文**和终端一样大**但终端字太小 → 改终端字号（这会触发 §3 的 zoom 联动）。

---

## 三、zoom 为什么会偏离 100%

```js
// browser/dist/main.js:13183 pixel/packages/pixel/dist/scale.js
class CellZoomFollower {
  ratio({ height, basePx, cellHeight }) {
    const rows = cellHeight > 0 ? Math.round(height / cellHeight) : 0;
    const prev = this.last; this.last = { rows, basePx };
    if (!prev || !prev.basePx || !prev.rows || !rows) return null;
    const ratio = basePx / prev.basePx;              // ← 单元格像素高度的变化比
    if (!Number.isFinite(ratio) || ratio <= 0 || Math.abs(ratio - 1) < 0.01) return null;
    if (rows === prev.rows) return null;               // 行数没变 → 不缩放
    return ratio;
  }
}
// browser/dist/main.js:15395-15410
const ratio = cellZoom.ratio(engineRoot.info);
if (ratio != null) for (const host of registry2.hosts()) { host.scaleZoom(ratio); host.popup?.scaleZoom(ratio); }
```

触发条件（三个都要满足）：

1. 终端字号变了（`basePx` 变化）→ 比例 = 新 basePx / 旧 basePx
2. 窗口行数也变了（分屏/窗口高度变化 → rows 变化）
3. 变化幅度 ≥ 1%

例如：终端字号从 16px 调到 14px → ratio = 0.875 → 当前 zoom × 0.875。
这解释了 DB 里那些"莫名其妙"的 0.7 / 0.737 / 0.766 / 0.875。

> **换终端 / 重开分屏 → 新实例从 1.0 开始**（实测 key 11343-1 的 zoom = 1.0）。

---

## 四、怎么调整放大率

### 4.1 快捷键（唯一官方途径）

焦点在右侧那个 terminal-browser 窗格上（先点一下那个 pane）：

| 快捷键 | 作用 |
| --- | --- |
| `cmd+=` / `ctrl+=` | 放大一档（按 `ZOOM_PRESETS`：0.25 → 0.33 → 0.5 → 0.67 → 0.75 → 0.8 → 0.9 → **1** → 1.1 → 1.25 → 1.5 → 1.75 → 2 → 2.5 → 3 → 4 → 5） |
| `cmd+-` / `ctrl+-` | 缩小一档 |
| `cmd+0` / `ctrl+0` | **重置为 100%**（`stepZoom(direction=0)` → factor = 1） |
| `cmd+shift+=` / `cmd+shift+-` / `cmd+shift+0` | 缩放 **UI**（工具栏/菜单），不影响正文 |

改完可以用 DB 立刻确认（见 §4.2）。

### 4.2 查询当前 zoom

```bash
DB=~/.local/state/rex-markdown-browser/data/terminal-browser-58a67c5b/terminal-browser.db
sqlite3 -header -column "$DB" "select key,zoom,url from instances order by started_at desc limit 5;"
```

（`zoom` 列由 browser 实时上报并落库，改完快捷键等一两秒再查。）

### 4.3 想"每次打开都是某个固定比例"

terminal-browser 没有这个开关，只能绕：

**方案 A（最省事，推荐）**：打开后按一次 `cmd+0` 复位，或按 `cmd+= / cmd+-` 调到想要的档位。
同一次 terminal-browser 进程里再开的文档会沿用当前 zoom（同一 pid 的行 zoom 一致，见 §1.4）。

**方案 B（自动化，需实测）**：在 `mdview` 的 `open_pane()` 之后用 AppleScript 给前台窗口发快捷键，例如：

```bash
# 注意：需要 terminal-browser 窗格是前台焦点；未在本机实测
osascript -e 'tell application "System Events" to keystroke "0" using command down'
```

局限：Rex 是分屏 + 多窗格，前台焦点不一定落在浏览器窗格上；`cmd+=` 会命中"当前焦点 App"，容易误伤终端。
要做稳，得先确认焦点再发（例如用 `osascript` 查 frontmost process），逻辑会明显变脆。

**方案 C（改源码，不推荐）**：改 `browser/dist/main.js:10182` 的 `zoom: 1` 或 `ZOOM_PRESETS`。
缺点：Cask 每次 `brew upgrade --cask terminal-browser` 都会被覆盖，且改 dist 里的 bundle 有完整性风险。

### 4.4 明确无效 / 会踩坑的做法

| 做法 | 为什么没用 |
| --- | --- |
| 在 `settings.json` 里加 `"zoom": 0.8` | terminal-browser 的 config schema 里没有这个键，不会被读取 |
| `terminal-browser open --zoom 0.8 <url>` | 该 flag 不存在 |
| 直接 UPDATE `instances` 表的 `zoom` | browser 启动/建窗时不会读它，只是状态快照 |
| 设 `PIXEL_RENDER_SCALE=2` | 它是离屏渲染的 `deviceScaleFactor`（清晰度），不改变版面大小 |
| 设 `PIXEL_DISPLAY_SCALE=2` | 它是宿主显示缩放（Retina 判定），也不改变版面大小 |

---

## 五、源码 / 文件索引（以后再查按这里走）

| 想查的东西 | 去哪看 |
| --- | --- |
| mdview 脚本本体 | `/Users/lex/.local/bin/mdview`（= 本目录 `mdview`） |
| 缩放核心实现 | `/opt/homebrew/Caskroom/terminal-browser/0.16.3/terminal-browser/browser/dist/main.js:11795`（`pixel/packages/pixel/dist/web/zoom.js`） |
| 缩放联动（字号变化） | 同文件 `:13183`（`pixel/packages/pixel/dist/scale.js`）、调用点 `:15395` |
| 快捷键定义 | 同文件 `:116406-116411` |
| 初始 zoom 状态 | 同文件 `:10182` |
| DB schema | `cli/dist/main.js:8186`（`zoom: real("zoom").notNull().default(1)`） |
| markdown 渲染（rem） | `browser/dist/main.js:8082`（`pixel/packages/pixel/dist/react/markdown.js`）、字号 `:7938` |
| 配置与 profile | `~/.local/state/rex-markdown-browser/config/settings.json`、`~/.local/state/rex-markdown-browser/profiles/` |
| 运行时状态 | `~/.local/state/rex-markdown-browser/data/terminal-browser-58a67c5b/terminal-browser.db` |

> 注意：`browser/dist/main.js` 是打包后的 bundle，行号会随 terminal-browser 版本升级而漂移。
> 升级后重新定位用：`grep -n "ZOOM_PRESETS" <dist>/browser/dist/main.js`。

---

## 六、复现命令（自检清单）

```bash
# 1) 确认 terminal-browser 版本与路径
terminal-browser --version; type -P terminal-browser

# 2) 确认没有 --zoom、没有 zoom 配置项
terminal-browser open --help | grep -i zoom        # 期望：无输出
terminal-browser config list | grep -i zoom         # 期望：只有 shortcuts.zoom.* / ui.zoom.*

# 3) 确认默认缩放常量 = 1
grep -n "zoom: real(\"zoom\")" "$(dirname "$(type -P terminal-browser)")/../Caskroom/terminal-browser/0.16.3/terminal-browser/cli/dist/main.js"

# 4) 看当前实际 zoom
sqlite3 -header -column ~/.local/state/rex-markdown-browser/data/terminal-browser-*/terminal-browser.db \
  "select key,zoom,url from instances order by started_at desc limit 5;"
```

---

## 七、版本与前提

- 结论基于 **terminal-browser 0.16.3**（Homebrew Cask，`/opt/homebrew/Caskroom/terminal-browser/0.16.3/`）、**mdview** 当前版本（本目录 `mdview`）、macOS + Rex Beta。
- terminal-browser 升级后，`ZOOM_PRESETS`、初始 `zoom: 1`、快捷键键位都可能变；用 §5 的 grep 方法重新确认。
