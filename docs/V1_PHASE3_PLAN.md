# SunDeck V1.0 Phase 3 实施计划（已确认）

> **阶段**：Phase 3 — 零配置“傻瓜式”引导与官方依赖自动装配 + 低延迟配置调优 + 画质预设接入  
> **基线**：`main` @ `a454c0b`（Phase 2 闭环收尾；Mac `70/70 + 3/3`、Win `51/51`）  
> **已拍板策略**：Q1–Q5 全部采用推荐方案 **A**。  
> **合规红线**：严格遵守 [AGENTS.md](../AGENTS.md) GPL-3.0 源码/二进制隔离、依赖白名单（零新增第三方依赖）、`sunshine.conf.bak` 原子替换、Keychain/DPAPI 存储与日志脱敏、Win 零 Hook 不变量，以及 Phase 3/4 严格边界。

---

## 1. 已确认设计决策（Q1–Q5）

| 编号 | 决策主题 | 已确认方案（Option A） |
| :---: | :--- | :--- |
| **Q1** | Moonlight ↔ Sunshine 4 位 PIN 代配对 | 在 Mac `SyncServer` 增量新增 Bearer 鉴权端点 `POST /api/v1/sunshine/pair`（`{"pin":"^[0-9]{4}$","client_name":"..."}`），仅转发本机 `https://127.0.0.1:47990/api/pin`；在 `docs/PROTOCOL.md` 增量补充 §3.4 并新增 `packages/protocol-schemas/sunshine-pair.schema.json`，不修改既有 10 份冻结 Schema。Windows 先用官方 `list` 预检已配对主机；未配对时以 CSPRNG 生成 4 位 PIN，通过 Moonlight v6 官方 `pair --pin` 启动配对，并在配对请求发起后经加密通道代提交同一 PIN，异常时优雅降级。 |
| **Q2** | Mac 官方 Sunshine 自动装配优先级 | 三级官方链路：① 复用 `/Applications/Sunshine.app`、Homebrew 或 PATH 已有安装 → ② 查询官方 GitHub Release API 匹配当前架构原版 `.pkg`/`.dmg` 拉起系统安装器 → ③ 有 `brew` 时受控执行 `brew tap LizardByte/homebrew && brew install sunshine`，失败则打开官方下载页并每 1.5s 轮询就绪。 |
| **Q3** | Windows 局域网发现与 `network_profile` 漫游 | Windows 使用系统原生 Win32 DNS-SD（`windns.h` + `dnsapi.lib`，零新增依赖）并行配合 `tailscale status --json`；Mac 仅在用户显式选择“外出/跨网远程”时才将 `network_profile.remote_access_enabled` 置为 `true`（避免国内宽带公网 IPv6 误触发）；Windows 重连与拉起 Moonlight 优先 800ms 探测 `lan_hosts`，不可达自动切换 `tailscale_host`。 |
| **Q4** | Windows GPU HEVC YUV 4:4:4 硬解检测与降级 | 使用零依赖 `d3d11.lib` + `dxgi.lib` 查询 `ID3D11VideoDevice` 对 `HEVC_VLD_MAIN` 及 4:4:4 输出格式支持；不支持或不确定时安全降级为高码率 YUV 4:2:0 硬解（界面去术语化提示），折叠“高级与诊断”保留手动开关与 `Ctrl+Alt+Shift+S` 自检指引。 |
| **Q5** | Phase 3 与 Phase 4 UI 边界 | Mac 重构 `OnboardingWindow.swift` 为 D6 线性 4 步向导（保留原菜单栏 `.menu`）；Windows 将旧四步卡片迁出 `App.tsx` 为独立 `OnboardingWizard.tsx`、新增“连接我的 Mac”及高级开关，并补齐悬浮控制坞子面板 1（`DisplayPanel.tsx`）画质场景切换与 `[立即重连]`。不做 Phase 4 全量视觉重构、生产 Ed25519 公钥替换或 DMG/安装器打包。 |

---

## 2. 分步实施清单（跨端分工）

### Track A：跨端协议与数据契约扩展
- **A1. 增量 Sunshine 代配对协议与 Schema**：
  - `docs/PROTOCOL.md` 新增 §3.4（`POST /api/v1/sunshine/pair`）。
  - 新建 `packages/protocol-schemas/sunshine-pair.schema.json`（Draft 2020-12）并通过校验。
  - Mac `SyncModels.swift` 与 Win `ProtocolMessages.{hpp,cpp}` 新增 `SunshinePairRequest` / `SunshinePairResponse`。
- **A2. `network_profile` 用户意图语义**：
  - Mac `NetworkAddressDiscovery.buildNetworkProfile(from:remoteAccessIntent:)` 支持按用户意图控制 `remote_access_enabled`。
  - Mac `UserDefaults` 持久化 `SunDeckRemoteAccessIntent`（默认 `false`）与 `SunDeckQualityPreset`（默认 `office`）。

### Track B：Mac 端实施（`apps/mac-companion`）
- **B1. Bonjour mDNS 广播、120Hz 虚拟屏修复与日志脱敏**：
  - `SyncServer.swift`：在 `NWListener` 挂载 `_sundeck._tcp` Bonjour 服务（TXT 仅含 `v`/`sid`/`fp` 前缀，无 PIN/Token）；接入 `remoteAccessIntentProvider` 与 `POST /api/v1/sunshine/pair`。
  - `DisplayTopologyManager.swift`：`hasExactMatchingMode` 增加 `refreshRate` 精确匹配检查（兼容虚拟屏上报 `0Hz` 回退），确保 120Hz 不回退 60Hz。
  - `StructuredLogger.swift`：补充 `Basic <base64>` 与 `--creds` 参数脱敏。
