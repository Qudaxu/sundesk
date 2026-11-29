# Milestone 2 调研记录：Moonlight / Sunshine 官方能力边界与 Windows 输入链路分析

> 调研日期：2026-11-28
> 合规边界：严格遵守 `AGENTS.md`（仅检索官方公开文档、Release Notes、用户讨论与 Microsoft Learn 官方 API 规范，未下载、查看或引用任何 Sunshine / Moonlight 源码）。

---

## 1. 官方能力边界结论

### 1.1 Moonlight PC 官方客户端（含 v6.1 / v6.2）

- **无原生办公键位映射 / 组合键重写接口**：Moonlight PC 官方设置未提供客户端侧的自定义键位映射或 Windows→macOS 办公快捷键重写（`Ctrl+C/V → Cmd+C/V`）。社区相关需求（如 `moonlight-qt` Issue `#693`、Issue `#985`）长期停留在功能请求或外部工具绕行阶段，未提供面向第三方伴侣程序的公开输入注入接口。
- **唯一相关的公开键盘设置**：
  - **Capture system keyboard shortcuts（捕获系统快捷键）**：开启后由 Moonlight 通过 Windows 低级键盘钩子（`WH_KEYBOARD_LL`）拦截 `Win`、`Alt+Tab`、`Ctrl+Shift+Esc` 等系统热键并直传远端，防止本地 Windows Shell 抢占。
  - 串流会话内提供 `Ctrl + Alt + Shift + Z` 动态切换键鼠捕获开关。
- **v6.2.0 变更确认**：v6.2.0 主要更新为渲染与解码（macOS 默认 libplacebo、实验性 YUV 4:4:4、HDR 软件解码、安全漏洞修复），未新增客户端键位重映射接口。

**参考来源**：
- Moonlight 官方站点与快捷键文档：`https://moonlight-stream.org/`
- `moonlight-qt` 公开功能讨论：`https://github.com/moonlight-stream/moonlight-qt/issues/693`、`https://github.com/moonlight-stream/moonlight-qt/issues/985`

---

### 1.2 Sunshine 官方配置（macOS 宿主机 `~/.config/sunshine/sunshine.conf`）

- **`keybindings`**：支持在 `sunshine.conf` 中配置十六进制键值对数组，将客户端单个键码静态映射为宿主机键码（例如静态交换左 `Win` 与左 `Alt`）。
- **`key_rightalt_to_key_win`**：支持将右 `Alt` 映射为宿主机 `Win` / `Command`。
- **能力边界**：上述选项均为**静态单键 1:1 替换**，无法表达 `uu_office` 所需的**条件组合键重写**（如仅将 `LCtrl + C/V/A/...` 改写为 `Cmd + ...`，同时保留 `LCtrl + Tab` 和 `RCtrl + C`），且修改配置需重启或重载 Sunshine，无法按客户端模式热切换。

**参考来源**：
- Sunshine 官方配置文档：`https://docs.lizardbyte.dev/projects/sunshine/`

---

### 1.3 Windows 官方 Win32 输入 API 规范（Microsoft Learn）

1. **`WH_KEYBOARD_LL` 钩子链为严格 LIFO（后进先出）顺序**：
   - `SetWindowsHookExW` 总是将新安装的钩子插入钩子链的**头部**。
   - **最后安装的钩子最先收到事件**；若上游钩子返回非零值吞掉事件且不调用 `CallNextHookEx`，链中更早安装的下游钩子完全收不到该事件。
2. **`SendInput` 与 `LLKHF_INJECTED`**：
   - 通过 `SendInput` 注入的键盘事件会重新进入 `WH_KEYBOARD_LL` 链头，系统自动在 `KBDLLHOOKSTRUCT.flags` 中置位 `LLKHF_INJECTED`（`0x10`）。
   - 若某下游 `WH_KEYBOARD_LL` 钩子主动过滤 `LLKHF_INJECTED`，则无法接收来自上游 `SendInput` 的合成键。
3. **`RegisterRawInputDevices` (`RIDEV_NOHOTKEYS`)**：
   - 仅对调用方自身注册的窗口生效，且官方明确说明 `ALT+TAB`、Windows Shell 系统级热键仍由操作系统处理，不能替外部进程 `Moonlight.exe` 屏蔽 `Win+A` 等 Shell 热键。

