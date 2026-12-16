# Moonlight iOS 开源许可证、App Store 合规性与 iPad 控 Mac 办公操控调研报告

> **关联议题**：[`05-moonlight-ios-license-and-office-input-research.md`](../issues/05-moonlight-ios-license-and-office-input-research.md)  
> **合规声明**：本调研严格遵循 `AGENTS.md` 法律红线，全程仅检索公开一手许可证元数据、官方文档、Wiki、Issue/PR 摘要与政策文本，未克隆、下载或引入任何 GPL 源码。

---

## 一、执行结论（Executive Summary）

1. **许可证与 App Store 分发红线**：
   - `moonlight-stream/moonlight-ios` 与 `moonlight-stream/moonlight-common-c` 均采用强传染性 **GNU GPLv3**（`moonlight-common-c` 头文件显式声明 `GPL-3.0-or-later`；`moonlight-ios` 根目录 `LICENSE.txt` 为标准 GPLv3 文本，GitHub SPDX 标记为 `GPL-3.0`），**两者均不存在任何 Apple App Store 分发例外条款（App Store Exception），亦无商业双重许可或链接例外**。
   - **“自研 UI + 链接 `moonlight-common-c`”同样触发 GPLv3 传染**：由于 `moonlight-common-c` 为 GPLv3 而非 LGPL，任何在进程内静态或动态链接该库的 iOS 客户端整体均构成 GPLv3 衍生/覆盖作品（Covered Work）。
   - **第三方开源衍生版上架 App Store 面临双重阻塞**：① **GPLv3 第 6 条（Installation Information）与第 10 条（禁止附加限制）同 Apple FairPlay DRM 及 App Store 服务条款存在经典法律冲突**——官方版由核心版权人（Diego Waxemberg、Cameron Gutman 等）自行上架，不会起诉自身；但第三方分支无法取得上游十余年数十位无 CLA 贡献者的一致例外授权，任一上游著作权人均可向 Apple 发起 GPL 违约下架通知（已有 GNU Go、VLC for iOS 先例）；② **Apple 审核指南 4.3（重复/套壳应用 Spam）拦截**——社区增强分支 `Moonlight-ZWM` 曾因与官方版相似被 App Store 下架，被迫彻底改名重做 UI 为 `VoidLink` 且全程保持 GPLv3 开源。
2. **原版 Moonlight iPadOS 控 Mac 的真实能力与核心断层**：
   - **外接妙控键盘 / 蓝牙键鼠场景体验较好（80 分）**：iPadOS 14+ 原生支持指针捕获（`GCMouse` / Pointer Lock）、平滑双指滚动及物理修饰键直传（`Cmd → VK_LWIN → macOS Command`，v9.0.2 起支持 `Globe → Esc`）；主要硬伤是 **iPadOS 系统级强行吞掉 `Cmd+Tab`、`Cmd+Space`、`Cmd+H` 等全局快捷键**，以及无剪贴板/文件互传。
   - **纯触屏 / 轻办公场景体验割裂（40 分）**：① 触控板模式（Trackpad）与直接触屏模式（Touchscreen）**只能在进流前的主界面 `Settings` 切换，流内无悬浮切换开关**；② 软键盘需**三指轻点**盲呼，虽内置含 `Win(Cmd)/Esc/Tab/Ctrl/Alt/Shift/Del` 图标的顶栏（`inputAccessoryView`），但**零视觉引导、占屏近半、Windows 图标语义错位、组合键需多次锁定/解锁修饰键**；③ 退出串流需**从屏幕最左边缘右滑**，极易与 iPadOS 多任务手势或左侧边缘拖拽冲突，而从底部上滑回桌面会直接令 UDP 流挂起断连；④ 官方 macOS 版 Sunshine 不支持原生多点触控透传（`LiSendTouchEvent`）与 Apple Pencil 压感/倾角注入（`LiSendPenEvent`）。
