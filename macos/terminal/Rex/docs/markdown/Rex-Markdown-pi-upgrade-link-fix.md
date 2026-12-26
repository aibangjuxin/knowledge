# Rex Markdown：Pi 升级后链接又不可点了 —— 自动修复方案（2026-12-26）

> **一句话**：Pi 升级会把 `dist/` 整个重装，之前手工打的「`rex-md:` scheme 白名单」补丁随之消失，
> 链接重新退化成「纯文本 + URL」。这次把补丁做成了 **升级即自动重打 + 启动自检 + 手工入口** 三层，
> 以后不用再靠人记得这件事。

配套：[Rex-Markdown-for-pi.md](./Rex-Markdown-for-pi.md) 第十五节（1.11 白名单收紧的原始根因分析）。
本篇记录 **2026-12-26 这一轮：诊断动作 + 自动恢复方案 + 老脚本的两个 bug + 验证方法**。

---

## 一、故障现象与快速判定

| 观察点 | 正常 | 坏了（补丁丢失） |
| --- | --- | --- |
| 终端里链接的显示 | 只有链接文字 | 链接文字 **+ 一段 URL 文本**（不可点） |
| hover 出来的目标 | `rex-md://open/<64位hex>` | `file:///Users/.../x.md` 或原始相对路径 |
| `~/Library/Application Support/Rex Markdown/tickets/` | 有新 ticket | **也有新 ticket**（扩展仍在工作，故障在渲染层） |
| 点击后 | Rex 右侧开 Markdown 分屏 | 什么都没发生 |

> 关键判据：**ticket 有 → 扩展正常；hover 不是 `rex-md://` → Pi 渲染层把它降级了。**
> 改写发生在**渲染层**，所以**已经滚过去的旧消息不会回溯**，只有新消息才算数。

## 二、根因（源码级）

Pi 的 Markdown 渲染只认三类 scheme，其余一律降级为纯文本：

```js
// dist/utils/paths.js —— resolveLinkUrl()
if (/^(https?|mailto|file):/i.test(href))
    return href;                       // ← 白名单，rex-md: 不在里面
const filePath = href.replace(/(:\d+(:\d+)?|#L\d+(-L?\d+)?)$/, "");
if (!filePath) return undefined;
const absolutePath = resolvePath(filePath, cwd);
return existsSync(absolutePath) ? pathToFileURL(absolutePath).href : undefined;  // ← 还必须是真实存在的文件
```

Rex Markdown 扩展把本地 `.md` 链接改写成 **`rex-md://open/<ticket>`**（自定义 scheme），
所以必须把 `rex-md:` 加进这个白名单，否则链接不可点。

**为什么"每次升级都要重犯"**：补丁只存在于 npm 包目录里，而 `pi update` 会重装整个包：

```
pi update  →  npm install -g --ignore-scripts --min-release-age=0 --prefix ~/.local @earendil-works/pi-coding-agent@<新版本>
           →  ~/.local/lib/node_modules/@earendil-works/pi-coding-agent/dist/ 被整体覆盖
           →  补丁（改在 dist 里的那行正则）消失
```

也就是说：**手工补丁天生是一次性的**。不把它挂到升级流程上，就必然反复踩。

## 三、本次诊断做了什么动作

