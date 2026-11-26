# SunDeck Milestone 1 实现计划：Mac 端动态虚拟屏引擎 + `sundeck-cli` 联动

> **状态**：✅ 已完成并真机验收通过（DoD #1–#4）  
> **关联规范**：[AGENTS.md](../AGENTS.md)、[SunDeck_PRD.md](./SunDeck_PRD.md)（§6.1 & §7 Milestone 1）、[PROTOCOL.md](./PROTOCOL.md)（§2）、[ipc.schema.json](../packages/protocol-schemas/ipc.schema.json)

---

## 1. 目标与范围边界

在 macOS 环境下落地 **Milestone 1（核心验证）**，打通“Sunshine `Prep Commands` 触发 `sundeck-cli` → 本地 Unix Domain Socket NDJSON IPC → 常驻 `SunDeck Mac App` 动态创建/销毁 HiDPI 虚拟屏并切换主屏”完整闭环，同时提供本地模拟联调脚本与单元测试。

- **包含范围**：
  - `apps/mac-companion`：SwiftPM 工程、`Bridge/CGVirtualDisplayPrivate.h` 私有 API 桥接、HiDPI 自适应计算引擎、主屏原点切换与多物理屏拓扑恢复、Unix Domain Socket IPC 服务端、30 秒无活跃推流防黑屏守护、最小 `MenuBarExtra` 菜单栏 App、结构化日志（`~/Library/Logs/SunDeck/`）。
  - `apps/mac-cli`：极简 Swift CLI（`sundeck-cli`），读取 Sunshine 环境变量、3000ms 超时发送 NDJSON 请求后立即退出（默认 Fail-open 降级，支持 `--strict`）。
  - `scripts/test-m1-mac.sh`：本地端到端模拟测试脚本（不依赖真机 Sunshine 即可完成 DoD #1/#2/#3 与降级策略自动化验证）。
- **暂不包含（留待后续 Milestone）**：剪贴板同步（`SyncServer`）、HTTP 文件上传、Onboarding 体检向导、`sunshine.conf` 修改写入（M3/M4）、Ed25519 License 模块（M4）、完整 IOKit 防休眠断言（M4，本阶段 IPC 响应先返回 `power_assertion_active: false`）。
- **开源合规红线**：零 Sunshine/Moonlight 源码或库引用；Milestone 1 不引入任何第三方包（纯系统框架：`Foundation`、`SwiftUI`、`AppKit`、`CoreGraphics`、`Darwin`、`Security`）。

---

## 2. 已确认决策（Confirmed Decisions）

1. **Unix Domain Socket 路径（已确认）**：
   - 默认严格采用 PRD 标准路径：`~/Library/Application Support/SunDeck/sundeck.sock`（父目录权限 `0700`、Socket 文件权限 `0600`）。
   - 支持通过环境变量 `SUNDECK_SOCKET_PATH` 覆盖（便于隔离测试或自定义路径）。
2. **CoreGraphics 私有 API 零链接错误策略（已确认）**：
   - 由 `Bridge/CGVirtualDisplayPrivate.h` 声明 `CGVirtualDisplayDescriptor`、`CGVirtualDisplayMode`、`CGVirtualDisplaySettings`、`CGVirtualDisplay` 与公开包装类 `SDVirtualDisplayHandle` / `SDVirtualDisplayModeSpec`。
   - `Bridge/CGVirtualDisplayBridge.m` 通过 `NSClassFromString(...)` 运行期解析私有类，确保现代 macOS SDK + SwiftPM 零链接错误（无需 `-undefined dynamic_lookup`）。
3. **M1 与 M4 边界（已确认）**：
   - `Core/Power/`（IOKit 防休眠断言）保留至 Milestone 4；Milestone 1 中 IPC 响应 `power_assertion_active` / `power_assertion_released` 固定返回 `false`。
