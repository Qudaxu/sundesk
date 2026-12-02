# SunDeck Post-V1.0 专项探索计划：合规前提下的“0ms 本地硬件光标”PoC 与演进路线

> **文档状态**：待执行（规划于 V1.0 商业化路线图 Phase 1–4 全部交付验收之后启动）  
> **前置依赖**：`docs/V1_COMMERCIAL_ROADMAP.md`（V1.0 闭环完成）、`docs/MILESTONE_2_INPUT_RESEARCH.md`（macOS 光标机制实测基线）  
> **核心目标**：在严格遵守 `AGENTS.md` 合规红线（不修改、不打包 Sunshine / Moonlight 源码与二进制）的前提下，探索能否通过 **SunDeck 双端伴侣 + 现有加密 WSS 通道** 复刻 UU 远程 / Parsec 级别的 **0ms 本地硬件光标 + 动态光标形态同步** 体验。

---

## 1. 背景与问题定义

在 V1.0 阶段，通过 Phase 3 的配置级优化（120fps 高刷对齐、关闭 V-Sync/Frame Pacing、绝对坐标模式、YUV 4:4:4 硬解门控、VideoToolbox 实时编码），可以将 Sunshine + Moonlight 链路的端到端视频流延迟压缩至约 **15–25ms**，大幅改善鼠标粘滞感。

但该路线仍存在 **GameStream 协议级天花板**：
- 官方 Sunshine 在 macOS 上通过 `ScreenCaptureKit` 采集画面时，默认将系统光标直接烘焙进视频帧（无 `hide_cursor` / `showsCursor = false` 公开配置项）。
- 官方 Moonlight（GameStream 协议）无独立的光标位图/热点带外通道。
- 因此用户看到的仍是视频流里的延迟光标；若在 Windows 端强行显示本地光标（如 `Ctrl + Alt + Shift + C`），则会出现“本地快光标 + 视频慢光标”的**双光标拖尾**。

**本计划旨在解决的唯一核心命题**：  
能否在不修改 Sunshine / Moonlight 的前提下，打通以下闭环？
1. **被控端（Mac）**：远程会话期间让视频流中**不再出现可见的宿主机光标**（且不影响应用 hover、点击与输入法焦点）。
2. **传输层（SunDeck WSS）**：Mac 端实时监听系统光标形态变化（箭头、工字 I-beam、手形、缩放双向箭头、热点坐标、显隐状态），通过现有 TLS + Bearer Token 加密 WebSocket 通道以极低开销下发。
3. **控制端（Windows）**：在 Moonlight 处于前台且绝对坐标模式激活时，以 **0ms 延迟** 渲染 Windows 原生硬件光标，并根据 Mac 下发的形态实时切换光标外观。

---

## 2. 强制合规红线与平台不变量（不可逾越）

执行本计划的所有探针与原型代码必须严格遵守 `AGENTS.md`：
1. **严禁触碰 GPL-3.0 源码/二进制**：不得下载、修改、重编译、静态/动态链接或分发修改版 Sunshine / Moonlight，也不得对 `Moonlight.exe` 或 `Sunshine` 进程进行 DLL 注入、函数 Hook 或窗口子类化。
2. **Windows 端严格进程边界**：严禁引入 `WH_KEYBOARD_LL`、`WH_MOUSE_LL`（如涉及系统级鼠标钩子需重新评估边界）、`SendInput`；优先探索标准 Win32 光标/透明点击穿透层或与 Moonlight 官方“显示本地光标”模式协作的非侵入方案。
3. **Mac 端安全与可恢复性**：任何修改 macOS 光标状态或渲染行为的实验，必须在会话结束、SunDeck 异常退出、切回本机物理鼠标操作时 **100% 瞬时无残留恢复**，严禁导致本机物理鼠标隐身或卡死。
4. **依赖白名单**：所有新增依赖严格限定于 `MIT` / `Apache-2.0` / `BSD-2-Clause` / `BSD-3-Clause` / `ISC` / `Zlib` / `BSL-1.0`。

---

## 3. 分阶段验证路线（先攻最高风险卡点，Go / No-Go 门控）

> **执行原则**：最大技术不确定性在 **Stage 1（Mac 端无侵入隐藏宿主机光标）**。必须先用最小独立探针验证 Stage 1；若 macOS 15+ SIP 环境下无法安全稳定实现，则**立即止损（No-Go）**，不盲目投入 Stage 2/3 开发，转为 Stage 4（跟踪上游开关）。

---

### Stage 1：Mac 端宿主机光标“隐身”可行性探针（最高风险，Go/No-Go 门控）

