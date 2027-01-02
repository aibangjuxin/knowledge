# 全局语音听写（在光标处直接插入）可行性评估

> 文档性质：**方案与权限层面的评估**，不实施、不含生产代码。出现的少量 API / 探针片段仅用于说明「这条技术路线是否存在、验证成本多大」。
> 评估对象：当前仓库 `/Users/lex/git/foresight`（分支 `feature/enhancement-plan`，`Sources/Foresight/*.swift` 9 文件 1830 行 + vendored TinyASR）。
> 评估环境：macOS 27.3（arm64），Foresight 当前为 ad-hoc 签名、未沙盒、无 entitlements。
> 关联文档：[README.md](../README.md)（权限清单与迁移章节）、[FEATURE_SPEC.md](FEATURE_SPEC.md)（现有功能）、[FEATURE_ANALYSIS.md](FEATURE_ANALYSIS.md)（功能层分析）。

---

## 0. 结论摘要

**能做，但不是「零权限」，而且企业落地卡点不在麦克风，在「辅助功能（Accessibility）」。**

| # | 结论 | 说明 |
| --- | --- | --- |
| C1 | **技术上可行** | macOS 有公开 API 可以读取「当前前台 App 的焦点文本控件」并写入文本（Accessibility / AX API）。这正是「一键唤醒 → 说话 → 文字出现在光标处」的标准实现路径。 |
| C2 | **麦克风权限企业已放行** | 前提已由你确认（企业允许自研 App 调麦克风）。这条权限在企业里可通过 MDM 的 Privacy Preferences（PPPC）批量放行，不是障碍。 |
| C3 | **真正的卡点是「辅助功能」** | 「自动把文字插到别的 App 的光标处」**没有**任何免权限的公开 API：AX 写值、合成 ⌘V 键、调用「编辑→粘贴」菜单，三条路全部要求辅助功能权限。 |
| C4 | **辅助功能能否被 MDM 预授权 = 最大不确定点** | PPPC 官方服务清单覆盖麦克风 / 输入监控等，但「辅助功能」在不同 macOS 版本与 MDM 产品上的覆盖不一致，**必须与 IT 实测**。若不能预授权，就需要用户手动去「系统设置」勾一次（且需重启 App）。 |
| C5 | **输入监控权限可以规避** | 现有「右 ⌥ 单键」靠 `NSEvent.addGlobalMonitorForEvents`，要「输入监控」。改用 Carbon `RegisterEventHotKey`（如 `⌃⌥Space`）**零 TCC 权限**即可全局唤醒。 |
| C6 | **必须做权限降级** | 建议产品定义三档：L2 直插 / L1 自动粘贴（需要辅助功能，仅用于合成 ⌘V）/ L0 复制到剪贴板 + 人工 ⌘V（**零额外权限**）。L0 其实就是现有「自动复制转写稿」能力。 |
| C7 | **不做独立 App，在现有 App 内加「听写模式」** | 采集、ASR、模型预热、麦克风选择全部可复用；独立 App 只会多一套签名/权限/分发负担。 |
| C8 | **主要技术风险不在权限，在「插入位置」和「兼容性」** | AX 写值会重写整个文本域、光标跳到末尾；VS Code / Electron / 终端等控件的 AX 支持参差不齐。需要按 App 分类处理（见 §3.3）。 |
| C9 | **本次未做端到端验证** | 本次用 AX 探针实测了「系统级焦点查询」，返回 `kAXErrorCannotComplete (-25204)`——原因是探测时前台是 `loginwindow`（锁屏/登录窗口），没有可聚焦的控件。**插入行为必须在真人登录的图形会话里实测**（§7 Phase 0）。 |

**一句话建议**：这不是「不可能」，而是「技术上确定可行、企业上有一个待确认的权限点、并且必须做降级设计」。建议按 §7 的四阶段推进，先用 0.5 天做一个 30 行的探针把 C3/C4/C8 验证掉，再决定是否投入。

---

## 1. 需求定义

### 1.1 目标交互（一句话版）

> 在任意 App 里，把光标放到想输入的位置 → 按一次全局快捷键 → 说话 → 文字**边说边出现在光标处** → 再按一次快捷键结束。

### 1.2 展开成可验收的行为规格

