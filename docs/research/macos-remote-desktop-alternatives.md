# Mac 控 Mac 原生屏幕共享与 Moonlight macOS 能力对比调研报告

> **调研工单**：`06-macos-remote-desktop-alternatives-research`  
> **合规声明**：本调研严格遵守仓库 `AGENTS.md` 开源合规红线，**未克隆、下载、复制或引入任何 Sunshine / Moonlight（GPL-3.0）源码**；全部事实均基于 Apple 官方支持文档（macOS Sonoma / Sequoia User Guide & Apple Remote Desktop User Guide）、Moonlight / Sunshine 官方公开文档与 Issue 记录，以及本仓库 `SunDeck` 现有实现核实。

---

## 1. 核心结论与全景对比矩阵

在 `Mac 控 Mac`（如外出携带 MacBook 远程控制家中或工作室无头 Mac mini / Mac Studio）场景下，**Apple 原生高性能屏幕共享（High Performance Screen Sharing）** 与 **`Moonlight macOS` + `Sunshine + SunDeck Host`** 呈现出极其鲜明的**网络边界分野**：

- **同局域网 / 高带宽直连 + 双端 Apple Silicon**：Apple 原生 **High Performance 模式**是零成本标杆——原生支持 60fps、4:4:4 色彩、立体声音频、无头 Mac mini 免欺骗器动态虚拟屏（最高 4K）、双向文字/图片剪贴板、Finder 窗口直接拖拽传文件，以及近乎完美的全屏快捷键（`Cmd+Tab` / `Cmd+Space` 直达远端 + 三指横滑保留切回本地桌面）。
- **异地跨网 / 弱网移动办公（Tailscale / 公网 IPv6 / 咖啡馆 Wi-Fi / 热点 / DERP 中继）或跨代际设备（Intel 主控 / >4K 屏幕 / 高刷）**：Apple High Performance 模式因**无码率调节滑块、单屏 4K 推荐 ≥75 Mbps 高带宽刚需、对 UDP 丢包/延迟极度敏感**而极易握手失败或被迫降级回卡顿发糊的 Standard VNC（同时丧失虚拟屏与 4:4:4）。此时 `Moonlight macOS + Sunshine + SunDeck Host` 凭借 **5~20 Mbps 低码率抗弱网流畅度**与**任意比例 HiDPI 虚拟屏**形成碾压级串流优势，但原版 `Moonlight macOS` 在**跨端剪贴板、双栏文件传输、全屏控制坞与 B2 默认键位自动直通**上存在明显办公缺口。