3. **外部非 GPL 伴侣（Slide Over / Stage Manager / Web PWA + Mac `SyncServer`）的能力边界**：
   - **可干净闭源解决**：双向文本/图片剪贴板（滑出获焦或快捷指令触发）、拖拽/分享面板文件双向传输、不断流动态切换 Mac 虚拟屏 HiDPI 缩放档位与 B2 键位模式、**单点触控办公宏面板（通过 `SyncServer` 让 Mac 端直接合成 `CGEvent` 注入 `Cmd+C/V/Z`、`Cmd+Space`、`Cmd+Tab`、桌面切换、一键锁屏）**。
   - **受 iPadOS 沙盒限制无法解决**：无法在 Moonlight 全屏独占画面上绘制跨应用悬浮球/透明 HUD、无法后台静默轮询 iPad 剪贴板、无法拦截物理键盘阻止 iPadOS 吞掉 `Cmd+Tab`/`Cmd+Space`、无法改造 Moonlight 内部触控/捏合手势与 Apple Pencil 压感，也无法阻止 Moonlight 退后台断流。

---

## 二、开源许可证与 Apple App Store 合规性核查

### 2.1 `moonlight-ios` 与 `moonlight-common-c` 精确许可证对比

| 维度 | `moonlight-stream/moonlight-ios` | `moonlight-stream/moonlight-common-c` | 一手依据与合规判定 |
| :--- | :--- | :--- | :--- |
| **根目录许可证文件** | `LICENSE.txt`（标准 GNU GPL v3 全文，Version 3, 29 June 2007）[S1] | `LICENSE.txt`（标准 GNU GPL v3 全文）[S2] | 均为强传染性 Copyleft 协议，非 MIT/BSD/LGPL |
| **精确版本条款（`only` vs `or-later`）** | GitHub SPDX 识别为 `GPL-3.0`；部分带头注释源码沿用标准 `"either version 3 of the License, or (at your option) any later version"`，无头注释文件受根目录 GPLv3 约束 [S1] | 核心源码与 `src/Limelight.h` 显式声明 `"either version 3 of the License, or (at your option) any later version"`（SPDX: **`GPL-3.0-or-later`**）[S2] | 无论按 `GPL-3.0-only` 或 `GPL-3.0-or-later` 解释，在 GPLv3 框架下传染性与 DRM 条款完全一致 |
| **App Store 例外条款（App Store Exception）** | **无**（`LICENSE.txt` 与 `README.md` 均无任何附加豁免声明）[S1] | **无** [S2] | 未像部分 GPL iOS 项目那样签署全体著作权人 App Store 豁免附加条款 |
| **商业双重许可 / 链接例外** | **无** | **无**（非 LGPL，无 Classpath/Linking Exception）[S2] | 自研闭源或宽松协议 UI 只要静态/动态链接 `moonlight-common-c`，整包必须按 GPLv3 开源 |
| **著作权归属结构** | 多贡献者共同持有（Diego Waxemberg、Cameron Gutman `cgutman`、Aaron Neyer、Andrew Hennessy 及社区数十名 PR 贡献者，**无 CLA 版权转让协议**）[S1][S3] | Cameron Gutman 及多平台社区贡献者共同持有（**无 CLA**）[S2] | 任何单一维护者均无权单方面向第三方授予闭源许可或补签历史代码的 App Store 豁免 |

### 2.2 独立仓库开源分支上架 App Store / TestFlight 的三大现实阻塞

即便采用“在完全独立的 GitHub 仓库完全开源代码（遵循 GPLv3）”的方式基于 `moonlight-ios` 开发“办公增强版客户端”，尝试上架 Apple App Store（或外部公开 TestFlight）仍存在以下法律与审核阻塞：

