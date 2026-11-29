# SunDeck Milestone 3 阶段交接：Mac Phase 1 已完成，交接 Windows Phase 2 & 3

> **生成时间**：2026-11-29 14:26（Asia/Tokyo）  
> **仓库基线**：`main` @ `02f0991`（当前 Mac 端 M3 Phase 1 代码与文档位于工作区，尚未提交）  
> **目标读者**：在 **Windows 开发环境**接续实现 `apps/win-companion`（Milestone 3 Phase 2、Phase 3 及 Phase 4 双端联调）的新 Agent  
> **当前结论**：**4 项 M3 架构决策已全部同步至权威文档与 Schema；Mac 端 `SyncServer`、配对窗口与 6 组 `XCTest` 已完成并通过全部本地验证（47/47）；`apps/win-companion/` 尚未修改，可直接从 Phase 2 Step 2.0 开始。**

---

## 1. 当前状态摘要

- **规范与 Schema 已对齐（4 项已确认最终决策）**：
  1. **默认同步端口**：已从 `47999` 迁移至 Sunshine `47984–48010` 端口段之外的 **`TCP [::]:48100`**（保留端口可配置与 `EADDRINUSE` 告警切换）。
  2. **`vcpkg.json` 最小白名单范围**：M3 仅新增 `boost-beast`（`BSL-1.0`）与 `openssl`（`Apache-2.0`）；`libsodium`（`ISC`）严格留待 M4 Ed25519 离线授权阶段再引入。
  3. **彻底移除 Windows 本地键盘钩子与键位模块**：M3 Phase 2 开头先清理 `apps/win-companion` 中的 `WH_KEYBOARD_LL` / `SendInput` 与 `src/keymap/`，仅保留只读 `FocusMonitor`、`AsyncLogger`、`Redactor`（`RedactorTests`）、托盘与 WebView2 底座。
  4. **Windows 文件快传全局快捷键**：实现 `Ctrl + Alt + U`（Win32 `RegisterHotKey` + Explorer `IShellWindows`），但**默认关闭**，在设置页提供一键开启与自定义。
- **Mac 端 Phase 1 已完成并通过全量本地验证**：
  - `cd apps/mac-companion && swift build && swift test`：**0 警告，47/47 用例通过**（总耗时 `1.619s`，含 38 项既有 M1/M2 用例 + 9 项 M3 `SyncServer` 单元与真实 TLS/WSS/5MB 流式上传回环集成测试）。
  - `cd apps/mac-cli && swift test`：**3/3 用例通过**。
- **未修改区域**：
  - `apps/win-companion/` 仍停留在 M2 结束时的基线，尚未开始清理或 M3 编码。
  - M4 目录（`apps/mac-companion/Core/{Power,Sunshine,License}`、`apps/win-companion/src/license`）严格保持 `.gitkeep`，未引入任何 M4 代码。

---

## 2. 权威资料与阅读顺序（勿重复造轮子，按路径查阅）

1. `AGENTS.md`：GPL-3.0 隔离红线、依赖许可证白名单、异步脱敏日志、Windows 进程边界约束（严禁 `WH_KEYBOARD_LL` / `SendInput`）。
2. `docs/MILESTONE_3_PLAN.md`：M3 完整分步计划，重点阅读 §1–§4（Phase 2 & Phase 3 逐文件清单）、§5.2–§5.3（Catch2 单测与 DoD 验收）和 §6（4 项已确认最终决策）。
3. `docs/MILESTONE_3_RESEARCH.md`：Moonlight/Sunshine 能力边界、端口/热键冲突核查与 WebView2 `ICoreWebView2File` / WIC 技术结论。
4. `docs/PROTOCOL.md`（§1, §3, §4, §5, §7）与 `packages/protocol-schemas/`（`pairing.schema.json`、`clipboard.schema.json`、`file-upload.schema.json`、`common-error.schema.json`）：跨端接口与错误码唯一真相源。
5. `docs/SunDeck_PRD.md`（§6.3 & §7 Milestone 3 DoD）。

