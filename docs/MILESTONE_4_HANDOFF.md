# SunDeck Milestone 4 阶段性交接报告：Mac 端已验证通过，Windows 端待本机 MSVC 编译、Catch2 单测与联调验收

> **更新日期**：2026-11-29  
> **适用分支**：`main`  
> **当前状态**：Mac 端 Phase 1/2（IOKit 防休眠、Sunshine 体检与原子配置、Ed25519 离线授权、`OnboardingWindow`、`build-mac.sh`）及 Windows 端 Phase 3/4 代码与前端资源构建均已提交；**Windows C++20 编译（MSVC + vcpkg 拉取 `libsodium`）、Catch2 v3 单元测试与双端真机 DoD 联调待在 Windows 开发机执行**。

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

### 2.2 Windows 端（已落地源码与前端构建，待 Win 本机 C++ 编译验证）
- `apps/win-companion/vcpkg.json` & `CMakeLists.txt`：新增白名单依赖 `libsodium`（`ISC`），链接 `unofficial-sodium::sodium` 至 `sundeck_sync_core`。
- `apps/win-companion/src/license/LicenseVerifier.{hpp,cpp}` & `LicenseStore.{hpp,cpp}`：实现 `libsodium` `crypto_sign_verify_detached` + `sodium_base642bin`（严格对齐 `license.schema.json`）及 DPAPI `%LOCALAPPDATA%\SunDeck\license.dat` 持久化；默认内置 32 字节占位公钥（与 Mac 端完全一致，无生产私钥）。
- `apps/win-companion/src/sync/SyncClientService.{hpp,cpp}`：在 `DoPair` 与 WS 连接后 `RefreshServerStatus()`（`GET /api/v1/status`）自动接收并独立验签缓存 `license_key`；新增 `ImportManualLicense`、`ClearLocalLicense`。
- `apps/win-companion/tests/LicenseVerifierTests.cpp`：覆盖跨端共享测试向量 `V1–V7`、严格/软门控 `LicenseEntitlements`、`Redactor` 脱敏回归及 Win32 DPAPI 读写回环。
- `apps/win-companion/src/main.cpp`、`frontend/src/bridge.ts`、`frontend/src/App.tsx`、`scripts/build-win.ps1`：新增四步 Onboarding 清单卡片与离线授权管理卡片。
- **前端验证结果**：`apps/win-companion/frontend` 已实测通过 `npx tsc --noEmit` 与 `npm run build`。

---

## 3. Windows Agent 接手后的待办任务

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
