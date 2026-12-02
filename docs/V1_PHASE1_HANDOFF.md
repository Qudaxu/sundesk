# SunDeck V1.0 Phase 1 验收与冻结交接清单（Design & Spec Freeze）

> **阶段**：Phase 1 — 产品交互定稿与协议增量设计  
> **状态**：✅ **已全部确认并正式冻结（Phase 1 Frozen）** — 可随时解冻进入 **Phase 2（双向文件传输 + 右上角悬浮控制坞 + 遥控闭环）**  
> **冻结日期**：2026-12-02  
> **基线约束核查**：本阶段**零改动** `apps/mac-companion`、`apps/mac-cli`、`apps/win-companion` 任何业务源码或测试代码，既有 M1–M4 基线（Mac 60/60 + 3/3、Win 39/39）100% 完好。

---

## 1. Phase 1 最终交付物清单

### 1.1 协议规范与 JSON Schema（Draft 2020-12）

| 文件路径 | 变更类型 | 核心内容摘要 |
| :--- | :---: | :--- |
| `docs/PROTOCOL.md` | 更新 | 新增 **§7 WebSocket 远程控制指令与状态同步协议**（`remote_control_request` / `remote_state_sync`、原子预校验、严格 Free 门控拒绝、主机主动广播）；新增 **§8 Mac → Win 双向文件下发协议**（`file_offer` / `file_transfer_ack` + `GET /api/v1/files/download/<transfer_id>`、4 GiB 对齐、零复制流式读取、短期一次性令牌状态机、双端文件名与路径遍历防护）；更新 §3.3 `Capabilities` 增量字段与 `network_profile`（`remote_access_enabled` / `lan_hosts` / `tailscale_host` / `public_ipv6_hosts`）、§9 统一错误码注册表与 §10 Schema 索引（完整保留原有 §1–§6 编号与 M4 兼容性）。 |
| `packages/protocol-schemas/common-error.schema.json` | 更新 | 向后兼容新增 8 个标准错误码：`FILE_OFFER_NOT_FOUND`、`FILE_OFFER_EXPIRED`、`FILE_OFFER_CANCELLED`、`FILE_SOURCE_UNREADABLE`、`LICENSE_PRO_REQUIRED`、`CONTROL_UNSUPPORTED_FIELD`、`CONTROL_DISPLAY_NOT_ACTIVE`、`CONTROL_APPLY_FAILED`。 |
| `packages/protocol-schemas/pairing.schema.json` | 更新 | 在 `Capabilities` 中向后兼容新增可选 V1.0 能力位（`file_download`、`remote_control`、`dynamic_hidpi`、`uu_office_keymap`、`max_download_file_bytes`），并在 `PairResponse` / `ServerStatusResponse` 中新增可选 `NetworkProfile`（支持 Windows 引导继承 Mac 跨网状态与多地址无缝漫游）。 |
| `packages/protocol-schemas/remote-control.schema.json` | 新增 | 精确约束 `remote_control_request`（`get_state` / `update`）、`remote_state_sync`（`sync` / `applied` / `rejected` 及 `if/then` 强校验）、`VirtualDisplaySummary`、`RemoteCapabilities`、`RemoteHostState`、`MacKeymapMode`、`DisplayScaleMode`。 |
| `packages/protocol-schemas/file-transfer.schema.json` | 新增 | 精确约束 `file_offer`（含 `4 GiB` 上限、`/api/v1/files/download/<uuid>` 相对路径正则约束防外链/遍历）与 `file_transfer_ack`（6 种状态及 `downloading`/`completed`/`rejected`/`failed` 条件必填校验）。 |
| `packages/protocol-schemas/ws-envelope.schema.json` | 新增 | 统一 `/api/v1/ws` 全量合法帧 `oneOf` 联合 Schema（串联 `clipboard` + `remote-control` + `file-transfer`）。 |
| `packages/protocol-schemas/README.md` | 更新 | 同步补全全部 10 个 Schema 索引说明。 |

### 1.2 产品交互与视觉设计规范

| 文件路径 | 变更类型 | 核心内容摘要 |
| :--- | :---: | :--- |
| `docs/V1_UX_AND_DESIGN_SPEC.md` | 新增 | 1) 双端 IA 与旧界面裁撤清单（明确淘汰 `DropPillWindow`、重写 Mac 巨型文本菜单与 Win 杂乱长页、诊断项收纳进折叠区）；2) 右上角 UU 远程风格隐身式悬浮控制坞完整状态机、macOS 防误触策略、四大子面板、文件轻通知与“切回 Windows ↔ 回到远程”双向闭环；3) 修订定稿后的**非对称零配置引导状态机**（Mac 端轻决策 + Windows 端探测优先、继承 Mac 跨网状态、先装 Windows 兜底不卡死、Tailscale 登录后 3 态精准判定）与 26 项去术语化文案词典；4) 对标 BetterDisplay/Raycast/Tailscale 的 Light/Dark 设计系统（语义色板 Token、字号层级、4px 网格、动效、SF Symbols ↔ Lucide 图标映射与反 AI 味红线）。 |

