# SunDeck Milestone 4 最终验收与收尾报告：Mac 与 Windows 全量 DoD 闭环通过

> **更新日期**：2026-11-30  
> **适用分支**：`main`  
> **当前状态**：✅ **Milestone 4 全部核心交付与双端真机 DoD 已闭环通过**（Mac `SunDeckCoreTests` **60/60** + `SunDeckCLITests` **3/3** + `dist/SunDeck.app` 组装通过；Windows 完整构建 + CTest **39/39** 通过；双端 V1 Pro 授权自动下发、`mac_sync` 独立验签与无 Mac 连接重启 DPAPI 恢复均已实测通过，双端已清理测试授权并恢复默认占位公钥）。

---

## 1. 必读权威资料（按顺序读取，勿重复抄写）

1. `AGENTS.md` — GPL-3.0 隔离红线、依赖协议白名单（`libsodium` 为 `ISC` 合规）、日志脱敏、Windows 进程边界约束。
2. `docs/MILESTONE_4_RESEARCH.md` — Sunshine 配置键核查、IOKit 双断言边界、`CryptoKit` 与 `libsodium` 互通核查。
3. `docs/MILESTONE_4_PLAN.md` — 已确认的 M4 架构方案、共享测试向量 `V1–V7` 与 §8 已定稿设计决策（Free + Pro 一次性买断、选项 A 默认软门控 + `SUNDECK_ENFORCE_LICENSE=1` 开关、可替换占位公钥）。
4. `docs/PROTOCOL.md`（§2, §3, §6）与 `packages/protocol-schemas/`（`license.schema.json`、`pairing.schema.json`、`ipc.schema.json`）。

严禁下载、查看或引用 Sunshine/Moonlight 源码，严禁在 Windows 端恢复 `WH_KEYBOARD_LL` / `SendInput` / `src/keymap/`。

---

## 2. 已完成并已验证的工作（Mac 端 + Win 前端）

### 2.1 Mac 端（`apps/mac-companion` & `scripts/build-mac.sh`）
- `Core/Power/PowerAssertionManager.swift` + `VirtualDisplayManager.swift`：接入 IOKit 会话级 `PreventUserIdleSystemSleep` + `PreventUserIdleDisplaySleep` 断言（随 `session_start` 创建，随 `session_stop`、`SunshineWatchdog` 超时、WindowServer 终止、`shutdown()`/`SIGTERM` 必释放）及菜单栏独立空闲防休眠开关；已接通 IPC `power_assertion_active` / `power_assertion_released`。
- `Core/Sunshine/SystemDiagnostics.swift` & `SunshineConfigManager.swift`：无弹窗权限检测（`CGPreflightScreenCaptureAccess`、`AXIsProcessTrusted` + 系统设置深链）、Sunshine/Tailscale/公网 IPv6 体检、`sunshine.conf.bak` 原子备份 + 同目录临时文件 `fsync` + `rename(2)` 原子替换、幂等无损合并 `global_prep_cmd`、一键回滚、`apps.json` 只读巡检。
- `Core/License/Ed25519LicenseVerifier.swift` & `LicenseManager.swift` + `SyncServer.swift`：`CryptoKit` Ed25519 离线验签、`0600` 持久化 `license.key`，通过 `POST /api/v1/pair` 与 `GET /api/v1/status` 自动下发已签名 `license_key`。
- `UI/OnboardingWindow.swift` & `UI/SunDeckApp.swift`：四步式体检向导（首次未完成且缺权限/未配钩子时自动弹出）与菜单栏防休眠/授权状态集成。
- **Mac 验证结果**：执行 `./scripts/build-mac.sh` 全部通过——`SunDeckCoreTests` **58/58 通过**（含 `LiveIOPMAssertionDriver` 实测 `pmset -g assertions` 断言创建与释放、原子配置备份/回滚、共享向量 `V1–V7`、TLS 端到端下发）、`SunDeckCLITests` **3/3 通过**、`dist/SunDeck.app` 组装完成。