| # | 动作 | 结论 |
| --- | --- | --- |
| 1 | grep 白名单串 `/^(https?|mailto|file):` 于 `dist/` | 命中 3 个文件：`dist/bundle/chunks/chunk-PU26E4N6.js`（CLI 实际运行的 bundle）、`dist/bundle/chunks/chunk-HXHRNNYN.js`（`defaultLinkUrl` 兜底）、`dist/utils/paths.js` |
| 2 | 读 Pi 的自更新实现：`dist/config.js:133`、`dist/package-manager-cli.js` | 默认 npm 自更新命令是 `npm install -g --ignore-scripts --min-release-age=0 --prefix <prefix> <installSpec>`，prefix 由包路径反推 = `~/.local` |
| 3 | 读 `getConfiguredSelfUpdateArgv()` / `makeConfiguredSelfUpdateCommand()` / `runConfiguredSelfUpdate()` | `selfUpdateCommand` 支持 `{packageName}` `{version}` `{installSpec}` 占位符；**只执行一条命令**，之后用 `detectInstallChange()` 校验版本 → 自定义命令必须自己完成「安装 + 补丁」 |
| 4 | 读 `getSelfUpdatePlan(force)` | 只有 pi.dev 上有更新版本（或 `--force`）时才执行；`installSpec = `${packageName}@${version}` |
| 5 | 检查 `~/.pi/agent/settings.json` | 原本没有 `selfUpdateCommand` → 这就是可以挂钩的点 |
| 6 | 检查 `~/.zsh_history` | 平时用 `pi update` / `pi update --all` → 走的就是上面这条路径，挂钩有效 |

## 四、最终方案：三层自动恢复

### 层 1：升级即自动重打（主）

`~/.pi/agent/settings.json`：

```json
{
  "selfUpdateCommand": ["bash", "/Users/lex/.local/share/rex-markdown/pi-selfupdate.sh", "{installSpec}"]
}
```

`pi update` 时 pi 会把 `{installSpec}` 替换成 `@earendil-works/pi-coding-agent@<新版本>` 再调用这个脚本。

### 层 2：启动兜底自检（防其它升级路径）

扩展 `~/.pi/agent/extensions/rex-markdown.ts` 在 `session_start` 时跑一次 `--check`：

- 退出码 `1`（补丁丢了）→ 自动重打，并提示「重启 Pi 后链接恢复可点」；
- 退出码 `2`（找不到白名单，Pi 布局大改）→ 提示白名单变了，补丁可能不适用；
- 退出码 `0` → 什么都不做。

覆盖「不是用 `pi update` 升级」的路径（例如手动 `npm i -g`）：那次启动会自检并补上，**下次启动生效**。

### 层 3：手工入口（随时）

```bash
bash ~/.local/share/rex-markdown/patch-pi-link-scheme.sh          # 打补丁（幂等）
bash ~/.local/share/rex-markdown/patch-pi-link-scheme.sh --check  # 只检查
```

## 五、落地的文件清单

| 路径 | 作用 |
| --- | --- |
| `~/.pi/agent/settings.json` | 第 3 行新增 `selfUpdateCommand`（global settings） |
| `~/.local/share/rex-markdown/pi-selfupdate.sh` | **新建**：先按 pi 默认方式安装新版，再重打补丁 |
| `~/.local/share/rex-markdown/patch-pi-link-scheme.sh` | **重写**：修 bug + 新增 `--check` |
| `~/.pi/agent/extensions/rex-markdown.ts` | 新增 `patchScript` 常量 + `session_start` 自检块 |
| `macos/terminal/Rex/patch-pi-link-scheme.sh` | 仓库副本（已同步为新版本） |
| `macos/terminal/Rex/pi-selfupdate.sh` | 仓库副本（新建） |

> 补丁作用在 `~/.local/lib/node_modules/@earendil-works/pi-coding-agent`，**不随 git 分发**；
> 仓库里只留**脚本本体**（不含本机路径、不含内部代号），换机器照抄即可。

## 六、关键代码 / 参数速查

**补丁改的就是这一行正则**（脚本按**内容**定位，不依赖 chunk 文件名，Pi 改版也不怕）：

```diff
- if (/^(https?|mailto|file):/i.test(href))
+ if (/^(https?|mailto|file|rex-md):/i.test(href))
```

**`--check` 退出码语义**：

| 码 | 含义 | 动作 |
| --- | --- | --- |
| 0 | 已打补丁（所有产物文件都不含旧串，且至少一个含新串） | 无 |
| 1 | 未打补丁（还有产物文件含旧串） | 重打补丁 |
| 2 | 找不到白名单串（Pi 布局大改） | 人工确认 |

**`scripts/pi-selfupdate.sh` 的关键命令**（必须与 pi 默认一致，否则 pi 会因版本没变而报错）：

```bash
npm install -g --ignore-scripts --min-release-age=0 --prefix "$PREFIX" "$INSTALL_SPEC"
bash "$HERE/patch-pi-link-scheme.sh"
```

**扩展侧 API**：

- `pi.exec(command, args, options?)` → 返回 `{ code, stdout, stderr }`（docs/extensions.md:1914）
- `ctx.mode === "tui"` 才 `ctx.ui.notify()`（print/JSON 模式不打扰）

## 七、顺手修掉的两个老 bug

| bug | 症状 | 修法 |
| --- | --- | --- |
| **备份被污染** | 老脚本 `grep -rlF "$OLD" "$PI_DIR/dist"` 会连 `*.bak-rexmd` 备份和 `*.map` 一起改写 → 备份不再是原始文件，source map 被污染 | 扫描时排除 `\.bak-rexmd$` 与 `\.map$`；并在打补丁前用 python 把「已被误改的备份」还原成旧串（实测还原 4 个备份） |
| **`--check` 误报** | 只检查「是否存在某个含新串的文件」→ 部分文件被还原时仍报 patched | 改成**全量检查**：只要还有任一真实产物文件含旧串就判为 not patched 并列出文件 |

## 八、验证方法（可复现）

```bash
# 1) 手工把 3 个文件还原成未打补丁状态
bash ~/.local/share/rex-markdown/patch-pi-link-scheme.sh --check   # → not patched + 列出文件，exit 1