**目标**：验证在 macOS 15+（开启 SIP、官网 DMG + Developer ID 公证分发场景）下，不修改 Sunshine，能否让 Sunshine 的 `ScreenCaptureKit` 采集画面里不显示 Mac 光标，同时保持正常点击、hover、文字选区与本机物理鼠标零误伤。

#### 1.1 候选技术探针清单（按优先级逐一真机实测）
1. **探针 P1（私有/底层透明光标覆盖评估）**：
   - 验证在辅助功能权限 + 后台连接属性下，是否能将系统级光标图像替换为 `1×1` 全透明图，并在检测到本机物理鼠标事件（`eventSourceUnixProcessID == 0`）时毫秒级恢复原生光标。
   - **重点核验**：macOS 15+ 是否因进程隔离阻止后台进程覆盖前台应用（如 Chrome / VS Code / Finder）的自定义光标切换（参考 `MILESTONE_2_INPUT_RESEARCH.md` §5.2 中 `C1/C2/D1` 的历史失败经验，避免重复踩坑）。
2. **探针 P2（利用 macOS 原生 `Obscure` 隐藏机制的逆向利用评估）**：
   - 已知现象（M2 实测）：macOS 文本输入会触发系统级光标隐身（`CGCursorIsVisible() == false`），且 Sunshine 注入的 `CGEventPost` 鼠标移动**不会解除该隐藏**（直到触发 Dock 或物理鼠标）。
   - **探索假设**：验证是否能在远程会话启动时安全触发一次受控隐藏态（同时关闭 `CursorVisibilityGuard` 的自动唤醒），观察：
     - Sunshine 采集的画面中光标是否确实完全消失；
     - 在光标隐藏态下，跨应用移动鼠标、hover 按钮、拖拽选中文字、点击菜单栏、切应用时，光标是否持续保持隐藏还是会被某些 App 重新唤醒（若频繁闪现则不可用）；
     - 切回物理鼠标时是否天然自动恢复（物理鼠标硬件事件本身即可解除隐藏，天然防卡死）。
3. **探针 P3（上游官方能力核查）**：
   - 核查届时最新官方版 Sunshine（macOS）是否已在 `sunshine.conf` 中新增 `capture_cursor` / `hide_cursor` / `showsCursor` 相关配置项。若有，则直接采用官方配置，跳过 P1/P2，判定为 **强 Go**！

#### 1.2 Stage 1 Go / No-Go 判定标准
- **Go 条件（全部满足）**：
  1. 在 Finder、Chrome、VS Code、终端、系统设置 5 类典型应用中连续操作 10 分钟，视频流中宿主机光标 **0 闪烁、0 复现**；
  2. Hover 高亮、文字框选、拖拽窗口、右键菜单、中文输入法选词 **100% 正常**；
  3. 动一下 Mac 本机物理鼠标或退出远程会话后，Mac 原生光标 **100% 立即恢复**；
  4. 与现有 B2 `CGEventTap` 键位映射无冲突。
- **No-Go 处理**：若 P1/P2/P3 均不满足，则**立刻终止 Stage 2/3 编码**，记录实测证据归档，转入 Stage 4 长期跟进官方 Sunshine 上游进展。

---

### Stage 2：Mac 端光标形态采集与 SunDeck WSS 带外同步协议

> 仅在 Stage 1 判定 **Go** 后启动。

#### 2.1 Mac 端光标形态监听 (`apps/mac-companion`)
- 研究并验证在后台稳定获取当前系统光标形态及热点（Hotspot）的机制：
  - 优先评估 `NSCursor.currentSystem` / CoreGraphics 光标位图与 Seed 变更检测（仅在光标 Seed ID 变化时读取，避免轮询浪费 CPU）。
  - 分类优化：
    - **标准系统光标**（Arrow / IBeam / PointingHand / ResizeLeftRight / ResizeUpDown / Crosshair / OpenHand / ClosedHand / NotAllowed）：仅发送枚举 ID（< 50 字节），Windows 端直接映射到原生系统光标，零位图传输开销。
    - **自定义光标**（如 Photoshop / Figma / IDE 专用光标）：提取 RGBA 位图 + 热点 `(x, y)` + 缩放因子，按内容 Hash 去重缓存，通过 WSS 下发。

