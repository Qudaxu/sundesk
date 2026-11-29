# SunDeck Milestone 4 公开资料前置调研报告

> **更新日期**：2026-11-29  
> **适用阶段**：Milestone 4（配置向导、IOKit 防休眠与 Ed25519 离线授权商业化底座）  
> **合规声明**：本文全部结论均基于 LizardByte 官方公开文档（`docs.lizardbyte.dev`）、Apple Developer 官方框架文档、libsodium 官方文档及 vcpkg 公开端口说明；**严格遵守 `AGENTS.md` GPL-3.0 隔离红线，未下载、查看或引用任何 Sunshine/Moonlight 源码**。

---

## 1. Sunshine macOS 配置文件精确格式与安全写入核查

### 1.1 配置文件路径与格式

| 文件 | macOS 官方默认路径 | 格式 | 说明 |
| :--- | :--- | :--- | :--- |
| 主配置文件 | `~/.config/sunshine/sunshine.conf` | 行式 `key = value`（`#` 注释行） | 官方文档默认路径；若检测到用户通过自定义目录运行，向导允许手动指定路径，但默认始终以 `~/.config/sunshine/sunshine.conf` 为准 |
| 应用清单文件 | `~/.config/sunshine/apps.json` | JSON 对象（含 `env` 与 `apps` 数组） | 单个应用支持 `"prep-cmd"` 数组与 `"exclude-global-prep-cmd"` 字段 |

> **兼容提示**：部分社区旧文档提及 `~/Library/Application Support/sunshine/sunshine.conf`，但 LizardByte 官方 macOS/Homebrew 文档当前以 `~/.config/sunshine/sunshine.conf` 为标准路径。体检器应优先检查 `~/.config/sunshine/sunshine.conf`，仅当其不存在且 `~/Library/Application Support/sunshine/sunshine.conf` 存在时给出路径提示与选择。

### 1.2 `global_prep_cmd` 与 `apps.json` `prep-cmd` 精确语法

1. **`sunshine.conf` 中的 `global_prep_cmd`**（推荐用于 SunDeck 一键注入）：
   - 语法为单行 JSON 数组字符串，每个元素包含 `"do"` 与 `"undo"` 字符串字段：
     ```ini
     global_prep_cmd = [{"do":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start","undo":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop"}]
     ```
   - 行为约束：
     - `do` 在所有应用启动前执行；**若 `do` 返回非 0 退出码，Sunshine 将中止推流**（因此 `sundeck-cli` 在无 `--strict` 时的 Fail-open 退出码 `0` 策略至关重要）。
     - `undo` 在串流结束后执行。
     - `"elevated"` 字段仅用于 Windows 服务模式提权（取字符串 `"true"`/`"false"`），macOS 上无需写入该字段。
   - **幂等无损合并规则**：
     - 若原 `sunshine.conf` 已存在 `global_prep_cmd`，必须先将其值解析为 JSON 对象数组，**完整保留所有非 SunDeck 条目**，仅更新或追加 `sundeck-cli` 对应条目，再序列化为紧凑单行 JSON，避免覆盖用户原有钩子或重复追加。

2. **`apps.json` 中的 `prep-cmd` 与排查建议**：
   - 每个应用条目结构示例：
     ```json
     {
       "name": "Desktop",
       "exclude-global-prep-cmd": "false",
       "prep-cmd": [
         { "do": "...", "undo": "..." }
       ]
     }
     ```
   - M4 一键向导**不强制改写 `apps.json`**（优先通过 `sunshine.conf` 的 `global_prep_cmd` 生效），但会只读扫描 `apps.json`：若发现某个应用显式设置了 `"exclude-global-prep-cmd": "true"`（或 `true`），在向导中发出黄色告警提示用户。

### 1.3 官方配置键名核实（办公预设）

根据 LizardByte Sunshine 官方配置文档，macOS 办公优化预设应写入的**真实存在且官方支持**的配置键如下：

| 配置键 | 推荐值 | 官方含义与说明 |
| :--- | :--- | :--- |
| `address_family` | `both` | 开启 IPv4 + IPv6 双栈监听（默认仅 `ipv4`），配合公网单播 IPv6 直连 |
| `encoder` | `videotoolbox` | 显式指定 macOS Apple VideoToolbox 硬件编码器 |
| `vt_coder` | `auto` | VideoToolbox H.264 熵编码方式（`auto` / `cabac` / `cavlc`，默认 `auto`） |
| `vt_software` | `auto` | VideoToolbox 软编回退策略（`auto` / `disabled` / `allowed` / `forced`，默认 `auto`） |
| `vt_realtime` | `enabled` | 启用 VideoToolbox 实时编码优先级，降低办公操作延迟 |
| `hevc_mode` | `3` | 向客户端通告 HEVC Main 与 Main10（HDR）能力，允许 Moonlight 协商高色度/高画质流 |
| `global_prep_cmd` | `[{"do":"...","undo":"..."}]` | 绑定 `sundeck-cli session start` / `session stop` |

