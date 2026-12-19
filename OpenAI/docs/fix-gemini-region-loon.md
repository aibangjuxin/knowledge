# Fix Gemini 地区不支持（Loon 路由排查记录）

- 日期：2026-12-19
- 环境：Mac mini + Chrome + Loon（自动分流，配置文件 `Stephen.lcf`，iCloud 同步）
- 结论：**已修复**。Gemini 相关域名整组由 `United States` 策略组改走 `Japan` 策略组后恢复正常。

## 1. 现象

访问 <https://gemini.google.com/?pli=1>，登录后提示：

> Gemini isn't currently supported in your country. Stay tuned!

无痕模式（未登录）打开 Gemini 提问，同样报错：

> Gemini isn't available in your region yet. (1060)

本地明明已经配了路由策略、以为 Google 走了美国节点，所以第一反应是「规则没生效」。实际不是。

## 2. 排查过程与证据

### 2.1 先排除账号问题

- Google 条款页显示账号 **Country version: United States**，账号关联地区是支持地区，不需要走「改账号地区」那套。
- 无痕未登录也报 1060，说明问题在**请求出口的地区判定**，不在账号、不在普通窗口的 Cookie。
- URL 里的 `pli=1` 与地区判定无关。

### 2.2 出口 IP 的「表面地区」≠ Google 认定的地区

- `ipinfo.io` 显示出口是新加坡 IP，说明默认流量（Proxy/Auto 组）的路由是生效的。
- 但打开 `https://www.google.com/` 直接跳转到 `google.com.hk`，说明 **Google 自己把当前请求定位在香港/中国一带**。
- IPv6 专用测试站连接失败，基本排除 IPv6 泄漏绕过代理。

教训：第三方 IP 库说出口在哪个国家没用，**以 Google 自己的定位为准**（搜索页脚的地区、是否跳 `.hk`）。

### 2.3 看 Loon 请求记录：Gemini 规则其实命中了

在 Loon 请求记录里过滤 `gemini`，确认：

| 域名 | 命中规则 | 策略组 / 节点 | 说明 |
| --- | --- | --- | --- |
| `gemini.google.com` | `DOMAIN-SUFFIX,gemini.google.com` | United States > V美国 01 | QUIC 被 Block，TCP 正常 |
| `geminiweb-pa.clients6.google.com` | `DOMAIN-SUFFIX,clients6.google.com` | United States > V美国 01 | 真正发提问的域名，TCP 有真实数据量 |
| `gemini.gstatic.com` | `DOMAIN-SUFFIX,gstatic.com` | United States > V美国 01 | |
| `play.google.com` | `DOMAIN,play.google.com` | United States > V美国 01 | |

所以：规则没写错、没被绕过、QUIC/UDP 也没有泄漏（`(Block QUIC)` 已拦截，TCP 回退走代理）。

### 2.4 真正的问题有两层

**第一层：`Google` 策略组选的是 Hong Kong，不是美国。**

Loon 里 `Google` 这个 select 组只有 `Hong Kong` / `Japan` 两个选项，当时选的是 Hong Kong。这解释了 `www.google.com` 跳 `.hk`——「Google 走美国」只对 Gemini 的专用本地规则成立，一般 Google 域名（远程 `Google.list` 规则集，policy=Google）走的是香港。

处理：在 Loon 策略页把 `Google` 组由 Hong Kong 切到 **Japan**。全新无痕窗口（关掉旧无痕清 Cookie 后重开）里 Google 搜索页脚定位变为「日本」。注意地址栏仍可能显示 `google.com.hk`，**判断地区看页脚，不要看域名**。

**第二层：Gemini 专用规则走的美国节点，出口 IP 被 Google 标成了不支持地区。**

切完 Japan 后再在新无痕窗口发 “who are you”，Gemini 仍然报 1060。因为真正发请求的 `clients6.google.com` 等域名在本地 `[Rule]` 里被显式接管、统一指向 United States 组（V美国 01），没有走 Japan。路由完全按配置在走，但 Google 的地理库认为 V美国 01 的出口 IP 在香港/中国一带（俗称「送中/送港」）。节点名字叫「美国」、延迟正常，都不能证明 Google 认它在美国；同组其他美国节点大概率同 IP 段、一起脏。

## 3. 修复改动清单

### 3.1 Loon 策略选择（界面操作）

- `Google` 策略组：`Hong Kong` → `Japan`（Japan 组当时选中 V日本 01，已验证 Google 定位日本）。
- 注意：这是运行时选择状态；如果以后重新导入配置，需要确认该组仍选 Japan。

### 3.2 配置文件 `Stephen.lcf`（iCloud 同步，改前已备份）

备份文件：同目录 `Stephen.lcf.bak-20261219`。

