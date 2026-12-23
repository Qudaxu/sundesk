# SunDeck 第 2 代协议（G2）

本节与 [G2 Schema](../packages/protocol-schemas/g2/) 是 [#11](baseline/archive/issue-11-r3.txt) 的冻结约定。下方 beta 存档仅沿用基础传输、IPC、凭据保护、剪贴板防循环、Blob、四位审批及签名格式。旧授权下发、远程写入范围、文件接口和可选门控全部失效。未完成双端验证前禁止分发中间版本。

## 先探测再配对或恢复连接

沿用 HTTPS/WSS 与路径前缀。新配对先按配对串固定指纹或手输首次信任，重连必须核对已绑定指纹。仅允许无凭据、无请求体的 `GET /api/v1/protocol`，成功返回 HTTP 200。

```json
{"protocol_version":"v1","generation":2,"features":["host_license","session_owner","fs"]}
```

特性集合须完整、无重复，顺序不限。其余请求（含 PIN 配对和 WS Upgrade）必须带唯一的 `X-SunDeck-Generation: 2`，按大小写无关的头名提取，规范化后仅校验该头。先判代际，再鉴权和解析业务体。除探测与配对外均须 Bearer。未知字段按各端点指定定义拒绝，禁止用其他消息类型兜底。

| 双端组合 | 首次配对与重连 |
|---|---|
| 同为 G2 | 探测成功再发送 PIN 或使用现有凭据，核实 server_id 后发送业务数据 |
| Windows 先升级 | 旧 Mac 不识别探测（如 404）或特性不全，Windows 提示升级 Mac，不尝试旧配对 |
| Mac 先升级 | 代际头缺失或不匹配，Mac 返回 400 PROTO_UNSUPPORTED_VERSION 并在本机提示升级控制伴侣 |
| 超时、证书不符 | 分别提示重试或核对身份，权益未知，停止业务，禁止降级 |
| 旧版或单端回退 | beta 样例仅供回归。混版按上两种升级路径处理，保留配对、文件和可恢复旧码，再升级后重探 |

## 权益与激活

`POST /api/v1/pair` 使用 PairRequest / PairResponse。`GET /api/v1/status` 返回 ServerStatusResponse。两者与 WSS remote_state_sync.state 一律包含 server_id、完整 capabilities 及下表字段。能力位不能代替逐次鉴权。未知状态只在本地表示。

| license_tier | trial_days_remaining | trial_expires_at |
|---|---|---|
| trial | 首次启动起 7 天，剩余时间按天向上取整 1–7 | Unix 秒 |
| expired | 0 | 原截止秒 |
| pro | 0 | null |

仅 `POST /api/v1/license/activate` 的请求体允许原码，传入 server_id、license_key。锁定已核实的 Mac，基座独立验签、验期、拒绝降级并原子存储。成功返回 200 ServerStatusResponse，变更时广播 license_changed。同码幂等，断线先重查状态。禁止回显、记录原码。失败保留原授权，指定目标成功回读前不清理唯一旧码。

## 会话关联与补查

控制伴侣发送 WS session_intent，包含 server_id、client_id、单次 session_id。基座比对凭据并独立核实 Sunshine UUID 和真实串流，发送 session_state。意图、同名、在线均不能证明归属。仅 confirmed 的唯一所有者可双向收发剪贴板及携带 session_id 写入 keymap_mode、keymap_paused、display_scale_mode。重连待确认期间停用，暂停不跨会话。

收回先停数据，保留配对。无法证明结束时返回 unknown，提示手动核对。确证后才发送 session_terminated_by_host。重连通过 `GET /api/v1/session/<session_id>` 读取相同身份的 session_state，ended + host_reclaim 才报告已确认结束，丢弃旧会话事件。已认证的主机状态在数据访问被收回期间包含 remote_data_paused，供伴侣显示数据已停止和手动核对画面的说明。详见[实测范围](baseline/stream-matrix.md)，未验证时不自动接管、关窗或锁屏。

## 指定目录与普通文件

[fs.schema.json](../packages/protocol-schemas/g2/fs.schema.json) 按下表选定义。前缀 `/api/v1/fs/`。仅显式授权的 custom_folder，未设置或旧配对无授权返回空根。路径为根下相对路径，空串仅表示列表起点。虚拟根不可写。逐级拒绝符号链接、逃逸和敏感目录，含基座数据、钥匙串、SSH、GnuPG、AWS。

| 方法与路径 | 请求 | 成功响应 |
|---|---|---|
| GET roots | 无 | Roots |
| POST list | List | Entries，可列出超限项 |
| POST stat-batch | StatBatch | Entries，按请求顺序 |
| POST mkdir | Mkdir | Entry |
| POST download | Download | application/octet-stream，Content-Length 与 revision 对应的长度一致 |
| POST upload | X-SunDeck-Metadata 为 Upload 的 UTF-8 JSON 经无填充 base64url 编码，正文为原始字节。对预检确认空闲或用户已核对的新名称附 X-SunDeck-Require-Absent: 1，提交时若同名出现则返回 FS_CONFLICT | Receipt，completed |

双向取协商较小值，上限含 4 GiB。请求、流和提交复核权限。到期保护已有画面与已接纳且开传的单文件，拒绝准备、排队、待确认及新操作。收回、撤权或范围收窄优先，取消流、删除临时文件、清空视图。下载前后核对源身份、大小与修改时间。上传边写边验长度和 SHA-256。预检空间，同目录临时写后原子提交。默认保留两者。编号预览的目标已存在时重新进入待确认。协议保留带 revision 的明确覆盖请求。Mac 上传目前拒绝覆盖。Windows 下载在支持事务的 NTFS 上可按经确认的本地版本覆盖单个普通文件。仅在本地复核目标版本，下载请求只传远端源版本。目标已变化时重新确认，不支持安全覆盖时可保留两者或跳过。共享根或授权发生变化时，基座通过已认证 WSS 向受影响设备发送 `file_access_changed`（包含 `server_id`），控制伴侣清空该设备的过期文件视图并重新取根。视频状态变化不触发此消息。跳过在本地记录 skipped 回执，无网络写入。失败从头重试。旧 files 路由、file_offer 和 file_transfer_ack 停用，保留剪贴板 Blob。

## 错误与复跑

沿用 ok=false 和 error 对象。400 PROTO_BAD_REQUEST 表示格式错误。422 LICENSE_KEY_INVALID、409 LICENSE_TARGET_MISMATCH、500 LICENSE_STORAGE_FAILED 分别提示换码、核对 Mac、检查存储。403 FS_PATH_FORBIDDEN、FS_TCC_PERMISSION_REQUIRED、LICENSE_PRO_REQUIRED、SESSION_NOT_OWNER 分别提示返回共享根、修复权限、激活、核对会话。409 FS_SOURCE_CHANGED 或 FS_CONFLICT 须刷新重选。其余通用错误见旧注册表。

在仓库根运行 `uv run --with jsonschema==4.26.0 scripts/verify-protocol.py`。macOS 27.2.1 arm64 离线复核 19 个 Schema、全部引用与 [59 个正反样例](../packages/protocol-schemas/samples/)。模拟密钥仅测格式。样例验证消息形状，时序、加密、授权执行、磁盘和真实传输另需双端回归。冻结版本以首次引入 g2/protocol.schema.json 的提交为准。

## 可选实验通道：原生 0ms 本地硬件光标（`/api/v1/cursor/ws`）

在不改变冻结 G2 `GET /api/v1/protocol`（`generation: 2`、`features: ["host_license", "session_owner", "fs"]`）与 `remote-control.schema.json` 写入白名单的前提下，可选新增独立认证 WSS 端点 **`GET /api/v1/cursor/ws`**，消息体定义见 [g2/cursor.schema.json](../packages/protocol-schemas/g2/cursor.schema.json)：

- **鉴权与代际**：必须携带唯一的 `X-SunDeck-Generation: 2`、`Authorization: Bearer <token>` 并通过已绑定 `cert_sha256` TLS Pinning 校验。单帧与分片累计上限独立限制为 `128 KiB`。
- **精确混版降级语义**：**仅 `/api/v1/cursor/ws` 返回 HTTP `404`** 时，控制伴侣静默禁用本地光标同步（不重试、不影响配对或主控制通道）。探测 `404`、证书错误、`401`/`403`、超时或协议错误均按既有错误语义处理。
- **双通道隔离**：`control` 与 `cursor` WebSocket 独立管理，仅同类型连接互相替换；`cursor` 通道关闭/替换/拒绝/租约过期**严禁**触发主控制通道 `1008` 撤销配对逻辑，也不得使已确认会话失效。
- **两阶段租约与压缩格式**：客户端须先 `cursor_prepare` → 服务端返回 `cursor_prepare_ack`（不隐藏宿主机光标）→ 客户端确认目标 Moonlight 窗口、本地光标、`SunDeckCursorHelper.exe` 与首帧位图全部就绪后发送 `cursor_ready` → 服务端返回 `cursor_activated` 并开始隐身。客户端每 `1.5s` 发送 `cursor_lease_renew`（双端单调时钟 TTL `5s`）。位图压缩固定采用 **RFC 1951 raw DEFLATE**（与 Apple `COMPRESSION_ZLIB` 及 `boost::beast::zlib` 互通），禁止混用 RFC 1950 zlib 头；解压输出上限 `65,536` 字节（最大 `128×128` 32bpp）。
- **隐私与可见性区分**：绝不通过主控制通道 `broadcast()` 下发光标数据，仅单播给绑定 `(control_connection_id, cursor_connection_id, client_id, session_id, session_epoch)` 的唯一租约持有者。`host_cursor_visibility` 严格区分应用隐藏与 SunDeck 主动隐身（未知时传 `unknown`，绝不把主动 `SLSObscureCursor` 报成 `app_hidden`）。

---

# 历史存档 · beta 跨端通信与本地 IPC 协议规范

> **版本**: `v1`（含 V1.0 增量扩展：远程控制与状态同步、Mac → Win 双向文件下发；Draft 2020-12 Schema 对齐）  
> **参考依据**: [SunDeck_PRD.md](./SunDeck_PRD.md) 第 6 节、[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md) Phase 1  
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
    "file_download": true,
    "remote_control": true,
    "dynamic_hidpi": true,
    "uu_office_keymap": true,
    "max_clipboard_image_bytes": 10485760,
    "max_upload_file_bytes": 4294967296,
    "max_download_file_bytes": 4294967296
  },
  "network_profile": {
    "remote_access_enabled": true,
    "tailscale_host": "100.100.1.2",
    "lan_hosts": ["192.168.3.72"],
    "public_ipv6_hosts": []
  }
}
```
> `token` 为 **256-bit 随机串**（64 位 Hex 或 URL-safe Base64）。Windows 端须通过 DPAPI（`CryptProtectData`）加密落盘；Mac 服务端仅持久化 `SHA-256(token)`，禁止明文存储与日志打印。若 Mac 端已激活授权，`license_key` 下发已签名的 `SUNDECK1.<payload_b64>.<sig_b64>` 原件，未激活时为 `null`。
> V1.0 兼容性说明：`capabilities` 中的 5 个 V1.0 增量字段与 `network_profile` 均在 `pairing.schema.json` 中保持向后兼容可选；其中 `network_profile` 用于在配对/状态刷新时向 Windows 端同步 Mac 是否已开启外出跨网能力（`remote_access_enabled`）及备用地址（`lan_hosts` / `tailscale_host` / `public_ipv6_hosts`），支撑“Windows 探测优先继承跨网状态”与“局域网 ↔ 外出跨网无缝地址漫游”。

#### (2) `DELETE /api/v1/pair`（需要 `Authorization: Bearer <token>`）
- 语义：撤销当前持有 Token 的设备授权，立即断开其 WebSocket 连接。
- 响应（HTTP `200 OK`）：`{ "ok": true }`。

#### (3) `GET /api/v1/status`（需要 `Authorization: Bearer <token>`）
- 响应（HTTP `200 OK`）：返回服务端版本、配对状态、虚拟屏是否激活、已签名 `license_key` 原件（未激活为 `null`）及授权能力摘要（见 `pairing.schema.json#/$defs/ServerStatusResponse`）。

