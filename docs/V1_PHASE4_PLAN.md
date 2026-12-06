# SunDeck V1.0 Phase 4 实施计划：“小而美”全端 UI 视觉重做与商业化内测发版准备

> **阶段**：Phase 4 — 全端极简视觉重构 + 商业化内测发版收口  
> **创建日期**：2026-12-06  
> **前置基线**：`e64a752`（Phase 3 闭环 `7630f5a` + Mac TCC/光标守护/签名修复），Mac `91/91 + 3/3`、Win `63/63`、Win 前端 `4/4`、Schema `11/11`  
> **实施依据**：[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)（§3 Phase 4, §4）、[V1_UX_AND_DESIGN_SPEC.md](./V1_UX_AND_DESIGN_SPEC.md)（§2–§6）、[MILESTONE_4_HANDOFF.md](./MILESTONE_4_HANDOFF.md)（§6.2）、[AGENTS.md](../AGENTS.md)

---

## 1. 已拍板决策（Product Sign-Off）

1. **外观模式与 Mac 边缘拖放条**：
   - 双端默认跟随系统 Light/Dark，并在“设置 → 通用”中提供 `外观：跟随系统 / 浅色 / 深色` 手动切换。
   - Mac 端保留 `MacFileDropDock.swift`（默认开启，开关收纳进“设置 → 文件与剪贴板”），视觉统一到新设计 Token。
2. **Windows 主控台窗口尺寸与标题栏**：
   - `SettingsWindow.cpp` 默认尺寸由 `980×780` 收敛为 **`540×640px`（最小 `480×560px`，Per-Monitor DPI 自适应）**，窗口标题统一为 `SunDeck`，并同步系统/应用浅深色原生标题栏（`DWMWA_USE_IMMERSIVE_DARK_MODE`）。
3. **Ed25519 生产公钥替换机制**：
   - 采用**双通道公钥机制**：源码默认常量 + 可选构建期环境变量 `SUNDECK_LICENSE_PUBKEY_HEX` 覆盖，并增加跨端公钥一致性校验脚本与离线冷存密钥生成/签发文档（生产私钥严禁入库）。
4. **Windows 安装器选型**：
   - 选用 **Inno Setup**（生成单文件 `SunDeck-Setup-x64.exe`），默认 Per-User 免管理员安装至 `%LOCALAPPDATA%\Programs\SunDeck`，原生中文安装向导、自动检测 Edge WebView2 Runtime、仅打包 SunDeck 自身产物（零上游 GPL 二进制）。
5. **内测版本号与 Mac 签名/公证**：
   - 双端统一版本号为 **`1.0.0-beta.1`**。
   - Mac 端升级 `scripts/build-mac.sh` 补齐 `/Applications` 拖放布局 DMG、版本参数化与 Developer ID / Notarization 完整流程及预检开关（支持无 Developer ID 证书时的本地预演验签与有证书时一键公证）。
6. **悬浮控制坞 UU 远程风格 UX 精修（用户追加要求）**：
   - 在保留右侧安全贴边避让 macOS 菜单栏的前提下，按 **UU 远程控制坞交互逻辑** 精修收起态/展开态与子面板体验：增强边缘把手可发现性与拖拽手感、优化展开控制栏与一级常用操作（直达显示/键位/文件/切回 Win/会话）的信息密度与分层、避免冗长生硬横条感，提升 100%–200% DPI 清晰度与浅深色玻璃质感。

---

## 2. 严格红线与边界

- **严禁插队 Phase 4 后遗留专项**：不触碰 [V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md](./V1_POST_PHASE4_REMOTE_ROAMING_PLAN.md) 中的热点/Tailscale DERP 串流与 Phase 3 历史非阻断专项。
- **GPL-3.0 隔离与依赖白名单**：不引入任何非白名单依赖，不在仓库或安装包内打包任何 Sunshine / Moonlight / Tailscale 源码或二进制。
- **Windows 零 Hook 不变量**：保持零 `WH_KEYBOARD_LL` / `SendInput` / `SetWindowsHookEx` / `Moonlight.exe` 注入。
- **既有基线零退化**：Mac `≥91/91 + 3/3`、Win `≥63/63`、Win 前端 `≥4/4`、Schema `11/11`。

---

## 3. 分步实施清单