| 对比维度 | Apple 屏幕共享（Standard 标准模式） | Apple 屏幕共享（High Performance 高性能模式） | 原版 `Moonlight macOS` + `Sunshine + SunDeck Host`（现状） |
| :--- | :--- | :--- | :--- |
| **硬件与系统门槛** | 任意 Mac（Intel / Apple Silicon） | **双端必须均为 Apple Silicon** 且运行 **macOS Sonoma 14 / Sequoia 15+** | 主控支持 **Intel & Apple Silicon**；被控运行 Sunshine + SunDeck Host |
| **帧率 / 色彩 / 音频** | 低帧率动态压缩（VNC/RFB）、有损画质、**无远程音频** | **30 / 60 fps**、**4:4:4 色度采样**、HDR 参考模式（`P3-ST 2084`）、**立体声音频** | **60 / 120 fps+**、支持 HEVC/AV1 与实验性 **YUV 4:4:4**（Moonlight v6.2+）、立体声/多声道音频 |
| **无头 Mac mini 免欺骗器虚拟屏** | **不支持**（无物理屏/欺骗器时退回默认 `1920×1080 @ 1x` 非 HiDPI 画面） | **原生支持 1~2 块虚拟屏**（无需 HDMI 欺骗器；以当前本地登录用户连接时自动黑屏锁定物理屏防窥） | **原生支持**（SunDeck `CGVirtualDisplay` 动态建屏、自动设为主屏、断连自动销毁恢复） |
| **任意比例无黑边自适应 & 分辨率上限** | 仅缩放/滚动远端固定分辨率，比例不一致即有黑边 | 开启 **Dynamic Resolution**（仅限 **1 块虚拟屏**模式）可自动匹配窗口/全屏比例无黑边；**单屏上限锁死 4K（`3840×2160` / `1920×1080` HiDPI）** | **任意比例点对点自适应无黑边**（覆盖 16:10 刘海屏、带鱼屏、**5K Studio Display `5120×2880`**），支持 `1.25x/1.5x/2x/3x` HiDPI 档位 |
| **Apple ID 绑定要求** | 走 IP / 主机名 / Tailscale 直连时**无需 Apple ID**（用远端 macOS 账户密码）；仅纯 Apple ID 跨网直连时要求同账号（异账号需远端有人点允许） | 同左（走 IP / Tailscale + macOS 本地账户登录**不强制同一 Apple ID**） | **完全不依赖 Apple ID**（Sunshine PIN 配对 + SunDeck 6 位 PIN/TLS 指纹配对） |
| **带宽门槛与跨网/弱网表现** | TCP `5900`，可切 `Adaptive Quality` 勉强可用，但掉帧糊字严重 | **推荐单 4K ≥ 75 Mbps（有线网络）**，强制要求 **UDP `5900–5902`** 低延迟直通；**无码率调节**，跨网抖动或 Tailscale DERP 中继下极易黑屏/断连/退回标准模式 | **极强**：用户可手动锁 `5~25 Mbps` 低码率，在跨城 Tailscale、公网 IPv6、热点 Wi-Fi 下依然保持 60fps 锐利办公 |
| **双向剪贴板同步** | **原生支持**（`Edit > Use Shared Clipboard`：文字、图片、链接） | **原生支持**（同左；会话期间接管并暂停 Continuity 通用剪贴板） | **缺失**（仅 `⌃+⌥+⇧+V` 单向模拟打字输入纯文本，无图片、无远端复制回本地） |
| **文件传输体验** | **原生支持**（Finder 窗口内外双向直接拖拽文件/文件夹） | **原生支持**（同左） | **缺失**（无拖拽传文件，也无法直接调用 SunDeck `:48100` 文件通道） |
| **全屏系统快捷键与切回本地桌面** | **极佳**：无需额外权限，`Cmd+Tab` / `Cmd+Space` 直达远端；本地三指/四指横滑切回本地桌面；顶部悬停有原生工具栏 | **极佳**（同左） | **摩擦明显**：需开启捕获并授予 macOS **辅助功能**权限；脱离依赖 `⌃+⌥+⇧+Z/X/Q` 四键组合；**无顶部/边缘悬浮控制坞**；且与 Host 默认 B2 `uu_office` 模式冲突 |

---

## 2. Apple 原生屏幕共享（Screen Sharing / High Performance Mode）事实深挖

### 2.1 音画规格与双模式代差

根据 Apple 官方《Use High Performance screen sharing》技术规范，macOS Sonoma（14）引入并在 macOS Sequoia（15）延续的 **高性能屏幕共享（High Performance Mode）** 调用 Apple Silicon 硬件媒体引擎实现低延迟编码，与传统基于 RFB/VNC 的 **标准模式（Standard Mode）** 存在本质代差 [1]：

- **帧率与色彩**：High Performance 模式支持 **30 fps 或 60 fps** 帧率、**4:4:4 色度采样**（彻底消除文字边缘红蓝彩边伪影）以及 **HDR 视频参考模式**（需在显示器设置中启用 `HDR Video (P3-ST 2084)` 预设）[1]。
- **音频传输**：High Performance 模式原生传输远端 Mac 的**立体声音频流**；Standard 模式则完全无音频传输 [1]。
- **单会话独占与隐私黑屏**：每台被控 Mac 同一时刻**仅允许激活 1 个** High Performance 会话；若主控端使用被控 Mac 当前已登录本地用户的凭据完成认证，被控 Mac 连接的所有物理显示器将**自动黑屏锁定（blanked for privacy）**，防止远端现场人员旁观或插手操作 [1]。

