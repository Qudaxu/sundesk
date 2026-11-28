# SunDeck（暂定名）— Sunshine/Moonlight 商业化办公伴侣套件 PRD 与技术架构文档

> **文档用途**：可直接作为 Code Agent（Codex / Claude Code / Kimi Code 等）的系统上下文与开发蓝图。  
> **产品定位**：基于 Sunshine + Moonlight 生态的独立商业化“办公体验增强伴侣”，将极客向的开源游戏串流方案，封装为开箱即用、媲美 UU 远程的四端（Windows / macOS / iOS / 鸿蒙）远程 Mac mini 办公方案。

---

## 1. 产品背景与四端覆盖策略

原版 Sunshine + Moonlight 具备游戏级低延迟（60~120fps、YUV 4:4:4 文字锐利）与零服务器成本优势，但存在**无头 Mac 黑屏/黑边、无剪贴板与文件传输、Win 控 Mac 键位割裂、网络与参数配置门槛高**四大核心痛点。

本产品不重复开发音视频采集与串流引擎，而是通过**独立伴侣进程 + 外部联动机制**补齐上述短板，实现四端覆盖：

| 目标端 | 视频串流与基础交互（复用生态） | 本产品提供的商业化增强能力 |
| :--- | :--- | :--- |
| **macOS（被控端：Mac mini）** | 官方原版 Sunshine | **SunDeck Mac Companion**：动态 HiDPI 虚拟屏引擎、Sunshine 联动桥接、防休眠/防黑屏守护、剪贴板/文件同步服务端、一键配置向导 |
| **Windows（主控端）** | 官方原版 Moonlight | **SunDeck Win Companion**：焦点感知全局键盘钩子（Win-to-Mac 键位映射 + 办公模式）、双向剪贴板同步、快捷键/拖拽传文件、设备发现与快捷启动 |
| **iOS / iPadOS（移动控端）** | 官方原版 Moonlight | 无需安装额外 App 即可享受 **Mac 端自动按设备物理分辨率创建无黑边 HiDPI 虚拟屏**；后续版本通过浏览器 PWA 或轻量端补齐剪贴板/快捷指令 |
| **HarmonyOS NEXT（鸿蒙控端）** | 社区版 Moonlight OHOS | 同 iOS，连接时由 Sunshine 上报客户端分辨率触发 Mac 端无黑边动态虚拟屏；后续通过 ArkWeb 轻壳/PWA 补齐剪贴板与文件互传 |

---

## 2. 开源合规边界与法律红线（Code Agent 强制约束）

Sunshine 与 Moonlight 均采用强传染性的 **GPL-3.0** 协议。为确保本产品未来可 100% 闭源商业化，开发过程中必须严格遵守以下架构红线：

1. **禁止源码耦合**：严禁将 Sunshine 或 Moonlight 的任何源码、头文件、静态库或动态库直接引入、修改或编译进本产品仓库。
2. **禁止捆绑魔改分发**：本产品安装包不得内嵌修改版 Sunshine/Moonlight 二进制文件。用户端需通过本产品提供的引导流程，从官方 Release 渠道自行下载或由安装向导拉取官方原版安装包。
3. **仅允许进程级外部通信**：本产品与 Sunshine/Moonlight 的全部交互，必须限定在以下松耦合边界内：
   * 读写官方公开配置文件（如 `~/.config/sunshine/sunshine.conf`、`apps.json`）。
   * 调用官方 Web/REST 管理接口或挂载官方提供的 `Prep Commands`（前置/后置钩子脚本）。
   * 通过操作系统标准窗口 API 检测 `Moonlight.exe` 进程状态与前台焦点。
4. **第三方依赖协议白名单**：本产品自身引入的所有开源库必须为 **MIT / Apache-2.0 / BSD-2-Clause / BSD-3-Clause / ISC / Zlib / BSL-1.0（Boost）** 协议，禁止引入 GPL / AGPL / LGPL（静态链接）依赖（例如：Windows 端禁止使用 GPL/LGPL 开源版 Qt，改用原生 Win32 + WebView2）。
5. **macOS 分发合规**：因虚拟屏模块需调用 CoreGraphics 私有 API（`CGVirtualDisplay`），Mac 端不走 Mac App Store，采用**官网 DMG 分发 + Apple Developer ID 签名与公证（Notarization）**模式。

---

## 3. 痛点拆解与核心功能矩阵

