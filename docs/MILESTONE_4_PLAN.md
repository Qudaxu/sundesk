# SunDeck Milestone 4 实现计划：配置向导、IOKit 防休眠与 Ed25519 离线授权商业化底座

> **状态**：✅ 已完成并完成双端真机 DoD 验收（2026-11-30，详见 [`MILESTONE_4_HANDOFF.md`](./MILESTONE_4_HANDOFF.md)）  
> **目标里程碑**：Milestone 4（Mac/Win 四步式 Onboarding 体检向导、IOKit 会话级与空闲防休眠断言、双端统一 Ed25519 离线授权底座与跨端下发）  
> **商业模式**：Free 基础版 + Pro 一次性买断（Ed25519 离线永久 Key，`expires_at: null`）  
> **技术栈**：`Swift 5.10+ / IOKit / CryptoKit / CoreGraphics / ApplicationServices / SwiftUI`（`apps/mac-companion`）+ `C++20 + CMake + vcpkg (libsodium) + Win32 DPAPI + WebView2 / React 19 / Tailwind CSS v4`（`apps/win-companion`）  
> **前置调研**：[`MILESTONE_4_RESEARCH.md`](./MILESTONE_4_RESEARCH.md)  
> **关联规范**：[`AGENTS.md`](../AGENTS.md)、[`SunDeck_PRD.md`](./SunDeck_PRD.md)（§2, §4, §6.4, §6.5, §7 Milestone 4）、[`PROTOCOL.md`](./PROTOCOL.md)（§2, §3, §6）、[`license.schema.json`](../packages/protocol-schemas/license.schema.json)、[`pairing.schema.json`](../packages/protocol-schemas/pairing.schema.json)、[`ipc.schema.json`](../packages/protocol-schemas/ipc.schema.json)、[`MILESTONE_3_HANDOFF.md`](./MILESTONE_3_HANDOFF.md)

---

## 1. 目标、范围边界与合规红线

### 1.1 明确包含（Milestone 4）

1. **IOKit 防休眠断言管理（`apps/mac-companion/Core/Power/`）**：
   - 双作用域电源断言管理器 `PowerAssertionManager`（支持协议注入便于 XCTest 确定性测试）：
     - **串流会话断言**：同时持有 `kIOPMAssertionTypePreventUserIdleSystemSleep` + `kIOPMAssertionTypePreventUserIdleDisplaySleep`，与 `VirtualDisplayManager` 会话生命周期强绑定（`session_start` 获取，`session_stop` / `SunshineWatchdog` 超时 / WindowServer 终止 / `shutdown` / `SIGTERM` / `deinit` 必释放）。
     - **菜单栏空闲防休眠开关（可选，默认关闭）**：独立持有 `kIOPMAssertionTypePreventUserIdleSystemSleep`，互不干扰会话断言。
   - 完整接通 `IPCProtocol` 的 `SessionStartResponse.power_assertion_active`、`SessionStopResponse.power_assertion_released` 与 `StatusResponse.power_assertion_active`。
2. **Mac 环境/网络体检与 Sunshine 无损一键配置（`apps/mac-companion/Core/Sunshine/`）**：
   - 环境体检：Sunshine 安装路径与进程 PID 检测、屏幕录制（`CGPreflightScreenCaptureAccess`）与辅助功能（`AXIsProcessTrusted`）无弹窗状态检测 + 系统设置深链跳转、公网单播 IPv6 与 Tailscale（`100.64.0.0/10` / `fd7a:115c:a1e0::/48`）复用 `NetworkAddressDiscovery` 体检。
   - `sunshine.conf` 安全解析、办公预设注入与回滚：按行保留注释与未知键，**强制先原子备份 `sunshine.conf.bak`，同目录临时文件 + `fsync` + `rename(2)` 原子替换**；幂等无损合并 `global_prep_cmd`；只读检查 `apps.json` 的 `exclude-global-prep-cmd` 异常并告警；支持从 `sunshine.conf.bak` 一键回滚及安全重启 Sunshine 引导（支持 Keychain REST `POST /api/restart` 或 `brew services restart sunshine` 提示 + PID 变化检测）。