### 3.4 Sunshine 4 位 PIN 代配对代理接口（Phase 3 增量）

Schema 定义见 [`sunshine-pair.schema.json`](../packages/protocol-schemas/sunshine-pair.schema.json)。

#### `POST /api/v1/sunshine/pair`（需要 `Authorization: Bearer <token>`）
- 语义：由已配对的 Windows 控制端生成 4 位 PIN，通过官方 `Moonlight.exe pair --pin` 发起配对，并将同一 PIN 经 TLS + Bearer 通道提交至 Mac 端。Mac SunDeck 调用本机官方 Sunshine REST API：新版先 `GET https://127.0.0.1:47990/api/pin` 获取最新待审批请求，再提交 `pairing_id`、`pin` 与 `name`；旧版不支持该查询时回退为仅提交 `pin` 与 `name`。每次只审批一个请求，全程不暴露 Sunshine 管理凭据给远端，也不需要用户手动打开 Sunshine Web UI。
- 请求体：
```json
{
  "pin": "1234",
  "client_name": "DESKTOP-WORK"
}
```
- 成功响应（HTTP `200 OK`）：
```json
{
  "ok": true
}
```
- 失败响应（遵循 `common-error.schema.json#/$defs/ErrorResponse`）：
  - `400 Bad Request`（`PROTO_BAD_REQUEST`）：PIN 非 4 位数字或 `client_name` 为空；
  - `401 Unauthorized`（`AUTH_TOKEN_MISSING` / `AUTH_TOKEN_INVALID` / `AUTH_TOKEN_REVOKED`）：Bearer 鉴权失败；
  - `502 Bad Gateway` / `503 Service Unavailable`（`CONTROL_APPLY_FAILED`）：本机 Keychain 尚无 Sunshine 凭据、Sunshine 未运行或 Sunshine `/api/pin` 拒绝该 PIN（`retryable` 按场景置位，错误信息严禁泄露凭据或 PIN）。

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