1. **GPLv3 第 6 条 & 第 10 条与 Apple FairPlay DRM 的结构性冲突**：
   - Apple 对所有通过 App Store 分发的二进制包强制施加 **FairPlay DRM 加密与苹果专属签名**，并通过《Apple 媒体服务条款》限制用户重分发及绕过 DRM [S4][S5]。
   - **GPLv3 第 6 条（Conveying Non-Source Forms / Installation Information）**规定：向消费级终端设备（*User Product*，含 iPhone/iPad）分发目标代码时，分发者必须一并提供足以让接收者在该设备上**安装并运行修改后目标代码的全部签名密钥与授权信息（Installation Information）** [S6]。由于开发者无法交出 Apple 的 FairPlay 生产环境签名私钥，普通用户也无法在未越狱设备上无限制替换运行修改后的 App Store 包（免费个人签名受 7 天过期与设备/数量限制），且 **GPLv3 第 10 条**严禁对受让人行使本协议权利施加任何“进一步限制（further restrictions）” [S6]，自由软件基金会（FSF）明确认定：**未经全体著作权人附加例外许可，在 Apple App Store 分发纯 GPLv3 软件构成 GPL 违约** [S4][S5]。
   - **官方版为何能上架而第三方分支高危**：版权法下**唯有著作权人具备起诉/投诉侵权的适格主体资格（Standing）**。官方 *Moonlight Game Streaming* 由项目联合创始人 Diego Waxemberg 发布 [S3]，核心作者一致认可故不会自我维权；而第三方分支（尤其带有商业产品品牌关联或导流意图时）一旦引起上游任一历史贡献者不满，该单一贡献者即可效仿 2010 年 **VLC for iOS 核心贡献者 Rémi Denis-Courmont 投诉 Apple** 或 FSF 投诉 **GNU Go** 的先例，要求 Apple 法务直接下架应用 [S4][S5]（VLC 被迫下架后耗时数年逐一联系全部历史贡献者重签为 MPLv2/LGPL 才得以重返 App Store [S4]）。
2. **Apple App Store 审核指南 4.3（Spam / 重复应用）高压拦截**：
   - Apple 对开源项目的衍生客户端审核极严（Guideline 4.3(a)/(b) 禁止提交与现有上架应用功能/UI 高度重合的分支）。
   - **真实先例**：社区著名的多点触控/Apple Pencil 增强分支 **Moonlight-ZWM** 曾以 GPL 开源形式上架 App Store，随后**被 Apple 以与原版 Moonlight 过于相似为由下架**；作者不得不彻底重构品牌与界面、更名为 **VoidLink**（`The-Fried-Fish/VoidLink-previously-moonlight-zwm`）才重新过审，且全程必须维持 100% GPLv3 开源，无法包含任何闭源商业鉴权逻辑 [S7]。
3. **商业品牌隔离风险**：
   - SunDeck 本体为闭源商业套件（`AGENTS.md`）。若由同一商业主体维护或推广基于 GPLv3 的衍生客户端，极易在用户认知、内购/Pro 联动校验与代码边界上引发 GPL 合规争议与上游社区反感。

---

## 三、原版 Moonlight iPadOS 控 Mac 操控机制与办公痛点拆解

### 3.1 触控模式、外接键鼠（妙控键盘）与 Apple Pencil 支持现状

根据 Moonlight 官方文档《Setup Guide》[S8]、`moonlight-ios` 输入模块（`StreamView.m`、`KeyboardSupport.m`、`SettingsViewController.m`）[S1]、App Store 版本记录 [S3] 及 `LizardByte/Sunshine` macOS 输入后端实现 [S9]，原版能力矩阵如下：