**参考来源**：
- `SetWindowsHookExW`：`https://learn.microsoft.com/windows/win32/api/winuser/nf-winuser-setwindowshookexw`
- `LowLevelKeyboardProc`：`https://learn.microsoft.com/windows/win32/api/winuser/nc-winuser-hookproc`
- `KBDLLHOOKSTRUCT`：`https://learn.microsoft.com/windows/win32/api/winuser/ns-winuser-kbdllhookstruct`
- `RegisterRawInputDevices` / `RAWINPUTDEVICE` (`RIDEV_NOHOTKEYS`)：`https://learn.microsoft.com/windows/win32/api/winuser/ns-winuser-rawinputdevice`

---

## 2. 结合现有代码的根因假设

对照 `apps/win-companion/src/hook/KeyboardHookService.cpp` 与 `docs/MILESTONE_2_PLAN.md` §4.2 的真机阻断现象：

- **现状代码**：`KeyboardHookService::HookThreadMain` 仅在启动时调用一次 `SetWindowsHookExW(WH_KEYBOARD_LL, ...)`；`ForegroundWinEventProc` 在检测到 `Moonlight.exe` 获焦时**没有重挂钩子**。
- **为什么“捕获开启”时 SunDeck 收不到物理按键**：
  - SunDeck 先于 Moonlight 串流窗口启动；Moonlight 在串流启动/获焦并开启“捕获系统快捷键”时安装了自己的 `WH_KEYBOARD_LL` 钩子。
  - 按 Win32 LIFO 规则，Moonlight 的钩子位于链头（SunDeck 之前），直接消费了系统/修饰按键事件，导致下游的 SunDeck 漏键。
- **为什么“捕获关闭”时 `SendInput` 会触发本地 Shell**：
  - 关闭捕获后 Moonlight 不再拦截系统热键，SunDeck 虽然能收到物理键，但 `SendInput` 注入的 `Win+A` 经 SunDeck 放行后直接进入 Windows Shell，触发“快速设置”。

---

## 3. 推荐的下一步验证路径（纯合规、不引入冷门键位）

### 候选 B1（优先，纯 Windows 单次真机 A/B 验证）：LIFO 链头重挂 + 统一 `SendInput` + Moonlight 开启捕获

- **原理**：
  1. 保持 Moonlight 开启原生 **“捕获系统快捷键”**（由 Moonlight 原生阻断 Windows Shell 热键，保留原生键盘手感）。
  2. 当 `Moonlight.exe` 获焦（或串流窗口出现）时，SunDeck 在钩子线程内执行 `UnhookWindowsHookEx` + `SetWindowsHookExW` 将自身重新置顶至 `WH_KEYBOARD_LL` 链头（排在 Moonlight 钩子之前）。
  3. 物理 `LCtrl + A` 先被链头的 SunDeck 捕获并吞掉，改用**统一 `SendInput`**（带 `kSunDeckExtraInfo`）注入 `LWin + A`。
  4. `SendInput` 事件重新进入链头 → SunDeck 放行 → 下游的 **Moonlight 钩子**收到 `LWin + A`，将其作为 `⌘ + A` 发给 Mac，并由 Moonlight 吞掉以阻止本地“快速设置”。
- **关键待验证假设（必须真机实测）**：
  - **Moonlight 6.2.0 的捕获钩子是否处理 `LLKHF_INJECTED` 注入事件**？
  - 若处理：纯 Windows 即可闭环，且无需牺牲 Moonlight 原生键盘体验。
  - 若 Moonlight 明确丢弃 `LLKHF_INJECTED` 事件：则任何用户态 `SendInput` 在捕获开启时都会被 Moonlight 忽略，纯 Windows 用户态无解（需要转向候选 B2）。

### 候选 B2（若 B1 真机证实 Moonlight 忽略 `LLKHF_INJECTED` 时的备选）：Mac 端原生键位直接重写（不使用冷门键位）