## 7. WebSocket 远程控制指令与状态同步协议（V1.0 新增）

复用既有加密 WebSocket 通道 `wss://<host>:48100/api/v1/ws`（强制 TLS 1.2+、`cert_sha256` 严格 Pinning 与 `Authorization: Bearer <token>` 鉴权），使 Windows 端右上角悬浮控制坞及主控台能够实时查询、修改并同步 Mac 被控端的键位、光标、防休眠与虚拟屏缩放状态。

完整 Schema 定义见 [`remote-control.schema.json`](../packages/protocol-schemas/remote-control.schema.json)，全量 WebSocket 帧合集见 [`ws-envelope.schema.json`](../packages/protocol-schemas/ws-envelope.schema.json)。

### 7.1 交互时序与主动同步规则

```mermaid
sequenceDiagram
    participant Win as SunDeck Win App (悬浮控制坞)
    participant Mac as SunDeck Mac App (:48100)
    Win->>Mac: WSS Upgrade /api/v1/ws (Bearer + Cert Pinning)
    Mac-->>Win: remote_state_sync {status: "sync", reason: "initial_sync", state}
    Win->>Mac: remote_control_request {request_id, action: "update", changes: {keymap_mode: "mac_physical"}}
    alt 校验通过（授权/权限/虚拟屏状态均满足）
        Mac->>Mac: 调用 MacInputInterceptor / PowerAssertionManager / VirtualDisplayManager
        Mac-->>Win: remote_state_sync {request_id, status: "applied", reason: "control_request", state}
        Note over Mac: 若有其他在线控制端，同步广播 {request_id: null, status: "sync", reason: "host_changed"}
    else 严格门控或前置条件不满足
        Mac-->>Win: remote_state_sync {request_id, status: "rejected", rejected_fields, error, state}
        Win->>Win: 以回传的权威 state 立即回滚 UI 并提示原因
    end
    Note over Mac: Mac 本机通过菜单栏 / Ctrl+Alt+K / session_start / 授权变化修改状态
    Mac-->>Win: 主动广播 remote_state_sync {request_id: null, status: "sync", reason: "host_changed|session_changed|license_changed"}
```

