# SunDeck V1.0 Phase 4 交付报告与 Windows 机验收交接清单

> **阶段**：Phase 4 — “小而美”全端 UI 视觉重做与商业化内测发版准备  
> **版本号**：`1.0.0-beta.1`  
> **日期**：2026-12-06  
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

## 3. Windows 机验收与双端实机检查清单

### 3.1 Windows 编译、全量 CTest 与 Inno Setup 安装包验证
```powershell
# 1. 编译 Release 并运行全量 Catch2 CTest（保持 /W4 /utf-8 /permissive-）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-win.ps1 -VcpkgRoot D:\software\vcpkg
ctest --test-dir apps\win-companion\build --output-on-failure -C Release

# 2. 构建 Inno Setup 正式安装包（需已安装 Inno Setup 6）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\package-win.ps1 -VcpkgRoot D:\software\vcpkg
```
**通过标准**：
- [ ] CTest 全量通过（**≥63/63**，0 failures）。
- [ ] `dist\SunDeck-Setup-1.0.0-beta.1-x64.exe` 成功生成，并在干净目录完成 Per-User 安装、启动、系统托盘运行与干净卸载；安装目录仅含 `SunDeckWinCompanion.exe`、`WebView2Loader.dll` 与 `ui\`（零上游 GPL 二进制）。

### 3.2 双端真机视觉、DPI 与严格门控验收
- [ ] **Mac 视觉**：重启加载最新 `dist/SunDeck.app`，验证原生极简 `.menu` 菜单栏 1/2 级项（`发送文件到 Windows…`、`最近互传`、`键位习惯`、防休眠/剪贴板）与 6 栏设置窗（浅/深色切换、高级与诊断默认折叠）体验正常。
- [ ] **Windows 视觉与 DPI**：打开 `SunDeck` 主控台，确认 `540×640px` 极简留白布局与 Win11 原生浅/深色标题栏同步；在全屏远程 Mac 时验证 UU 风格悬浮控制坞在 100% / 125% / 150% / 200% 缩放下清晰锐利，边缘把手、一键 `回Win` 与主动收起顺手。
- [ ] **严格门控复测**：以 `SUNDECK_ENFORCE_LICENSE=1` 启动验证 Free 态下主控台/托盘/剪贴板图片友好预拦，导入有效 Pro Key 后全能力解锁。
- [ ] **生产发布前最后两步**：
  1. 按 [RELEASE_SIGNING_AND_LICENSING.md](./RELEASE_SIGNING_AND_LICENSING.md) 在离线机生成生产 Ed25519 密钥对并替换双端公钥；
  2. 导入 Apple Developer ID 证书并配置 `APPLE_NOTARY_PROFILE`，执行 `./scripts/build-mac.sh --dmg` 产出已公证装订的正式 DMG。