---

## 3. Mac 端已落地实现与联调约定（Windows 对接要点）

Mac 端已落地文件位于 `apps/mac-companion/Core/SyncServer/`（`SyncModels.swift`、`TLSIdentityManager.swift`、`NetworkAddressDiscovery.swift`、`PairingManager.swift`、`BlobStore.swift`、`FileUploadReceiver.swift`、`ClipboardMonitor.swift`、`HTTPWebSocketCodec.swift`、`SyncServer.swift`）及 `apps/mac-companion/UI/PairingWindow.swift`、`SunDeckApp.swift`。

Windows 客户端对接时需严格匹配 Mac 端已通过集成测试的线缆行为：

- **默认地址与配对串**：双栈 TLS 1.2+ 监听 `[::]:48100`；配对串格式 `sundeck://pair?host=<ip_or_bracketed_ipv6>&port=48100&pin=<6位>&fp=<64位小写hex>`（IPv6 带方括号，如 `[240e:...]`）。
- **严格 Schema 校验**：`POST /api/v1/pair` 与 WebSocket 帧均执行 `additionalProperties: false` 严格校验，未知字段会返回 `400 PROTO_BAD_REQUEST` / WS `error` 帧。
- **配对与鉴权**：
  - `POST /api/v1/pair` 成功返回 `200 OK`，M3 阶段 `license_key` 固定为 `null`；连续 5 次错 PIN 返回 `429 AUTH_RATE_LIMITED` 并锁定 60s；PIN 超 300s 或重复使用返回 `410 AUTH_PIN_EXPIRED`。
  - `DELETE /api/v1/pair` 或 Mac 端 UI 撤销设备后，Mac 会立即发送 WS Close（`1008`）断开连接，后续请求返回 `401 AUTH_TOKEN_REVOKED`。
- **WebSocket 剪贴板（`GET /api/v1/ws`）**：
  - 升级前校验 `Authorization: Bearer <token>`（失败直接返回 HTTP `401` JSON），读取可选 `X-Client-Id` 用于 Layer 3 排除回声广播；
  - 服务端每 25s 发 RFC 6455 Ping，60s 无 Pong 断开，同时兼容 JSON `ping`/`pong`；
  - 图片统一先 `POST /api/v1/blobs`（`Content-Type: image/png` 或 `image/jpeg`，`<= 10 MiB`，可选 `X-Content-SHA256`）拿 `file_url` 后再发 WSS `clipboard_sync`；下载走 `GET /api/v1/blobs/{sha256}`。
- **文件流式上传（`POST /api/v1/files/upload`）**：
  - 必填头：`Authorization: Bearer <token>`、`Content-Type: multipart/form-data; boundary=...`（表单字段名固定 `file`）、`X-File-Name`（**UTF-8 URL Percent-Encoded**）、`X-File-SHA256`（64 位小写 Hex）；可选 `X-File-Size`。
  - 支持 `Content-Length` 与 `Transfer-Encoding: chunked`；落盘至 `~/Downloads/SunDeckInbox/`，同名自动编号不覆盖，校验不通过返回 `422 FILE_HASH_MISMATCH`。

---

## 4. Windows 端待办任务（Phase 2 → Phase 3 → Phase 4）

详细文件清单与接口约束见 `docs/MILESTONE_3_PLAN.md` §4，核心顺序如下：

1. **Phase 2 Step 2.0（先做干净减负清理）**：
   - 删除 `apps/win-companion/src/hook/KeyboardHookService.{hpp,cpp}`、`src/hook/KeyInjector.{hpp,cpp}`、`src/keymap/*`、`tests/KeymapConfigTests.cpp`、`tests/KeymapEngineTests.cpp`。
   - **保留**：只读 `src/hook/FocusMonitor.{hpp,cpp}`、`src/logging/{AsyncLogger,Redactor}.{hpp,cpp}`、`tests/RedactorTests.cpp`、托盘与 WebView2 设置窗底座。
   - 清理 `main.cpp`、`TrayController`、`SettingsWindow`、`frontend/` 中原有的本地键位模式/暂停状态。