- **原理**：Windows 端保持 Moonlight 开启原生捕获，不做 `Ctrl→Win` 改写，也不使用 `F13–F24` 等冷门键；所有按键以 Moonlight 原生方式直达 Mac，由 `apps/mac-companion`（`CGEventTap`）直接把 `⌃ Control + {C,V,X,Z,A,...}` 映射为 `⌘ Command + ...`（仅在当前模式为 `uu_office` 且由 Sunshine 远程会话激活时生效）。
- **优缺点**：完全保留 Moonlight 原生键盘体验、彻底规避 Windows Shell 抢占与钩子冲突；代价是 `uu_office` 的组合键重写从 Windows 侧移至 Mac 侧，需要 macOS 辅助功能权限并调整 M2 架构分工。


---

## 4. 方案 B2 深度评估：Mac 端 `CGEventTap` 原生键位重写与鼠标隐藏治理

> 评估目标：在 Windows 侧保留 Moonlight 原生键盘链路（开启“捕获系统快捷键”，不使用冷门键位），将键位映射与鼠标光标恢复统一落在 `apps/mac-companion`（macOS 原生事件层）。

### 4.1 方案 B2 是否会造成目标键位之外的按键冲突？

结论：**只要满足以下 5 项设计约束，B2 不会引入额外误伤，且比纯 Windows 钩子具备更强的场景识别能力（可感知当前 Mac 前台应用）。**

#### 完整冲突矩阵与防护规则

| 场景 / 按键类别 | 潜在冲突点 | B2 防护设计 | 残留风险 |
| :--- | :--- | :--- | :--- |
| **普通打字、中文输入法选词（1–9）、Delete/Backspace、方向键、F1–F12** | 无 `LCtrl` / `LAlt+Tab` 修饰，是否受影响？ | 入口按修饰键快速放行，**完全不修改事件** | 无 |
| **macOS 自身系统快捷键**<br>`Ctrl+Space`（切输入法）、`Ctrl+←/→/↑/↓`（调度中心/切换桌面）、`LCtrl+Tab`（切标签页） | 这些组合键也带 `LCtrl` | 严格白名单匹配，仅重写 `uu_office` 约定的 13 组键（`C,V,X,Z,A,S,F,W,T,R,N,P` 与 `Y`），其余 `LCtrl+*` 原样放行 | 无 |
| **多修饰键叠加组合**<br>`Ctrl+Cmd+F`（全屏）、`Ctrl+Cmd+Q`（锁屏）、`Ctrl+Cmd+Space`（表情）、`Ctrl+Option+*`（分屏工具如 Rectangle/Magnet） | 虽包含 `LCtrl + F` 等字母，但同时按住了 `Cmd` 或 `Option` | **严格修饰键集合匹配**：仅当活跃修饰键为 `{LCtrl}` 或 `{LCtrl, Shift}` 时才触发重写；一旦同时按下 `Command` 或 `Option`，立刻原样放行 | 无 |
| **左/右 Control 区分**<br>终端 `RCtrl+C`（SIGINT） | 需区分左 Ctrl 与右 Ctrl | 在 `flagsChanged` 中按硬件键码（`kVK_Control = 0x3B` vs `kVK_RightControl = 0x3E`）及设备级标志位独立追踪左右 Ctrl；`RCtrl` 组合全部原样放行 | 需真机确认 Sunshine 注入的 `RCtrl` 键码是否保留 `0x3E`（若 Sunshine 归一化为左 Ctrl，需依赖下方“终端应用智能直通”兜底） |
| **终端类应用 / Emacs 键绑定**<br>Terminal、iTerm2、Warp、Ghostty、Alacritty、Kitty、WezTerm 中的 `Ctrl+C/Z/R/A/W/P/N` | Windows 办公用户切到终端时按 `Ctrl+C` 通常想发 `SIGINT`，而不是复制 | **B2 独有商业化优势**：通过 `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` 实时感知 Mac 前台应用，内置**终端类 App 自动直通（可配置白名单）**；同时保留一键暂停快捷键 | 需在 UI 明确提示并允许用户自定义应用例外列表 |
| **输入法快捷键冲突**<br>部分中文输入法的 `Ctrl+Shift+F`（繁简切换） | 与已确认的 `LCtrl+Shift+F → Cmd+Shift+F`（IDE 全局搜索）重叠 | 属于产品规则取舍（已在 `MILESTONE_2_PLAN.md` §5 确认保留 `Ctrl+Shift+F` 用于全局搜索）；用户可通过配置或关闭该项自定义 | 已知可控取舍 |
| **物理键盘 / iPad·MacBook 控端误伤** | Mac mini 本机直连键盘，或用 MacBook / iPad Moonlight 连入时，不应触发 Win-to-Mac 重写 | 1. **仅在远程会话激活且当前模式非 `bypass` 时启用 Tap**；<br>2. 通过 `CGEventField.eventSourceUnixProcessID`（或源标识）优先只处理 Sunshine 进程注入的事件，**跳过 Mac 本机物理键盘事件**；<br>3. 后续结合配对端设备类型（Windows 才自动启用 `uu_office`，Mac/iPad 客户端默认直通） | 需真机实测 Sunshine 注入事件在 `kCGSessionEventTap` 中的 `eventSourceUnixProcessID` 表现 |
| **跨平台应用修饰键一致性**<br>Chrome / Electron / JetBrains / 游戏 | 部分应用除读取 `keyDown.flags` 外，还会监听 `flagsChanged` 追踪修饰键状态 | 重写组合键时按完整序列投递（临时释放 `Control` flagsChanged → 按下 `Command`（及 `Shift`）flagsChanged → 投递目标 `keyDown`/`keyUp` → 还原修饰键状态），并在失焦/断连/模式切换时统一清理 | 需真机在备忘录、Chrome、VS Code、终端四类场景实测 |