3. **双端 Ed25519 离线授权底座与跨端下发（`apps/mac-companion/Core/License/` & `apps/win-companion/src/license/`）**：
   - 双端严格对齐 `SUNDECK1.<payload_b64>.<sig_b64>` 规范：无填充 URL-safe Base64、对 ASCII `"SUNDECK1." + payload_b64` 执行 Ed25519 detached 验签、严格校验 `license.schema.json` 字段与 `expires_at`（支持买断制 `null` 与限时时间戳）。
   - Mac 端使用 `CryptoKit.Curve25519.Signing.PublicKey`，受保护持久化至 `~/Library/Application Support/SunDeck/license.key`（POSIX `0600` + 原子写）；接入 `SyncServer` 预留的 `licenseKeyProvider` 闭包，使 `POST /api/v1/pair` 与 `GET /api/v1/status` 自动下发已签名 `license_key` 原件与 `license_tier` / `capabilities`。
   - Windows 端在 `vcpkg.json` 新增 `libsodium`（**ISC** 协议），封装纯 C++20 `LicenseVerifier`（`crypto_sign_verify_detached` + `sodium_base642bin`）进入 `sundeck_sync_core`，使用 DPAPI 独立持久化至 `%LOCALAPPDATA%\SunDeck\license.dat`；收到 Mac 下发的 `license_key` 后自动独立验签缓存，同时保留手动粘贴导入入口。
   - 严禁将生产签名私钥写入仓库；测试用密钥对仅存于单测夹具。
4. **Mac/Win 四步式 Onboarding 体检向导与授权管理界面（`apps/mac-companion/UI/` & `apps/win-companion/frontend/`）**：
   - Mac 端新增独立窗口 `OnboardingWindow.swift`（四步体检：环境权限 → 网络与地址 → Sunshine 办公预设注入与重启 → 配对与授权）与授权管理视图，菜单栏增加“配置向导”、“防休眠状态与空闲防休眠开关”、“授权状态（Free/Pro）”入口。
   - Windows 端在现有 React 19 + Tailwind v4 设置页中新增“快速引导（四步清单：安装 Moonlight → 开启捕获系统快捷键与 4:4:4 → 配对 Mac → 激活/验证授权）”与“离线授权管理”卡片，扩展 `SettingsWindow` WebView2 Bridge 与 `SyncClientService` 授权自动同步。
5. **构建与分发脚本最小适配**：
   - 核查并最小适配 `scripts/build-mac.sh`（补充可执行的 SwiftPM Release 构建 + `.app` 组装与可选签名骨架）与 `scripts/build-win.ps1`（适配 `libsodium` 依赖与校验报告）。

### 1.2 严守红线与不破坏既定基线

- **零 GPL 污染**：严禁引入任何 Sunshine/Moonlight 源码或二进制，严禁引入白名单外依赖。
- **不破坏 M1/M2/M3**：保持 SyncServer 默认端口 `48100`、保持 Mac B2 `CGEventTap` + `CursorVisibilityGuard` 不退化、保持 Windows **绝不恢复** `WH_KEYBOARD_LL` / `SendInput` / `src/keymap/`、保持 Catch2 M3 34/34 基线全通过。

---

## 2. 总体架构与核心时序

### 2.1 Milestone 4 模块拓扑图

```mermaid
flowchart TB
    subgraph Mac["macOS Companion (apps/mac-companion)"]
        VDM["VirtualDisplayManager\n(M1)"]
        PWR["PowerAssertionManager\n(IOKit System+Display Sleep)"]
        SUN["SunshineSetupManager\n(体检 / 原子备份 / 预设注入)"]
        LIC_M["LicenseManager\n(CryptoKit Ed25519 + 0600 存储)"]
        SYNC_M["SyncServer (:48100)\n(pair / status 下发 license_key)"]
        IPC_M["IPCServer (sundeck.sock)\n(power_assertion_active/released)"]
        UI_M["MenuBarExtra + OnboardingWindow\n+ LicenseSheet"]

        VDM <--> PWR
        VDM <--> IPC_M
        LIC_M --> SYNC_M
        LIC_M --> UI_M
        SUN --> UI_M
        PWR --> UI_M
    end

    subgraph Win["Windows Companion (apps/win-companion)"]
        SYNC_W["SyncClientService\n(Boost.Beast + OpenSSL Pinning)"]
        LIC_W["LicenseManager\n(libsodium Ed25519 + DPAPI license.dat)"]
        UI_W["SettingsWindow (WebView2)\nReact Onboarding + License Panel"]

        SYNC_W -->|"pair/status 收到 license_key"| LIC_W
        UI_W <-->|"手动导入 / 状态查询"| LIC_W
        UI_W <--> SYNC_W
    end

    SYNC_M <== "TLS 1.2+ HTTPS/WSS (:48100)" ==> SYNC_W
```

