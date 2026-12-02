# SunDeck V1.0 产品交互与视觉设计规范（UX & Design Spec）

> **文档状态**：✅ **已定稿冻结（Phase 1 Frozen）** — 经产品负责人确认，作为 Phase 2–4 开发唯一交互与视觉基准  
> **适用范围**：`apps/mac-companion`（SwiftUI / AppKit）与 `apps/win-companion`（Win32 / WebView2 / React 19 / Tailwind CSS v4）  
> **前置依据**：[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)、[PROTOCOL.md](./PROTOCOL.md)、[AGENTS.md](../AGENTS.md)

---

## 1. 设计目标与产品原则

SunDeck V1.0 的核心目标是把底层的 Sunshine + Moonlight + Tailscale 技术能力彻底封装为一款**“开箱即用、安静克制、全屏顺手”**的商业化办公工具，根治 MVP 阶段存在的四大“散装感”痛点：

1. **零上游配置露面**：用户在首次引导与日常使用中，全程不打开 Sunshine Web 页、不手动修改 Moonlight 设置页、不接触命令行或端口/指纹参数。
2. **全屏控制一站闭环**：远程进入 Mac 无边框全屏后，所有高频操作（调清晰度、切键位、传文件、防休眠、切回 Windows）全部收拢于 Windows 端**右上角隐身式悬浮控制坞**。
3. **顺应直觉的双向传文件**：彻底移除全屏时违和常驻右下角的 `DropPillWindow`（“拖放文件到 Mac”）；人在 Mac 画面内时通过 Mac 菜单栏/拖放把文件发回 Windows 并弹出轻通知，人在 Windows 桌面时通过主控台或悬浮控制坞拖文件发往 Mac。
4. **“小而美”原生克制美学**：对标 BetterDisplay / Raycast / Tailscale，用留白、中性色、极细 `1px` 分割线与系统原生质感替代一切 AI 味紫蓝渐变、卡片套卡片与满屏徽章。

---

## 2. 双端信息架构（IA）与页面裁撤清单

### 2.1 MVP 旧界面裁撤与收纳清单（强制执行）

| 端侧 | 现有文件 / 入口 | 处置动作 | 目标归宿与原因 |
| :--- | :--- | :--- | :--- |
| **Win** | `src/ui/DropPillWindow.{hpp,cpp}` | **彻底移除（Phase 2）** | 全屏远程 Mac 时常驻右下角“拖放文件到 Mac”既遮挡画面又违背直觉；Win → Mac 上传入口收归**主控台拖放区**与**悬浮控制坞 → 文件面板**。 |
| **Win** | `App.tsx` 顶栏 4 枚状态徽章（`TOFU/指纹预检`、`严格证书 Pinning` 等） | **裁撤移除（Phase 4）** | 普通用户无需关心加密握手细节；主界面仅保留 1 枚简洁的设备在线状态指示。 |
| **Win** | `App.tsx` 常驻展开的“四步快速配置向导”卡片 | **迁出至独立向导视图（Phase 3）** | 首次未完成时进入线性引导流程；完成后不再占据主控台黄金首屏，仅在设置中保留“重新运行引导”。 |
| **Win** | `App.tsx` “只读运行状态（Moonlight 前台焦点）”与 `DER 证书 SHA-256`、`默认端口 48100` | **收纳至折叠式“高级与诊断”（Phase 4）** | 底层排障信息默认折叠隐藏，不干扰主流程。 |
| **Win** | `App.tsx` 三种上传方式大段教学卡片 + 全局快捷键展开区块 | **大幅精简（Phase 4）** | 主控台仅保留 1 个干净的拖放/选文件入口；`Ctrl+Alt+U` 可选全局快捷键（默认关闭）移入“设置 → 文件与快捷键”。 |
| **Win** | `TrayController.cpp` 菜单项 `悬浮拖放窗(&D)` | **替换为控制坞与切回入口（Phase 2）** | 托盘右键精简为：`连接/切回 Mac`、`打开主控台`、`发送文件到 Mac…`、`显示/隐藏悬浮控制坞`、`暂停剪贴板`、`退出`。 |
| **Mac** | `UI/SunDeckApp.swift` 30+ 项巨型原生 `.menu` 文本菜单 | **重写为极简 `.window` Popover（Phase 4）** | 移除菜单栏中的 `IPC Socket: Listening`、`Power Assertion`、`Test HiDPI Switch`、`Destroy Virtual Display`、`[::]:48100`、`Open Logs Folder` 等开发/诊断项。 |
| **Mac** | `UI/PairingWindow.swift` 独立技术配对窗 | **合并收纳（Phase 3–4）** | 配对码与二维码融入“向导末步”与“设置 → 设备配对”；端口配置、`cert_sha256`、网卡列表（`en0`/`utun4`）全部折叠进“高级与诊断”。 |
| **Mac** | `UI/OnboardingWindow.swift` 4-Tab 极客体检窗 | **重构为线性零配置向导（Phase 3）** | 彻底隐藏 `global_prep_cmd`、`sunshine.conf.bak`、`pmset -g assertions`、`brew services restart` 等术语，保留回滚与原始诊断在“高级与诊断”。 |

---

### 2.2 Mac 端目标信息架构（3 个极简界面）

```mermaid
flowchart LR
    MB["菜单栏图标 (MenuBarExtra .window)"] --> Pop["1. 极简菜单栏 Popover (300pt 宽)"]
    Pop -->|"拖入文件 / 点击选择"| Send["Mac -> Win 快速发送 (file_offer)"]
    Pop -->|"配对新设备"| SetPair["3. 设置窗 -> 设备配对"]
    Pop -->|"设置..."| SetWin["3. 折叠式设置窗 (640x480pt)"]
    Pop -->|"首次启动未完成 / 重开向导"| Wiz["2. 零配置向导窗 (520x560pt)"]
    SetWin --> Tab1["通用与显示"]
    SetWin --> Tab2["设备配对"]
    SetWin --> Tab3["键位与输入"]
    SetWin --> Tab4["文件与剪贴板"]
    SetWin --> Tab5["授权"]
    SetWin --> Tab6["高级与诊断 (默认收纳)"]
```