| # | 行为 | 备注 |
| --- | --- | --- |
| B1 | 任意前台 App 中按快捷键，开始本地录音 | 不抢焦点（不切走当前 App 的输入焦点） |
| B2 | 录音期间，光标所在的可编辑控件里**增量出现**识别结果 | 「边说边出」，不是结束后一次性贴上去 |
| B3 | 再按一次快捷键结束录音，停止插入 | 结束时要 flush 最后一段 partial |
| B4 | 插入位置 = 录音开始时的光标位置 | 用户中途移动光标不改变插入点（否则会插错位置） |
| B5 | 无辅助功能权限时，自动降级为「复制到剪贴板 + 提示按 ⌘V」 | 不静默失败 |
| B6 | 录音期间给一个可见/可听的状态反馈（HUD / 提示音） | 系统麦克风橙色指示器是系统行为，自己再给一个更明确的 |
| B7 | 语音不出本机 | 复用 TinyASR 本地识别，天然满足企业对数据外发的限制 |
| B8 | 不污染现有的「会议记录」语义 | 听写稿不写进会议转写稿、不带 `[mm:ss]` 时间戳、不进历史库（或进独立分类） |

### 1.3 明确不在本次范围

- 不做系统听写级（macOS 内置听写）的体验对齐、不做多语言混说、不做标点智能推断的深度优化。
- 不做 App Store 上架、不做沙盒化（企业自用签名分发即可）。
- 不做「AI 润色后回写」（那需要额外的云调用与延迟预算，另议）。

---

## 2. 权限矩阵（核心问题）

### 2.1 全量清单

| 权限（TCC 服务） | 是否必需 | 触发时机 | 依赖的 API | 缺失时的后果 | 企业可否预授权 |
| --- | --- | --- | --- | --- | --- |
| **麦克风** `kTCCServiceMicrophone` | **必需** | 首次录音 | `AVCaptureDevice.requestAccess(for: .audio)` / `AVAudioEngine` | 完全无法工作 | **可以**（PPPC 明确支持，`Authorization: Allow`） |
| **辅助功能** `kTCCServiceAccessibility` | **必需**（若要「直插光标」） | 首次尝试插入时弹系统提示 | `AXUIElementSetAttributeValue` / `CGEvent` 合成按键 / AX 触发菜单「粘贴」 | 降级为 L0（复制到剪贴板） | **不确定，必须与 IT 实测**（见 §2.3） |
| **输入监控** `kTCCServiceListenEvent` | 可规避 | 使用 `NSEvent.addGlobalMonitorForEvents` 时 | `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)` | 全局热键在别的 App 前台时不触发 | **可以**（PPPC 支持，macOS 11+）；但建议直接换 Carbon 热键把它消掉 |
| **剪贴板读写** | 需要 | 停止录音后写剪贴板 | `NSPasteboard.general` | 无（不授权，但系统会提示「Foresight 已粘贴」） | 无需授权 |
| 屏幕录制 `kTCCServiceScreenCapture` | **不需要** | — | — | — | — |
| 摄像头 / 通讯录 / 位置 / 蓝牙 / 钥匙串 | **不需要** | — | — | — | — |
| Apple Events（自动化） | **不需要** | — | — | — | — |
| 登录项 / 后台 App / 管理员 / 开发者证书 | **不需要** | — | — | — | — |

对照现有 README 的权限清单：新增的唯一实质权限是**辅助功能**；现有代码（`Sources/Foresight/HotKeys.swift:25-33`、`Sources/Foresight/Recorder.swift:34-36`）目前**完全没有** AX 调用，所以现在这份清单是「干净」的——一旦做全局听写，就要第一次引入 AX。

### 2.2 为什么「插到光标处」绕不开辅助功能

macOS 上把文字送进别的 App 的文本控件，公开 API 只有三条路，**每一条都要辅助功能权限**：

1. **AX 写值**：`AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute)` 拿到焦点控件 → `AXUIElementSetAttributeValue(el, kAXValueAttribute, 新文本)`。
2. **合成按键**：把文字放进 `CGEventKeyboardSetUnicodeString` 或写剪贴板后用 `CGEvent` 合成 ⌘V。macOS 10.14 起，**向其他进程投递合成事件需要辅助功能授权**（`AXIsProcessTrusted()`）。
3. **AX 触发菜单项**：找到前台 App 的「编辑 → 粘贴」菜单项并 `AXUIElementPerformAction(kAXPressAction)`。同样属于 AX。