### 2.2 动态虚拟显示器接管与无头 Mac mini 限制

1. **无头 Apple Silicon Mac mini 免欺骗器建屏**：
   - 在 High Performance 模式下，主控端建连时可在 `Display Type` 中选择创建 **1 块或 2 块虚拟显示器（one or two virtual displays）**，完全独立于被控机是否插有物理显示器 [1]。因此，**双端均为 Apple Silicon 且能跑通 High Performance 模式时，无头 Mac mini 无需插入 HDMI 显卡欺骗器（Dummy Plug）即可获得原生 HiDPI 虚拟桌面**。
2. **动态分辨率（Dynamic Resolution）无黑边适配与两项硬约束**：
   - 在 High Performance 会话中通过菜单栏 `View > Turn Dynamic Resolution On`（或在远端 `系统设置 > 显示器` 开启 `Dynamic resolution`），远端虚拟显示器的分辨率会**随本地屏幕共享窗口尺寸或全屏比例实时动态匹配**（例如 14/16 寸 MacBook Pro 全屏时自动匹配 16:10 比例且无黑边）[2]。
   - **硬约束 A（仅限单虚拟屏 + 高性能模式）**：官方明确说明 Dynamic Resolution **仅在使用 1 块虚拟显示器的 High Performance 连接中可用**；开启双虚拟屏模式或使用 Standard 标准连接时均不支持动态分辨率 [2]。
   - **硬约束 B（单屏 4K 封顶）**：High Performance 虚拟显示器支持的最大屏幕尺寸被锁定为 **4K（`3840 × 2160` 像素，即 `1920 × 1080` HiDPI）** [1]。若主控端外接 5K Apple Studio Display（`5120 × 2880` / `2560 × 1440` HiDPI）或超高清宽屏，原生虚拟屏无法点对点跑满 5K 原生 HiDPI。
   - **硬约束 C（回退无头陷阱）**：一旦因异地弱网或主控端非 Apple Silicon 而回退至 **Standard 模式**，macOS 不会按需生成动态虚拟屏；此时未插 HDMI 欺骗器且未装第三方 `CGVirtualDisplay` 守护进程的无头 Mac mini 会退回系统默认低分帧缓冲（常见为 `1920 × 1080 @ 1x`），导致字体发虚且在 16:10 MacBook 上出现上下黑边。

### 2.3 Apple ID 要求、网络端口与跨网抗弱网短板

1. **连接寻址与 Apple ID 的真实边界**：
   - 根据 Apple 官方《Share the screen of another Mac》指南，`Screen Sharing.app` 新建连接支持输入三类标识：**Apple Account（Apple ID）**、**主机名（hostname / MagicDNS）** 或 **IP 地址（含局域网 IPv4、公网 IPv6、Tailscale `100.x.y.z`）** [2]。
   - **走 IP / Tailscale / 主机名连接时**：鉴权完全使用被控 Mac 在 `系统设置 > 通用 > 共享 > 屏幕共享 / 远程管理` 中授权的**本地 macOS 用户名与密码**，**完全不要求两台 Mac 登录同一 Apple ID，甚至无需登录 Apple ID** [2]。
   - **走 Apple Account 跨网直连时（不配 VPN/Tailscale）**：若两台 Mac 登录**同一 Apple Account**，输入账号后可直接通过密码登录接管；若为**不同 Apple Account**，则只能向远端发起“请求共享屏幕”弹窗，必须远端屏幕前有人手动点击“接受”，**无法用于无人值守的无头 Mac mini** [2]。