### 2.2 Ed25519 跨端授权同步与离线降级时序

```mermaid
sequenceDiagram
    participant User as 用户
    participant MacLic as Mac LicenseManager (CryptoKit)
    participant MacSrv as Mac SyncServer (:48100)
    participant WinSync as Win SyncClientService
    participant WinLic as Win LicenseManager (libsodium + DPAPI)

    User->>MacLic: 导入 SUNDECK1.<payload_b64>.<sig_b64>
    MacLic->>MacLic: 严格 Base64 + CryptoKit Ed25519 验签 + expires_at 校验
    MacLic->>MacLic: 原子写入 license.key (0600)
    WinSync->>MacSrv: POST /api/v1/pair 或 GET /api/v1/status
    MacSrv->>MacLic: 调用 licenseKeyProvider()
    MacSrv-->>WinSync: 返回 { license_tier, license_key, capabilities }
    WinSync->>WinLic: TryImportFromServer(license_key)
    WinLic->>WinLic: libsodium crypto_sign_verify_detached 独立验签
    alt 验签通过且未过期
        WinLic->>WinLic: DPAPI CryptProtectData 写入 license.dat
        WinLic-->>WinSync: 状态更新为 Pro (离线重启仍有效)
    else 验签失败或已过期
        WinLic-->>WinSync: 拒绝覆盖，降级 Free 并记录脱敏告警
    end
```

---

## 3. 核心模块详细设计

### 3.1 模块 1：IOKit 防休眠断言（`apps/mac-companion/Core/Power/`）

- **`IOPMAssertionDriver` 协议**：
  ```swift
  public enum PowerAssertionKind: String, Sendable {
      case preventUserIdleSystemSleep = "PreventUserIdleSystemSleep"
      case preventUserIdleDisplaySleep = "PreventUserIdleDisplaySleep"
  }

  public protocol IOPMAssertionDriver: Sendable {
      func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32
      func releaseAssertion(id: UInt32) -> Bool
  }
  ```
  - `LiveIOPMAssertionDriver` 调用 `IOKit.pwr_mgt` 的 `IOPMAssertionCreateWithName` 与 `IOPMAssertionRelease`。
- **`PowerAssertionManager`**：
  - 线程安全（内部 `NSLock`），维护两个独立状态：
    - `sessionSystemID: UInt32?` + `sessionDisplayID: UInt32?`（串流会话级断言）。
    - `idleSystemID: UInt32?`（菜单栏空闲防休眠断言）。
  - 核心方法：
    - `acquireSessionAssertions(reason:)`：幂等获取 System + Display 两个断言；若第二个失败则回滚释放第一个，保证原子性。
    - `@discardableResult releaseSessionAssertions(reason:) -> Bool`：释放全部会话断言，若此前有活跃会话断言则返回 `true`，否则 `false`（精准驱动 `SessionStopResponse.power_assertion_released`）。
    - `setIdleKeepAwake(_ enabled: Bool)`：独立开关菜单栏空闲防休眠，不触碰会话断言。
    - `releaseAll(reason:)`：释放会话 + 空闲全部断言，在 `VirtualDisplayManager.shutdown()` 与 `deinit` 中调用。
  - 与 `VirtualDisplayManager` 集成：
    - 注入 `powerManager: PowerAssertionManager = PowerAssertionManager()`。
    - `sessionStart` 虚拟屏激活成功后调用 `powerManager.acquireSessionAssertions(...)`，响应写入 `powerAssertionActive: powerManager.isSessionAssertionActive`。
    - `sessionStop`（待机回退路径与销毁路径）、`SunshineWatchdog` 超时（经 `sessionStop`）、`handleSystemTermination`、`destroyVirtualDisplayLocked` 均调用 `powerManager.releaseSessionAssertions(...)`，响应写入 `powerAssertionReleased`。
    - `status` 与 `VirtualDisplayStateSnapshot.powerAssertionActive` 返回 `powerManager.isAnyAssertionActive`。

### 3.2 模块 2：Mac 环境体检与 Sunshine 配置原子写入（`apps/mac-companion/Core/Sunshine/`）

