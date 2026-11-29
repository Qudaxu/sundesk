# SunDeck Milestone 3 实现计划：跨设备加密同步、双向剪贴板与文件直传

> **状态**：🚀 方案已确认（正在执行 Phase 1：Mac 同步服务端）  
> **目标里程碑**：Milestone 3（双向文本/图片剪贴板 + 4 GiB 流式文件直传 + 6 位 PIN TLS/Token 安全配对）  
> **技术栈**：`Swift 5.10+ / Network.framework / CryptoKit / AppKit / SwiftUI`（`apps/mac-companion`）+ `C++20 + CMake + vcpkg (Boost.Beast / OpenSSL 3.x) + Win32 / WIC / DPAPI / WebView2`（`apps/win-companion`）  
> **前置调研**：[`MILESTONE_3_RESEARCH.md`](./MILESTONE_3_RESEARCH.md)  
> **关联规范**：[`AGENTS.md`](../AGENTS.md)、[`SunDeck_PRD.md`](./SunDeck_PRD.md)（§2, §5, §6.3, §7 Milestone 3）、[`PROTOCOL.md`](./PROTOCOL.md)（§1, §3, §4, §5, §7）、[`pairing.schema.json`](../packages/protocol-schemas/pairing.schema.json)、[`clipboard.schema.json`](../packages/protocol-schemas/clipboard.schema.json)、[`file-upload.schema.json`](../packages/protocol-schemas/file-upload.schema.json)、[`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json)

---

## 1. 目标、范围边界与 M4 严格隔离

### 1.1 明确包含（Milestone 3）

1. **Mac 端同步服务端（`apps/mac-companion/Core/SyncServer/` & `UI/`）**：
   - 本地 ECDSA P-256 自签名 X.509 v3 证书生成、`cert_sha256`（DER 字节流 SHA-256，64 位小写 Hex）导出与零弹窗内存身份加载；
   - 双栈 `[::]:48100`（独立于 Sunshine `47984–48010` 端口段，支持自定义端口与 `EADDRINUSE` 告警切备选端口）TLS 1.2+ HTTP/1.1 + RFC 6455 WebSocket 服务端；
   - 6 位 CSPRNG PIN 配对（`SecRandomCopyBytes`，TTL 300 秒、一次性作废、连续 5 次失败锁 60 秒返回 `429 AUTH_RATE_LIMITED`）、`sundeck://pair?...` 配对串与二维码展示、Bearer Token（256-bit CSPRNG，服务端仅持久化 `SHA-256` 哈希）鉴权与撤销（`DELETE /api/v1/pair`）；
   - `NSPasteboard` 300ms 轮询 + 三层防死循环双向剪贴板（纯文本 `<= 1 MiB` 经 WSS 直推；PNG/JPEG 图片 `<= 10 MiB` 统一先经 `POST /api/v1/blobs` 暂存，再推送 `file_url` 引用并回传 `clipboard_ack`），自动跳过密码管理器敏感剪贴板标记；
   - `POST /api/v1/files/upload` 流式 Multipart 校验落盘至 `~/Downloads/SunDeckInbox/`（`O(1)` 内存 64 KiB 分块写入 `.tmp`、URL Percent-Decoded UTF-8 文件名路径穿越清洗、4 GiB 默认上限、可用磁盘空间预检 `507`、增量 SHA-256 校验 `422`、同名 `stem (n).ext` 自动编号不覆盖 + POSIX `rename(2)` 原子提交 + 可选系统通知/Finder 高亮）；
   - 菜单栏配对/同步开关/最近收件列表 UI 与独立配对二维码弹窗 `PairingWindow`。
2. **Windows 端同步客户端（`apps/win-companion/src/sync/` & `src/clipboard/` & `src/ui/` & `frontend/`）**：
   - **架构减负清理**：Phase 2 开头彻底移除无用的 `WH_KEYBOARD_LL` / `SendInput` 本地键盘钩子与 `src/keymap/` 键位状态机，保留纯只读 `FocusMonitor`、`AsyncLogger`、`Redactor`、托盘与 WebView2 底座，消除双脑割裂并降低商业分发杀软/EDR 误报；
   - 分层纯 C++20 核心库 `sundeck_sync_core`（不依赖 `<windows.h>` GUI，全量 Catch2 v3 单测）：配对 URI 解析、JSON 协议编解码（对齐 Schema）、SHA-256、证书指纹比对状态机、Multipart 流式构建、指数退避重连、剪贴板防死循环状态机与 `Redactor` 日志脱敏；
   - 平台实现层：`OpenSSL 3.x` TLS 1.2+ 严格 `cert_sha256` Certificate Pinning（一键配对串握手即校验 `fp`；手动 IP+PIN 首次静默 TOFU 捕获后严格 Pinning）、DPAPI（`CryptProtectData`）加密持久化 Token / `server_id` / `cert_sha256` / `host` / `port`；
   - `Boost.Beast` 异步 WSS 双向剪贴板与 HTTPS 客户端、独立工作线程避免阻塞 UI；
   - `AddClipboardFormatListener`（`WM_CLIPBOARDUPDATE`）+ WIC（`windowscodecs.lib`）PNG/JPEG ↔ `CF_DIB`/`CF_DIBV5` 编解码 + 隐私标记跳过 + 三层防死循环写回；
   - 三合一合规文件直传入口：WebView2 设置页拖放（`postMessageWithAdditionalObjects` → `ICoreWebView2File::get_Path`）、原生 Win32 顶层无焦点悬浮拖放胶囊窗（`DropPillWindow`）、以及托盘 `IFileOpenDialog` / 默认关闭的可选全局快捷键 `Ctrl+Alt+U`（`RegisterHotKey` + COM `IShellWindows`）；
   - React 设置页扩展：配对连接管理、双向剪贴板状态与开关、文件拖放上传与进度队列、`Ctrl+Alt+U` 快捷键开关与自定义（去除本地键位管理 UI）。
3. **双端自动化测试门禁**：
   - Mac 端：`Swift XCTest`（单元 + 真 TLS/WSS/Upload 回环集成测试）；
   - Win 端：`Catch2 v3`（保留 `RedactorTests` + 新增 M3 全部协议、Pinning、防死循环、Multipart、重连退避单测）。

### 1.2 明确不包含（严格留待 Milestone 4）

- **IOKit 防休眠断言**：`apps/mac-companion/Core/Power/` 保持 `.gitkeep`。
- **Sunshine 配置注入与四步 Onboarding 向导**：`apps/mac-companion/Core/Sunshine/` 保持 `.gitkeep`。
- **Ed25519 离线授权验签与下发**：`apps/mac-companion/Core/License/` 与 `apps/win-companion/src/license/` 保持 `.gitkeep`；`apps/win-companion/vcpkg.json` 暂不引入 `libsodium`；M3 阶段 `PairResponse` 与 `ServerStatusResponse` 中 `license_key` 固定返回 `null`、`license_tier` 固定返回 `"free"`，仅在服务端预留只读注入闭包供 M4 挂载。

---

## 2. 总体架构与关键交互时序

### 2.1 跨端架构拓扑图

```mermaid
flowchart LR
    subgraph Win["Windows 主控端 (apps/win-companion)"]
        UI["WebView2 设置页 / 托盘\n(postMessageWithAdditionalObjects)"]
        PILL["DropPillWindow\n(WS_EX_NOACTIVATE 悬浮拖放)"]
        HK["RegisterHotKey Ctrl+Alt+U (默认关闭)\n+ ExplorerSelection (IShellWindows)"]
        CLIP_W["ClipboardService\n(WM_CLIPBOARDUPDATE + WIC + AntiLoop)"]
        SYNC_W["SyncClientService\n(Boost.Beast + OpenSSL Pinning/TOFU + DPAPI)"]
        UI --> SYNC_W
        PILL --> SYNC_W
        HK --> SYNC_W
        CLIP_W <--> SYNC_W
    end

    NET["TLS 1.2+ (ECDSA P-256 + cert_sha256 Pinning)\nTailscale 100.x / 公网 IPv6 [::]:48100 / LAN"]

    subgraph Mac["macOS 被控端 (apps/mac-companion)"]
        SYNC_M["SyncServer\n(NWListener 双栈 + HTTP/1.1 + RFC6455 WSS)"]
        TLS_M["TLSIdentityManager\n(CryptoKit P-256 + 内存 PKCS#12)"]
        PAIR_M["PairingManager\n(6-digit PIN + SHA256 Token Store)"]
        CLIP_M["ClipboardMonitor\n(NSPasteboard 300ms + AntiLoop)"]
        BLOB_M["BlobStore (<=10MiB, TTL 300s)"]
        FILE_M["FileUploadReceiver\n(64KiB 流式 -> SHA-256 -> rename(2))"]
        INBOX["~/Downloads/SunDeckInbox/"]
        MUI["MenuBarExtra + PairingWindow"]
        TLS_M --> SYNC_M
        PAIR_M <--> SYNC_M
        CLIP_M <--> SYNC_M
        BLOB_M <--> SYNC_M
        FILE_M <--> SYNC_M
        FILE_M --> INBOX
        SYNC_M --> MUI
    end

    SYNC_W <== "HTTPS / WSS" ==> NET
    NET <== "HTTPS / WSS" ==> SYNC_M
```

### 2.2 核心交互时序

#### (1) 安全配对、Certificate Pinning 与凭据持久化

```mermaid
sequenceDiagram
    participant MacUI as Mac 菜单栏 / PairingWindow
    participant MacSrv as Mac SyncServer (:48100)
    participant WinUI as Win 设置页
    participant WinSync as Win SyncClientService

    MacUI->>MacSrv: 开启/刷新配对 (SecRandomCopyBytes 6位 PIN, TTL 300s)
    MacSrv-->>MacUI: sundeck://pair?host=<ip>&port=48100&pin=<6位>&fp=<cert_sha256>

    alt 方式 A：粘贴配对串（预校验指纹）
        WinUI->>WinSync: PairWithUri(uri)
        WinSync->>MacSrv: TLS 握手 -> 提取叶证书 DER SHA-256
        alt 握手证书 SHA-256 != fp
            WinSync-->>WinUI: 立即中止！报 AUTH_TLS_FINGERPRINT_MISMATCH
        end
    else 方式 B：手动输入 IP + 6 位 PIN（静默 TOFU）
        WinUI->>WinSync: PairManual(host, port, pin)
        WinSync->>MacSrv: TLS 握手 -> 静默捕获叶证书 SHA-256
    end

    WinSync->>MacSrv: POST /api/v1/pair {pin, client_id, client_name, client_os:"windows", client_version}
    alt PIN 正确且未过期/未超限
        MacSrv->>MacSrv: 作废 PIN，生成 256-bit Token，持久化 SHA-256(Token)
        MacSrv-->>WinSync: 200 OK {token, server_id, cert_sha256, license_key:null, capabilities}
        WinSync->>WinSync: DPAPI CryptProtectData 落盘凭证 + cert_sha256
        WinSync->>MacSrv: 建立 wss://<host>:48100/api/v1/ws (严格校验 cert_sha256 + Bearer Token)
    else PIN 错误 / 过期 / >=5次失败
        MacSrv-->>WinSync: 401/410/429 ErrorResponse (5次失败锁60秒)
    end
```

#### (2) 双向剪贴板三层防死循环 + 4 GiB 流式文件直传

```mermaid
sequenceDiagram
    participant WinClip as Win ClipboardService
    participant WinSync as Win SyncClientService
    participant MacSrv as Mac SyncServer
    participant MacClip as Mac ClipboardMonitor
    participant MacDisk as FileUploadReceiver

    Note over WinClip,MacClip: 场景 A：Windows 截图 (CF_DIB/PNG) -> Mac 粘贴
    WinClip->>WinClip: WM_CLIPBOARDUPDATE -> 校验 seqNum != lastWrittenSeqNum & 无隐私标记
    WinClip->>WinClip: WIC 编码 PNG + 计算 sha256 != lastReceivedHash
    WinClip->>WinSync: EnqueueImage(pngBytes, sha256)
    WinSync->>MacSrv: POST /api/v1/blobs (Bearer + X-Content-SHA256)
    MacSrv-->>WinSync: 201 Created {file_url: "/api/v1/blobs/{sha256}"}
    WinSync->>MacSrv: WSS clipboard_sync {mime:"image/png", sha256, file_url, origin_device_id}
    MacSrv->>MacClip: 本地应用图片（广播排除 origin_device_id）
    MacClip->>MacClip: 写锁 + lastReceivedHash = sha256 -> NSPasteboard.setData -> 记录 lastWrittenChangeCount
    MacClip-->>MacSrv: WSS clipboard_ack {status:"applied"}
    Note over MacClip: 300ms 轮询看到 changeCount == lastWrittenChangeCount -> 跳过！零回声死循环

    Note over WinSync,MacDisk: 场景 B：50MB 文件直传 (O(1) 内存流式落盘)
    WinSync->>WinSync: Pass 1: 64 KiB 分块流式计算文件 SHA-256 & 总字节数
    WinSync->>MacSrv: POST /api/v1/files/upload (X-File-Name URL-UTF8, X-File-SHA256, X-File-Size)
    MacSrv->>MacDisk: 清洗文件名 + 磁盘空间预检 -> 创建 .sundeck-upload-<uuid>.tmp
    loop Pass 2: 64 KiB 流式分块传输
        WinSync->>MacSrv: multipart/form-data body chunk
        MacSrv->>MacDisk: 边写 .tmp 边增量更新 SHA-256 (O(1) 内存)
    end
    MacDisk->>MacDisk: 校验 SHA-256 == X-File-SHA256 -> 消解重名 -> atomic rename(2) 至 SunDeckInbox/
    MacSrv-->>WinSync: 201 Created {saved_name, saved_path, size_bytes, sha256}
```

### 2.3 架构边界与冲突规避关键决策

1. **端口绑定与 Sunshine 隔离（`MILESTONE_3_RESEARCH.md` §3）**：
   - 默认监听端口迁移至 Sunshine 默认 `47984–48010` 端口段之外的 **`TCP [::]:48100`**，彻底消除同端口号混叠与自定义基端口漂移冲突。
   - `SyncServerConfig` 仍支持自定义端口；若遇到 `EADDRINUSE`，Mac UI 给出清晰端口冲突告警并提供切换备用端口能力（如 `48101`），配对串 `sundeck://pair?...&port=<port>` 动态生成实际端口。
   - **不注册 `_nvstream._tcp` mDNS**，彻底避免干扰 Sunshine/Moonlight 局域网发现。
2. **彻底移除 Windows 本地键盘钩子与本地键位模块（替代原“默认关闭”方案）**：
   - M2 已将主力键位改写定型在 Mac 端 `CGEventTap`（方案 B2），Windows 端开启 Moonlight 原生“捕获系统快捷键”。
   - 在 M3 Phase 2 开头直接彻底删除 `apps/win-companion` 中无用的 `WH_KEYBOARD_LL` / `SendInput` 与 `src/keymap/` 本地键位模块，消除双脑割裂并大幅降低商业分发时杀软/EDR 误报风险；仅保留纯只读 `FocusMonitor`（供 M3 判断 `Moonlight.exe` 前台焦点）、`AsyncLogger`、`Redactor`、托盘与 WebView2 底座。
   - M3 文件快传全局快捷键 **`Ctrl + Alt + U`**（通过 Win32 `RegisterHotKey` 注册 + Explorer `IShellWindows` 选定文件读取）保留实现，但**默认关闭**（避免首次安装全局抢占用户 IDE 或海外 `AltGr` 快捷键），在设置页提供一键开启与自定义。
3. **macOS 无弹窗自签名 TLS 加载（已通过本机 Xcode SDK `SecImportExport.h` 验证）**：
   - 使用 Apple `CryptoKit` (`P256.Signing.PrivateKey`) 在内存生成自签名 X.509 v3 DER 证书 + PKCS#12 容器，首次启动持久化至 `~/Library/Application Support/SunDeck/tls/`（目录 `0700`，文件 `0600`），并计算 DER 字节流 SHA-256 作为 `cert_sha256`。
   - 加载 `sec_identity_t` 时，在 **macOS 15+ 使用 `SecPKCS12Import` + `kSecImportToMemoryOnly: true`**（本机 SDK 已核实可用），完全不写入登录 Keychain、零系统弹窗、零污染 XCTest 环境；在 macOS 13–14 回退使用应用私有文件 Keychain（`kSecImportExportKeychain`）。
4. **macOS 同端口 TLS HTTP/1.1 + WebSocket + 4 GiB 流式上传设计**：
   - 基于 `Network.framework` (`NWListener` + `NWProtocolTLS.Options`) 仅绑定单个 TLS TCP 监听端口，由自研轻量增量状态机 `HTTPWebSocketCodec` 处理连接：
     - 解析 HTTP/1.1 请求行与头部 → 先校验 `Authorization: Bearer <token>`（`GET /api/v1/ws` 升级前鉴权，失败直接返回规范 JSON `401 AUTH_TOKEN_MISSING/INVALID/REVOKED`）；
     - 若为 `Upgrade: websocket`，完成 RFC 6455 `Sec-WebSocket-Accept` 握手并切换为长连接帧驱动（支持分片、RFC 6455 Ping 25s / Pong 超时 60s、JSON `ping`/`pong` 兼容）；
     - 若为 `POST /api/v1/files/upload`，在读完 Multipart 头部 boundary 后进入**纯流式分块状态机**，每次收到 `NWConnection` 数据块即查找 boundary 并直接追加写入 `.tmp` 与更新 `CC_SHA256`（`O(1)` 内存，支持 4 GiB 大文件）。
5. **Windows 图片剪贴板编解码与 `OpenClipboard` 韧性**：
   - 优先读取剪贴板注册格式 `"PNG"`；若仅存在 `CF_DIBV5` / `CF_DIB`，使用 Windows 原生 **WIC (`windowscodecs.lib`)** 编码为 `image/png`；写回 Windows 剪贴板时同时写入 `"PNG"` 与 WIC 解码的 `CF_DIB`，保证微信/Photoshop/画图/浏览器均可直接 `Ctrl+V` 粘贴截图。
   - `OpenClipboard` 遇其它进程短暂占用时执行最多 5 次 × 15ms 退避重试，避免偶发漏同步。
6. **日志脱敏硬约束（[`AGENTS.md`](../AGENTS.md) 铁律 #3）**：
   - 两端在 `StructuredLogger.swift` 与 `Redactor.cpp` 统一拦截并替换为 `[REDACTED]`：
     - `Authorization: Bearer ...` 与裸 `token` JSON 字段 / 64 位凭证；
     - `pin=...` / `"pin": "..."`；
     - `fp=...` 配对指纹（可选保留前缀后脱敏或按需脱敏，密钥/Token/PIN 强制全量脱敏）；
     - 剪贴板正文 `payload_utf8` 严禁写入日志（日志仅记录 `mime`、`size_bytes`、截断前缀或 SHA-256 摘要及操作结果）。

---

## 3. 两端依赖与许可证白名单审计表（强制门禁）

严格遵循 [`AGENTS.md`](../AGENTS.md) 允许列表：**`MIT`、`Apache-2.0`、`BSD-2-Clause`、`BSD-3-Clause`、`ISC`、`Zlib`、`BSL-1.0`**；严禁引入 `GPL` / `AGPL` / 静态链接 `LGPL`。

| 端 | 依赖名称 | 获取方式 | 用途 | 许可证 | 白名单合规 | 作用范围 |
| :--- | :--- | :--- | :--- | :---: | :---: | :--- |
| **macOS** | 无任何第三方库 | Apple OS SDK 系统框架 | `Network` (TLS/WSS/HTTP), `CryptoKit` (P-256/SHA-256), `Security` (PKCS#12/CSPRNG), `CommonCrypto` (流式 SHA-256), `CoreImage` (二维码生成), `UserNotifications` (收件通知), `AppKit`/`SwiftUI` | 系统框架 | ✅ | `apps/mac-companion` |
| **Win (既有)** | `nlohmann-json` | `vcpkg.json` | JSON 编解码与 Schema 字段校验 | `MIT` | ✅ | Core + App + Tests |
| **Win (既有)** | `spdlog`（含 `fmt`） | `vcpkg.json` | 异步非阻塞轮转文件日志 | `MIT` | ✅ | App |
| **Win (既有)** | `webview2` | `vcpkg.json` | Edge WebView2 (`ICoreWebView2File` 拖放) | `BSD-3-Clause` | ✅ | App (Windows) |
| **Win (既有)** | `wil` | `vcpkg.json` | COM 智能指针 | `MIT` | ✅ | App (Windows) |
| **Win (既有)** | `catch2` (v3) | `vcpkg.json` | 单元测试框架 | `BSL-1.0` | ✅ | Tests |
| **Win (M3 新增)** | `boost-beast`（及传递依赖 `boost-asio`、`boost-system` 等） | `vcpkg.json` | 异步 HTTPS / WSS 客户端与 Multipart 流式传输 | `BSL-1.0` | ✅ | App (Windows) |
| **Win (M3 新增)** | `openssl` (vcpkg OpenSSL 3.x) | `vcpkg.json` | TLS 1.2+、证书 SHA-256 Pinning (`X509_digest`)、SHA-256 流式摘要 | `Apache-2.0` | ✅ | Core + App + Tests |
| **Win (OS 库)** | `ws2_32`, `crypt32`, `windowscodecs`, `bcrypt`, `oleaut32` | Windows SDK 系统库 | Winsock2、DPAPI 加密持久化、WIC 图片编解码、CSPRNG、Explorer COM | Windows OS SDK | ✅ | App (Windows) |
| **Win (前端)** | `react`, `react-dom`, `vite`, `@vitejs/plugin-react`, `tailwindcss` v4, `@tailwindcss/vite`, `typescript`, `lucide-react` | `frontend/package.json`（M3 **0 新增**） | 设置页 UI 扩展 | `MIT` / `Apache-2.0` / `ISC` | ✅ | `frontend/` |
| **Win (延期 M4)** | `libsodium` | **不在 M3 `vcpkg.json` 引入** | M4 Ed25519 离线 License 验签 | `ISC` | ✅（留待 M4） | M4 |

---

## 4. 分步实现路线与模块文件清单

### Phase 1：Mac 端同步服务端与剪贴板/文件落盘引擎（`apps/mac-companion`）

- `[MODIFY]` `apps/mac-companion/Package.swift`
  - 从 `SunDeckCore` 的 `exclude` 列表中移除 `"SyncServer"`（保留 `"Power"`, `"Sunshine"`, `"License"` 隔离 M4）。
  - `linkerSettings` 补充链接系统框架：`Network`、`CryptoKit`、`CoreImage`、`UserNotifications`。
- `[MODIFY]` `apps/mac-companion/Core/Logging/StructuredLogger.swift`
  - 补强 `redact(_:)` 与 `sensitiveKeySubstrings`：覆盖 JSON `"token":"..."`、`fp=<hex>` 脱敏，并保留对 `clipboard` / `payload_utf8` / `pin` / `bearer` 的全量遮蔽。
- `[NEW]` `apps/mac-companion/Core/SyncServer/SyncModels.swift`
  - 严格对齐 `pairing.schema.json`、`clipboard.schema.json`、`file-upload.schema.json`、`common-error.schema.json` 的 `Codable` 模型、错误码映射到 HTTP 状态码、`SyncServerConfig` 与可观测状态快照 `SyncServerSnapshot`。
- `[NEW]` `apps/mac-companion/Core/SyncServer/TLSIdentityManager.swift`
  - 使用 `CryptoKit.P256.Signing.PrivateKey` 生成 10 年期自签名 X.509 v3 DER 证书（CN=`SunDeck Mac Companion`，含 SAN/KeyUsage/BasicConstraints）并封装为 PKCS#12 持久化到 `~/Library/Application Support/SunDeck/tls/`（权限 `0700`/`0600`）；计算叶证书 DER `cert_sha256`；在 macOS 15+ 走 `kSecImportToMemoryOnly: true` 无弹窗加载 `sec_identity_t`（macOS 13–14 走私有文件 Keychain 回退）。
- `[NEW]` `apps/mac-companion/Core/SyncServer/NetworkAddressDiscovery.swift`
  - 遍历 `getifaddrs()` 过滤无效地址（`fe80::/10` 链路本地、`127.0.0.1`、`::1`），按 `Tailscale IPv4 > 公网单播 IPv6 > Tailscale IPv6 > LAN IPv4` 排序输出候选连接地址列表。
- `[NEW]` `apps/mac-companion/Core/SyncServer/PairingManager.swift`
  - CSPRNG 6 位 PIN 管理（TTL 300s、一次性消费、按来源 IP + 当前 PIN 计数连续 5 次失败锁定 60s 返回 `429 AUTH_RATE_LIMITED`）；
  - 生成/校验 256-bit Bearer Token，**仅持久化 `SHA-256(token)` 与设备元数据**至 `~/Library/Application Support/SunDeck/paired_clients.json`（原子写入，`0600`）；
  - 支持 `DELETE /api/v1/pair` 撤销与按 `client_id` 撤销并立即回调断开对应 WebSocket 会话。
- `[NEW]` `apps/mac-companion/Core/SyncServer/BlobStore.swift`
  - 内存/临时目录双支持的图片 Blob 暂存库（默认 TTL 300s、单张 `<= 10485760` 字节、只允许 `image/png` / `image/jpeg`、校验 `X-Content-SHA256`、`GET /api/v1/blobs/{sha256}` 命中返回、过期自动清理、缺失返回 `404 CLIPBOARD_BLOB_NOT_FOUND`）。
- `[NEW]` `apps/mac-companion/Core/SyncServer/FileUploadReceiver.swift`
  - 流式 Multipart 解析写入状态机 + 落盘控制器：校验 `X-File-Name`（UTF-8 Percent-Decode + 拒绝 `/`, `\`, `..`, NUL、控制字符）与 `X-File-SHA256`；`FileManager.attributesOfFileSystem` 预检剩余空间（不足返回 `507 FILE_INSUFFICIENT_SPACE`）；4 GiB 上限超限立刻清理 `.tmp` 并返回 `413 FILE_TOO_LARGE`；边写 `.sundeck-upload-<uuid>.tmp` 边增量更新 `CC_SHA256`；结束校验哈希不一致删除 `.tmp` 返回 `422 FILE_HASH_MISMATCH`；目标目录 `~/Downloads/SunDeckInbox/` 下按 `stem (1).ext` 规则消解重名并以 POSIX `rename(2)` 原子提交，返回 `201 Created`。
- `[NEW]` `apps/mac-companion/Core/SyncServer/ClipboardMonitor.swift`
  - `NSPasteboard.general` 300ms 轮询器 + 写回控制器（支持传入自定义 pasteboard 抽象以供 XCTest 确定性测试）：
    - 忽略 `org.nspasteboard.ConcealedType` / `TransientType` / `AutoGeneratedType`；
    - 规范化 `\r\n` → `\n` 后计算 `SHA-256`；
    - 图片读取（PNG 直读或 TIFF → PNG 转换，超过 10 MiB 告警忽略）；
    - 三层防死循环：`lastReceivedHash` + `isApplyingRemoteClipboard` 写锁 + `lastWrittenChangeCount` 抑制。
- `[NEW]` `apps/mac-companion/Core/SyncServer/HTTPWebSocketCodec.swift`
  - 增量 HTTP/1.1 请求头解析、Chunked / Content-Length 解码、RFC 6455 WebSocket 握手应答与帧编码/掩码解码器（纯值类型可独立单测）。
- `[NEW]` `apps/mac-companion/Core/SyncServer/SyncServer.swift`
  - 封装 `NWListener` 双栈 `[::]:<port>`（TLS 1.2+），路由 `/api/v1/pair`、`GET /api/v1/status`、`POST /api/v1/blobs`、`GET /api/v1/blobs/{sha256}`、`POST /api/v1/files/upload`、`GET /api/v1/ws`；管理在线 WS 客户端表（25s Ping / 60s Pong 超时、广播排除 `origin_device_id`、`clipboard_ack` 回传）；处理 `EADDRINUSE` 端口占用告警与重绑。
- `[NEW]` `apps/mac-companion/UI/PairingWindow.swift`
  - SwiftUI + `CoreImage` (`CIQRCodeGenerator`) 配对弹窗：展示当前 6 位 PIN 倒计时、候选 IP 切换（Tailscale / 公网 IPv6 / LAN）、`sundeck://pair?...` 一键复制按钮、二维码、证书指纹及已配对设备撤销列表。
- `[MODIFY]` `apps/mac-companion/UI/SunDeckApp.swift`
  - 启动并持有 `SyncServer`，在菜单栏新增：同步服务端口状态与冲突提示、“配对新设备 (PIN)...”、“双向剪贴板同步”开关、“打开收件箱 (SunDeckInbox)”及最近 5 条收件快捷项、优雅关闭清理。
- `[NEW]` `apps/mac-companion/Tests/SunDeckCoreTests/`
  - `TLSIdentityManagerTests.swift`：P-256 证书生成、持久复用、DER `cert_sha256` 格式与内存身份加载测试；
  - `PairingManagerTests.swift`：PIN TTL 过期、一次性作废、5 次失败触发 `429` 冷却 60s、Token SHA-256 持久化与撤销测试；
  - `BlobStoreTests.swift`：MIME 限制、10 MiB 上限、SHA-256 校验、404 过期清理测试；
  - `FileUploadReceiverTests.swift`：中文 UTF-8 Percent-Encoded 文件名、路径穿越拦截、SHA-256 不匹配清理 `.tmp`、重名自动递增 `stem (1).ext`、流式分块落盘测试；
  - `ClipboardAntiLoopTests.swift`：`\r\n`→`\n` 规范化哈希、写锁 + `changeCount` 抑制（模拟图片重编码后哈希漂移仍不回传）、密码管理器 ConcealedType 跳过测试；
  - `SyncServerIntegrationTests.swift`：真实 `NWListener` 回环 TLS + PIN 配对 + Bearer Token WSS 双向文本/Blob 图片传输 + HTTP Multipart 上传全流程集成测试。

---

### Phase 2：Windows 端架构清理 + 纯 C++20 同步协议核心与 Catch2 单测（`apps/win-companion`）

- **Step 2.0 清理 Windows 本地键盘钩子与键位模块**：
  - `[DELETE]` `apps/win-companion/src/hook/KeyboardHookService.hpp` / `.cpp`
  - `[DELETE]` `apps/win-companion/src/hook/KeyInjector.hpp` / `.cpp`
  - `[DELETE]` `apps/win-companion/src/keymap/VirtualKeys.hpp`、`KeymapConfig.hpp` / `.cpp`、`KeymapEngine.hpp` / `.cpp`
  - `[DELETE]` `apps/win-companion/tests/KeymapConfigTests.cpp`、`tests/KeymapEngineTests.cpp`
  - **严格保留**：`src/hook/FocusMonitor.hpp` / `.cpp`（纯只读 `EVENT_SYSTEM_FOREGROUND` + `QueryFullProcessImageNameW` 检测 `Moonlight.exe` 焦点）、`src/logging/AsyncLogger.*`、`src/logging/Redactor.*`、`tests/RedactorTests.cpp`、托盘与 WebView2 底座。
- `[MODIFY]` `apps/win-companion/vcpkg.json`
  - 在 `dependencies` 中新增 `"boost-beast"`（`BSL-1.0`）与 `"openssl"`（`Apache-2.0`），严守不引入 `libsodium`（留待 M4）。
- `[MODIFY]` `apps/win-companion/CMakeLists.txt`
  - 移除 `sundeck_keymap_core` 及已删除的键位文件；
  - 新增纯 C++20 静态库 **`sundeck_sync_core`**（不依赖 `<windows.h>` GUI，仅链接 `nlohmann_json` 与 `OpenSSL::Crypto`），容纳 `Redactor` 与下列同步核心模块；
  - 将 `sundeck_win_tests` 链接至 `SunDeck::SyncCore` + `Catch2::Catch2WithMain`；
  - 将 `SunDeckWinCompanion` 链接至 `SunDeck::SyncCore`、`Boost::beast`、`OpenSSL::SSL`、`OpenSSL::Crypto`、`ws2_32`、`crypt32`、`windowscodecs`、`bcrypt`、`oleaut32`。
- `[MODIFY]` `apps/win-companion/src/logging/Redactor.cpp`
  - 扩展脱敏规则：覆盖 JSON `"token": "..."`、`fp=<64hex>`、`payload_utf8` 字段，确保不泄漏 Token、PIN 与剪贴板敏感正文。
- `[NEW]` `apps/win-companion/src/sync/PairingUri.hpp` / `.cpp`
  - 解析与校验 `sundeck://pair?host=...&port=...&pin=...&fp=...`（完整支持方括号 IPv6 字面量如 `[240e::1]`、6 位数字 PIN、64 位小写 Hex 指纹、端口范围 `1..65535`）以及手动输入的 `host[:port]` 规范化（含 RFC 3986 HTTP `Host` 头构造）。
- `[NEW]` `apps/win-companion/src/sync/ProtocolMessages.hpp` / `.cpp`
  - `PairRequest` / `PairResponse` / `ServerStatusResponse` / `ClipboardSync`（文本 & 图片 Blob 引用）/ `ClipboardAck` / `PingPong` / `BlobUploadResponse` / `FileUploadResponse` / `ErrorResponse` 强类型结构体与严格 JSON 编解码校验。
- `[NEW]` `apps/win-companion/src/sync/Sha256.hpp` / `.cpp`
  - 基于 OpenSSL `EVP_MD_CTX` 的纯增量流式 SHA-256 工具类（输出 64 位小写 Hex）及文本 `\r\n` → `\n` 规范化哈希函数。
- `[NEW]` `apps/win-companion/src/sync/CertPinning.hpp` / `.cpp`
  - 确定性 Certificate Pinning / TOFU 状态机：校验 `64位小写Hex` 指纹、配对串预检 `expectedFp`、手动配对 TOFU 首次绑定、配对后严格比对，不匹配返回 `AUTH_TLS_FINGERPRINT_MISMATCH`。
- `[NEW]` `apps/win-companion/src/sync/MultipartBuilder.hpp` / `.cpp`
  - 流式 `multipart/form-data` 头部/尾部构造器 + `X-File-Name` UTF-8 URL Percent-Encoder + 流式分块状态机（`O(1)` 内存支持 4 GiB 文件）。
- `[NEW]` `apps/win-companion/src/sync/ReconnectBackoff.hpp` / `.cpp`
  - 指数退避计算器（`1s → 2s → 4s → ... → 上限 30s` + 确定性抖动注入接口）。
- `[NEW]` `apps/win-companion/src/clipboard/ClipboardAntiLoop.hpp` / `.cpp`
  - 平台无关的三层防死循环核心状态机：`BeginRemoteApply` / `EndRemoteApply(seqNum)`、`ShouldIgnoreLocalEvent(seqNum)`、`ShouldSuppressByHash(normalizedSha256)`，全面覆盖图片重编码哈希漂移与乱序事件边界。
- `[NEW]` `apps/win-companion/tests/`
  - `PairingUriTests.cpp`（IPv4/Tailscale/方括号 IPv6/非法 PIN/非法 fp）
  - `ProtocolMessagesTests.cpp`（全部 Schema 消息类型往返与非法字段拒绝）
  - `CertPinningTests.cpp`（配对串 Pinning 命中/拦截、手动 TOFU 捕获与后续篡改拒绝）
  - `ClipboardAntiLoopTests.cpp`（`\r\n`→`\n` 哈希去重、写锁中拦截、序列号拦截图片重编码漂移）
  - `MultipartBuilderTests.cpp`（中文/空格 UTF-8 Percent-Encoding、Multipart 边界与流式大小计算）
  - `ReconnectBackoffTests.cpp`（1s→30s 上限退避序列与重置）
  - `[MODIFY]` `RedactorTests.cpp`（补充 `token` JSON、`fp=`、`payload_utf8` 脱敏用例）

---

### Phase 3：Windows 端 TLS/WSS、DPAPI、WIC 剪贴板与 UI 集成（`apps/win-companion`）

- `[NEW]` `apps/win-companion/src/sync/CredentialStore.hpp` / `.cpp`
  - 使用 Windows DPAPI（`CryptProtectData` / `CryptUnprotectData`）加密存储 `token`、`server_id`、`server_name`、`host`、`port`、`cert_sha256`、`client_id`（首次生成持久化 UUID v4）至 `%LOCALAPPDATA%\SunDeck\sync_credentials.dat`（临时文件 + 原子替换）。
- `[NEW]` `apps/win-companion/src/sync/TlsContext.hpp` / `.cpp`
  - 配置 `OpenSSL 3.x` 客户端上下文（强制 `TLS 1.2+`），在验证回调中获取对端叶证书并调用 `X509_digest(..., EVP_sha256(), ...)` 交由 `CertPinning` 判决，不匹配立即中断 TLS 握手并上报 `AUTH_TLS_FINGERPRINT_MISMATCH`。
- `[NEW]` `apps/win-companion/src/sync/SyncHttpClient.hpp` / `.cpp`
  - 基于 `Boost.Beast` + `TlsContext` 实现 HTTPS 短连接请求：`POST /api/v1/pair`、`DELETE /api/v1/pair`、`GET /api/v1/status`、`POST /api/v1/blobs`、`GET /api/v1/blobs/{sha256}`、以及 `POST /api/v1/files/upload`（64 KiB 分块流式读取本地大文件写入 Beast `http::buffer_body` 同步/异步流，实时回调上传字节进度）。
- `[NEW]` `apps/win-companion/src/sync/SyncClientService.hpp` / `.cpp`
  - 独立后台 `std::thread` 运行 `boost::asio::io_context`：维护 `wss://<host>:48100/api/v1/ws` 长连接（携带 `Authorization: Bearer <token>` + `X-Client-Id`、心跳监控、指数退避重连、被 `401 AUTH_TOKEN_REVOKED` 时自动清除无效凭证停止重试并通知 UI）、剪贴板出入站队列、以及独立文件上传工作队列（避免大文件传输阻塞剪贴板 WebSocket 帧）。
- `[NEW]` `apps/win-companion/src/clipboard/ImageCodecWic.hpp` / `.cpp`
  - 基于原生 COM WIC（`IWICImagingFactory`）实现 `CF_DIB` / `CF_DIBV5` ↔ `image/png`（及 JPEG 解码支持），零第三方图片库依赖。
- `[NEW]` `apps/win-companion/src/clipboard/ClipboardService.hpp` / `.cpp`
  - 在隐藏主窗口注册 `AddClipboardFormatListener(hwnd)`，处理 `WM_CLIPBOARDUPDATE`：
    - 检测 `ExcludeClipboardContentFromMonitorProcessing` / `CanIncludeInClipboardHistory` 跳过密码管理器敏感项；
    - 带 5×15ms 短退避重试 `OpenClipboard`；
    - 优先读取 `CF_UNICODETEXT`（转 UTF-8、限 `1 MiB`）或注册格式 `"PNG"` / `CF_DIBV5` / `CF_DIB`（WIC 编码 PNG、限 `10 MiB`）；
    - 写回剪贴板时严格执行 `ClipboardAntiLoop` 写锁 + `GetClipboardSequenceNumber()` 记录，图片同时写入 `"PNG"` 与 `CF_DIB`。
- `[NEW]` `apps/win-companion/src/ui/DropPillWindow.hpp` / `.cpp`
  - 原生 Win32 悬浮拖放胶囊窗（`WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_ACCEPTFILES`、`DragAcceptFiles`），接收 `WM_DROPFILES` 后异步提交至 `SyncClientService` 文件队列，并在自身窗口自绘上传进度或状态反馈，全程不抢占 `Moonlight.exe` 焦点。
- `[NEW]` `apps/win-companion/src/ui/ExplorerSelection.hpp` / `.cpp`
  - 通过 `IShellWindows` 读取前台 Windows 资源管理器选中文件列表；若当前非 Explorer 窗口或未选中常规文件，回退弹出原生 `IFileOpenDialog`（多选）。
- `[MODIFY]` `apps/win-companion/src/ui/AppMessages.hpp`、`TrayController.hpp/.cpp`、`SettingsWindow.hpp/.cpp`、`src/main.cpp`
  - 清理 UI/托盘/Bridge 中原 M2 本地键位模式选择、本地暂停开关与热键状态；保留只读 `FocusMonitor` 实时反馈 `Moonlight.exe` 前台焦点；
  - `AppMessages.hpp` 新增同步状态通知消息、剪贴板与文件上传进度消息、托盘命令（配对/发送文件/显示悬浮拖放窗/暂停剪贴板）；
  - `SettingsWindow` 升级 `WebMessageReceived` 为支持 `ICoreWebView2WebMessageReceivedEventArgs2::get_AdditionalObjects` 提取 `ICoreWebView2File::get_Path` 绝对路径，新增 Sync/Pairing/Clipboard/FileUpload/Hotkey Bridge 指令；
  - `main.cpp` 装配 `FocusMonitor`、`SyncClientService`、`ClipboardService`、`DropPillWindow` 及**默认关闭**的可选文件快传热键（`RegisterHotKey`，默认预设 `Ctrl+Alt+U`，支持开关与自定义）。
- `[MODIFY]` `apps/win-companion/frontend/src/bridge.ts` & `apps/win-companion/frontend/src/App.tsx`
  - 聚焦同步伴侣功能重构设置页 UI：
    1. **跨设备配对与连接卡片**：支持粘贴 `sundeck://pair?...` 一键配对、手动输入 Tailscale/IPv6 + 6 位 PIN（含 TOFU/Pinning 状态徽章）、断开/解除配对；
    2. **双向剪贴板同步卡片**：实时连接状态、暂停/恢复开关、最近同步摘要（仅展示类型/大小/时间，不展示隐私原文）；
    3. **文件快传拖放区与快捷键设置**：支持拖拽多个大文件（`postMessageWithAdditionalObjects`、`preventDefault()` 防导航）、悬浮 Drop Pill 开关、全局快传快捷键开关（**默认关闭**，开启后默认 `Ctrl+Alt+U` 且支持自定义组合）、实时进度条与 SHA-256 结果提示；
    4. **只读状态摘要**：展示 `Moonlight.exe` 焦点检测状态与说明“Win→Mac 键位改写已由 Mac 端 B2 引擎全权处理”。

---

### Phase 4：端到端双端联调与 PRD §7 Milestone 3 DoD 验收

---

## 5. 自动化测试与真机验收计划

### 5.1 Mac 端自动化测试命令

```bash
cd apps/mac-companion && swift test
```

- **覆盖范围**：现有 M1/M2 `SunDeckCoreTests` + 新增 M3 `TLSIdentityManagerTests`、`PairingManagerTests`、`BlobStoreTests`、`FileUploadReceiverTests`、`ClipboardAntiLoopTests`、`SyncServerIntegrationTests`（含真实 `NWListener` TLS 回环配对、WSS 剪贴板文本/图片 Blob、Multipart SHA-256 流式上传）。

### 5.2 Windows 端编译与 Catch2 v3 自动化测试命令

在 Windows **Developer PowerShell for VS 2022**（x64）执行：

```powershell
.\scripts\build-win.ps1
```

（等价于 `frontend` `npm run build` + CMake/vcpkg Manifest 安装 `boost-beast` / `openssl` 编译 + `ctest --test-dir apps/win-companion/build --output-on-failure`。）

- **覆盖范围**：保留 `RedactorTests` 脱敏基线（移除已废弃的本地 `KeymapConfigTests` / `KeymapEngineTests`）+ 新增 M3 `PairingUriTests`、`ProtocolMessagesTests`、`CertPinningTests`、`ClipboardAntiLoopTests`、`MultipartBuilderTests`、`ReconnectBackoffTests` 及扩充后的 `RedactorTests`。

### 5.3 真机端到端验收清单（严格对应 PRD §7 Milestone 3 DoD）

1. **DoD #1 — Tailscale / 公网 IPv6 6 位 PIN 配对 + Certificate Pinning + 撤销**：
   - 在 Mac 菜单栏打开“配对新设备”，分别通过 **一键配对串（`sundeck://pair?...`）** 与 **手动输入 Tailscale IP / 公网 IPv6 + 6 位 PIN** 在 Windows 设置页完成配对。
   - 重启 `SunDeckWinCompanion.exe`，验证 DPAPI 自动加载凭证并秒连 `wss://<host>:48100/api/v1/ws`。
   - **安全负向验证**：(a) 篡改配对串 `fp` 参数后发起配对，确认立即报错 `AUTH_TLS_FINGERPRINT_MISMATCH` 且不发 HTTP 请求；(b) 连续输错 5 次 PIN 确认返回 `429 AUTH_RATE_LIMITED` 并锁定 60 秒；(c) 在 Mac 端点击撤销设备，确认 Windows 连接立刻断开并提示重新配对。
2. **DoD #2 — 1 秒内中文文本 + 截图双向剪贴板同步（无死循环）**：
   - 在 Windows 复制多行中文/Emoji 文本，1 秒内在 Mac 备忘录按 `Cmd+V` 验证粘贴完整一致；
   - 在 Windows 使用 `Win+Shift+S` 截图，1 秒内在 Mac 备忘录/Preview 按 `Cmd+V` 粘贴成功；
   - 在 Mac 复制中文文本及 `Cmd+Ctrl+Shift+4` 截图，1 秒内在 Windows 记事本/画图按 `Ctrl+V` 粘贴成功；
   - 保持连接静置 10 秒并检查 `~/Library/Logs/SunDeck/companion.log` 与 `%LOCALAPPDATA%\SunDeck\logs\win-companion.log`：**零循环重传记录、零明文剪贴板正文、零明文 Token / PIN**。
3. **DoD #3 — 50MB 文件直传 SHA-256 一致性 + 重名保护**：
   - 在 Windows 生成 50MB 中文名测试文件（`测试传输文件_50MB.bin`）并记录 `Get-FileHash -Algorithm SHA256`。
   - 分别通过 **WebView2 设置页拖放**、**原生悬浮 Drop Pill 拖放**、**在设置页手动开启快传热键后于 Explorer 选中按 `Ctrl+Alt+U`** 上传至 Mac `~/Downloads/SunDeckInbox/`。
   - 在 Mac 执行 `shasum -a 256 ~/Downloads/SunDeckInbox/测试传输文件_50MB*.bin` 验证哈希 100% 一致；重复上传生成 `测试传输文件_50MB (1).bin` 不覆盖原文件，且目录无残留 `.tmp` 文件。

---

## 6. 已确认最终决策（Confirmed Final Decisions）

1. **默认监听端口（已确认）**：改为 Sunshine 端口段之外的独立默认端口 **`48100`**（`TCP [::]:48100`），同步更新 `PROTOCOL.md`、`SunDeck_PRD.md` 与 Schema；同时保留端口可配置及遇到 `EADDRINUSE` 时的告警与切换能力。
2. **`vcpkg.json` 与 `libsodium` 时机（已确认）**：M3 仅引入 `boost-beast`（`BSL-1.0`）与 `openssl`（`Apache-2.0`），`libsodium`（`ISC`）严格留待 M4 Ed25519 离线授权阶段再引入。
3. **彻底移除 Windows 本地键盘钩子与本地键位模块（已确认）**：在 M3 Phase 2 开头清理删除 `WH_KEYBOARD_LL` / `SendInput` 与 `src/keymap/` 本地键位状态机及对应测试/UI 状态；仅保留纯只读 `FocusMonitor`、`AsyncLogger`、`Redactor`（`RedactorTests`）、托盘与 WebView2 底座，消除双脑割裂并降低商业分发杀软/EDR 误报风险。
4. **Windows 文件快传全局快捷键（已确认）**：保留 **`Ctrl + Alt + U`**（Win32 `RegisterHotKey` + Explorer `IShellWindows`）实现，但**默认关闭**，在设置页提供一键开启与自定义。