### 7.2 `remote_control_request`（Win → Mac）

支持两种 `action`：
- `get_state`：显式拉取 Mac 当前完整状态快照（不可携带 `changes`）。
- `update`：原子提交一个或多个可控字段变更（`changes` 至少包含 1 个字段，禁止未知字段）。

#### (1) 查询请求示例
```json
{
  "type": "remote_control_request",
  "request_id": "550e8400-e29b-41d4-a716-446655440100",
  "action": "get_state",
  "timestamp": 1733100000
}
```

#### (2) 修改请求示例
```json
{
  "type": "remote_control_request",
  "request_id": "550e8400-e29b-41d4-a716-446655440101",
  "action": "update",
  "changes": {
    "keymap_mode": "uu_office",
    "keymap_paused": false,
    "cursor_guard_enabled": true,
    "prevent_sleep_enabled": true,
    "display_scale_mode": "hidpi_2x"
  },
  "timestamp": 1733100005
}
```

可控字段语义映射表：

| `changes` 字段 | 类型 / 枚举 | Mac 端映射模块与行为 | 严格 Free 门控（`SUNDECK_ENFORCE_LICENSE=1`） |
| :--- | :--- | :--- | :--- |
| `keymap_mode` | `"uu_office" \| "mac_physical" \| "bypass"` | `MacInputInterceptor.setMode(_:)`（切模式前自动调用 `releaseAllSyntheticKeys()`） | 请求 `"uu_office"` 时拒绝，返回 `LICENSE_PRO_REQUIRED`；允许 `"mac_physical"` 与 `"bypass"` |
| `keymap_paused` | `boolean` | `MacInputInterceptor.setPaused(_:)`（暂停时立即释放全部合成按键） | 免费可用 |
| `cursor_guard_enabled` | `boolean` | `MacInputInterceptor.setCursorGuard(_:)` | 免费可用 |
| `terminal_bypass_enabled` | `boolean` | `MacInputInterceptor.setTerminalBypass(_:)` | 免费可用 |
| `prevent_sleep_enabled` | `boolean` | `PowerAssertionManager.setIdleKeepAwake(_:)`（控制空闲防休眠开关；活跃串流会话级断言仍由 `session_start`/`session_stop` 自动管理） | 免费可用 |
| `display_scale_mode` | `"auto" \| "hidpi_3x" \| "hidpi_2x" \| "hidpi_1_5x" \| "hidpi_1_25x" \| "native_1x"` | `VirtualDisplayManager` 在活跃虚拟屏上原地动态重算并切换 HiDPI 逻辑分辨率（无需断开 Sunshine） | 请求非 `"native_1x"` 的动态 HiDPI 缩放时拒绝，返回 `LICENSE_PRO_REQUIRED`；无活跃串流虚拟屏时返回 `CONTROL_DISPLAY_NOT_ACTIVE` |
| `clipboard_sync_enabled` | `boolean` | `SyncServer.setClipboardSyncEnabled(_:)` | 免费可用（图片剪贴板仍受 `capabilities.clipboard_image` 独立门控） |

### 7.3 `remote_state_sync`（Mac → Win 主动广播 & 请求回执）

