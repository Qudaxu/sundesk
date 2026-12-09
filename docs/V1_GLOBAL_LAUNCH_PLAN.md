# SunDeck V1.0 海外垂直验证与商业化发版总纲

> **文档状态**：战略与范围已通过 4 轮 `/grill-me` 全量对齐（Q1–Q12 全部锁死）  
> **基准基线**：`main @ 509c9a5`（Mac `97/97 + 3/3` · Win Catch2 `65/65` · Win 前端 `4/4` · Schema `11/11`）  
> **核心原则**：零服务器月成本（$0/月）· 严守 GPL-3.0 隔离红线 · 2–3 周增量发版 · 30 天真实美元订单验真（Go / No-Go）

---

## 一、战略重构：为什么切这个垂直口？

面对 **UU 远程**（重资产国内 BGP 中继 + 基础免费）与 **`onekb/OpenUU`**（MIT 免费开源、单安装包、60 FPS、单应用窗口）的双重夹击，**“面向国内泛办公用户的通用跨网远控伴侣”已无商业胜算**。

SunDeck V1.0 将定位彻底收敛到两条竞品均未打透的缝隙：**海外英文 Prosumer 市场（无 UU 远程、买断付费意愿强）** + **既有 Sunshine/Moonlight 生态的 macOS 主机高刷/HiDPI 虚拟屏刚需**。

```mermaid
flowchart LR
    subgraph RedOcean["红海区：坚决放弃正面硬拼"]
        UU["UU 远程 / ToDesk\n国内 BGP 商业中继\n手机热点强 · 年费订阅"]
        OpenUU["onekb/OpenUU (MIT)\n免费单包 · 60 FPS 办公\n单窗口 · 多端免费"]
    end

    subgraph BlueNiche["SunDeck V1.0 唯一高胜率切口"]
        Core["SunDeck for Mac (核心买断产品)\n专服务既有 Sunshine/Moonlight 生态"]
        P1["动态匹配设备 120Hz-240Hz\nRetina HiDPI 虚拟屏 (零黑边)"]
        P2["零接触官方配置 + 内置 4位 PIN 审批\n全程免开 Sunshine 网页"]
        P3["无头 Mac 刚需兜底\n防休眠 + 光标防消失 + B2 键位"]
        WinFree["免费附赠 Windows 生产力伴侣\n悬浮坞 + 双向文件/剪贴板 + 4:4:4"]
        Core --> P1
        Core --> P2
        Core --> P3
        Core --> WinFree
    end

    subgraph PriceAnchor["海外真实付费锚点"]
        BD["BetterDisplay Pro\n$21.99 买断 (仅虚拟屏)"]
        PW["Parsec Warp\n$99.96/年 (年年交租)"]
        LD["Luna Display\n$89.99 硬件狗"]
    end

    PriceAnchor -. "SunDeck 早鸟 $19 / 原价 $29 买断\n一次替代虚拟屏 + 订阅年费" .-> Core
```

### 竞品硬指标横向对比

| 维度 | UU 远程 VIP | `onekb/OpenUU` | BetterDisplay Pro | Parsec Warp | **SunDeck V1.0** |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **定位与协议** | 商业云中继远控 | MIT 开源免费 | 商业独立 Mac 工具 | 商业串流订阅 | **Moonlight 生态 Mac 专属套件** |
| **价格模式** | ¥238/年（跨境 ¥758/年） | $0 免费 | $21.99 买断 | $99.96/年 | **$19 早鸟 / $29 买断**（¥68 / ¥98） |
| **刷新率与画质上限** | 4K 144Hz / 4:4:4（需 VIP） | 60 FPS（办公/单窗口） | 仅虚拟屏（无串流） | 4K 60+ / 4:4:4（需 Warp） | **原生 120–240Hz / 4:4:4 / HDR**（依托 Moonlight） |
| **按客户端自动生成 HiDPI 虚拟屏** | 仅限自身生态 | 后台虚拟屏隔离 | 需手动建屏与切换 | 仅限自身生态 | **全自动匹配任意 Moonlight 设备分辨率/比例/高刷** |
| **海外市场存在感** | 几乎无（国内为主） | 新兴开源项目 | 极高（验证过付费） | 极高（但订阅贵） | **直击 `r/macmini` 与 `r/MoonlightStreaming`** |
| **账号 / 云端依赖** | 强绑手机号 + 云服务器 | 可自建中继 | 零账号纯本地 | 强绑账号 + 云信令 | **零账号 · 零云端 · 纯本地 TLS 证书绑定** |