| 输入维度 | 原版 Moonlight iPadOS 现有机制 | 连接 macOS（官方 Sunshine）时的办公表现与短板 |
| :--- | :--- | :--- |
| **触控板模式（Trackpad Mode）** | 屏幕模拟相对位移触控板（`LiSendMouseMoveEvent`）：单指滑动移光标、单指轻点左键、**一指按住+另一指轻点=右键**、单指长按约 0.5s 后拖动=拖拽、**双指上下滑动=滚轮** [S8] | 光标定位精准、双指滚动可用；但大跨度移动光标需反复搓屏幕，单指长按拖拽有半秒延迟且易误触 |
| **直接触屏模式（Touchscreen Mode）** | 点击位置直接映射为桌面绝对坐标并左键点击（`LiSendMousePositionEvent`）：单指点击=移至该处并左键、**单指长按=右键**、单指拖动=框选/拖拽；**双指捏合=本地画面缩放（Zoom）、双指拖动=本地放大画布平移（Pan）** [S8] | 点按按钮直观；但**双指滑动在直接触屏模式下被用于平移放大画面而非滚轮滚动**（导致网页/长文档无法双指滚屏！），且手指遮挡高精度小图标 |
| **触控模式切换方式** | 仅能在未串流时的 **Moonlight 主界面 `Settings → Touch Mode`** 中修改 [S1][S8] | **流内无快捷切换入口**：在“精准点小按钮 / 双指滚长文档（需 Trackpad）”与“大画面直点 / 放大局部看小字（需 Touchscreen）”间切换必须退流重连 |
| **原生多点触控透传** | 协议层虽定义 `LiSendTouchEvent`，但官方 `moonlight-ios` 主线以鼠标模拟为主，且 macOS 无通用虚拟多点触控屏公开注入 API，官方 Sunshine macOS 端不支持多指触屏原生注入 [S9] | 无法将 iPad 屏幕当作 macOS 原生多点触控屏（如直接在画面上捏合触发 macOS Safari 原生网页缩放） |
| **妙控键盘 / 蓝牙键鼠（iPadOS 14+）** | 基于 `GCMouse` / UIKit Pointer Lock 完整捕获物理指针，支持左右中键与高分辨率平滑双指滚动（v9.0.2 优化滚动顺滑度）[S3][S8]；`KeyboardSupport.m` 将物理 `Command` 映射为 `MODIFIER_META` (`VK_LWIN` `0x5B`)、`Option` → `VK_LMENU` (`0xA4`)、`Control` → `VK_LCONTROL` (`0xA2`)，v9.0.2 新增 **`Globe(🌐)` 键映射为 `Esc`** [S1][S3] | Sunshine 在 macOS 上将 `VK_LWIN` 还原为 `Command`，故妙控键盘物理 `Cmd+C/V/Z/A/S` 天然契合 Mac！<br>**两大陷阱**：<br>1. **iPadOS 系统强行拦截全局快捷键**（Issue #649）：`Cmd+Tab`（切 iPad 应用）、`Cmd+Space`（弹 iPad 搜索）、`Cmd+H`（退回 iPad 桌面并导致断流！）无法传给 Mac [S10]；<br>2. **与 SunDeck B2 `mac_physical` 模式的键位互换冲突**（见 §3.3） |
| **Apple Pencil 支持** | v9.0.1 修复了 Apple Pencil 点击被忽略的问题 [S3]，按当前触控模式作为高精度点击/拖拽指针输入 | **无压感 / 倾角 / 悬停透传**：官方 Sunshine 的数位笔事件（`LiSendPenEvent`）仅在 Windows/Linux 虚拟 HID 后端完整落地，macOS 官方 Sunshine 未原生注入 `NSEvent` 压感平板事件 [S9] |

### 3.2 软键盘呼出、特殊组合键与退出串流手势（为何纯触屏办公难发现、难顺手）