### 4.2 Moonlight 原生键盘链路“鼠标自动隐藏”问题根因与治理

#### 根因定位（已与 macOS 官方机制及 Sunshine 公开 Issue 印证）

1. **为什么打字、输入法选词（1/2/3/4）和 Delete/Backspace 会隐藏鼠标**：
   - 这是 **macOS AppKit 的系统级强制行为**（文本输入组件在收到可打印字符、输入法候选数字键、删除键时自动调用 `NSCursor.setHiddenUntilMouseMoves(true)`，防止光标遮挡文字）；macOS **没有** `defaults write` 或系统开关可以全局关闭。
2. **为什么鼠标移动后不恢复，必须滑到 Dock 栏才出现**：
   - 本机使用物理鼠标时，WindowServer 收到硬件层指针移动会立即解除 `setHiddenUntilMouseMoves(true)`；
   - 但在 Sunshine/Moonlight 远程串流中，Sunshine 注入的合成鼠标移动事件（`CGEventPost`）**无法可靠重置 WindowServer 的 `setHiddenUntilMouseMoves` 状态**，导致 `CGCursorIsVisible()` 持续为 `0`；
   - 当鼠标移到 **macOS Dock** 时，Dock 触发光标样式切换/窗口区域重绘，强迫 WindowServer 重新评估光标可见性，光标才重新出现。

#### SunDeck Mac Companion 的治理方案（可与 B2 一并落地）

由于 `apps/mac-companion` 本身采用官网 DMG + Developer ID 公证分发（已允许调用 CoreGraphics 底层接口）且 B2 已具备常驻 `CGEventTap` 与辅助功能权限，可在远端会话期间增加**“远程光标防消失守护（Cursor Visibility Guard）”**：

- **触发条件**：在 `CGEventTap` 监听到 `mouseMoved`（或拖拽）事件，且检测到 `CGCursorIsVisible() == false`（刚被键盘输入/输入法隐藏、且 Sunshine 鼠标移动未能唤醒）时触发（加节流防抖，如 ≥ 50ms）。
- **候选唤醒机制（需在本机 macOS 实测验证哪种最稳、无闪烁）**：
  1. **方案 C1（优先验证）**：通过 `CGSSetConnectionProperty(..., "SetsCursorInBackground", kCFBooleanTrue)` 赋予后台进程操作光标权限 + 调用 `NSCursor.setHiddenUntilMouseMoves(false)` / `CGDisplayShowCursor(CGMainDisplayID())` 直接解除隐藏状态。
  2. **方案 C2（兜底验证）**：若 macOS 新版本对 `setHiddenUntilMouseMoves` 强隔离应用连接，则在检测到 `!CGCursorIsVisible()` 时短暂刷新一个极轻量、零焦点抢占的透明光标层或触发光标重置，迫使 WindowServer 重绘光标（等效“移到 Dock”但不移动用户鼠标、不打断输入法焦点）。
- **商业化价值**：该问题并非 B2 引入，而是 Sunshine 控 Mac 的高频原生痛点；由 `SunDeck Mac Companion` 统一治愈后，可显著提升远程办公体验并作为产品核心卖点之一。