---

## 2. 已拍板冻结的 6 项核心产品决策

| 编号 | 决策主题 | 最终确认结论（Phase 2–4 严格执行） |
| :---: | :--- | :--- |
| **D1** | 悬浮控制坞收起态贴边位置 | 停靠于**屏幕右侧边缘、顶部下移 `44px`**（`5×44px` 极细圆角竖条，`150ms` 悬停防抖，支持沿右缘上下拖动并记忆），彻底避开 macOS 顶部菜单栏与控制中心。 |
| **D2** | Mac → Win 收到 `file_offer` 默认行为 | 校验文件名安全与磁盘空间后**自动静默流式下载**至 `%USERPROFILE%\Downloads\SunDeckInbox\`，完成后在控制坞弹出轻通知与“打开文件夹”（大文件显示进度条与取消）。 |
| **D3** | V1.0 文件夹传输范围 | 与 Win → Mac 保持一致，V1.0 仅支持单/多常规文件（单文件上限 `4 GiB`），拖入文件夹时温和提示“请先压缩为 ZIP 后发送”。 |
| **D4** | 严格 Free 门控错误码策略 | 统一引入独立错误码 `LICENSE_PRO_REQUIRED`（HTTP `403` / WS），与系统权限缺失（`IPC_PERMISSION_DENIED`）清晰解耦；Phase 2 顺带升级对齐全路径门控返回。 |
| **D5** | “一键切回 Windows”后控制坞显隐 | 切回 Windows 本地桌面后立即隐藏控制坞（`HIDDEN`），通过任务栏 Moonlight、主控台“回到远程画面”或托盘右键一键返回远程。 |
| **D6** | 双端零配置引导网络决策逻辑 | 采用**Mac 端单次轻决策 + Windows 端探测优先与继承状态**：Windows 取消 Step 1 网络询问，并行探测局域网 mDNS 与本机已有 Tailscale；发现 Mac 则直接配对并通过 `network_profile` 继承 Mac 跨网状态（必要时顺手补齐 Win 端 Tailscale 堵死“出门连不上”陷阱）；未发现时将“Mac 尚未安装/打开 SunDeck”前置提示并提供**“先完成本机准备，稍后再配对”**兜底出口，跨网登录 Tailscale 后精准区分 3 种状态（在线可配对 / 看到 Mac 但未开 SunDeck / 账号无 Mac），确保零死循环。 |

---

## 3. Schema 自动化校验结果

使用 Python `jsonschema`（`Draft202012Validator` + `FormatChecker` + `referencing.Registry` 跨文件 `$ref` 解析）对 `packages/protocol-schemas/` 下**全部 10 个 Schema** 及 **38 组正反向测试报文**完成最终回归校验：

- **Meta-schema 合规性**：**10 / 10** 全部通过 JSON Schema Draft 2020-12 校验。
- **正反向示例报文矩阵**：**38 / 38 通过（100%）**，覆盖 M4 既有报文向后兼容、`network_profile` 正反向校验、`remote_control_request` / `remote_state_sync`、`file_offer` / `file_transfer_ack`（含 4 GiB 边界与路径遍历/外链拦截）及 `ws-envelope.schema.json` 全量帧联合校验。

---

## 4. Phase 1 DoD 检查表（全部完成）

- [x] `docs/PROTOCOL.md` 已完成远程控制（§7）、Mac → Win 双向文件下发（§8）及 `network_profile`（§3.3）协议增量定稿，兼容既有 TLS + Bearer Token + Certificate Pinning + `SUNDECK_ENFORCE_LICENSE=1`。
- [x] `packages/protocol-schemas/` 下全部 10 个 Schema 均符合 Draft 2020-12，并通过 38/38 正反向自动化校验。
- [x] `docs/V1_UX_AND_DESIGN_SPEC.md` 已定稿冻结（含双端 IA 与裁撤清单、右上角悬浮控制坞状态机、修订后的非对称零配置引导状态机、去术语化词典与极简留白设计系统）。
- [x] 业务源码与 M1–M4 测试基线零改动、零破坏。
- [x] 产品负责人已全部拍板确认 D1–D6，**Phase 1 正式冻结归档，可启动 Phase 2 开发**。