| 痛点领域 | 原版痛点描述 | SunDeck 解决方案 | 优先级 |
| :--- | :--- | :--- | :--- |
| **无头 Mac 虚拟屏与黑边** | Mac mini 不接显示器无法正常串流或分辨率发糊；手机、平板、笔记本比例各不相同导致严重黑边 | **动态 HiDPI 虚拟屏引擎**：挂钩 Sunshine `Prep Commands`，连接瞬间读取客户端宽高/帧率，动态创建匹配比例的 Retina HiDPI 虚拟屏并设为主屏；断开自动销毁，附带崩溃恢复兜底 | **P0 (MVP)** |
| **Win → Mac 键位割裂** | 按 `Win` 键弹本地开始菜单；`Ctrl+C/V` 肌肉记忆失效；`Win/Alt` 物理位置与 Mac 键盘相反 | **焦点感知全局键盘钩子**：仅在 `Moonlight.exe` 处于前台焦点时接管键盘，拦截系统热键防穿透；内置 UU 远程默认映射、物理键位对齐、以及一键切换“办公模式（`Ctrl+C/V/X/Z/A/S/F` 重写为 `Cmd+...`）” | **P0 (MVP)** |
| **无剪贴板与文件传输** | Sunshine/Moonlight 为游戏设计，无法跨设备复制粘贴文本/图片，也无法传文件 | **独立高速同步通道**：复用已打通的 Tailscale / IPv6 / 局域网，在 Win 与 Mac 伴侣间建立加密 WebSocket + HTTP 通道，支持文本/图片双向无感剪贴板同步，以及快捷键/拖拽文件直传 | **P1 (MVP)** |
| **极客配置门槛高** | 装 Tailscale、查公网 IPv6、改 Sunshine 配置文件、开启 YUV 4:4:4、配对 PIN 码步骤极度劝退 | **可视化一键配置向导**：自动检测本机公网 IPv6 连通性、Tailscale 在线状态、Sunshine 安装与权限状态（录屏/辅助功能）；一键写入“办公文字锐利预设（4:4:4 + 高码率 + 自动钩子注入）” | **P1 (MVP)** |
| **Mac 休眠断连** | Mac mini 长时间无物理键鼠输入自动休眠，导致外出无法远程连入 | **会话级电源接管**：远程连接期间通过 macOS IOKit 阻止系统与显示器休眠；支持空闲防睡眠开关 | **P1 (MVP)** |
| **多端剪贴板/文件与移动端增强** | iOS/鸿蒙端缺少伴侣进程，无法直接使用跨端剪贴板 | Mac 伴侣内置轻量 Web 控制台（PWA），iOS/鸿蒙浏览器打开 Tailscale/IPv6 地址即可读写剪贴板、上传下载文件、一键切换虚拟屏预设 | **P2 (V1.1)** |

---

## 4. 商业化路径与变现设计

### 4.1 免费/付费功能分层（Freemium + 买断制）

| 功能模块 | Free（引流基础版） | Pro（买断制：建议 ¥48~¥68 / $9.9） |
| :--- | :--- | :--- |
| 网络环境体检（IPv6 / Tailscale / Sunshine 状态检测） | 支持 | 支持 |
| 一键写入 Sunshine 办公优化配置 | 支持 | 支持 |
| 固定单分辨率基础虚拟屏（如 1080p） | 支持 | 支持 |
| **动态自适应 HiDPI 虚拟屏（按设备自动无黑边 + 多设备预设）** | 不支持 | **支持** |
| **Win-to-Mac 全局键盘钩子 + 办公模式快捷键重写** | 基础键位 | **完整办公模式 + 自定义键位方案** |
| **双向文字/图片剪贴板 + 局域网/IPv6 极速传文件** | 仅纯文本 | **图片 + 大文件拖拽传输** |
| **离线设备授权数量** | 1 台 Mac + 1 台 Win | 1 台 Mac + 无限控制端 |

### 4.2 商业演进路线

1. **阶段一（零服务器成本，现金流验证）**：纯客户端工具买断制。采用 **Ed25519 离线签名 License Key**（类似 Raycast/BetterDisplay 早期模式），无需维护复杂后端与中继带宽，几乎 100% 毛利。
2. **阶段二（增值 SaaS 订阅）**：针对公司内网屏蔽 Tailscale 或宽带无公网 IPv6 的用户，提供**自建 Headscale/DERP 私有中继加速节点**按月/按年订阅服务，形成持续性 MRR（月度经常性收入）。

---

## 5. 系统总体技术架构

### 5.1 架构拓扑图

