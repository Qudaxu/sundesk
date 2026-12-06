# SunDeck V1.0 Phase 4 交付与验收记录

> **阶段**：Phase 4 — “小而美”全端 UI 视觉重做与商业化内测发版准备  
> **版本号**：`1.0.0-beta.1`  
> **日期**：2026-12-06  
> **状态**：用户已确认 Mac 和 Windows 端实机体验验收完成。正式授权与发布检查见 §3.3。
>
> **前置基线**：`e64a752`（Phase 3 闭环 `7630f5a` + Mac TCC/光标守护/签名修复）  
> **实施依据**：[V1_PHASE4_PLAN.md](./V1_PHASE4_PLAN.md)、[V1_UX_AND_DESIGN_SPEC.md](./V1_UX_AND_DESIGN_SPEC.md)、[V1_COMMERCIAL_ROADMAP.md](./V1_COMMERCIAL_ROADMAP.md)（§3 Phase 4）、[AGENTS.md](../AGENTS.md)

---

## 1. 本阶段核心交付物

### 1.1 Mac 端极简视觉重构（`apps/mac-companion`）
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `UI/DesignSystem.swift` | 新增 | 统一 Light/Dark 语义色板、`SunDeckAppearancePreference`（跟随系统/浅色/深色）、`SDDivider`/`SDStatusDot`/`SDSurfaceGroup` 与 `SDQRCodeGenerator`，零装饰性 Emoji。 |
| `UI/SunDeckMenuBarView.swift` | 新增 | macOS 原生极简 `.menu` 菜单栏（1 级高频项 + 2 级子菜单）：顶部状态行、缺权限提示、1 级 `发送文件到 Windows…`（直接唤起文件选择器，规避 `.window` Popover 拖放失焦问题）、2 级 `最近互传`（含取消发送/定位文件/打开接收文件夹）、2 级 `键位习惯`（模式切换与输入开关）、1 级 `保持 Mac 不休眠` / `双向剪贴板同步`、底栏 `配对设备…` / `设置…` / `退出`。 |
| `UI/SettingsWindow.swift` | 新增 | `640×480pt` 标准 `NavigationSplitView` 设置窗，6 个分组：`通用与显示`（外观/登录自启 `SMAppService`/清晰度/防休眠）、`设备配对`（6 位 `tabular-nums` 配对码/二维码/一键配对口令/已配对设备撤销）、`键位与输入`、`文件与剪贴板`（含屏幕边缘拖放条开关）、`授权`、`高级与诊断`（默认折叠 `DisclosureGroup` 收纳端口、证书指纹、网卡、配置回滚、重开向导、虚拟屏重置、日志目录）。 |
| `UI/SunDeckApp.swift` & `UI/OnboardingWindow.swift` | 重构 | 保持原生 `.menuBarExtraStyle(.menu)` 并收拢为极简 1/2 级菜单，移除 30+ 项旧开发文本菜单与冗余独立授权 Sheet；删除旧独立 `UI/PairingWindow.swift`，统一路由至 `SettingsWindow`。 |
| `Core/IPC/IPCProtocol.swift` & `apps/mac-cli/Sources/SunDeckCLICore/EnvParser.swift` | 更新 | 版本号统一升级至 `1.0.0-beta.1`。 |