#### (1) Mac 极简菜单栏 Popover（`300pt × 自适应约 340–420pt`）
- **交互入口**：点击菜单栏 SunDeck 图标弹出原生毛玻璃 Popover；同时支持**直接把 Finder 文件拖到菜单栏图标上或 Popover 发送区**立即发给已连接的 Windows 设备。
- **信息分层（从上到下，无卡片嵌套，仅 `1px` 分割线分隔）**：
  ```text
  ┌──────────────────────────────────────────┐
  │ ● Mac mini                 已连接 1 台   │  <- 顶部状态头（未连接显示“等待连接”）
  ├──────────────────────────────────────────┤
  │  ┌ - - - - - - - - - - - - - - - - - ┐  │
  │  │  ↑  拖入文件发送到 Windows         │  │  <- 双向文件高频入口（可点击选文件；
  │  │     或点击选择文件（最大 4 GB）    │  │     传输中变为细进度条 + 取消按钮）
  │  └ - - - - - - - - - - - - - - - - - ┘  │
  ├──────────────────────────────────────────┤
  │ 键位习惯        [ 办公 | Mac | 直通 ]    │  <- 分段控件（与 Win 控制坞实时双向同步）
  │ 保持 Mac 不休眠                   [●  ]  │  <- 快捷开关（prevent_sleep_enabled）
  │ 双向剪贴板同步                    [ ● ]  │  <- 快捷开关
  ├──────────────────────────────────────────┤
  │ 最近互传 · 项目方案.pdf  ↗    打开文件夹  │  <- 仅展示最近 1 条，点击在访达中定位
  ├──────────────────────────────────────────┤
  │ 配对设备          设置…            退出  │  <- 极简底栏，零技术诊断文本
  └──────────────────────────────────────────┘
  ```
- **边界态**：
  - 缺少“屏幕录制”或“辅助功能”权限时，在状态头下方显示 1 条紧凑的琥珀色行内提示条（`需要开启系统权限 · 去处理`），点击直达对应权限引导，不堆叠多条报错。
  - 若当前无在线 Windows 设备，拖放区提示“连接 Windows 后即可秒传文件”并置灰禁用发送。

#### (2) Mac 零配置向导窗（`520×560pt`，单任务步进）
- 详见第 4.1 节状态机。首次安装未完成时自动弹出；完成或跳过后永不主动打扰。

#### (3) Mac 折叠式设置窗（`640×480pt`，标准 macOS 左侧栏 `NavigationSplitView`）
- **通用与显示**：登录时自动启动、默认远程清晰度偏好（自动推荐 / 超清 2x / 适中 1.5x / 原生 1x）、保持 Mac 不休眠。
- **设备配对**：6 位一次性配对码（大号 `tabular-nums` 等宽数字 + 5 分钟倒计时）、扫码二维码、“复制一键配对口令”主按钮、已配对设备列表（设备名 + 撤销按钮）。
- **键位与输入**：键位模式（办公 / Mac 物理 / 直通）、终端类应用自动保留原始 Ctrl 键、光标防消失守护、快捷键说明（`Ctrl+Alt+K` / `Ctrl+Alt+P`）。
- **文件与剪贴板**：接收文件夹位置（默认 `~/Downloads/SunDeckInbox` + 一键打开）、收到文件时发送系统通知、收到后自动在访达中显示。
- **授权**：简洁展示当前版本（免费基础版 / Pro 永久授权）、激活码输入框与“激活”按钮。
- **高级与诊断（收纳所有底层项）**：默认收拢在独立末项并加 `DisclosureGroup` 折叠：
  - 同步服务端口（默认 `48100`，冲突时可切换 `48101`）
  - 安全证书指纹（`cert_sha256` 只读复制）与可用网卡地址列表
  - 画面组件配置回滚（从 `sunshine.conf.bak` 还原）、重新运行配置向导
  - 虚拟屏状态与重置（仅排障使用，移除普通场景下的“测试 2560×1600”按钮）
  - 打开日志文件夹（`~/Library/Logs/SunDeck/`）

---

### 2.3 Windows 端目标信息架构（4 个克制界面）

```mermaid
flowchart LR
    Tray["系统托盘图标 (Win32)"] -->|"左键单击"| Home["1. 单页连接主控台 (540x640px)"]
    Tray -->|"右键菜单"| TrayMenu["连接/切回 Mac · 传文件 · 控制坞开关 · 设置 · 退出"]
    Home -->|"首次未完成"| Wiz["2. 零配置向导 (540x580px)"]
    Home -->|"右上角齿轮"| Set["4. 折叠式设置页 (抽屉/切页)"]
    Home -->|"一键连接我的 Mac"| ML["Moonlight 无边框全屏会话"]
    ML -->|"会话活跃自动唤醒"| Dock["3. 右上角隐身式悬浮控制坞 (独立透明顶置窗)"]
    Dock -->|"一键切回 Windows"| WinDesk["最小化 Moonlight 回到本地桌面"]
```

#### (1) Windows 单页连接主控台（默认窗口 `540×640px`，最小 `480×560px`）
- **布局原则**：大留白单列布局，彻底去掉暗蓝径向渐变和卡片套卡片；未配对态展示温和的“开始连接你的 Mac”空态引导按钮。
- **已配对态布局示意图**：
  ```text
  ┌──────────────────────────────────────────────────────┐
  │  SunDeck                    ● Mac mini 在线     [⚙]  │  <- 极简顶栏（高度 52px）
  ├──────────────────────────────────────────────────────┤
  │                                                      │
  │                   [ Mac mini 图标 ]                   │
  │                      Mac mini                        │
  │               局域网直连 · 延迟 3 ms                  │  <- 无 IP/端口/指纹暴露
  │                                                      │
  │            ┌────────────────────────────┐            │
  │            │       连接我的 Mac          │            │  <- 唯一主强调按钮（若远程
  │            └────────────────────────────┘            │     已最小化则变为“回到远程画面”）
  │               办公超清晰 · 自动 120Hz                 │  <- 轻文字摘要，点击可直达画质设置
  │                                                      │
  ├──────────────────────────────────────────────────────┤
  │  文件互传                                 打开文件夹  │
  │  ┌ - - - - - - - - - - - - - - - - - - - - - - - ┐  │
  │  │   拖入文件发送到 Mac，或 [选择文件]            │  │
  │  └ - - - - - - - - - - - - - - - - - - - - - - - ┘  │
  │   ↓ 项目方案 v2.pdf · 50 MB · 刚刚       [定位]      │  <- 合并展示收(↓)/发(↑)最近 4 条
  │   ↑ 截图_1202.png · 1.2 MB · 5 分钟前               │
  ├──────────────────────────────────────────────────────┤
  │  双向剪贴板 [●]                       Pro 永久授权   │  <- 极简状态底栏（高度 44px）
  └──────────────────────────────────────────────────────┘
  ```

#### (2) Windows 零配置向导（`540×580px`，在主窗口内以干净步进视图呈现）
- 详见第 4.2 节状态机。

#### (3) Windows 右上角隐身式悬浮控制坞（Floating Dock）
- 详见第 3 节完整交互与状态机规范。