2. **Phase 2 Step 2.1（纯 C++20 `sundeck_sync_core` + Catch2 v3 单测）**：
   - 更新 `apps/win-companion/vcpkg.json`（仅新增 `boost-beast`、`openssl`；**不加 `libsodium`**）与 `CMakeLists.txt`（移除 `sundeck_keymap_core`，新建 `sundeck_sync_core` 静态库容纳 `Redactor` 与纯同步核心）。
   - 实现并单测：`PairingUri`、`ProtocolMessages`、`Sha256`（OpenSSL `EVP_MD_CTX`）、`CertPinning`、`MultipartBuilder`、`ReconnectBackoff`、`ClipboardAntiLoop`，扩展 `Redactor` 脱敏 `"token"` / `payload_utf8`。
3. **Phase 3（Windows 平台层与 React 设置页）**：
   - `CredentialStore`（DPAPI `CryptProtectData` / `CryptUnprotectData` 原子持久化）；
   - `TlsContext`（OpenSSL 3.x TLS 1.2+ + `X509_digest` 预检 `fp` / 手动静默 TOFU / 配对后严格 Pinning）；
   - `SyncHttpClient` & `SyncClientService`（Boost.Beast 独立 `io_context` 线程：WSS 双向剪贴板 + 退避重连 + 独立 64 KiB 流式上传队列，大文件不阻塞剪贴板）；
   - `ImageCodecWic`（OS 内置 `windowscodecs.lib`）+ `ClipboardService`（`AddClipboardFormatListener` / `WM_CLIPBOARDUPDATE`、`OpenClipboard` 5×15ms 重试、跳过密码管理器隐私格式、三层防死循环）；
   - `DropPillWindow`（`WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_ACCEPTFILES` 无焦点悬浮拖放窗）、`ExplorerSelection`（COM `IShellWindows` + `IFileOpenDialog` 回退 + **默认关闭**的 `RegisterHotKey` `Ctrl+Alt+U`）；
   - `SettingsWindow` 升级 `ICoreWebView2WebMessageReceivedEventArgs2::get_AdditionalObjects` → `ICoreWebView2File::get_Path` 文件拖放，同步扩展 React 设置页。
4. **Phase 4（构建、单测与真机双端 DoD）**：
   - 运行前端构建、CMake Release 编译与 Catch2 全量单测；
   - 与 Mac 端完成 `docs/MILESTONE_3_PLAN.md` §5.3 DoD #1–#3（Tailscale & 公网 IPv6 配对 + Pinning/撤销、1 秒内中文+截图双向粘贴无死循环、50MB 中文名文件直传 SHA-256 一致与重名不覆盖）。

---

## 5. Git 同步与 Windows 重建注意事项

- **当前 Mac 仓库尚未 commit/push**：工作区包含修改后的规范文档/Schema、Mac `Package.swift`/`SunDeckApp.swift`/`StructuredLogger.swift` 以及全部 **untracked** 的 `apps/mac-companion/Core/SyncServer/*`、`UI/PairingWindow.swift`、`Tests/SunDeckCoreTests/*`、`docs/MILESTONE_3_*.md`。
- 请先在 Mac 端提交（或创建 M3 Phase 1 commit 并 push）后再到 Windows 端 `git pull`，切勿只传 `git diff` 遗漏 untracked 文件；`.build/`、`build/`、`node_modules/`、`frontend/dist/` 无需同步。
- **Windows 构建脚本工作目录注意**（沿用 M2 经验）：`scripts/build-win.ps1` 需在 `apps\win-companion` 目录下执行，使 `cmake --preset` 找到 `CMakePresets.json`：
  ```powershell
  cd apps\win-companion
  powershell -NoProfile -ExecutionPolicy Bypass -File ..\..\scripts\build-win.ps1 -VcpkgRoot <你的-vcpkg-根目录>
  ```

