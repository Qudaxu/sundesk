# SunDeck V1.0 Phase 3 交付报告与 Windows 机验收交接清单

> **阶段**：Phase 3 — 零配置“傻瓜式”引导与官方依赖自动装配 + 低延迟配置调优 + 画质预设接入  
> **日期**：2026-12-06  
> **前置基线**：`a454c0b`（Phase 2 闭环收尾，Mac `70/70 + 3/3`、Win `51/51`）  
> **提交链路**：Phase 2 `a454c0b` → Phase 3 实现 `8a33ca4` → 联调与验收修复 `2233c4f..39eec60` → 验收回填 `ba65f98` → Phase 3 闭环收尾  
> **当前状态**：✅ **Phase 3 已正式收尾闭环（可进入 Phase 4）** — 双端核心构建与全量自动化回归通过（Mac `SunDeckCoreTests` **91/91** + `SunDeckCLITests` **3/3** + 最新 `dist/SunDeck.app`、Windows Release CTest **63/63**、Windows 前端回归 **4/4** + `tsc/vite build`、Draft 2020-12 Schema **11/11**）；Windows 在可恢复重置后的干净应用状态下完成官方 Moonlight 装配、预设写入、首次 6 位码配对与同子网 Desktop 启动，现有 Mac 完成官方 Sunshine ARM64 DMG 重装引导、配置回滚及重启恢复闭环，且悬浮控制坞子面板画质切换、Windows 离线兜底与 Tailscale 三态均已实机通过。用户确认的非阻断后续专项（热点 + Tailscale DERP 串流与双向漫游、干净 macOS 首次凭据与权限初始化/可互通跨子网/120 FPS & 4:4:4 兼容 GPU 复验、Mac 离线时 Windows 解除配对偶发异常退出 `0xc0000409`）已归档至 §5，不阻塞进入 Phase 4。  
> **实施依据**：[V1_PHASE3_PLAN.md](./V1_PHASE3_PLAN.md)、[V1_PHASE2_HANDOFF.md](./V1_PHASE2_HANDOFF.md)、[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)（§3 Phase 3）、[V1_UX_AND_DESIGN_SPEC.md](./V1_UX_AND_DESIGN_SPEC.md)（§3.4, §4）、[PROTOCOL.md](./PROTOCOL.md)（§3.3, §3.4）、[AGENTS.md](../AGENTS.md)。

### 当前状态与收尾结论

- **已全面完成并验证**：
  - **自动化验证与构建**：Mac 端 `./scripts/build-mac.sh`（`SunDeckCoreTests` **91/91**、`SunDeckCLITests` **3/3**、Release `dist/SunDeck.app` 组装）、Python Draft 2020-12 全部 11 份 Schema 校验（`ALL_SCHEMAS_VALIDATED_OK (11 schemas)`）、Windows 前端 `npx tsc --noEmit && npm run build` 与 `tests/onboarding-tailscale.test.mjs`（**4/4**），以及 Windows MSVC Release CMake + Catch2 CTest（**63/63**）。
  - **双端真机验收范围**：Windows 可恢复重置干净应用状态下的 Moonlight 6.2.0 装配、注册表备份还原、最佳预设写入、首次 6 位码配对与同子网 Desktop 首帧；现有 Mac 官方 Sunshine ARM64 DMG 重装引导、配置备份回滚与重写重连；控制坞子面板 1 画质切换（办公清晰 40000 kbps / 影音流畅 20000 kbps）+ `[立即重连]`；先装 Windows 离线兜底；Tailscale 3 态（A/B/C）全部真机通过；双端日志脱敏复核无命中。
- **用户确认的非阻断后续专项与待补测项**（详见 §4.3 与 §5，不阻塞 Phase 4）：
  1. 热点 + Tailscale DERP 串流与双向漫游专项。
  2. 隔离/硬件条件补测项：全新 macOS 首次凭据初始化与权限授权、可互通跨子网链路、具备 HEVC 4:4:4 硬解与 ≥120Hz 显示能力的硬件自检（以及未配对 Sunshine 实例的新鲜 4 位 PIN 握手复录）。
  3. 已知待定位非阻断缺陷：Mac 离线时 Windows 点击“解除配对并撤销本设备”偶发异常退出（`0xc0000409`）。

---

## 1. 合规与阶段边界确认

- **GPL-3.0 严格隔离**：未在仓库或构建产物中引入/打包/修改任何 Sunshine、Moonlight 或 Tailscale 源码与二进制；全部依赖装配走官方 GitHub Release / `winget` / 官方下载页降级轮询。
- **零新增第三方依赖**：未在 `apps/mac-companion/Package.swift`、`apps/win-companion/vcpkg.json` 或 `apps/win-companion/frontend/package.json` 新增任何第三方库；仅调用系统原生框架（Mac：`Network` / `Security` / `AppKit` / `CoreGraphics`；Win：`dnsapi` / `d3d11` / `dxgi` / `winhttp` / `advapi32` / `shell32`）。
- **既有冻结 Schema 零破坏**：`packages/protocol-schemas/` 原有 10 份 Schema 保持冻结未修改，仅增量新增 [sunshine-pair.schema.json](../packages/protocol-schemas/sunshine-pair.schema.json) 与 [PROTOCOL.md](./PROTOCOL.md) §3.4。
- **安全与原子性**：
  - Mac `sunshine.conf` 严格执行 `sunshine.conf.bak` 原子备份 + 同目录临时文件 `fsync` + `rename(2)`；`initializeCredentialsIfNeeded` 仅在无已有凭据时调用 `sunshine --creds` 并存 Keychain（`com.sundeck.sunshine.api`），绝不覆盖用户既有密码。
  - Win Moonlight 注册表修改前先原子写入 `%LOCALAPPDATA%\SunDeck\moonlight_reg_backup.json` 并支持 `RestoreBackup()` 一键还原。
  - 双端日志脱敏均补齐 `Basic <base64>`、`--creds` 参数与 JSON `"password"` 过滤。
  - Windows 严格保持零 `WH_KEYBOARD_LL` / `SendInput` / `SetWindowsHookEx` / `Moonlight.exe` 注入。