#### (4) Windows 折叠式设置页（主窗口内二级路由，带顶部 `← 返回` 栏）
- **连接与画质**：画质场景（办公超清晰 / 影音流畅）、刷新率策略（自动对齐高刷 120Hz / 锁定 60Hz）、自动发现的 Mac 设备管理（重新配对 / 解除配对）。
- **文件与快捷键**：本地接收文件夹（`%USERPROFILE%\Downloads\SunDeckInbox\`，支持一键打开）、可选资源管理器发文件快捷键（默认关闭，开启后可录 `Ctrl+Alt+U`）。
- **授权**：显示免费版 / Pro 状态（自动从 Mac 同步，也可手动粘贴离线激活码或清除）。
- **高级与诊断（默认折叠 `Disclosure`）**：
  - 自定义远程组件（Moonlight）可执行文件路径
  - 低延迟微调开关（关闭垂直同步 V-Sync、关闭帧平滑 Frame Pacing，默认关闭以换取最低跟手延迟，仅供画面撕裂敏感用户手动开启）
  - 延迟自检指引（提示在远程画面中按 `Ctrl + Alt + Shift + S` 查看硬解状态、解码耗时 `<3ms` 与实时帧率）
  - 底层网络与安全信息（主机地址、端口 `48100`、TLS 证书指纹摘要、日志路径 `%LOCALAPPDATA%\SunDeck\logs\` 与一键打开）

---

## 3. 右上角 UU 远程风格隐身式悬浮控制坞（Floating Dock）交互规范

### 3.1 窗口载体与系统边界（严守 Windows 不变量）
- **实现载体**：独立原生 Win32 + 透明背景 WebView2 顶置无边框窗口（`FloatingDockWindow.{hpp,cpp}`）。
- **窗口样式**：`WS_POPUP`，扩展样式 `WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE`（配合 `WS_EX_LAYERED` 或 DWM 透明合成）。
  - **不抢夺焦点**：收起态触发条与展开控制条响应鼠标悬停和点击时，不激活窗口抢走 Moonlight 的键盘焦点，避免远程打字中断或把 Moonlight 踢出无边框全屏；仅在子面板内出现需要输入或系统文件选择框时按需切换焦点并在关闭后归还 Moonlight。
  - **严格合规**：严禁使用 `WH_KEYBOARD_LL`、`SendInput`、`SetWindowsHookEx` 或对 `Moonlight.exe` 进程做任何钩子/子类化；仅使用只读 `FocusMonitor`（`EVENT_SYSTEM_FOREGROUND` + `QueryFullProcessImageNameW`）与标准窗口 API（`GetWindowRect`、`MonitorFromWindow`、`ShowWindow`、`SetForegroundWindow`）。
- **全屏叠加前提**：Phase 3 的 `MoonlightConfigurator` 自动将 Moonlight 配置为**无边框全屏（Borderless Fullscreen）**，确保顶置控制坞 100% 稳定叠加在远程 Mac 画面上方。
- **多显示器与高 DPI 锚定**：
  - 每次激活控制坞时，通过 `MonitorFromWindow(moonlightHwnd, MONITOR_DEFAULTTONEAREST)` 读取 Moonlight 所在显示器的 `rcMonitor` 与 Per-Monitor DPI 缩放因子（100% / 125% / 150% / 200%），所有逻辑尺寸乘以该显示器实际 DPI 缩放比渲染，保证高分屏锐利不模糊且定位精准。

---

### 3.2 防误触与 macOS 右上角避让策略（关键设计）

macOS 顶部菜单栏高度为 `24–32pt`，屏幕最右上角 `0–180pt` 区域密集分布着系统时钟、通知中心、控制中心、Spotlight 与菜单栏图标。如果控制坞贴在 `(top: 0, right: 0)`，用户在 Mac 里点时钟或控制中心时必然频繁误触。

因此采用**右上侧边缘安全偏移策略（推荐默认方案）**：
- **锚定位置**：停靠于 Moonlight 所在显示器的**右侧屏幕边缘**，顶部向下安全偏移 **`top = 44px`（逻辑像素）**，完全避开 macOS 顶部菜单栏与控制中心，同时处于用户目光扫向右上角时的自然落点（也避开了 macOS 左上角的红黄绿窗口控制按钮）。
- **收起态触发条尺寸**：
  - 可见视觉条：宽 **`5px`** × 高 **`44px`**，左侧圆角 `3px` 贴合右屏幕边缘；
  - 静息透明度：**`0.30`**（采用浅色内芯 + `1px` 深色半透明外描边的双层对比设计，确保在纯白网页或纯黑终端壁纸下都隐约可见、绝不刺眼）；
  - 隐形命中热区：宽 **`8px`** × 高 **`52px`**（紧贴屏幕最右像素列，利用 Fitts 定律，鼠标甩到右边缘目标高度段即可命中）。
- **悬停防抖（Dwell Guard）**：鼠标进入命中热区后需停留 **`150ms`** 才展开控制条（或在热区上直接**单击**立即展开），彻底过滤快速甩鼠标经过屏幕边缘的误触。
- **可调停靠高度（记忆持久化）**：收起态触发条支持按住垂直拖拽（范围限制在 `top: 44px` 至屏幕高度 `60%` 之间），松手后记忆偏移量，适配不同用户的习惯。

> **已拍板确认**：采用上述**右侧边缘 `top: 44px` 贴边竖条**作为 V1.0 唯一默认方案，彻底避开 macOS 顶部菜单栏与第三方托盘图标；同时“一键切回 Windows”后立即进入 `HIDDEN` 隐藏控制坞，保证本地桌面干净。

---

### 3.3 悬浮控制坞完整状态机

```mermaid
stateDiagram-v2
    [*] --> HIDDEN: 应用启动（未远程）

    HIDDEN --> COLLAPSED: Moonlight 会话活跃且窗口可见
    COLLAPSED --> HIDDEN: Moonlight 退出 / 最小化 / 切回 Windows

    COLLAPSED --> HOVER_ARMING: 鼠标进入右上侧热区
    HOVER_ARMING --> COLLAPSED: 150ms 内鼠标移出
    HOVER_ARMING --> EXPANDED_BAR: 悬停满 150ms 或单击触发条

    COLLAPSED --> TOAST_NOTIFY: 收到 Mac 文件完成 / 下载中
    TOAST_NOTIFY --> COLLAPSED: 5s 无交互自动收回
    TOAST_NOTIFY --> PANEL_OPEN: 点击通知或“查看”展开文件面板

    EXPANDED_BAR --> PANEL_OPEN: 点击任一功能模块按钮
    EXPANDED_BAR --> AUTO_COLLAPSE_DELAY: 鼠标移出控制条
    EXPANDED_BAR --> HIDDEN: 点击“一键切回 Windows”

    PANEL_OPEN --> EXPANDED_BAR: 再次点击当前已激活模块按钮
    PANEL_OPEN --> COLLAPSED: 点击控制坞外部 / 按 Esc / Moonlight 被点击
    PANEL_OPEN --> HIDDEN: 点击“切回 Windows”或“断开远程”

    AUTO_COLLAPSE_DELAY --> EXPANDED_BAR: 800ms 内鼠标移回控制条
    AUTO_COLLAPSE_DELAY --> COLLAPSED: 800ms 到期自动收回