```text
+--------------------------------------------------+           +------------------------------------------------------+
|                Windows 控制端                     |           |                  macOS 被控端 (Mac mini)              |
|                                                  |           |                                                      |
|  +--------------------+   +-------------------+  |  UDP视频流 |  +--------------------+    +----------------------+  |
|  |  Moonlight (官方)   | <=======================|===========>|  |  Sunshine (官方)    |    |  SunDeck Mac App     |  |
|  |  (渲染/键鼠直发)     |   | SunDeck Win App   |  |  (已有生态)|  |  (采屏/硬编/注入)   |    |  (Swift 原生常驻进程)  |  |
|  +--------------------+   | (C++20 + Win32    |  |           |  +---------+----------+    +----------+-----------+  |
|            ^              |  + WebView2)      |  |           |            | Prep Commands            ^              |
|            | 焦点检测 &    | - WH_KEYBOARD_LL  |  |           |            | (env: W/H/FPS)           | Unix Socket  |
|            | 按键改写注入  | - 剪贴板监听       |  |           |            v                          | (IPC)        |
|            +--------------+ - 文件拖放上传     |  |           |  +--------------------+              |              |
|                           +---------+---------+  |           |  | sundeck-cli (轻量)  +--------------+              |
|                                     |            |           |  +--------------------+                              |
+-------------------------------------|------------+           |                         | 内部核心引擎:               |
                                      |                        |                         | - CGVirtualDisplay (常驻句柄)|
                    WSS / HTTPS (TLS + Token)                  |                         | - IOKit 防休眠断言          |
                    走 Tailscale / IPv6 / LAN                  |                         | - NSPasteboard 同步服务     |
                                      +========================|========================>+ - 内置 HTTP 文件/PWA 服务    |
                                                               +------------------------------------------------------+
```

### 5.2 技术选型清单（明确无歧义，供 Code Agent 直接落地）

| 子系统 | 选定技术栈 | 选型理由 |
| :--- | :--- | :--- |
| **Mac 端伴侣 (`apps/mac-companion`)** | **Swift 5.10+ / SwiftUI + Objective-C Bridging** | 必须直接调用 `CoreGraphics` 私有 API、`IOKit`、`NSPasteboard`；菜单栏常驻内存占用极低（<30MB） |
| **Mac 端 CLI 桥接 (`apps/mac-cli`)** | **Swift（极简可执行文件）** | 供 Sunshine `Prep Commands` 调用，毫秒级发送 Unix Domain Socket 指令后立刻退出，避免阻塞 Sunshine 启动流 |
| **Windows 端伴侣 (`apps/win-companion`)** | **C++20 + CMake + MSVC + 原生 Win32 API + WebView2**（前端 UI：React 19 + TypeScript + Tailwind CSS v4） | 原生 C++ 调用 `WH_KEYBOARD_LL` / `SendInput` 零开销、无 GC 停顿、极低延迟；系统托盘由 Win32 原生承载，配置页与悬浮窗由系统自带 Edge WebView2 渲染（零体积膨胀、100% 商业友好协议） |
| **Windows 端 C++ 核心依赖（vcpkg 管理）** | **Boost.Beast**（按需仅引 `boost-beast` + `openssl`，BSL-1.0 / Apache-2.0）、**nlohmann/json**（MIT）、**libsodium**（ISC，Ed25519 验签与 SHA-256）、**spdlog**（MIT）、**webview2**（BSD-3-Clause，动态 `WebView2Loader.dll` 随安装包分发）+ **wil**（MIT）、**Catch2 v3**（BSL-1.0，单元测试） | 全部为商业友好协议，支持双栈 IPv6 与 TLS 证书指纹校验，生态成熟，AI 编写与排错极友好 |
| **跨端通信协议 (`packages/protocol-schemas`)** | **WebSocket (JSON) + HTTP/1.1 Multipart** | 零外部中间件依赖，天然支持 IPv6 (`[::]:port`) 与 Tailscale (`100.x.y.z:port`)，同时便于未来移动端浏览器直接接入 |
| **授权验证模块** | **Ed25519 非对称离线签名**（`SUNDECK1.<payload_b64>.<sig_b64>`，买断制 `expires_at: null`） | 客户端内置公钥，Mac 端激活下发与 Win 端 `libsodium` 独立离线验签并用，无服务器依赖 |

---

## 6. 核心模块详细技术规格（Code Agent 实现指南）

### 6.1 模块 A：Mac 端动态虚拟屏引擎与 Sunshine 联动（核心难点）

> **关键架构约束（防踩坑）**：macOS 的 `CGVirtualDisplay` 实例生命周期与创建它的进程强绑定——进程退出，虚拟屏立刻销毁。因此 **绝不能** 在 `sundeck-cli` 里直接创建虚拟屏，必须由常驻的 `SunDeck Mac App` 持有 `CGVirtualDisplay` 对象引用，`sundeck-cli` 仅通过本地 Unix Socket 通知主程序执行建屏/毁屏。

#### 1. Objective-C 私有 API 桥接声明
在 `apps/mac-companion/Bridge/CGVirtualDisplayPrivate.h` 中声明以下私有类：
* `CGVirtualDisplayDescriptor`（设置 `name`, `maxPixelsWide`, `maxPixelsHigh`, `sizeInMillimeters`, `vendorID`, `productID`, `serialNum`, `terminationHandler`）
* `CGVirtualDisplayMode`（设置 `width`, `height`, `refreshRate`）
* `CGVirtualDisplaySettings`（设置 `hiDPI = 1`, `modes` 数组）
* `CGVirtualDisplay`（`initWithDescriptor:`, `applySettings:`, 只读属性 `displayID`）

