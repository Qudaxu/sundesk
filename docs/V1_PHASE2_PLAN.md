# SunDeck V1.0 Phase 2 实施计划：双向文件传输 + 右上角悬浮控制坞 + 遥控闭环

> **阶段**：Phase 2（V1.0 核心交互与功能闭环）  
> **状态**：✅ **已闭环验收归档（核心 DoD 全通，2 项用户确认暂缓/保留项已记录）**
> **前置基线**：Phase 1 已冻结（`docs/V1_PHASE1_HANDOFF.md`、`docs/PROTOCOL.md`、10 份 Draft 2020-12 Schema、`docs/V1_UX_AND_DESIGN_SPEC.md`）与 M4 验收基线（`30e3705`）。  
> **红线声明**：严守 `AGENTS.md` GPL-3.0 隔离红线、零新增第三方依赖（全量复用既有白名单依赖）、结构化脱敏日志、Mac `CGVirtualDisplay`/`CGEventTap` 不变量与 Windows 零钩子/零 `SendInput` 不变量。严格限定在 Phase 2 范围内，**不提前实现** Phase 3（零配置向导/自动安装上游依赖/Moonlight 注册表写入）或 Phase 4（Mac 菜单栏全量 `.window` Popover 重写/Win 主控台全量视觉重构）。

---

## 1. 已对齐确认的决策与阶段边界

在 Phase 1 冻结的 **D1–D6** 基础上，以下 2 项 Phase 2 实施细节已最终拍板确认：

1. **悬浮控制坞“显示与画质”子面板（Subpanel 1）范围**：
   - Phase 2 完整交付 **当前 Mac 虚拟屏状态摘要 + 动态 HiDPI 缩放档位实时切换**（`auto` / `hidpi_3x` / `hidpi_2x` / `hidpi_1_5x` / `hidpi_1_25x` / `native_1x` + `LICENSE_PRO_REQUIRED` 严格门控）。
   - 本地 Moonlight 画质场景预设（“办公清晰 / 影音流畅”+ 一键重连）依赖 Phase 3 的 `MoonlightConfigurator` 写入 Moonlight 注册表，**留待 Phase 3 接入**，不在 Phase 2 越界实现。
2. **Mac → Win 文件发送端悬浮坞（`MacFileDropDock`）**：
   - 除 Mac 菜单栏“发送文件到 Windows…”（`NSOpenPanel` 多选）与“最近发送文件”进度/取消子菜单外，在 Mac 端新增原生独立悬浮坞 `MacFileDropDock`（`NSPanel` + `.nonactivatingPanel` + `.floating` + `.hudWindow` 毛玻璃）。
   - 用户在全屏远程 Mac 桌面内可直接从 Finder 将文件拖到 Mac 侧边悬浮坞松手即发往 Windows（文件夹按 **D3** 提示“暂不支持文件夹，请先压缩为 ZIP 后发送”）。
   - **防双端悬浮条碰撞停靠策略**：Windows 控制坞固定停靠在屏幕右缘 `top = 44px`（可拖拽范围为 `[44px, 60%]`）；Mac 文件悬浮坞默认停靠在屏幕右缘 **`70%` 高度处**（严格位于 Windows 控制坞区间下方，零重叠），仅在有 Windows 客户端在线且用户开启开关时显示。

---

## 2. 总体架构与双端数据流

```mermaid
flowchart LR
    subgraph Mac["Mac 被控端 (apps/mac-companion :48100)"]
        VDM["VirtualDisplayManager<br/>原地动态 HiDPI 缩放"]
        MII["MacInputInterceptor<br/>B2 键位/光标/暂停/终端直通"]
        PAM["PowerAssertionManager<br/>空闲防休眠"]
        LM["LicenseManager<br/>D4 统一 LICENSE_PRO_REQUIRED"]
        FDS["FileDownloadSender [NEW]<br/>一次性令牌 + O(1) 流式读取"]
        SS["SyncServer<br/>WSS 遥控/广播 + HTTP 流式下载"]
        MDD["MacFileDropDock [NEW]<br/>右缘 70% 原生拖放悬浮坞"]
        VDM <--> SS
        MII <--> SS
        PAM <--> SS
        LM --> SS
        FDS <--> SS
        MDD --> SS
    end

    subgraph Win["Windows 主控端 (apps/win-companion)"]
        SCS["SyncClientService<br/>WSS 遥控 + 独立上传/下载队列"]
        SHC["SyncHttpClient<br/>64KiB 流式 GET + Cert Pinning"]
        FDR["FileDownloadReceiver [NEW]<br/>安全清洗 + SHA-256 + 原子落盘"]
        MWC["MoonlightWindowController [NEW]<br/>标准 Win32 最小化/恢复, 零钩子"]
        FDW["FloatingDockWindow [NEW]<br/>WS_EX_NOACTIVATE + 透明 WebView2"]
        DockUI["React FloatingDockApp [NEW]<br/>D1 右缘 44px 隐身控制坞"]
        SCS --> SHC --> FDR
        SCS <--> FDW <--> DockUI
        MWC <--> FDW
    end

    SS <== "WSS: remote_control_request / remote_state_sync<br/>file_offer / file_transfer_ack" ==> SCS
    SS == "HTTPS GET /api/v1/files/download/<id><br/>Bearer + Cert Pinning" ==> SHC
```