```

#### 状态转换与边界规则表

| 状态 | 窗口逻辑尺寸 | 鼠标/拖放响应 | 自动收起规则 |
| :--- | :--- | :--- | :--- |
| `HIDDEN` | 隐藏（`SW_HIDE`） | 无 | — |
| `COLLAPSED` | `8×52px`（视觉 `5×44px`） | 响应悬停（150ms 防抖）、单击、拖拽调高度、**文件拖入自动展开** | 常驻于远程活跃态 |
| `TOAST_NOTIFY` | `288×58px`（锚定 `top: 44px, right: 12px`） | 响应点击“打开文件夹”/查看详情；鼠标悬停时暂停 5s 倒计时 | 接收完成 `5000ms` 后自动收回 `COLLAPSED`；下载中显示实时进度条不自动消失 |
| `EXPANDED_BAR` | `~316×40px`（锚定 `top: 44px, right: 12px`） | 4 个核心图标按钮 + 会话按钮 + 延迟状态；支持拖入文件直接打开文件面板 | 鼠标移开后进入 `800ms` 缓冲，到期平滑缩回 `COLLAPSED` |
| `PANEL_OPEN` | 顶条 `316×40px` + 下方浮层 `316×(180–360)px`（间距 `6px`） | 完整交互（切换开关、拖放文件、点击按钮）；打开系统文件选择框期间**锁定不收起** | 点击面板外区域 / 按 `Esc` / 远程画面点击时立即收回 `COLLAPSED` |

---

### 3.4 展开控制条与四大子面板详细规格

#### 展开控制条（`EXPANDED_BAR`，高度 `40px`，圆角 `12px`）
```text
┌──────────────────────────────────────────────────────────┐
│ ● 4ms │ [🖥 清晰度] [⌨ 办公] [⇄ 文件•] │ [⊞ 回Win] [⋯] │
└──────────────────────────────────────────────────────────┘
```
- **左侧微状态**：绿色/琥珀色圆点（`6px`）+ 极简延迟文本（`4ms`；鼠标悬停 Tooltip 显示“局域网直连 · 延迟 4ms”或“远程加速 · 延迟 28ms”）。断开 WSS 时显示琥珀色圆点与“重连中”。
- **中部 3 个模块切换按钮**（点击展开/收起对应子面板）：
  1. **显示与画质**：图标 `Monitor`
  2. **键位与输入**：图标 `Keyboard` + 2 字当前模式微标签（`办公` / `Mac` / `直通`；暂停时变为琥珀色 `已暂停`）
  3. **双向文件**：图标 `ArrowLeftRight`（有未查看的新收到文件时右上角显示 `6px` 品牌蓝圆点）
- **右侧 2 个快捷动作**：
  4. **一键切回 Windows**：图标 `AppWindow`（或 `MonitorDown`），**单击直接执行切回，不弹二级菜单**！
  5. **会话与系统**：图标 `MoreHorizontal` / `Power`，展开会话子面板（防休眠、剪贴板、断开远程）。

#### 子面板 1：显示与画质（宽 `316px`）
- **当前屏幕摘要行**：`虚拟屏 1280×800（超清 2x · 120Hz）`（若无活跃虚拟屏显示“当前使用 Mac 物理屏”）。
- **清晰度缩放档位**（实时生效，发 `remote_control_request { display_scale_mode }`，无需重连）：
  - 4 档分段/网格按钮，根据 `state.virtual_display.available_scale_modes` 动态启用：
    - `自动推荐`（`auto`）
    - `超清 2x`（`hidpi_2x`）
    - `适中 1.5x`（`hidpi_1_5x`）
    - `原生 1x`（`native_1x`）
  - （高分移动/特定屏若有 `hidpi_1_25x` 或 `hidpi_3x` 可在列表展示）
  - **严格 Free 门控态（`capabilities.dynamic_hidpi == false`）**：非 `1x` 档位显示极简小锁图标，点击或收到 `LICENSE_PRO_REQUIRED` 时在面板底部显示 1 行温和提示条（“动态超清缩放为 Pro 功能 · 去激活”），不弹模态弹窗打断远程。
- **画质场景预设**（本地 Moonlight 预设，切换需重连画面）：
  - 二选一：`办公清晰（文字锐利）` vs `影音流畅（更省流量）`
  - 切换后在下方显示轻量操作条：“已保存，重新连接画面后生效” + `[立即重连]` 按钮。

#### 子面板 2：键位与输入（宽 `316px`）
- **键位习惯三选一**（发 `remote_control_request { keymap_mode }`，实时生效，与 Mac `Ctrl+Alt+K` 双向同步）：
  - `Windows 办公`（`uu_office`，副文案：`Ctrl+C/V 直接复制粘贴，Alt+Tab 切应用`）
  - `Mac 键盘手感`（`mac_physical`，副文案：`Alt 作为 Command，贴近 Mac 物理布局`）
  - `原始直通`（`bypass`，副文案：`不做转换，适合游戏或排查按键`）
  - 严格 Free 门控下 `Windows 办公` 显示小锁并在被拒时回滚并提示激活 Pro。
- **快捷开关行**：
  - `暂停键位转换`（`keymap_paused`，副标签 `Ctrl+Alt+P`）
  - `防止远程鼠标光标消失`（`cursor_guard_enabled`）
  - `终端应用自动保留原始 Ctrl`（`terminal_bypass_enabled`）
- **权限异常轻提示**：当 `state.accessibility_granted == false` 时，顶部出现琥珀色提示行“Mac 端尚未开启键盘顺手权限，设置将在授权后生效”。

#### 子面板 3：双向文件收发（宽 `316px`）
- **顶部发送区（Win → Mac）**：紧凑虚线拖放区（高 `68px`）：“拖文件到此处发往 Mac，或 `[选择文件]`”（严格门控无权限时提示 Pro 专属）。
- **最近互传列表（合并展示 `↓ 来自 Mac` 与 `↑ 发往 Mac`，最多 5 条）**：
  - 传输中条目：文件名 + 百分比 + 细进度条 + `[×]` 取消按钮。
  - 已完成接收条目（Mac → Win）：`↓` 图标 + `saved_name` + 体积 + `[打开]`（定位选中文件）。
  - 失败条目：显示简明人话原因（如“文件已过期，请在 Mac 端重发” / “磁盘空间不足”）+ 可重试时的 `[重试]`。
- **底栏**：左侧显示接收位置摘要，右侧 `[打开接收文件夹]` 按钮（打开 `%USERPROFILE%\Downloads\SunDeckInbox\`）。

#### 子面板 4：会话与系统控制（宽 `260px`）
- **状态摘要**：连接方式（`局域网直连` / `远程加速`）、延迟、Mac 名称。
- **快捷开关**：
  - `保持 Mac 不休眠`（`prevent_sleep_enabled`，与 Mac 双向同步）
  - `双向剪贴板同步`（本地 + 远端同步状态）
- **操作按钮**：
  - `切回 Windows 桌面`（次按钮）
  - `打开 SunDeck 主控台`（次按钮，同时自动切回 Windows）
  - `断开远程连接`（红色文字弱强调按钮，关闭 Moonlight 串流会话并隐藏控制坞）

---

### 3.5 文件接收轻通知与“切回 Windows ↔ 回到远程”双向闭环

1. **Mac → Win 文件接收轻通知（`TOAST_NOTIFY`）**：
   - 当 Mac 推送 `file_offer` 且 Windows 自动开始流式下载时：
     - 小文件（`< 10 MB` 通常 `< 1s` 完成）：下载校验落盘完成后直接滑出完成通知 `已收到「项目方案 v2.pdf」` + `[打开文件夹]` 按钮，`5s` 后自动收回 `COLLAPSED`。
     - 大文件（持续超过 `800ms`）：先在右上角展示紧凑下载进度气泡（文件名 + 细进度条 + 速度 + 取消），完成后自动切换为完成通知并停留 `5s`。
   - 点击 `[打开文件夹]` 时，自动打开资源管理器选中该文件（同步切出至 Windows 桌面，避免资源管理器被全屏 Moonlight 盖在背后让用户以为没反应！）。
2. **“一键切回 Windows”与“回到 Mac 远程”双向闭环**：
   - **切回 Windows**：用户点击控制坞 `⊞ 回Win` 按钮 → SunDeck 调用标准 Win32 API 最小化 `Moonlight.exe` 主窗口并将前台切换至 Windows 桌面/原工作窗口（无键盘钩子、无注入）→ 控制坞平滑进入 `HIDDEN` → 系统托盘提示/主控台按钮状态自动更新为**“回到远程画面”**。
   - **回到 Mac 远程**（3 条无缝入口）：
     1. 点击 Windows 任务栏的 Moonlight 图标；
     2. 点击 SunDeck 主控台醒目的**“回到远程画面”**主按钮（调用 `ShowWindow(SW_RESTORE)` + `SetForegroundWindow` 恢复已有 Moonlight 会话，无需重新建立串流！）；
     3. 右键系统托盘选择**“切回 Mac 远程”**。
   - Moonlight 窗口恢复前台后，控制坞在 `200ms` 内自动重新进入 `COLLAPSED` 待命态。

---

## 4. 零配置“傻瓜式”引导流程与去术语化文案词典

> **核心防冗余与闭环原则（已定稿）**：
> - **单次网络决策（不重复询问）**：仅在 **Mac 被控端**保留 1 次极轻的使用场景询问（因为 Mac 留在家里，必须前置决定是否预装外出跨网通道，堵死“周日在家配好、周一出门失联”陷阱）。
> - **Windows 端探测优先 + 继承 Mac 状态**：Windows 端**彻底取消 Step 1 的网络类型询问**，先静默并行探测（局域网 mDNS + 本机已有 Tailscale），找到 Mac 直接配对并通过 `network_profile` 自动继承 Mac 的跨网状态与多地址（实现局域网 ↔ 外出无缝漫游）；仅当未发现任何在线 Mac 时才按需分流。
> - **先装 Windows 绝不卡死**：明确支持“先装 Windows、后装 Mac”顺序，提供显性的 Mac 安装提示与**“先完成本机准备，稍后再配对”**兜底出口；跨网登录 Tailscale 后精准区分 3 种探测状态，杜绝无限转圈。

### 4.1 Mac 端首次引导状态机（被控端 · 轻决策）

```mermaid
flowchart TD
    Start["首次启动 Mac SunDeck"] --> S1["Step 1: 选择使用场景与网络意图<br/>(只在家里同一 Wi-Fi vs 也会在公司/外出远程连)<br/>(办公超清晰 vs 影音流畅)"]
    S1 --> BranchNet{"网络意图选择"}
    BranchNet -->|"只在家里同一 Wi-Fi (默认)"| S2Lan["Step 2A: 检测/一键安装官方 Sunshine<br/>(全程不提 Tailscale, remote_access_enabled=false)"]
    BranchNet -->|"也会在公司 / 外出跨网远程"| S2Wan["Step 2B: 检测/一键安装官方 Sunshine + Tailscale<br/>引导登录加密网络账号 (remote_access_enabled=true)"]
    S2Lan --> AutoCfg["后台静默自动配置<br/>1) 自动初始化凭据存入钥匙串<br/>2) 写入 VideoToolbox 实时低延迟 + 场景预设<br/>3) 原子备份并挂载动态虚拟屏联动<br/>界面仅展示进度条: 正在自动优化 Mac 远程画面..."]
    S2Wan --> AutoCfg
    AutoCfg --> S3["Step 3: 开启两项 macOS 系统权限<br/>1) 画面共享权限 (屏幕录制)<br/>2) 键盘顺手权限 (辅助功能)<br/>每 1.5s 无弹窗自动轮询亮绿灯"]
    S3 -->|"两项权限均就绪"| S4["Step 4: 展示 6 位配对码与二维码<br/>同时通过局域网 mDNS 广播在线状态<br/>等待 Windows 连入 -> 自动完成引导"]
    S3 -.->|"用户点击稍后处理"| Skip["记录跳过标记，进入常驻菜单栏"]