> 补充：macOS 自带听写走的是私有 API。私有 API 在 App Store 不可用，用 Developer ID 签名非沙盒分发在技术上可行，但**没有兼容性承诺、随时可能失效，且企业 IT 审核几乎不会放行**——不建议作为路线。

因此：**辅助功能 = 「直插」的门票；没有它，只能停在「复制到剪贴板」**。这也正好解释了为什么你现有产品的「自动复制转写稿」是这套方案天然的安全网。

### 2.3 辅助功能能否被 MDM 预授权（必须实测的点）

| 手段 | 覆盖情况 | 备注 |
| --- | --- | --- |
| PPPC「隐私偏好」payload，`kTCCServiceMicrophone` → Allow | ✅ 官方支持，稳定 | 现有 Foresight 直接可用 |
| PPPC，`kTCCServiceListenEvent`（输入监控）→ Allow | ✅ 官方支持 | 但本方案建议换 Carbon 热键，直接不需要 |
| PPPC，`kTCCServiceAccessibility`（辅助功能）→ Allow | ⚠️ **各版本 / 各 MDM 实现不一致** | 官方文档列出的 PPPC 服务清单**没有**把「辅助功能」列为标准可配项；实践中有的企业环境能写进去、有的会被忽略。**这是本方案唯一的硬不确定点。** |

应对（按优先级）：

1. **实测**：向 IT 索取一个测试 PPPC profile，内含 `kTCCServiceAccessibility` 的 Allow 项，在测试机上验证 Foresight 是否被自动信任（`AXIsProcessTrusted() == true`）。这一步就是 §7 的 Phase 0。
2. **若可预授权** → 走完整 L2 体验（直插光标）。
3. **若不可预授权** → 产品按「用户手动授权一次」设计：
   - 首次使用引导「系统设置 → 隐私与安全性 → 辅助功能 → 添加 Foresight」；
   - 授权后**必须重启 App**（TCC 对已运行进程不生效）——这一点要在引导文案里写死，否则用户会以为授权失败；
   - 同时提供 L0 降级，让 IT 不批也能用。

> 补充一个容易踩的坑：**辅助功能授权绑定在代码签名身份上**。当前 Foresight 是 ad-hoc 签名（README「当前构建产物的实测属性」），每次重新构建 cdhash 都变 → **重新授权**。企业分发前必须先做 Developer ID 签名，否则「用户手动授权一次」的成本会被反复重建放大。

### 2.4 输入监控：建议直接换成零权限热键

现有实现：

- `⌥R` 唤出窗口 → Carbon `RegisterEventHotKey`（`Sources/Foresight/HotKeys.swift:41-63`），**零权限**，已可用。
- 右 ⌥ 单键开关录音 → `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)`（`Sources/Foresight/HotKeys.swift:25-33`），**需要输入监控**。

Carbon 热键的硬限制：**不能注册纯修饰键**（只有 ⌥ 没有第二个键），所以「右 ⌥ 单击」这种最舒服的手感无法用零权限方式实现。可行的低摩擦组合：

| 方案 | 权限 | 手感 | 备注 |
| --- | --- | --- | --- |
| 右 ⌥ 单击（现状） | 输入监控 | 最好 | 已被现有用户习惯绑定 |
| `⌃⌥Space` / `⌥Space` / `F5` 双击 | **零** | 一般 | 企业默认推荐；双击可进一步降低误触 |
| `⌥R` 复用 | 零 | 差（和唤出冲突） | 不建议 |

**建议**：企业包默认用「双击 `⌥Space`（或 F5 双击）」触发，用户可选开启「右 ⌥」并接受输入监控。这样**基础版零 TCC 权限**（除麦克风），把「辅助功能」降级成唯一的可选增强。

### 2.5 权限降级三档（产品定义）

| 档位 | 需要的权限 | 交互 | 覆盖场景 |
| --- | --- | --- | --- |
| **L2 直插** | 麦克风 + 辅助功能 | 文字直接出现在光标处 | 完整形态，企业目标形态 |
| **L1 自动粘贴** | 麦克风 + 辅助功能（仅用于合成 ⌘V） | 文字进剪贴板并自动粘贴 | 兼容性最好（见 §3.3），但会动剪贴板 |
| **L0 手动粘贴** | **仅麦克风** | 文字进剪贴板，提示「按 ⌘V」 | IT 不批辅助功能时的可用底线（现有「自动复制」即是） |