4. **本地 Sunshine 联调与守护适配（已确认）**：
   - `SunshineWatchdog` 完整实现本地 Sunshine Web/REST API（`https://127.0.0.1:47990`）轮询 + 无凭据时降级进程存活检测 + 30 秒超时处理；支持 `SUNDECK_WATCHDOG_TIMEOUT_SECONDS` 与 `SUNDECK_DISABLE_WATCHDOG=1`；菜单栏手动测试屏默认关闭 Watchdog（`enableWatchdog: false`），避免未启动 Sunshine 时被误回收。
5. **常驻待命虚拟屏 + 原地 `applySettings:` 动态切分辨率（真机联调确认）**：
   - 官方 macOS 版 Sunshine（`AVCaptureScreenInput`）在启动时会缓存当前在线显示器的 OpenGL（`CGL`）渲染器掩码；若在 Sunshine 运行后再热插拔新 `CGDirectDisplayID`，会触发 `CGLChoosePixelFormat() returned NULL` 零帧死锁并导致 10 秒后崩溃（`Fatal: Hang detected!`）。
   - 因此默认启用**常驻待命模式**（`persistentStandby = true`，可通过 `SUNDECK_PERSISTENT_DISPLAY=0` 切回按需销毁模式）：
     - `SunDeckMacCompanion` 启动即预创建 1 块画布上限为 `6144×3840`（若受限回退 `3840×2880`）、默认待命 `1920×1080 @ 60Hz` 的 `SunDeck Virtual Display`（建议启动顺序：**先启 `SunDeckMacCompanion`，再启 `Sunshine`**）。
     - `session_start` 时保留同一 `display_id` 与 OpenGL 掩码，通过 `-[CGVirtualDisplay applySettings:]` + `CGConfigureDisplayWithDisplayMode` **原地切换**为客户端 HiDPI 主屏、等待模式稳定并居中鼠标指针。
     - `session_stop` 时恢复原物理/已有健康主屏拓扑（跳过无有效模式的僵尸屏），并将虚拟屏原地切回 `1920×1080` 待命（返回 `destroyed_display_id: null`）；彻底销毁虚拟屏通过菜单栏 `Destroy Virtual Display` 或进程退出 / `kill -9` 自动触发。

---

## 3. 架构交互时序

```mermaid
sequenceDiagram
    participant Sun as Sunshine (Prep Commands)
    participant CLI as sundeck-cli (apps/mac-cli)
    participant Sock as Unix Socket (sundeck.sock)
    participant App as SunDeck Mac App (MenuBarExtra)
    participant CG as CGVirtualDisplay & WindowServer

    Sun->>CLI: Do Command (SUNSHINE_CLIENT_WIDTH/HEIGHT/FPS/HDR)
    CLI->>Sock: NDJSON {"action":"session_start", ...} (3s timeout)
    Sock->>App: 分发至 VirtualDisplayManager
    App->>App: 1. 快照当前物理主屏 UUID 与拓扑
    App->>App: 2. HiDPICalculator 计算逻辑分辨率与 Mode 列表
    App->>CG: 3. 创建并强持有 SDVirtualDisplayHandle (CGVirtualDisplay)
    App->>CG: 4. CGBeginDisplayConfiguration -> 设 (0,0) 为主屏 + 选定 HiDPI Mode
    App-->>Sock: {"ok":true,"display_id":4,"applied_logical_width":1280,...}
    Sock-->>CLI: 返回结果并立刻关闭连接
    CLI-->>Sun: 退出（默认 Fail-open 退出码 0；--strict 返回 0/1/2/3）

    Note over App,CG: 会话期间 SunshineWatchdog 每 5s 检测推流状态；超时 30s 无推流或收到 SIGTERM/SIGINT 时自动销毁并恢复物理屏

    Sun->>CLI: Undo Command -> sundeck-cli session stop
    CLI->>Sock: NDJSON {"action":"session_stop"}
    App->>CG: 释放 CGVirtualDisplayHandle + 恢复原物理主屏排列
    App-->>CLI: {"ok":true,"destroyed_display_id":4,"power_assertion_released":false}
```