### 2.2 Windows 端（本机 C++ 编译与单测已通过，详见 §6）
- `apps/win-companion/vcpkg.json` & `CMakeLists.txt`：新增白名单依赖 `libsodium`（`ISC`），链接 `unofficial-sodium::sodium` 至 `sundeck_sync_core`。
- `apps/win-companion/src/license/LicenseVerifier.{hpp,cpp}` & `LicenseStore.{hpp,cpp}`：实现 `libsodium` `crypto_sign_verify_detached` + `sodium_base642bin`（严格对齐 `license.schema.json`）及 DPAPI `%LOCALAPPDATA%\SunDeck\license.dat` 持久化；默认内置 32 字节占位公钥（与 Mac 端完全一致，无生产私钥）。
- `apps/win-companion/src/sync/SyncClientService.{hpp,cpp}`：在 `DoPair` 与 WS 连接后 `RefreshServerStatus()`（`GET /api/v1/status`）自动接收并独立验签缓存 `license_key`；新增 `ImportManualLicense`、`ClearLocalLicense`。
- `apps/win-companion/tests/LicenseVerifierTests.cpp`：覆盖跨端共享测试向量 `V1–V7`、严格/软门控 `LicenseEntitlements`、`Redactor` 脱敏回归及 Win32 DPAPI 读写回环。
- `apps/win-companion/src/main.cpp`、`frontend/src/bridge.ts`、`frontend/src/App.tsx`、`scripts/build-win.ps1`：新增四步 Onboarding 清单卡片与离线授权管理卡片。
- **前端验证结果**：`apps/win-companion/frontend` 已实测通过 `npx tsc --noEmit` 与 `npm run build`。

---

## 3. Windows Agent 原接手待办（执行结果见 §6）

1. **vcpkg 依赖拉取 + MSVC Release 构建 + Catch2 v3 全量单测**
   - 在 `apps\win-companion` 执行：
     ```powershell
     cd apps\win-companion
     powershell -NoProfile -ExecutionPolicy Bypass -File ..\..\scripts\build-win.ps1 -VcpkgRoot <本机-vcpkg-root>
     ```
   - 核对：
     - `vcpkg` 成功安装 `libsodium`（`unofficial-sodium`）并由 CMake 正常链接；
     - `/W4 /utf-8 /permissive-` 零编译错误；
     - Catch2 v3 全量通过（保留 M3 既有 34 项测试 + 新增 `LicenseVerifierTests.cpp` 全部用例，包含 DPAPI 落盘与 `Redactor` 脱敏回归）。
2. **启动与 WebView2 UI 验证**
   - 先确认无残留旧版 `SunDeckWinCompanion.exe` 进程，然后运行 `apps\win-companion\build\SunDeckWinCompanion.exe --settings`。
   - 检查新增的 **四步 Onboarding 清单卡片** 与 **离线授权管理卡片** 渲染正常、交互无控制台报错；验证手动导入测试向量 `kV1PerpetualPro`（需使用测试公钥编译，或通过 Mac 端联调）/ 畸形 Key 拒绝提示 / 清除授权状态刷新。
3. **M4 双端联调与 PRD §7 DoD 最终验收**
   - 与 Mac 端完成配对/刷新状态：确认 Mac 端导入有效 Key 后，Windows 端通过 `/api/v1/pair` 或 `/api/v1/status` 自动同步并在离线重启 `SunDeckWinCompanion.exe` 后仍通过 DPAPI 缓存保持 Pro 状态（测试向量联调时注意双端需一致使用测试公钥，联调完务必恢复默认占位公钥，严禁将生产私钥写入仓库）。
   - 如在 Windows 侧修复了编译警告/Bug，重新运行完整 `build-win.ps1` 并更新验收记录。

---

## 4. 注意事项与风险提示