#### 2.2 协议增量（更新 `docs/PROTOCOL.md` 与 `packages/protocol-schemas/`）
- 新增下行 WS 消息 `cursor_shape_update`：
  - `seq` / `seed_hash`：用于去重与乱序丢弃；
  - `visible`（bool）：当前光标显隐状态；
  - `preset`（可选标准光标枚举）：零延迟匹配 Windows 原生光标；
  - `bitmap_rgba_base64` + `width` + `height` + `hotspot_x` + `hotspot_y` + `scale`（仅自定义光标且客户端未命中缓存时携带）。
- 严格遵循 `AGENTS.md`：通过 JSON Schema (Draft 2020-12) 校验，日志中禁止打印原始大位图。

---

### Stage 3：Windows 端 0ms 本地硬件光标协作方案 (`apps/win-companion`)

> 仅在 Stage 1 & Stage 2 验证通过后启动。

#### 3.1 技术路线选型（严守不 Hook/不注入 `Moonlight.exe` 红线）
由于不能子类化或注入 `Moonlight.exe`，需在以下两条合规路径中选型并实测验证：
- **路径 W1（首选：与 Moonlight 官方本地光标模式协作）**：
  - 调研 Moonlight Windows 客户端在“Optimize mouse for Remote Desktop”模式下开启本地光标时的光标形态行为（`Ctrl + Alt + Shift + C` / 官方配置项），确认外部进程是否可通过合法方式协作，或是否仅能显示默认箭头。
- **路径 W2（透明无边框点击穿透光标层 — 仅当 W1 无法换形态时评估）**：
  - 验证在无边框全屏（Borderless Fullscreen）下，使用独立的高刷顶置点击穿透窗口（`WS_EX_TOPMOST | WS_EX_TRANSPARENT | WS_EX_LAYERED | WS_EX_NOACTIVATE`）渲染同步光标的延迟与帧率表现（注意：需与原生硬件光标对比延迟，若引入明显合成延迟则不值得上线）。
- **场景自动回退机制**：
  - 当用户切换到游戏相对位移模式（`Ctrl + Alt + Shift + M`）或离开 Moonlight 窗口焦点（通过只读 `FocusMonitor` 感知）时，立即停用同步光标并恢复正常状态。

---

### Stage 4：上游生态跟踪与低成本对接预案（持续执行）

无论 Stage 1 PoC 结果如何，持续跟踪以下两个上游演进节点：
1. **LizardByte/Sunshine（macOS `SCCapture`）**：跟踪是否合入“隐藏宿主机捕获光标（`SCStreamConfiguration.showsCursor = false`）”配置项；一旦上游正式发布，SunDeck 可在 `SunshineConfigManager` 中零成本开启，直接解锁稳定的 Stage 2/3。
2. **Moonlight（`moonlight-qt`）**：跟踪官方是否合入社区长期讨论的“Out-of-Band Cursor / 带外光标协议”支持；若上游原生打通，则 SunDeck 无需重复造轮子，直接通过 `MoonlightConfigurator` 自动启用即可。

---

## 4. 风险矩阵与底线约束

| 风险项 | 影响程度 | 应对策略 |
| :--- | :--- | :--- |
| **macOS 15+ SIP 严格隔离，后台进程无法稳定隐藏全局光标** | 高 | Stage 1 设为硬性 Go/No-Go 门控，不通过则立刻止损，不进入研发浪费 |
| **隐藏宿主机光标后，用户本地插上物理鼠标看不见指针** | 严重 | 必须监听 `srcPID == 0` 物理输入事件与会话结束事件，实现毫秒级自动恢复；默认作为“实验性功能”开关提供 |
| **WSS 传输自定义光标位图引起带宽或 CPU 波动** | 中 | 标准系统光标走枚举 ID；自定义光标按 Hash 缓存 + 仅在 Seed 变化时发送 + 限频（≤60Hz） |
| **Windows 端无法在不 Hook Moonlight 的前提下接管系统硬件光标形态** | 高 | 严格遵守 `AGENTS.md` 不 Hook `Moonlight.exe`；若合规方案无法做到比原生硬件光标更好的体验，宁可不上，等待上游官方协议支持 |

---

## 5. 预期交付物（启动本计划后）

1. `Stage 1` 独立真机探针脚本与实测报告（明确给出 **Go** 或 **No-Go** 结论及录屏/日志证据）。
2. 若 **Go**：
   - 更新 `docs/PROTOCOL.md` 与 `packages/protocol-schemas/cursor.schema.json`；
   - Mac 端光标隐身控制与形态同步模块 + `swift test` 单测；
   - Windows 端本地光标形态同步模块 + Catch2 单测；
   - 双端真机对比实测报告（与 UU 远程盲测对比延迟、闪烁率、切应用稳定性与物理鼠标恢复可靠性）。