1. **`SystemDiagnostics.swift`**：
   - `checkPermissions()`：调用 `CGPreflightScreenCaptureAccess()` 与 `AXIsProcessTrusted()`（零弹窗），附带系统设置深链常量：
     - `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture`
     - `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`
   - `checkSunshineInstallation()`：只读检查 `/opt/homebrew/bin/sunshine`、`/usr/local/bin/sunshine`、`/Applications/Sunshine.app`、`~/.config/sunshine/sunshine.conf` 及活跃 `sunshine` 进程 PID。
   - `checkNetwork()`：复用 `NetworkAddressDiscovery.discoverCandidates()` 聚合公网单播 IPv6、Tailscale IPv4/IPv6 与 LAN 地址状态。
2. **`SunshineConfigManager.swift`**（严格遵守 `AGENTS.md` 原子备份与替换铁律）：
   - **解析与保真编辑**：逐行读取 `sunshine.conf`，保留全部 `#` 注释、空行和未涉及的自定义配置项。
   - **办公预设键集**（经官方文档核实）：
     - `address_family = both`
     - `encoder = videotoolbox`
     - `vt_coder = auto`
     - `vt_software = auto`
     - `vt_realtime = enabled`
     - `hevc_mode = 3`
     - `global_prep_cmd`：解析既有 JSON 数组，保留非 `sundeck-cli` 条目，幂等更新/插入：
       `{"do":"<cliPath> session start","undo":"<cliPath> session stop"}`
   - **原子备份与替换流程**：
     1. 确保 `~/.config/sunshine/` 存在；
     2. 若 `sunshine.conf` 存在，将其原字节写入同目录 `.sunshine.conf.bak.<uuid>.tmp` → `fsync` → `rename(2)` 为 `sunshine.conf.bak`；
     3. 将生成的新配置写入同目录 `.sunshine.conf.<uuid>.tmp`（保持原文件权限，默认 `0644`）→ `fsync` → `rename(2)` 原子覆盖 `sunshine.conf`；
     4. 任一步骤失败则清理 `.tmp` 且绝不破坏原 `sunshine.conf`。
   - **一键回滚**：`restoreFromBackup()` 读取 `sunshine.conf.bak` 并通过同目录临时文件 + `rename(2)` 原子恢复。
   - **`apps.json` 只读巡检**：检查是否存在 `"exclude-global-prep-cmd": "true"` 或 `true`，返回受影响应用名列表供向导告警。
   - **安全重启辅助**：支持在已配置 Keychain 凭据时调用 `POST https://127.0.0.1:47990/api/restart`，否则返回 `brew services restart sunshine` 引导与进程 PID 变化监听。

### 3.3 模块 3：双端 Ed25519 离线授权（Mac `CryptoKit` + Win `libsodium`）

1. **统一数据结构与校验规则（对齐 `license.schema.json`）**：
   - 字符串正则：`^SUNDECK1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{86}$`
   - 严格无填充 URL-safe Base64 解码：拒绝 `+`、`/`、`=`、空白符及非法尾位；签名解码后长度必须严格为 `64` 字节。
   - Ed25519 detached 验签：对 ASCII `"SUNDECK1." + payload_b64` 验签。
   - JSON Schema 严格校验：`additionalProperties: false`，校验 `license_id`（有效 UUID）、`tier`（`"free" | "pro"`）、`issued_at`（`>= 0`）、`expires_at`（`null` 或 `>= 0`）、`max_mac_hosts`（`>= 1`）、`max_controllers`（`null` 或 `>= 1`）、可选 `holder_hash`（64 位小写 Hex）。
   - 时间有效性校验：若 `expires_at != null` 且 `nowEpoch >= expires_at`，判定为 `.expired` 并降级 Free；买断制 `expires_at == null` 永久有效。
2. **Mac 端集成（`apps/mac-companion/Core/License/`）**：
   - `Ed25519LicenseVerifier.swift`：内置 32 字节 Ed25519 公钥（构造函数支持单测注入测试公钥），`CryptoKit.Curve25519.Signing.PublicKey(rawRepresentation:)` 验签。
   - `LicenseManager.swift`：原子写入 `~/Library/Application Support/SunDeck/license.key`（POSIX `0600`），提供 `currentStatus()`、`importKey(_:)`、`clearLicense()`、`entitlements()`。
   - `SyncServer` 接线：
     - `SunDeckAppDelegate` 实例化 `LicenseManager`，向 `SyncServer` 传入 `licenseKeyProvider` 与 `licenseTierProvider`（或直接注入 `licenseStatusProvider`）。
     - `SyncServer.buildStatusResponse()` 填充真实的 `licenseTier`、`licenseKey` 与 `capabilities`；`PairingManager` 的 `PairResponse` 同步下发已签名 `licenseKey`。
