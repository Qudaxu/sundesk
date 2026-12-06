# SunDeck V1.0 商业化推进计划：从 MVP 原型到可内测/可售卖产品

> **文档状态**：已定稿（战略与核心交互已与产品负责人对齐）  
> **创建日期**：2026-11-30  
> **前置基线**：Milestone 1–4 MVP 已全量交付并完成双端真机验收（见 `docs/MILESTONE_4_HANDOFF.md`）  
> **文档用途**：作为跨会话、跨 Agent 持续开发的**主输入蓝图与上下文锚点**。任何接手后续阶段的会话，请先通读本文档及下方必读资料，严格按 `Phase 1 → Phase 2 → Phase 3 → Phase 4` 顺序单步推进。

---

## 0. 跨会话必读资料与不可逾越的红线

在任何阶段开始编码前，必须先核对以下文档：
1. `AGENTS.md` — GPL-3.0 隔离红线、依赖协议白名单、日志脱敏、Mac/Win 平台不变量。
2. `docs/SunDeck_PRD.md` — 产品定位、HiDPI 算法、B2 键位引擎、商业化分层。
3. `docs/PROTOCOL.md` 与 `packages/protocol-schemas/` — 现有跨端协议与 JSON Schema（Draft 2020-12）。
4. `docs/MILESTONE_4_HANDOFF.md` — 当前 MVP 完成态与既有测试基线。

### 强制红线（V1.0 改造期间严禁破坏）
- **GPL-3.0 严格隔离**：禁止在仓库或安装包中打包/修改/链接 Sunshine 或 Moonlight 的任何源码或二进制文件。**一键安装必须拉取官方上游发布渠道的原版安装包**（或通过 `winget` / 官方 Release URL 引导安装）。
- **依赖白名单**：新增依赖必须属于 `MIT` / `Apache-2.0` / `BSD-2-Clause` / `BSD-3-Clause` / `ISC` / `Zlib` / `BSL-1.0`。
- **Windows 端不变量**：严禁引入 `WH_KEYBOARD_LL` / `SendInput` / `SetWindowsHookEx` 或挂钩/子类化 `Moonlight.exe` 内部；所有对 Moonlight 窗口的操作仅限标准 Win32 窗口管理 API（如最小化、切换前台焦点、进程路径检测）与官方公开配置/命令行启动参数。
- **Mac 端不变量**：严禁破坏已验证的 `CGVirtualDisplay` 常驻进程所有权、`CGEventTap`（`.userInteractive` 独立线程、进程来源隔离、魔数 `0x53554E44` 防递归、防卡键释放）及 `sunshine.conf` 原子备份与替换机制。
- **回归基线不退化**：每个阶段交付时，Mac 端 `swift test`（当前基线 `SunDeckCoreTests` 60/60 + `SunDeckCLITests` 3/3）与 Windows 端 CTest（当前基线 39/39）必须 100% 通过并持续追加新用例。

---

## 1. 战略定调与 MVP 现状诊断

### 1.1 已确认的产品战略
1. **战略锚点：深耕“Mac 被控端生态”**
   - 核心价值载体是 **macOS 被控端（尤其是无头 Mac mini）** 的动态 HiDPI 无黑边虚拟屏、B2 键位引擎、光标防消失、防休眠与零门槛配置。
   - **V1.0 聚焦**：先把 **Windows 主控端 + Mac 被控端** 体验打磨到可对外内测、可商业化买断售卖的水准。
   - **V1.1 延伸（V1.0 完成后再启动）**：在 Mac 端内置轻量 Web/PWA 控制台，低成本赋能 iPad / iPhone / 安卓 / 鸿蒙 移动端控制 Mac mini 的剪贴板与文件传输。
   - **明确不做**：现阶段**不做“Mac 控制 Windows”**（架构重写成本高、竞争红海、会严重分散精力）。

### 1.2 MVP（M1–M4）已完成基线盘点
- **Mac 端 (`apps/mac-companion` & `apps/mac-cli`)**：
  - 动态 HiDPI 虚拟屏引擎（`Core/VirtualDisplay/`）+ Unix Socket IPC（`Core/IPC/`）+ 防休眠（`Core/Power/PowerAssertionManager.swift`）
  - B2 `CGEventTap` 键位映射引擎 + 光标防消失守护（`Core/Input/`）
  - TLS + 6 位 PIN 配对 + 双向剪贴板 + Win→Mac 文件上传接收（`Core/SyncServer/`）
  - Sunshine 配置读写与体检（`Core/Sunshine/`）+ Ed25519 离线授权（`Core/License/`）
  - 基础菜单栏与四步体检窗（`UI/SunDeckApp.swift`, `UI/OnboardingWindow.swift`, `UI/PairingWindow.swift`）