> **关键勘误（避免写入无效配置键）**：官方 Sunshine 配置文档中**不存在** `yuv444 = true` 之类的顶层 `sunshine.conf` 键；YUV 4:4:4 色度采样由 Moonlight 客户端在连接参数中请求（`chromaSamplingType`），并取决于宿主机 OS 与硬件编码器能力。因此 SunDeck 预设在 `sunshine.conf` 中配置 `encoder = videotoolbox`、`vt_realtime = enabled`、`hevc_mode = 3`、`address_family = both` 与 `global_prep_cmd`，同时在 Windows 端向导中明确引导用户在 Moonlight 设置中勾选 **"启用 YUV 4:4:4（若编码器支持）"** 与 **"捕获系统快捷键"**。

### 1.4 Sunshine 安装检测与安全重启生效策略

- **安装路径检测**（纯只读文件/进程检查）：
  - Homebrew Apple Silicon：`/opt/homebrew/bin/sunshine`
  - Homebrew Intel：`/usr/local/bin/sunshine`
  - 应用包或用户自定义路径：`/Applications/Sunshine.app`、`$PATH` 查询
  - 进程存活检测：复用现有 `sysctl(KERN_PROC_ALL)` 检测 `sunshine` 进程及 PID。
- **修改后重启生效机制**：
  - Sunshine 修改 `sunshine.conf` 不会自动热加载，需要重启服务生效：
    1. **首选（若 Keychain 已配置本地 Sunshine REST 凭据）**：向导提供“通过本机 Sunshine API 重启”按钮，调用官方 `POST https://127.0.0.1:47990/api/restart`（Basic Auth）。
    2. **通用方式（无凭据时）**：检测是否存在 Homebrew LaunchAgent（`~/Library/LaunchAgents/homebrew.mxcl.sunshine.plist`），给出可一键复制的命令 `brew services restart sunshine` 或跳转 `https://localhost:47990` Web UI 重启，并通过对比 `sunshine` 进程 PID 变化实时确认重启完成。

---

## 2. macOS 13+ 权限体检与 IOKit 防休眠核查

### 2.1 权限无弹窗检测 API 与系统设置深链

