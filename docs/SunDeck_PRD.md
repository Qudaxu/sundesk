# SunDeck V1 产品需求与工程约束

本版依据 [#11 第三次存档](baseline/archive/issue-11-r3.txt)、[术语表](../GLOSSARY.md)及 [ADR-0001](adr/0001-host-anchored-licensing-and-controller-owned-session-ui.md)。[设计规范](V1_UX_AND_DESIGN_SPEC.md)规定各屏动作，[协议](PROTOCOL.md)及对应代际 Schema 规定线上消息。旧版里程碑、路线图和交接记录仅用于历史追溯。未验证的平台组合见[实测矩阵](baseline/stream-matrix.md)。

## 产品与范围

受控基座管理 Mac 的准入、引擎、共享范围与买断授权。免费控制伴侣负责进入工作画面、调整当前会话和双向传文件。每项设置只有一个写入方，两端都能说明结果、原因和下一步。首次连接按手边设备分流，日常一键返回，出错能就地恢复。本机收回始终保留配对，明确区分数据已停止与画面已结束。

[故事 1–34 与验收条件](baseline/archive/issue-11-r3.txt)涵盖首次使用、回连、隐私、升级和恢复。V1 仅支持指定目录内普通文件。目录递归、拖放、外接卷、断点续传、并发、多端新客户端均留待后续。发售签名、支付和最终放行另行验收。

## 开源合规边界与法律红线（Code Agent 强制约束）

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

## 商业、会话与文件边界

**B1 · 到期管理和远程激活。** 受控基座首次启动起完整试用 7 天，首屏说明截止日期。Mac 是唯一 Ed25519 验签、持久化及权益判定方。所有本地与远程入口执行相同能力检查。将管理通道生命周期与商业引擎分开。

| 状态 | 管理、视频与文件行为 |
|---|---|
| 试用有效或 Host Pro | 展示剩余天数或永久状态，按授权开放动态 HiDPI、办公键位、指针与电源增强、剪贴板和文件。配对不隐含文件或当前会话权限 |
| 跨过到期时刻 | 保护已有工作画面及必要支撑，不强拆显示。已接纳且开始的单文件可完成。准备、排队、待确认任务停止，拒绝新文件操作、增强设置和剪贴板收发。主动收回、撤权、目录收窄优先 |
| 到期冷启动 | 受控基座可达时保留认证、状态、远程激活、撤销、诊断、配置及显示恢复。新会话不提供付费增强，保留官方原有连接途径，明确无头环境可能没有画面 |
| 远端状态未知 | 提供检查连接和重查，不能推断已到期或解锁。禁止以缓存绕过基座判定 |

- 配对、查询、WSS 初始及变更快照统一使用 license_tier、trial_days_remaining、capabilities 与试用期限，绝不向外下发原始码。已认证的配对控制伴侣通过 POST /api/v1/license/activate 透传，显示并锁定目标 Mac。验签、有效期与等级检查、原子落盘完成后才广播 remote_state_sync 的 license_changed 并重查。重复请求幂等，失联先重查；无效码返回 422 LICENSE_KEY_INVALID，拒绝降级，存储失败单独提示，保留既有授权。
- Windows 新装无本地验签、存码与移除槽位。旧下发缓存确认新快照后清理，唯一手工码或来源不明时由用户指定目标，成功回读前保留可恢复副本。升级失败、切机或回退均不得丢码。同步调整构建公钥检查。

**B2 · 会话归属与隐私。** Mac 维护画面、数据连接、正在访问文件、剪贴板、权益和结束原因，区分 server_id、client_id、Sunshine UUID 与单次会话身份。设备名只用于展示。启动意图、真实串流和已配对连接可可靠关联后，至多一个控制伴侣能写入当前会话或双向收发文本、图片。未知、待命、仅文件、直连及重连未确认时均不接管。不可凭最近上线或同名推断。

- 写入白名单仅 keymap_mode、keymap_paused、display_scale_mode。缩放与模式按 server_id 记忆，暂停不跨会话，切换设备不串用。结束后清理会话偏好，下一次直连按权益恢复默认会话基线，可用时为 auto 与 uu_office。Mac 只响应远程来源热键。
- 托盘与会话页共用本机剪贴板开关。切回 Windows 可保持同步，暂停、断流、撤权立即停发停收，恢复不补发。保留三层防循环，排除配对链接及激活码，不广播给其它设备。单独结束视频可保留仍获准的文件任务。撤销特定身份不波及同名设备。

**B3 · 指定目录与 4 GiB。** 默认 custom_folder，未选择前没有远端文件访问，旧配对不得自动扩权。每次浏览、预检、读写及提交均校验身份、权益或在传许可、授权根及系统权限。拒绝路径逃逸、逐级符号链接和敏感目录，包括 SunDeck 数据、钥匙串、SSH、GnuPG、AWS。收窄、撤销或本机收回即时取消受影响的流，清理临时文件与过期视图。路径拒绝、系统权限和权益不足分别返回 403 FS_PATH_FORBIDDEN、FS_TCC_PERMISSION_REQUIRED、LICENSE_PRO_REQUIRED，界面提供返回共享根、在 Mac 修复或激活。

- 新版 /api/v1/fs 接口使用 roots、list、mkdir、stat-batch、upload、download。双向上限取双方协商较小值，最高含 4,294,967,296 字节。超限项可列出并解释禁传。首发采用简单串行文件队列，浏览请求独立。无递归 tree 依赖。
- 二进制有界流式读写。上传允许准备阶段，边写边校验 SHA-256。下载不预扫整文件，校验长度与源身份、大小和修改时间，处理 Windows 非法与保留名。预检空间及冲突，目标同目录临时写入，提交前复核并原子提交，保留两者不得覆盖并发创建的文件。跳过有独立回执。异常、取消、源变化、断网和磁盘满不提交半文件，重试从头开始。
- T14 一次切换四入口，移除 Mac 边条及快捷发送、Windows 盲发热键与拖放监听、旧抽屉、收件箱界面和旧文件消息及接口。保留用户已有文件与剪贴板 Blob，不同时公开两套读写路径。

**B4 · 混版升级。** 在严格解析前探测协议代际和能力，覆盖旧端不认识探测、首次配对、已配对重连和任一端先升级或回退。必要时由新版一端提示应更新的设备，保留凭据、旧码及文件，不强制重配、不恢复原始码下发。T03 固化探测方式、正反样例、错误与兼容矩阵，T04 双端验证。

**B5 · 可靠收回与显示恢复。** T02 只使用允许的官方管理接口、Prep Commands 和系统只读观察，按版本验证关联、结束和保留配对。关闭应用、数据掉线、虚拟屏消失均不能单独证明视频已结束。只在确认结束后报告成功。

- 本机主动收回先停止相关文件与剪贴板，明确保留长期配对，不锁屏。确认后通知 session_terminated_by_host，控制伴侣抑制自动重连，仅收起关联控制坞及可安全关闭的对应画面，回主控台中性提示。结果未知时明确“数据已停止，画面待确认”，给出复核和手动结束入口。无实证时缩减动作与承诺。通知丢失可重查，旧会话迟到事件无效。
- 只有开启自动锁屏且最后一路视频确认正常结束才锁一次。重连、重复 Undo、不明结束、本机收回均不锁。幂等释放合成按键和会话电源断言，按有屏、无头和待机策略恢复显示。丢失 Undo、进程异常及看门狗恢复均有验证。不得影响本机物理键盘或无关窗口。

## 平台实现

- 受控基座使用 Swift、SwiftUI、AppKit 与 Objective-C 桥接。虚拟显示的所有者是常驻进程。配置写入前先原子备份 sunshine.conf.bak，再同目录临时写入及 rename。复原前向用户展示后续修改。引擎使用会话电源断言，空闲保活单独管理。
- 控制伴侣使用 C++20、CMake、vcpkg、MSVC、Win32、Edge WebView2、React、TypeScript 和 Tailwind CSS v4。焦点只读，禁止注入、子类化 Moonlight 窗口或安装键盘钩子。使用 DPAPI 保护配对凭据。
- 双端强制 TLS 指纹校验，协议见 [PROTOCOL.md](PROTOCOL.md)。文字与图片的防循环使用规范化哈希、系统写入序列和来源身份三层过滤。Windows 使用 AddClipboardFormatListener。配对链接和激活码不得同步。
- 结构化日志写入 Mac 的 `~/Library/Logs/SunDeck/` 和 Windows 的 `%LOCALAPPDATA%\SunDeck\logs\`。Windows 异步写盘。凭据、配对 PIN、激活码及剪贴板内容均需脱敏。

### Mac 端动态虚拟屏引擎与 Sunshine 联动（核心难点）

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

### 键位映射与远程光标防消失守护（方案 B2：Mac 端原生 `CGEventTap` 引擎）

> **架构定型说明**：Windows 端真机实测表明（详见 `docs/MILESTONE_2_PLAN.md` §4.2 及 `docs/MILESTONE_2_INPUT_RESEARCH.md`），Moonlight 开启“捕获系统快捷键”时会在 `WH_KEYBOARD_LL` 链头消费修饰键，关闭捕获时则被本地 Windows Shell 抢占。为保留 Moonlight 原生键盘体验与商业化稳定性，Milestone 2 正式定型为 **方案 B2**：Windows 侧直接开启 Moonlight 原生“捕获系统快捷键”直传原始按键；`SunDeck Mac Companion` 在 macOS 事件层通过 `CGEventTap` 精确识别并重写来自 Sunshine 的输入事件，并同步治理 Sunshine 控 macOS 的原生光标消失痛点。

#### 1. Mac 端核心架构与安全边界（Swift / CoreGraphics / AppKit）
* **独立高优先级事件线程**：`MacInputInterceptor` 在专用 `.userInteractive` 线程运行 `CFRunLoop`，挂载 `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, ...)`（需要 macOS“辅助功能”权限）。
* **严格事件来源隔离（零本机键盘干扰）**：通过 `CGEventField.eventSourceUnixProcessID` + `proc_name()` 识别事件来源，**仅拦截由 `Sunshine` 进程注入的键鼠事件**；Mac 本机物理键盘（`pid == 0`）与非 Sunshine 进程事件 100% 原样放行。
* **防无限递归标记**：所有由 SunDeck 合成发出的 `CGEvent` 均在 `eventSourceUserData` 写入固定魔数 `0x53554E44`（ASCII `"SUND"`），回调入口首行检测到该标记即直接放行。
* **左右修饰键保留与严格集合匹配**：实测确认 Sunshine 注入事件完整保留 `LCtrl(0x3B)` / `RCtrl(0x3E)` 与 `devLCtrl` / `devRCtrl` 标志位。状态机仅在活跃修饰键严格为 `{LCtrl}` 或 `{LCtrl, Shift}` 时触发办公重写；一旦叠加 `Command` 或 `Option`（如 `Ctrl+Cmd+F`、`Ctrl+Option+*`）或按下 `RCtrl`，立刻原样放行，杜绝误伤 macOS 系统及第三方快捷键。
* **前台应用感知（终端类 App 自动直通）**：缓存 `NSWorkspace.didActivateApplicationNotification` 前台应用 `bundleIdentifier`，在 `Terminal`、`iTerm2`、`Warp`、`Ghostty`、`Alacritty`、`WezTerm`、`Kitty`、`Hyper` 等终端中默认自动直通 `LCtrl+*`（保留 `SIGINT` 等原生控制键），同时仍允许 `LAlt+Tab` 切应用与全局热切换。
* **断连/停用/超时防卡键兜底**：在切换模式、一键暂停、`CGEventTap` 超时禁用（`tapDisabledByTimeout`）或虚拟屏会话结束（`sessionStop`）时，立即调用 `releaseAllSyntheticKeys()` 批量释放全部合成修饰键与目标键。
* **远程光标防消失守护（Cursor Visibility Guard）**：针对 macOS AppKit 在中文输入法选词（1–9）与 `Delete`/`Backspace` 时调用 `setHiddenUntilMouseMoves` 导致 Sunshine 移动鼠标无法恢复光标的系统痛点，在非按键按下态检测到 `CGCursorIsVisible() == false` 且收到 Sunshine `mouseMoved` 时，异步派发 **E2 主策略**（动态读取 `com.apple.dock` 方位，瞬触 Dock 边缘约 15ms 后归位至最新指针位置，唤醒原生满帧光标）；若 E2 后仍不可见（如全屏场景），自动切换 **E3 无焦点点击穿透浮层** 兜底并在打字或系统恢复时立刻隐藏。

#### 2. 键位映射规则与模式设计
直连时支持通过远程快捷键（`Ctrl + Alt + K` 循环切换、`Ctrl + Alt + P` 一键暂停/恢复——避开 Moonlight 保留的 `Ctrl + Alt + Shift` 前缀；同时保留全尺寸键盘 `RCtrl + RShift + M / P` 兼容别名）热切换以下三种映射模式：

| 模式名称 | 映射逻辑 | 适用场景 |
| :--- | :--- | :--- |
| **模式 1：UU 办公习惯模式（默认推荐，对齐 UU 远程默认设置）** | 1) Moonlight 开启捕获直传 `LWin` 作为 `⌘ Command`、`LAlt` 作为 `⌥ Option`、`LCtrl` 作为 `⌃ Control`；2) **12 组办公快捷键重写**：`LCtrl` + `{C, V, X, Z, A, S, F, W, T, R, N, P}`（支持同时按住 `Shift` 透传）动态临时抬起 `LCtrl` 并注入 `LCmd + 目标键`（支持乱序松键与连发去重）；3) `LCtrl + Y`（Windows 重做）重写为 `LCmd + LShift + Z`；4) `LAlt + Tab` 锁存重写为 `LCmd + Tab` 连续切换应用（去重 Windows `LAlt` 重复 `flagsChanged`），而 `LCtrl + Tab` 保留原生 `⌃ Control + Tab`；5) 终端类 App 默认自动直通，`RCtrl + C` 保留原生 `Control + C` | 日常文档、浏览器、IDE 办公 |
| **模式 2：Mac 物理键位对齐模式** | 交换 `LAlt` (`0x3A`) 与 `LCmd` (`0x37`)：`LAlt` → `⌘ Command`（紧邻空格键），`LWin` → `⌥ Option`；不重写 `LCtrl` 组合键 | 熟悉 Mac 键盘物理手感的重度 Mac/终端开发者 |
| **模式 3：直通模式（Bypass）** | 关闭全部映射，完全保留 Moonlight 原生键位直达 macOS（仅保留热切换与暂停快捷键） | 玩游戏或排查按键冲突 |


本机偏好仅持久化终端、指针及本机设置。控制伴侣按 server_id 记忆缩放和键位，暂停只对本次会话有效。仅有启动意图、配对、焦点或最近在线记录时不得接管。

## 验证

只测用户可观察的行为、线上的消息、文件结果和系统副作用，不绑定私有实现或视图结构。采用两处自动化边界和独立真机验收。协议样例是这两端共享的输入。

1. **Mac CLI 与真实 TLS/WSS SyncServer**。沿用 Swift 的 SyncServerIntegrationTests、RemoteControlAndScaleTests，在隔离目录以实际监听器、受控时间、显示驱动替身和 CLI 客户端参数验证。覆盖横竖屏、B2、首次配对与重连、两个控制伴侣、直连、跨日和第八天冷启动、验签与落盘失败、混版、撤权、路径与所有文件响应、断流乱序及锁屏次数。验证合法与非法消息及授权载荷符合相应代际 Draft 2020-12 Schema。
2. **Windows 控制伴侣与原生窗口桥接**。沿用 Catch2 v3 的 SyncClientServiceTests、SyncHttpClientTests、FloatingDockLayoutTests 及前端 Node 状态测试。使用回环 TLS 对端验证指纹、协议、迁移、多 Mac、剪贴板防循环和防泄露、队列、隐藏与焦点请求、日志脱敏。双向验证零字节、4 GiB、上限加一、长中文名、重名并发、异型冲突、源目标变化、空间不足、撤权与中断清理。大文件实际字节另用真机验证。
3. **同一对候选包真机验收**。Mac 有屏与无头、Windows A/B 与真实 WebView2、iPad 和宣称支持的直连组合。覆盖首次工作、次日回连、同名撤权、LAN → 热点实测中继 → LAN、路由与 packetsize 恢复、双屏 125% / 150% / 200% DPI、Alt+Tab 和输入焦点、HUD、图片与文件实传、混版升级与回退、远程激活、断流与物理显示恢复。记录系统、上游版本、构建、预期、实际、脱敏证据及恢复结果。原型、模拟或历史通过记录不能代替真机证据。