- **Windows 端 (`apps/win-companion`)**：
  - C++20 + Win32 + WebView2 壳层 + React 19 / TypeScript / Tailwind v4 前端（`frontend/src/App.tsx`, `bridge.ts`）
  - TLS Certificate Pinning + DPAPI 凭据与授权存储 + 双向剪贴板 + Win→Mac 文件上传（`src/sync/`, `src/clipboard/`, `src/license/`）
  - 只读 `FocusMonitor` + `MoonlightDetector` + 托盘 + 设置窗 + 右下角拖放胶囊（`src/hook/`, `src/ui/`）

### 1.3 当前 MVP 的四大“散装感”痛点（V1.0 必须根治）
1. **引导复杂且暴露底层工具**：用户仍需手动安装 Sunshine / Moonlight / Tailscale，甚至需要打开 Sunshine Web 配置页手动配置脚本或看懂 IPv6 / YUV 4:4:4 等极客术语，极度劝退普通用户。
2. **文件传输单向且交互反直觉**：仅支持 Windows → Mac；且 Windows 端 `DropPillWindow` 常驻右下角提示“拖放文件到 Mac”，在全屏远程 Mac 时既遮挡画面又完全违背直觉（此时用户身处 Mac 画面中，实际需要的是 **Mac → Windows**）。
3. **全屏远程缺少统一控制与切出手段**：设置分散在 Windows 设置页和 Mac 菜单栏中；全屏远程 Mac 时既没有快捷切回 Windows 的入口，也无法在不退出远程的情况下调整键位、清晰度、防休眠或收发文件。
4. **视觉粗糙、AI 味重**：两端界面堆砌信息、缺乏留白与视觉层级，缺少“小而美”原生工具的克制质感。

---

## 2. 已拍板的 V1.0 核心产品设计决策

### 决策 A：极致“傻瓜式”零配置引导（隐藏上游配置界面）
- **设计原则**：能用 CLI / 官方配置文件 / 本地 API 在后台完成的动作，**一律不让用户看到上游软件的配置页**；页面文案彻底去极客术语化，用“使用场景”替代“技术参数”。
- **文案映射表（示例）**：
  - ~~`启用 YUV 4:4:4 与高码率`~~ → **`办公 / 写代码（文字超清晰）`** vs **`影音 / 省流量（更流畅）`**
  - ~~`检测公网 IPv6 / 配置 Tailscale 100.x.y.z`~~ → **`就在家里同一 Wi-Fi`** vs **`在公司 / 外出远程连`**
  - ~~`注入 Sunshine global_prep_cmd`~~ → 后台静默自动完成，向导仅展示**“正在自动优化 Mac 远程画面…”**进度条
  - ~~`证书指纹 / 48100 端口 / 手动输入 IP`~~ → 默认仅展示**一键配对码 / 扫码**，高级参数折叠隐藏。

### 决策 B：右上角 UU 远程风格隐身式悬浮控制坞（Floating Dock）
- **载体**：位于 **Windows 端**（顶置无边框透明 WebView2 窗口，使用 `WS_EX_TOPMOST | WS_EX_TOOLWINDOW`，避免抢夺远程输入焦点）。
- **位置与触发**：**屏幕右上角**（对齐 UU 远程心智习惯）。
  - **收起态**：仅在右上角边缘呈现极细、低透明度的微弱触发条/小标签（不干扰 macOS 右上角控制中心与菜单栏操作）；
  - **展开态**：鼠标悬停至触发区域后平滑滑出主控制条，点击可展开紧凑控制面板；鼠标移开且无弹窗交互时延时自动收起隐身。