| 权限项 | 无弹窗检测 API | 所属框架 | 触发系统授权弹窗（仅用户点击时调用） | macOS 13–15 系统设置深链 |
| :--- | :--- | :--- | :--- | :--- |
| **屏幕录制** (`kTCCServiceScreenCapture`) | `CGPreflightScreenCaptureAccess() -> Bool` | `CoreGraphics` | `CGRequestScreenCaptureAccess()` | `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` |
| **辅助功能** (`kTCCServiceAccessibility`) | `AXIsProcessTrusted() -> Bool` | `ApplicationServices` | `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])` | `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |

- **行为注意点**：
  - 体检界面打开时仅调用无弹窗 API（`CGPreflightScreenCaptureAccess()`、`AXIsProcessTrusted()`），并以 `1.5s` 间隔轮询刷新状态，避免启动即连弹多个系统权限框打断用户。
  - **辅助功能权限**：SunDeck B2 `CGEventTap` 强依赖此权限，授权后可直接在同进程内调用 `MacInputInterceptor.start()` 立即生效。
  - **屏幕录制权限**：macOS 授予屏幕录制后通常需重启对应进程生效，且**被控推流依赖 Sunshine 自身也拥有屏幕录制权限**；向导需明确提示用户在系统设置中同时勾选 `SunDeck` 与 `Sunshine`。

### 2.2 IOKit 防休眠断言与生命周期边界

- **核心官方 API（`IOKit.pwr_mgt`）**：
  - 创建：`IOPMAssertionCreateWithName(assertionType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertionID) -> IOReturn`（成功返回 `kIOReturnSuccess == 0`）。
  - 释放：`IOPMAssertionRelease(assertionID) -> IOReturn`。
- **两种断言类型在无头 Mac mini 上的行为**：
  1. `kIOPMAssertionTypePreventUserIdleSystemSleep`（`"PreventUserIdleSystemSleep"`）：阻止系统在无物理键鼠输入时进入空闲休眠，确保网络栈、Sunshine 与 SyncServer 持续在线。
  2. `kIOPMAssertionTypePreventUserIdleDisplaySleep`（`"PreventUserIdleDisplaySleep"`）：阻止虚拟屏/显示器休眠熄屏，避免 WindowServer 暂停帧合成或触发屏保锁屏。
- **`pmset -g assertions` 实测验证方式**：
  - 持有期间运行 `pmset -g assertions`，在 `Listed by owning process:` 下可见当前进程 PID 对应的 `PreventUserIdleSystemSleep` 与 `PreventUserIdleDisplaySleep` 条目，且 `named:` 为 SunDeck 显式原因串（如 `"SunDeck Remote Streaming Session"` / `"SunDeck Idle Keep-Awake"`）。
  - 释放后再次运行 `pmset -g assertions`，对应条目立即消失。
  - 若进程被 `kill -9` 强杀，macOS 内核电源管理子系统会自动回收该进程持有的全部 `IOPMAssertionID`，无系统级泄漏。
- **双作用域与 `VirtualDisplayManager` 生命周期绑定边界**：
  - **作用域 A — 串流会话断言（`session`）**：同时持有 `PreventUserIdleSystemSleep` + `PreventUserIdleDisplaySleep`。
    - **创建**：仅在 `VirtualDisplayManager.sessionStart` 虚拟屏激活成功时获取（若建屏失败则不获取/回滚）；重复 `session_start` 幂等复用，不重复泄漏 `IOPMAssertionID`。
    - **必释放路径**：
      1. `VirtualDisplayManager.sessionStop`（含 `persistentStandby` 退回待机模式路径与非持久销毁路径）；
      2. `SunshineWatchdog` 30 秒无流超时回调（统一走 `sessionStop(reason: "watchdog_timeout")`）；
      3. `handleSystemTermination`（WindowServer 异常终止虚拟屏回调）；
      4. `VirtualDisplayManager.shutdown()`（响应 `applicationWillTerminate`、`SIGTERM`、`SIGINT`）；
      5. `PowerAssertionManager.deinit` 兜底释放。
  - **作用域 B — 菜单栏空闲防休眠开关（`idleKeepAwake`，可选，默认关闭）**：仅持有 `PreventUserIdleSystemSleep`。
    - 与串流会话断言独立管理，互不误释放；进程优雅退出时一并释放。
  - **IPC 字段映射（严格对齐 `ipc.schema.json`）**：
    - `SessionStartResponse.power_assertion_active`：返回本次会话防休眠断言是否成功处于激活态。
    - `SessionStopResponse.power_assertion_released`：返回本次 `session_stop` 是否实际释放了处于激活态的会话防休眠断言。
    - `StatusResponse.power_assertion_active`：返回当前是否存在任一活跃防休眠断言（会话断言或空闲防休眠开关）。

---

## 3. Ed25519 离线授权与跨端一致性核查

### 3.1 算法与编码跨端等价性

- **Key 格式（对齐 `docs/PROTOCOL.md` §6 & `packages/protocol-schemas/license.schema.json`）**：
  - 单行文本：`SUNDECK1.<payload_b64>.<sig_b64>`
  - 正则约束：`^SUNDECK1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{86}$`
  - **签名输入字节流**：ASCII 字符串 `"SUNDECK1." + payload_b64`（不含第二个 `.` 与 `<sig_b64>`）。
  - **载荷**：紧凑 UTF-8 JSON，严格匹配 `license.schema.json#/$defs/LicensePayload`（`additionalProperties: false`；必填 `license_id`、`tier`、`issued_at`、`expires_at`、`max_mac_hosts`、`max_controllers`；可选 `holder_hash`）。买断制 `expires_at` 为 `null`。

| 维度 | macOS (`Swift CryptoKit`) | Windows (`C++20 + libsodium`) | 一致性核查结论 |
| :--- | :--- | :--- | :--- |
| **依赖协议** | Apple 系统原生框架 | `libsodium`（**ISC** 协议，在 `AGENTS.md` 白名单内） | 100% 合规，无 GPL/LGPL |
| **vcpkg / CMake 集成** | `Package.swift` 已链接 `CryptoKit` | `vcpkg.json` 新增 `"libsodium"`；CMake 使用 `find_package(unofficial-sodium CONFIG REQUIRED)` 链接 `unofficial-sodium::sodium` | 需在 `vcpkg` 与 `CMakeLists.txt` 适配 `unofficial-sodium` |
| **公钥表示** | `Curve25519.Signing.PublicKey(rawRepresentation:)`（32 字节） | `unsigned char pk[crypto_sign_PUBLICKEYBYTES]`（32 字节） | 同为 RFC 8032 原始 32 字节公钥 |
| **验签函数** | `publicKey.isValidSignature(sigData, for: msgData)` | `crypto_sign_verify_detached(sig, msg, msgLen, pk) == 0`（先 `sodium_init()`） | 同为 RFC 8032 Ed25519 detached 验签，64 字节签名完全互通 |
| **URL-safe 无填充 Base64** | 严格自定义 RFC 4648 §5 解码器（拒绝 `+`/`/`/`=`/非法长度/非规范尾位） | `sodium_base642bin(..., sodium_base64_VARIANT_URLSAFE_NO_PADDING, ...)`（`ignore = nullptr`，原生严格校验） | 双端对非法字符、填充符 `=` 与非规范编码行为完全一致 |
| **持久化保护** | `~/Library/Application Support/SunDeck/license.key`（POSIX `0600` + 原子写） | `%LOCALAPPDATA%\SunDeck\license.dat`（DPAPI `CryptProtectData`） | 与现存凭据保护等级一致 |
| **日志脱敏** | `StructuredLogger.redact` 已脱敏 `SUNDECK1.*` | `Redactor.cpp` 已脱敏 `SUNDECK1.*` | 需在 M4 单测中补充回归断言 |