- **严格 Phase 3/4 边界**：未提前实现 Phase 4（Mac `.window` Popover 重写、Win 主控台/设置页视觉全量重做、生产 Ed25519 公钥替换、DMG 公证或 Win 安装包打包）。Windows 真机对齐后，Moonlight 配对采用官方 `list` 预检与 `pair --pin`，不包含 GUI 抓取、Hook 或输入注入。

---

## 2. Phase 3 交付物清单

### 2.1 协议与 Schema 增量
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `docs/PROTOCOL.md` | 更新 | 新增 §3.4 `POST /api/v1/sunshine/pair`（Bearer 鉴权转发本机 Sunshine `/api/pin`）。 |
| `packages/protocol-schemas/sunshine-pair.schema.json` | 新增 | Draft 2020-12 Schema 定义 `SunshinePairRequest` / `SunshinePairResponse`。 |
| `packages/protocol-schemas/README.md` | 更新 | 索引新增 Schema。 |

### 2.2 Mac 端（`apps/mac-companion`）
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `Core/Setup/DependencyInstaller.swift` | 新增 | 官方 Sunshine（GitHub Release `.pkg`/`.dmg` → Homebrew → 官方页降级轮询）与按需 Tailscale 安装及 `tailscale status --json` 解析；子进程 stdout/stderr 并发排空防 >64 KiB 管道阻塞。 |
| `Core/Sunshine/SunshineAPIClient.swift` | 新增 | Keychain `com.sundeck.sunshine.api` CRUD、本机 REST 认证探测、保存前凭据预检与重新授权、`/api/restart`（兼容 macOS Sunshine 断连重启并轮询 `/api/config` 验证就绪）与 `/api/pin` 代理；兼容新版 `GET /api/pin` + `pairing_id` 审批及旧版 `pin`/`name` 回退。 |
| `Core/Sunshine/SunshineConfigManager.swift` | 更新 | 新增 `MacQualityPreset`（`office`/`smooth`）、`SunDeckMacPreferences`、防覆盖 `initializeCredentialsIfNeeded`（CSPRNG + `--creds`）、`applyPreset` 强制 `encoder=videotoolbox`/`vt_realtime=enabled`/`hevc_mode=3`/`global_prep_cmd` 及 `launchSunshineIfNeeded`。 |
| `Core/SyncServer/NetworkAddressDiscovery.swift` & `PairingManager.swift` | 更新 | `buildNetworkProfile(from:remoteAccessIntent:)` 按用户意图控制 `remote_access_enabled`，避免家庭公网 IPv6 误触跨网引导。 |
| `Core/SyncServer/SyncModels.swift`, `HTTPWebSocketCodec.swift`, `TLSIdentityManager.swift`, `SyncServer.swift` | 更新 | 新增 `SunshinePairRequest`/`SunshinePairResponse`、502/503 状态行、`allowLocalEndpointReuse = true`、Bonjour `_sundeck._tcp` 广播及 `POST /api/v1/sunshine/pair` 路由。 |
| `Core/VirtualDisplay/DisplayTopologyManager.swift` & `SunshineWatchdog.swift` | 更新 | `hasExactMatchingMode` 校验高刷刷新率（防止 60Hz→120Hz 原地切屏回退 60Hz），抽取可测描述符匹配逻辑；Watchdog 要求明确串流活动证据后才恢复待机计数。 |
| `Core/Logging/StructuredLogger.swift` | 更新 | 新增 `Basic `、`--creds` 与 JSON `"password"` 脱敏。 |
| `UI/OnboardingWindow.swift` & `UI/SunDeckApp.swift` | 重构/更新 | D6 线性 4 步去术语化零配置向导（`520×560pt`：场景与网络意图 → 自动装配与静默配置 → 1.5s 权限轮询 → 6 位 PIN/QR 连入自动完成），接线 `SyncServer` 意图与代配对回调；既有 Sunshine 凭据保存前预检且可重新授权，支持 `sessionNonce` 重置与跳过多余重启，Prep Command 从当前 App Bundle 动态解析 `sundeck-cli`。 |
| `Tests/SunDeckCoreTests/{DependencyInstallerTests,SunshineAutoSetupTests,NetworkProfileAnd120HzTests}.swift` & `{SunshineConfigManagerTests,SunshineWatchdogTests}.swift` | 新增/更新 | 覆盖官方资产筛选/降级、Tailscale JSON 解析、凭据防覆盖、`restartSunshine` 断连重启恢复与失败边界、日志脱敏、REST `/api/pin`、原子备份回滚、`POST /api/v1/sunshine/pair` 集成测试、网络意图、Watchdog 活动证据与 120Hz 刷新率匹配。 |