- **全屏叠加前提**：Windows 端自动将 Moonlight 配置为 **无边框全屏（Borderless Fullscreen）**，确保顶置控制坞稳定浮于远程画面之上。
- **统一收拢的能力矩阵（一站式控制 Mac + Win 两端）**：
  1. **显示与画质**：切换 Mac 动态 HiDPI 虚拟屏缩放档位（实时生效，无需断连）、画质场景切换（办公清晰 / 流畅模式，必要时一键重连生效）；
  2. **键位与输入**：切换 Mac B2 键位模式（UU 办公 / Mac 物理 / 直通）、一键暂停/恢复键位映射、光标防消失开关；
  3. **双向文件传输**：拖入或选择本地文件发往 Mac；查看从 Mac 发来的最新文件通知、下载进度及“一键打开文件夹”；
  4. **会话与系统控制**：**一键切回 Windows 桌面**（最小化/切出 Moonlight 窗口）、Mac 防休眠开关、断开远程连接、极简连接质量状态（仅显示“局域网直连 / 远程加速 + 延迟”）。

### 决策 C：真正双向文件传输（Mac → Win + Win → Mac）
- **移除违和常驻入口**：淘汰 `DropPillWindow` 在全屏远程时常驻右下角显示“拖放文件到 Mac”的设计；Win → Mac 入口收归至右上角悬浮控制坞及 Windows 主窗口。
- **Mac → Win 架构（零新开端口、零防火墙烦恼）**：
  - 复用现有已建立的 **WSS + TLS + Bearer Token + Cert Pinning** 通道；
  - 用户在 Mac 端发起发送（支持：拖放文件到 Mac 菜单栏图标/面板、菜单栏“发送文件到 Windows”选择器、或快捷键/Finder 快捷发送）；
  - Mac 端生成一次性短期下载令牌，通过 WebSocket 向已连接 Windows 客户端推送 `file_offer` 消息（含 `transfer_id`、`file_name`、`size_bytes`、`sha256`、`download_url`）；
  - Windows 端收到 `file_offer` 后，自动通过现有加密通道发起 `GET /api/v1/files/download/<transfer_id>` 流式拉取到本地 `%USERPROFILE%\Downloads\SunDeckInbox\`（临时文件 + SHA-256 校验 + 同名自动编号不覆盖 + 原子重命名）；
  - 传输完成在右上角控制坞弹出轻通知，支持一键打开文件所在目录。

### 决策 D：“小而美”的极简留白视觉语言
- 参考 **BetterDisplay / Raycast / Tailscale** 的克制工具美学：
  - 消除蓝紫渐变、霓虹阴影、卡片套卡片、满屏徽章与装饰性 Emoji；
  - 采用高留白、纯净中性底色（支持系统浅色/深色模式）、极细 `1px` 分割线、单一品牌主强调色；
  - 信息分层明确：未连接态极简（Mac = 极简菜单栏小窗；Win = 单页连接主控台），已连接态收归右上角控制坞，所有底层诊断与高级设置折叠隐藏。

---

## 3. 四阶段开发路线图与执行细节

> **执行铁律**：严格按 `Phase 1 → Phase 2 → Phase 3 → Phase 4` 顺序推进，每阶段单独闭环、独立验收并留下交接记录，禁止跨阶段混改。

---

### Phase 1：产品交互定稿与协议增量设计（Design & Spec Freeze）

**目标**：在不破坏现有代码的前提下，把“协议增量、信息架构、悬浮控制坞交互、零配置状态机、设计系统规范”全部写实定稿，消除后续编码返工。

#### 1.1 具体任务清单
1. **协议与 Schema 增量设计（更新 `docs/PROTOCOL.md` 与 `packages/protocol-schemas/`）**：
   - 新增 **远程控制指令消息（Win → Mac & Mac → Win 状态广播）**：
     - `remote_control_request` / `remote_state_sync`：支持 Win 控制坞查询并实时修改 Mac 端的 `keymap_mode`（`uu_office` / `mac_physical` / `bypass`）、`keymap_paused`、`cursor_guard_enabled`、`prevent_sleep_enabled`、`display_scale_mode`（如 `hidpi_2x` / `hidpi_1_5x` / `native_1x`）。
     - 严格遵循 `SUNDECK_ENFORCE_LICENSE=1` 下的能力门控校验。
   - 新增 **Mac → Win 文件下发协议**：
     - WS 下行消息 `file_offer`（`transfer_id`, `file_name`, `size_bytes`, `sha256`, `download_url`, `expires_at`）与进度/回执消息 `file_transfer_ack`；
     - HTTP 下载端点 `GET /api/v1/files/download/<transfer_id>`（Bearer 鉴权、支持流式传输、校验后自动清理临时令牌、单文件上限对齐 `4 GiB`）。
2. **交互信息架构（IA）与页面清单定稿**：
   - 梳理并裁撤现有冗余页面，输出清晰的界面结构图：
     - Mac 端：菜单栏极简 Popover、首次零配置向导窗、折叠式高级设置窗；
     - Win 端：单页主控台（设备状态 + 一键连接 + 历史文件）、首次零配置向导窗、右上角隐身式悬浮控制坞（收起态/展开条/子面板）、折叠式高级设置窗。
3. **“小而美”设计规范定稿**：
   - 确定色板（Light/Dark 语义 Token）、字号与间距体系、圆角与动效参数、去术语化文案词典。

#### 1.2 阶段交付物与 DoD
- [x] 更新后的 `docs/PROTOCOL.md` 与新增/更新的 JSON Schema 文件（通过 schema 校验，10/10 Schema & 38/38 报文 100% 通过）。
- [x] 新建 `docs/V1_UX_AND_DESIGN_SPEC.md`（包含页面 IA、右上角控制坞状态机、修订后的非对称零配置向导流程图、视觉 Token 与文案词典）。
- [x] 经产品负责人审阅确认（D1–D6 全部拍板冻结，详见 `docs/V1_PHASE1_HANDOFF.md`），正式解冻 Phase 2 编码。

---

### Phase 2：双向文件传输 + 右上角悬浮控制坞 + 遥控闭环

**目标**：彻底解决“操作逻辑不合理”的三大痛点，让远程办公过程中的所有高频操作在右上角控制坞里丝滑闭环。

#### 2.1 Mac 端开发任务 (`apps/mac-companion`)
1. **远程控制服务端 (`Core/SyncServer/SyncServer.swift` 等)**：
   - 接入 `remote_control_request`，桥接调用 `MacInputInterceptor`（切换键位模式/暂停/光标守护）、`PowerAssertionManager`（切换防休眠）、`VirtualDisplayManager`（动态切换当前虚拟屏缩放档位）；
   - 当 Mac 本机状态变更（如快捷键 `Ctrl+Alt+K` 切了模式）时，主动通过 WS 广播 `remote_state_sync` 同步给 Windows 控制坞，保持两端状态永远一致。
2. **Mac → Win 文件发送端 (`Core/SyncServer/FileDownloadSender.swift` 新建 + `SyncServer.swift`)**：
   - 管理待发送文件队列与一次性 `transfer_id`（短期有效、不复制大文件，直接流式读取原路径并计算 SHA-256）；
   - 实现 `GET /api/v1/files/download/<transfer_id>` 流式响应；
   - 在 Mac 菜单栏及快捷键/拖放入口提供“发送文件到 Windows”触发能力。

#### 2.2 Windows 端开发任务 (`apps/win-companion`)
1. **协议与同步层 (`src/sync/`)**：
   - `ProtocolMessages.{hpp,cpp}`、`SyncClientService.{hpp,cpp}`、`SyncHttpClient.{hpp,cpp}` 接入 `remote_control_request` / `remote_state_sync` 与 `file_offer` 流式下载落盘（临时文件 + SHA-256 校验 + 同名不覆盖 + 原子重命名至 `%USERPROFILE%\Downloads\SunDeckInbox\`）。
2. **右上角隐身式悬浮控制坞 (`src/ui/FloatingDockWindow.{hpp,cpp}` 新建 + 前端控制坞视图)**：
   - 替代原右下角常驻的 `DropPillWindow`（移除全屏时违和的“拖放文件到 Mac”常驻提示）；
   - 实现右上角边缘热区探测 + 平滑展开/自动收起状态机；
   - 窗口属性采用 `WS_EX_TOPMOST | WS_EX_TOOLWINDOW`（收起态极低干扰、展开态精准响应点击与文件拖放）；
   - 仅在检测到 Moonlight 远程会话活跃（或用户主动呼出）时激活悬浮控制坞，本地未远程时自动隐藏不打扰桌面。
3. **一键切回 Windows 桌面 (`src/hook/MoonlightDetector.{hpp,cpp}` 或独立窗口辅助模块)**：
   - 使用标准 Win32 API 定位 `Moonlight.exe` 主窗口并执行最小化/切出前台操作（严格不注入、不 hook），点击控制坞“切回 Windows”按钮即可瞬间回到本地桌面；同时在托盘/主界面支持一键切回远程。

#### 2.3 阶段 DoD（验收标准）
- [ ] Mac `swift test` 新增远程控制指令、状态广播、`file_offer` 与流式下载单测并 100% 通过。
- [ ] Windows Catch2 新增 `file_offer` 流式下载校验、同名防覆盖、远程状态解析单测并 100% 通过。
- [ ] **真机实测闭环**：
  - 全屏（Borderless）远程 Mac 时，鼠标移至右上角可稳定呼出控制坞，移开自动隐藏；
  - 在控制坞内切换 Mac 键位模式、防休眠、虚拟屏缩放立即生效且两端状态同步；
  - 在 Mac 桌面把文件发送给 Windows，几秒内流式落盘到 Windows 下载目录并在控制坞弹出“打开文件夹”提示；
  - 点击“切回 Windows”可立即返回本地桌面，无卡键、无黑屏。

---

### Phase 3：零配置“傻瓜式”引导与官方依赖自动装配

**目标**：让从未听过 Sunshine / Moonlight / Tailscale 的普通用户，拿到 SunDeck 后跟着极简引导点几下即可自动装好、配好、连上，全程不接触底层软件的配置界面。

#### 3.1 Mac 端零配置向导与自动化 (`apps/mac-companion`)
1. **官方依赖引导安装器 (`Core/Setup/DependencyInstaller.swift` 新建)**：
   - **Sunshine**：检测 `/Applications/Sunshine.app` 或 CLI 路径；未安装时从官方 GitHub Release 获取最新签名原版安装包（`.pkg`/`.dmg`）并自动拉起安装，实时轮询安装完成自动进入下一步（遵守 GPL-3.0 红线，绝不内置二进制）。
   - **Tailscale（仅在用户选择“外出/跨网远程”时触发）**：检测已安装状态；未安装时一键拉取官方原版安装包并拉起登录页，轮询 `tailscale status --json` 获取在线状态与 Tailscale IP。
2. **Sunshine 全自动静默配置 (`Core/Sunshine/SunshineConfigManager.swift` 增强)**：
   - 首次初始化检测：若 Sunshine 尚未设置管理凭据，通过官方 CLI（`sunshine --creds <user> <pass>`）自动生成随机高强度本地凭据并存入 macOS Keychain（严禁写入明文日志），彻底跳过 Sunshine Web 首次注册页；
   - 自动注入 `Prep Commands`（`sundeck-cli session start/stop`）与用户所选场景预设（“办公清晰”= YUV 4:4:4 + 推荐参数，“流畅省流”= 常规参数），所有修改严格执行 `sunshine.conf.bak` 原子备份 + 临时文件 `fsync` + `rename(2)`；
   - **权限引导优化**：对系统无法绕过的“屏幕录制”和“辅助功能”权限，提供清晰图示 + 直达系统设置的按钮 + 自动轮询状态（勾选完立刻亮绿灯跳下一步）。
   - **一键配对整合**：Moonlight 与 Sunshine 的 PIN 配对尽量通过 SunDeck 调用本地 Sunshine REST API 代为提交，用户无需打开 `https://localhost:47990`。