#### (1) 成功应用回执示例（`status: "applied"`）
```json
{
  "type": "remote_state_sync",
  "request_id": "550e8400-e29b-41d4-a716-446655440101",
  "status": "applied",
  "reason": "control_request",
  "timestamp": 1733100005,
  "state": {
    "keymap_mode": "uu_office",
    "keymap_paused": false,
    "cursor_guard_enabled": true,
    "terminal_bypass_enabled": true,
    "input_engine_ready": true,
    "accessibility_granted": true,
    "prevent_sleep_enabled": true,
    "session_power_assertion_active": true,
    "clipboard_sync_enabled": true,
    "display_scale_mode": "hidpi_2x",
    "virtual_display": {
      "active": true,
      "is_standby": false,
      "display_id": 4,
      "logical_width": 1280,
      "logical_height": 800,
      "physical_width": 2560,
      "physical_height": 1600,
      "hidpi": true,
      "refresh_rate": 120,
      "available_scale_modes": ["auto", "hidpi_2x", "hidpi_1_5x", "hidpi_1_25x", "native_1x"],
      "app_name": "Desktop"
    },
    "license_tier": "pro",
    "strict_gate_enforced": false,
    "capabilities": {
      "clipboard_text": true,
      "clipboard_image": true,
      "file_upload": true,
      "file_download": true,
      "remote_control": true,
      "dynamic_hidpi": true,
      "uu_office_keymap": true,
      "max_clipboard_image_bytes": 10485760,
      "max_upload_file_bytes": 4294967296,
      "max_download_file_bytes": 4294967296
    }
  },
  "rejected_fields": [],
  "error": null
}
```

#### (2) 严格 Free 门控拒绝回执示例（`status: "rejected"`）
```json
{
  "type": "remote_state_sync",
  "request_id": "550e8400-e29b-41d4-a716-446655440102",
  "status": "rejected",
  "reason": "control_request",
  "timestamp": 1733100010,
  "state": {
    "keymap_mode": "mac_physical",
    "keymap_paused": false,
    "cursor_guard_enabled": true,
    "terminal_bypass_enabled": true,
    "input_engine_ready": true,
    "accessibility_granted": true,
    "prevent_sleep_enabled": false,
    "session_power_assertion_active": true,
    "clipboard_sync_enabled": true,
    "display_scale_mode": "native_1x",
    "virtual_display": {
      "active": true,
      "is_standby": false,
      "display_id": 4,
      "logical_width": 1920,
      "logical_height": 1080,
      "physical_width": 1920,
      "physical_height": 1080,
      "hidpi": false,
      "refresh_rate": 60,
      "available_scale_modes": ["native_1x"],
      "app_name": "Desktop"
    },
    "license_tier": "free",
    "strict_gate_enforced": true,
    "capabilities": {
      "clipboard_text": true,
      "clipboard_image": false,
      "file_upload": false,
      "file_download": false,
      "remote_control": true,
      "dynamic_hidpi": false,
      "uu_office_keymap": false,
      "max_clipboard_image_bytes": 10485760,
      "max_upload_file_bytes": 4294967296,
      "max_download_file_bytes": 4294967296
    }
  },
  "rejected_fields": ["keymap_mode"],
  "error": {
    "code": "LICENSE_PRO_REQUIRED",
    "message": "UU Office keymap mode requires an active SunDeck Pro license when strict licensing is enforced.",
    "retryable": false,
    "details": {
      "field": "keymap_mode",
      "requested_value": "uu_office",
      "required_tier": "pro"
    }
  }
}
```

### 7.4 原子校验与边界约定
1. **原子预校验（All-or-Nothing）**：单次 `remote_control_request(action: "update")` 包含多个字段时，Mac 端必须先完成全部字段的授权门控、合法性与前置状态校验；任一字段不通过则**整体拒绝**（不留下半修改状态），在 `rejected_fields` 中列出全部被拒字段名，并附带当前权威 `state` 供 Windows 端立即对齐。
2. **辅助功能未授权降级**：若 Mac 端 `accessibility_granted == false`，仍允许持久化 `keymap_mode` / `keymap_paused` / `cursor_guard_enabled` 偏好设置并返回 `status: "applied"`，同时在 `state` 中如实上报 `accessibility_granted: false`、`input_engine_ready: false`，由 Windows 控制坞展示温和提示（“需在 Mac 开启键盘顺手权限后生效”）。
3. **连接即同步**：客户端完成 `/api/v1/ws` 升级握手后，Mac 服务端立即主动下发一条 `reason: "initial_sync"` 的 `remote_state_sync`，确保控制坞冷启动零延迟拿到准确状态。

---

## 8. Mac → Win 双向文件下发协议（V1.0 新增）

为实现零新开端口、零 Windows 防火墙配置的 **Mac → Windows** 文件传输，本协议复用现有已建立的 **WSS + HTTPS（TLS 1.2+、Bearer Token、严格 `cert_sha256` Pinning）**通道，采用 **“WS 下行推送 `file_offer` + HTTP `GET` 流式拉取 + WS 回执 `file_transfer_ack`”** 架构。

完整 Schema 定义见 [`file-transfer.schema.json`](../packages/protocol-schemas/file-transfer.schema.json)。