### 2.3 Windows 端 C++ 与前端（`apps/win-companion`）
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `src/setup/MoonlightPresetLogic.{hpp,cpp}` | 新增 | 编入 `sundeck_sync_core`：Borderless（`windowmode=1`）、捕获系统快捷键（`capturesyskeys=1`）、120Hz LAN 对齐、远程桌面优化鼠标（Moonlight v6 实测 `mouseacceleration="false"`）、关闭 V-Sync/Frame Pacing、GPU 4:4:4 门控降级 4:2:0、Qt `QSettings` 值模型（`REG_SZ`/`REG_DWORD`）、备份 JSON 序列化与安全 CLI 参数构建。 |
| `src/setup/EndpointSelector.{hpp,cpp}` | 新增 | 编入 `sundeck_sync_core`：`lan_hosts` 优先 → `tailscale_host` → `public_ipv6_hosts` 漫游排序及 `100.64.0.0/10` / `fd7a` 地址识别。 |
| `src/setup/TailscaleStatusParser.{hpp,cpp}` | 新增 | 编入 `sundeck_sync_core`：解析 `tailscale status --json` 并输出 D6 Tailscale 3 态判定。 |
| `src/setup/GpuCapabilityDetector.{hpp,cpp}` | 新增 | D3D11 + DXGI 查询 `ID3D11VideoDevice` 对 `HEVC_VLD_MAIN`/`MAIN10` 及 `AYUV`/`Y410` 4:4:4 硬解支持。 |
| `src/setup/MoonlightConfigurator.{hpp,cpp}` | 新增 | `IRegistryStore`、`moonlight_reg_backup.json` 原子备份与 `RestoreBackup()`、`LaunchMoonlightStream`、`PairMoonlightWithSunshine`（`list` 预检；CSPRNG 4 位 PIN；异步代提交期间持续排空输出管道；最终握手后再次以官方 `list` 验证持久化配对，再正常关闭 pair 进程）与 `ReconnectMoonlight`。 |
| `src/setup/DependencyInstaller.{hpp,cpp}` | 新增 | `winget` 优先 → GitHub Release 官方 `.exe` 下载拉起 → 官方页降级，含按需 Tailscale 装配。 |
| `src/setup/LanDiscovery.{hpp,cpp}` | 新增 | 原生 Win32 DNS-SD（`windns.h` + `dnsapi`）发现 `_sundeck._tcp.local` 与短超时 `ProbeHostPort`。 |
| `src/sync/{ConnectionRoutes,CredentialStore,ProtocolMessages,SyncHttpClient,SyncClientService}.{hpp,cpp}` & `src/logging/Redactor.cpp` | 新增/更新 | `ConnectionRoutes`（私网 IPv4 优先绑定物理网卡、规避 TUN 路由回退）；DPAPI 持久化 `network_profile`；新增 `SubmitSunshinePin`；Asio 800ms LAN 优先非阻塞候选漫游重连与返家切回 LAN 探测；补齐 `Basic ` 与 `"password"` 脱敏。 |
| `src/ui/AppMessages.hpp`, `src/main.cpp`, `CMakeLists.txt` | 更新 | 新增 `WM_SUNDECK_ASYNC_TASK` 异步任务调度、开机/向导状态持久化、mDNS/Tailscale 探测定时器与全部 Phase 3 WebView2 指令。 |
| `frontend/src/{bridge.ts,App.tsx}` & `frontend/src/onboarding/OnboardingWizard.tsx` | 更新/新增 | 迁出旧四步卡片为 D6 3 步线性向导（自动装配 → 并行扫描/`network_profile` 继承/Tailscale 3 态/兜底出口 → 悬浮坞引导与一键连接）；主控台新增“连接我的 Mac”、画质预设与折叠“高级与诊断”微调。 |
| `frontend/src/dock/{DisplayPanel,FloatingDockApp}.tsx` | 更新 | 补齐悬浮控制坞子面板 1 画质场景预设（`办公清晰` / `影音流畅`）、GPU 4:4:4 降级提示与 `[立即重连]`，并保持展开态命中区域与布局同步。 |
| `tests/{MoonlightPresetLogicTests,EndpointSelectorTests,TailscaleStatusParserTests,MoonlightConfiguratorTests}.cpp` & `{FloatingDockLayoutTests,RedactorTests,ProtocolMessagesTests}.cpp` & `frontend/tests/onboarding-tailscale.test.mjs` | 新增/更新 | 覆盖 120Hz/4:4:4 策略、注册表孤立 HKCU 临时键读写/备份/回滚、端点漫游、Tailscale 3 态前端与状态机回归、脱敏与 `SunshinePair` 校验。 |

---

## 3. 本机（macOS）已实测验证结果（2026-12-06 收尾复核）

| 验证项 | 命令与条件 | 实际结果 |
| :--- | :--- | :--- |
| **Mac 端全量测试与打包** | `./scripts/build-mac.sh` | ✅ **Exit 0**：`SunDeckCoreTests` **91/91 passed (0 failures)**（含 `39eec60` `restartSunshine` 断连恢复 3 项回归）；`SunDeckCLITests` **3/3 passed (0 failures)**；Release 产物 `dist/SunDeck.app` 组装完成。 |
| **Draft 2020-12 Schema 校验** | `mise x uv@0.13.9 -- uv run --offline --with jsonschema --with referencing` | ✅ **ALL_SCHEMAS_VALIDATED_OK (11 schemas)**（覆盖全部 10 份冻结 Schema + 新增 `sunshine-pair.schema.json` 及其 `SunshinePairRequest`/`SunshinePairResponse` 载荷）。 |
| **Windows 前端构建与单测** | `cd apps/win-companion/frontend && npx tsc --noEmit && npm run build && node --test tests/onboarding-tailscale.test.mjs` | ✅ **Exit 0**：TypeScript 零错误、`vite build` 1.40s 输出成功，`onboarding-tailscale.test.mjs` **4/4 pass (0 fail)**。 |
| **合规与阶段边界核查** | `git diff --name-status a454c0b..origin/main` + `Package.swift` / `vcpkg.json` / `package.json` + Hook 关键字扫描 | ✅ **通过**：依赖清单零变更，无任何 GPL-3.0 源码或上游二进制入库，Windows 零 Hook / 零 `SendInput`，无提前越界进入 Phase 4。 |

---