---

## 6. Suggested skills

- `tdd`：实现 `sundeck_sync_core`（`PairingUri`、`ProtocolMessages`、`CertPinning`、`ClipboardAntiLoop`、`MultipartBuilder`、`ReconnectBackoff`）时测试先行。
- `diagnosing-bugs`：在 Windows 上调试 Boost.Beast IPv6/TLS Pinning、WIC 剪贴板格式或 WebView2 `ICoreWebView2File` 拖放问题时使用。
- `code-review`：完成 Phase 2 & 3 后、提交前对照 `AGENTS.md` 合规红线与 `docs/MILESTONE_3_PLAN.md` 范围做自审。
- `handoff`：Windows 端完成或需要切回 Mac 联调时更新交接状态。

---

## 7. 给 Windows 端新 Agent 的推荐启动提示词

可直接复制以下提示词发送给 Windows 环境中的新 Agent：

```text
请接续 SunDeck 项目的 Milestone 3 开发，当前环境为 Windows，目标是完成 apps/win-companion 的 Phase 2（架构减负清理 + 纯 C++20 sundeck_sync_core 与 Catch2 v3 单测）和 Phase 3（Boost.Beast/OpenSSL TLS Pinning & TOFU、DPAPI、WIC 双向剪贴板、三合一文件直传与 WebView2 React UI），并通过全量编译与 Catch2 单元测试。

一、先按顺序阅读以下权威文档（严禁下载、查看或引用 Sunshine/Moonlight 源码）：
1. AGENTS.md（合规红线、许可证白名单、Windows 进程边界约束）
2. docs/MILESTONE_3_HANDOFF.md（当前 Mac Phase 1 已完成状态、联调线缆约定与构建注意）
3. docs/MILESTONE_3_PLAN.md（重点阅读 §2–§6、Phase 2 & Phase 3 逐文件清单与已确认的 4 项最终决策）
4. docs/PROTOCOL.md（§1, §3, §4, §5, §7）及 packages/protocol-schemas/ 下 pairing/clipboard/file-upload/common-error 四个 Schema

二、必须严格遵守的 4 项已确认约束：
1. 默认同步端口为 TCP 48100（支持方括号 IPv6 字面量与自定义端口）。
2. apps/win-companion/vcpkg.json 仅新增 boost-beast（BSL-1.0）与 openssl（Apache-2.0）；不要提前引入 libsodium（留待 M4）或任何 M4 授权/向导代码。
3. Phase 2 开头先彻底移除 Windows 本地 WH_KEYBOARD_LL / SendInput 与 src/keymap/ 模块（删除 KeyboardHookService.*、KeyInjector.*、src/keymap/*、KeymapConfigTests.cpp、KeymapEngineTests.cpp 及 UI/托盘/Bridge 中的本地键位状态），仅保留纯只读 FocusMonitor、AsyncLogger、Redactor（及 RedactorTests）、托盘与 WebView2 底座。
4. Windows 文件快传全局快捷键 Ctrl+Alt+U（RegisterHotKey + Explorer IShellWindows）需实现但默认关闭，在设置页提供一键开启与自定义；同时实现 WebView2 postMessageWithAdditionalObjects 文件拖放与 WS_EX_NOACTIVATE 悬浮 DropPillWindow。

三、执行与验证要求：
- 先检查 git status 与现有目录结构，按 Phase 2 -> Phase 3 顺序落地；
- 每阶段完成后在 apps\win-companion 目录下运行 scripts\build-win.ps1（含前端 npm run build、CMake/vcpkg MSVC Release 编译与 ctest --output-on-failure），确保所有 Catch2 v3 单元测试 100% 通过后再汇报结果并给出与 Mac 端的真机联调验收步骤。
```