### 8.1 传输时序

```mermaid
sequenceDiagram
    participant Mac as SunDeck Mac App (:48100)
    participant Win as SunDeck Win App
    Mac->>Mac: 校验 Pro 能力与 <= 4 GiB，流式计算原文件 SHA-256（不复制大文件）
    Mac->>Mac: 生成短期一次性 transfer_id（默认 TTL 300s），绑定只读源路径
    Mac-->>Win: WSS file_offer {transfer_id, file_name, size_bytes, sha256, download_url, expires_at}
    Win->>Win: 安全文件名清洗 + 磁盘空间预检（GetDiskFreeSpaceExW）
    Win-->>Mac: WSS file_transfer_ack {transfer_id, status: "accepted"}
    Win->>Mac: HTTPS GET /api/v1/files/download/<transfer_id> (Authorization: Bearer <token>)
    Mac-->>Win: 200 OK (Content-Length + 流式读取原文件 64 KiB 分块发送)
    loop 节流进度上报（约每 500ms 或 5%）
        Win-->>Mac: WSS file_transfer_ack {transfer_id, status: "downloading", transferred_bytes, total_bytes}
    end
    Win->>Win: 落盘 .sundeck-download-<id>.tmp -> 校验 SHA-256 -> 同名递增编号 -> MoveFileExW 原子提交
    Win-->>Mac: WSS file_transfer_ack {transfer_id, status: "completed", saved_name}
    Mac->>Mac: 立即销毁 transfer_id 令牌并释放源路径引用
```

### 8.2 WS 下行消息 `file_offer`（Mac → Win）

```json
{
  "type": "file_offer",
  "transfer_id": "550e8400-e29b-41d4-a716-446655440201",
  "file_name": "项目方案 v2.pdf",
  "size_bytes": 52428800,
  "sha256": "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae",
  "mime": "application/pdf",
  "download_url": "/api/v1/files/download/550e8400-e29b-41d4-a716-446655440201",
  "expires_at": 1733100300,
  "timestamp": 1733100000,
  "origin_device_id": "7c9e6679-7425-40de-944b-e07fc1f90ae7",
  "auto_accept_hint": true
}
```

字段约束：
- `transfer_id`：UUID v4，单次发送唯一标识，同时构成下载路径末段。
- `file_name`：Mac 发送前清洗过的纯文件名（`1..255` 字节，禁止包含 `/`、`\`、`..`、NUL 或 ASCII 控制字符）。
- `size_bytes`：`0` 至 `4294967296`（`4 GiB`，与 Win → Mac 上传上限完全对齐）。
- `sha256`：64 位小写十六进制字符串，由 Mac 端流式预计算。
- `download_url`：固定相对路径格式 `/api/v1/files/download/<transfer_id>`，客户端须拼接已配对且经过严格证书 Pinning 的 Mac `https://<host>:<port>` 基址，**严禁跟随任意外部 URL 或 HTTP 重定向**。
- `expires_at`：Unix Epoch 秒级整数（默认签发时间 + `300` 秒）。若下载流在过期前已成功建立，Mac 服务端保持该传输流有效直至传输完成或连接断开，避免大文件传输中途因 TTL 被误杀。

### 8.3 WS 状态回执消息 `file_transfer_ack`（Win → Mac 为主；`cancelled` 可双向）

```json
{
  "type": "file_transfer_ack",
  "transfer_id": "550e8400-e29b-41d4-a716-446655440201",
  "status": "completed",
  "transferred_bytes": 52428800,
  "total_bytes": 52428800,
  "saved_name": "项目方案 v2 (1).pdf",
  "timestamp": 1733100012,
  "error": null
}
```

`status` 语义：
- `accepted`：Windows 端已通过文件名与磁盘空间校验，准备发起 HTTP 下载。
- `downloading`：节流进度回执（必填 `transferred_bytes`、`total_bytes`），供 Mac 菜单栏 Popover 实时展示发送进度。
- `completed`：Windows 端已完成下载、SHA-256 校验与原子重命名（必填 `saved_name`；不回传完整本机目录路径以减少隐私暴露）。Mac 收到后立即注销 `transfer_id`。
- `rejected`：Windows 端拒绝接收（必填 `error`，如 `FILE_INVALID_FILENAME`、`FILE_TOO_LARGE`、`FILE_INSUFFICIENT_SPACE`、`LICENSE_PRO_REQUIRED`）。
- `failed`：下载或校验失败（必填 `error`，如 `FILE_HASH_MISMATCH`、`FILE_OFFER_EXPIRED`、`FILE_IO_ERROR`）。
- `cancelled`：任一端主动取消传输；Mac 收到或发出后立即注销 `transfer_id`。

### 8.4 HTTP 流式下载接口 `GET /api/v1/files/download/<transfer_id>`