## 4. Windows 机器 / Windows Agent 验收待办清单

### 4.1 一键构建与 Catch2 v3 全量 CTest
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-win.ps1 -VcpkgRoot <你的-vcpkg-路径>
ctest --test-dir apps\win-companion\build --output-on-failure -C Release
```
**通过标准**：
1. `/W4 /utf-8 /permissive-` 下零错误编译通过 `sundeck_sync_core`、`sundeck_win_tests` 与 `SunDeckWinCompanion.exe`（链接 `dnsapi`、`d3d11`、`dxgi`、`winhttp` 无符号缺失）。
2. CTest 保留既有 **51/51** 用例零退化，并全量通过新增的 `MoonlightPresetLogicTests`、`EndpointSelectorTests`、`TailscaleStatusParserTests`、`MoonlightConfiguratorTests`、`RedactorTests` 与 `ProtocolMessagesTests` 用例。

**Windows 实测结果（2026-12-05）**：
- `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-win.ps1 -VcpkgRoot D:\software\vcpkg` 最终 **Exit 0**：前端 Release 构建、`sundeck_sync_core`、`sundeck_win_tests` 与 `SunDeckWinCompanion.exe` 均通过，`WebView2Loader.dll` 与 `ui\index.html` 就位。
- 独立执行 `ctest --test-dir apps\win-companion\build --output-on-failure -C Release`：**61/61 passed，0 failed**（既有 51 项 + Phase 3 净增 10 项）。
- 实际修复了三处构建问题：删除 `ProtocolMessages.cpp` 重复定义的 `SunshinePair*FromJson`；将当前 Windows SDK 不存在的 `WINHTTP_HEADER_NAME_BY_DEFAULT` 改为 `nullptr`；构建前关闭锁定目标 exe 的旧 SunDeck 进程。未降低 `/W4 /utf-8 /permissive-` 或跳过任何目标。

### 4.2 实装原版 Moonlight 注册表键名与 CLI 核对
本机实装 `D:\Moonlight\Moonlight.exe` 为 **Moonlight 6.2.0**，Authenticode 状态 `Valid`（签名者 Cameron Gutman）。已实际打开设置页切换选项、退出并读取 `HKCU\Software\Moonlight Game Streaming Project\Moonlight`：

| 键名 | 实测类型 | 对齐结果 |
| :--- | :--- | :--- |
| `windowmode` | `REG_DWORD` | 设置页选择“无边框窗口”后实测为 `1`；当前预设一致。 |
| `capturesyskeys` | `REG_DWORD` | `1` = 全屏时捕获；当前预设一致。 |
| `mouseacceleration` | `REG_SZ` | 远程桌面优化鼠标使用反向语义，目标为 `"false"`。 |
| `absmousemode` | 不存在 | 写入 `"false"` 后 v6.2 设置页仍显示优化开启，证实该旧键在实装版本不生效；已停止写入。 |
| `vsync` / `framepacing` / `yuv444` | `REG_SZ` | 分别为 `"false"` / `"false"` / `"false"`；本机 Intel Arc 130T 仅支持 HEVC 4:2:0 硬解，4:4:4 按设计降级。 |
| `fps` / `width` / `height` / `bitrate` | `REG_DWORD` | 预设实测为 `60` / `3120` / `2080` / `40000`；刷新率取 `EnumDisplaySettingsW` 当前 60Hz，码率为 4:2:0 LAN 办公档。 |

CLI 实测：`stream --help` 支持 `--display-mode borderless`、`--fps`、`--bitrate`、`--absolute-mouse`；`pair --help` 支持 `pair <host> --pin <4位PIN>`。已配对主机的 `list <host>` 输出 `Desktop` 与 `Steam Big Picture` 且退出码 0。最终实现使用 CSPRNG 生成 PIN，在 `phrase=getservercert` 后异步代提交并继续读取输出，避免管道阻塞；`phrase=pairchallenge` 后必须再用 `list` 验证配对已持久化，随后通过 `WM_CLOSE` 正常关闭 pair 进程，不能仅凭 Sunshine 200 或进程退出码判成功。

Mac 实装 Sunshine **2026.914.233613** 的新版 `/api/pin` 需要 `pairing_id`，仅提交 `pin`/`name` 会返回 400；已兼容 `GET /api/pin` 选择最新单个待审批请求，并保留旧版回退。真机还复现了[上游 #5696](https://github.com/SunshineStream/Sunshine/issues/5696)：旧客户端证书冲突会让 Web UI 显示成功、Moonlight 最终仍报证书 401。经用户授权执行 `Troubleshooting → Unpair Clients → Unpair All` 后，自动配对与 Desktop 启动通过。

### 4.3 干净环境双端真机闭环 Checklist
- [ ] **Mac 零接触 Sunshine Web 引导**：在未安装 Sunshine 或未设密码的干净 Mac 上启动 `SunDeck.app`，选“只在家里同一 Wi-Fi”（全程不出现 Tailscale）完成 Sunshine 安装、Keychain 凭据与低延迟预设注入、权限 1.5s 轮询亮绿灯并展示 6 位 PIN。
- [x] **Win 零接触 Moonlight 设置引导**：在经可恢复重置的 Windows 应用状态下完成官方 Moonlight 装配、注册表备份与预设写入。经局域网发现 Mac 并完成首次 6 位码配对。官方安装器需要人工确认；详见本节实测记录。
- [x] **一键无边框全屏连入 + 4 位 PIN 自动代配对**：点击 `[立即连接我的 Mac]`，后台自动完成 Moonlight ↔ Sunshine 4 位 PIN 代配对并进入无边框全屏远程桌面，右上角悬浮控制坞正常浮现。
- [ ] **低延迟与 4:4:4 硬解自检**：按 `Ctrl + Alt + Shift + S` 核验 `Video decoder` 为硬件解码、`Decoding time < 3ms`、`Incoming FPS` 稳定对齐 120fps（≥120Hz 局域网）或显示器原生刷新率。
- [x] **控制坞子面板 1 画质切换 + 立即重连**：用户真机确认控制坞子面板通过；共享状态机也已验证活动会话切换 `办公清晰` / `影音流畅` 后自动重连并以新码率生效。
- [x] **先装 Windows 兜底**：Mac 离线时重新运行引导可回到延后配对界面，不卡死；用户已确认通过。
- [x] **Tailscale 3 态**：Mac 在线 / Mac 装了 Tailscale 但未开 SunDeck / 账号下无 Mac 均已通过真机验收。
- [ ] **Tailscale 漫游与热点串流**：热点下经常无法连入，降低画质后也严重卡顿；列为后续专项，不作为已通过项。
- [x] **安全回滚验证**：Mac `sunshine.conf.bak` 还原和 Windows Moonlight 原配置恢复均已验证，双端日志脱敏复核无命中。用户已确认 Mac 回滚后的重新自动准备通过。

**可恢复重置验收（2026-12-06，进行中）**：本轮环境是“当前 Windows 上经可恢复重置的干净应用状态”，不是全新 Windows OS。原备份 `D:\SunDeckCleanRoomBackup\20261206-112802` 保留，重置前确认 DPAPI 凭据文件与备份哈希一致；全部既有未提交改动及 `.vscode/` 保留。

| 项目 | 本轮证据与状态 |
| :--- | :--- |
| 本设备解除配对 | 已通过 SunDeck 主控台点击“解除配对并撤销本设备”，本地 `sync_credentials.dat` 随后消失。Mac 同步端口当时不可连接，服务端撤销未确认；Windows Application 事件 1000/1001 记录 SunDeck 异常退出，异常码 `0xc0000409`。根因未定位，不得记为正常退出或成功完成远端撤销。未执行 Sunshine Unpair All。 |
| 旧状态隔离 | 原 `D:\Moonlight`、`%LOCALAPPDATA%\Moonlight Game Streaming Project` 和 `%LOCALAPPDATA%\SunDeck` 分别重命名为原路径加 `.phase3-isolated-20261206-114401`。确认原路径不再存在后，依据已导出的 `.reg` 删除当前 Moonlight HKCU 键；旧备份未覆盖。 |
| 官方 Moonlight 装配 | 首次自动装配因旧 MSI 登记进入 Modify Setup；通过官方安装器完成旧登记卸载，再在 SunDeck 点“重试自动安装”。官方安装器显示 Installation Successfully Completed；新程序为 `C:\Program Files\Moonlight Game Streaming\Moonlight.exe`，6.2.0.0，Authenticode Valid。安装器在仓库外，无第三方源码或二进制加入仓库。 |
| 首次配置 | SunDeck 自动轮询到组件并显示“本机远程环境已优化就绪（60Hz）”；生成新的 `moonlight_reg_backup.json`。注册表实测：`windowmode=1`、`capturesyskeys=1`、`mouseacceleration/vsync/framepacing/yuv444="false"`、3120×2080@60、40000 kbps。未打开 Moonlight 设置页。 |
| 首次配对与 Desktop | Mac 启动后 Windows 自动发现 Mac，选中“就在家里 · 同一 Wi-Fi”；用户在本地输入 6 位码后失败，UI 报 `handshake: stream truncated [asio.ssl.stream:1]`，失败位于 TLS 握手阶段，尚无 PIN 校验错误证据。独立探测记录中的 Mac 地址时，TCP 可连接，但 TLS 1.2/1.3 握手均超时。检查发现 Windows WLAN 已为 `192.168.2.36/24`，访问旧 Mac 地址 `192.168.3.72` 的实际路由走 `nekotun`（sing-tun）；Wi-Fi 单独 mDNS 探测未获响应。Mac 当前 IP 与实际发现端点仍待核实，不得据此判定证书损坏。6 位码、4 位 PIN 自动配对与 Desktop 本轮均未通过；未清理证书或再次解除配对。 |
| Mac Sunshine 重装引导 | 用户报告现有 Mac 重装引导通过。SunDeck 自动下载并打开官方 ARM64 DMG，安装阶段唯一的人工操作是将 `Sunshine.app` 拖入「应用程序」。首次凭据初始化、首次权限授权与干净 macOS 全流程仍未验证。 |

继续顺序：核实 Mac 当前局域网 IP、Windows Wi-Fi 与代理路由 → 验证实际发现端点的 TLS 握手 → 在本地界面输入新 6 位码（不要发送到聊天或文档）→ 自动代配对并连入 Desktop → 确认备用 Mac/快照后执行 Mac 首次引导。保持新状态，未自动恢复旧备份。此轮未修改产品代码或重建；独立重跑现有 Release 产物的 CTest：**63/63 通过，0 失败（1.83 秒）**。现有测试通过不能抵消上述解除配对异常退出，后者仍需独立复现和定位。

用户截图已确认 Mac 使用以太网：`192.168.3.72/24`、网关 `192.168.3.1`。同期 Windows 再查仍是 WLAN `192.168.2.36/24`、网关 `192.168.2.1`，访问 Mac 仍走 `nekotun`。两端当前不在同一 IPv4 子网；先让 Windows 接入 Mac 路由器的局域网，再复测 TLS，不以更换 PIN 或清理证书作为先行处理。

用户将 Windows 代理切换为智能模式后复测：路由仍走 `nekotun`，TLS 1.2/1.3 均握手超时；额外仅对单个探测 socket 指定 WLAN 接口和源地址（未修改系统路由）后，TCP 连接同样超时。智能模式切换尚未恢复可用通道，继续等待 Windows 接入 Mac 所在局域网。未发送新的配对请求或消耗 PIN 尝试次数。

进一步核对 Windows：系统代理开关为关闭，`nekotun`（sing-tun）网卡却仍为 Up，且保留 `0.0.0.0/1` 和 `128.0.0.0/1` 两条路由。到 Mac 的实际 TCP 源地址是隧道地址 `172.19.0.1`，同步端口的 TLS 仍超时。系统代理开关与 TUN 路由是两层。关闭或退出 TUN 后先复测路由与 TLS；若 WLAN 跨子网仍不可达，再检查路由器间转发或在同一局域网验收。

**跨子网与 TUN 共存修订（2026-12-06）**：Windows 引导始终提供 Mac 地址 + 6 位码和一键配对口令入口。Bonjour 结果只表明发现设备；跨子网可用性由实际连接决定。SunDeck 对私网 IPv4 目标优先尝试可用的 Wi-Fi / 以太网接口，允许经该接口的网关转发，失败后再尝试系统默认路由。首次配对、受证书约束的 HTTPS/WSS 和 Sunshine 代配对共用此策略。出站接口仅绑定到 SunDeck 自己的套接字。TCP 与 TLS 失败分别提示，证书检查保持原有流程。

Windows Release 标准构建成功，CTest **63/63**、前端回归 **4/4**。新版 Windows WebView2 已打开“寻找你的 Mac”，确认手动配对入口可见。当前真机复测仍是 WLAN 直连 TCP 超时、默认 TUN 路径 TLS 超时。后续验收保留 TUN，先确保两个路由器之间可转发，再分别确认同子网与跨子网的 6 位码配对、4 位 PIN 自动配对及 Desktop 首帧。对明确隔离的网段验收友好提示。Moonlight 为独立进程，若其流量仍进入 TUN，须通过代理客户端给目标 Mac 设置直连例外。干净 Mac 验收仍待执行。

**同子网复测**：Windows 切到 `192.168.3.82/24` 后，`nekotun` 仍为 Up，到 Mac `192.168.3.72` 的路由选中 WLAN。TLS 握手完成，无凭据的 `/api/v1/status` 返回预期 HTTP 401；新版 Windows 界面显示“局域网发现”的 Mac。下一步在本地提交新 6 位码。跨子网的连通与 Desktop 仍待单独验收。

**同子网首次配对与 Desktop 续测（2026-12-06）**：用户在 Windows 本地输入 6 位码并确认成功；新 DPAPI 凭据文件已创建，向导显示“已配对 Mac”“局域网直连”和“一切准备就绪”。点击 SunDeck“立即连接我的 Mac”后，官方 Moonlight 以 LAN 地址进入 `stream Desktop`。日志确认 3120×2080@60、D3D11VA 硬解初始化及首个视频包（100 ms），未出现要求手动输入 Moonlight PIN 的步骤。该次启动通过了 SunDeck 的 Moonlight 配对检查，但没有独立记录到 `pair --pin` 进程或 Sunshine 审批事件，不能单凭 Desktop 成功断定一定执行了新的 4 位握手。首个视频包已验证，实际画面由本地用户确认。下一步使用备用 Mac 或快照跑干净 Mac 首次引导，并用从未配对过的 Sunshine 实例补验证 4 位代配对分支。

**优先级调整**：用户确认沿用开发阶段已有的 4 位 PIN 自动握手验证，本轮先完成跨子网首次 6 位码配对与 Desktop 闭环，再进入下一项测试。先保留同子网凭据作为对照，验证跨子网 TCP/TLS 后，再可恢复地隔离 Windows 本地配对状态。Mac 继续使用原有系统和 Sunshine。未执行 Unpair All。

**跨子网复测**：Windows 已切回 `192.168.2.36/24`（网关 `192.168.2.1`），Mac 仍为 `192.168.3.72`。指定 WLAN 出站后，SunDeck `48100` 与 Sunshine `47989` 的 TCP 连接均超时；默认路径仍走 `nekotun`，TCP 建连后 TLS 超时。需要核实路由器接线、转发与返回路径。现有同子网配对仍保留，本轮没有发起跨子网配对。

**验收范围确认**：按用户要求，当前路由不可达的跨子网环境不阻塞 Phase 3。可互通局域网内的首次配置与配对已用同子网真机验证；可达的不同子网拓扑未实测。下一项为干净 macOS 首次引导，验证 Sunshine 官方装配、首次凭据与预设初始化、权限就绪和 6 位码显示。在隔离的 macOS 环境操作，保留主系统的 Sunshine、钥匙串和同子网配对。4 位 PIN 沿用历史验证。

**现有 Mac 上的 Sunshine 重装引导（2026-12-06，通过）**

- 环境为 Apple Silicon Mac、macOS 27.2.1（26B131）。使用仓库内现有的 `dist/SunDeck.app`（0.1.0，构建号 1，主程序时间 15:21:03 JST），从该路径重启后确认进程存活。本轮未重建。仓库基线为 `main` 的 `9e421cd`，工作区原有四处产品文件改动及 `.vscode/` 均保留，现有构建与工作区源代码的精确对应关系未核实。
- 旧安装为 `/Applications/Sunshine.app`，版本 2026.914.233613，签名来自 LizardByte。PATH、两个 Homebrew 可执行文件路径及 LaunchAgent/Daemon 检查未发现其他 Sunshine。应用切换前有 UU 远程独立连接，Sunshine 端口仅监听，未发现活动串流连接。
- 私有备份位于 `/Users/hongxu/SunDeckAcceptanceBackups/phase3-sunshine-20261206-152319-gOTJql`。已核对 `~/.config/sunshine/` 副本的目录内容、权限和属主，历史 Application Support 配置目录不存在。SunDeck 与 Sunshine 退出后，把旧应用原包移入备份，核实同一文件系统、原目录项消失、备份签名有效及 Sunshine 进程未重新出现。
- SunDeck 从“只在家里 / 同一 Wi-Fi”流程自动下载并打开官方 `Sunshine-macOS-arm64.dmg`，日志于 15:27:27 JST 记录 `setup.sunshine_installer_launched`。安装环节唯一的人工操作是把 DMG 内的 `Sunshine.app` 拖到“应用程序”。新应用版本为 2026.914.233613，与旧版相同，签名验证通过，并确认与备份包是不同的文件系统目录项。
- 向导自动识别新安装并继续准备。日志于 15:27:30 JST 记录预设应用，15:27:34 JST 确认自动重启成功。用户未报告再次点击“重新自动准备”、手动重启、打开 Sunshine Web 或重输管理凭据。用户在本机确认向导经过权限页并进入 6 位码配对页，复用既有权限，验收停在配对页。
- Sunshine 当前从 `/Applications/Sunshine.app` 运行，本机 `/serverinfo` 返回 HTTP 200。Sunshine 配对状态文件和现有证书材料与备份逐字节一致。旧应用与配置备份保留，当前无需回退。首次凭据初始化、首次权限授权和干净 macOS 验收继续维持原状态。同子网 Windows 首次配对和 Desktop 沿用本节既有记录，4 位 PIN 沿用开发阶段验证。当前跨子网不互通不影响本项结论。

**实测进度回填（截至 2026-12-06，Windows + 当前 Mac 环境）**

| 验收项 | 当前实测结果 |
| :--- | :--- |
| Mac 零接触 Sunshine Web 引导 | ✅ **现有 Mac 重装通过**。SunDeck 自动下载并打开官方 ARM64 DMG，安装阶段仅需把 `Sunshine.app` 拖入「应用程序」。向导自动识别新安装、应用预设并重启，复用既有权限后进入 6 位码页面。⏳ 干净 macOS 的首次凭据初始化与首次权限授权待验。 |
| Win 零接触 Moonlight 设置引导 | ✅ **可恢复重置后的干净应用状态通过**。卸载旧 MSI 登记后，SunDeck 重试并启动官方 Moonlight 6.2.0 安装器；完成安装后自动检测、备份注册表并写入预设，未打开 Moonlight 设置页。同子网自动发现 Mac 并完成首次 6 位码配对。 |
| 一键连入 + 4 位 PIN 自动代配对 | ✅ 同子网从 SunDeck 一键启动 Desktop，Moonlight 日志确认收到首个视频包。4 位 PIN 自动代配对与持久化判定沿用开发阶段实测，本次收尾未单独重测新握手。 |
| 局域网与 TUN 共存 | ✅ 同子网可达时，TUN 网卡保持启用，Windows 经 WLAN 直连并完成 6 位码配对与 Desktop 启动。⏳ 可互通的不同子网尚未实测；本次路由不可达的跨子网环境不阻塞收尾。 |
| 低延迟与 4:4:4 自检 | ⚠️ 新真机日志确认 D3D11VA 硬解、HEVC Main10、3120×2080@60；办公档约 59.4–60.1 FPS、解码 **1.26–1.35ms**、网络 **1ms**，影音档约 59.9 FPS、解码 **0.56ms**、网络 **2ms**。本机 GPU 仅 4:2:0，120 FPS/4:4:4 目标场景仍未验证。 |
| 画质切换 + 立即重连 | ✅ 用户真机确认控制坞子面板通过；办公/影音切换与立即重连链路通过，办公 **40000 kbps**、影音 **20000 kbps** 均有新会话日志佐证。 |
| Windows 离线兜底 | ✅ 用户确认通过。Mac 离线时重新运行引导可回到扫描/延后配对入口，本机准备不卡死，服务恢复后可继续连接。 |
| Tailscale 三态 | ✅ 用户确认 A（Mac 在线）、B（Mac 装了 Tailscale 但未开 SunDeck）、C（账号下无 Mac）全部通过。 |
| Tailscale 漫游与热点串流 | ❌ **后续专项**：Windows 使用手机热点时，Tailscale 组网下经常无法连入；降低画质后即使连上也严重卡顿。详细时间线、IDR、DERP 与丢帧证据见下方记录，当前不得记为漫游通过。 |
| 安全回滚 | ✅ Windows 原注册表恢复与 Mac 配置备份还原均已验证，双端日志脱敏复核无命中。用户后续确认 Mac 回滚、重新自动准备与重连通过。本次 Mac 重装保留原应用和配置备份，无需回退。 |

**构建与回归**：Windows 标准 Release 构建通过，CTest **63/63**、前端回归 **4/4**。Mac 重装使用现有 `dist/SunDeck.app`，本轮未重建；先前的 Mac 构建与测试记录见 §3。Tailscale 三态已由用户确认真机通过，热点串流的失败证据见下方。

**Tailscale 漫游复测（2026-12-06）**：用户确认第 4 项三态通过。热点下同步能切到 Tailscale 并复用配对。串流曾因旧局域网地址的 TCP 探测误报而选错地址，现改为根据 Sunshine 的状态响应选路，并将跨网 Moonlight 应用列表超时与需要配对分开处理。Windows CTest **63/63** 通过。新版两次均经 Tailscale 地址到达 Sunshine 并收到 Desktop 启动响应，随后分别在 RTSP 和 Moonlight UDP 47999 控制握手失败，尚未收到首帧。该网络实测走 DERP 中继，热点串流与切回局域网待继续复验。

后续双端包头显示 Tailscale 上的 UDP 48000 音频流量可双向到达。直接用 Moonlight 连接 Tailscale 地址仍可复现。Mac 使用日本时区，Windows 使用香港时区。统一为香港时间后，Sunshine 在 00:12:40.555 建立会话，00:12:50.560 报 `Initial Ping Timeout`，Mac 在 00:12:51.177 抓到 TCP 48010 RST，Windows 报 RTSP `PLAY` 连接重置。

临时用 `ping_timeout = 30000` 做单变量对照后，热点经 Tailscale 首次收到视频包（3120×2080@60，18000 kbps，首个视频包耗时 1600 ms）。Sunshine 的 HEVC VideoToolbox 编码器多次报告未按请求生成 IDR，Windows 同时报告丢帧并等待 IDR。Moonlight 在启动约 34 秒后断开（`-101`），Sunshine 约 10 秒后报告会话清理卡住（`Fatal: Hang detected`）。重启临时实例后，720p@30、2500 kbps、H.264/SDR 也收到首个视频包和音频。约 11 秒后 Moonlight 因未收到完整视频帧再次报 `-101`，同时记录音频丢包。此次断开后 Sunshine 状态接口仍返回 HTTP 200，Tailscale 仍走 DERP。该热点链路尚未通过验收。

Mac 日志确认低负载 H.264 VideoToolbox 同样反复报告未生成 IDR。保持 720p@30、2500 kbps、H.264/SDR 与同一热点，Windows 改用软件解码后收到视频包并维持会话约 38 秒，但 Moonlight 统计网络丢帧 **96.85%**、平均网络延迟 **1640 ms**、实际渲染 **0.39 FPS**。主动结束该次测试后，Sunshine 状态接口仍返回 HTTP 200。官方预发布版 `v2026.1202.222431` 包含 macOS 原生 VideoToolbox 编码器（Sunshine PR #6086），该版本及可建立 Tailscale 直连的异网环境均待对照。

切回家庭 Wi-Fi 后，SunDeck 原有同步连接仍留在 Tailscale。Windows 新版会在远程同步期间定期检测本机直连路由和 Mac 同步端口，并通过既有证书绑定机制切回 LAN。受控真机验收让测试版首次优先走 Tailscale，同一个 SunDeck 进程约 9 秒后迁回 LAN。串流另行验证：已恢复 3120×2080@60、40000 kbps，Moonlight 6.2 收到 LAN 地址参数后，仍使用其缓存的 Tailscale 本地地址。完整的串流双向切换待验收。

---

## 5. Phase 3 闭环收尾确认与非阻断遗留专项（Phase 4 前基线）

### 5.1 Phase 4 进入基线（已验证，零退化门禁）

| 端 / 模块 | 基线指标 | 说明 |
| :--- | :--- | :--- |
| **Mac 端 XCTest** | `SunDeckCoreTests` **91/91** + `SunDeckCLITests` **3/3** | 含 `restartSunshine` 断连重试、`NetworkProfile`、`120Hz`、`DependencyInstaller`、`Watchdog`、`SyncServer` 全量集成回归；Release `dist/SunDeck.app` 可完整组装。 |
| **Windows 端 CTest** | Release Catch2 **63/63** | 含 Phase 2 `51/51` 与 Phase 3 新增的预设逻辑、端点漫游、Tailscale 3 态、Moonlight 注册表备份/回滚、脱敏与协议消息测试。 |
| **Windows 前端** | `tsc --noEmit` + `vite build` + **4/4** `onboarding-tailscale.test.mjs` | 无类型错误，Tailscale 3 态及地址兜底状态机通过单测。 |
| **协议与合规** | **11/11** Draft 2020-12 Schema + 零新增三方依赖 / 零 Hook | 保持 GPL-3.0 严格进程边界与原生系统 API 实现。 |

### 5.2 非阻断后续专项与待补测清单（归档追踪）

以下事项经实机验收如实记录、由用户确认不阻塞 Phase 3 收尾与 Phase 4 启动；为保持 [V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md) 原定 `Phase 1 → Phase 4` 开发节奏，已统一归档至 [V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md](./V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md)，待 **Phase 4 全部开发完成后** 统一专项攻克与清零：

1. **热点 + Tailscale DERP 串流与双向漫游专项**
   - 现象：手机热点经 Tailscale DERP 中继时 RTSP/UDP 47999 控制握手及 VideoToolbox IDR 易超时/高丢包（`96.85%`），`ping_timeout = 30000` 单变量实测仍高延迟；此外切回家庭 Wi-Fi 后 SunDeck 同步层已可自动迁回 LAN（~9s），但 Moonlight 6.2 会缓存此前 Tailscale 地址，完整串流层双向漫游策略与官方新版本（如含原生 VideoToolbox 编码器的 `v2026.1202.222431` / PR #6086）及 Tailscale P2P 直连异网环境待专项验证。
2. **隔离环境 / 特定硬件补测项**
   - 全新干净 macOS（无历史 Sunshine/Keychain/TCC 权限）下的首次凭据初始化（`--creds`）、首次屏幕录制与辅助功能授权引导及全新 Sunshine 实例的 4 位 PIN 自动化配对握手全流程。
   - 可互通的不同子网（Router-to-Router 可达）拓扑下的首次 6 位码配对与 Desktop 启动。
   - 支持 HEVC 4:4:4 硬解 GPU + ≥120Hz 显示链路下的 `yuv444="true"` 与 120fps 实机帧率/延迟（`Decoding time < 3ms`）自检。
3. **已知非阻断缺陷待排查**
   - Mac 同步端口不可达（离线）时，Windows 主控台点击“解除配对并撤销本设备”后本地凭据虽正常清除，但偶发进程异常退出（Windows Application 事件日志 `0xc0000409`），待后续独立复现定位。