#### 3.2 Windows 端零配置向导与 Moonlight 接管 (`apps/win-companion`)
1. **官方依赖一键安装器 (`src/setup/DependencyInstaller.{hpp,cpp}` 新建)**：
   - **Moonlight**：优先检测已有路径（复用 `MoonlightDetector`）；未安装时优先调用 `winget install --id MoonlightGameStreamingProject.Moonlight -e` 一键安装官方原版，若环境无 `winget` 则自动下载官方 GitHub Release 原版安装器并拉起，轮询安装完成。
   - **Tailscale（按需）**：同上，仅在跨网场景触发 `winget` / 官方安装器安装，引导登录同一账号后自动读取 `tailscale status --json` 发现 Mac 节点。
2. **Moonlight 静默最佳配置与一键启动 (`src/setup/MoonlightConfigurator.{hpp,cpp}` 新建)**：
   - 在写入配置前对 Moonlight 注册表项（`HKCU\Software\Moonlight Game Streaming Project\Moonlight`）做只读检测与安全备份；
   - 一键写入最佳办公配置：**无边框全屏（Borderless，保障右上角控制坞完美叠加）、开启“捕获系统快捷键”、对齐画质/帧率/YUV 4:4:4 预设**；
   - 实现 SunDeck 主界面的**“一键连接 Mac”**按钮：直接通过 Moonlight 官方 CLI 参数拉起串流会话，用户无需手工打开 Moonlight 主界面。