- **B2. 官方依赖自动装配（新建 `Core/Setup/DependencyInstaller.swift`）**：
  - 抽象 `CommandRunner` / `HTTPFetcher` 支持离线全量 Mock 单测。
  - 实现 Sunshine 三级官方安装与 Tailscale 安装/状态 JSON 解析。
- **B3. Sunshine 静默凭据初始化、REST 代理与预设（新建 `Core/Sunshine/SunshineAPIClient.swift`，增强 `SunshineConfigManager.swift`）**：
  - Keychain 存取（`com.sundeck.sunshine.api`）；检测 `sunshine_state.json` 与 `/api/config`，仅在未配置凭据时生成 CSPRNG 凭据并执行 `sunshine --creds`（严禁覆盖已有密码）。
  - 支持 `office` / `smooth` 场景预设，统一强制 `encoder=videotoolbox`、`vt_realtime=enabled`、`hevc_mode=3`、`address_family=both`、`global_prep_cmd`（`sunshine.conf.bak` 原子备份 + `fsync` + `rename(2)`）。
  - `SunshineAPIClient` 统一封装 `/api/restart`、`/api/pin` 与认证态探测。
- **B4. Mac D6 线性零配置向导（重构 `UI/OnboardingWindow.swift`，接线 `UI/SunDeckApp.swift`）**：
  - 4 步线性向导（`520×560pt`）：Step 1 场景与网络意图 → Step 2 自动装配与静默优化进度 → Step 3 权限 1.5s 无弹窗轮询亮绿灯 → Step 4 6 位配对码/二维码/口令复制与等待连入自动完成；严格去术语化。
- **B5. Mac XCTest 覆盖与构建**：
  - 新增 `DependencyInstallerTests`、`SunshineAutoSetupTests`、`NetworkProfileAnd120HzTests`。
  - 执行 `./scripts/build-mac.sh` 验收 `SunDeckCoreTests` + `SunDeckCLITests`（3/3）+ `dist/SunDeck.app`。

### Track C：Windows 端实施（`apps/win-companion`）
- **C1. 跨平台核心逻辑（编入无 Boost `sundeck_sync_core`）**：
  - `src/setup/MoonlightPresetLogic.{hpp,cpp}`：声明式低延迟参数（Borderless、捕获系统快捷键、`≥120Hz` LAN 优先、绝对鼠标、默认关闭 V-Sync/Frame Pacing、GPU 4:4:4 门控降级、Qt `QSettings` 值模型与 JSON 备份序列化、安全 CLI 参数生成）。
  - `src/setup/EndpointSelector.{hpp,cpp}`：LAN 优先 → Tailscale → IPv6 漫游候选排序与 `100.64.0.0/10`/`fd7a` URI 检测。
  - `src/setup/TailscaleStatusParser.{hpp,cpp}`：D6 Tailscale 3 态精准判定解析器。
  - `src/sync/CredentialStore.{hpp,cpp}`：DPAPI 凭据兼容持久化 `network_profile`。
  - `src/logging/Redactor.cpp`：补充 `Basic ` 与 `"password"` 脱敏。
- **C2. Windows 原生装配、GPU 探测、注册表配置与发现（`WIN32` 目标）**：
  - `src/setup/GpuCapabilityDetector.{hpp,cpp}`（`d3d11` + `dxgi`）。
  - `src/setup/MoonlightConfigurator.{hpp,cpp}`（`IRegistryStore`、`moonlight_reg_backup.json` 原子备份/回滚、`LaunchMoonlightStream`、`PairMoonlightWithSunshine`、`ReconnectMoonlight`）。
  - `src/setup/DependencyInstaller.{hpp,cpp}`（`winget` 优先 + GitHub Release 官方安装器 + 浏览器降级轮询）。
  - `src/setup/LanDiscovery.{hpp,cpp}`（`dnsapi` 原生 DNS-SD `_sundeck._tcp.local` 浏览与解析 + TCP 端口探测）。
  - `src/sync/SyncHttpClient.{hpp,cpp}` & `SyncClientService.{hpp,cpp}`：`SubmitSunshinePin`、双址漫游连接、输出 `connection_route`。
- **C3. Windows 桥接、D6 零配置向导与悬浮控制坞子面板 1**：
  - `src/main.cpp` & `frontend/src/bridge.ts`：扩展向导/画质/高级微调/连接/重连命令与状态。
  - 新建 `frontend/src/onboarding/OnboardingWizard.tsx`：完整实现 D6 3 步状态机（Step 1 自动装配 → Step 2 并行探测 + `network_profile` 继承 + Tailscale 3 态提示 + 兜底出口 → Step 3 悬浮坞引导与立即连接）。
  - 完善 `frontend/src/dock/DisplayPanel.tsx`：新增“办公清晰 / 影音流畅”场景预设切换、GPU 降级轻提示与 `[立即重连]`。
  - 更新 `frontend/src/App.tsx`：移除旧内联四步卡片，接入“连接我的 Mac”、重新运行引导及折叠高级微调（V-Sync/Frame Pacing、注册表还原、`Ctrl+Alt+Shift+S` 指引）。
- **C4. Catch2 单测与前端构建**：
  - 新增 `MoonlightPresetLogicTests`、`EndpointSelectorTests`、`TailscaleStatusParserTests`、`MoonlightConfiguratorTests`、扩充 `RedactorTests`。
  - 验证 `npx tsc --noEmit && npm run build`。

### Track D：验证与 Windows 交接
- Mac 本机执行 `./scripts/build-mac.sh`、Draft 2020-12 Schema 全量校验、Windows 前端构建及 C++ 静态编译项排查。
- 产出 `docs/V1_PHASE3_HANDOFF.md`，供 Windows 机执行 `scripts\build-win.ps1`、Catch2 全量 CTest 与干净环境真机闭环验收。