```

- **异常降级策略（绝不静默吞错）**：
  - 若官方 Sunshine 安装包拉取失败（如网络受限），提供明确按钮“在浏览器打开官方下载页”并持续检测 `/Applications/Sunshine.app`，用户安装完即自动亮绿灯继续。
  - 若 Sunshine 需要重启以加载新配置，SunDeck 优先通过本地 REST API 自动重启；失败时仅弹出一步轻量提示“请点击重新启动远程画面服务”。

### 4.2 Windows 端首次引导状态机（主控端 · 探测优先 & 继承状态）

```mermaid
flowchart TD
    Start["首次启动 Windows SunDeck"] --> S1["Step 1: 自动准备与低延迟装配<br/>1) 检测/一键安装官方 Moonlight (winget 优先, 失败降级官方安装器)<br/>2) 备份注册表并静默写入最佳配置:<br/>   无边框全屏 + 捕获系统快捷键 + 120Hz 优先对齐 +<br/>   远程桌面绝对鼠标 + 关闭 V-Sync/Frame Pacing + GPU 4:4:4 硬解检测<br/>界面仅展示: 正在自动优化远程流畅度与键位..."]
    S1 --> S2["Step 2: 寻找你的 Mac<br/>(副标题: 建议先在 Mac 上打开 SunDeck; 也可先跳过稍后配对)<br/>后台并行静默探测: 局域网 mDNS + 本机已有 Tailscale 节点"]
    S2 --> Found{"是否发现在线的<br/>SunDeck Mac?"}

    Found -->|"是 (分支 A: 发现 Mac)"| PairA["直接展示发现的 Mac -> 输入 6 位配对码完成配对<br/>同步读取 Mac 的 network_profile 与授权"]
    PairA --> Inherit{"Mac 已开启外出跨网<br/>且 Win 未装/未登 Tailscale?"}
    Inherit -->|"否 (仅局域网 或 Win 已登 Tailscale)"| S4["Step 3: 完成准备<br/>3 秒图文提示: 鼠标移至右上角呼出悬浮控制坞<br/>主按钮: 立即连接我的 Mac"]
    Inherit -->|"是 (防止在家配好、明天出门连不上)"| RemoteSync["轻提示: 你的 Mac 已开启外出远程,<br/>现在顺手为这台电脑开启跨网通道吗?<br/>[一键开启] / [稍后在设置中开启]"]
    RemoteSync --> S4

    Found -->|"否 (分支 B: 暂未发现, 保持后台实时扫描)"| BranchB["主提示: 请在 Mac 上安装并打开 SunDeck [复制 Mac 下载链接]<br/>同时提供 3 个明确路径 + 兜底出口"]
    BranchB -->|"Mac 此时打开被实时扫到"| PairA
    BranchB -->|"路径 1: 我不在同一 Wi-Fi (开启外出跨网)"| InstallTS["一键安装/登录 Tailscale 后重新探测"]
    InstallTS --> TSCheck{"Tailscale 3 态精准判定"}
    TSCheck -->|"1. 看到 Mac 且 SunDeck 在线"| PairA
    TSCheck -->|"2. 看到 Mac 但 SunDeck 未运行"| MsgNoApp["精准提示: 已连上你的 Mac, 但尚未运行 SunDeck<br/>请在 Mac 打开后自动继续 (可先跳过)"]
    TSCheck -->|"3. 账号下尚无任何 Mac 设备"| MsgNoMac["精准提示: 账号下还没有加入网络的 Mac<br/>请先在 Mac 安装 SunDeck 并开启外出跨网 (可先跳过)"]
    BranchB -->|"路径 2: 同 Wi-Fi 但扫不到 -> 粘贴一键配对口令"| ParseURI["自动解析配对口令:<br/>若为 100.x 且未装 Tailscale -> 智能引导安装;<br/>否则直接发起指纹校验配对"]
    ParseURI --> PairA
    BranchB -->|"兜底出口: 先完成本机准备, 稍后再配对"| HomeEmpty["退出向导进入主控台空态 (等待配对 Mac)<br/>绝不卡死在向导中"]
    MsgNoApp --> HomeEmpty
    MsgNoMac --> HomeEmpty