#### 3.3 鼠标跟手度与低延迟配置级优化（双端自动装配）
在不修改 Sunshine / Moonlight 上游源码、不突破 GPL-3.0 合规红线的前提下，将以下经调研验证的配置级低延迟调优直接固化进 Phase 3 的双端自动装配（`SunshineConfigManager` 与 `MoonlightConfigurator`），在首次零配置向导中默认生效并保留安全回退：
1. **高刷链路优先对齐（120fps 档位）**：
   - Windows 端 `MoonlightConfigurator` 检测主显示器原生刷新率；若显示器支持 `≥120Hz`（且用户处于局域网或高带宽场景），自动将 Moonlight 默认串流帧率设为 **120fps**（单帧间隔由 16.7ms 降至 8.3ms），否则严格对齐显示器原生刷新率（如 60fps），避免帧率失配导致的微卡顿。
   - Mac 端验证 `CGVirtualDisplay` 在 120Hz 模式下的实际生效状态（配合 `HiDPICalculator` 透传 `SUNSHINE_CLIENT_FPS`），确保端到端不意外回退至 60Hz。
2. **Moonlight 低延迟鼠标与渲染缓冲预设**：
   - 默认开启 **“为远程桌面优化鼠标（Optimize mouse for Remote Desktop instead of games）”**：切换为绝对坐标映射，避免相对位移叠加 macOS 非线性加速曲线造成的发飘感；同时保持默认隐藏客户端冗余光标（避免与官方 Sunshine 视频流内嵌光标重叠产生双光标）。
   - 默认优化显示缓冲：自动关闭 **V-Sync** 与 **Frame Pacing**（消除 1–2 帧即 16.7–33.3ms 的客户端排队延迟），并在折叠式“高级与诊断”中保留用户手动开启选项，以兼容个别画面撕裂敏感场景。