### 3.2 边界用例清单（双端共享测试向量）

双端单测使用**同一组由固定测试种子（非生产私钥）生成的确定性测试向量**，覆盖以下全部场景：
1. **有效买断制 Pro Key**：`tier = "pro"`, `expires_at = null`, `max_mac_hosts = 1`, `max_controllers = null` → 验签通过，状态 `validPro`。
2. **有效限时 Pro Key**：`expires_at = now + 3600` → 验签通过，状态 `validPro`。
3. **有效 Free Key**：`tier = "free"`, `expires_at = null` → 验签通过，状态 `validFree`。
4. **已过期 Key**：`expires_at = 1700000000`（早于当前时间）→ 签名合法但时间校验失败，降级 `expired`（等效 Free）。
5. **载荷篡改（单字节修改）**：将 `payload_b64` 中某字符微调或改写 JSON 字段 → 验签失败，降级 `invalidSignature`。
6. **签名篡改（单字节修改）**：翻转 `sig_b64` 末字节 → 验签失败，降级 `invalidSignature`。
7. **格式/编码错误**：错误前缀（`SUNDECK2.`）、包含填充 `=`、包含标准 Base64 `+`/`/`、签名长度非 86 字符、缺失必填 JSON 字段、包含未知额外字段（违反 `additionalProperties: false`）→ 拒绝，降级 `malformed`。

### 3.3 结合 M2 B2 与 M3 架构的 Free vs Pro 能力落点与离线降级体验

由于 M2 已定型为 **B2（键位引擎在 Mac 端 `CGEventTap`）**、Windows 端仅承担只读焦点监控 + 同步客户端 + UI，Free/Pro 分层（PRD §4.1）在双端的精确落点如下：

| 能力域 | Free | Pro | 权威落点 | 离线/降级体验 |
| :--- | :--- | :--- | :--- | :--- |
| 网络/权限体检 + Sunshine 预设注入 + IOKit 防休眠 | 完整支持 | 完整支持 | Mac 端 | 永不阻断，保障远程可达性 |
| 虚拟屏分辨率策略 | 固定 1080p 1x | 动态自适应 HiDPI（全比例 + 1.25x/1.5x/2x/3x） | Mac `VirtualDisplayManager` | Free 降级固定 1080p，绝不黑屏或报错阻断连接 |
| 键位映射引擎（B2） | 基础模式（直通 / 物理对齐） | 完整 UU 办公习惯模式 + 自定义方案 | Mac `MacInputInterceptor` | 离线/过期自动回退基础模式，不卡键 |
| 剪贴板同步 & 文件直传 | 仅纯文本剪贴板 | 文本 + 图片剪贴板 + 大文件拖拽传输 | Mac `SyncServer`（`Capabilities` + 请求校验）& Win UI | `GET /api/v1/status` 与 `POST /api/v1/pair` 通过 `capabilities` 告知客户端；Win 端离线通过 DPAPI 缓存的 `license.dat` 独立验签展示授权状态 |
| 已配对控制端数量 | 1 台 Mac + 1 台 Win | 1 台 Mac + 无限控制端 | Mac `PairingManager` | 超限时配对返回明确提示并引导解绑旧设备或升级 Pro |

> **待评审决策点**：在本地研发与真机验收阶段，默认应提供清晰的 `LicenseEntitlements` 能力判定模型，并请用户确认 M4 是否立即开启严格 Free 门控，还是默认启用“评估/软门控模式”（单测验证全部严格 Free/Pro 门控分支，运行态默认不锁死已有 M1/M2/M3 功能，或可通过配置项一键切换严格门控）。该决策将在 `docs/MILESTONE_4_PLAN.md` 中明确列出供评审。