2. **高带宽刚需与弱网/异地失效（核心痛点）**：
   - Apple 官方文档对 High Performance 模式给出了极其严苛的网络前提：**要求高网络带宽与持续稳定的低延迟（High network bandwidth and consistent low network latency），单块 4K 虚拟屏推荐带宽高达 `75 Mbps`，官方建议采用有线以太网连接**，且双端必须直通 **UDP 端口 `5900`、`5901`、`5902`**（配合 TCP `5900` 控制握手）[1]。
   - **缺乏码率控制与弱网弹性**：`Screen Sharing.app` 仅在 Standard VNC 模式下提供 `Adapt quality to network conditions / Show full quality` 两档粗粒度切换 [2]，而在 High Performance 模式下**不提供任何目标码率（Bitrate）、帧率上限或编码缓冲调节入口**。
   - 在真实异地移动办公环境下（家庭宽带上行受限在 30~50 Mbps 以内、外出酒店/咖啡馆 Wi-Fi 抖动、手机 5G 热点丢包，或企业内网对称 NAT 导致 Tailscale 回退至限速高延迟的 **DERP 中继节点**），High Performance 模式会直接遭遇 UDP 协商超时（仅显示光标黑屏或报错断连）或严重卡顿，迫使用户切回 Standard 模式——从而一并失去 60fps、4:4:4 锐利文字、远程声音与动态无黑边虚拟屏。

### 2.4 双向剪贴板、Finder 拖拽传文件与全屏快捷键表现

在网络条件达标时，Apple 原生 `Screen Sharing.app` 的办公外围交互极其成熟：

- **双向共享剪贴板（`Edit > Use Shared Clipboard`）**：勾选后自动打通主被控 Mac 剪贴板，支持跨机复制粘贴**文本、图片、浏览器链接**，甚至支持从一台 Mac 选中文本直接拖到另一台 Mac 桌面生成文本片段（Clipping）[2]。*(注：Apple 官方指出，在屏幕共享会话激活期间，基于近场蓝牙+同 Apple ID 的 Continuity“通用剪贴板 Universal Clipboard”会暂停工作，统一由屏幕共享内置通道接管，因此跨子网/Tailscale 亦可正常共享剪贴板 [2]。)*
- **Finder 原生双向拖拽传文件**：无需额外部署文件服务，直接将本地 Mac 上的文件或文件夹**拖入**屏幕共享窗口即可复制到远端对应目录；反之从屏幕共享窗口内的远端桌面/Finder **拖出**到本地桌面或文件夹即可拉取回本地 [2]。
- **全屏系统快捷键与触控板手势**：
  - 当 `Screen Sharing.app` 处于前台焦点（含全屏 Space）时，无需用户手动配置隐私钩子权限，按下 **`Cmd + Tab`**（远端切换应用）、**`Cmd + Space`**（远端呼出 Spotlight）及常规 `Cmd + *` 快捷键均原生发往**远端被控 Mac**。
  - 与此同时，macOS 触控板硬件级手势——**三指/四指左右横滑（切换本地全屏 Space）**与**三指/四指上滑（呼出本地调度中心）**——默认保留由**本地主控 Mac** 响应。这一分层设计恰好契合 MacBook 全屏办公直觉：在全屏窗口内键盘完全服务远端 Mac，想切回本地查看微信或文档时只需三指轻轻一滑即可回到本地桌面，绝无“被锁死在全屏远程桌面里出不来”的焦虑；此外鼠标移至屏幕顶边即可顺滑唤出原生菜单栏与连接工具栏（或按 `Ctrl + Cmd + F` 退出全屏）。*(唯一小代价是无法直接用三指横滑切换**远端** Mac 的多个桌面 Space，需在远端使用 `Ctrl + ←/→` 键盘快捷键或触发角替代。)*

---

## 3. 官方 `Moonlight macOS` 控制 `Sunshine + SunDeck Host` 的现状与缺口

### 3.1 相比 Apple 原生屏幕共享的三大硬核优势

1. **跨网低码率抗弱网流畅度（异地移动办公的决定性优势）**：
   - `Moonlight macOS`（`moonlight-qt`）允许用户在 `0.5 ~ 150 Mbps` 范围内精细锁定目标码率，并自选帧率（30 / 60 / 90 / 120 fps）、编解码器（H.264 / HEVC / AV1）及 Moonlight v6.2+ 引入的 **YUV 4:4:4** 模式 [3][4]。在文档、IDE 与网页等低动态办公画面下，仅需 **8 ~ 20 Mbps** 即可在 Tailscale（含跨网乃至轻量中继）、公网 IPv6、外出热点环境下维持 60fps 清晰跟手体验，彻底打破 Apple High Performance 模式 75 Mbps 的带宽枷锁。