1. **呼出屏幕软键盘手势**：
   - **原生操作**：在串流画面任意位置使用**三指同时轻点（3-finger tap）** [S8]。
   - **内置扩展栏真相**：官方 `moonlight-ios` 在 `Limelight/Input/StreamView.m` 中通过 `keyInputField.inputAccessoryView` 挂载了一条黑色 `UIToolbar`，内置了基于图标的特殊键按钮：**`Win` 图标（`0x5B`，可锁定 Toggle，对应 Mac `Command`）、`Esc`（`0x1B`）、`Tab`（`0x09`）、`Shift`（`0xA0`，可锁定）、`Ctrl`（`0xA2`，可锁定）、`Alt`（`0xA4`，可锁定）、`Del`（`0x2E`）**（社区 PR #600 曾提议追加 `F1–F12` 与方向键）[S1]。
   - **纯触屏办公用户的四大挫败点**：
     1. **完全零视觉引导（Zero Affordance）**：全屏画面没有任何悬浮键盘按钮或首次引导提示，未读过英文 GitHub Wiki 的用户几乎不可能猜到“三指轻点”；且 iPadOS 系统自带“三指轻点弹出系统复制/撤销编辑条”手势，极易产生手势冲突。
     2. **半屏遮挡**：iPad 软键盘连同顶栏弹起后会遮挡 40%~50% 的 Mac 桌面可视区域，导致看不清底部编辑器、终端输入行或弹窗按钮。
     3. **Windows 图标语义错位与繁琐操作链**：顶栏将 `Command` 显示为 **Windows 徽标**，Mac 用户直觉上找不到 `⌘`；且发送一次 `Cmd+C` 需要：`三指轻点弹键盘 → 点亮 Win 图标锁定 → 点字母 c → 再次点击 Win 图标解除锁定（忘记解锁会导致后续点击全部变成 Cmd+Click！）→ 收起键盘`，高频复制粘贴体验极重。
     4. **缺少高频桌面导航键**：主线顶栏无一键 `Cmd+Space`（切换输入法/Spotlight）、无方向键/翻页键、无 Mission Control / 桌面切换键。

2. **退出串流回到 Moonlight 主界面手势**：
   - **原生操作**：**从屏幕最左侧边缘向内滑动（Swipe from the left edge of the screen）**，弹出断开确认框后返回 Moonlight 主机/应用列表 [S8]。
   - **易错与断流痛点**：
     1. 同样**没有任何可见返回/关闭按钮**。
     2. 用户凭 iOS 直觉**从底部横条（Home Indicator）上滑**时，会将整个 Moonlight 推入 iPadOS 后台挂起——由于 iOS 后台冻结活跃 UDP 套接字，这会导致串流异常中断而非优雅返回应用列表，且重回前台往往需要重新握手连接 [S1]。
     3. 在直接触屏模式下操作紧贴 Mac 左边缘的 UI（如左侧 Dock、VS Code 侧边栏拖拽）或在 Stage Manager 窗口模式下拖拽边缘时，左边缘右滑极易误触断流弹窗或与系统窗口手势打架。

### 3.3 与 SunDeck Mac Host 现有 B2 键位引擎（`MacKeymapEngine`）的联动发现

核查本仓库 [`MacKeymapEngine.swift`](../../../apps/mac-companion/Core/Input/MacKeymapEngine.swift) 可得两项对 iPad 妙控键盘用户极具价值的一手架构结论：

1. **意外红利：`uu_office` 模式天然帮 iPad 妙控键盘绕过 `Cmd+Tab` 被吞痛点**：
   - 在 iPad 妙控键盘上直接按 `Cmd+Tab` 会被 iPadOS 系统拦截切换 iPad 应用；但按 **`Option+Tab`** 不会被 iPadOS 拦截，经 Sunshine 注入 Mac 后为 `LOption + Tab`，而 SunDeck Mac 端 `uu_office` 模式（`MacKeymapEngine.swift` 第 700–740 行）会将其自动改写为**保持态 `Cmd+Tab`（Mac 应用切换器）**，同时妙控键盘原本的物理 `Cmd+C/V/Z` 在 `uu_office` 下仍原样放行！
2. **模式避坑：iPad 妙控键盘切忌停留在 `mac_physical` 模式**：
   - `mac_physical` 模式专为 Windows 物理键盘（左下角 `[Ctrl][Win][Alt]`）设计，会将 `LOption ↔ LCommand` 互换（第 606–624 行）；而 Apple 妙控键盘物理布局本身就是标准 Mac 配列 `[Ctrl][Option][Cmd]`，若 Mac 端停留在 `mac_physical`，会导致妙控键盘上的 `Option` 与 `Command` 反装。因此 iPad 接入时，Mac 端应处于 **`uu_office`**（兼顾 `Option+Tab → Cmd+Tab`）或 **`bypass`**（纯原生直通）。

