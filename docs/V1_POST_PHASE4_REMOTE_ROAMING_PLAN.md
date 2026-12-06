# SunDeck V1.0 Phase 4 后统一收口专项规划：跨网串流、热点弱网优化、双向漫游与历史遗留清零

> **排期定位**：归档规划文档 — **前置条件为 [V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md) 的 `Phase 1 → Phase 2 → Phase 3 → Phase 4` 全部开发交付闭环后统一启动，不插队、不打乱 Phase 4 既定开发节奏**。  
> **创建日期**：2026-12-06  
> **基准基线**：Phase 3 闭环收尾 `7d5e7fb`（Mac `91/91 + 3/3`、Win `63/63`、Win 前端 `4/4`、Schema `11/11`）  
> **关联文档**：[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)、[V1_PHASE2_HANDOFF.md](./V1_PHASE2_HANDOFF.md)（§7.1）、[V1_PHASE3_HANDOFF.md](./V1_PHASE3_HANDOFF.md)（§4.3, §5.2）、[AGENTS.md](../AGENTS.md)。

---

## 1. 问题根因分析（对比同一手机热点下 UU 远程的流畅表现）

在 Phase 3 实机联调中（详见 [V1_PHASE3_HANDOFF.md](./V1_PHASE3_HANDOFF.md) §4.3 尾部实测记录），当 Windows 切换手机热点并通过 Tailscale 接入 Mac 时，即使人为临时将 `ping_timeout` 调至 `30000` 并把分辨率/码率降到 `720p@30 / 2500 kbps / H.264`，依然出现首帧后断流（`-101`）、网络丢帧 **96.85%**、平均网络延迟 **1640 ms**、实际渲染 **0.39 FPS** 以及 Mac 侧 `Encoder did not produce IDR frame when requested!` / `Fatal: Hang detected`；而在**同一手机热点**下使用 UU 远程则可以顺畅连接。

除手机热点本身的带宽与抖动限制外，核心技术根因拆解为以下 5 层：

1. **中继节点地理位置与传输协议差异（主要瓶颈）**
   - **UU 远程**：在国内部署多线 BGP 低延迟商业中继服务器，且采用自研抗丢包传输协议与动态分辨率/码率自适应；在热点对称 NAT（Symmetric NAT / CGNAT）无法 P2P 打洞时，仍能保持较低 RTT 与稳定吞吐。
   - **Tailscale 官方公共 DERP**：中国大陆无官方公共 DERP 节点。热点对称 NAT 导致 P2P UDP 打洞失败后，流量退化至香港/东京/新加坡等跨境公共 DERP 中继，且将 WireGuard UDP 流量封装在单条跨境 TCP/TLS 连接中，叠加跨境链路晚高峰抖动、公共中继限速与 TCP 队头阻塞（HoL Blocking），高突发视频流会迅速拥塞雪崩。
2. **包长与 MTU 分片碰撞**
   - Tailscale 虚拟接口默认 MTU 为 **1280 bytes**，而 Moonlight 对 `100.64.0.0/10` 网段容易沿用较大 UDP 负载（约 `1392 bytes`），跨隧道封装时触发 IP 分片；在 DERP 或弱网下任意单个分片丢失即导致整帧损坏并触发高频重传与 IDR 请求。
3. **macOS Sunshine 旧版 VideoToolbox 编码器 IDR 响应缺陷**
   - 实机日志已证实现有 macOS Sunshine `2026.914.233613`（FFmpeg VideoToolbox 封装）在出现丢包请求恢复时，无论 HEVC 还是低负载 H.264 均会反复报无法及时生成 IDR 关键帧，进而引发 Moonlight 等帧超时断流（`-101`）和 Sunshine 会话清理挂死（`Fatal: Hang detected`）。官方预发布版 `v2026.1202.222431` 引入的原生 VideoToolbox 编码器（Sunshine PR #6086）需做专门 A/B 对照验证。
4. **跨网固定重预设，且未区分「P2P 直连 / 公网 IPv6 直连 / DERP 中继」**
   - 当前 [MoonlightPresetLogic.cpp](../apps/win-companion/src/setup/MoonlightPresetLogic.cpp) 在非 LAN 场景默认仍输出原生 `3120×2080@60` + `10–20 Mbps`，对 DERP 中继过重。
   - 当前 [EndpointSelector.cpp](../apps/win-companion/src/setup/EndpointSelector.cpp) 将 `tailscale_host` 固定排在 `public_ipv6_hosts` 之前，当家宽 Mac 与手机热点 Windows 均具备可直连公网 IPv6 时，未优先探测并选用低延迟直连 IPv6 绕过 DERP。