2. **打破硬件代际锁死与统一多端受控基座**：
   - 无需双端 Apple Silicon——手握 **Intel 老款 MacBook** 的用户同样能以 60fps 硬件解码流畅远程操控工作室的 M4 Mac mini；且无需登录同一 Apple ID。
   - 被控端只需部署一套 `Sunshine + SunDeck Host`，即可同时接待 Windows PC、MacBook、iPad / iPhone 与鸿蒙设备，无需为不同控制端维护多套远控后台。
3. **突破 4K 限制的自适应 HiDPI 虚拟屏与会话级守护**：
   - `SunDeck Host` 在连接建立瞬间读取 Sunshine 环境变量（`SUNSHINE_CLIENT_WIDTH / HEIGHT / FPS`），通过 `CGVirtualDisplay` 动态创建任意宽高比的无黑边 HiDPI 虚拟屏——不仅覆盖 MacBook 16:10 全屏，还支持 **5K Studio Display（`5120 × 2880` / `2560 × 1440` HiDPI）**、超宽带鱼屏及 `1.25x / 1.5x / 2x / 3x` 精细缩放档位（不受 Apple 虚拟屏 4K 上限与 High Performance 模式绑定限制），并额外提供 `IOKit` 会话防休眠断言与中文输入法选词光标防消失守护（`CursorVisibilityGuard`）。

### 3.2 原版 `Moonlight macOS` 用于日常办公的五大摩擦缺口

尽管底层音视频流更强，但官方 `Moonlight macOS` 本质面向游戏手柄与 PC 游戏串流设计，在未配备 `SunDeck Mac 控制伴侣` 时直接用于 Mac 控 Mac 办公存在以下显著短板：

1. **系统快捷键捕获的权限门槛与全屏焦点割裂**：
   - 原版 `Moonlight macOS` 基于 Qt + SDL 构建。若不开启设置中的 **`Capture system keyboard shortcuts`**，按下 `Cmd + Tab` 或 `Cmd + Space` 会直接被本地主控 Mac 抢占切走窗口 [3][5]；而开启该选项后，Moonlight 在 macOS 上需要请求 **`系统设置 > 隐私与安全性 > 辅助功能（Accessibility）`**（及部分版本下的输入监控）全局事件拦截权限才能吞掉系统级热键 [5]。
   - 在 macOS 原生独占全屏（Native Fullscreen）下开启全局快捷键捕获后，Cocoa 窗口焦点与 Spaces 切换存在已知摩擦（`moonlight-qt` 社区常建议退回“无边框窗口 Borderless Windowed”模式才能顺畅与本地桌面切换），缺乏 Apple 原生屏幕共享“开箱即用免授权、键鼠归远端而手势归本地”的丝滑度。