```

- **地址无缝漫游约定（Phase 3）**：
  - 配对成功后，Windows 端从 `PairResponse.network_profile`（及后续 `GET /api/v1/status`）持久化 Mac 的局域网地址列表（`lan_hosts`）与外出地址（`tailscale_host` / `public_ipv6_hosts`）。
  - 发起连接或重连 WSS 时，Windows 端优先短超时探测局域网地址（在家享受最低延迟），不可达时自动无缝切换至 `tailscale_host`，无需用户手动切模式或重新配对。

### 4.3 去术语化文案词典（全端强制遵守）

> **铁律**：主界面、菜单栏 Popover、首次引导、悬浮控制坞中**严禁出现左列原始极客术语**；原始技术名仅允许在折叠的“高级与诊断”排障区域或日志中出现。

| 原始极客术语（主界面禁用） | V1.0 小白场景文案（主界面标准用词） | 允许暴露原始术语的位置 |
| :--- | :--- | :--- |
| `YUV 4:4:4 + 高码率` | **办公 / 写代码（文字超清晰）** | 高级与诊断 |
| `YUV 4:2:0 + 常规码率` | **影音 / 省流量（更流畅）** | 高级与诊断 |
| `局域网 IPv4 / mDNS` | **就在家里 / 同一 Wi-Fi（局域网直连）** | 高级与诊断 |
| `Tailscale 100.x.y.z / 公网单播 IPv6` | **在公司 / 外出远程连（远程加速）** | 高级与诊断（Tailscale 仅在跨网安装步出现品牌名） |
| `注入 Sunshine global_prep_cmd` | **正在自动优化 Mac 远程画面与分辨率…** | 高级与诊断（配置回滚说明） |
| `sunshine.conf.bak 原子备份` | **已自动备份原设置，随时可一键还原** | 高级与诊断 |
| `CGVirtualDisplay / 动态 HiDPI` | **智能匹配屏幕清晰度（超清无黑边）** | 仅内部文档 / 高级与诊断 |
| `B2 CGEventTap 键位引擎` | **键盘顺手转换（Mac/Win 键位适配）** | 高级与诊断 |
| `辅助功能权限 (AXIsProcessTrusted)` | **键盘顺手权限（让复制粘贴符合 Windows 习惯）** | 引导中辅助标注“系统设置 → 辅助功能” |
| `屏幕录制权限 (ScreenCapture)` | **画面共享权限（允许远程显示 Mac 画面）** | 引导中辅助标注“系统设置 → 屏幕录制” |
| `UU 办公习惯模式 (uu_office)` | **Windows 办公习惯**（简称：`办公`） | 协议字段 |
| `Mac 物理键位对齐 (mac_physical)` | **Mac 键盘手感**（简称：`Mac`） | 协议字段 |
| `直通模式 (bypass)` | **原始直通**（简称：`直通`） | 协议字段 |
| `Cursor Visibility Guard` | **防止远程鼠标光标消失** | 高级与诊断 |
| `IOKit Power Assertion` | **保持 Mac 不休眠** | 高级与诊断 |
| `Borderless Fullscreen` | **全屏（支持悬浮工具条）** | 高级与诊断 |
| `V-Sync / Frame Pacing` | **画面防撕裂缓冲（关闭可显著降低鼠标延迟）** | 仅高级与诊断 |
| `VideoToolbox / vt_realtime` | 后台静默完成，不向用户展示 | 仅日志 / 高级与诊断 |
| `TLS 1.2+ / Certificate Pinning / TOFU` | **安全加密连接** | 高级与诊断 |
| `cert_sha256 / DER 证书指纹` | 默认隐藏 | 仅高级与诊断 |
| `SyncServer [::]:48100 / WSS` | 默认隐藏（仅显示“在线 / 重连中”） | 仅高级与诊断 |
| `sundeck://pair?host=...` | **一键配对口令** | 仅配对复制按钮内部格式 |
| `Ed25519 / SUNDECK1.<payload>.<sig>` | **离线激活码** | 输入框占位提示可写 `SUNDECK1...` |
| `DPAPI 凭据保护` | 默认隐藏（隐私页简述“本地加密保存”） | 仅隐私/关于说明 |
| `Drop Pill` | 已废弃（全面改用**悬浮控制坞**） | 废弃移除 |
| `SunDeckInbox` | **SunDeck 接收文件夹** | 仅打开路径或设置明细 |