L0 需要额外注意：macOS 会对频繁读写剪贴板给出系统提示（较新版本还有来源提示），在长段落里体验一般，但完全可用。

---

## 3. 插入技术方案对比

### 3.1 三种写入方式

| 维度 | A. AX 直接写值 | B. 剪贴板 + 合成 ⌘V | C. 菜单「编辑→粘贴」（AX 触发） |
| --- | --- | --- | --- |
| 写入精度 | 需自行算光标位置（见 §5.1），光标易跳末尾 | 由目标 App 自己处理，**光标最准** | 同 B |
| 对富文本 / Markdown 的破坏 | 高（整体重写 value，可能丢格式、丢撤销栈） | 低（等同人工粘贴，保留撤销栈） | 低 |
| 剪贴板污染 | 无 | **有**（覆盖用户剪贴板） | 有 |
| 依赖的 AX 能力 | 读焦点 + 写 value + 读写 selected range | 仅需「合成事件」权限 | 需要枚举菜单树（AX 支持度参差） |
| 支持的 App | 有 `kAXValue` 且可写的控件 | 几乎所有支持粘贴的控件 | 同 B |
| 适合 | 简单文本框、需要保留剪贴板 | **默认首选** | 备用 |

### 3.2 推荐策略

**B 为主 + A 为辅 + L0 兜底**：

1. 默认走 B（剪贴板 + 合成 ⌘V）：兼容性最好、光标最准、撤销栈正常。
2. 文本极短且目标控件明确支持 AX 写值时可选 A（避免动剪贴板）——**建议先不做**，等兼容性矩阵跑完再决定。
3. 任何一步失败 → 退到 L0（只复制 + 提示）。
4. 「增量插入」的代价要说清楚：B 方案下增量插入意味着**每个 commit 都要覆盖一次剪贴板 + 合成一次 ⌘V**，用户撤销栈会被插成一堆小步，且剪贴板被反复改写。可行的折中：
   - **commit 粒度插入**（TinyASR 已有 `commit` 事件，停顿才 commit）——不是每个字都插；
   - 或者「说完一次性插入」——延迟高但最简单；
   - 或者「插入但标记为增量单元」——实测 `⌘Z` 的行为后再决定。

> 这一项是**产品体感的关键分叉点**，建议在 Phase 2 用同一段话对比三种策略的耗时与可撤销性后再定。

### 3.3 兼容性矩阵（待实测，此处为经验预期）

| 目标 App / 控件 | AX 写值 | 剪贴板 + ⌘V | 备注 |
| --- | --- | --- | --- |
| 备忘录 / TextEdit / 邮件正文（NSTextView） | ✅ | ✅ | 标准 AppKit 文本视图，两者都稳 |
| Safari（网页输入框） | ⚠️ | ✅ | AX 对网页元素的暴露不稳定 |
| Chrome / Chromium | ⚠️ | ✅ | 同上 |
| VS Code（Electron） | ❌/⚠️ | ✅ | 编辑器是自绘控件，AX value 常不可写 |
| Slack / 飞书 / 钉钉（Electron） | ❌ | ✅ | 同上 |
| Terminal.app | ❌ | ✅ | 终端 AX 不暴露文本，走粘贴即可 |
| Word / Excel / PowerPoint | ⚠️ | ✅ | 走粘贴更安全（保留格式） |
| 密码框（`kAXSecureTextFieldRole`） | ❌ | ❌ | 系统禁止写入，需明确拒绝并提示 |
| Xcode 源码编辑器 | ⚠️ | ✅ | — |

**结论**：B（粘贴）在兼容性上明显占优，这也是主流输入法/听写工具普遍采用「改剪贴板 + 合成 ⌘V」的原因。

---

## 4. 架构设计（基于现有代码的映射）

### 4.1 复用与新增