#### 2. HiDPI 分辨率自适应算法
当客户端通过 Sunshine 连接时，Sunshine 注入以下环境变量：
* `SUNSHINE_CLIENT_WIDTH`（如 `2560`）
* `SUNSHINE_CLIENT_HEIGHT`（如 `1600`）
* `SUNSHINE_CLIENT_FPS`（如 `60`）

虚拟屏引擎按以下策略生成模式列表（按长边 `L = max(W, H)` 计算，同时完整兼容横屏、竖屏与小宽度设备）：
1. **逻辑分辨率计算**（保持客户端原始宽高比 `(W, H)` 无黑边）：
   * `L >= 2560`（含 4K 显示器与 iPhone/鸿蒙高分竖屏如 `1179x2556`）：默认启用 `2x` HiDPI，生成逻辑分辨率 `(W/2, H/2)` 与原生分辨率 `(W, H)` 两个 Mode，`hiDPI = 1`；同时支持显式/高 PPI 移动端的 `3x` HiDPI 档位（`scale_mode: "hidpi_3x"`，逻辑分辨率 `(W/3, H/3)`）。
   * `1920 <= L < 2560`：提供 `1.5x / 1.25x` HiDPI 缩放档位（通过设置 `maxPixelsWide = W * 2`、`maxPixelsHigh = H * 2` 暴露中间 HiDPI 档位）与原生 `1x`。
   * `L < 1920`（小尺寸平板/掌机等）：默认采用原生 `1x` 分辨率 `(W, H)`，保持画面清晰无黑边。
2. **主屏切换与多物理屏恢复**：创建虚拟屏获取 `CGDirectDisplayID` 后，**先记录当前主屏 UUID（`CGDisplayCreateUUIDFromDisplayID`）及在线物理屏拓扑快照**，再通过 `CGBeginDisplayConfiguration` → `CGConfigureDisplayOrigin(config, virtualDisplayID, 0, 0)` 将虚拟屏设为坐标原点主屏，确保 Sunshine 默认捕获该屏幕。`session stop` 或守护机制销毁虚拟屏时，自动恢复原物理主屏与排列状态。
3. **防黑屏守护机制**：
   * 定时轮询本机 **Sunshine Web/REST API**（`https://127.0.0.1:47990`，用户在向导/设置中配置本地 Sunshine 凭据并存入 macOS Keychain；若未配置凭据则降级仅检测 `sunshine` 进程存活并提示补配）以判断活跃推流状态。若连续超过 30 秒无活跃推流且未收到 `undo` 指令，自动销毁虚拟屏并恢复原主屏。
   * 主程序响应 `SIGTERM`/`SIGINT` 优雅释放虚拟屏，确保无残留状态。
   * 连接建立时调用 `IOPMAssertionCreateWithName` 创建 `kIOPMAssertionTypePreventUserIdleSystemSleep` 与 `kIOPMAssertionTypePreventUserIdleDisplaySleep` 断言；断开时立即 `IOPMAssertionRelease`。

#### 3. Sunshine `Prep Commands` 与 IPC 协议
SunDeck 一键配置向导自动向 Sunshine 配置写入全局前置/后置命令：
* **Do Command**：`/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start`
* **Undo Command**：`/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop`

`sundeck-cli` 读取 Sunshine 环境变量后，向用户专属 Unix Domain Socket **`~/Library/Application Support/SunDeck/sundeck.sock`**（父目录权限 `0700`，Socket 文件权限 `0600`）发送 NDJSON 请求并等待最多 3 秒返回。

* **失败降级策略（Fail-open）**：在 Sunshine `Prep Commands` 常规调用下，若 `SunDeck Mac App` 未启动、Socket 超时（3 秒）或虚拟屏创建失败，`sundeck-cli` 将告警日志写入 `~/Library/Logs/SunDeck/` 后**默认以退出码 `0` 退出**，允许 Sunshine 正常降级串流（有物理屏走物理屏，无物理屏则使用 Sunshine 默认输出，避免阻断远程连接）。同时提供 `--strict` 标志供自动化测试与验收脚本使用（失败时返回非 0 退出码）。

```json
// Request (session start)
{
  "action": "session_start",
  "client_width": 2560,
  "client_height": 1600,
  "client_fps": 60,
  "hdr": false,
  "app_name": "Desktop"
}

// Response
{
  "ok": true,
  "display_id": 4,
  "applied_logical_width": 1280,
  "applied_logical_height": 800,
  "hidpi": true
}
```

---

### 6.2 模块 B：Windows 端焦点感知全局键盘钩子（C++20 / Win32 键位引擎）

