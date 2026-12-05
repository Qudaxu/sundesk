# SunDeck V1.0 Phase 3 交付报告与 Windows 机验收交接清单

> **阶段**：Phase 3 — 零配置“傻瓜式”引导与官方依赖自动装配 + 低延迟配置调优 + 画质预设接入  
> **日期**：2026-12-05  
> **前置基线**：`a454c0b`（Phase 2 闭环收尾，Mac `70/70 + 3/3`、Win `51/51`）  
> **当前状态**：✅ **Mac 端、跨端协议/Schema、Windows 核心/UI 编码与自动化验证已通过**（Mac 基线 `SunDeckCoreTests` **82/82** + 本次新增 4 项、`SunDeckCLITests` **3/3**、Draft 2020-12 Schema **11/11**、Win 前端 `tsc + vite build` 零错误、Win Catch2 CTest **61/61**）。✅ 当前实机已完成 Sunshine 新版 `pairing_id` 兼容、Moonlight 6.2 自动配对、Desktop 真机串流、硬解/延迟、画质切换立即重连与 Windows 回滚。⚠️ **干净 Mac/Windows、Mac 配置回滚及 Tailscale 三态/漫游仍未完成**，不得将当前单机局域网结果记为全部 §4.3 通过。
> **实施依据**：[V1_PHASE3_PLAN.md](./V1_PHASE3_PLAN.md)、[V1_PHASE2_HANDOFF.md](./V1_PHASE2_HANDOFF.md)、[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)（§3 Phase 3）、[V1_UX_AND_DESIGN_SPEC.md](./V1_UX_AND_DESIGN_SPEC.md)（§3.4, §4）、[PROTOCOL.md](./PROTOCOL.md)（§3.3, §3.4）、[AGENTS.md](../AGENTS.md)。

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
| `Core/Setup/DependencyInstaller.swift` | 新增 | 官方 Sunshine（GitHub Release `.pkg`/`.dmg` → Homebrew → 官方页降级轮询）与按需 Tailscale 安装及 `tailscale status --json` 解析。 |
| `Core/Sunshine/SunshineAPIClient.swift` | 新增 | Keychain `com.sundeck.sunshine.api` CRUD、本机 REST 认证探测、保存前凭据预检与重新授权、`/api/restart` 与 `/api/pin` 代理；兼容新版 `GET /api/pin` + `pairing_id` 审批及旧版 `pin`/`name` 回退。 |
| `Core/Sunshine/SunshineConfigManager.swift` | 更新 | 新增 `MacQualityPreset`（`office`/`smooth`）、`SunDeckMacPreferences`、防覆盖 `initializeCredentialsIfNeeded`（CSPRNG + `--creds`）、`applyPreset` 强制 `encoder=videotoolbox`/`vt_realtime=enabled`/`hevc_mode=3`/`global_prep_cmd` 及 `launchSunshineIfNeeded`。 |
| `Core/SyncServer/NetworkAddressDiscovery.swift` & `PairingManager.swift` | 更新 | `buildNetworkProfile(from:remoteAccessIntent:)` 按用户意图控制 `remote_access_enabled`，避免家庭公网 IPv6 误触跨网引导。 |
| `Core/SyncServer/SyncModels.swift`, `HTTPWebSocketCodec.swift`, `TLSIdentityManager.swift`, `SyncServer.swift` | 更新 | 新增 `SunshinePairRequest`/`SunshinePairResponse`、502/503 状态行、`allowLocalEndpointReuse = true`、Bonjour `_sundeck._tcp` 广播及 `POST /api/v1/sunshine/pair` 路由。 |
| `Core/VirtualDisplay/DisplayTopologyManager.swift` | 更新 | `hasExactMatchingMode` 校验高刷刷新率（防止 60Hz→120Hz 原地切屏回退 60Hz），抽取可测描述符匹配逻辑。 |
| `Core/Logging/StructuredLogger.swift` | 更新 | 新增 `Basic `、`--creds` 与 JSON `"password"` 脱敏。 |
| `UI/OnboardingWindow.swift` & `UI/SunDeckApp.swift` | 重构/更新 | D6 线性 4 步去术语化零配置向导（`520×560pt`：场景与网络意图 → 自动装配与静默配置 → 1.5s 权限轮询 → 6 位 PIN/QR 连入自动完成），接线 `SyncServer` 意图与代配对回调；既有 Sunshine 凭据保存前预检且可重新授权，Prep Command 从当前 App Bundle 动态解析 `sundeck-cli`。 |
| `Tests/SunDeckCoreTests/{DependencyInstallerTests,SunshineAutoSetupTests,NetworkProfileAnd120HzTests}.swift` | 新增 | 覆盖官方资产筛选/降级、Tailscale JSON 解析、凭据防覆盖、日志脱敏、REST `/api/pin`、原子备份回滚、`POST /api/v1/sunshine/pair` 集成测试、网络意图与 120Hz 刷新率匹配。 |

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
| `src/sync/{CredentialStore,ProtocolMessages,SyncHttpClient,SyncClientService}.{hpp,cpp}` & `src/logging/Redactor.cpp` | 更新 | DPAPI 持久化 `network_profile`；新增 `SubmitSunshinePin`；Asio 800ms LAN 优先非阻塞候选漫游重连；补齐 `Basic ` 与 `"password"` 脱敏。 |
| `src/ui/AppMessages.hpp`, `src/main.cpp`, `CMakeLists.txt` | 更新 | 新增 `WM_SUNDECK_ASYNC_TASK` 异步任务调度、开机/向导状态持久化、mDNS/Tailscale 探测定时器与全部 Phase 3 WebView2 指令。 |
| `frontend/src/{bridge.ts,App.tsx}` & `frontend/src/onboarding/OnboardingWizard.tsx` | 更新/新增 | 迁出旧四步卡片为 D6 3 步线性向导（自动装配 → 并行扫描/`network_profile` 继承/Tailscale 3 态/兜底出口 → 悬浮坞引导与一键连接）；主控台新增“连接我的 Mac”、画质预设与折叠“高级与诊断”微调。 |
| `frontend/src/dock/DisplayPanel.tsx` | 更新 | 补齐悬浮控制坞子面板 1 画质场景预设（`办公清晰` / `影音流畅`）、GPU 4:4:4 降级提示与 `[立即重连]`。 |
| `tests/{MoonlightPresetLogicTests,EndpointSelectorTests,TailscaleStatusParserTests,MoonlightConfiguratorTests}.cpp` & `{RedactorTests,ProtocolMessagesTests}.cpp` | 新增/更新 | 覆盖 120Hz/4:4:4 策略、注册表孤立 HKCU 临时键读写/备份/回滚、端点漫游、Tailscale 3 态、脱敏与 `SunshinePair` 校验。 |