---

## 5. “小而美”极简留白设计系统（Design System）

### 5.1 视觉美学基准与反“AI 味”红线

参考 **BetterDisplay、Raycast、Tailscale** 的现代原生工具美学：

- **禁止清单（Zero AI-Slop）**：
  1. **禁止渐变炫技**：严禁深蓝紫径向渐变背景（删除旧 `App.tsx` 的 `radial-gradient(#142441, #0b1220)`）、渐变按钮、渐变文字或霓虹外发光阴影。
  2. **禁止卡片套卡片**：同一视觉区域内最多一层浅表面分组，禁止在圆角卡片里面再嵌套带边框和背景的子卡片；优先使用 **`1px` 极细分割线 + 留白** 划分层级。
  3. **禁止满屏徽章堆砌**：顶栏状态点不超过 1 处，禁止并排 3–4 个彩色圆角药丸标签。
  4. **禁止装饰性 Emoji**：界面文案与标题严禁使用 `⚠️`、`🚀`、`🎉`、`🔒` 等彩色系统 Emoji，全部统一为克制线性矢量图标。
  5. **禁止营销口号横幅**：工具窗体不塞入大段技术宣传页脚（如旧 `App.tsx` 底部的 `TLS 1.2+ · DPAPI · libsodium · 异步脱敏日志`）。

- **正向准则**：
  - 界面留白比例保持 **35%–45%**；每个视图只突出 **1 个主强调按钮**。
  - 双端严格遵循系统浅色 / 深色模式（`prefers-color-scheme` / macOS `NSAppearance` 自动跟随，支持设置中切换）。

---

### 5.2 统一语义色板 Token（Light / Dark）

| 语义 Token | Light 模式 | Dark 模式 | SwiftUI 映射建议 | Tailwind CSS v4 变量 | 使用场景 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `bg.canvas` | `#F7F8FA` | `#111214` | `Color(nsColor: .windowBackgroundColor)` | `--sd-bg-canvas` | 窗口底层画布 |
| `bg.surface` | `#FFFFFF` | `#181A1E` | `Color(nsColor: .controlBackgroundColor)` | `--sd-bg-surface` | 分组列表底面、输入容器 |
| `bg.elevated` | `#FFFFFF` | `#202328` | `.regularMaterial`（弹出层） | `--sd-bg-elevated` | 下拉菜单、弹窗、Toast |
| `bg.subtle` | `#EFEFF2` | `#23262C` | `Color.primary.opacity(0.05)` | `--sd-bg-subtle` | 分段控件轨道、次按钮底色 |
| `bg.hover` | `#E8EAEF` | `#2A2E36` | `Color.primary.opacity(0.08)` | `--sd-bg-hover` | 列表项/图标按钮悬停态 |
| `bg.dock` | `rgba(252,252,253,0.84)` | `rgba(24,26,30,0.82)` | `.hudWindow` / `.popover` | `--sd-bg-dock` | 右上角悬浮控制坞（叠加 `backdrop-filter: blur(20px) saturate(160%)`） |
| `border.subtle` | `rgba(15,23,42,0.08)` | `rgba(255,255,255,0.08)` | `Color.primary.opacity(0.08)` | `--sd-border-subtle` | 1px 分割线、容器细描边 |
| `border.default` | `rgba(15,23,42,0.14)` | `rgba(255,255,255,0.14)` | `Color.primary.opacity(0.14)` | `--sd-border-default` | 输入框边框、悬浮控制坞外描边 |
| `text.primary` | `#111318` | `#F2F4F8` | `Color.primary` | `--sd-text-primary` | 标题、核心数值、主按钮外正文 |
| `text.secondary` | `#555B66` | `#9CA3AF` | `Color.secondary` | `--sd-text-secondary` | 辅助说明、次级标签 |
| `text.tertiary` | `#8A909E` | `#6B7280` | `Color(nsColor: .tertiaryLabelColor)` | `--sd-text-tertiary` | 占位符、时间戳、折叠提示 |
| `accent.primary` | `#2563EB` | `#3B82F6` | 定制 `SunDeckAccent` | `--sd-accent` | 唯一品牌主色（主按钮、激活开关、选中态） |
| `accent.hover` | `#1D4ED8` | `#60A5FA` | 定制 `SunDeckAccentHover` | `--sd-accent-hover` | 主按钮悬停态 |
| `accent.subtle` | `rgba(37,99,235,0.10)` | `rgba(59,130,246,0.16)` | `SunDeckAccent.opacity(0.12)` | `--sd-accent-subtle` | 拖放激活底色、轻选中高亮 |
| `status.success` | `#16A34A` | `#22C55E` | `Color.green`（低饱和） | `--sd-success` | 在线圆点、权限就绪、传输成功 |
| `status.warning` | `#D97706` | `#F59E0B` | `Color.orange` | `--sd-warning` | 缺权限提示、重连中、Pro 锁定提示 |
| `status.danger` | `#DC2626` | `#EF4444` | `Color.red` | `--sd-danger` | 断开连接、撤销设备、传输失败 |

---

### 5.3 排版字号层级（Type Scale）

- **字体族**：
  - macOS：系统原生 `-apple-system`（SF Pro + PingFang SC），等宽使用 `SF Mono`。
  - Windows：系统原生 `"Segoe UI Variable Text", "Segoe UI", "Microsoft YaHei UI", sans-serif`，等宽使用 `"Cascadia Mono", Consolas, monospace`。
- **数字对齐**：所有延迟（`ms`）、文件大小、倒计时、百分比、6 位配对码必须启用 **`tabular-nums`**（等宽数字），防止数值刷新时界面抖动。