### 1.2 Windows 端极简主控台、设置、向导与 UU 风格悬浮控制坞（`apps/win-companion`）
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `frontend/src/index.css` | 重构 | 移除旧 `#0b1220` 硬编码，全面采用 Light/Dark `--sd-*` 语义 Token，支持 `data-theme="system\|light\|dark"` 与 `prefers-reduced-motion`、新增悬浮控制坞与子面板微动效关键帧。 |
| `frontend/src/App.tsx` | 重构 | 彻底消除深蓝径向渐变、顶栏 4 枚技术徽章与主屏 IP/指纹暴露；重构为极简单页主控台（单状态点 + 齿轮、中央 Mac 图标与唯一主按钮“连接我的 Mac / 回到远程画面”、紧凑文件互传与合并最近 4 条收发记录、极简底栏）与二级设置页（`← 返回`，含外观切换与默认折叠“高级与诊断”）。 |
| `frontend/src/onboarding/OnboardingWizard.tsx` | 更新 | 迁移至 Light/Dark `--sd-*` 语义 Token，零破坏 Phase 3 状态机与 `onboarding-tailscale.test.mjs`。 |
| `frontend/src/dock/{CollapsedStrip,ExpandedBar,FloatingDockApp}.tsx` | 精修 | 按 UU 远程控制坞交互逻辑升级：收起态升级为带在线/未读微点与握持纹理的贴边小把手；展开态升级为紧凑玻璃控制胶囊（延迟状态微胶囊 + 显示/键位/文件/会话分组 + 醒目一键 `回Win` + 主动收起按钮），子面板接入平滑淡入动效与高 DPI 锐利 1px 描边。 |
| `src/ui/SettingsWindow.cpp` | 更新 | 窗口默认尺寸收敛为 DPI 自适应 `540×640px`（最小 `480×560px`），标题改为 `SunDeck`，接入 Win11/Win10 原生浅/深色标题栏同步（`DWMWA_USE_IMMERSIVE_DARK_MODE`）及主题匹配启动底色。 |

### 1.3 授权正式化、严格门控预拦与脱敏加固
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `src/license/LicenseVerifier.hpp` & `scripts/verify-license-pubkey-sync.py` | 更新/新增 | Windows 支持编译期 `-DSUNDECK_LICENSE_PUBKEY_HEX` 覆盖与源码默认常量双通道；新增跨端公钥一致性校验脚本。 |
| `docs/RELEASE_SIGNING_AND_LICENSING.md` | 新增 | 离线冷存 Ed25519 私钥生成、`SUNDECK1` 签发、生产公钥替换与 Mac/Win 签名公证/打包操作手册（严禁私钥入库）。 |
| `src/sync/SyncClientService.cpp` & `tests/LicenseVerifierTests.cpp` | 更新 | 补齐 `SUNDECK_ENFORCE_LICENSE=1` 下 Windows 本地剪贴板图片发送与托盘/快捷键文件上传的友好 `LICENSE_PRO_REQUIRED` 预拦；扩展 Catch2 严格门控断言。 |
| `src/logging/Redactor.cpp` | 加固 | 将 Windows 日志 PIN 脱敏范围由 `\d{6}` 扩展为 `\d{4,8}`，与 Mac 端对齐，同时覆盖 4 位 Sunshine PIN 与 6 位 SunDeck PIN。 |

### 1.4 商业化内测发版打包脚本
| 文件 | 变更 | 说明 |
| :--- | :---: | :--- |
| `scripts/build-mac.sh` | 升级 | 支持 `SUNDECK_VERSION`（默认 `1.0.0-beta.1`）、`--notarize-preflight` 签名/公证预检、跨端公钥一致性检查，以及内置 `/Applications` 拖放软链与 `hdiutil verify` 校验的 `dist/SunDeck-macOS-1.0.0-beta.1.dmg`。 |
| `scripts/installer/SunDeck.iss` & `scripts/package-win.ps1` | 新增 | Inno Setup 6 安装包脚本（Per-User 免管理员安装、原生中文、自动检测 WebView2 Runtime、零上游 GPL 二进制合规拦截），产出 `dist\SunDeck-Setup-1.0.0-beta.1-x64.exe`。 |

---

## 2. 本机（macOS）已实测验证结果