---

## 3. 本机（macOS）已实测验证结果

| 验证项 | 命令与条件 | 实际结果 |
| :--- | :--- | :--- |
| **Mac 端全量测试与打包** | `./scripts/build-mac.sh` | ✅ **Exit 0**：`SunDeckCoreTests` **82/82 passed (0 failures)**；`SunDeckCLITests` **3/3 passed (0 failures)**；Release 产物 `dist/SunDeck.app` 组装完成。 |
| **Draft 2020-12 Schema 校验** | `mise x uv@0.13.9 -- uv run --offline --with jsonschema --with referencing` | ✅ **ALL_SCHEMAS_VALIDATED_OK (11 schemas)**（覆盖全部 10 份冻结 Schema + 新增 `sunshine-pair.schema.json`）。 |
| **Windows 前端校验** | `cd apps/win-companion/frontend && npx tsc --noEmit && npm run build` | ✅ **Exit 0**：TypeScript 类型检查零错误，`vite build` 1.27s 完成输出。 |
| **Windows C++ 静态编译项排查** | 人工核查全量新增/修改 C++ 文件 | ✅ 已补齐 `EndpointSelector.cpp` `<cctype>`、`MoonlightConfigurator.{hpp,cpp}` `<memory>`/`<cstring>`，并消除 `MoonlightConfigurator.cpp` 与 `LanDiscovery.cpp` 潜在 MSVC `/W4` C4189 警告。⚠️ **尚未在 Windows 机器运行 MSVC 编译与 Catch2 CTest**，需交由 §4 完成。 |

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
- [ ] **Win 零接触 Moonlight 设置引导**：在干净 Windows 机启动 `SunDeckWinCompanion.exe`，自动装配 Moonlight 并备份原注册表后写入最佳配置；局域网自动发现 Mac 并输入 6 位码配对。
- [x] **一键无边框全屏连入 + 4 位 PIN 自动代配对**：点击 `[立即连接我的 Mac]`，后台自动完成 Moonlight ↔ Sunshine 4 位 PIN 代配对并进入无边框全屏远程桌面，右上角悬浮控制坞正常浮现。
- [ ] **低延迟与 4:4:4 硬解自检**：按 `Ctrl + Alt + Shift + S` 核验 `Video decoder` 为硬件解码、`Decoding time < 3ms`、`Incoming FPS` 稳定对齐 120fps（≥120Hz 局域网）或显示器原生刷新率。
- [ ] **控制坞子面板 1 画质切换 + 立即重连**：主控台共享状态机已实测：活动会话中切换 `办公清晰` / `影音流畅` 后出现 `[立即重连]`，点击后自动重连并以新码率生效；控制坞触发条已出现，但子面板本身尚未单独操作验收。
- [ ] **先装 Windows 兜底与 Tailscale 3 态 + 漫游**：
  - 未启动 Mac 时点击“先完成本机准备，稍后再配对”不卡死；
  - 开启跨网模式验证 Tailscale 3 态提示（Mac 在线 / Mac 装了 Tailscale 但未开 SunDeck / 账号下无 Mac）；
  - 已开启跨网的 Mac 配对后 Windows 自动弹出继承跨网通道轻提示，并在切换网络后实现 LAN ↔ Tailscale 无缝重连。