#### 1. 核心架构与线程要求（C++20 / Win32 实现约束）
* **专用高优先级钩子线程**：在独立 `std::thread` 中调用 `SetWindowsHookExW(WH_KEYBOARD_LL, ...)` 并运行标准 Win32 消息循环（`GetMessageW` / `DispatchMessageW`），退出时通过 `PostThreadMessageW(threadId, WM_QUIT, 0, 0)` 优雅卸载 `UnhookWindowsHookEx`。回调函数必须极快返回（微秒级），严禁在回调内做任何 I/O 或日志落盘（日志走异步队列），防止触发 Windows 300ms 超时卸载机制。
* **防无限递归标记**：所有由本程序通过 `SendInput` 合成注入的键盘事件，必须在 `INPUT.ki.dwExtraInfo` 中写入固定魔数（`constexpr ULONG_PTR kSunDeckExtraInfo = 0x53554E44;`）。钩子回调入口处检测到 `pKb->dwExtraInfo == kSunDeckExtraInfo` 时，立刻 `return CallNextHookEx(nullptr, nCode, wParam, lParam);` 放行。
* **焦点检测优化**：使用 `SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, ...)` 监听系统前台窗口切换，结合 `GetWindowThreadProcessId` + `QueryFullProcessImageNameW` 判断前台进程是否为 `Moonlight.exe`，将结果写入 `std::atomic<bool> isMoonlightFocused`（`memory_order_relaxed`）。
* **Moonlight 输入捕获兼容性（当前真机阻断）**：捕获开启时，SunDeck 的低级钩子与 Raw Input 均无法取得物理 Ctrl 按下；捕获关闭时虽能检测，但输出的 Win 组合键会被本地 Shell 抢占。窗口消息混合投递也未能形成可靠的远端 Command 组合。当前实现尚未通过 M2 真机 DoD，需要重新评估输入集成方案，详见 `docs/MILESTONE_2_PLAN.md` §4.2。
* **防卡键兜底（Critical）**：当 `isMoonlightFocused` 从 `true` 变为 `false`（切出窗口、Alt+Tab、锁屏）时，立即遍历本地维护的 `std::array<bool, 256> injectedKeys` 状态表，对所有仍处于按下状态的虚拟键批量构造释放事件，通过 `KeyInjector` 投递（普通键 `SendInput(KEYEVENTF_KEYUP)`，修饰键 `PostMessage(WM_KEYUP)`），杜绝修饰键卡死。

#### 2. 键位映射规则与模式设计
支持热切换以下三种映射模式（快捷键如 `Right Ctrl + Right Shift + M` 切换并弹出轻提示）：

| 模式名称 | 映射逻辑 | 适用场景 |
| :--- | :--- | :--- |
| **模式 1：UU 办公模式（默认推荐，对齐 UU 远程默认设置）** | 1) 拦截 `LWin` 不触发开始菜单，透传给 Moonlight 作为 macOS `⌘ Command`；2) 拦截 `LAlt` 作为 `⌥ Option`，`LCtrl` 作为 `⌃ Control`；3) **组合键重写**：当按下 `LCtrl` + `{C, V, X, Z, A, S, F, W, T, R, N, P}` 时，动态临时抬起远程 `LCtrl`，注入 `LWin + 目标键`；`LCtrl + Y`（Windows 重做）重写为 `LWin + LShift + Z`；开启系统键拦截时 `LAlt + Tab` 重写为 `LWin + Tab`（Mac 切换应用），而 `LCtrl + Tab` 保留原生 `⌃ Control + Tab`（用于浏览器/IDE 切标签页）；4) `VK_DELETE` 与 `VK_BACK` 保持各自标准透传，终端按 `Ctrl+C` 场景提供一键暂停办公模式或通过 `RCtrl+C` 保留原生 `Control+C` | 日常文档、浏览器、IDE 办公 |
| **模式 2：Mac 物理键位对齐模式** | 交换 `LAlt` 与 `LWin`：`LAlt` → `⌘ Command`（紧邻空格键），`LWin` → `⌥ Option`；不重写 `Ctrl` 组合键 | 熟悉 Mac 键盘物理手感的重度 Mac/终端开发者 |
| **模式 3：直通模式（Bypass）** | 关闭一切拦截与改写，完全交给 Moonlight 原生处理 | 玩游戏或排查按键冲突 |

#### 3. 规则配置 Schema（`keymap_profiles.json`）

```json
{
  "active_profile": "uu_office",
  "profiles": [
    {
      "id": "uu_office",
      "mode": "uu_office",
      "name": "UU 办公习惯模式",
      "intercept_system_keys": true,
      "single_key_map": {
        "VK_LWIN": "VK_LWIN",
        "VK_LMENU": "VK_LMENU",
        "VK_LCONTROL": "VK_LCONTROL",
        "VK_DELETE": "VK_DELETE",
        "VK_BACK": "VK_BACK"
      },
      "combo_rewrites": [
        {
          "trigger_modifiers": ["VK_LCONTROL"],
          "trigger_keys": ["C", "V", "X", "Z", "A", "S", "F", "W", "T", "R", "N", "P"],
          "output_modifiers": ["VK_LWIN"]
        },
        {
          "trigger_modifiers": ["VK_LCONTROL"],
          "trigger_keys": ["Y"],
          "output_modifiers": ["VK_LWIN", "VK_LSHIFT"],
          "output_key": "Z"
        },
        {
          "trigger_modifiers": ["VK_LMENU"],
          "trigger_keys": ["Tab"],
          "output_modifiers": ["VK_LWIN"],
          "output_key": "Tab"
        }
      ]
    }
  ]
}
```