| 验证项 | 命令 | 实际结果 |
| :--- | :--- | :--- |
| **公钥一致性校验** | `python3 scripts/verify-license-pubkey-sync.py` | ✅ **OK**：Mac 与 Windows 默认 Ed25519 公钥一致（`8237eb4fe6a1...ac641773`）。 |
| **Mac 签名/公证预检** | `./scripts/build-mac.sh --notarize-preflight` | ✅ **Exit 0**：`codesign`/`hdiutil`/`notarytool`/`stapler` 就绪；当前钥匙串暂未导入 `Developer ID Application` 证书（待导入后即可一键公证）。 |
| **Mac 全量单测 + Release + DMG** | `./scripts/build-mac.sh --dmg` | ✅ **Exit 0**：`SunDeckCoreTests` **97/97 passed (0 failures)**、`SunDeckCLITests` **3/3 passed (0 failures)**；`dist/SunDeck.app` (`1.0.0-beta.1`) 签名校验通过；`dist/SunDeck-macOS-1.0.0-beta.1.dmg` 生成且 `hdiutil verify` 为 **VALID**。 |
| **Windows 前端构建与单测** | `cd apps/win-companion/frontend && npx tsc --noEmit && npm run build && node --test tests/onboarding-tailscale.test.mjs` | ✅ **Exit 0**：TypeScript 零错误、`vite build` 1.02s 输出成功、单测 **4/4 pass (0 fail)**。 |
| **Draft 2020-12 Schema 校验** | `mise x uv@0.13.9 -- uv run --offline --with jsonschema --with referencing ...` | ✅ **ALL_SCHEMAS_VALIDATED_OK (11 schemas)**。 |
| **合规与红线扫描** | Hook / 私钥 / 依赖白名单核查 | ✅ **通过**：Windows 零 `WH_KEYBOARD_LL`/`SendInput`/`SetWindowsHookEx`/子类化；仓库零私钥；`Package.swift` / `vcpkg.json` / `package.json` 零新增非白名单依赖；未触碰 Phase 4 后跨网遗留专项。 |

---

## 3. Windows 验收结果

### 3.1 构建与安装

- MSVC Release 构建通过，Catch2 **65/65**、前端 **4/4**、Draft 2020-12 Schema **11/11**，跨端默认 Ed25519 公钥一致。
- 已完成临时目录下的当前用户安装、启动及卸载。安装包包含程序、WebView2 Loader、vcpkg 运行时 DLL 和许可声明、前端静态资源。卸载移除程序目录和相应注册项，WebView2 用户数据保存在 `%LOCALAPPDATA%\SunDeck\WebView2`。
- 本轮最终验收包为 `dist\phase4-file-drop\SunDeck-Strict-Free-Setup-1.0.0-beta.1-x64.exe`，使用默认公钥，Authenticode 状态为 `NotSigned`。从托盘退出 SunDeck 后可覆盖安装到原目录。严格验收包在安装目录写入强制启用标记，普通安装包覆盖安装时会清除该标记。

### 3.2 实机确认与回归证据

- **用户确认**：2026-12-06 完成 Windows 实机体验验收。Mac 端体验此前已由用户确认。
- **主控台与设备**：修复共用开关圆钮定位，实现原生标题栏浅深色同步、授权入口定位。新增多 Mac 已配对设备列表，按设备隔离 DPAPI 凭据与授权缓存；一次只连接一台当前 Mac。双设备持久化和授权隔离通过自动化回归。
- **全屏控制坞**：局域网 Moonlight 全屏串流已在实机验证。控制坞收起时保留细把手，悬停露出按钮，点击打开一级菜单，悬停显示二级菜单。浏览器模拟 100%、125%、150%、200% 验证把手、拖动与会话/文件菜单切换时的定位。「返回控制端」用于控制坞，「返回远程桌面」用于主控台和托盘。
- **严格 Free**：通过隔离 Windows 实例确认强制验收包首次启动即为严格模式。触发与托盘共用的发送检查时弹出 Pro 提示，跳过文件选择器；原生同步服务返回 `LICENSE_PRO_REQUIRED`，未创建上传任务。原生 WebView2 中验证将 TXT、ZIP 拖到文件互传栏时，显示 Pro 拦截提示，未打开或下载文件。接收文件夹入口和发送文件入口已分别命名。
- **离线 Pro**：隔离构建使用公开 V1 测试向量验证 Pro 激活、DPAPI 保存和离线重启恢复。

### 3.3 正式授权与发版检查

- 正式包双端 Pro 文件、图片实传缺少匹配的 Pro Key，实传结果待记录。双 Mac 真实主机切换未取得单项实测记录。
- 生产公钥替换、Windows 正式签名、macOS Developer ID 签名与公证按 [发版签名和授权手册](./RELEASE_SIGNING_AND_LICENSING.md) 执行。