- **鉴权与门控**：
  - 必须携带有效 `Authorization: Bearer <token>`（缺失/无效/已撤销返回 HTTP `401`）。
  - 在 `SUNDECK_ENFORCE_LICENSE=1` 严格门控下，若 `capabilities.file_download == false`（Free 层级），返回 HTTP `403 LICENSE_PRO_REQUIRED`。
  - 若 `transfer_id` 绑定了目标 `client_id`，仅允许该已配对设备拉取；否则对任意已配对且在线的接收设备校验。
- **一次性 / 短期令牌状态机与清理**：
  - 状态迁移：`offered` → `streaming` → `consumed`（或 `expired` / `cancelled`）。
  - 校验失败处理：UUID 格式错误返回 `400 PROTO_BAD_REQUEST`；未找到或已销毁返回 `404 FILE_OFFER_NOT_FOUND`；已过 `expires_at` 返回 `410 FILE_OFFER_EXPIRED` 并立即清理；已取消返回 `410 FILE_OFFER_CANCELLED`。
  - 容错与单次清理：同一 `transfer_id` 禁止并发重复下载；若下载因短暂网络抖动中途断开且尚未过 `expires_at`，允许在有效期内最多重试 2 次；一旦 HTTP 响应完整发完（或收到 `file_transfer_ack(status: "completed")` / `"cancelled"`），Mac 服务端**立即销毁内存令牌与源路径映射**；后台定时器每 60 秒清理所有过期未消费条目。
- **零复制流式读取（`O(1)` 内存）**：
  - Mac 服务端直接以只读模式打开原始文件路径，按 `64 KiB` 分块流式写出，绝不将大文件复制到临时目录或整体载入内存。
  - 发起流式响应前校验原文件仍存在、为普通文件、可读且体积 `<= 4294967296` 字节；若源文件被删除或不可读返回 HTTP `500 FILE_SOURCE_UNREADABLE`。
- **成功响应头（HTTP `200 OK`）**：
  - `Content-Type: application/octet-stream`
  - `Content-Length: <size_bytes>`
  - `Content-Disposition: attachment; filename="download.bin"; filename*=UTF-8''<percent_encoded_file_name>`
  - `X-Transfer-Id: <transfer_id>`
  - `X-File-Name: <URL Percent-Encoded UTF-8 纯文件名>`
  - `X-File-SHA256: <64 位小写 Hex>`
  - `X-File-Size: <size_bytes>`
  - `Cache-Control: no-store`
  - `X-Content-Type-Options: nosniff`

### 8.5 Windows 端安全文件名与路径遍历防护规则
1. **双端路径遍历硬拦截**：`file_name` 若为空、超过 255 字节、包含 `/`、`\`、`..`、NUL 或 `0x00–0x1F` 控制字符，Mac 端禁止签发、Windows 端直接以 `FILE_INVALID_FILENAME` 拒绝。
2. **Windows 平台特殊名称清洗**：Windows 端在通过路径遍历检查后，对 Windows 非法字符（`< > : " | ? *`）替换为 `_`，去除首尾空白及末尾 `.`；若主文件名（忽略扩展名与大小写）命中 Windows 保留设备名（`CON`、`PRN`、`AUX`、`NUL`、`COM1–COM9`、`LPT1–LPT9`），自动加前缀 `_`（如 `_CON.txt`）。最终落盘前须二次断言目标规范化路径严格位于 `%USERPROFILE%\Downloads\SunDeckInbox\` 目录内。
3. **原子落盘与不覆盖**：下载流写入同目录 `.sundeck-download-<transfer_id>.tmp` 并用 `libsodium` 增量计算 SHA-256；流结束比对实际字节数与 `sha256`，任一不符立即删除 `.tmp` 并回传 `FILE_HASH_MISMATCH`；校验通过后按 `stem (1).ext`、`stem (2).ext` 规则避让同名文件并通过 `MoveFileExW(..., MOVEFILE_WRITE_THROUGH)`（不带覆盖标志）原子提交。

---

## 9. 统一错误码注册表