| 组件 | 处置 | 位置 |
| --- | --- | --- |
| 麦克风采集（16 kHz 单声道） | **完全复用** | `Sources/Foresight/Recorder.swift` |
| TinyASR 流式识别（commit / partial / replace / eou） | **完全复用**，但开**独立 session** | `Sources/Foresight/TinyASREngine.swift` |
| 模型预热（`engine.preload`） | **完全复用**（关键：首个按键要秒开） | `Sources/Foresight/TinyASREngine.swift:70-72` |
| 词级时间戳 / 时间戳分段 / 会议纪要 | **不用于听写模式**（听写稿不要 `[mm:ss]`） | `Sources/Foresight/AppState.swift:190-230` |
| 麦克风权限申请 | 复用，但听写模式应复用已有授权结果 | `Sources/Foresight/Recorder.swift:34-36` |
| 全局热键 | 扩展：新增 Carbon 组合热键（零权限） | `Sources/Foresight/HotKeys.swift` |
| HUD 浮层 | **新增**（`NSPanel` + `.floating` 层级、无焦点） | 新文件 |
| AX 焦点查询 + 文本写入 | **新增**（Accessibility 框架） | 新文件 |
| 权限状态检测 + 降级 | **新增**（`AXIsProcessTrusted()`） | 新文件 |
| 听写历史 / 偏好 | 复用 `Preferences.swift` + `HistoryStore.swift`（可挂独立分类） | — |

### 4.2 结构建议（不含实现）

```
ForesightApp / MenuBarExtra
  └── AppState (现有会议模式)          ← 不动
  └── DictationController (新增)        ← 听写模式编排
        ├── GlobalHotKey (新增, Carbon)  ← 零权限唤醒
        ├── Recorder (复用)              ← 采集
        ├── TinyASREngine (复用, 独立 session)
        ├── TextInserter (新增, AX)      ← 焦点控件定位 + 写入 + 降级
        └── DictationHUD (新增, NSPanel) ← 状态反馈 / 提示
```

### 4.3 关键时序

```
[按下 ⌥Space 双击]
  → GlobalHotKey 回调（Carbon，零权限）
  → 检查权限状态：麦克风？辅助功能？（辅助功能缺失 → 切 L0 并提示）
  → 记录「插入锚点」：此刻的 focused app + focused element（AX）
  → 启动 Recorder + ASR session（模型已预热）
  → HUD 显示「录音中」

[ASR commit 事件]
  → TextInserter.insert(文本)
      → 取当前 focused element → 合成 ⌘V 或 AX 写值
      → 失败 → 复制到剪贴板 + HUD 提示

[再按一次]
  → finishSession → flush 最后一段 partial → 插入
  → HUD 消失 → 回到常态
```

### 4.4 与「唤醒窗口」模式的关系

现有 `⌥R` 是「把 Foresight 自己的窗口拉到前面」——听写模式**恰好相反**：全程不能抢前台焦点，否则光标就丢了。因此：

- 听写模式下**不能**用现有的 `NSApp.activate(ignoringOtherApps: true)`（`Sources/Foresight/AppState.swift:85-90`）；
- HUD 必须是 **`NSWindow.Level.floating` 且 `canBecomeKey = false`** 的非激活浮层，否则会夺走输入焦点；
- 权限提示、错误提示要走 HUD / `NSUserNotification`，不能弹模态。

---

## 5. 关键技术难点与风险

### 5.1 插入位置（B4：插入点必须固定在「录音开始时的光标位置」）

这是最容易做错、也最影响体验的一点。

- 若用 A（AX 写值）：要读 `kAXSelectedTextRangeAttribute`（AXValue/CGPoint）拿到光标偏移 → 在原文本的该位置拼接 → 写回 → 再把 `kAXSelectedTextRange` 设回「原位置 + 已插入长度」。三步缺一不可，且**该属性并非所有控件都支持**。
- 若用 B（粘贴）：光标由目标 App 自己维护，天然正确；但**用户中途手动点别处移动光标，下一次 commit 就会插到新位置**。需要策略：
  - 策略 1：接受「以当前光标为准」（像系统听写那样，用户自己负责别乱动）；
  - 策略 2：每轮 commit 重新锚定到「上次插入结束位置」，用户动了就检测到 range 变化 → 提示或以用户新位置为准；
  - 建议：策略 1 + HUD 显示当前目标 App 名，让用户有感知。

### 5.2 系统级焦点查询脆弱（本次实测）

本次用 AX 探针在本机实测（详见 §8.2）：在**已授予辅助功能**的进程里调用 `AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)`，返回 `kAXErrorCannotComplete (-25204)`；当时前台 App 是 `loginwindow`（登录窗口/锁屏），系统里没有可聚焦的文本控件。

含义：

