# SunDeck V1.0 Phase 2 交付报告与 Windows 机验收交接清单

> **阶段**：Phase 2 — 双向文件传输 + 右上角悬浮控制坞 + 遥控闭环  
> **日期**：2026-12-05  
> **提交链路**：Phase 1 `75b0602` → Phase 2 实现 `eeaf375` → Windows 验收修复 `83e24e5` → Mac 规格闭环收尾（待提交）  
> **当前状态**：✅ **Phase 2 已正式闭环验收通过（可进入 Phase 3）** — 双端核心交付、Windows `51/51` Catch2、Mac `70/70` + `3/3` XCTest、Schema 校验及用户确认范围真机联调均通过；Mac 收尾审查发现的 `.hudWindow` 材质与遥控组合更新 All-or-Nothing 原子回滚已补齐并通过回归验证；2 项用户明确确认的暂缓/保留项（Mac 悬浮坞位置保留、Windows 垂直拖拽暂缓）已记录为非阻断后续打磨项。  
> **实施依据**：[V1_PHASE2_PLAN.md](./V1_PHASE2_PLAN.md)、[V1_PHASE1_HANDOFF.md](./V1_PHASE1_HANDOFF.md)、[PROTOCOL.md](./PROTOCOL.md)（§3.3, §7–§9）、[V1_UX_AND_DESIGN_SPEC.md](./V1_UX_AND_DESIGN_SPEC.md)（§3, §5）、[AGENTS.md](../AGENTS.md)。

### 当前状态与收尾结论

- **已全面完成并验证**：
  - Mac 端核心/UI/单测（`./scripts/build-mac.sh`：`SunDeckCoreTests` **70/70**、`SunDeckCLITests` **3/3**、组装 `dist/SunDeck.app`）、Python Draft 2020-12 Schema 校验（`ALL_SCHEMAS_VALIDATED_OK`）、Windows 前端生产构建（`npx tsc --noEmit && npm run build`）、Windows MSVC Release 编译与 Catch2 **51/51** 及双端真机闭环验收。
  - **Mac 收尾补齐项**：1) `MacFileDropDock` 展开卡片已接入 `NSVisualEffectView` `.hudWindow` 材质（[MacFileDropDock.swift](../apps/mac-companion/UI/MacFileDropDock.swift)）；2) `SyncRemoteControlBridge.live` 组合更新已改为先执行全部可失败操作（防休眠 + 缩放）并在失败时自动回滚已变更的防休眠状态后再写入键位与剪贴板（[SyncServer.swift](../apps/mac-companion/Core/SyncServer/SyncServer.swift)），并新增 `testLiveRemoteControlBridgeCombinedUpdateIsAllOrNothingOnFallibleErrors` 回归单测（[RemoteControlAndScaleTests.swift](../apps/mac-companion/Tests/SunDeckCoreTests/RemoteControlAndScaleTests.swift)）。
- **用户确认的非阻断后续保留项**（已归档 §7.1，不阻塞 Phase 3）：
  1. Mac 悬浮坞真机位置由用户明确决定保留现状（已实测与 Windows 控制坞互不遮挡）。
  2. Windows 收起态垂直拖拽与位置记忆因 150ms 悬停先展开交互冲突，由用户明确决定暂缓。

---

## 1. 合规与阶段边界确认

- **Phase 1 冻结基线未修改**：`docs/PROTOCOL.md`、`docs/V1_UX_AND_DESIGN_SPEC.md`、`docs/V1_PHASE1_HANDOFF.md` 及 `packages/protocol-schemas/*.schema.json` 保持 Phase 1 冻结状态未动。
- **零新增第三方依赖**：未在 `Package.swift`、`apps/win-companion/vcpkg.json` 或 `apps/win-companion/frontend/package.json` 中新增任何第三方依赖。
- **GPL-3.0 与平台不变量**：
  - 严格进程边界集成；Windows 端未引入任何 `WH_KEYBOARD_LL`、`SendInput`、`SetWindowsHookEx` 或 `Moonlight.exe` 注入/子类化，仅使用只读 `EnumWindows` / `GetForegroundWindow` / `QueryFullProcessImageNameW` 与标准 `ShowWindow` / `SetForegroundWindow` / `PostMessageW(WM_CLOSE)`。
  - 原 `DropPillWindow.{hpp,cpp}` 及其设置页入口已彻底删除。