所有错误码均同步定义于 [`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json)。

| 错误码 | HTTP 状态码 | 适用通道 | 可重试 | 含义与客户端建议处理 |
| :--- | :---: | :--- | :---: | :--- |
| `IPC_INVALID_REQUEST` | - | Unix Socket | 否 | JSON 格式或字段校验失败，检查 CLI 构造逻辑 |
| `IPC_MISSING_ENV` | - | Unix Socket | 否 | 缺少必需的 Sunshine 环境变量（如 `SUNSHINE_CLIENT_WIDTH`） |
| `IPC_DISPLAY_CREATE_FAILED` | - | Unix Socket | 是 | `CGVirtualDisplay` 创建或模式应用失败，查看 Mac 日志 |
| `IPC_DISPLAY_NOT_ACTIVE` | - | Unix Socket | 否 | `session_stop` 时当前无活跃虚拟屏（幂等可忽略） |
| `IPC_PERMISSION_DENIED` | `403` | Unix Socket / HTTP | 否 | 缺少必要系统权限（或兼容 M4 旧版门控错误） |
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
| `FILE_INVALID_FILENAME` | `400` | HTTP Upload / Download / WS Ack | 否 | 文件名解码失败或包含非法路径遍历字符 |
| `FILE_MISSING_HEADER` | `400` | HTTP Upload | 否 | 缺少 `X-File-Name` 或 `X-File-SHA256` |
| `FILE_HASH_MISMATCH` | `422` | HTTP Upload / Download / WS Ack | 是 | 流式落盘校验失败（已清理 `.tmp`），提示用户重试传输 |
| `FILE_TOO_LARGE` | `413` | HTTP Upload / Download / WS Ack | 否 | 文件体积超过单文件上限（默认 4 GiB） |
| `FILE_INSUFFICIENT_SPACE` | `507` | HTTP Upload / WS Ack | 否 | 目标端磁盘可用空间不足 |
| `FILE_IO_ERROR` | `500` | HTTP Upload / Download / WS Ack | 是 | 磁盘读写或原子重命名失败 |
| `FILE_OFFER_NOT_FOUND` | `404` | HTTP Download | 否 | `transfer_id` 不存在、未授权给当前设备或已下载清理 |
| `FILE_OFFER_EXPIRED` | `410` | HTTP Download / WS Ack | 否 | 下载令牌已超过 `expires_at`（默认 5 分钟），需在 Mac 端重新发送 |
| `FILE_OFFER_CANCELLED` | `410` | HTTP Download / WS Ack | 否 | 发送方已取消该文件传输 |
| `FILE_SOURCE_UNREADABLE` | `500` | HTTP Download | 否 | Mac 端源文件已被移动、删除或无读取权限 |
| `LICENSE_PRO_REQUIRED` | `403` | HTTP / WS Remote Control / File | 否 | 严格授权门控（`SUNDECK_ENFORCE_LICENSE=1`）已开启，该功能需激活 SunDeck Pro |
| `CONTROL_UNSUPPORTED_FIELD` | `400` | WS Remote Control | 否 | `remote_control_request` 包含不支持的控制字段或枚举值 |
| `CONTROL_DISPLAY_NOT_ACTIVE` | `409` | WS Remote Control | 是 | 当前无活跃串流虚拟屏（未连接或处于待机屏），无法切换动态缩放档位 |
| `CONTROL_APPLY_FAILED` | `500` | WS Remote Control | 是 | Mac 端执行控制指令失败（如虚拟屏模式应用异常或电源断言失败） |
| `PROTO_BAD_REQUEST` | `400` | HTTP / WS | 否 | 请求 JSON 无法解析或违反 Schema 约束 |
| `PROTO_UNSUPPORTED_VERSION` | `400` | HTTP / WS | 否 | 协议版本不兼容 |
| `PROTO_INTERNAL_ERROR` | `500` | HTTP / WS | 是 | 服务端未预期内部异常 |

---

## 10. 关联 JSON Schema 索引

| Schema 文件 | 覆盖范围 |
| :--- | :--- |
| [`common-error.schema.json`](../packages/protocol-schemas/common-error.schema.json) | 统一错误码枚举与 `ErrorResponse` 结构 |
| [`ipc.schema.json`](../packages/protocol-schemas/ipc.schema.json) | Unix Socket `session_start` / `session_stop` / `status` 请求与响应 |
| [`pairing.schema.json`](../packages/protocol-schemas/pairing.schema.json) | 6 位 PIN 配对请求响应及 `GET /api/v1/status`（含 `license_key` 与 V1.0 `capabilities`） |
| [`clipboard.schema.json`](../packages/protocol-schemas/clipboard.schema.json) | WebSocket `clipboard_sync`（文本 / HTTP Blob 图片引用）、`clipboard_ack`、`ping`/`pong`/`error` |
| [`remote-control.schema.json`](../packages/protocol-schemas/remote-control.schema.json) | WebSocket `remote_control_request`（查询/修改）与 `remote_state_sync`（广播/回执/拒绝） |
| [`file-transfer.schema.json`](../packages/protocol-schemas/file-transfer.schema.json) | WebSocket `file_offer` 与 `file_transfer_ack`（配合 `GET /api/v1/files/download/<transfer_id>`） |
| [`ws-envelope.schema.json`](../packages/protocol-schemas/ws-envelope.schema.json) | 统一 WebSocket 全量帧合集（`clipboard` + `remote-control` + `file-transfer`） |
| [`file-upload.schema.json`](../packages/protocol-schemas/file-upload.schema.json) | Multipart 文件上传响应与 Blob 上传响应 |
| [`keymap.schema.json`](../packages/protocol-schemas/keymap.schema.json) | M2 遗留参考 Schema（Windows 本地键位模块已于 M3 移除；Mac B2 使用 `mac_input_config.json`） |
| [`license.schema.json`](../packages/protocol-schemas/license.schema.json) | 单行文本 License Key（`SUNDECK1.<payload_b64>.<sig_b64>`）与解码 Payload 结构 |