1. **必须处理错误路径**：不能假设「拿到焦点元素」一定成功；要有重试、超时、以及「无焦点控件」时的明确提示。
2. **查询时机很关键**：应在「录音开始」和「每次 commit」两个时刻**重新查询**焦点，而不是缓存一个元素对象（目标 App 可能已经切换 / 重建控件）。
3. 锁屏 / 屏幕保护 / 切换 Space 时系统级 AX 查询都可能失败——需要在这些场景下优雅退出而不是崩溃。

### 5.3 兼容性碎片化

见 §3.3。要接受一个现实：**「直插」在部分主流编辑器里做不到**，这正是选择粘贴路线的理由。

### 5.4 隐私与合规

- 语音在本机识别（不外发），对企业的数据管控友好——这是相对云端听写的**核心优势**，应在产品与 IT 沟通中强调。
- 但「麦克风权限 + 全局热键 + 随时录音」在企业里是**敏感组合**，需要：
  - 录音时的明确视觉反馈（系统橙色麦克风指示器 + 我们自己的 HUD）；
  - 会议 / 共享屏幕场景给出提示，避免他人无感知的录音；
  - 在 IT 沟通材料里写清「音频不出本机、模型在本地、听写模式没有网络请求（除非用户主动用 AI 功能）」。
- AI 功能（翻译 / 润色 / 纪要）走 `api.minimaxi.com`——**听写模式默认关闭 AI**，需要 IT 放行域名或干脆不请求。

### 5.5 延迟预算

| 环节 | 预期 | 风险 |
| --- | --- | --- |
| 快捷键 → 开始录音 | < 100 ms | 模型未预热时会到秒级（已有 `preload` 缓解） |
| 语音 → 首个 commit | 取决于 TinyASR 的 VAD / 分段策略 | 若 commit 太晚，用户会觉得「没反应」 |
| commit → 文字上屏 | < 50 ms（合成按键）/ < 200 ms（AX 写值） | AX 写值在大文本域上可能更慢 |

建议在 Phase 2 实测 TinyASR 在「口语输入」场景下的 commit 粒度，再决定「增量插入」还是「结束才插入」。

### 5.6 输入法（IME）冲突

- 合成 ⌘V 走剪贴板，**不经过中文输入法**，因此不会出现候选窗残留、标点全角半角问题——这是粘贴路线的额外好处。
- 但如果用户正在用输入法打字（候选窗打开），此时按热键开始听写会与之打架：建议检测到 IME 组合窗时给出提示或延后启动。

---

## 6. 企业 macOS 落地

### 6.1 打包与签名（必须先做，否则权限模型不成立）

| 现状（README 实测） | 企业落地要求 |
| --- | --- |
| ad-hoc 签名、`TeamIdentifier=not set` | 换 **Developer ID Application** 签名（`codesign --options runtime --timestamp`） |
| `spctl -a -vvv` → rejected | **公证 + 装订**：`xcrun notarytool submit` → `xcrun stapler staple` |
| 无 entitlements | 保持无 entitlement 即可（AX 不需要 entitlement）；未来若要 App Sandbox 也不影响 AX |
| arm64 单架构 | 若目标机有 Intel，需出 x86_64 包 |
| 每次重建 cdhash 变 → 权限失效 | **签名稳定后，麦克风 / 输入监控 / 辅助功能的授权才稳定**（企业规模化的前提） |

### 6.2 MDM 配置清单（需要 IT 配合的项）

| 项 | payload / 键 | 值 | 备注 |
| --- | --- | --- | --- |
| 麦克风 | PPPC → `kTCCServiceMicrophone` | `Authorization: Allow`，Identifier = `com.lex.foresight` | 标准支持 |
| 输入监控（若保留右 ⌥ 方案） | PPPC → `kTCCServiceListenEvent` | Allow | 建议直接用 Carbon 热键省掉 |
| **辅助功能** | 尝试 PPPC → `kTCCServiceAccessibility` | Allow | ⚠️ 覆盖性不确定，**Phase 0 必测** |
| 应用放行 | 「仅允许 App Store / 指定开发者」类策略 | 把 Developer ID Team ID 加入白名单 | 否则跑不起来 |
| 登录项（可选） | 免登启动 | 建议**不开**（企业策略常禁），由用户手动开 | 菜单栏常驻即可 |
| 网络（可选） | 防火墙 / 代理 | 仅在需要 AI 功能时放行 `api.minimaxi.com` | 听写模式不需要网络 |

### 6.3 企业分发形态建议