---

## 四、外部非 GPL 伴侣（iPadOS 多任务 + Mac `SyncServer`）解空间边界

在不触碰 Moonlight 任何 GPL 代码的前提下，通过 **Mac 端 `SyncServer`（内置轻量 Web 控制台 PWA，或上架 App Store 的 100% 自研闭源原生轻量伴侣 `SunDeck Pad Companion`）**，配合 iPadOS 原生 **Slide Over（侧拉浮窗）**、**Stage Manager（台前调度）** 及 **iOS 快捷指令（Shortcuts）**，其能力边界严格划分如下：

### 4.1 外部伴侣「可以彻底解决」的办公痛点

| 痛点场景 | 外部非 GPL 伴侣 + Mac `SyncServer` 落地机制 | 协议与架构复用度 |
| :--- | :--- | :--- |
| **1. 无黑边 Retina 清晰视野与实时字号缩放** | 连接瞬间由 Sunshine `Prep Commands` 读取 iPad 物理分辨率（如 `2732×2048` / `2388×1668`）自动建 `2x` HiDPI 虚拟屏；伴侣侧通过 `remote_control_request` 实时切换 `hidpi_2x` / `hidpi_1_5x` / `native_1x`，**无需断开 Moonlight** | **100% 已就绪**（[`PROTOCOL.md` §7](../../../docs/PROTOCOL.md) `display_scale_mode`） |
| **2. 双向文本 / 图片剪贴板互传** | 用户从屏幕右侧滑出 Slide Over 伴侣小窗（或在 Stage Manager 并排点击，或呼叫 Siri/辅助触控运行「同步剪贴板」快捷指令），伴侣在前台获焦瞬间读写 `UIPasteboard`（原生 App 使用 iOS 16+ `UIPasteControl` 免弹窗授权，PWA 使用 Web Clipboard API 按钮触发），经 WSS `/api/v1/ws` 与 `/api/v1/clipboard/blob` 同步至 Mac `NSPasteboard` | **服务端 100% 已就绪**（[`PROTOCOL.md` §5](../../../docs/PROTOCOL.md)） |
| **3. iPad ↔ Mac 双向大文件拖拽与分享直传** | Slide Over 小窗直接支持从 iPad「文件 / 相册」分屏拖拽文件进入，或注册系统 Share Extension（在任意 iPad App 点“分享 → 发送到 Mac”），走 `POST /api/v1/files/upload`；Mac 发往 iPad 走 `file_offer` + `GET /api/v1/files/download/<transfer_id>` 一键保存 | **服务端 100% 已就绪**（[`PROTOCOL.md` §6, §8](../../../docs/PROTOCOL.md)） |
| **4. 触屏快捷组合键面板 & 绕过 iPadOS 吞键（Deck Pad）** | 在 `SyncServer` 新增受 Bearer Token 鉴权的轻量快捷动作帧（如 `remote_action_request`），由 `SunDeck Mac App` 直接在 macOS 会话合成带 `0x53554E44` 标记的 `CGEvent`：Slide Over 小窗提供**单点即发**的 `⌘C`、`⌘V`、`⌘Z`、`⌘Space（切输入法/Spotlight）`、`⌘Tab（切应用）`、`Ctrl+←/→（切桌面）`、`Esc`，彻底免去三指弹半屏软键盘与 Windows 图标困扰 | **极小增量**（复用现有 TLS+Token WS 通道与 `MacInputInterceptor` 合成事件标记） |
| **5. 键位模式对齐与一键锁屏/安全断连** | 伴侣小窗一键将 Mac `keymap_mode` 切为 `uu_office` 或 `bypass`（避免 `mac_physical` 反转妙控键盘）；离开工位前一键触发 Mac 锁屏（`Ctrl+Cmd+Q`）或优雅释放虚拟屏会话 | **高度复用**（`keymap_mode` 已就绪；锁屏仅需 1 个远程动作枚举） |