---

## 二、产品形态与多端体验架构

**核心策略**：把 `SunDeck for Mac` 作为独立售卖的完整主机产品，**一份授权通吃所有官方 Moonlight 客户端**；`SunDeck for Windows` 作为同一份授权的免费超级伴侣，**V1.0 不做 Mac 控制端伴侣**（MacBook 用户直接使用系统原生 AirDrop + 通用剪贴板 + 官方 Moonlight）。

```mermaid
flowchart TD
    subgraph Host["宿主机：无头 Mac mini / MacBook (安装 SunDeck for Mac)"]
        SDMac["SunDeck.app + sundeck-cli\n(商业闭源 · Apple 公证 DMG)"]
        VD["CGVirtualDisplay 动态引擎\n自动匹配 4:3 / 3:2 / 16:10 / 16:9\nRetina HiDPI + 60-240Hz"]
        PinAPI["SunshineAPIClient\n内置 4位 PIN 审批 (免开 WebUI)"]
        Guard["B2 CGEventTap 键位引擎\nCursorVisibilityGuard + 防休眠"]
        SyncSrv["本地 TLS + Cert Pinning 服务\n(:48100 剪贴板/文件/控制/授权同步)"]
        Sun["官方原版 Sunshine (GPL-3.0 隔离)\n仅通过 config / REST / Prep Cmd 协作"]

        SDMac --> VD
        SDMac --> PinAPI
        SDMac --> Guard
        SDMac --> SyncSrv
        PinAPI -. "本地 REST /api/pin" .-> Sun
        Sun -. "Prep Cmd 触发" .-> VD
    end

    subgraph AnyClient["任意 Moonlight 终端 (零伴侣安装 · 开箱即用)"]
        iPad["iPad Pro (2732x2048 @ 120Hz)\n自动 4:3 Retina 虚拟屏"]
        Deck["Steam Deck / 掌机 (1280x800 @ 90Hz)\n自动 16:10 无黑边"]
        MacBook["MacBook Pro (官方 Moonlight)\n+ 原生 AirDrop & 通用剪贴板"]
        ATV["Apple TV / Android 平板"]
    end

    subgraph WinSide["Windows PC (免费附赠 SunDeck Windows 伴侣)"]
        MLWin["官方原版 Moonlight 6.2\n自动配置 120Hz / 4:4:4 / 无边框全屏"]
        SDWin["SunDeck for Windows\n悬浮控制坞 · 双向文件(4GiB)/剪贴板\nLAN↔远程 双向无感漫游"]
    end

    iPad == "官方 Moonlight 串流" ==> Sun
    Deck == "官方 Moonlight 串流" ==> Sun
    MacBook == "官方 Moonlight 串流" ==> Sun
    ATV == "官方 Moonlight 串流" ==> Sun
    MLWin == "官方 Moonlight 串流" ==> Sun
    SDWin <== "WSS / HTTPS (TLS 证书绑定)" ==> SyncSrv
```

### 体验分工边界（避免过度承诺）

| 客户端类型 | 用户需要安装 | 获得的 SunDeck 核心体验 |
| :--- | :--- | :--- |
| **iPad / Steam Deck / Apple TV / Android** | Mac 装 `SunDeck.app` + 终端装官方 Moonlight | 自动生成匹配终端原生分辨率/比例/高刷的 Retina HiDPI 虚拟屏、断开自动恢复、无头光标守护、防休眠、**Mac 端一键审批 Moonlight 4 位 PIN（免开 Sunshine 网页）** |
| **MacBook（Mac 控 Mac）** | Mac 主机装 `SunDeck.app` + MacBook 装官方 Moonlight | 以上全部主机体验 + 苹果生态原生 **AirDrop & 通用剪贴板** + 原生一致键位（V1.0 无需额外 Mac 伴侣） |
| **Windows PC（主力双持）** | Mac 装 `SunDeck.app` + Win 装免费 `SunDeck` 伴侣 + 官方 Moonlight | 以上全部主机体验 + **右上角悬浮控制坞** + **双向文/图剪贴板** + **4 GiB 双向文件互传** + **自动 120Hz/4:4:4 预设** + **LAN 返家自动切换** + **Windows-style (`Ctrl ↔ ⌘`) 键位** |