5. **双向漫游时 Moonlight 6.2 缓存旧地址**
   - 切回家庭 Wi-Fi 后，SunDeck 同步层已可自动检测直连路由并于 ~9 秒迁回 LAN；但使用 `Moonlight.exe stream <LAN_IP> Desktop` 拉起串流时，Moonlight 6.2 仍优先复用注册表 `hosts\<idx>\` 中缓存的 Tailscale IP，导致回到局域网后串流未真正切回 LAN 直连。

---

## 2. 跨网串流、热点弱网优化与双向漫游四大工作流（Phase 4 完成后启动）

充分利用 **不互通双子网（Win `192.168.2.x` ↔ Mac `192.168.3.x`）+ Tailscale 组网** 与 **手机热点 + Tailscale** 两组现成环境剥离变量、逐层闭环：

### Workstream 0：控制变量基准实测（M1–M4）

先采集可对比基线数据，避免盲调参数：

- **M1（双子网不互通 + Tailscale 对照）**：在 Win `192.168.2.x` + Mac `192.168.3.x` 上通过 Tailscale 组网，运行 `tailscale status` 与 `tailscale ping` 确认是否为 `direct` P2P 直连（剥离热点和跨境 DERP 干扰），实测纯 Tailscale P2P 下的建连率、RTT、`Decoding time`、`Network latency` 与连续稳定性，同时补齐跨子网端到端验证。
- **M2（热点 + Tailscale vs UU 远程对照）**：记录 `tailscale netcheck`（NAT 类型、就近 DERP、IPv6 支持情况）、纯 ICMP/UDP RTT 与丢包率，对比同热点下 UU 远程的画质档位、实时码率与操作体感延迟，明确可追平目标区间。
- **M3（macOS Sunshine 原生 VideoToolbox A/B 对照）**：在同一弱网/丢包场景下，对照当前 `2026.914.233613` 与官方预发布/新版 `v2026.1202.222431`（Sunshine PR #6086 原生 VideoToolbox），验证 IDR 生成失败与会话清理 `Fatal: Hang detected` 是否根治。
- **M4（参数矩阵实测）**：针对 DERP 与热点链路对照测试 `packetSize = 1024`（规避 MTU 1280 分片）、Sunshine `ping_timeout`（`20000` / `30000` ms）、`fec_percentage`（`20` / `10` / `0`）以及弱网低码率档（如 `1080p` / `1920×1200 @ 30–60fps`、`3–6 Mbps`）的可用阈值。

### Workstream 1：三级链路感知与弱网自适应预设

- **Windows 端链路分级与择优**（扩展 `TailscaleStatusParser`、`EndpointSelector`、`ConnectionRoutes`）：
  - 解析 `tailscale status --json` 中目标 Mac 节点的 `CurAddr`（P2P 直连地址）与 `Relay`（DERP 中继标记），并结合 `public_ipv6_hosts` 实测可达性与 RTT 探测，将运行时路径明确划分为三级：
    1. **`LAN`（局域网直连）**：最高优先级；原生分辨率、120/60 fps、40–50 Mbps、兼容硬件开 4:4:4。
    2. **`RemoteDirect`（Tailscale P2P 直连或公网 IPv6 直连）**：次高优先级（**低延迟可直连公网 IPv6 优先于高延迟 DERP 中继**）；原生或 2K、60 fps、10–18 Mbps、4:2:0、包长 `1024`。
    3. **`RemoteRelay`（Tailscale DERP 中继或实测高 RTT > 80ms）**：弱网保流畅极速档；自动降分辨（如等比缩放至 1080p/1200p）、30–60 fps 稳帧优先、`3–6 Mbps`、4:2:0、包长 `1024`，避免原生 3K 高码率压垮中继隧道。
- **Mac 端 Sunshine 弱网韧性调优**（扩展 `SunshineConfigManager`）：
  - 基于 M3/M4 实测结论，在 `sunshine.conf.bak` 原子备份保护下固化更稳妥的跨网容错参数（如合理 `ping_timeout`、FEC 配置），并在诊断中为兼容原生 VideoToolbox 的官方 Sunshine 新版本提供升级指引（走官方 GitHub Release）。
- **状态透明呈现（控制坞 + 主控台）**：
  - 将远程状态细分展示为 **`远程直连（P2P · XXms）`**、**`IPv6 直连（XXms）`** 或 **`远程中继（DERP · XXXms · 已启用弱网流畅档）`**，中继态给出开启家庭 IPv6 / 路由器打洞等可操作提速建议。

### Workstream 2：LAN ↔ 跨网 真正的双向无感漫游

- **解决 Moonlight 6.2 注册表旧地址缓存**（`MoonlightConfigurator`）：
  - 在安全备份与原子写入规则内，于 `LaunchMoonlightStream` / `ReconnectMoonlight` 前只读定位 `HKCU\Software\Moonlight Game Streaming Project\Moonlight\hosts\<idx>` 中对应 Mac 的条目，将活动连接地址（如 `localaddress` / `manualaddress` 等实测有效字段）同步更新为当前择优目标地址，确保从跨网/Tailscale 切回家庭 Wi-Fi 后 Moonlight 100% 走 LAN 直连。
- **漫游状态联动体验**：
  - 当 `SyncClientService` 在活动串流或已连接期间检测到路线从 `Remote` 迁回 `LAN`（或 `LAN` 失联转 `Remote`）时，在主控台与悬浮控制坞提供轻量非打扰提示：`[检测到已回到局域网 · 一键切换高清直连]`，一键重连并自动切换至对应画质预设。

### Workstream 3：热点 / 对称 NAT 商业中继加速路线评估（对标 UU 远程）

在获得 W0 的真实对比数据后，产出明确的工程与商业化路线决策报告，按投入产出比评估以下三档路径：

1. **零服务端成本方案（专项内落地）**：家宽 + 手机热点公网 IPv6 直连优先 + Tailscale P2P UDP 打洞调优（41641 / UPnP）+ DERP 弱网降码率极速档。
2. **轻量自建中继方案（对照评估）**：实测国内/近港 VPS 部署 Tailscale Custom DERP 节点对热点延迟与丢帧的改善上限，评估服务器带宽成本与 Pro 版商业定价匹配度。
3. **国内穿透友好开源替代底座（远期 V1.x 备选）**：评估如 **EasyTier**（`Apache-2.0`，符合 [AGENTS.md](../AGENTS.md) 许可证白名单）等在国内 CGNAT/校园网/热点环境下打洞与中继表现更优的组网内核是否作为高阶选项接入。

---

## 3. 统一清零的历史非阻断遗留项汇总（Phase 4 完成后一并收尾）

除上述跨网串流专项外，Phase 2 与 Phase 3 期间经用户确认暂缓的非阻断遗留项在本阶段**统一验证或清零**：

### 3.1 Phase 3 非阻断遗留项（源自 [V1_PHASE3_HANDOFF.md](./V1_PHASE3_HANDOFF.md) §5.2）
1. **已知崩溃待定位修复**：Mac 同步端口不可达（离线）时，Windows 主控台点击“解除配对并撤销本设备”偶发异常退出（Windows Application 事件日志异常码 `0xc0000409`）。
2. **干净 macOS 与全新 Sunshine 实例复录**：使用隔离虚拟机/备用 macOS 验证首次 Sunshine 官方装配、首次随机凭据（`--creds`）、首次 TCC 屏幕录制/辅助功能授权以及从未配对过的 Sunshine 实例下的 4 位 PIN 自动代配对全流程。
3. **可互通跨子网链路**：Router-to-Router 互通的不同 IPv4 子网首次 6 位码配对与 Desktop 启动复核。
4. **120Hz + HEVC 4:4:4 硬件自检**：在支持 HEVC 4:4:4 硬解的 Windows GPU + ≥120Hz 显示器上实测 `yuv444="true"` 与 120fps（`Decoding time < 3ms`）。

### 3.2 Phase 2 非阻断保留项（源自 [V1_PHASE2_HANDOFF.md](./V1_PHASE2_HANDOFF.md) §7.1，按需打磨）
1. **Mac 悬浮坞定位微调**：评估是否微调 `MacFileDropDock` 锚点使视觉停靠位置与预期更一致（保持与 Windows 控制坞互不遮挡）。
2. **Windows 控制坞收起态垂直拖拽**：解决 `150ms` 悬停展开与收起态上下拖拽的交互冲突，恢复垂直位置记忆。

---

## 4. 专项验收 DoD 与合规红线

- **合规不变量**：严格遵守 [AGENTS.md](../AGENTS.md) —— GPL-3.0 零源码/二进制引入（Sunshine 新版对比仅引导或拉取官方 Release）、依赖白名单（禁止 GPL/AGPL/静态 LGPL）、Windows 零 Hook / 零 `SendInput` / 零 Moonlight 注入、Mac `sunshine.conf.bak` 原子替换、凭据/Token 100% 脱敏。
- **专项通过标准**：
  1. **双子网 + Tailscale**：Win `192.168.2.x` ↔ Mac `192.168.3.x` 稳定建连与串流 ≥ 5 分钟无 `-101` 断流，链路分级显示准确。
  2. **手机热点可用性**：热点环境下（命中 IPv6 直连或 DERP 弱网档）可稳定接入 Desktop 并连续办公 ≥ 3 分钟，并给出与 UU 远程的可量化对比与商业中继选型结论。
  3. **双向漫游闭环**：`家庭 LAN → 热点/跨子网 → 切回家庭 LAN` 同步层与 Moonlight 串流层均切回正确 LAN IP，不再残留旧 Tailscale 缓存。
  4. **历史遗留清零 & 零退化**：`0xc0000409` 异常退出等清单项清零闭环，双端全量单测（Mac `91/91 + 3/3` + 新增、Win `63/63` + 新增、前端 `4/4` + 新增、Schema `11/11`）全部通过。