### 4.2 受限于 iPadOS 沙盒「无法从外部解决」的硬边界

以下体验缺口属于 iPadOS 操作系统级进程隔离限制，**只要不修改串流客户端进程本身，任何外部 App 或 PWA 均不可能突破**：

1. **无法在 Moonlight 全屏独占画面上绘制跨应用悬浮球或透明快捷栏**：
   - iPadOS 无全局悬浮窗权限（无 `SYSTEM_ALERT_WINDOW`）。当 Moonlight 处于 100% 全屏且收起 Slide Over 时，外部伴侣无法在画面角落保留半透明“键盘/返回/模式切换”悬浮球（注：iOS 画中画 `PiP` 仅限视频帧展示，不支持自定义按钮矩阵）。用户需通过右侧边缘左滑呼出 Slide Over 浮窗，或在 Stage Manager 中并排摆放。
2. **无法像 Windows 伴侣一样全后台静默监听同步 iPad 剪贴板**：
   - iPadOS 14+ 严格限制后台进程读取 `UIPasteboard` 且前后台切换不提供后台剪贴板监听钩子；因此剪贴板同步必须包含一次显式交互（滑出 Slide Over 获焦/点击粘贴按钮，或触发 iOS 快捷指令），无法做到 100% 零感知后台自动搬运。
3. **无法阻止物理妙控键盘上的 `Cmd+Tab` / `Cmd+Space` / `Cmd+H` 被 iPadOS 系统优先抢占**：
   - 物理按键在到达前台 App 前即被 iPadOS SpringBoard 消费。外部伴侣只能通过“侧拉面板按钮远程触发”或“利用 `Option+Tab` 由 Mac B2 改写为 `Cmd+Tab`”提供替代路径，无法改写物理 `Cmd+Tab` 本身的行为。
4. **无法改善 Moonlight 画面内的单/双指触控映射、流内切换触控模式或补齐 Apple Pencil 压感**：
   - 外部伴侣拿不到用户在 Moonlight 视图内的触摸坐标与 Pencil `UITouch.force/altitudeAngle`，无法替原版客户端实现“双指在直接触屏模式下滚轮而非平移画布”、“流内一键切换触控板/触屏模式”或“Apple Pencil 压感绘图”。
5. **无法阻止用户误退桌面导致 Moonlight 后台断流**：
   - 若用户未采用 Slide Over / Stage Manager 同屏，而是切出 Moonlight 打开其他全屏应用，iPadOS 仍会挂起 Moonlight 的 UDP 接收线程导致串流断开。

---

## 五、对 SunDeck 产品路线的决策建议

1. **严守 `AGENTS.md` 合规铁律，坚决不碰 `moonlight-ios` / `moonlight-common-c` 分支或链接**：
   - 放弃任何“Fork `moonlight-ios` 上架 App Store”或“自研壳链接 `moonlight-common-c`”的路线——既规避 GPLv3 + FairPlay DRM 侵权投诉与 Apple 4.3 下架风险，也保持 SunDeck 100% 闭源商业资产纯洁性。
2. **V1 / V1.1 优先落地「Mac 内置轻量 Web 控制台（PWA）+ iOS 快捷指令模板」，低成本吃下 80% 移动办公刚需**：
   - 移动端无需过审 App Store，直接通过 Tailscale / 局域网在 iPad Safari Slide Over 侧拉小窗打开 Mac `SyncServer` 托管的响应式 Web Deck，即可立刻提供：**剪贴板读写、文件上传下载、HiDPI 缩放切换、键位模式切换，以及单点办公快捷键面板（`⌘C/V/Z`、`⌘Space`、`⌘Tab`、一键锁屏）**。
   - 若自签名证书在 Safari PWA / WebSocket 下存在首次信任门槛，可通过配置页提供一键下载描述文件（CA Root Profile）或后续迭代原生纯自研闭源 `SunDeck Pad`（纯 HTTPS/WSS 客户端，100% MIT/Apache 依赖，实现 `cert_sha256` 指纹 Pinning、Slide Over 快捷坞、Share Extension 与 `UIPasteControl`）。