---

## 4. 拟新增与修改文件清单

### Component 1: Objective-C 私有 API 桥接（`apps/mac-companion/Bridge/`）
- `CGVirtualDisplayPrivate.h`：声明 `CGVirtualDisplayDescriptor`、`CGVirtualDisplayMode`、`CGVirtualDisplaySettings`、`CGVirtualDisplay` 四个私有 Objective-C 类，以及暴露给 Swift 的安全强类型句柄 `SDVirtualDisplayHandle` 与 `SDVirtualDisplayModeSpec`。
- `CGVirtualDisplayBridge.m`：使用 `NSClassFromString(...)` 运行期加载私有类，配置 sRGB 原色坐标、物理毫米尺寸、`terminationHandler` 回调队列，并强持有 `CGVirtualDisplay` 实例直至 `invalidate` 或销毁。
- `module.modulemap`：向 SwiftPM 导出 `CGVirtualDisplayBridge` 模块。

### Component 2: Mac Companion 核心引擎（`apps/mac-companion/`）
- `Package.swift`：定义 `.macOS(.v13)` 平台与 `CGVirtualDisplayBridge`、`SunDeckCore`、`SunDeckMacCompanion`、`SunDeckCoreTests` 四个 Target。
- `Core/VirtualDisplay/HiDPICalculator.swift`：按长边 `L = max(W, H)` 实现 PRD §6.1.2 算法：
  - `L >= 2560`（横屏 2560×1600/3840×2160 与竖屏 1179×2556）：默认 `2x` HiDPI `(W/2, H/2)` + 原生 `(W, H)`，支持 `hidpi_3x` `(W/3, H/3)`；
  - `1920 <= L < 2560`：设置 `maxPixels = (2W, 2H)` 暴露 `1.5x / 1.25x` HiDPI 档位与原生 `1x`；
  - `L < 1920`：原生 `1x` `(W, H)`；所有逻辑分辨率对齐偶数并保持原始宽高比无黑边。
- `Core/VirtualDisplay/DisplayTopologyManager.swift`：建屏前快照在线物理显示器与主屏 UUID（`CGDisplayCreateUUIDFromDisplayID`）；等待新屏上线后通过 `CGBeginDisplayConfiguration` → `CGConfigureDisplayOrigin(..., 0, 0)` + `CGConfigureDisplayWithDisplayMode` 设为 HiDPI 主屏；销毁时恢复原物理主屏。
- `Core/VirtualDisplay/VirtualDisplayManager.swift`：串行管理 `SDVirtualDisplayHandle?` 唯一所有权，处理 `sessionStart`（幂等替换）、`sessionStop`、`status` 与 `terminationHandler` 异常清理（`power_assertion_active` 暂返回 `false`）。
- `Core/VirtualDisplay/SunshineWatchdog.swift`：每 5 秒轮询本机 Sunshine Web/REST API（`https://127.0.0.1:47990`，无凭据时降级检测 `sunshine` 进程存活），连续 30 秒（支持 `SUNDECK_WATCHDOG_TIMEOUT_SECONDS` 覆盖）无活跃推流且未收到 `session_stop` 自动销毁虚拟屏（支持 `SUNDECK_DISABLE_WATCHDOG=1` 供独立测试）。
- `Core/IPC/IPCProtocol.swift`：对齐 `ipc.schema.json` 与 `common-error.schema.json` 的 `Codable` 模型。
- `Core/IPC/IPCServer.swift`：POSIX `AF_UNIX` `SOCK_STREAM` NDJSON 服务端（默认 `~/Library/Application Support/SunDeck/sundeck.sock`，支持 `SUNDECK_SOCKET_PATH` 覆盖，目录 `0700`、Socket `0600`，最大帧 64 KiB）。
- `Core/Logging/StructuredLogger.swift`：输出结构化 JSON-Line 日志至 `~/Library/Logs/SunDeck/companion.log`（含敏感字段脱敏）。