---

## 3. 跨平台分工矩阵（Mac 研发环境 vs. Windows 构建联调环境）

| 工作域 | 负责端 | 具体交付内容 | 验证方式 |
| :--- | :--- | :--- | :--- |
| **Mac 服务端与悬浮坞代码** | **macOS 环境（本机 Agent）** | `IPCProtocol`、`SyncModels`、`HTTPWebSocketCodec`、`LicenseManager`、`PairingManager`、`HiDPICalculator`、`VirtualDisplayManager`、`FileUploadReceiver`、`FileDownloadSender`、`SyncServer`、`MacFileDropDock`、`SunDeckApp` | `swift test` + `./scripts/build-mac.sh` 组装 `dist/SunDeck.app` |
| **Mac 自动化测试与 Schema 交叉校验** | **macOS 环境（本机 Agent）** | 更新 `SyncServerIntegrationTests`，新增 `FileDownloadSenderTests`、`RemoteControlAndScaleTests`；Python `jsonschema` Draft 2020-12 抽检 Mac 真实输出报文 | 100% XCTest 通过 + 100% Schema 校验通过 |
| **Win C++ 业务与 Catch2 源码** | **macOS 环境（本机 Agent 编写）** | `ProtocolMessages`、`LicenseVerifier`、`FileDownloadReceiver`、`SyncHttpClient`、`SyncClientService`、`MoonlightWindowController`、`FloatingDockLayout`、`FloatingDockWindow`、`TrayController`、`main.cpp`、删除 `DropPillWindow`、新增/更新 Catch2 单测 | 代码静态核查 + 严格遵循 `/W4 /utf-8 /permissive-` 与 C++20 规范 |
| **Win 前端（控制坞 + 主控台增量）** | **macOS 环境（本机 Agent 编写与编译）** | `frontend/src/dock/*`、`bridge.ts`、`index.css`、`main.tsx`、`App.tsx` 最小增量 | `npx tsc --noEmit && npm run build` 本地 100% 通过 |
| **Win C++ 编译、Catch2 CTest 与 UI 实测** | **Windows 环境（Win 机器 / Win Agent）** | 运行 `scripts\build-win.ps1 -VcpkgRoot <path>` 完成 vcpkg + MSVC Release 编译与 Catch2 CTest；实测 `?view=dock` 透明背景、无焦点抢夺、拖放上传与自动落盘 | CTest 100% 通过；`SunDeckWinCompanion.exe` 与 `WebView2Loader.dll` / `ui\` 齐备 |
| **双端真机闭环验收** | **Mac + Windows 双机联调** | Borderless 全屏远程实测：Mac ↔ Win 双向传文件、控制坞遥控切键位/缩放/防休眠 & `SUNDECK_ENFORCE_LICENSE=1` 严格门控回滚、一键切回 Windows ↔ 回到远程 | 全量 Phase 2 DoD 勾选并归档 `docs/V1_PHASE2_HANDOFF.md` |

---

## 4. 分步任务与文件改动清单

### Step 1：Mac 协议增量、D4 门控统一、动态缩放与遥控闭环
- `apps/mac-companion/Core/IPC/IPCProtocol.swift`：补齐 `common-error.schema.json` 新增的 8 个错误码。
- `apps/mac-companion/Core/SyncServer/SyncModels.swift`：扩展 `SyncCapabilities`（10 字段）、`NetworkProfile`、`RemoteControlRequest` / `RemoteStateSync` / `FileOffer` / `FileTransferAck` / `OutgoingFileTransferRecord`、扩展 `ClipboardWSMessage` 严格编解码。
- `apps/mac-companion/Core/SyncServer/HTTPWebSocketCodec.swift`：补齐 `403 Forbidden` / `409 Conflict` 状态文本与 `streamHeaders(...)`。
- `apps/mac-companion/Core/License/LicenseManager.swift` & `PairingManager.swift`：补齐 `fileDownload` 权益、10 字段能力导出、`network_profile` 下发，**D4 统一** `LICENSE_PRO_REQUIRED`。
- `apps/mac-companion/Core/VirtualDisplay/HiDPICalculator.swift` & `VirtualDisplayManager.swift`：新增 `availableScaleModes(...)` 与 `applyScaleMode(_:)` 原地热切换（保持 `displayID` 恒定不中断 Sunshine）。
- `apps/mac-companion/Core/SyncServer/SyncServer.swift`：全路径门控统一为 `.licenseProRequired`；接入 `SyncRemoteControlBridge`（原子预校验 All-or-Nothing、WS 建连即发 `initial_sync`、本机变更主动广播与防重复去重）。

### Step 2：Mac → Win 零复制流式文件发送端与 Mac 悬浮拖放坞
- `apps/mac-companion/Core/SyncServer/FileUploadReceiver.swift`：抽取 `sanitizePlainFilename`。
- **[NEW]** `apps/mac-companion/Core/SyncServer/FileDownloadSender.swift`：一次性令牌状态机（`offered → streaming → consumed/expired/cancelled`）、目录拒收（D3）、4 GiB 上限、`64 KiB` 流式 SHA-256、并发互斥、断连 2 次重试上限、`60s` 过期清理（保留正在流式传输的条目）。
- `apps/mac-companion/Core/SyncServer/SyncServer.swift`：实现 `GET /api/v1/files/download/<transfer_id>`（9 个标准响应头 + `NWConnection` `contentProcessed` 背压 `O(1)` 内存流式读发）、`offerFileToConnectedClients`、`cancelOutgoingTransfer` 与 `file_transfer_ack` 处理。
- **[NEW]** `apps/mac-companion/UI/MacFileDropDock.swift` & `apps/mac-companion/UI/SunDeckApp.swift`：接线 `SyncRemoteControlBridge` 与 4 路状态广播；实现 Mac 右缘 `70%` 悬浮拖放坞（收起态 `5×44pt`、拖入即时展开、D3 文件夹温和提示、进度条与取消、3s 完成提示）及菜单栏触发入口。

### Step 3：Mac 端单元测试、集成测试与 Schema 校验
- 更新 `apps/mac-companion/Tests/SunDeckCoreTests/SyncServerIntegrationTests.swift`（适配 `initial_sync` 首帧 + 遥控/原子门控/5 MiB 流式下载/全路径 `LICENSE_PRO_REQUIRED` 端到端测试）。
- **[NEW]** `apps/mac-companion/Tests/SunDeckCoreTests/FileDownloadSenderTests.swift`。
- **[NEW]** `apps/mac-companion/Tests/SunDeckCoreTests/RemoteControlAndScaleTests.swift`。
- 运行 `./scripts/build-mac.sh` 与 Python `jsonschema` 交叉校验。

### Step 4：Windows 协议增量、安全流式下载落盘与 D4 门控对齐
- `apps/win-companion/src/sync/ProtocolMessages.{hpp,cpp}`：新增 8 错误码；升级 `CapabilitiesFromJson` 兼容 5 必填 + 5 可选字段；新增 `NetworkProfile`、`RemoteControlRequest`、`RemoteStateSync`、`FileOffer`、`FileTransferAck`。
- `apps/win-companion/src/license/LicenseVerifier.{hpp,cpp}`：补齐 `file_download` 权益。
- **[NEW]** `apps/win-companion/src/sync/FileDownloadReceiver.{hpp,cpp}`（编入 `sundeck_sync_core`）：§8.5 双端路径遍历拦截、Windows 非法字符与保留设备名清洗、目录逃逸二次断言、`GetDiskFreeSpaceExW` 空间预检、`.sundeck-download-<id>.tmp` 增量 SHA-256、`MoveFileExW(..., MOVEFILE_WRITE_THROUGH)` 非覆盖原子提交（遇并发同名自动递增序号重试）。
- `apps/win-companion/src/sync/SyncHttpClient.{hpp,cpp}`：实现 `DownloadFile`（严格匹配 `/api/v1/files/download/<uuid>`、Cert Pinning + Bearer、Boost.Beast `response_parser<http::buffer_body>` `64 KiB` 流式落盘、支持取消）。
- `apps/win-companion/src/sync/SyncClientService.{hpp,cpp}`：独立下载工作线程与取消表、WS RTT 统计、遥控指令收发、**D2** `file_offer` 自动流式下载与回执状态机、**D3** 上传目录拦截提示。

### Step 5：Windows 窗口切换闭环、裁撤 `DropPillWindow` 与右上角悬浮控制坞
- **[DELETE]** `apps/win-companion/src/ui/DropPillWindow.{hpp,cpp}` 及全量引用清理。
- **[NEW]** `apps/win-companion/src/hook/MoonlightWindowController.{hpp,cpp}`：只读 `EnumWindows` + `IsMoonlightWindow`（零钩子/零 `SendInput`），实现最小化切回 Windows、恢复切回远程、安全断开会话及资源管理器打开前自动让出全屏焦点。
- **[NEW]** `apps/win-companion/src/ui/FloatingDockLayout.{hpp,cpp}`（编入 `sundeck_sync_core`）：**D1** 右缘 `top=44px` 布局、拖拽限幅 `[44, 0.6*H]` 与 Per-Monitor DPI 换算。
- **[NEW]** `apps/win-companion/src/ui/FloatingDockWindow.{hpp,cpp}`：`WS_POPUP` + `WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` + `WM_MOUSEACTIVATE -> MA_NOACTIVATE` + DWM 透明 WebView2（`?view=dock`），动态贴合当前状态尺寸绝不挡远程点击。
- 更新 `AppMessages.hpp`、`TrayController.{hpp,cpp}`、`main.cpp`（200ms 焦点巡检实现 **D5** `HIDDEN ↔ COLLAPSED` 闭环）、`CMakeLists.txt`。
- 更新 Windows 前端：`index.css`（Light/Dark 语义 Token + `prefers-reduced-motion`）、`bridge.ts`、`main.tsx`、`App.tsx`（最小增量：移除 `DropPill`、增加“回到远程画面”与已接收文件入口）、**[NEW]** `frontend/src/dock/`（`FloatingDockApp.tsx` + 4 子面板 + Toast + CollapsedStrip）。

### Step 6：Windows Catch2 单测、前端构建验证与交接文档
- 更新 `ProtocolMessagesTests.cpp`、`SyncHttpClientTests.cpp`；**[NEW]** `FileDownloadReceiverTests.cpp`、`FloatingDockLayoutTests.cpp`。
- macOS 本机执行 `cd apps/win-companion/frontend && npx tsc --noEmit && npm run build` 与最终 `./scripts/build-mac.sh`。
- 产出 `docs/V1_PHASE2_HANDOFF.md` 交接给 Windows 机器完成 C++ 编译、CTest 与双端真机验收。

---

## 5. Phase 2 阶段 DoD 验收标准

- [x] Mac `swift test`（含 `SunDeckCoreTests` 新增用例与 `SunDeckCLITests` 3/3）及 `./scripts/build-mac.sh` 100% 通过（2026-12-05 收尾复核：**70/70 + 3/3**，含 All-or-Nothing 回滚单测与 `.hudWindow` 材质修复）。
- [x] Python `jsonschema` 对 Mac 真实发出报文与 `packages/protocol-schemas/` 交叉校验 100% 通过（`ALL_SCHEMAS_VALIDATED_OK`）。
- [x] Windows 前端 `npx tsc --noEmit && npm run build` 100% 通过（Windows 本机 TypeScript + Vite 生产构建复核通过）。
- [x] Windows 机器执行 `scripts\build-win.ps1` 编译零错误且 Catch2 CTest（含既有 39 项 + Phase 2 新增用例）100% 通过（最终 **51/51**，0 failed）。
- [x] 真机闭环验收（核心主流程全部通过；2 项用户确认的非阻断保留/暂缓项记录于下及交接文档 §7.1）：
  - Borderless 全屏远程 Mac 时，Windows 右缘 `44px` 控制坞悬停 `150ms` 呼出、不抢焦点、不误触 macOS 菜单栏、移开 `800ms` 隐身；已通过。
  - 控制坞切换键位模式、暂停、光标守护、防休眠、动态 HiDPI 缩放即时生效且与 Mac `Ctrl+Alt+K`/菜单栏双向同步；`SUNDECK_ENFORCE_LICENSE=1` 下严格门控返回 `LICENSE_PRO_REQUIRED` 并自动回滚；已通过。
  - Mac 拖文件到 Mac 悬浮坞或菜单栏发送，Windows 自动静默落盘 `%USERPROFILE%\Downloads\SunDeckInbox\`（同名不覆盖、SHA-256 校验、目录拒收），控制坞弹出 Toast 与“打开文件夹”（点击自动切出桌面高亮选中文件）；核心流程已通过（Mac 悬浮坞实际位置偏差由用户确认保留，与 Windows 控制坞互不遮挡）。
  - 控制坞点击“切回 Windows”瞬间返回桌面且控制坞 `HIDDEN`，通过托盘/主控台/任务栏切回远程 `<=200ms` 恢复控制坞；原 `DropPillWindow` 已彻底裁撤；已通过。
  - 用户确认的非阻断后续优化项：Windows 收起态垂直拖拽与位置记忆由用户决定暂缓；Mac 悬浮坞视觉偏右下维持现状（均已归档 [V1_PHASE2_HANDOFF.md](./V1_PHASE2_HANDOFF.md) §7.1，不阻塞 Phase 3）。