- **严格阶段边界**：未提前实现 Phase 3（零配置向导、上游依赖自动安装、Moonlight 注册表写入与 Subpanel 1 画质预设）或 Phase 4（Mac 菜单栏全量 `.window` Popover 重写与 Win 主控台/设置页全量视觉重做）。

---

## 2. Phase 2 交付物清单

### 2.1 Mac 端（`apps/mac-companion`）

| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `Core/IPC/IPCProtocol.swift` | 更新 | 补全 8 个 V1.0 错误码（`fileOfferNotFound`、`fileOfferExpired`、`fileOfferCancelled`、`fileSourceUnreadable`、`licenseProRequired`、`controlUnsupportedField`、`controlDisplayNotActive`、`controlApplyFailed`）。 |
| `Core/SyncServer/SyncModels.swift` | 更新 | `SyncProtocolConstants` 下载/TTL/分块常量；扩展 `SyncCapabilities`（10 字段向后兼容解码）、`NetworkProfile`、`RemoteControlRequest` / `RemoteStateSync` / `VirtualDisplaySummary` / `RemoteHostState`、`FileOffer` / `FileTransferAck` / `OutgoingFileTransferRecord`；扩展 `ClipboardWSMessage` 严格编解码。 |
| `Core/SyncServer/HTTPWebSocketCodec.swift` | 更新 | 新增 `403 Forbidden` / `409 Conflict` 状态行与 `HTTPResponseBuilder.streamHeaders(...)`。 |
| `Core/SyncServer/NetworkAddressDiscovery.swift` | 更新 | 新增 `buildNetworkProfile(from:)`。 |
| `Core/License/LicenseManager.swift` & `Core/SyncServer/PairingManager.swift` | 更新 | 补齐 `fileDownload` 权益与 10 字段能力导出；配对时附带 `network_profile`；**D4 统一**门控错误码为 `.licenseProRequired`（HTTP `403`）。 |
| `Core/VirtualDisplay/HiDPICalculator.swift` & `VirtualDisplayManager.swift` | 更新 | 新增 `availableScaleModes(...)` 与原地缩放 `applyScaleMode(_:)`（保持 `displayID` 恒定不中断 Sunshine 会话；待机态返回 `CONTROL_DISPLAY_NOT_ACTIVE`；严格 Free 非 1x 返回 `LICENSE_PRO_REQUIRED`）。 |
| `Core/SyncServer/FileUploadReceiver.swift` | 更新 | 抽取共享 `FileUploadSanitizer.sanitizePlainFilename(_:)`。 |
| `Core/SyncServer/FileDownloadSender.swift` | 新增 | `O(1)` 内存 64 KiB 流式 SHA-256 与一次性令牌状态机（`offered → streaming → consumed/expired/cancelled`）；D3 目录拒收、4 GiB 上限、并发互斥（可重试 `409`）、2 次重试上限、`60s` 过期清理保留传输中条目标记。 |
| `Core/SyncServer/SyncServer.swift` | 更新 | 全路径门控统一 `.licenseProRequired`；接入 `SyncRemoteControlBridge.live(...)`（原子 All-or-Nothing 预校验、WS 建连首帧 `initial_sync`、本机状态变化去重广播）；实现 `GET /api/v1/files/download/<transfer_id>`（9 个 §8.4 标准头 + `.streamingDownload` 背压 64 KiB 传输）、`offerFileToConnectedClients`、`cancelOutgoingTransfer`。 |
| `UI/MacFileDropDock.swift` | 新增 | `.nonactivatingPanel` 边缘悬浮拖放坞，默认停靠 Mac 右缘 **70% 高度**（严格避开 Windows 控制坞 `[44px, 60%]` 区间，支持垂直拖拽记忆），`5×44pt` 收起态、拖入即时展开、D3 文件夹提示、实时进度与取消。 |
| `UI/SunDeckApp.swift` | 更新 | 接线 `SyncRemoteControlBridge.live` 与 4 路主机状态变更广播；接线 `MacFileDropDockController` 与菜单栏“发送文件到 Windows… / 显示文件发送悬浮坞 / 最近发送文件”。 |
| `Tests/SunDeckCoreTests/{SyncServerIntegrationTests,FileDownloadSenderTests,RemoteControlAndScaleTests}.swift` | 更新/新增 | 覆盖一次性令牌与 64 KiB 流式下载端到端、遥控/原子门控/广播、原地缩放、`LICENSE_PRO_REQUIRED` 全路径覆盖及文件发送单测。 |