3. **Windows 端集成（`apps/win-companion/src/license/`）**：
   - `LicenseVerifier.hpp / .cpp`（编入纯 C++20 `sundeck_sync_core`，链接 `unofficial-sodium::sodium`）：使用 `sodium_init()`、`sodium_base642bin(..., sodium_base64_VARIANT_URLSAFE_NO_PADDING, ...)`、`crypto_sign_verify_detached` 与 `nlohmann/json` 严格校验。
   - `LicenseStore.hpp / .cpp`（Win32 DPAPI）：沿用 `CredentialStore` 的 `CryptProtectData` / `CryptUnprotectData` 模式，独立存储于 `%LOCALAPPDATA%\SunDeck\license.dat`（与 `credentials.dat` 解耦，离线或解绑后仍保留授权）。
   - `SyncClientService` 接线：在 `PairWithUri`、`PairManual` 与连接后的 `GET /api/v1/status` 响应中若收到非空 `license_key`，自动调用 `LicenseManager::ImportFromServer(key)` 独立验签并加密缓存；同时暴露 `ImportLicenseKey` / `ClearLicense` 给 WebView2 UI。

### 3.4 模块 4：Mac/Win 四步式 Onboarding 向导与授权 UI

- **Mac 端（SwiftUI `NSWindow` + `MenuBarExtra`）**：
  - `OnboardingWindow.swift`：四步式向导页（支持随时重开与跳过）：
    1. **环境与权限体检**：Sunshine 安装/运行状态、屏幕录制 & 辅助功能绿/黄指示灯 + 一键跳转系统设置。
    2. **网络与地址体检**：公网单播 IPv6、Tailscale `100.x` 与局域网地址探测，一键复制地址或打开配对二维码。
    3. **Sunshine 办公预设一键注入**：预览将修改的配置差异、显示 `sunshine.conf.bak` 备份状态、一键应用 / 一键回滚、`apps.json` 冲突提示、重启 Sunshine 按钮与 PID 刷新状态。
    4. **授权激活（Ed25519 离线 Key）**：粘贴 `SUNDECK1...` 激活 Pro、查看 License ID / 类型（买断永久或到期时间）/ 移除授权。
  - `SunDeckApp.swift` 菜单栏增强：增加防休眠状态显示（活跃会话 / 空闲防休眠开关）、当前授权徽章（Free / Pro）、打开配置向导与授权管理入口。
- **Windows 端（React 19 + TypeScript + Tailwind CSS v4）**：
  - 在 `App.tsx` 新增顶部可折叠/可切换的 **四步 Onboarding 清单**（1. 安装官方 Moonlight → 2. 在 Moonlight 中开启“捕获系统快捷键”与 YUV 4:4:4 → 3. 完成 Mac 配对连接 → 4. 离线授权就绪）与独立的 **授权管理卡片**（显示本地 `libsodium` 验签状态、来源[Mac 自动同步/本地手动导入]、粘贴 `SUNDECK1...` 导入与清除按钮）。
  - 扩展 `bridge.ts`、`SettingsWindow.cpp`、`AppMessages.hpp` 增加 `import_license` / `clear_license` / `refresh_status` 消息与 `license` 状态字段。

### 3.5 模块 5：构建与分发脚本核查

- `apps/mac-companion/Package.swift`：移除 `exclude: ["Power", "Sunshine", "License"]`，在 `SunDeckCore` 的 `linkerSettings` 中新增 `.linkedFramework("IOKit")`。
- `apps/win-companion/vcpkg.json`：新增 `"libsodium"`；`CMakeLists.txt` 增加 `find_package(unofficial-sodium CONFIG REQUIRED)` 并链接 `unofficial-sodium::sodium` 到 `sundeck_sync_core`。
- `scripts/build-mac.sh`：完善为可运行的 SwiftPM Release 构建脚本（编译 `SunDeckMacCompanion` + `sundeck-cli` 并运行 `swift test`，保留 Developer ID 签名与 Notarization 钩子，绝不面向 Mac App Store）。
- `scripts/build-win.ps1`：更新注释与构建阶段描述（纳入 `libsodium`），确保 `npm run build` + CMake + `ctest` 端到端无需额外手工步骤。

---