---

### 6.3 模块 C：跨设备加密同步协议（双向剪贴板 + 文件传输）

Mac 端伴侣默认监听双栈端口（`[::]:47999`，同时接受 IPv4/Tailscale 与 IPv6 连接）。

#### 1. 安全配对与鉴权（携带指纹配对串 + 静默 TOFU + 严格 Pinning）
* **首次配对**：Mac 端生成 6 位随机 PIN 码（有效期 5 分钟）、自签名 TLS 证书指纹（`cert_sha256`）及一键配对串/二维码（`sundeck://pair?host=<ip>&port=47999&pin=<6位>&fp=<64位小写Hex>`）。
  * 使用一键配对串或扫码时，Windows 端在发起 `POST /api/v1/pair` 前即预检对端证书指纹是否与 `fp` 一致。
  * 手动输入 IP（Tailscale IP 或 IPv6）与 6 位 PIN 码时，首次配对请求通过静默 TOFU 捕获并绑定服务端证书指纹。
  * 配对成功换取长期 `Bearer Token`（256-bit 随机串），Windows 端使用 DPAPI 持久化保存 `Token` 与 `cert_sha256`；若 Mac 端已激活授权，配对响应同时下发已签名 License 原件。
* **后续通信**：所有 WebSocket 与 HTTP 请求均须携带 `Authorization: Bearer <token>`，强制 TLS 1.2+ 加密并**严格校验已绑定的 `cert_sha256`（Certificate Pinning）**，不匹配即中止连接，防止中间人攻击。

#### 2. 双向剪贴板同步（WebSocket: `wss://<host>:47999/api/v1/ws`）
* **强制双层防死循环机制**：
  * Mac 端每 300ms 轮询 `NSPasteboard.general.changeCount`；Windows 端在隐藏消息窗口中注册 `AddClipboardFormatListener` 接收 `WM_CLIPBOARDUPDATE` 事件。
  * **第 1 层（规范化内容哈希）**：写入系统剪贴板前，计算内容的 `SHA-256`（文本统一 `\r\n`→`\n`）存入 `lastReceivedHash`；本地监听触发时，若新内容哈希等于 `lastReceivedHash`，则忽略不上报。
  * **第 2 层（系统写回序列号抑制）**：写入后分别记录 Mac `NSPasteboard.general.changeCount` 与 Windows `GetClipboardSequenceNumber()`（配合写回锁标记），直接丢弃由本进程写回触发的变更事件，彻底消除 Windows DIB ↔ macOS PNG 重编码导致的哈希漂移循环；多端转发时服务端同时排除 `origin_device_id`。
* **消息体定义**（图片统一走 HTTP Blob 引用，不再走 WebSocket 内联 Base64）：

```json
// 文本剪贴板同步
{
  "type": "clipboard_sync",
  "id": "uuid-v4",
  "mime": "text/plain",
  "sha256": "e3b0c442...",
  "payload_utf8": "需要同步的文本内容",
  "timestamp": 1732500000
}

// 图片剪贴板同步（限制单张 <= 10 MiB，统一先 POST /api/v1/blobs 上传再发引用 URL）
{
  "type": "clipboard_sync",
  "id": "uuid-v4",
  "mime": "image/png",
  "sha256": "9f86d081...",
  "file_url": "/api/v1/blobs/9f86d081...",
  "size_bytes": 420150,
  "timestamp": 1732500005
}
```

#### 3. 极速文件传输（HTTP Multipart）
* **上传接口**：`POST /api/v1/files/upload`（流式写入临时文件，默认单文件上限 **4 GiB / `4294967296` 字节**，带 **URL Percent-Encoded UTF-8** 的 `X-File-Name` 与 `X-File-SHA256` 校验头）。
* **落盘策略**：默认保存到 Mac 端 `~/Downloads/SunDeckInbox/`，同名文件采用**自动编号不覆盖**（如 `report (1).pdf`）并通过临时文件 + SHA-256 校验 + 原子 `rename(2)` 提交；保存完毕后在 Mac 端可选触发系统通知或自动在 Finder 中高亮该文件。
* **Windows 端交互**：支持将文件拖拽到 SunDeck 悬浮小窗/托盘图标，或在资源管理器选中文件后按自定义全局快捷键一键发送至 Mac。

---

### 6.4 模块 D：小白一键配置向导与网络体检