---

## 5. 本机真机探针实测结果（2026-11-28）

通过临时探针实测验证，两项核心结论已全部敲定：

### 5.1 验证 1：B2 键盘链路（`/tmp/b2_keys.log`）— 100% 通过

- **权限**：`AXIsProcessTrusted = true`，`CGEvent.tapCreate(.cgSessionEventTap, .headInsertEventTap, .defaultTap)` 创建成功。
- **远程 vs 本机识别**：所有 Moonlight/Sunshine 注入事件稳定携带 `srcPID = <Sunshine PID>`（进程名 `Sunshine`），可 100% 精准隔离本机物理键盘（`srcPID = 0`）。
- **左右修饰键保留**：
  - `LCtrl`：`0x3B`，`flags = 0x20040001 [Ctrl+devLCtrl]`
  - `RCtrl`：`0x3E`，`flags = 0x20042000 [Ctrl+devRCtrl]`
  - `LWin` → `LCmd (0x37)`、`LAlt` → `LAlt (0x3A)`、`LWin+Space` → `LCmd+Space` 原生直达。
- **细节发现**：Windows 按住 `LAlt` 时会连发 `FLAGS key=LAlt (0x3A)`，状态机需对重复的 `flagsChanged` 按下事件做幂等去重。

### 5.2 验证 2：鼠标自动隐藏与唤醒（`/tmp/b2_cursor_*.log`）— 已找到 100% 稳定方案

| 策略 | 实现方式 | 实测结果 | 结论 |
| :--- | :--- | :--- | :--- |
| C1 | `SetsCursorInBackground` + `NSCursor.setHiddenUntilMouseMoves(false)` + `CGDisplayShowCursor` | 失败（`CGCursorIsVisible` 保持 `false`） | 排除 |
| C2 | C1 + 同坐标 `CGWarpMouseCursorPosition` + `NSCursor.arrow.set()` | 失败 | 排除 |
| C3 | 4×4 无焦点透明 `NSPanel` 闪烁 | 失败 | 排除 |
| D1 | SkyLight 私有符号 `SLSRevealCursor(cid)`（返回 `0`） | 失败（macOS 15+ 跨进程隔离） | 排除 |
| D2 | `CGEventPost(.cghidEventTap)` 注入非零 `delta=(1,0)` | 失败（Sunshine 原生事件本身已带非零 `delta`） | 排除 |
| D3 | 瞬触顶部菜单栏 `y=0` | 失败（实测 `y=0` 不会解除 Obscure） | 排除 |
| E1 | IOKit `IOHIDPostEvent(NX_MOUSEMOVED)`（`kr=0`） | 失败 | 排除 |
| **E2** | **瞬触 Dock 区域（约 15ms）后立即归位** | **15/15 次 100% 立刻唤醒**（耗时 ~16ms），恢复原生满帧 macOS 光标（含工字/手形/缩放态） | **首选主方案** |
| **E3** | **仅当 `CGCursorIsVisible()==false` 时渲染 `cursorWindow` 级点击穿透箭头层** | **100% 有效**，不移动光标、不闪 Dock；但受 AppKit 合成帧延迟影响，流畅度略逊于 E2，且固定箭头形态 | **极端全屏场景自动兜底** |

### 5.3 生产级 Cursor Visibility Guard 架构定型（E2 主 + E3 兜底）

1. **动态适配 Dock 位置**：通过 `com.apple.dock` 的 `orientation`（`bottom` / `left` / `right`）与 `NSScreen.frame` / `visibleFrame` 动态计算唤醒坐标，不写死底部居中。
2. **绝不阻塞 `CGEventTap` 回调**：回调内微秒级返回，将 E2 归位逻辑派发至独立串行队列；**且仅在无鼠标按键按下（非拖拽/非框选）且 `srcPID == Sunshine` 的 `mouseMoved` 时触发**，避免干扰文字拖选。
3. **E3 自动兜底**：若在全屏视频/游戏或 Dock 不可达场景下 E2 触发后 `CGCursorIsVisible()` 仍为 `false`，自动无缝启用 E3 光标层兜底，待 `CGCursorIsVisible()` 恢复 `true` 或重新开始打字时立刻隐身。