- [ ] **安全回滚验证**：验证 Mac `sunshine.conf.bak` 还原与 Win 高级设置“还原 Moonlight 原配置”均可无损恢复原配置，且双端日志中无任何明文密码/Basic Auth/PIN/Bearer Token。

**实测进度回填（2026-12-05，Windows + 当前 Mac 环境）**：

| 验收项 | 当前实测结果 |
| :--- | :--- |
| Mac 零接触 Sunshine Web 引导 | ⚠️ 既有 Mac 已完成新版 App 自动准备、既有凭据预检/重新授权、Keychain 保存和动态 Prep Command；从 `dist/SunDeck.app` 运行已验证。未在干净 Mac 重跑安装与首次凭据初始化。 |
| Win 零接触 Moonlight 设置引导 | ⚠️ 实装 Moonlight 6.2.0 已验证路径检测、注册表备份、最佳配置写入及现有 6 位码安全连接；干净 Windows 自动装配与首次 6 位码配对未重跑。 |
| 一键连入 + 4 位 PIN 自动代配对 | ✅ Sunshine 新版 `pairing_id` 审批与 Moonlight 6.2 持久化判定均通过；清理上游旧证书冲突后，自动完成配对、正常关闭 pair 进程并进入 Desktop 真机画面，悬浮控制坞出现。 |
| 低延迟与 4:4:4 自检 | ⚠️ 新真机日志确认 D3D11VA 硬解、HEVC Main10、3120×2080@60；办公档约 59.4–60.1 FPS、解码 **1.26–1.35ms**、网络 **1ms**，影音档约 59.9 FPS、解码 **0.56ms**、网络 **2ms**。本机 GPU 仅 4:2:0，120 FPS/4:4:4 目标场景仍未验证。 |
| 画质切换 + 立即重连 | ⚠️ 主控台从影音 **20000 kbps** 切回办公 **40000 kbps** 已通过。后续真机复测中，串流出现上下黑边，控制坞无法展开。修复后，Windows 自动化已验证控制坞展开、画质子面板和重连指令，实机鼠标操作与新会话码率待复验。 |
| Windows 兜底 + Tailscale 3 态 + 漫游 | ⚠️ 停止 Mac 上的 Sunshine 后重新运行 Windows 引导，旧版仍显示就绪。修复后，实际 Windows WebView2 验证 Mac 离线时可延后配对，重新运行仍回到兜底界面。模拟仅 Sunshine 停止和服务恢复均得到预期引导结果。Tailscale 三态与漫游仍未实测。 |
| 安全回滚 | ✅ Win 原注册表已恢复，Mac `diff -u sunshine.conf.bak sunshine.conf` 无输出，双端日志脱敏复核无命中。Mac 回滚后能重连，但自动准备清单曾停在“待准备”；修复后待在 Mac 重新打包复验。 |

**复测版本**：Windows 标准 Release 构建和 CTest **62/62** 通过。Mac 仍需执行 `./scripts/build-mac.sh` 并用新包验证：回滚后点击“重新自动准备”，确认配置通过检查，再开启全新 Desktop 会话并至少保持 90 秒，覆盖 watchdog 原先的超时区间。若 Moonlight 捕获了本地鼠标，可用其官方快捷键 `Ctrl+Alt+Shift+Z` 释放，再操作控制坞。