- **不装 pkg/dmg、不写 `/Applications`、不装 LaunchAgent、不用 SMAppService 登录项**——沿用现有 README 的「免安装」形态：`tar` 打包 → 拷到 `~/Applications` → 首次右键放行。这条路已经在现有 README 里验证过。
- 辅助功能授权无法用 PPPC 批量下发时，退而求其次：用 MDM 的预授权脚本在首次启动时自动打开系统设置对应面板（体验仍需人工点一次）。
- 提供一个**只读的权限自检页**（菜单栏 → 「权限体检」）：逐项显示 麦克风 / 辅助功能 / 输入监控 的当前状态 + 一键跳转对应设置面板。这对 IT 大规模推广的价值很大（用户最大的卡点就是「不知道缺哪个权限、去哪开」）。

### 6.4 红线（一定会跑不起来的情况）

沿用 README「企业策略下的红线」表格，追加：

| 策略 | 结果 | 绕法 |
| --- | --- | --- |
| 禁辅助功能且不可由用户授予 | 直插不可用 | 降级 L0（复制 + 手动粘贴），需产品提前设计 |
| 仅允许 App Store 应用 / 指定开发者 | 跑不起来 | Developer ID 签名 + 公证 + IT 白名单 |
| 禁麦克风 | 跑不起来 | PPPC 放行（你已确认企业允许） |
| 禁后台 / 禁常驻菜单栏 | 体验降级 | 手动启动 |
| 严格审计（禁止任何全局键盘监听） | 只保留 Carbon 热键 + AX 写入 | 右 ⌥ 方案不可用（避免输入监控） |

### 6.5 需要问 IT 的问题清单（可直接转发）

1. 是否支持用 PPPC 预授权「辅助功能（Accessibility）」给 `com.lex.foresight`？如果不支持，是否有其他批量下发方式？
2. 麦克风、输入监控是否已在 Privacy Preferences 中设为 Allow？
3. 是否有「允许列表」类限制？Developer ID 签名后的 Team ID 如何报备？
4. 是否允许应用在登录项常驻 / 后台常驻？是否有 EDR 会拦截辅助功能 API 调用？
5. 是否允许发起 `api.minimaxi.com` 的出站请求（仅 AI 功能用；听写模式不需要）？
6. 是否有「剪贴板监控」类安全策略（影响粘贴方案的体感）？
7. 是否有对合成键入事件的检测 / 审计策略（EDR 可能上报 CGEvent 注入）？

---

## 7. 分阶段验证计划（建议按此推进，先验证再投入）

| 阶段 | 目标 | 交付物 | 验收标准 | 预估工作量 |
| --- | --- | --- | --- | --- |
| **Phase 0　探针** | 验证 C3/C4/C8：辅助功能能否预授权；AX 读 / 写焦点控件是否可行；哪些 App 可写 | 一个 30–80 行的独立探针程序（非正式产品），输出 JSON 报告 | ① 测试机上 PPPC 辅助功能预授权成功或失败有明确结论；② 在备忘录 / Chrome / VS Code / Terminal 四类目标上给出「可直插 / 只能粘贴」矩阵 | 0.5–1 天（含与 IT 沟通） |
| **Phase 1　最小可用** | 一个最小 .app：Carbon 热键 → 录音 → 停止后把文字粘到当前光标处 | 不含 HUD、不含增量插入 | 在备忘录里 10/10 次成功插入 | 2–3 天 |
| **Phase 2　体验成型** | 接入现有 TinyASR + HUD + 增量插入 + 权限降级 + 权限体检页 | 集成进 Foresight 听写模式 | 端到端延迟可接受；L0/L1/L2 三档均可用且切换正确 | 3–5 天 |
| **Phase 3　企业化** | Developer ID 签名 + 公证 + MDM 材料 + IT 问答 + 兼容性回归 | 分发包 + IT 沟通材料 | 在 2 台受管机器上完成「授权 → 使用」全流程 | 2–3 天 + IT 排期 |

**总计约 2 周**（不含 IT 响应时间）。Phase 0 是**决策闸门**：如果辅助功能无法预授权且企业不允许用户手动授权，则整个「直插」形态不成立，应把资源投向 L0/L1（复制 + 粘贴）形态。

### 7.1 Phase 0 探针（示例骨架，仅供评估，不集成）