### Step 4.1：Mac 端极简视觉重构（`apps/mac-companion/UI/`）
- 新建 `DesignSystem.swift`：语义色板、间距/圆角常量、外观模式管理（`system` / `light` / `dark` 同步 `NSApp.appearance`）、统一分段控件/状态点/分割线组件，清除所有装饰性 Emoji。
- 新建 `MenuBarPopoverView.swift` 并将 `SunDeckApp.swift` 从 `.menuBarExtraStyle(.menu)` 重构为 `.menuBarExtraStyle(.window)`（`300pt` 宽紧凑原生毛玻璃 Popover）：
  - 顶部设备名 + 在线状态点；缺“屏幕录制/辅助功能”权限时显示单行琥珀色引导条；
  - 拖放/点击选择文件发给 Windows 区域（传输中切换为细进度条 + 取消）；
  - 高频控制：键位习惯分段控件（`办公 | Mac | 直通`）、保持 Mac 不休眠开关、双向剪贴板开关；
  - 最近互传 1 条 + 一键打开接收文件夹；
  - 极简底栏：`配对设备` · `设置…` · `退出`。
- 新建 `SettingsWindow.swift`（`640×480pt` `NavigationSplitView`）：
  - 6 个分组：`通用与显示`（含外观切换、开机启动、清晰度偏好、防休眠）、`设备配对`（6 位 `tabular-nums` 配对码 + 二维码 + 一键配对口令 + 已配对设备列表）、`键位与输入`、`文件与剪贴板`（含边缘拖放条开关）、`授权`、`高级与诊断`（`DisclosureGroup` 默认折叠：同步端口、证书指纹、网卡地址、`sunshine.conf.bak` 还原、重开向导、虚拟屏排障、日志文件夹）。
  - 收编原 `PairingWindow.swift` 与独立 `LicenseActivationSheetView` 入口（调用方统一跳转至设置窗对应 Tab）。
- 统一 `OnboardingWindow.swift` 与 `MacFileDropDock.swift` 视觉语言，去除冗余术语与 Emoji。

### Step 4.2：Windows 端极简主控台、设置、向导与 UU 风格悬浮控制坞精修
- **前端（`apps/win-companion/frontend/src/`）**：
  - `index.css`：彻底移除旧 `#0b1220` 硬编码，统一为 Light/Dark `--sd-*` 变量，支持 `data-theme="light|dark|system"` 显式切换与 `prefers-color-scheme` 自动跟随。
  - `App.tsx`：重写为单页主控台（`540×640px` 视口高留白单列布局：极简顶栏 + 单状态点 + 齿轮入口；中央 Mac 图标/名称/路由与延迟 + 唯一主按钮“连接我的 Mac / 回到远程画面” + 轻摘要；紧凑拖放发文件区 + 合并最近 4 条收发记录；极简底栏）+ 二级设置页（`← 返回`：连接与画质、文件与快捷键、外观与通用、授权、默认折叠的“高级与诊断”）。
  - `OnboardingWizard.tsx`：全量迁移至 `--sd-*` Light/Dark 语义 Token，零破坏 Phase 3 状态机与 `onboarding-tailscale.test.mjs`。
  - `dock/*`（UU 远程风格精修）：
    - 收起态：精致半透明贴边胶囊把手（高对比双层描边 + 轻指示点 + 悬停微展开提示 + 垂直拖拽调高）；
    - 展开态：紧凑圆角玻璃悬浮胶囊（状态延迟微胶囊 + 图标带清晰分组与提示 + 一键切回 Windows 醒目直达 + 快速关闭/收起 + 避免僵硬扁平长横条）；
    - 子面板：统一 `1px` 细分割线、高 DPI 锐利图标与圆角、更自然的切换动效（`120/160/180ms` + `prefers-reduced-motion`）与浅/深色毛玻璃对比度。
- **C++ 壳层（`apps/win-companion/src/ui/SettingsWindow.{hpp,cpp}`）**：
  - 默认尺寸收敛为 DPI 缩放后的 `540×640px`（`WM_GETMINMAXINFO` 限制最小 `480×560px`），标题改为 `SunDeck`；
  - 接入 `DwmSetWindowAttribute(DWMWA_USE_IMMERSIVE_DARK_MODE)` 随系统浅/深色自动同步标题栏，更新离线 fallback HTML 视觉。