Mac 端与 Windows 端启动后均提供**四步式 Onboarding 检查清单**，将配置失败率降到最低：

1. **环境检测**：
   * Mac 端检查：是否安装 Sunshine、是否授予“屏幕录制”与“辅助功能”权限（提供一键跳转 `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`）。
   * 网络检测：读取本机网卡，自动识别是否具备**公网单播 IPv6 地址**（排除 `fe80::` 链路本地与 `fc00::/7` 内网地址）以及 **Tailscale 虚拟网卡 (`100.64.0.0/10`)**，一键复制可用连接地址或生成配对二维码。
2. **一键写入办公预设**：
   * 备份原有 `sunshine.conf` 为 `sunshine.conf.bak`。
   * 自动注入推荐参数：启用硬件编码（VideoToolbox）、开启 `YUV 4:4:4` 支持、绑定 `sundeck-cli` 到全局 `Prep Commands`，并引导重启 Sunshine 生效。

---

### 6.5 模块 E：Ed25519 离线授权与跨端分发规格

* **单行文本 Key 格式**：`SUNDECK1.<payload_b64>.<sig_b64>`
  * `payload_b64`：UTF-8 JSON 授权载荷（遵循 `packages/protocol-schemas/license.schema.json`）的无填充 URL-safe Base64 编码；买断制永久授权 `expires_at` 固定为 `null`。
  * `sig_b64`：使用授权私钥对 ASCII 字符串 `"SUNDECK1." + payload_b64` 计算 Ed25519 签名所得 64 字节原始签名的无填充 URL-safe Base64 编码（固定 86 字符）。
* **跨端激活与离线校验**：
  * **Mac 端主激活与下发**：Mac 端导入 Key 并验签持久化后，在 `POST /api/v1/pair` 与 `GET /api/v1/status` 响应的 `license_key` 字段下发已签名 License 原件。
  * **Windows 端独立验签与本地缓存**：Windows 端内置同一 Ed25519 公钥，收到下发原件后通过 `libsodium`（`crypto_sign_verify_detached`）独立验签，通过后加密缓存至本地（即使处于完全离线/未连 Mac 状态，仍可本地解锁 Pro 完整办公键位模式）。
  * **Win 端手动导入入口**：Windows 设置页保留手动粘贴 `SUNDECK1.<payload_b64>.<sig_b64>` 的入口，复用同一套 `libsodium` 离线验签与持久化逻辑。

---

## 7. MVP 分阶段迭代规划与验收标准（DoD）

建议 Code Agent 严格按照以下 4 个里程碑分步开发与自测，禁止一次性跨模块堆砌代码：

### Milestone 1：Mac 端虚拟屏引擎 + CLI 联动（核心验证）
* **交付物**：`apps/mac-companion`（最小菜单栏 App）+ `apps/mac-cli`。
* **验收标准（DoD）**：
  1. 运行 `sundeck-cli session start`（传入 `SUNSHINE_CLIENT_WIDTH=2560 SUNSHINE_CLIENT_HEIGHT=1600 SUNSHINE_CLIENT_FPS=60`），在 macOS“系统设置 -> 显示器”中可见新增一块名为 `SunDeck Virtual Display` 的 HiDPI 虚拟屏且为主屏。
  2. 运行 `sundeck-cli session stop`，虚拟屏 1 秒内 cleanly 销毁。
  3. 强制 `kill -9` 杀掉 Mac Companion 进程，虚拟屏自动消失，物理显示器（若有）无黑屏异常。
  4. 挂入真机 Sunshine `Prep Commands` 后，使用 Windows / iOS / 鸿蒙任一设备连接 Moonlight，均可全屏无黑边显示。

### Milestone 2：Windows 端键位映射引擎（高频痛点闭环）
* **交付物**：`apps/win-companion`（C++20 系统托盘 + WebView2 设置页 + 键盘钩子核心）。
* **验收标准（DoD）**：
  1. 当焦点在记事本/桌面时，按 `Win` 键正常弹出开始菜单，`Ctrl+C/V` 正常工作，钩子零干扰。
  2. 切换焦点至 `Moonlight.exe` 后，按 `LWin` 不弹出 Windows 开始菜单，Mac 端正常触发 `Command`（如 `Win+Space` 呼出 Mac 聚焦搜索）。
  3. 开启“UU 办公模式”后，在 Moonlight 窗口内按 `Ctrl+C` / `Ctrl+V` / `Ctrl+Z`，Mac 端准确执行复制、粘贴、撤销。
  4. 持续按住 `Ctrl` 同时用鼠标点击任务栏切出 Moonlight，无卡键现象。