---

## 六、一手参考来源索引（Primary Sources）

- **[S1]** `moonlight-stream/moonlight-ios` 官方仓库（`LICENSE.txt` GPLv3 全文、`README.md`、`Limelight/Input/StreamView.m` 软键盘 `inputAccessoryView` 顶栏键位实现、`Limelight/Input/KeyboardSupport.m` 修饰键映射、`Limelight/ViewControllers/SettingsViewController.m` 触控模式设置、PR #600）：https://github.com/moonlight-stream/moonlight-ios
- **[S2]** `moonlight-stream/moonlight-common-c` 官方仓库（`LICENSE.txt` 及 `src/Limelight.h` 中 `GPL-3.0-or-later` 版权头声明、`LiSendTouchEvent` / `LiSendPenEvent` 定义）：https://github.com/moonlight-stream/moonlight-common-c
- **[S3]** Apple App Store 官方上架页 *Moonlight Game Streaming*（开发者 Diego Waxemberg，版本历史 v9.0.1 修复 Apple Pencil 输入忽略、v9.0.2 新增 Globe 键映射 Esc 与高分滚动优化）：https://apps.apple.com/us/app/moonlight-game-streaming/id1000551566
- **[S4]** Free Software Foundation (FSF) 官方声明，*More about the App Store GPL Enforcement* & *Board member Brett Smith responds to questions about VLC's GPL compliance on Apple's App Store*（详述 Apple FairPlay DRM 与 App Store 服务条款违反 GPL 第 6/10 条及 GNU Go / VLC 下架判例）：https://www.fsf.org/blogs/licensing/more-about-the-app-store-gpl-enforcement 及 https://www.fsf.org/news/2010-05-app-store-compliance
- **[S5]** LWN.net / VideoLAN 历史档案，*VLC removed from Apple App Store over GPL incompatibility*（单一上游版权人 Rémi Denis-Courmont 基于无例外条款 GPL 要求 Apple 下架案例）。
- **[S6]** GNU General Public License Version 3 官方文本（Section 6 *Conveying Non-Source Forms / Installation Information for User Products* 及 Section 10 *Automatic Licensing of Downstream Recipients / No Further Restrictions*）：https://www.gnu.org/licenses/gpl-3.0.html
- **[S7]** 社区分支演进记录 `The-Fried-Fish/VoidLink-previously-moonlight-zwm`（原 `Moonlight-ZWM` 因与官方版相似触发 Apple App Store 审核下架后更名重构为 `VoidLink`，全程维持 GPL-3.0 开源）：https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm
- **[S8]** Moonlight 官方文档 Wiki《Setup Guide》（*Keyboard/Mouse/Touchscreen Input* 及 *iOS / tvOS Touch Gestures & Disconnecting*：三指轻点呼出键盘、左边缘滑动断开连接、Trackpad vs Touchscreen 手势定义、iPadOS 14+ 鼠标指针捕获）：https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide
- **[S9]** `LizardByte/Sunshine` 官方仓库及文档（macOS 平台基于 CoreGraphics `CGEvent` 键鼠注入现状及与 Windows/Linux 虚拟触屏/数位笔 HID 后端的平台差异）：https://github.com/LizardByte/Sunshine
- **[S10]** `moonlight-stream/moonlight-ios` GitHub Issue #649 (*Bypass/ignore iOS keybinds*：iPadOS 系统级拦截 `Cmd+Tab`、`Cmd+Space` 等全局快捷键限制)：https://github.com/moonlight-stream/moonlight-ios/issues/649