---

## 三、7 天离线全功能试用与永久买断状态机

彻底取消复杂的 Free/Pro 功能切分，采用独立 Mac 工具验证转化率最高的 **「7 天全功能离线试用 → 到期买断解锁」**，并用一条硬底线保护口碑：**到期绝不锁死或破坏用户的 Sunshine 配置**。

```mermaid
stateDiagram-v2
    [*] --> TrialActive: 首次启动 SunDeck.app\n写入 Keychain + UserDefaults 双锚点

    state TrialActive {
        [*] --> Day1to4: 第 1-4 天 · 零打扰全功能体验
        Day1to4 --> Day5to7: 第 5-7 天 · 菜单栏温和提示剩余天数 + $19 早鸟入口
    }

    TrialActive --> LifetimeUnlocked: 导入有效 SUNDECK1 授权码\nMac CryptoKit 离线验签通过
    TrialActive --> TrialExpired: 第 8 天起未激活

    state TrialExpired {
        [*] --> Paused: 暂停虚拟屏创建 / 键位映射 / Win 同步\n弹出清晰解锁对话框
        Paused --> SafeExit: 始终保留「一键还原 sunshine.conf.bak」与无痛卸载
    }

    TrialExpired --> LifetimeUnlocked: 购买并粘贴 SUNDECK1 码\n立刻离线恢复全部功能

    state LifetimeUnlocked {
        [*] --> MacActive: Mac 本地 0600 持久化\n永久离线有效
        MacActive --> WinSynced: 配对 Windows 自动通过 mac_sync\n同步并由 libsodium 本地验签
    }
```

---

## 四、$0 月成本全自动收款与离线发码闭环

基于现有 Ed25519 离线签名架构（详见 [RELEASE_SIGNING_AND_LICENSING.md](./RELEASE_SIGNING_AND_LICENSING.md)），采用 **Lemon Squeezy / Creem（MoR 代报全球税）+ Cloudflare Pages/Worker/KV（免费额度 10 万次/天）+ Resend（免费 3,000 封/月）**，**全程零服务器月费，且私钥 100% 留在你本地离线电脑，绝不触网**。

```mermaid
sequenceDiagram
    autonumber
    actor Dev as 你的离线冷存电脑 (私钥永不触网)
    participant KV as Cloudflare KV (预生成码池)
    actor Buyer as 海外/国内买家
    participant MoR as Lemon Squeezy / Creem (MoR收款)
    participant Worker as Cloudflare Worker (~40行 Webhook)
    participant Mail as Resend 免费邮件
    participant Mac as SunDeck for Mac
    participant Win as SunDeck for Windows

    rect rgb(240, 244, 248)
        Note over Dev,KV: 发版前一次性准备 (5分钟)
        Dev->>Dev: 本地用 Ed25519 私钥批量签发 500 个 SUNDECK1 永久码
        Dev->>KV: 仅上传已签好的授权码文本池 (不含私钥)
    end

    Buyer->>MoR: 在 Cloudflare Pages 落地页点击购买 ($19 Early Bird)
    MoR->>MoR: 完成信用卡/ApplePay/PayPal 收款并代扣全球 VAT/税
    MoR->>Worker: 发送 order_created Webhook (带签名校验)
    Worker->>KV: 原子取出 1 个未分配的 SUNDECK1 授权码并标记已发
    Worker->>Mail: 调用 Resend API 发送收据与 SUNDECK1 激活码
    Mail-->>Buyer: 买家秒收含永久授权码的邮件

    Buyer->>Mac: 将 SUNDECK1 码粘贴进 SunDeck 设置页
    Mac->>Mac: CryptoKit 用内置公钥纯离线验签 -> 永久激活
    Mac-->>Win: 下次连接通过 mac_sync 自动推送授权码
    Win->>Win: libsodium 独立离线验签 + DPAPI 加密持久化
```