### Milestone 3：双向剪贴板 + 文件直传 + 安全配对
* **交付物**：Mac 同步服务端 + Win 同步客户端 + TLS/Token 配对流程。
* **验收标准（DoD）**：
  1. 通过 Tailscale IP 或公网 IPv6 完成 6 位 PIN 码配对。
  2. Windows 复制一段中文文本或截图，1 秒内在 Mac 端按 `Cmd+V` 可直接粘贴；反之亦然，且无无限循环触发日志。
  3. 从 Windows 拖拽一个 50MB 的文件到 SunDeck 窗口，成功传输至 Mac `~/Downloads/SunDeckInbox/` 且 SHA-256 校验一致。

### Milestone 4：配置向导、防休眠与商业化底座
* **交付物**：Mac/Win Onboarding 体检界面、IOKit 防休眠断言、Ed25519 离线授权验证接口。
* **验收标准（DoD）**：
  1. 全新 Mac mini 环境下，向导能准确识别缺失权限、IPv6/Tailscale 状态，并一键无损写入 Sunshine `Prep Commands`。
  2. 远程会话期间执行 `pmset -g assertions`，能明确看到 SunDeck 持有的防休眠断言；断开后断言消失。
  3. 离线 License 校验模块通过单元测试（有效 Key 解锁 Pro、过期/篡改 Key 降级 Free）。

---

## 8. 推荐仓库目录规范与 Code Agent 开发守则

### 8.1 Monorepo 目录结构

```text
sundeck/
├── docs/
│   ├── SunDeck_PRD.md              # 本文档
│   └── PROTOCOL.md                 # WebSocket & HTTP 接口详细规范
├── packages/
│   └── protocol-schemas/           # 跨端共享的 JSON Schema (IPC, Clipboard, Keymap, License)
├── apps/
│   ├── mac-companion/              # Swift / SwiftUI (Xcode Project / SwiftPM)
│   │   ├── Bridge/                 # CGVirtualDisplayPrivate.h + Bridging Header
│   │   ├── Core/
│   │   │   ├── VirtualDisplay/     # 虚拟屏生命周期与 HiDPI 计算
│   │   │   ├── IPC/                # Unix Domain Socket Server
│   │   │   ├── Power/              # IOKit 防休眠管理
│   │   │   ├── Sunshine/           # sunshine.conf 解析、备份与写入
│   │   │   ├── SyncServer/         # WebSocket 剪贴板 + HTTP 文件上传服务
│   │   │   └── License/            # Ed25519 离线授权验证、持久化与接口下发
│   │   └── UI/                     # MenuBarExtra + Onboarding 向导视图
│   ├── mac-cli/                    # 极简 Swift CLI (sundeck-cli)，仅负责发 IPC
│   └── win-companion/              # C++20 + CMake + vcpkg + Win32 + WebView2
│       ├── CMakeLists.txt
│       ├── vcpkg.json              # 依赖清单（boost-beast, openssl, nlohmann-json, libsodium, spdlog, webview2, wil, catch2）
│       ├── src/
│       │   ├── main.cpp            # WinMain + 系统托盘 + 隐藏消息窗口
│       │   ├── hook/               # Win32 WH_KEYBOARD_LL + SetWinEventHook (独立 std::thread)
│       │   ├── keymap/             # 键位状态机与办公模式组合键重写引擎
│       │   ├── clipboard/          # Win32 WM_CLIPBOARDUPDATE 监听与读写
│       │   ├── sync/               # TLS WebSocket/HTTP 客户端与配对管理
│       │   ├── license/            # libsodium Ed25519 离线授权校验
│       │   └── ui/                 # WebView2 宿主窗口与 JS/C++ Bridge
│       ├── tests/                  # Catch2 (v3) 键位状态机与协议单元测试
│       └── frontend/               # React + TypeScript + Tailwind CSS v4 配置与悬浮窗 UI
└── scripts/
    ├── build-mac.sh                # 打包 .app / 签名 / 公证脚本
    └── build-win.ps1               # CMake Release 构建 + Inno Setup / MSIX 打包脚本
```

### 8.2 给 Code Agent 的执行铁律
1. **严格隔离 GPL**：任何时候不得下载、引用或复制 Sunshine/Moonlight 源码到本仓库中；Windows 端禁止引入 GPL/LGPL 开源版 Qt。
2. **配置修改必备份**：Mac 端修改任何 Sunshine 配置文件前，必须先执行原子备份（`sunshine.conf.bak`），并使用临时文件 + `rename` 原子替换，防止配置损坏导致用户失联。
3. **日志可观测性**：Mac 与 Win 两端均需将结构化日志输出到本地文件（`~/Library/Logs/SunDeck/` 与 `%LOCALAPPDATA%\SunDeck\logs\`），并脱敏处理 Token 与剪贴板敏感正文，便于远程排错。
4. **单步验证原则**：每完成一个 Milestone，必须提供对应的本地模拟测试脚本或单元测试（如在无真机 Sunshine 时，直接通过命令行环境变量调用 `sundeck-cli --strict` 完成端到端验证；Windows 端用 Catch2 v3 验证键位状态机与离线授权逻辑）。