3. **YUV 4:4:4 硬解门控（防止静默回退 CPU 软解）**：
   - 在写入“办公清晰（YUV 4:4:4）”预设前，通过硬件能力检测（或首连诊断引导）确认当前 Windows GPU 支持 HEVC 4:4:4 硬件解码；若不支持硬解，自动安全降级为高码率硬件解码模式（YUV 4:2:0），避免静默回退 CPU 软解导致解码耗时飙升至 15–35ms、拖垮鼠标跟手度。
4. **Mac 端 VideoToolbox 实时零缓冲编码强制就绪**：
   - `SunshineConfigManager` 在静默配置阶段强制补齐并校验 `encoder = videotoolbox`、`vt_realtime = enabled`、`hevc_mode = 3`（遵循原子备份 `sunshine.conf.bak` + `fsync` + `rename(2)`），确保宿主机侧走最低延迟硬件编码通道。
5. **一键延迟自检提示（折叠在高级诊断）**：
   - 在诊断说明中引导用户通过 Moonlight `Ctrl + Alt + Shift + S` 快速核验 `Video decoder`（硬解）、`Decoding time`（<3ms）、`Network latency` 与 `Incoming FPS`（是否跑满目标帧率），便于排查 Wi-Fi 抖动或解码瓶颈。

#### 3.4 阶段 DoD（验收标准）
- [ ] 全新干净环境（未装 Sunshine / Moonlight / Tailscale）实测：
  - Mac 端从打开 SunDeck 到 Sunshine 安装、凭据初始化、脚本与画质注入、权限就绪全程**零打开 Sunshine Web 界面**；
  - Windows 端从打开 SunDeck 到 Moonlight 安装、最佳参数写入、输入配对码、点击“连接 Mac”进入无边框全屏远程全程**零打开 Moonlight 设置页**；
  - 局域网用户全程不出现 Tailscale/IPv6 字样；跨网用户仅需登录一次 Tailscale 账号即可自动发现 Mac 并连入。
- [ ] 所有配置写入均有原子备份与失败安全降级测试（新增 Mac `swift test` 与 Win Catch2 单测）。

---

### Phase 4：“小而美”全端 UI 视觉重做与商业化内测发版准备

> 2026-12-06 用户确认 Mac 与 Windows 端实机体验验收完成。自动化结果、验收包及正式授权与发布检查见 [Phase 4 验收记录](./V1_PHASE4_HANDOFF.md)。