2. **修饰键映射与 `SunDeck Host` 默认 B2 `uu_office` 模式的误伤冲突（代码库核实发现）**：
   - 在 `Moonlight macOS` 中，Mac 键盘的 `⌘ Command` 默认映射为协议层的 `VK_LWIN`、`⌥ Option` 映射为 `VK_LMENU`、`⌃ Control` 映射为 `VK_LCONTROL` [5][6]；Sunshine 在被控 Mac 上将其还原为 `⌘ Command`、`⌥ Option`、`⌃ Control`。也就是说，**Mac 控 Mac 天然键位 1:1 对齐，完全不需要键位重写**（注：`moonlight-qt` Issue `#693`、`#980` 讨论的 `Swap Win and Alt` 痛点主要发生在 *Mac 控 Windows* 场景，而非 Mac 控 Mac [5][6]）。
   - **但与 `SunDeck Host` 联用时存在默认策略冲突**：核查本仓库 [`MacInputInterceptor.swift`](../../../apps/mac-companion/Core/Input/MacInputInterceptor.swift#L15-L23) 可见，`SunDeck Host` 的 B2 `CGEventTap` 引擎默认处于面向 Windows 控制端的 **`MacKeymapMode.uuOffice`（UU 办公习惯模式）**。当 MacBook 用户使用原版 `Moonlight macOS` 连入时，由于缺少控制端伴侣握手告知“当前主控端是 macOS”，B2 引擎会把 Mac 用户按下的 **`LCtrl + C/V/X/Z/A/S/F/W/T/R/N/P/Y` 强行改写为 `Cmd + ...`**，并把 **`LAlt + Tab` 改写为 `Cmd + Tab`**——这会导致 Mac 开发者在非终端类编辑器（如 VS Code、浏览器输入框、笔记软件）中使用 macOS 原生 `⌃ Control + A/N/P/F`（Emacs 光标导航）或 `⌃ Control` 自定义快捷键时全部错乱，除非用户每次手动按 `Ctrl + Alt + K` 切到 `bypass` 直通模式或按 `Ctrl + Alt + P` 暂停引擎。
3. **反直觉的四键脱离快捷键（`⌃ + ⌥ + ⇧ + *`）与无会话悬浮控制坞**：
   - 根据 Moonlight 官方 Wiki，macOS 客户端的全部会话控制均绑定在繁琐的四键组合上 [3]：
     - **`Control + Option + Shift + Z`**：切换鼠标与键盘捕获（释放光标回本地）
     - **`Control + Option + Shift + X`**：切换全屏 / 窗口模式
     - **`Control + Option + Shift + Q`**：退出当前串流会话
     - **`Control + Option + Shift + M`**：切换鼠标模式（指针捕获 vs 远程桌面直接控制）
   - 全屏串流期间，屏幕顶部或边缘**没有任何可视化悬浮控制坞（Floating Dock）或工具栏**。对非极客办公用户而言，一旦开启系统快捷键捕获进入全屏，忘记 `⌃+⌥+⇧+Z/X/Q` 四键口诀就会陷入“鼠标移不出窗口、按 `Cmd+Q`/`Cmd+Tab` 全发给了远端、不知道怎么退回本地”的高频挫败。
4. **完全缺失双向剪贴板同步**：
   - 原版 `Moonlight macOS` **没有任何双向剪贴板通道**，仅提供 `Control + Option + Shift + V` 将本地剪贴板纯文本以“模拟逐字敲击键盘”方式发往宿主机 [3]——不支持图片/截图、不支持从远端 Mac 复制内容回本地 MacBook，且当远端处于中文输入法状态时模拟按键极易触发选词串码。
   - 同时，在异地跨网（两台 Mac 不在同一蓝牙近场）或两台 Mac 使用不同 Apple ID（如个人 MacBook 控制公司工作室 Mac mini）时，Apple 系统级通用剪贴板（Universal Clipboard）同样无法生效 [2]。
5. **完全缺失文件拖拽与双栏文件互传界面**：
   - 原版 `Moonlight macOS` 不具备任何文件传输功能；虽然被控端 `SunDeck Host` 已经在 `[::]:48100` 运行了完整的 TLS 加密 `SyncServer`，但因 macOS 控制端缺少对应的伴侣客户端，MacBook 用户既不能像 Apple 屏幕共享那样拖拽传文件，也无法唤出 Windows 端拥有的**双栏双向文件传输器**，异地办公传文件只能被迫绕道第三方网盘、IM 工具或手工挂载 SMB/SFTP。

---

## 4. 面向路线图决策（Issue #08）的客观启示

1. **不要在“纯局域网 + 双 Apple Silicon”舒适区与 Apple 原生硬碰硬**：在同一办公室/家庭千兆网且双端均为 Apple Silicon 时，macOS 原生 High Performance 屏幕共享免费自带 60fps 4:4:4、双向剪贴板与 Finder 拖拽，体验已经极佳。
2. **`Mac 控 Mac` 的真实商业化刚需集中在“异地跨网/弱网移动办公 + 跨 Apple ID + 5K/高刷/Intel 利旧”**：只要用户带着 MacBook 走出家门/工作室（经由 Tailscale、公网 IPv6、咖啡馆 Wi-Fi 或热点连回无头 Mac mini），Apple High Performance 模式就会因 75 Mbps 高带宽门槛与 UDP 弱网脆弱性而折戟；此时 `Moonlight macOS + SunDeck Host` 是唯一能兼顾低码率流畅度与原生无黑边 HiDPI 虚拟屏的方案。
3. **补齐 Mac 控制端的工程杠杆极高（无需触碰键鼠底层钩子）**：与曾需攻克键位割裂的 Windows 端不同，Mac 控 Mac **天然键位一致**——若后续推出轻量化 **SunDeck Mac 控制端（或独立 Controller 模式）**，甚至完全不需要在主控 Mac 上挂载任何键盘钩子，只需复用现成 `:48100` TLS 同步协议即可一次性消除上述四大痛点：
   - 连入会话时自动通过 TLS 控制通道通知远端 `SunDeck Host` **将 B2 键位临时置为 `bypass` 直通模式**（消除 `uu_office` 误改 `LCtrl`）；
   - 原生 `NSPasteboard` 接入 `:48100` WebSocket **双向文字/图片剪贴板**；
   - 复用前端核心设计的 **双栏双向文件传输器** 与 **全屏边缘悬浮控制坞**（可视化一键释放焦点/传文件/切虚拟屏预设/看 Host Pro 引擎状态）。

---

## 参考来源（Primary Sources）

1. **Apple Support — macOS User Guide: Use High Performance screen sharing**（硬件要求、30/60fps、4:4:4、HDR `P3-ST 2084`、立体声音频、1~2 块虚拟屏、4K 分辨率上限、单 4K 推荐 75 Mbps 带宽、UDP `5900–5902` 端口、单会话限制与物理屏隐私黑屏）：  
   https://support.apple.com/guide/mac-help/use-high-performance-screen-sharing-mchl46239630/mac
2. **Apple Support — macOS User Guide: Share the screen of another Mac**（主机名/IP/Apple Account 连接鉴权规则、`View > Turn Dynamic Resolution On` 单虚拟屏动态分辨率限制、`Edit > Use Shared Clipboard` 双向共享剪贴板与 Continuity Universal Clipboard 互斥说明、Finder 窗口内外双向拖拽传文件）：  
   https://support.apple.com/guide/mac-help/share-the-screen-of-another-mac-mh14066/mac
3. **Moonlight Official Documentation Wiki — Setup Guide (Keyboard Shortcuts & Client Settings)**（macOS `Control + Option + Shift + Q/X/Z/M/V/S/D` 四键组合快捷键、`Capture system keyboard shortcuts` 行为与单向模拟输入说明）：  
   https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide
4. **Sunshine Official Documentation — Configuration & macOS Host Input/Video**（VideoToolbox 硬编、YUV 4:4:4、`Prep Commands` 环境变量与键位注入机制）：  
   https://docs.lizardbyte.dev/projects/sunshine/
5. **Moonlight-Qt Public Issue Tracker — macOS Command/Modifier Mapping & System Shortcut Capture (`#693`, `#980`)**（macOS 客户端 `Command` 键映射、系统快捷键捕获权限与修饰键交互限制）：  
   https://github.com/moonlight-stream/moonlight-qt/issues/693  
   https://github.com/moonlight-stream/moonlight-qt/issues/980
6. **SunDeck Repository Internal Code & Spec Verification**（B2 `CGEventTap` 默认 `MacKeymapMode.uuOffice` 行为与 `:48100` `SyncServer` 架构）：  
   [`apps/mac-companion/Core/Input/MacInputInterceptor.swift`](../../../apps/mac-companion/Core/Input/MacInputInterceptor.swift#L15-L23)  
   [`docs/SunDeck_PRD.md`](../../../docs/SunDeck_PRD.md)