### Component 3: 最小菜单栏 App（`apps/mac-companion/UI/`）
- `UI/SunDeckApp.swift`：`@main` SwiftUI `MenuBarExtra` 应用（`.accessory` 无 Dock 图标），监听 `SIGTERM`/`SIGINT` 与 `willTerminate` 优雅清理虚拟屏与 Socket；提供虚拟屏状态展示、测试建屏/毁屏按钮、日志目录快捷入口及退出按钮。

### Component 4: 极简 Swift CLI（`apps/mac-cli/`）
- `Package.swift`：定义 `SunDeckCLICore`、`sundeck-cli` 与 `SunDeckCLITests`。
- `Sources/SunDeckCLICore/EnvParser.swift`：解析 `SUNSHINE_CLIENT_WIDTH/HEIGHT/FPS/HDR`、`SUNSHINE_APP_NAME` 及 CLI 参数（`--strict`、`--scale`、`--socket` 等）。
- `Sources/SunDeckCLICore/IPCClient.swift`：非阻塞 `AF_UNIX` + `poll()` 客户端，严格 3000ms 超时，收发完立即关闭连接，并封装 `CLILogger` 结构化日志写入 `~/Library/Logs/SunDeck/cli.log`。
- `Sources/sundeck-cli/main.swift`：实现 `session start`、`session stop`、`status` 子命令，默认 Fail-open（退出码 `0`），`--strict` 返回 `0/1/2/3`。

### Component 5: 测试与本地模拟脚本
- `apps/mac-companion/Tests/SunDeckCoreTests/HiDPICalculatorTests.swift`
- `apps/mac-companion/Tests/SunDeckCoreTests/IPCServerTests.swift`
- `apps/mac-companion/Tests/SunDeckCoreTests/SunshineWatchdogTests.swift`
- `apps/mac-cli/Tests/SunDeckCLITests/SunDeckCLITests.swift`
- `scripts/test-m1-mac.sh`：自动执行单元测试 + 启动 Companion + 注入 `SUNSHINE_CLIENT_WIDTH=2560 SUNSHINE_CLIENT_HEIGHT=1600 SUNSHINE_CLIENT_FPS=60` 模拟 DoD #1（创建 HiDPI 主屏）、DoD #2（1 秒内 `session stop` 销毁）、DoD #3（`kill -9` 后虚拟屏自动消失且物理屏无异常）、以及未启动 Companion 时的 Fail-open 降级验证。

---

## 5. 验收与自测结果（对应 PRD §7 Milestone 1 DoD）

1. **单元测试**：
   - `cd apps/mac-companion && swift test`：`SunDeckCoreTests` **14/14 通过**（覆盖 `HiDPICalculator`、IPC Socket 权限与常驻原地切屏、`SunshineWatchdog` 与 `enableWatchdog` 开关）。
   - `cd apps/mac-cli && swift test`：`SunDeckCLITests` **3/3 通过**。
2. **本地模拟端到端脚本（DoD #1 / #2 / #3）**：
   - `./scripts/test-m1-mac.sh`（使用 `SUNDECK_PERSISTENT_DISPLAY=0` 验证按需建屏/毁屏）：通过 Fail-open（`0`）、`--strict` 不可达（`3`）、缺环境变量（`2`），以及 DoD #1（HiDPI 主屏创建）、DoD #2（1 秒内销毁恢复）与 DoD #3（`kill -9` 自动清屏）。
3. **真机联调验收（DoD #4）**：
   - 使用官方 Sunshine `global_prep_cmd` 挂载 `sundeck-cli session start` / `session stop`，Windows Moonlight 连入 Mac mini：
     - 常驻待命虚拟屏（`display_id: 21`，待命 `1920×1080`）在连入时原地无感切换为 `1560×1040 HiDPI @ 60Hz` 主屏，画面正常、鼠标控制正常。
     - 客户端断开后平滑退回待命（`virtual_display.returned_to_standby`），Sunshine 无崩溃、无卡死。