- **日志脱敏**：严禁在日志中打印原始 `SUNDECK1...` Key、Bearer Token 或配对 PIN。
- **公钥一致性**：`apps/mac-companion/Core/License/Ed25519LicenseVerifier.swift` 与 `apps/win-companion/src/license/LicenseVerifier.hpp` 中的默认占位公钥为同一个 32 字节公钥（对应私钥已销毁，仅作发布前占位）；双端联调测试时如需真实下发测试 Key，可临时在本地测试分支/夹具注入测试公钥，提交前勿误删或泄漏私钥。
- **切勿改动已验证基线**：保留默认端口 `48100`、保留 `SunDeckFrontendAssets ALL` 构建复制逻辑、不要修改 Mac 已验证的 B2 键位/虚拟屏核心逻辑。

---

## 5. Suggested Skills

- `diagnosing-bugs`：若 MSVC 编译（`/W4 /permissive-`）、`vcpkg` `unofficial-sodium` 链接或 Catch2 用例出现报错，按“复现 → 最小化 → 假设 → 验证 → 回归测试”排查修复。
- `code-review`：Windows 验收通过后，对 M4 整体改动做 Standards / Spec 双轴收尾检查。
- `tdd`：若在 Windows 侧补充 UI Bridge 或授权状态边界用例，采用测试先行补齐回归。

---

## 6. Windows 本机验收记录（2026-11-29）

### 6.1 已通过