# 2) 重打
bash ~/.local/share/rex-markdown/patch-pi-link-scheme.sh            # → patched: ... 3 个文件
bash ~/.local/share/rex-markdown/patch-pi-link-scheme.sh --check   # → patched，exit 0

# 3) 端到端模拟升级（会真的重装 pi）
bash ~/.local/share/rex-markdown/pi-selfupdate.sh "@earendil-works/pi-coding-agent@1.12.0"
#   → npm "changed 121 packages in 7s"（证明重装确实抹掉了补丁）
#   → ==> re-applying rex-md link-scheme patch → patched: 3 个文件
pi --version    # → 1.12.0，正常
```

扩展本身也要验证能加载：

```bash
npx esbuild@0.25 ~/.pi/agent/extensions/rex-markdown.ts > /dev/null   # 语法/转译通过
pi -p "reply with exactly: OK"                                        # print 模式加载全部扩展，无报错
```

## 九、坑与 checklist

- [ ] **必须重启 Pi**（不是 `/reload`）：bundle 在进程启动时加载，`/reload` 只重载扩展。
- [ ] **旧消息不回溯**：改写发生在渲染层，已滚过去的消息不会变成可点。
- [ ] 补丁只动 `node_modules`，不碰 Rex、扩展、`bridge.mjs`、ticket 机制 → 回滚零副作用。
- [ ] npm 全局 prefix 不是 `~/.local` 时，要给 `scripts/pi-selfupdate.sh` 传 `PI_NPM_PREFIX`（或改脚本默认值）。
- [ ] Pi 升级若大改 Markdown 渲染（白名单串都没了），`--check` 会返回 2 → 需要重新看源码。
- [ ] 想确认扩展是否还在改写：看 session 日志里有没有 `rex-md://open/`：
      `grep -c 'rex-md://open/' ~/.pi/agent/sessions/*/*.jsonl | tail -1`

## 十、回滚

```bash
# 1) 恢复 Pi 自己的文件（脚本已自动备份）
cd ~/.local/lib/node_modules/@earendil-works/pi-coding-agent
cp dist/bundle/chunks/chunk-PU26E4N6.js.bak-rexmd dist/bundle/chunks/chunk-PU26E4N6.js
cp dist/bundle/chunks/chunk-HXHRNNYN.js.bak-rexmd dist/bundle/chunks/chunk-HXHRNNYN.js
cp dist/utils/paths.js.bak-rexmd dist/utils/paths.js

# 2) 撤掉升级挂钩（删掉 settings.json 里的 selfUpdateCommand 即可）
```

## 十一、操作守则（给未来的自己和 Agent）

1. **看到「链接变成纯文本 + URL」先别怀疑扩展**：先 `--check`，ticket 目录有没有新 ticket 是第一判据。
2. **补丁不能只做一次**：任何改 `node_modules` 的方案，必须同时配一个「升级后自动重做」的钩子，否则必然反复踩。
3. **改了 `dist/` 就当作「下次升级会没」**：要么钩住升级流程，要么每次升级后第一件事就是重打。
4. **自检脚本必须能区分「没打」「打了」「不认识了」**：只有一个「有没有」的布尔判断，迟早误报。
5. **备份文件要从补丁扫描里排除**：否则备份被一起改写，就失去了回滚能力。
6. **验证要覆盖「真的重装一次」**：只做「还原 → 打回」不算数，必须跑一遍真实升级链路。