### 2.2 Windows 端 C++ 与前端（`apps/win-companion`）

| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `src/ui/DropPillWindow.{hpp,cpp}` | 删除 | 彻底裁撤旧 Drop Pill 悬浮小窗与全部引用。 |
| `src/sync/SyncError.hpp` | 新增 | 头文件版 `SyncError`，供无 Boost 的 `sundeck_sync_core` 复用。 |
| `src/sync/ProtocolMessages.{hpp,cpp}` | 更新 | 新增 8 个 V1.0 错误码；`Capabilities` 向后兼容 5 必填 + 5 可选字段；新增 `NetworkProfile`、`RemoteControlRequest`、`RemoteStateSync`、`FileOffer`（强制 `/api/v1/files/download/<uuid>` 校验与 4 GiB 上限）、`FileTransferAck`。 |
| `src/license/LicenseVerifier.{hpp,cpp}` | 更新 | 补齐 `file_download` 权益位。 |
| `src/sync/FileDownloadReceiver.{hpp,cpp}` | 新增 | 编入 `sundeck_sync_core`：§8.5 路径遍历与控制字符拦截、非法 Windows 字符/尾随点空格/DOS 保留设备名清洗、目录逃逸二次断言、`GetDiskFreeSpaceExW` 空间预检、`.sundeck-download-<id>.tmp` 增量 SHA-256、`MoveFileExW(..., MOVEFILE_WRITE_THROUGH)` 非覆盖原子重命名。 |
| `src/sync/SyncHttpClient.{hpp,cpp}` | 更新 | `DownloadFile(...)`：路径正则校验、禁用重定向、Cert Pinning、`http::response_parser<http::buffer_body>` 64 KiB 流式落盘、`cancelFlag` 取消即清理 `.tmp`。 |
| `src/sync/SyncClientService.{hpp,cpp}` | 更新 | 独立 `downloadThread_` 与 `activeDownloads_` 取消表；WS `ping/pong` RTT 测量（`sync_rtt`）；`RequestRemoteState` / `SendRemoteControlUpdate` / `CancelFileDownload`；**D2** 自动接收与节流回执（500ms/5%，失败最多重试 2 次）；**D3** 上传目录拦截与严格 Pro 预检。 |
| `src/hook/MoonlightWindowController.{hpp,cpp}` | 新增 | 只读 `EnumWindows` + `IsMoonlightWindow`：Monitor/DPI 查询、`SwitchToWindowsDesktop`（`SW_MINIMIZE`）、`ReturnToMoonlight`（`SW_RESTORE` + `SetForegroundWindow`）、`DisconnectMoonlight`（`WM_CLOSE`）、打开资源管理器前自动让出全屏焦点。 |
| `src/ui/FloatingDockLayout.{hpp,cpp}` | 新增 | 编入 `sundeck_sync_core`：**D1** 右缘 `top = 44px` 安全偏移、`[44, 0.6*H]` 限幅与 Per-Monitor DPI 换算。 |
| `src/ui/FloatingDockWindow.{hpp,cpp}` | 新增 | `WS_POPUP` + `WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` + `WM_MOUSEACTIVATE -> MA_NOACTIVATE` + `DwmExtendFrameIntoClientArea(-1)` + 透明 WebView2（`?view=dock`）、动态贴合缩放（`dock_resize`）与偏移持久化（`dock_set_top_offset`）。 |
| `src/ui/{AppMessages.hpp,TrayController.{hpp,cpp}}`, `src/main.cpp`, `CMakeLists.txt` | 更新 | 200ms 焦点巡检驱动 **D5** `HIDDEN ↔ COLLAPSED`；托盘“切回 Mac 远程 / 显示悬浮控制坞”；处理 `remote_control_*` / `switch_to_windows` / `return_to_remote` / `cancel_download` / `open_received_file` / `open_inbox_folder` 及 `dock_file_toast`。 |
| `frontend/src/{index.css,bridge.ts,main.tsx,App.tsx}` & `frontend/src/dock/*` | 更新/新增 | Light/Dark 语义 Token 与无障碍减弱动效；移除 `DropPill` 并新增“回到远程画面”与已接收文件列表；全新模块化悬浮控制坞（`FloatingDockApp`、`CollapsedStrip`、`ToastNotify`、`ExpandedBar`、`DisplayPanel`、`KeymapPanel`、`FilesPanel`、`SessionPanel`）。 |
| `tests/{ProtocolMessagesTests,SyncHttpClientTests}.cpp` & `tests/{FileDownloadReceiverTests,FloatingDockLayoutTests}.cpp` | 更新/新增 | 覆盖 V1.0 协议编解码与拒绝边界、§8.5 文件名清洗/目录隔离/磁盘预检/增量 SHA-256、D1 多显示器高 DPI 布局及回环 TLS 流式下载/取消/403/410 用例。 |