> **抗风险优势**：即使未来 30 天测试未达预期、决定停止运营并下线 Worker，**所有已售出的 `SUNDECK1` 永久授权码依然 100% 离线有效**，不会出现服务器关闭导致老用户失效的信用事故。

---

## 五、2–3 周四阶段工程实施计划与改动清单

严格遵循单步推进与零退化门禁，**不引入任何非白名单依赖，绝不触碰 GPL-3.0 红线**。

```mermaid
flowchart LR
    S1["Step 1 (3-4天)\n稳定性清零 +\n7天离线试用重构"] --> S2["Step 2 (4-5天)\n前3分钟UX精修 +\n中英双语本地化"]
    S2 --> S3["Step 3 (2-3天)\nMoonlight 6.2 漫游 +\n轻量IPv6/弱网防崩"]
    S3 --> S4["Step 4 (2-3天)\n生产密钥/Apple公证 +\nCloudflare 落地页与发码"]
    S4 --> Launch["30天海外冷启动验证\nReddit / Show HN / V2EX"]

    Launch -->|"≥ 30 单 (~$500+)"| Go["Go：按付费用户呼声\n启动 V1.1 迭代"]
    Launch -->|"10 - 29 单"| Tune["微调定价/文案与转化漏斗\n观察次月自然流"]
    Launch -->|"< 10 单"| Passive["No-Go 止损：不下架\n转 $0/月 被动维护\n切往下一个 App Store 项目"]
```

### 逐阶段具体改动与代码入口

| 阶段 | 核心交付物 | 涉及核心文件 | 验收标准 |
| :--- | :--- | :--- | :--- |
| **Step 1**<br>稳定性 + 7 天试用<br>*(3–4 天)* | 1. 封死 Win `0xc0000409`：补全 `ioThread_` / `UploadLoop` / `DownloadLoop` / `HiddenWndProc` / `setupWorkers` 全链路异常边界与裸 `.at()` 防护，新增离线设备移除 Catch2 回归用例。<br>2. Mac 端落地 `TrialState`（Keychain + UserDefaults 双锚点 7 天离线试用，到期暂停活跃能力但始终保留配置回滚）；统一 Win 端取消 Free/Pro 拆分。 | • `apps/win-companion/src/sync/SyncClientService.cpp`<br>• `apps/win-companion/src/main.cpp`<br>• `apps/mac-companion/Core/License/LicenseManager.swift`<br>• `apps/win-companion/src/license/LicenseVerifier.hpp` | Mac `≥97+3` + 新增试用单测全绿；Win `≥65` + 离线移除/试用单测全绿；离线反复点移除设备 0 崩溃。 |
| **Step 2**<br>试用防流失 UX + EN/ZH 双语<br>*(4–5 天)* | 1. Mac 引导 Step 4 分流：「任意 Moonlight 设备（**内置 4 位 PIN 一键审批框**，免开 Sunshine 网页）」vs「Windows 免费伴侣（6 位码/二维码）」。<br>2. Mac 菜单栏新增**实时虚拟屏规格状态行**、快捷 4 位 PIN 审批与第 5–7 天温和试用倒计时。<br>3. 全端地道 EN/ZH 双语（跟随系统语言，英文为第一优先级），将 `UU 办公键位` 统一重命名为 `Windows Shortcuts (Ctrl ↔ ⌘)`。 | • `apps/mac-companion/UI/OnboardingWindow.swift`<br>• `apps/mac-companion/UI/SunDeckMenuBarView.swift`<br>• `apps/mac-companion/UI/SettingsWindow.swift`<br>• `apps/win-companion/frontend/src/App.tsx` & `dock/*.tsx` | 系统切英文后双端零中文漏出、零“UU”品牌词；iPad/任意 Moonlight 设备全程不打开 Sunshine 网页完成首次配对并生成 HiDPI 虚拟屏。 |
| **Step 3**<br>Moonlight 双向漫游 + 轻量弱网防崩<br>*(2–3 天)* | 1. `ProbeSunshine` 解析 `/serverinfo` `<uniqueid>`，启动/重连前精准更新 Moonlight 注册表 `hosts\<idx>` 活动地址并纳入备份还原，彻底解决回家后仍走 Tailscale。<br>2. 主控台/悬浮坞增加 `Back on local network · Switch to Direct HD` 轻提示。<br>3. 解析 Tailscale `CurAddr`/`Relay`，按 `LAN → IPv6/P2P → 远程中继弱网档` 分级，隧道写入 `packetsize=1024`（回 LAN 恢复 `0`）；Mac 端原子补充合理 `ping_timeout` 并在诊断提示官方新版 Sunshine。 | • `apps/win-companion/src/setup/MoonlightConfigurator.cpp`<br>• `apps/win-companion/src/setup/MoonlightPresetLogic.cpp`<br>• `apps/win-companion/src/setup/EndpointSelector.cpp`<br>• `apps/win-companion/src/setup/TailscaleStatusParser.cpp`<br>• `apps/mac-companion/Core/Sunshine/SunshineConfigManager.swift` | `LAN → 跨网 → 回家 LAN` 实测 Moonlight 日志 100% 切回 LAN IP；隧道自动防分片；Win CTest 新增路由/注册表/预设回归全绿。 |
| **Step 4**<br>公证打包 + 商业上线基建<br>*(2–3 天)* | 1. 离线生成正式 Ed25519 密钥对，双端替换公钥并跑通 `verify-license-pubkey-sync.py`，本地签发 500 个正式 `SUNDECK1` 码。<br>2. Mac 签名 + `notarytool` 公证产出正式 DMG；Win 产出双语 Inno Setup 安装包。<br>3. 部署 Cloudflare Pages 英文落地页（含 30s 对比 GIF）+ Cloudflare Worker/KV + Lemon Squeezy/Creem + Resend 自动发码闭环。 | • `scripts/build-mac.sh`<br>• `scripts/package-win.ps1`<br>• `scripts/installer/SunDeck.iss`<br>• 新增 `web/`（单页站 + Worker 脚本） | 在一台未信任 Mac 上下载 DMG 双击零 Gatekeeper 拦截；完成 1 笔 $19 沙盒/真实测试下单 → 秒收邮件码 → Mac 激活 → Win 自动同步生效。 |