## 4. 双端依赖许可审计表（强制合规检查）

依据 `AGENTS.md` 白名单：`MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `Zlib`, `BSL-1.0`。

| 平台 | 依赖项 | 版本 / 来源 | 许可证 | 变更类型 | 白名单合规 |
| :--- | :--- | :--- | :--- | :---: | :---: |
| macOS | `IOKit` | Apple macOS SDK | 系统框架 | 新增链接 | ✅ 合规 |
| macOS | `CryptoKit` / `CoreGraphics` / `ApplicationServices` / `Network` / `Security` | Apple macOS SDK | 系统框架 | 既有复用 | ✅ 合规 |
| Windows | **`libsodium`** | vcpkg (`unofficial-sodium`) | **ISC** | **M4 新增** | ✅ **合规（白名单明确允许）** |
| Windows | `boost-beast` / `catch2` | vcpkg | BSL-1.0 | 既有 | ✅ 合规 |
| Windows | `openssl` | vcpkg | Apache-2.0 | 既有 | ✅ 合规 |
| Windows | `nlohmann-json` / `spdlog` / `wil` | vcpkg | MIT | 既有 | ✅ 合规 |
| Windows | `webview2` | vcpkg | BSD-3-Clause | 既有 | ✅ 合规 |
| Win Frontend | `react` / `react-dom` / `tailwindcss` / `vite` / `typescript` | npm (`package.json`) | MIT / Apache-2.0 | 无新增依赖 | ✅ 合规 |

---

## 5. 跨端 Ed25519 测试向量规范

为确保 macOS (`CryptoKit`) 与 Windows (`libsodium`) 在字节级 100% 互通：

1. **测试密钥规范**：在测试夹具中固定一个 32 字节全确定性测试种子（例如 RFC 8032 Test Vector 1 种子 `9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60`，对应公钥 `d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a`），**严禁作为生产密钥使用**。
2. **共享测试向量矩阵（双端测试逐条断言）**：
   - `V1_ValidPerpetualPro`：`tier="pro"`, `expires_at=null`, `max_mac_hosts=1`, `max_controllers=null` → 双端均通过，返回 Pro。
   - `V2_ValidTimedPro`：`tier="pro"`, `expires_at=2000000000`（注入测试时钟 `< 2000000000`）→ 双端均通过，返回 Pro。
   - `V3_ExpiredPro`：`tier="pro"`, `expires_at=1700000000`（注入测试时钟 `> 1700000000`）→ 双端均判定 `expired` 降级 Free。
   - `V4_ValidFree`：`tier="free"`, `expires_at=null`, `max_mac_hosts=1`, `max_controllers=1` → 双端均通过，返回 Free。
   - `V5_TamperedPayload`：基于 `V1` 修改载荷内 1 个字符 → 双端均判定 `invalidSignature`。
   - `V6_TamperedSignature`：基于 `V1` 修改签名内 1 个字符 → 双端均判定 `invalidSignature`。
   - `V7_MalformedCases`：含 `=` 填充、含 `+`/`/`、错误前缀 `SUNDECK2.`、签名 85/87 字符、非法 JSON、缺失 `license_id`、额外未知字段 `extra: 1` → 双端均判定 `malformed`。

---

## 6. 分 Phase 实施路线与文件清单

### Phase 1：Mac 核心引擎（Power + Sunshine + License）与 XCTest

| 操作 | 文件路径 | 职责说明 |
| :--- | :--- | :--- |
| `[MODIFY]` | `apps/mac-companion/Package.swift` | 移除 `Power`/`Sunshine`/`License` 排除项，链接 `IOKit` |
| `[NEW]` | `apps/mac-companion/Core/Power/PowerAssertionManager.swift` | `IOPMAssertionDriver` 协议、`LiveIOPMAssertionDriver`、双作用域 `PowerAssertionManager` |
| `[MODIFY]` | `apps/mac-companion/Core/VirtualDisplay/VirtualDisplayManager.swift` | 接入 `PowerAssertionManager`，接通 `power_assertion_active` / `power_assertion_released` 与全部释放路径 |
| `[NEW]` | `apps/mac-companion/Core/Sunshine/SystemDiagnostics.swift` | 权限无弹窗检测（`CGPreflightScreenCaptureAccess` / `AXIsProcessTrusted`）、深链、Sunshine 探测与网络体检 |
| `[NEW]` | `apps/mac-companion/Core/Sunshine/SunshineConfigManager.swift` | `sunshine.conf` 保真解析、原子备份 `sunshine.conf.bak`、同目录临时文件 + `rename(2)`、幂等 `global_prep_cmd`、一键回滚、`apps.json` 只读告警 |
| `[NEW]` | `apps/mac-companion/Core/License/Ed25519LicenseVerifier.swift` | 严格无填充 URL-safe Base64 + `CryptoKit` Ed25519 验签 + Schema 校验 |
| `[NEW]` | `apps/mac-companion/Core/License/LicenseManager.swift` | `0600` 原子持久化、`LicenseStatus`、`LicenseEntitlements` |
| `[MODIFY]` | `apps/mac-companion/Core/SyncServer/SyncServer.swift` & `SyncModels.swift` | `buildStatusResponse()` 接通真实 `license_tier` / `license_key` / `capabilities` |
| `[NEW]` | `apps/mac-companion/Tests/SunDeckCoreTests/PowerAssertionManagerTests.swift` | IOKit 获取/释放/Watchdog/关闭/空闲开关独立性单测 |
| `[NEW]` | `apps/mac-companion/Tests/SunDeckCoreTests/SunshineConfigManagerTests.swift` | 原子备份、保留注释与未知键、幂等 `global_prep_cmd`、回滚、`apps.json` 巡检单测 |
| `[NEW]` | `apps/mac-companion/Tests/SunDeckCoreTests/LicenseVerifierTests.swift` | 跨端测试向量 `V1–V7`、`0600` 持久化、脱敏日志回归、SyncServer 下发集成单测 |

### Phase 2：Mac UI（四步 Onboarding 向导、授权管理与菜单栏增强）

| 操作 | 文件路径 | 职责说明 |
| :--- | :--- | :--- |
| `[NEW]` | `apps/mac-companion/UI/OnboardingWindow.swift` | 四步式体检向导（权限 → 网络 → Sunshine 办公预设/回滚/重启 → 授权） |
| `[MODIFY]` | `apps/mac-companion/UI/SunDeckApp.swift` | 接入 `PowerAssertionManager`、`LicenseManager`、`SunshineConfigManager`，菜单栏展示防休眠状态/空闲防休眠开关/授权徽章/向导入口 |
| `[MODIFY]` | `scripts/build-mac.sh` | 补齐 SwiftPM Release 构建与 `swift test` 自动化流程 |

### Phase 3：Windows 授权核心（`libsodium` + DPAPI + 自动同步）与 Catch2

| 操作 | 文件路径 | 职责说明 |
| :--- | :--- | :--- |
| `[MODIFY]` | `apps/win-companion/vcpkg.json` | 新增 `"libsodium"`（ISC） |
| `[MODIFY]` | `apps/win-companion/CMakeLists.txt` | 引入 `unofficial-sodium`，编入 `src/license/` 与新 Catch2 测试 |
| `[NEW]` | `apps/win-companion/src/license/LicenseVerifier.hpp` / `.cpp` | `libsodium` Ed25519 离线验签与严格 Schema 校验 |
| `[NEW]` | `apps/win-companion/src/license/LicenseStore.hpp` / `.cpp` | DPAPI 加密持久化 `%LOCALAPPDATA%\SunDeck\license.dat` |
| `[MODIFY]` | `apps/win-companion/src/sync/SyncClientService.hpp` / `.cpp` | 配对与 `/api/v1/status` 自动同步下发的 `license_key` 并独立验签缓存，提供手动导入/清除接口 |
| `[NEW]` | `apps/win-companion/tests/LicenseVerifierTests.cpp` | 跨端测试向量 `V1–V7`、DPAPI 读写回环、`Redactor` 脱敏回归 |

### Phase 4：Windows UI（四步引导 + 授权管理）与全量 DoD 验收

| 操作 | 文件路径 | 职责说明 |
| :--- | :--- | :--- |
| `[MODIFY]` | `apps/win-companion/src/ui/AppMessages.hpp` & `SettingsWindow.cpp` | 扩展 WebView2 Bridge 支持 `import_license` / `clear_license` 与授权状态同步 |
| `[MODIFY]` | `apps/win-companion/frontend/src/bridge.ts` & `App.tsx` | 四步 Onboarding 清单卡片 + 离线授权管理卡片 |
| `[MODIFY]` | `scripts/build-win.ps1` | 核对构建脚本对 `libsodium` 与测试门禁的适配 |

---

## 7. 验证门禁与真机 DoD 验收步骤

### 7.1 自动化测试门禁

- **macOS**：
  ```bash
  cd apps/mac-companion && swift test
  cd apps/mac-cli && swift test
  ```
  - 覆盖既有全部 M1/M2/M3 测试（47+3）+ 新增 M4 Power / Sunshine / License 单测与 SyncServer 授权下发回环测试，要求 100% 通过。
- **Windows**：
  ```powershell
  cd apps\win-companion
  powershell -NoProfile -ExecutionPolicy Bypass -File ..\..\scripts\build-win.ps1 -VcpkgRoot <VCPKG_ROOT>
  ```
  - 覆盖 React 前端编译 + MSVC Release 构建 + Catch2 v3 全量测试（保留 M3 34/34 + 新增 M4 `libsodium` 跨端测试向量、DPAPI 与脱敏回归），要求 100% 通过。

### 7.2 PRD §7 Milestone 4 真机 DoD 验收步骤

1. **DoD-1（全新 Mac 体检与无损写入 `Prep Commands`）**：
   - 打开 SunDeck Mac Companion 配置向导，确认准确识别权限（屏幕录制/辅助功能）、公网 IPv6 / Tailscale 与 Sunshine 状态；
   - 点击“一键写入办公预设”，检查 `~/.config/sunshine/sunshine.conf.bak` 已原子创建、原有自定义注释/键完整保留、`global_prep_cmd` 包含 `sundeck-cli session start/stop` 且重复点击幂等不重复；点击回滚可恢复原文件。
2. **DoD-2（`pmset -g assertions` 实时验证断言创建与释放）**：
   - 运行 `SUNSHINE_CLIENT_WIDTH=2560 SUNSHINE_CLIENT_HEIGHT=1600 SUNSHINE_CLIENT_FPS=60 sundeck-cli --strict session start`，确认返回 `power_assertion_active: true`；
   - 终端运行 `pmset -g assertions | grep -i sundeck`，明确看到 `PreventUserIdleSystemSleep` 与 `PreventUserIdleDisplaySleep` 两条断言；
   - 运行 `sundeck-cli --strict session stop`，确认返回 `power_assertion_released: true`，再次运行 `pmset -g assertions | grep -i sundeck` 确认断言立即消失。
3. **DoD-3（离线 License 双端单测与下发验证）**：
   - Swift XCTest 与 Catch2 v3 对同一组共享测试向量全部通过（有效买断/限时 Key 解锁 Pro，过期/篡改/畸形 Key 降级 Free）；
   - Mac 端导入有效测试 Key 后，Windows 端配对或刷新状态自动通过 `libsodium` 独立验签并 DPAPI 落盘，断网重启后仍保持 Pro 状态。

---

## 8. 已确认的设计决策（最终定稿）

1. **商业模式**：维持 **Free 基础版 + Pro 一次性买断（Ed25519 离线永久 Key，`expires_at: null`）**；验签器同时保留对非 `null` 整数 `expires_at` 的过期时间校验以完整符合 `license.schema.json` 规范与边界单测。
2. **Free vs Pro 功能门控执行策略（已确认：选项 A）**：
   - 双端完整实现 `LicenseEntitlements` 能力模型，并在 Swift XCTest 与 Catch2 v3 单测中严格验证 Free / Pro 全部分支（动态 HiDPI、UU 办公键位、图片剪贴板/文件直传、多控端配对上限）。
   - 运行态默认开启“软门控 / 预览模式”（UI 清晰展示 Free/Pro 授权与能力状态，但不锁死现有 M1/M2/M3 功能），并支持通过环境变量 `SUNDECK_ENFORCE_LICENSE=1` 一键切换为严格商业门控。
3. **生产 Ed25519 公钥占位策略（已确认）**：
   - 双端代码中内置可替换的 32 字节 Ed25519 占位公钥常量（严禁将生产签名私钥写入仓库），并在发版前通过替换公钥常量完成切换；双端单测全部通过依赖注入使用 RFC 8032 确定性测试密钥对。
4. **Onboarding 首次自动弹出时机（已确认）**：
   - 仅当 Mac 端未完成向导（`UserDefaults` 标记）且检测到“缺少必要权限（屏幕录制/辅助功能）”或“未配置 `global_prep_cmd`”时自动弹出一次；用户完成或跳过后不再打扰，但随时可从菜单栏重新打开。