---

## 3. 本机（macOS）已实测验证结果

| 验证项 | 命令与条件 | 实际结果 |
| :--- | :--- | :--- |
| **Mac 端测试与 Release 打包** | `./scripts/build-mac.sh` | ✅ **Exit 0**（2026-12-05 复核）：`SunDeckCoreTests` **70/70 通过（0 失败）**（含新增 `.hudWindow` 后的编译与 All-or-Nothing 回滚回归单测）；`SunDeckCLITests` **3/3 通过（0 失败）**；Release 编包组装 `dist/SunDeck.app` 完成。 |
| **Draft 2020-12 Schema 交叉校验** | `mise x uv@0.13.9 -- uv run --offline --with jsonschema --with referencing`（校验 Mac 输出真实 JSON 对齐 10 份 Schema） | ✅ **ALL_SCHEMAS_VALIDATED_OK**（注：后续 `main.cpp`、`App.tsx` 与 Win Catch2 改动未更改任何 JSON 报文格式）。 |
| **Windows 前端构建校验** | `cd apps/win-companion/frontend && npx tsc --noEmit && npm run build` | ✅ **Exit 0**：TypeScript 类型检查零错误，Vite 生产构建 1.43s 完成输出至 `apps/win-companion/frontend/dist/`。 |
| **Windows C++ 静态与编译项排查** | 人工全量核查改动文件 | ✅ 已在 `main.cpp` 补全 `OpenSettingsNow` 前置声明及 `<cstdlib>`/`<optional>`，在 `FileDownloadReceiver.cpp` 补全 `<cstdlib>`，在 `SyncHttpClientTests.cpp` / `FileDownloadReceiverTests.cpp` 补全 `<algorithm>`/`<chrono>`/`<optional>`；⚠️ **未在 Windows 本机运行 MSVC 与 CTest**，需交由 §4 Windows 端验证。 |

---

## 4. Windows 机器 / Windows Agent 验收待办清单

### 4.1 一键构建与 Catch2 v3 全量 CTest