- 在 `apps\win-companion` 使用 `D:\software\vcpkg` 执行完整 `scripts\build-win.ps1`：前端 TypeScript/Vite 构建成功，vcpkg 安装并链接 `libsodium:x64-windows@1.0.22#1`（ISC）；Visual Studio 18 / MSVC 14.51 的实际编译参数包含 `/W4 /utf-8 /permissive-`。
- 首次编译在 `LicenseVerifier.hpp` 默认实参 `DefaultClock()` 触发 C2440；改为函数引用 `DefaultClock` 后原失败消失。最终恢复默认占位公钥后再次运行不跳过任何阶段的完整构建，产物与 `ui\`/`WebView2Loader.dll` 齐全。
- CTest **38/38 通过（0 失败）**：保留 M3 34 项，新增 M4 4 项（V1–V7、严格/软门控、License 脱敏、DPAPI 读写回环）。
- `SunDeckWinCompanion.exe --settings` 的 WebView2 中四步向导和离线授权卡片正常渲染；向导收起/展开、从 Mac 刷新状态、清除授权按钮可用。默认公钥最终产物已与 `192.168.3.72:48100` 的 Mac 建立 WSS。
- 使用临时 RFC 8032 测试公钥及构建目录下独立 `LOCALAPPDATA` 验收 V1：生产 `LicenseVerifier`/`LicenseStore` 保存后新进程读取为 Pro；真实应用在无配对凭据、未连接 Mac 的重启中显示“Pro 买断永久 / Windows 本地导入”。点击清除后 UI 回到 Free 且 `license.dat` 删除。测试公钥、测试授权与一次性 harness 均已清理，真实用户凭据未读取或改写。
- 源码检索未发现 `WH_KEYBOARD_LL`、`SendInput`、`SetWindowsHookEx` 或 `src/keymap/`；保留只读 `FocusMonitor`、DPAPI 与默认关闭的可选 `RegisterHotKey`。

### 6.2 尚存的非阻断后续事项（发版前/后续迭代）

- **生产 Ed25519 公钥替换**：当前双端均已恢复为同一 32 字节默认占位公钥（仓库严禁存放生产私钥）；正式商业发版前需替换为正式生产公钥。
- **Windows 客户端侧严格门控预拦**：`SUNDECK_ENFORCE_LICENSE=1` 下 Mac 服务端已对 `/api/v1/blobs`、`/api/v1/files/upload`、WS `imageSync`、本地图片推送、虚拟屏动态 HiDPI 及 B2 UU 办公键位全路径强制门控；Windows 客户端 UI/入口在严格门控下的本地预拦可按需在发版前补齐。

---

## 7. Mac 端 M4 收尾修复与双端最终联调验收记录（2026-11-29 ~ 2026-11-30）

1. **Onboarding 跳过语义**：`OnboardingWindow.swift` 增加“跳过向导”按钮调用 `delegate.skipOnboarding()`；新增纯函数 `OnboardingPolicy.shouldAutoPresent(...)` 并补 `testOnboardingPolicySuppressesAutoPresentAfterCompleteOrSkip` 单测。
2. **全新安装回滚语义**：`SunshineConfigManager.swift` 在原本不存在 `sunshine.conf` 时不再写入伪造的 `sunshine.conf.bak`，`auditCurrentConfig().backupExists` 返回 `false` 且 `restoreFromBackup()` 明确报错，保留既有配置修改前的原子备份/替换/回滚路径不变。
3. **Mac 严格门控全路径覆盖（`SUNDECK_ENFORCE_LICENSE=1`）**：
   - `MacKeymapEngine` / `MacInputInterceptor` / `SunDeckApp` 接入 `uuOfficeAllowed`（默认 `true`，软门控不变），在严格 Free 下覆盖启动默认模式、菜单栏禁用与 `Ctrl+Alt+K` 快捷键循环（仅在 `macPhysical ↔ bypass` 切换），未改动 `CGEventTap` 线程、魔数、进程隔离与防卡键释放逻辑；补 `testStrictLicenseGateBlocksUUOfficeOnStartupMenuAndHotkeyCycle`。
   - `SyncServer.swift` 补齐 `handleLocalClipboardChange(.image)` 与 `handleIncomingClientMessage(.imageSync)` 的 `capabilities.clipboardImage` 校验。
4. **V1–V7 共享测试矩阵补齐**：双端测试（`LicenseVerifierTests.swift` & `LicenseVerifierTests.cpp`）同步补齐 87 字符签名与 RFC 8032 预签名非法 JSON / 缺 `license_id` / `extra_field` 字节一致向量。
5. **双端阶段 1–4 真机联调与恢复实测（2026-11-30 用户实测确认全部通过）**：
   - **阶段 1（Mac 临时测试公钥 + V1 激活）**：Mac 端成功导入 `V1_PerpetualPro` 并显示买断永久 Pro，`license.key` 权限为 `0600`。
   - **阶段 2（Windows 自动下发与独立验签）**：Windows 端通过配对/状态刷新自动接收 `license_key`，经 `libsodium` 独立验签通过并落盘 DPAPI `license.dat`，状态显示 `Pro 买断永久`、`Mac 端配对同步`（`mac_sync`）。
   - **阶段 3（Windows 离线重启 DPAPI 恢复）**：停止 Mac Companion 后重启 Windows Companion，未连接 Mac 状态下仍从 DPAPI 缓存恢复为 `Pro 买断永久`。
   - **阶段 4（清理与最终门禁）**：双端均已清除测试授权文件并恢复默认占位公钥；Mac 端 `./scripts/build-mac.sh`（`SunDeckCoreTests` **60/60**、`SunDeckCLITests` **3/3**、`dist/SunDeck.app`）与 Windows 端 `scripts\build-win.ps1`（CTest **39/39**）均全量通过。

### 6.3 Moonlight 自定义安装路径与向导状态修复

- 新增只读 `MoonlightDetector`：保留默认安装目录检测，使用 `EnumProcesses` + `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION)` + `QueryFullProcessImageNameW` 识别运行中的自定义路径 `Moonlight.exe`；不读取 Moonlight 配置、不注入输入、不挂接窗口。
- 已验证路径写入 `sync_settings.json` 的 `moonlight_path`，设置页提供“手动选择 Moonlight.exe”文件对话框；焦点变化不再改变已安装判定。
- 第 2 步改用持久化的 `moonlight_optimized` 用户确认，不再以 Moonlight 聚焦或 Mac 配对状态冒充设置检查结果。
- 新增自定义路径 Catch2 回归用例；最终完整构建 **39/39 CTest 通过**。本机实测在 Moonlight 未聚焦时仍正确显示 `D:\Moonlight\Moonlight.exe`，手动选择对话框可用，路径与第 2 步确认均可跨重启恢复；验收中的代为确认已撤销。