---

## 六、30 天海外冷启动验证矩阵

### 发布渠道与核心抓手（全部 $0 广告费）

| 渠道 | 目标人群 | 标题/演示核心卖点（不说“远控”，直打痛点） |
| :--- | :--- | :--- |
| **Reddit `r/MoonlightStreaming`** | 已有 Moonlight/Sunshine 的重度玩家 | *"Built a native macOS companion for Sunshine/Moonlight: auto-creates exact 120Hz HiDPI virtual display for your iPad/PC/Deck + zero Sunshine WebUI setup (7-day trial, $19 one-time)"* |
| **Reddit `r/macmini` & `r/homelab`** | 无头 Mac mini M4 买家（极大痛点群体） | *"Stop paying $100/yr for Parsec Warp or manually tweaking BetterDisplay on headless Mac mini M4 — dynamic per-device Retina virtual displays over Moonlight"* |
| **Hacker News (`Show HN`)** | 欧美独立开发者与极客 | 突出「纯本地 TLS 证书绑定、零账号零云端、原生 `CGVirtualDisplay` + 进程隔离 `CGEventTap`、GPL 严格边界」技术质感 |
| **V2EX / 小红书（顺带国内）** | Mac mini M4 桌搭双持党 | 「局域网替代 ¥238/年 UU VIP 与硬件欺骗器，一次买断 ¥68，原生 120Hz HiDPI + 4:4:4 + 双向剪贴板文件」 |

### 必备高转化素材（上站前准备）
- **一张 15–30 秒无剪辑对比动图（最关键）**：左半屏展示无头 Mac mini 连 Moonlight 的默认低分/黑边/糊字；右半屏展示打开 SunDeck 后，iPad Pro / 3K Windows 一连入立刻弹出 **无黑边 120Hz Retina HiDPI** 清晰代码界面 + 断开自动还原。

---

## 七、合规与质量红线（全程自动门禁）