```swift
// 探针意图：
// 1) 辅助功能是否已授权（并触发系统授权弹窗）
// 2) 读取当前焦点 App / 焦点控件 / 角色 / 当前文本 / 光标位置
// 3) 尝试写入一小段测试文本，观察目标控件是否接受
// 4) 输出 JSON，供兼容性矩阵统计
let trusted = AXIsProcessTrustedWithOptions(
    [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
let sys = AXUIElementCreateSystemWide()
var focused: CFTypeRef?
let err = AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused)
// err == -25204 (kAXErrorCannotComplete) 说明当前没有可聚焦控件（例如锁屏 / 登录窗口）
// AXUIElementSetAttributeValue(el, kAXValueAttribute, 新文本) —— 直插路径
// CGEvent + kCGEventKeyDown(kVK_ANsi_V, cmd) —— 粘贴路径
```

---

## 8. 本次评估的实测记录

### 8.1 已核对的事实

- 现有代码路径：`HotKeys.swift:25-33`（输入监控依赖）、`HotKeys.swift:41-63`（Carbon 热键，零权限）、`Recorder.swift:34-36`（麦克风授权）、`AppState.swift:85-90`（`NSApp.activate` 会抢焦点，听写模式需绕开）、`TinyASREngine.swift:70-72`（模型预热）。
- 当前构建产物：无 entitlements、ad-hoc 签名、`spctl` rejected（README 已实测，结论沿用）。
- 目标环境：macOS 27.3 / arm64。

### 8.2 AX 探针实测（本机）

```
AXIsProcessTrusted: true                      // 探测进程本身已被信任
frontmost: loginwindow pid: 181               // 前台是登录窗口（无可聚焦控件）
focusedApp err: -25204                        // kAXErrorCannotComplete
focusedEl  err: -25204                        // kAXErrorCannotComplete（重试 3 次均失败）
```

**读法**：授权链路本身是通的（`AXIsProcessTrusted` 为 true），失败原因是**系统当前没有可聚焦的文本控件**。这同时暴露了一个必须写进设计的约束：**系统级焦点查询会失败，必须有重试与明确降级**。

**未验证**：端到端「写入到真实 App 的光标处」——本次探测环境处于登录窗口状态，无法做。这正是 Phase 0 要在真人登录的图形会话里补上的部分，本文的兼容性矩阵因此标注为「经验预期，待实测」。

---

## 9. 决策建议

1. **做，但按 Phase 0 先验证再投入**。技术路径清晰，风险集中在两个可验证的点上（辅助功能可否预授权、目标控件可写性），都能用 1 天内的小探针证伪。
2. **产品形态**：在现有 Foresight 内加「听写模式」，复用采集 / ASR / 预热；不新建独立 App。
3. **权限策略**：基础版**只要求麦克风**（Carbon 热键 + L0 复制模式），「辅助功能直插」作为可选增强——这样即使 IT 不批辅助功能，产品仍然可用、不阻塞分发。
4. **企业工作重心不是写代码，是权限谈判**：Developer ID 签名、公证、PPPC 麦克风放行、辅助功能的预授权可行性，这四件事必须在 Phase 0 就和 IT 敲定。
5. **对外卖点**：音频 100% 本地、零网络、可自带模型；相比企业常见的云端听写，这是最容易过审的差异点。

---

## 10. 开放问题（需你或 IT 回答）

| # | 问题 | 影响 | 谁来答 |
| --- | --- | --- | --- |
| Q1 | 企业的 MDM 是否支持 PPPC 预授权「辅助功能」？ | 决定 L2 是否成立 | IT |
| Q2 | 企业是否允许用户手动授予辅助功能（系统设置里勾选）？ | 决定降级流程设计 | IT / 法务 |
| Q3 | 目标 App 范围：主要是浏览器、Office、还是 VS Code / IM（Electron）？ | 决定粘贴路线够不够 | 需求方 |
| Q4 | 听写内容是否会进入「会议」场景（涉及他人）？ | 决定合规要求与 HUD 设计 | 业务方 |
| Q5 | 是否要求与现有会议记录功能打通（听写稿入历史库）？ | 决定 AppState / HistoryStore 改动面 | 需求方 |
| Q6 | 企业是否有 EDR 会拦截合成键入事件（CGEvent）或辅助功能 API？ | 决定粘贴路线是否可用 | IT |
| Q7 | Intel Mac 是否在目标机范围内？ | 决定是否要出 x86_64 包 | 需求方 |