**改动一：本地 `[Rule]` 中 Gemini 整组 15 条域名，`United States` → `Japan`**，并更新注释说明原因（本地规则优先级高于远程规则，这组域名是显式接管、保证同一登录会话不跨出口区域，改动时必须整组一起改，不能只改 `gemini.google.com` 一条）：

```ini
# === Gemini Web App：全部依赖域名统一走 Japan ===
# 2026-12-19：原 United States 组 V美国 01 出口 IP 被 Google 地理库标为不支持地区，
#       Gemini 报 region yet (1060)，故整组改走 Japan（已验证 Google 定位日本）。
DOMAIN-SUFFIX,gemini.google.com,Japan
DOMAIN-SUFFIX,bard.google.com,Japan
DOMAIN-SUFFIX,ai.google.dev,Japan
DOMAIN-SUFFIX,makersuite.google.com,Japan
DOMAIN-SUFFIX,generativeai.google,Japan
DOMAIN,accounts.google.com,Japan
DOMAIN-SUFFIX,clients6.google.com,Japan
DOMAIN,play.google.com,Japan
DOMAIN,www.google.com,Japan
DOMAIN-SUFFIX,gstatic.com,Japan
DOMAIN-SUFFIX,googleapis.com,Japan
DOMAIN-SUFFIX,googleusercontent.com,Japan
DOMAIN-SUFFIX,googletagmanager.com,Japan
DOMAIN-SUFFIX,google-analytics.com,Japan
DOMAIN-SUFFIX,doubleclick.net,Japan
```

**改动二：远程规则集 BardAI 的 policy，`United States` → `Japan`**，避免 BardAI 列表里本地规则没覆盖到的域名还走美国组：

```ini
https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Loon/BardAI/BardAI.list, policy=Japan, tag=BardAI, enabled=true
```

其他走 United States 的规则（如 Facebook 规则集、Apple Relay 相关域名、meta.ai）**没有动**——它们不依赖 Google 的地区判定。

### 3.3 重载配置

改完文件后回读验证无误，再把 Loon 开关关掉、重新打开，让新配置生效（iCloud 同步只保证文件同步到本地，不等于运行中的隧道已重载）。重载后实测 Gemini 恢复正常。

## 4. 验证结果

- Google 搜索页脚定位：日本。
- Gemini（登录/无痕）提问不再报地区不支持，恢复正常使用。

## 5. 踩坑与注意事项

1. **不要用第三方 IP 库判断 Google 地区**。ipinfo 说新加坡、节点名说美国，都不算数；看 Google 搜索页脚地区 + Gemini 是否报 1060。
2. **`google.com.hk` 域名不等于定位香港**。切到 Japan 后地址栏仍显示 `.hk`，但页脚已是日本。
3. **Gemini 不是只有一个域名**。页面是 `gemini.google.com`，真正发请求的是 `geminiweb-pa.clients6.google.com`，登录和静态资源还有 `accounts.google.com`、`gstatic.com`、`googleapis.com` 等。只改一条规则会出现「页面能开、一提问就 1060」或同一会话跨区域。整组统一出口是原配置的既有设计，保留。
4. **本地 `[Rule]` 优先级高于远程 `[Remote Rule]`**。远程 BardAI/Google 规则集改了 policy，不代表被本地规则接管的域名会跟着变，两处都要看。
5. **策略组的选择状态和规则指向是两回事**。规则写 `Google` 组，不等于走美国——要看该组当前选了哪个地区；`Google` 组里甚至没有 United States 选项。
6. **url-test 组不能靠手动点选固定节点**。United States 组是 url-test，手动点 V美国 02 不会切换选中节点；想换出口地区，直接改规则指向的策略组更可靠。
7. 排查中途 Loon 应用曾退出一次（在请求记录搜索框粘贴文本后），重新打开后开关为启用、流量正常，未影响配置。
8. 配置文件里含订阅与 MitM 等敏感凭据，**不要把配置原文贴进文档或仓库**，本文只记录规则层面的改动。

## 6. 以后想切回美国节点时

前提是拿到一个 Google 地理库认定在美国（或其它支持地区）的干净出口 IP。验证顺序：

1. 先把 `Google` 组或一条测试规则指向该节点，开全新无痕窗口看 Google 搜索页脚地区是否正确；
2. 再把第 3.2 节整组 15 条 + BardAI policy 一起切过去；
3. 关开 Loon 重载后，用无痕窗口发一条 Gemini 提问确认不报 1060，再登录使用。

## 7. 回滚

- 配置文件：用同目录 `Stephen.lcf.bak-20261219` 覆盖 `Stephen.lcf`，再关开 Loon 重载。
- 策略选择：`Google` 组切回 Hong Kong（不建议，会回到跳 `.hk` 的状态）。