| 层级 Token | 字号 / 行高 | 字重 | 用途 |
| :--- | :--- | :---: | :--- |
| `type.pin` | `28px / 34px` | `600` (`mono`, `tracking: 0.16em`) | 6 位配对码展示 |
| `type.title` | `18px / 24px` | `600` (`tracking: -0.015em`) | 向导大标题、设备名称主展示 |
| `type.heading` | `14px / 20px` | `600` | 窗体顶栏标题、设置分组标题 |
| `type.body` | `13px / 19px` | `400 / 500` | 正文、设置行标题、按钮文字 |
| `type.label` | `12px / 16px` | `500` | 控制坞按钮、分段控件、列表次级项 |
| `type.caption` | `11px / 15px` | `400` | 辅助说明、文件大小、快捷键提示 |
| `type.code` | `11px / 16px` | `400` (`mono`) | **仅用于**高级与诊断区的路径/指纹/激活码 |

---

### 5.4 间距、圆角、阴影与动效规范

#### 间距体系（4px 基础网格）
- `space-1`: `4px`（图标与文字间距）
- `space-2`: `8px`（紧凑列表项内边距、并排按钮间距）
- `space-3`: `12px`（控件内边距、表单行间距）
- `space-4`: `16px`（区块内部留白、设置项组间距）
- `space-5`: `20px`（主窗口边缘内边距、Popover 边距）
- `space-6`: `24px`（向导与主控台英雄区上下大留白）

#### 圆角体系
- `radius-sm`: `6px` — 按钮、输入框、分段控件滑块、列表项选中背景
- `radius-md`: `10px` — 分组面板、拖放区、文件通知 Toast
- `radius-lg`: `12px` — 悬浮控制坞主条与展开子面板、Mac Popover 内部容器
- `radius-full`: `9999px` — 状态圆点、Switch 开关轨道、收起态边缘触发条

#### 阴影体系（极克制，仅用于真正悬浮层级）
- 平面窗体内容（主控台/设置页）：**无阴影（`none`）**，仅靠 `1px border.subtle` 与背景微色差区分层级。
- 悬浮控制坞与展开子面板：
  - Light：`0 8px 24px rgba(15, 23, 42, 0.12), 0 1px 3px rgba(15, 23, 42, 0.08)` + `1px solid border.default`
  - Dark：`0 12px 32px rgba(0, 0, 0, 0.45), 0 1px 2px rgba(0, 0, 0, 0.30)` + `1px solid border.default`

#### 动效时长与缓动（支持 `prefers-reduced-motion`）
| 动效场景 | 时长 | 缓动曲线 | 减弱动态效果回退 |
| :--- | :---: | :--- | :--- |
| 按钮悬停 / 开关切换 / 分段切换 | `120ms` | `ease-out` | 直接切换或 `80ms` 淡入淡出 |
| 控制坞触发条 → 展开控制条 | `180ms` | `cubic-bezier(0.16, 1, 0.3, 1)` | `100ms` 纯透明度渐变（零位移） |
| 控制坞子面板展开 / Toast 滑出 | `160ms` | `cubic-bezier(0.16, 1, 0.3, 1)` | `100ms` 纯透明度渐变 |
| 控制坞延时自动收起 | `150ms` | `ease-in` | `80ms` 淡出 |
| 向导步骤切换 | `200ms` | `cubic-bezier(0.22, 1, 0.36, 1)` | 立即切换 |

---

### 5.5 双端统一图标映射规范

- **风格统一**：全部采用单一轮廓线风格，Mac 端使用 Apple **SF Symbols**（`.regular` 字重，常规尺寸 `14–16pt`），Windows 端使用 **Lucide React**（`strokeWidth={1.75}`，常规尺寸 `15–16px`）。

| 语义功能 | macOS（SF Symbols） | Windows（Lucide React） |
| :--- | :--- | :--- |
| 显示与清晰度 | `display` | `Monitor` |
| 键位与输入 | `keyboard` | `Keyboard` |
| 双向文件互传 | `arrow.left.arrow.right` / `doc.badge.arrow.up` | `ArrowLeftRight` / `FileUp` |
| 一键切回 Windows | — | `AppWindow` |
| 保持不休眠 | `sun.max` / `cup.and.saucer` | `Sun` / `Coffee` |
| 双向剪贴板 | `doc.on.clipboard` | `Clipboard` |
| 设备配对 | `qrcode` / `link` | `QrCode` / `Link2` |
| 设置 | `gearshape` | `Settings` |
| 高级与诊断 | `wrench.and.screwdriver` | `Wrench` |
| 授权 / Pro 锁定 | `checkmark.seal` / `lock` | `BadgeCheck` / `Lock` |
| 打开文件夹 | `folder` | `FolderOpen` |
| 断开连接 | `power` / `bolt.slash` | `Power` / `Unplug` |

---

## 6. 跨端协议与界面联动核对表（Phase 2–4 开发对齐）

| 界面交互动作 | 底层协议 / 机制 | 严格 Free 门控行为（`SUNDECK_ENFORCE_LICENSE=1`） |
| :--- | :--- | :--- |
| 控制坞切换清晰度（`2x`/`1.5x`/`1x`） | WSS `remote_control_request(update: {display_scale_mode})` | 非 `1x` 档位返回 `LICENSE_PRO_REQUIRED`，控制坞自动回滚并展示轻提示 |
| 控制坞切换键位模式 | WSS `remote_control_request(update: {keymap_mode})` | `uu_office` 返回 `LICENSE_PRO_REQUIRED`；`mac_physical` / `bypass` 正常生效 |
| Mac 按 `Ctrl+Alt+K` / 改菜单栏开关 | Mac 主动广播 `remote_state_sync(reason: "host_changed")` | Windows 控制坞与主控台实时更新状态，零延迟漂移 |
| Mac 拖放/选择文件发给 Windows | WSS `file_offer` → Win HTTPS `GET /api/v1/files/download/<id>` → WSS `file_transfer_ack` | Free 严格门控下 Mac 端本地拦截提示 Pro，HTTP 端点返回 `403 LICENSE_PRO_REQUIRED` |
| Win 控制坞/主控台发文件给 Mac | HTTPS `POST /api/v1/files/upload`（沿用既有 4 GiB 流式上传） | Free 严格门控下返回 `403` 并温和引导激活 Pro |
| 控制坞点击“一键切回 Windows” | Win32 `ShowWindow(SW_MINIMIZE)` + `SetForegroundWindow`（零钩子） | 免费可用 |
| 主控台点击“连接我的 Mac” | 官方 Moonlight CLI 参数拉起无边框全屏会话（零修改 Moonlight） | 免费可用 |