请在 Windows 机器（PowerShell）进入仓库根目录执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-win.ps1 -VcpkgRoot <你的-vcpkg-路径>
```

**核对通过标准**：
1. 阶段 1–3 在 `/W4 /utf-8 /permissive-` 下零错误编译通过 `sundeck_sync_core`、`sundeck_win_tests` 与 `SunDeckWinCompanion.exe`（无旧版 `DropPillWindow` 残留引用）。
2. `ctest --test-dir apps\win-companion\build --output-on-failure -C Release` 全量通过：
   - 保留既有 M4 全部 Catch2 用例；
   - 新增/扩展用例全部通过：`ProtocolMessagesTests`（V1.0 遥控与文件下发扩展）、`FileDownloadReceiverTests`（§8.5 清洗与原子落盘）、`FloatingDockLayoutTests`（D1 44px 偏移与多屏高 DPI）、`SyncHttpClientTests`（TLS 回环多块流式下载、Hash 校验、403/410 错误透传与中途取消）。
3. 构建目录 `apps\win-companion\build\` 下同时存在 `SunDeckWinCompanion.exe`、`WebView2Loader.dll` 与包含最新产物的 `ui\` 目录。

### 4.2 双端真机闭环实测 Checklist（Borderless 全屏 Moonlight）

- [ ] **控制坞透明与零抢焦点**：启动 `SunDeckWinCompanion.exe` 并用 Moonlight 无边框全屏连接已开启 Phase 2 Mac 端的 `SunDeck.app`。确认右上角 `top = 44px` 出现 `5×44px` 细竖条；鼠标快速划过不触发、悬停 `150ms` 或单击展开为控制条，且 Moonlight **不被踢出全屏、打字不中断**；按住触发条上下拖放可调节 `[44px, 60%]` 停靠高度并跨重启记忆；不误触 macOS 右上角菜单栏/控制中心；移开鼠标 `800ms` 后自动收回。
- [ ] **遥控闭环与双向同步**：
  - 在控制坞切换 `Windows 办公 / Mac 键盘手感 / 原始直通`、`暂停键位转换`、`防光标消失`、`终端原始 Ctrl`、`保持 Mac 不休眠`、`双向剪贴板`，Mac 端菜单栏状态与 `Ctrl+Alt+K`/`Ctrl+Alt+P` 即时同步反映（反之亦然）。
  - 在控制坞“清晰度”子面板切换 Mac HiDPI 档位（如 `2x ↔ 1.5x ↔ 1x`），Mac 虚拟屏原地实时切换且画面不断连。
- [ ] **严格 Free 门控（`SUNDECK_ENFORCE_LICENSE=1`）**：
  - 以 `SUNDECK_ENFORCE_LICENSE=1` 启动双方且未导入 Pro Key 时，尝试触发非 `1x` 缩放或 `uu_office` 键位切换或双向传文件，Mac 统一返回 `LICENSE_PRO_REQUIRED`（HTTP `403` / WS `rejected`），Windows 控制坞显示小锁与 1 行去激活提示并自动回滚到授权前合法状态。
- [ ] **双向文件传输与非碰撞悬浮坞（D2 / D3）**：
  - **Win → Mac**：拖动文件（勿放文件夹）到 Windows 控制坞触发条 / 文件子面板，或拖到主控台/使用可选快捷键，Mac `~/Downloads/SunDeckInbox/` 收到同名完整文件；若拖入文件夹，弹出温和 ZIP 提示不崩溃。
  - **Mac → Win**：从 Mac 桌面拖文件到 Mac 右缘 `70%` 处原生 `MacFileDropDock`（或通过 Mac 菜单栏“发送文件到 Windows…”），确认与 Windows `44px` 控制坞**互不遮挡**；Windows 自动静默流式下载至 `%USERPROFILE%\Downloads\SunDeckInbox\`（同名自动递增编号 `(1)` 不覆盖），控制坞右上角滑出完成 Toast（大文件可见进度与取消）；点击 `[打开文件夹]` 自动最小化 Moonlight 并打开 Explorer 高亮选中该文件。
- [ ] **切回桌面 ↔ 回到远程闭环（D5）**：点击控制坞 `回Win` 按钮立即最小化 Moonlight 并隐藏控制坞（`HIDDEN`）；通过 Windows 任务栏、托盘右键“切回 Mac 远程”或主控台“回到远程画面”恢复 Moonlight 后，`200ms` 内控制坞恢复 `COLLAPSED` 待命态。

---

## 5. 注意事项与 Windows 排障提示

- **构建前关闭驻留进程**：运行 `scripts\build-win.ps1` 前请确认无旧版 `SunDeckWinCompanion.exe` 运行，避免 `exe` 或 `build\ui\` 目录被文件锁占用导致复制失败。
- **CMake 测试目标结构**：`FileDownloadReceiverTests.cpp`、`FloatingDockLayoutTests.cpp`、`ProtocolMessagesTests.cpp` 链接无 Boost 的 `sundeck_sync_core`；`SyncHttpClientTests.cpp` 位于 `if(WIN32)` 目标分支下，依赖 `Boost::beast` 与系统库 `ws2_32/crypt32/bcrypt/psapi`。
- **透明控制坞与焦点排障锚点**：若在特定 Win11 显卡驱动或缩放比下观察到控制坞底色不透明或轻微抢焦点，请优先核查 [FloatingDockWindow.cpp](../apps/win-companion/src/ui/FloatingDockWindow.cpp) 中的 `DwmExtendFrameIntoClientArea`、`ICoreWebView2Controller2::put_DefaultBackgroundColor({0,0,0,0})`、`WS_EX_NOACTIVATE`、`WM_MOUSEACTIVATE -> MA_NOACTIVATE` 以及 [main.cpp](../apps/win-companion/src/main.cpp) 中的 `SyncDockVisibility`。
- **安全与红线不变量**：
  - 严禁在 `%LOCALAPPDATA%\SunDeck\logs\` 或 `~/Library/Logs/SunDeck/` 中打印原始 Bearer Token、6 位配对 PIN、`SUNDECK1...` 授权码或剪贴板正文。
  - 若双端联调需临时使用测试 Ed25519 公钥，验收收尾前务必恢复默认占位公钥，严禁将生产私钥存入仓库。
  - 严禁恢复任何 `WH_KEYBOARD_LL`、`SendInput`、`SetWindowsHookEx` 或对 `Moonlight.exe` 的进程注入/子类化。

---

## 6. Suggested Skills（下一位 Windows Agent 按需加载）

- `diagnosing-bugs`：当 MSVC `/W4 /utf-8 /permissive-` 编译、Catch2 CTest（含回环 TLS 下载/取消用例）或透明 WebView2 控制坞无焦点行为出现异常时使用。
- `tdd`：若 Windows 侧需要针对修复问题补充 Catch2 回归用例时使用。
- `code-review`：Windows 构建、CTest 与双端真机联调全数通过后，对整体 Phase 2 改动执行最终 Standards + Spec 双轴收尾核查。

---

## 7. Windows 本机与双端验收记录（已回填）

- [x] **MSVC + CMake 编译通过**：在仓库根目录执行 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-win.ps1 -VcpkgRoot D:\software\vcpkg`；环境为 Visual Studio 18 Community、MSVC `19.51.36244`（v143 / `14.51.36231`）、CMake `4.3.2`、Ninja + vcpkg `x64-windows`。最终全量构建零编译错误/警告，`SunDeckWinCompanion.exe`、`WebView2Loader.dll` 与最新 `ui\` 齐备。
- [x] **Catch2 v3 CTest 全量通过**：最终 **51/51 passed，0 failed**（1.75s）。`ProtocolMessagesTests`、`FileDownloadReceiverTests`、`FloatingDockLayoutTests`、`SyncHttpClientTests` 四组 Phase 2 用例均通过；新增 `successful remote state sync clears only recovered remote control errors` 回归用例通过。主控台文件夹拖放为 WebView2 DOM 路径，现有 Catch2 无对应测试接缝，采用 TypeScript/Vite 生产构建与原路径真机回归验证。
- [x] **双端真机验收（用户确认范围）**：Borderless 全屏控制坞透明、150ms 展开/800ms 收回、不抢焦点；遥控双向同步与原地 HiDPI 通过；`SUNDECK_ENFORCE_LICENSE=1` 下缩放、键位和双向文件均统一 `LICENSE_PRO_REQUIRED` 且回滚；Win→Mac、Mac→Win、目录 ZIP 提示、同名防覆盖、大文件进度/取消及 Explorer 定位通过；回 Win ↔ 回远程闭环通过。
- [x] **收尾确认**：Standards & Spec 审查确认无红线硬违规或 Phase 3/4 范围扩张；Mac 审查项（`.hudWindow` 材质与遥控组合更新 All-or-Nothing 原子回滚）已修复并经 `./scripts/build-mac.sh`（70/70 + 3/3）全量通过；Windows 侧 51/51 CTest 与真机核心清单均已通过。2 项用户主动确认暂缓/保留项见 §7.1，Phase 2 正式收尾闭环，可启动 Phase 3。

### 7.1 已关闭的审查问题与用户确认的非阻断保留项

- **Mac 规格偏差（✅ 已于 2026-12-05 收尾修复并验证）**：
  - `MacFileDropDock` 已通过 `NSVisualEffectView`（`.hudWindow` / `.behindWindow`）补齐 HUD 毛玻璃材质（未改动用户已确认可接受的停靠坐标逻辑）。
  - `SyncRemoteControlBridge.live` 组合更新已调整为先执行 `preventSleepEnabled` 与 `displayScaleMode` 两项可失败操作，并在缩放失败时自动回滚先前的 `preventSleepEnabled` 状态，确认全部成功后再提交键位与剪贴板变更；已补充 `testLiveRemoteControlBridgeCombinedUpdateIsAllOrNothingOnFallibleErrors` 单测验证。
- **用户明确确认的保留/暂缓项（非阻断后续打磨）**：
  - **Mac 悬浮坞定位**：真机观察偏右下（70% 锚点实现与 `frame` 计算视觉预期存在差异）；用户明确决定保持现状不改，已实测与 Windows 控制坞互不遮挡。
  - **Windows 垂直拖拽**：悬停 150ms 先展开导致收起态拖拽不易触发；用户明确决定暂缓该功能与位置记忆，不标为已通过，后续迭代按需优化。
- **非阻断代码气味**：评审另指出前端 Switch 重复、文件唯一命名逻辑重复及协议字符串/领域模型可进一步整理；作为后续重构建议记录，不影响已验证行为。
