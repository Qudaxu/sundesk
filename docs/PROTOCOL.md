# SunDeck 跨端通信与本地 IPC 协议规范

> **版本**: `v1`（Draft 2020-12 Schema 对齐）  
> **参考依据**: [SunDeck_PRD.md](./SunDeck_PRD.md) 第 6 节  
> **Schema 目录**: [`packages/protocol-schemas/`](../packages/protocol-schemas/)

---

## 1. 通用约定与传输层安全

### 1.1 数据编码与路由约定
- **编码与命名**: 全部 JSON 载荷使用 UTF-8 编码，字段名统一采用 `snake_case`。
- **HTTP/WS 版本前缀**: 所有跨端网络接口统一挂载在 `/api/v1` 前缀下。
- **时间戳**: 统一采用 Unix Epoch 秒级整数（`int64`）。
- **哈希格式**: 所有 SHA-256 摘要统一为 **64 位小写十六进制字符串**（`^[0-9a-f]{64}$`）。
- **统一错误响应体**（HTTP 非 2xx 及 IPC 失败响应均遵循 [`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json)）：

```json
{
  "ok": false,
  "error": {
    "code": "AUTH_PIN_INVALID",
    "message": "Invalid pairing PIN.",
    "retryable": true,
    "details": {
      "remaining_attempts": 4
    }
  }
}
```

### 1.2 网络监听与双栈绑定
- Mac 端同步服务（`apps/mac-companion/Core/SyncServer`）默认绑定双栈监听地址：`[::]:48100`（独立于 Sunshine 默认 `47984–48010` 端口段，IPv6 socket 启用双栈映射，同时接收 Tailscale `100.64.0.0/10`、IPv4 局域网与公网单播 IPv6 连接；端口可配置，若遇 `EADDRINUSE` 冲突支持告警与切换）。
- 客户端连接 IPv6 字面量时须使用方括号形式，例如 `https://[240e:xxxx::1]:48100`。

### 1.3 TLS 与证书指纹校验
- **传输加密**: 所有跨端 HTTP 与 WebSocket 通信必须走 **HTTPS / WSS**（TLS 1.2 及以上，优先 TLS 1.3），严禁明文降级。
- **自签名证书**: Mac 端首次启动时在本地生成 ECDSA P-256 自签名 X.509 证书并持久化私钥至受保护应用支持目录 `0600`（macOS 15+ 使用 `kSecImportToMemoryOnly` 无弹窗内存加载，macOS 13–14 使用应用私有文件 Keychain）。
- **证书指纹定义**: `cert_sha256` 为服务器叶证书 **DER 编码字节流的 SHA-256（64 位小写 Hex）**。
- **防中间人攻击（Certificate Pinning）**:
  - **一键配对串（推荐）**: Mac 端展示与二维码均采用 `sundeck://pair?host=<ip_or_bracketed_ipv6>&port=48100&pin=<6位数字>&fp=<64位小写Hex>` 格式；Windows 端发起 `POST /api/v1/pair` 前，在 TLS 握手阶段校验服务端叶证书指纹是否等于 `fp`，不一致则直接中止并报 `AUTH_TLS_FINGERPRINT_MISMATCH`。
  - **手动输入 IP + PIN（静默 TOFU）**: 用户手动输入 IP 与 6 位 PIN 码时，首次配对请求通过静默 TOFU（Trust On First Use）捕获并绑定对端证书指纹 `cert_sha256`。
  - **配对后严格 Pinning**: 配对成功后将 `cert_sha256`、`server_id` 与 `Bearer Token`（Windows 端使用 DPAPI `CryptProtectData`）持久化绑定；后续所有 HTTPS/WSS 请求必须在 TLS 验证回调中严格比对对端叶证书指纹是否等于已绑定的 `cert_sha256`，不匹配即中止连接并报 `AUTH_TLS_FINGERPRINT_MISMATCH`。

---

## 2. 本地 Unix Domain Socket IPC 协议

用于 `sundeck-cli`（由 Sunshine `Prep Commands` 触发）与常驻进程 `SunDeck Mac App` 通信。由于 `CGVirtualDisplay` 生命周期绑定创建进程，**仅允许主进程创建和持有虚拟屏**。

### 2.1 传输规范
- **Socket 路径**: `~/Library/Application Support/SunDeck/sundeck.sock`（服务端创建时保证父目录权限 `0700`，Socket 文件权限 `0600`，仅限当前 macOS 用户读写）。
- **帧格式**: **NDJSON**（单行紧凑 UTF-8 JSON + `\n` 换行符结束）。
- **连接模型**: 短连接，单次连接发送 1 条请求 JSON，读取 1 条响应 JSON 后关闭；单帧最大 `65536` 字节（64 KiB）。
- **超时约束**: `sundeck-cli` 连接与读写总超时 **3000ms**，避免阻塞 Sunshine 串流启动。

### 2.2 Sunshine `Prep Commands` 环境变量映射

Sunshine 调用 `sundeck-cli` 时注入的环境变量按如下规则映射为 IPC 请求字段：

| Sunshine 环境变量 | IPC 字段 | 类型 | 缺省/转换规则 |
| :--- | :--- | :--- | :--- |
| `SUNSHINE_CLIENT_WIDTH` | `client_width` | `integer` | 必填（正整数，如 `2560`） |
| `SUNSHINE_CLIENT_HEIGHT` | `client_height` | `integer` | 必填（正整数，如 `1600`） |
| `SUNSHINE_CLIENT_FPS` | `client_fps` | `integer` | 缺省 `60`（若为空或未设置） |
| `SUNSHINE_CLIENT_HDR` | `hdr` | `boolean` | `"true"` / `"1"` → `true`，否则 `false` |
| `SUNSHINE_APP_NAME` | `app_name` | `string` | 缺省 `"Desktop"` |

### 2.3 IPC 消息定义

完整约束见 [`ipc.schema.json`](../packages/protocol-schemas/ipc.schema.json)。

#### (1) `session_start`
触发时机：Sunshine `Do Command`（`/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start`）。

请求示例：
```json
{
  "action": "session_start",
  "client_width": 2560,
  "client_height": 1600,
  "client_fps": 60,
  "hdr": false,
  "app_name": "Desktop"
}
```
> 可选扩展字段：`scale_mode`（`"auto" | "hidpi_3x" | "hidpi_2x" | "hidpi_1_5x" | "hidpi_1_25x" | "native_1x"`）、`request_id`（UUID v4 字符串）。

成功响应示例：
```json
{
  "ok": true,
  "display_id": 4,
  "applied_logical_width": 1280,
  "applied_logical_height": 800,
  "hidpi": true,
  "applied_refresh_rate": 60,
  "power_assertion_active": true
}
```

#### (2) `session_stop`
触发时机：Sunshine `Undo Command`（`/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop`）。

请求示例：
```json
{
  "action": "session_stop",
  "reason": "sunshine_undo"
}
```

成功响应示例：
```json
{
  "ok": true,
  "destroyed_display_id": 4,
  "power_assertion_released": true
}
```

#### (3) `status`
请求示例：
```json
{
  "action": "status"
}
```

成功响应示例：
```json
{
  "ok": true,
  "active_display_id": 4,
  "power_assertion_active": true,
  "companion_version": "0.1.0",
  "uptime_seconds": 3600
}
```

### 2.4 `sundeck-cli` 失败降级与退出码约定
- **默认 Fail-open 降级模式（供 Sunshine `Prep Commands` 常规调用）**:
  - 若 `SunDeck Mac App` 未启动、Socket 不可达/超时（3000ms）或创建虚拟屏失败，向 `~/Library/Logs/SunDeck/` 写入结构化告警日志后，**默认以退出码 `0` 退出**，允许 Sunshine 降级继续推流（有物理屏则走物理屏，无物理屏则使用 Sunshine 默认输出，防止远程失联）。
- **严格校验模式（`--strict`，供自动化测试与 Milestone 验收）**:
  - `0`: 请求成功（`ok: true`）。
  - `1`: 服务端返回业务错误（`ok: false`）。
  - `2`: CLI 参数错误或缺失必要环境变量（如 `SUNSHINE_CLIENT_WIDTH`）。
  - `3`: Unix Socket 不可达、连接拒绝或 3000ms 超时。

---

## 3. 6 位 PIN 码 TLS 安全配对与 Bearer Token 鉴权

### 3.1 配对与鉴权时序

```mermaid
sequenceDiagram
    participant Mac as SunDeck Mac App (:48100)
    participant Win as SunDeck Win App
    Mac->>Mac: 生成 6 位 CSPRNG PIN (TTL 300s) 并展示地址与指纹
    Win->>Mac: TLS 握手 + 读取服务端证书指纹 cert_sha256
    Win->>Mac: POST /api/v1/pair {pin, client_id, client_name, client_os, client_version}
    alt PIN 正确且未过期/未超限
        Mac->>Mac: 标记 PIN 失效，生成 256-bit Bearer Token（存 SHA-256 哈希）
        Mac-->>Win: 200 OK {ok: true, token, server_id, cert_sha256, capabilities}
        Win->>Win: 使用 DPAPI 持久化 token 与 cert_sha256
    else PIN 错误 / 过期 / 触发爆破限制
        Mac-->>Win: 401/410/429 {ok: false, error: {code, ...}}
    end
    Win->>Mac: 后续 WSS/HTTPS 请求携带 Authorization: Bearer <token>（强制校验 cert_sha256）
```

### 3.2 PIN 码安全策略
- **生成**: 6 位十进制数字字符串（`^[0-9]{6}$`），由系统 CSPRNG（macOS `SecRandomCopyBytes`）生成。
- **有效期与一次性**: 默认有效期 **300 秒（5 分钟）**；一旦配对成功立即作废（不可重复使用）；用户刷新 PIN 时旧 PIN 立即作废。
- **防爆破限流**: 同一 PIN 或同一来源 IP 连续验证失败 **5 次**，立即作废当前 PIN 并锁定配对接口 **60 秒**，返回 HTTP `429`（`AUTH_RATE_LIMITED`）。

### 3.3 配对与状态接口

Schema 定义见 [`pairing.schema.json`](../packages/protocol-schemas/pairing.schema.json)。

#### (1) `POST /api/v1/pair`（无需 Bearer Token）
- 请求头：`Content-Type: application/json`
- 请求体：
```json
{
  "pin": "482910",
  "client_id": "550e8400-e29b-41d4-a716-446655440000",
  "client_name": "DESKTOP-WORK",
  "client_os": "windows",
  "client_version": "0.1.0"
}
```
- 成功响应（HTTP `200 OK`）：
```json
{
  "ok": true,
  "token": "0f8fad5bd9cb469fa16570867728950e0f8fad5bd9cb469fa16570867728950e",
  "server_id": "7c9e6679-7425-40de-944b-e07fc1f90ae7",
  "server_name": "Mac-mini.local",
  "cert_sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "protocol_version": "v1",
  "license_key": "SUNDECK1.eyJsaWNlbnNlX2lkIjoiLi4uIn0.c2lnbmF0dXJlLi4u",
  "capabilities": {
    "clipboard_text": true,
    "clipboard_image": true,
    "file_upload": true,
    "max_clipboard_image_bytes": 10485760,
    "max_upload_file_bytes": 4294967296
  }
}
```
> `token` 为 **256-bit 随机串**（64 位 Hex 或 URL-safe Base64）。Windows 端须通过 DPAPI（`CryptProtectData`）加密落盘；Mac 服务端仅持久化 `SHA-256(token)`，禁止明文存储与日志打印。若 Mac 端已激活授权，`license_key` 下发已签名的 `SUNDECK1.<payload_b64>.<sig_b64>` 原件，未激活时为 `null`。

#### (2) `DELETE /api/v1/pair`（需要 `Authorization: Bearer <token>`）
- 语义：撤销当前持有 Token 的设备授权，立即断开其 WebSocket 连接。
- 响应（HTTP `200 OK`）：`{ "ok": true }`。

#### (3) `GET /api/v1/status`（需要 `Authorization: Bearer <token>`）
- 响应（HTTP `200 OK`）：返回服务端版本、配对状态、虚拟屏是否激活、已签名 `license_key` 原件（未激活为 `null`）及授权能力摘要（见 `pairing.schema.json#/$defs/ServerStatusResponse`）。

---

## 4. WebSocket 双向剪贴板同步与防死循环协议

### 4.1 连接握手与保活
- **Endpoint**: `wss://<host>:48100/api/v1/ws`
- **鉴权请求头**:
  - `Authorization: Bearer <token>`（必填）
  - `X-Client-Id: <uuid>`（推荐，用于服务端识别来源设备并排除回声广播）
- **握手失败处理**: Token 缺失/无效/已撤销时，在 HTTP 升级前直接返回 `401 Unauthorized`（`AUTH_TOKEN_MISSING` / `AUTH_TOKEN_INVALID` / `AUTH_TOKEN_REVOKED`）。
- **心跳与重连**:
  - 协议层采用 RFC 6455 Ping/Pong，服务端每 **25 秒**发送 Ping，超过 **60 秒**无响应则关闭连接；同时在 JSON 协议中预留 `ping` / `pong` 帧供受限环境使用。
  - 客户端断线后采用指数退避重连（`1s → 2s → 4s → ... → 上限 30s` + 随机抖动）。

### 4.2 消息类型

Schema 定义见 [`clipboard.schema.json`](../packages/protocol-schemas/clipboard.schema.json)。

#### (1) `clipboard_sync` — 文本剪贴板同步
```json
{
  "type": "clipboard_sync",
  "id": "550e8400-e29b-41d4-a716-446655440001",
  "mime": "text/plain",
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "payload_utf8": "需要同步的文本内容",
  "timestamp": 1732500000,
  "origin_device_id": "550e8400-e29b-41d4-a716-446655440000"
}
```
> 文本大小限制：单条 `payload_utf8` 建议上限 `1 MiB`（`1048576` 字节），超限返回 `CLIPBOARD_PAYLOAD_TOO_LARGE`。

#### (2) `clipboard_sync` — 图片剪贴板同步（单张 `<= 10 MiB`）

图片剪贴板**统一采用 HTTP Blob 引用模式**（先上传 Blob 再发 WSS 引用，禁止在 WebSocket 中内联 Base64 阻塞控制帧）：

1. 发送方先调用 `POST /api/v1/blobs` 上传 PNG/JPEG 二进制，服务端校验 `<= 10485760` 字节（10 MiB）与可选 `X-Content-SHA256` 后暂存（默认 TTL 300 秒）并返回 `file_url`。
2. 发送方通过 WSS 推送 `clipboard_sync`：
```json
{
  "type": "clipboard_sync",
  "id": "550e8400-e29b-41d4-a716-446655440002",
  "mime": "image/png",
  "sha256": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
  "file_url": "/api/v1/blobs/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
  "size_bytes": 420150,
  "timestamp": 1732500005,
  "origin_device_id": "550e8400-e29b-41d4-a716-446655440000"
}
```
3. 接收方凭同一 `Authorization: Bearer <token>` 请求 `GET https://<host>:48100/api/v1/blobs/{sha256}` 下载图片字节，校验实际 SHA-256 与消息中的 `sha256` 一致后写入本地剪贴板。

#### (3) `clipboard_ack` — 接收确认帧
```json
{
  "type": "clipboard_ack",
  "id": "550e8400-e29b-41d4-a716-446655440002",
  "status": "applied"
}
```
`status` 取值：`applied`（已写入本地剪贴板）、`ignored_duplicate`（哈希命中去重，未重复写入）、`rejected`（校验失败或写剪贴板失败，附带 `error` 字段）。

### 4.3 三层防死循环机制（Anti-Loop Protocol）

跨系统剪贴板极易在两个场景陷入死循环：(A) 本地写入触发系统剪贴板变更事件再次回传；(B) **图片格式转换（如 Windows DIB ↔ macOS PNG/TIFF）导致重新编码后的字节流 SHA-256 发生变化**，从而穿透单纯的内容哈希去重。

本协议强制两端同时实现以下三层防护：

1. **第 1 层：规范化内容哈希（`lastReceivedHash`）**
   - **文本规范化**：计算 `sha256` 前，先将行尾 `\r\n` 统一规范化为 `\n`，再取 UTF-8 字节计算 SHA-256。
   - **写入前记录**：收到远端 `clipboard_sync` 时，在写入系统剪贴板**之前**先更新 `lastReceivedHash = msg.sha256`。
   - **监听过滤**：本地剪贴板事件触发时，读取并规范化后计算哈希，若等于 `lastReceivedHash`，立即忽略不上报。
2. **第 2 层：系统写回序列号抑制（消除图片重编码哈希漂移）**
   - **macOS (`NSPasteboard`)**：在执行 `generalPasteboard.clearContents()` + `setData` 时持有内部写锁；写入完成后立刻记录 `lastWrittenChangeCount = NSPasteboard.general.changeCount`。每 300ms 轮询时若 `changeCount == lastWrittenChangeCount`（或仍处于本进程写锁期间），直接跳过不读取、不上报。
   - **Windows (`Win32 Clipboard`)**：在执行 `OpenClipboard` + `SetClipboardData` + `CloseClipboard` 期间设置原子写标记 `isApplyingRemoteClipboard = true`，并在 `CloseClipboard()` 后立即记录 `lastWrittenSeqNum = GetClipboardSequenceNumber()`；当隐藏消息窗口收到 `WM_CLIPBOARDUPDATE` 时，若 `GetClipboardSequenceNumber() == lastWrittenSeqNum` 或处于写入临界区，直接丢弃该事件。
3. **第 3 层：多端广播源排除**
   - 当 Mac 服务端向多个在线客户端广播 `clipboard_sync` 时，比对 `origin_device_id` 与连接关联的 `client_id`，绝不向消息来源连接回推。

### 4.4 临时 Blob 辅助接口
- `POST /api/v1/blobs`（需 Bearer Token）：接收原始图片字节流（`Content-Type: image/png` 或 `image/jpeg`，可选校验头 `X-Content-SHA256`），限制大小 `<= 10485760` 字节；返回 HTTP `201` 与 [`file-upload.schema.json#/$defs/BlobUploadResponse`](../packages/protocol-schemas/file-upload.schema.json)。
- `GET /api/v1/blobs/{sha256}`（需 Bearer Token）：返回对应暂存图片二进制流（过期或不存在返回 HTTP `404 CLIPBOARD_BLOB_NOT_FOUND`）。

---

## 5. HTTP Multipart 极速文件上传协议

用于 Windows 端拖拽或快捷键将大文件流式直传至 Mac 端 `~/Downloads/SunDeckInbox/`。Schema 见 [`file-upload.schema.json`](../packages/protocol-schemas/file-upload.schema.json)。

### 5.1 请求规范
- **Endpoint**: `POST https://<host>:48100/api/v1/files/upload`
- **鉴权**: `Authorization: Bearer <token>`（必填）
- **Content-Type**: `multipart/form-data; boundary=...`
- **表单字段**: 固定文件字段名 `file`（单次请求上传一个文件）。
- **自定义请求头与上限**:
  - 单文件默认大小上限：**4 GiB（`4294967296` 字节）**，超限返回 HTTP `413 FILE_TOO_LARGE`。
  - `X-File-Name`: **URL Percent-Encoded（UTF-8）** 原始文件名（必填，避免非 ASCII 中文或空格在 HTTP/1.1 头中乱码，例如 `设计稿%20v2.pdf`）。
  - `X-File-SHA256`: 文件完整字节流的 SHA-256，64 位小写 Hex（必填）。
  - `X-File-Size`: 文件字节数（可选，十进制整数；服务端可据此在接收前预检磁盘空间与 4 GiB 上限）。

### 5.2 服务端流式落盘与原子校验流程
1. **头部与文件名校验**: 缺失 `X-File-Name` 或 `X-File-SHA256` 返回 HTTP `400 FILE_MISSING_HEADER`。对 `X-File-Name` 解码后执行路径穿越清洗（禁止 `/`, `\`, `..`, NUL 及控制字符，仅保留纯文件名；非法则返回 HTTP `400 FILE_INVALID_FILENAME`）。
2. **目录准备**: 确保目标目录 `~/Downloads/SunDeckInbox/` 存在（不存在则创建，权限 `0755`）。
3. **流式写入临时文件**: 将 Multipart `file` 载荷流式写入同目录临时文件 `.sundeck-upload-<uuid>.tmp`（`O(1)` 内存占用，不整体缓存进内存），同时增量更新 `SHA-256` 上下文。
4. **完整性校验**: 上传流结束时比对实际 SHA-256 与 `X-File-SHA256`。若不一致，**立即删除临时文件**并返回 HTTP `422 FILE_HASH_MISMATCH`。
5. **重名消解与原子提交**: 若目标路径已存在同名文件，自动按 `stem (1).ext`、`stem (2).ext` 规则递增编号；随后通过 POSIX `rename(2)` 将 `.tmp` 原子移动到最终路径，避免消费者读到半成品。
6. **可选系统通知**: 落盘成功后，Mac 端可按用户设置触发系统通知或在 Finder 中高亮显示。

### 5.3 成功响应（HTTP `201 Created`）
```json
{
  "ok": true,
  "file_id": "550e8400-e29b-41d4-a716-446655440099",
  "saved_name": "设计稿 v2.pdf",
  "saved_path": "~/Downloads/SunDeckInbox/设计稿 v2.pdf",
  "size_bytes": 52428800,
  "sha256": "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"
}
```

---

## 6. Ed25519 离线授权规范

### 6.1 单行文本 License Key 格式
- **格式**: `SUNDECK1.<payload_b64>.<sig_b64>`
  - `payload_b64`: 遵循 [`license.schema.json#/$defs/LicensePayload`](../packages/protocol-schemas/license.schema.json) 的紧凑 UTF-8 JSON 载荷的 URL-safe Base64（无 `=` 填充）。
  - `sig_b64`: 对 ASCII 字节串 `"SUNDECK1." + payload_b64` 计算 Ed25519 detached 签名所得 64 字节原始签名的 URL-safe Base64（无 `=` 填充，固定 86 字符）。
  - 买断制永久授权 `expires_at` 固定为 `null`。

### 6.2 跨端同步与独立验签流程
1. **Mac 端主激活与下发**: 用户在 Mac 端导入 Key 并经本地 Ed25519 公钥验签通过后，持久化存储原件；在 `POST /api/v1/pair` 与 `GET /api/v1/status` 响应中通过 `license_key` 字段向已配对 Windows 端下发已签名 License 原件。
2. **Win 端独立验签与缓存**: Windows 端内置同一 Ed25519 公钥，使用 `libsodium`（`crypto_sign_verify_detached`）独立校验签名与 `expires_at` 后加密缓存至本地，实现离线未连 Mac 时独立解锁 Pro 办公键位模式。
3. **Win 端手动导入**: Windows 设置页保留手动粘贴 `SUNDECK1.<payload_b64>.<sig_b64>` 的入口，复用同一套 `libsodium` 验签与缓存逻辑。

---

## 7. 统一错误码注册表

所有错误码均同步定义于 [`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json)。

| 错误码 | HTTP 状态码 | 适用通道 | 可重试 | 含义与客户端建议处理 |
| :--- | :---: | :--- | :---: | :--- |
| `IPC_INVALID_REQUEST` | - | Unix Socket | 否 | JSON 格式或字段校验失败，检查 CLI 构造逻辑 |
| `IPC_MISSING_ENV` | - | Unix Socket | 否 | 缺少必需的 Sunshine 环境变量（如 `SUNSHINE_CLIENT_WIDTH`） |
| `IPC_DISPLAY_CREATE_FAILED` | - | Unix Socket | 是 | `CGVirtualDisplay` 创建或模式应用失败，查看 Mac 日志 |
| `IPC_DISPLAY_NOT_ACTIVE` | - | Unix Socket | 否 | `session_stop` 时当前无活跃虚拟屏（幂等可忽略） |
| `IPC_PERMISSION_DENIED` | - | Unix Socket | 否 | 缺少必要系统权限 |
| `IPC_TIMEOUT` | - | Unix Socket | 是 | `SunDeck Mac App` 响应超时（>3000ms）或未启动 |
| `AUTH_PIN_INVALID` | `401` | HTTP Pair | 是 | PIN 码错误，提示用户重新核对（注意剩余尝试次数） |
| `AUTH_PIN_EXPIRED` | `410` | HTTP Pair | 是 | PIN 码已超过 5 分钟有效期，需在 Mac 端刷新 |
| `AUTH_RATE_LIMITED` | `429` | HTTP Pair | 是 | 连续失败次数过多（>=5 次），PIN 已作废并进入冷却 |
| `AUTH_TOKEN_MISSING` | `401` | HTTP / WS | 否 | 缺少 `Authorization: Bearer` 请求头 |
| `AUTH_TOKEN_INVALID` | `401` | HTTP / WS | 否 | Token 格式非法或未识别，需引导重新配对 |
| `AUTH_TOKEN_REVOKED` | `401` | HTTP / WS | 否 | Token 已被服务端撤销，清除本地凭证并重新配对 |
| `AUTH_TLS_FINGERPRINT_MISMATCH` | - (客户端) | TLS 握手 | 否 | 对端证书 SHA-256 与已绑定的 `cert_sha256` 不符，中止连接并告警 |
| `CLIPBOARD_PAYLOAD_TOO_LARGE` | `413` | WS / Blob | 否 | 文本超 1 MiB 或图片超 10 MiB，提示用户超出限制 |
| `CLIPBOARD_UNSUPPORTED_MIME` | `415` | WS / Blob | 否 | 不支持的剪贴板 MIME 类型 |
| `CLIPBOARD_HASH_MISMATCH` | `422` | WS / Blob | 是 | 下载/接收后的字节 SHA-256 与声明不符，可重传 |
| `CLIPBOARD_BLOB_NOT_FOUND` | `404` | HTTP Blob | 否 | 临时图片 Blob 不存在或已过期 |
| `CLIPBOARD_WRITE_FAILED` | - | WS Ack | 是 | 目标端写入系统剪贴板失败 |
| `FILE_INVALID_FILENAME` | `400` | HTTP Upload | 否 | `X-File-Name` 解码失败或包含非法路径字符 |
| `FILE_MISSING_HEADER` | `400` | HTTP Upload | 否 | 缺少 `X-File-Name` 或 `X-File-SHA256` |
| `FILE_HASH_MISMATCH` | `422` | HTTP Upload | 是 | 流式落盘校验失败（已清理 `.tmp`），提示用户重试上传 |
| `FILE_TOO_LARGE` | `413` | HTTP Upload | 否 | 文件体积超过服务端配置上限（默认 4 GiB） |
| `FILE_INSUFFICIENT_SPACE` | `507` | HTTP Upload | 否 | Mac 端目标磁盘可用空间不足 |
| `FILE_IO_ERROR` | `500` | HTTP Upload | 是 | 磁盘读写或原子重命名失败 |
| `PROTO_BAD_REQUEST` | `400` | HTTP / WS | 否 | 请求 JSON 无法解析或违反 Schema 约束 |
| `PROTO_UNSUPPORTED_VERSION` | `400` | HTTP / WS | 否 | 协议版本不兼容 |
| `PROTO_INTERNAL_ERROR` | `500` | HTTP / WS | 是 | 服务端未预期内部异常 |

---

## 8. 关联 JSON Schema 索引

| Schema 文件 | 覆盖范围 |
| :--- | :--- |
| [`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json) | 统一错误码枚举与 `ErrorResponse` 结构 |
| [`ipc.schema.json`](../packages/protocol-schemas/ipc.schema.json) | Unix Socket `session_start` / `session_stop` / `status` 请求与响应 |
| [`pairing.schema.json`](../packages/protocol-schemas/pairing.schema.json) | 6 位 PIN 配对请求响应及 `GET /api/v1/status`（含 `license_key` 下发） |
| [`clipboard.schema.json`](../packages/protocol-schemas/clipboard.schema.json) | WebSocket `clipboard_sync`（文本 / HTTP Blob 图片引用）、`clipboard_ack`、`ping`/`pong`/`error` |
| [`file-upload.schema.json`](../packages/protocol-schemas/file-upload.schema.json) | Multipart 文件上传响应与 Blob 上传响应 |
| [`keymap.schema.json`](../packages/protocol-schemas/keymap.schema.json) | M2 遗留参考 Schema（Windows 本地键位模块已于 M3 移除；Mac B2 使用 `mac_input_config.json`） |
| [`license.schema.json`](../packages/protocol-schemas/license.schema.json) | 单行文本 License Key（`SUNDECK1.<payload_b64>.<sig_b64>`）与解码 Payload 结构 |