### Step 4.3：授权正式化与 Windows `SUNDECK_ENFORCE_LICENSE=1` 友好预拦
- 双端公钥双通道支持：
  - Mac `Ed25519LicenseVerifier.swift` 与 Win `LicenseVerifier.{hpp,cpp}` 均支持构建期宏/生成文件注入公钥（环境变量 `SUNDECK_LICENSE_PUBKEY_HEX`）或源码默认常量，提供 `scripts/verify-license-pubkey-sync.py` 校验双端默认公钥字节一致；
  - 新增 `docs/RELEASE_SIGNING_AND_LICENSING.md`：说明离线冷存 Ed25519 私钥生成、离线签发 `SUNDECK1...` 授权码、生产公钥替换与验证流程（严禁私钥入库）。
- Windows 严格门控友好预拦：
  - `SyncClientService` / `main.cpp`：当 `SUNDECK_ENFORCE_LICENSE=1` 且为 Free 时，在本地拦截文件上传（主控台/拖放/托盘/快捷键）与剪贴板图片发送，向 UI 返回结构化友好提示 `LICENSE_PRO_REQUIRED`（不触发无谓网络请求、不静默失败）；
  - `App.tsx`：主控台上传区在严格 Free 门控下展示温和 Pro 锁定引导条并支持一键跳转“设置 → 授权”；
  - 补充 Catch2 单测覆盖本地严格门控预拦。

### Step 4.4：隐私、日志脱敏与合规复核
- 全量审计 Mac `StructuredLogger` 与 Win `Redactor`：确认 Bearer Token、`Basic <base64>`、配对 PIN、`--creds`、`"password"`、`SUNDECK1...` License Key、剪贴板敏感文本 100% 脱敏，补充边界回归测试。
- 复核 `Package.swift`、`vcpkg.json`、`package.json` 依赖白名单与 Windows 零 Hook / 零 `SendInput` 静态扫描。

### Step 4.5：双端发版打包与预演
- **Mac (`scripts/build-mac.sh`)**：
  - 支持 `SUNDECK_VERSION`（默认 `1.0.0-beta.1`）与 `SUNDECK_BUILD_NUMBER` 写入 `Info.plist`；
  - `--dmg` 阶段使用临时 staging 目录内置 `SunDeck.app` + `/Applications` 软链生成标准拖放安装 `dist/SunDeck-macOS-1.0.0-beta.1.dmg`；
  - 完善 Developer ID + Hardened Runtime + `notarytool` + `stapler` 与 `--notarize-preflight` 预检，本机实测构建与挂载校验。
- **Windows (`scripts/installer/SunDeck.iss` + `scripts/package-win.ps1`)**：
  - 编写 Inno Setup 脚本（原生中文、Per-User 安装、`1.0.0-beta.1`、自动检测 WebView2 Runtime、打包 `SunDeckWinCompanion.exe` + `WebView2Loader.dll` + `ui\`、零上游 GPL 二进制）；
  - 编写 `scripts/package-win.ps1` 一键调用 `build-win.ps1` 与 `ISCC.exe` 产出 `dist\SunDeck-Setup-1.0.0-beta.1-x64.exe`。
- 输出 `docs/V1_PHASE4_HANDOFF.md`（含 Windows 机编译/安装包验收清单与内测盲测清单）。

---

## 4. 验收结果（DoD）

- [x] Mac：`./scripts/build-mac.sh --dmg` 通过，核心测试 97/97、CLI 3/3，DMG 校验通过。
- [x] Windows 前端：TypeScript、Vite 构建通过，单测 4/4。
- [x] Windows 原生：MSVC Release 使用 `/W4 /utf-8 /permissive-` 构建通过，Catch2 65/65。Inno Setup 生成验收包，本机安装和卸载通过。
- [x] 协议与合规：11/11 Schema 校验通过，跨端默认公钥一致。未新增第三方依赖，Windows 保持只读进程观察和零键盘钩子。
- [x] 用户确认 Mac 与 Windows 端实机体验验收完成，严格 Free 拦截已复验。
- [ ] 正式包 Pro 双端文件和图片实传、双 Mac 真实主机切换，以及正式签名分发，见 [Phase 4 验收记录](./V1_PHASE4_HANDOFF.md)。