**目标**：按 Phase 1 定稿的极简留白设计系统，彻底重构 Mac 与 Windows 视觉呈现，消除“散装感”和“AI 味”，并补齐发版前最后几项商业化收口项。

#### 4.1 视觉重构范围
1. **Mac 端 (`apps/mac-companion/UI/`)**：
   - 重写菜单栏 Popover（极简紧凑、原生 macOS 毛玻璃与语义色、高频开关一目了然 + 快速拖放文件发给 Windows）；
   - 重写零配置向导窗与极简设置窗（标准 macOS 左侧栏/分组卡片风格，把端口、日志路径、诊断工具收进“高级与诊断”）。
2. **Windows 端 (`apps/win-companion/frontend/`)**：
   - 重构主控台为极简单页设计（大留白、清晰设备在线状态、醒目的“连接我的 Mac”主按钮、极简最近互传文件列表、折叠高级设置）；
   - 精修右上角悬浮控制坞的微动效、透明质感、浅深色适配与高 DPI 缩放（100% / 125% / 150% / 200% 均锐利无模糊）；
   - 重构零配置向导界面，确保与 Mac 端设计语言高度统一。

#### 4.2 商业化内测发版前收口检查清单
- [ ] **授权系统正式化**：替换双端占位 Ed25519 公钥为正式生产公钥（生产私钥离线冷存储，严禁入库）；补齐 Windows 客户端在 `SUNDECK_ENFORCE_LICENSE=1` 下的本地友好引导预拦（见 `MILESTONE_4_HANDOFF.md` §6.2）。
- [ ] **日志与隐私复核**：全量回归日志脱敏测试，确认 Sunshine 凭据、Bearer Token、PIN、License Key、剪贴板敏感内容 100% 脱敏。
- [ ] **分发与打包验收**：
  - Mac 端：`SunDeck.app` DMG 打包 + Apple Developer ID 签名与公证（Notarization）预演；
  - Windows 端：正式安装程序打包（含动态 `WebView2Loader.dll` 与前端静态资源），干净 Win11 虚拟机冷启动安装验证。
- [ ] **种子用户盲测（5–10 人）**：不提前教学，观察真实用户首次安装、配对、办公与双向传文件全流程，收集卡点做最后一轮微调即可对外发售。

### Phase 4 后统一遗留收口专项（不打乱 Phase 1–4 节奏）

> **执行顺序约定**：`Phase 1 → Phase 2 → Phase 3 → Phase 4` 按原计划主线依次推进完毕后，再统一处理各阶段保留的非阻断遗留项与跨网优化专项，不提前插队打乱 Phase 4 开发节奏。

- 详细方案见 [V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md](./V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md)，涵盖：
  - **跨网串流、热点弱网优化与双向漫游专项**（结合不互通双子网 + Tailscale 与手机热点环境做控制变量实测、三级链路感知与弱网自适应档、IPv6 直连优先、Moonlight 缓存地址双向漫游刷新，以及对比 UU 远程体验的中继加速选型评估）；
  - **Phase 2 / Phase 3 历史非阻断遗留项统一清零**（Mac 离线时 Win 解除配对偶发 `0xc0000409`、干净 macOS 首次初始化与全新 4 位 PIN 复录、可互通跨子网、120Hz + HEVC 4:4:4 硬件自检及悬浮坞细节打磨）。

---

## 4. 跨会话协作规范（写给未来的每个开发会话）

1. **接手前**：先读本文档对应 Phase 章节 + `AGENTS.md` + 上一阶段的 `HANDOFF` 文档，确认当前 git 状态与测试基线全绿。
2. **开发节奏**：每个 Phase 拆分为明确的细粒度子任务（`协议/核心逻辑 → 单测 → UI/联调 → 真机验收`），严禁跳过单测直接改 UI。
3. **交接产物**：每个 Phase 完成后，在 `docs/` 下产出对应的简明交接记录（例如 `docs/V1_PHASE1_HANDOFF.md` 或直接在对应文档勾选 DoD 并记录变更文件与验收结果），确保下一会话零上下文损耗接力。
4. **随时止损**：若某项自动化能力（如特定系统版本下的 `winget` 或 Moonlight 注册表键位变化）实测存在边界问题，必须先记录实测证据并设计清晰的降级路径（如自动打开官方下载页并高亮提示），绝不静默吞错或破坏用户已有配置。