- **GPL-3.0 零污染**：不打包/修改/链接 Sunshine 或 Moonlight 源码与二进制；全部通过官方 Release / `winget` 安装与公开接口协作。
- **许可证白名单**：严格仅允许 `MIT / Apache-2.0 / BSD-2-Clause / BSD-3-Clause / ISC / Zlib / BSL-1.0`；绝不引入 LGPL EasyTier 或 BSL ZeroTier。
- **Windows 零侵入**：零 `WH_KEYBOARD_LL` / 零 `SendInput` / 零 Moonlight 进程注入或子类化。
- **配置与日志安全**：`sunshine.conf.bak` 与 `moonlight_reg_backup.json` 原子备份可回滚；全量脱敏 PIN / Token / License Key / Basic Auth。
- **自动化零退化底线**：Mac `≥ 97/97 + 3/3` · Win Catch2 `≥ 65/65` · Win 前端 `≥ 4/4` · Draft 2020-12 Schema `11/11`。

---

## 八、并行行动 Checklist

- **工程侧**：
  - [x] 将本总纲落盘归档至 `docs/V1_GLOBAL_LAUNCH_PLAN.md`
  - [x] 完成 **Step 1**：修复 Windows `0xc0000409` 崩溃隐患 + 落地 7 天离线试用模型与双端单测（`0a51c12` / `bb762de`：Mac `106/106 + 3/3` · Win 前端 `4/4` · Schema `11/11` · Win 实测完成）
  - [x] 完成 **Step 2**：前 3 分钟防流失 UX（Onboarding Step 4 双路径分流 + 内置 4 位 PIN 审批、设置页统一 Moonlight/伴侣设备列表与一键移除、菜单栏实时物理/逻辑 HiDPI 规格行与第 5–7 天温和倒计时）+ 全端地道 EN/ZH 双语本地化（英文第一优先级、消除 UI “UU” 品牌词；Mac `112/112 + 3/3` · Win 前端 `5/5` · Schema `11/11` · 实机验收通过）
  - [x] **Step 3 自动化验收**（2026-12-09）。Windows MSVC 19.51 x64 Release（`/W4 /utf-8 /permissive-`）构建成功，Catch2 CTest `76/76`，覆盖路由分级、`packetsize`、UUID 匹配和隔离 HKCU 下的备份回滚。Windows 前端类型检查、生产构建与测试 `7/7` 通过，含主控台和悬浮坞的 Mac 名称英文显示回归。Ed25519 公钥同步通过，11 份冻结 Schema 零改动。Mac `114/114 + 3/3` 沿用此前验收结果。
  - [ ] **Step 3 Windows + Mac + Moonlight 6.2 真机验收**。Windows 已安装 Moonlight 6.2.0，LAN 上 Sunshine `/serverinfo` 返回 200，`<uniqueid>` 与现有 `hosts\<idx>\uuid` 大小写无关匹配。待 Windows 可切换手机热点且 Mac 的 Sunshine 和 Tailscale 在线时，继续以下跨网验收。
    - [ ] 在 LAN、手机热点（确认 Tailscale 经 DERP）、回到 LAN 三阶段，由 SunDeck 启动或重连 Moonlight。核对 `packetsize` 依次为 `0 → 1024 → 0`，用 Moonlight 日志确认最后实际使用 LAN IP。
    - [ ] 对匹配的索引按名称读取 `uuid`、`localaddress`、`manualaddress`、`remoteaddress`、`ipv6address`，核对地址更新和回滚。在 `%LOCALAPPDATA%\SunDeck\moonlight_reg_backup.json` 核对 v2 备份保留漫游前地址且无 `srvcert`。实机注册表仅按名称查询上述字段，禁止递归导出、读取 `srvcert` 或覆写 `apps`。
    - [ ] 在仍有远程会话时切回 LAN，分别确认主控台与悬浮坞能显示 `Back on local network · Switch to Direct HD` / `已回到局域网 · 切换局域网直连高清`，并分别验证点击后通过 LAN 重连。
- **运营侧（可与 Step 1 并行）**：
  - [ ] 申请 **Apple Developer Program（$99/年）**（审核通常 1–3 天）
  - [ ] 注册 **Lemon Squeezy**（或 **Creem**）个人账号及 **Cloudflare / Resend** 免费账号
