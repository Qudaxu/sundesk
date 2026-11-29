# SunDeck Milestone 2 实现计划：Windows 端基础底座与 Mac 端 B2 输入引擎

> **状态**：✅ 方案 B2 已在 `apps/mac-companion` 正式落地，自动化测试（`SunDeckCoreTests` 38/38、`SunDeckCLITests` 3/3 + Win `Catch2` 59/59 基线）与真机 DoD #1–#5 已于 2026-11-29 全部通过（见 §6 & `MILESTONE_2_INPUT_RESEARCH.md`）
> **目标里程碑**：Milestone 2（高频痛点闭环：B2 Mac 原生键位引擎 + 远程光标防消失守护 + Win 伴侣底座）
> **技术栈**：`Swift 5.10+ / CoreGraphics CGEventTap / AppKit`（`apps/mac-companion`）+ `C++20 + CMake + vcpkg + MSVC + 原生 Win32 API + Edge WebView2`（`apps/win-companion`）
> **关联规范**：[AGENTS.md](../AGENTS.md)、[SunDeck_PRD.md](./SunDeck_PRD.md)（§6.2 & §7 Milestone 2）、[keymap.schema.json](../packages/protocol-schemas/keymap.schema.json)、[MILESTONE_2_INPUT_RESEARCH.md](./MILESTONE_2_INPUT_RESEARCH.md)

---

## 1. 目标与范围边界

在 Windows 端落地 **Milestone 2**，解决“Windows 控 Mac 键位割裂与系统热键穿透”核心痛点，交付一个零 GPL/LGPL 依赖、低内存常驻、可热切换三种映射模式的原生 Windows 伴侣程序：

- **包含范围（Milestone 2）**：
  - `apps/win-companion/CMakeLists.txt`、`CMakePresets.json`、`vcpkg.json`：分层的 C++20 构建与依赖清单（严格白名单协议）。
  - `src/keymap/`：平台无关的纯 C++20 键位映射状态机与 `keymap_profiles.json` 配置加载/校验/原子持久化引擎（严格对齐 `keymap.schema.json`）。
  - `src/hook/`：独立 `std::thread` 运行 `WH_KEYBOARD_LL` + `SetWinEventHook(EVENT_SYSTEM_FOREGROUND)`，由 `KeyInjector` 混合投递（`PostMessage` 修饰键 + 带标记的 `SendInput` 普通键）并执行失焦防卡键释放。
  - `src/logging/`：基于 `spdlog` 异步非阻塞队列（`overrun_oldest`）的结构化轮转日志（输出至 `%LOCALAPPDATA%\SunDeck\logs\`，带敏感信息脱敏器）。
  - `src/ui/` & `src/main.cpp`：单实例互斥锁、原生 Win32 系统托盘（动态菜单 + 托盘轻提示 + `TaskbarCreated` 重建恢复）、Edge WebView2 设置窗口与 JSON `PostMessage` 双向桥接。
  - `frontend/`：基于 React 19 + TypeScript + Vite + Tailwind CSS v4 的设置页前端，由 WebView2 通过 `SetVirtualHostNameToFolderMapping` 加载（并附带无构建产物时的内置降级页）。
  - `tests/`：Catch2 v3 单元测试，完整覆盖三种模式、组合键重写、失焦防卡键、Schema 校验与日志脱敏。
  - `scripts/build-win.ps1`：Windows 一键构建前端、CMake Release 编译、CTest 执行及 `WebView2Loader.dll` / 前端静态资源打包脚本。
- **明确不包含（严格留待 Milestone 3 / 4）**：
  - 双向剪贴板同步模块（`src/clipboard/` 保持 `.gitkeep`）。
  - TLS 配对 / WebSocket / HTTP 文件上传模块（`src/sync/` 保持 `.gitkeep`）。
  - Ed25519 离线授权模块（`src/license/` 保持 `.gitkeep`）。
  - `vcpkg.json` 暂不引入 M3/M4 才使用的 `boost-beast`、`openssl`、`libsodium`，避免无谓编译耗时并严格遵守里程碑隔离铁律。

---

## 2. 核心底层设计规范（5 项已确认约束）

> [!IMPORTANT]
> 以下 5 项底层设计已全部确认，Windows 端编码实施必须严格遵守。

### 2.1 CMake 与 `vcpkg.json` 依赖清单（商业友好协议白名单）

严格遵守 `AGENTS.md` 第三方协议白名单（仅允许 `MIT`、`Apache-2.0`、`BSD-2-Clause`、`BSD-3-Clause`、`ISC`、`Zlib`、`BSL-1.0`），严禁引入任何 `GPL` / `AGPL` / 静态链接 `LGPL` 库（如 Qt）：

| 依赖项（`vcpkg.json` / `package.json`） | 用途 | 许可证 | 白名单合规 | 作用范围 |
| :--- | :--- | :--- | :---: | :--- |
| `nlohmann-json` | `keymap_profiles.json` 与 WebView2 Bridge JSON 编解码 | `MIT` | ✅ | 全平台（Core + App + Tests） |
| `spdlog`（传递依赖 `fmt`） | 异步非阻塞结构化轮转文件日志 | `MIT`（`fmt`: `MIT`） | ✅ | Windows App |
| `webview2` | Edge WebView2 SDK（动态分发 `WebView2Loader.dll`） | `BSD-3-Clause` | ✅ | 仅 Windows (`"platform": "windows"`) |
| `wil` | Windows Implementation Libraries（WebView2 COM 智能指针） | `MIT` | ✅ | 仅 Windows (`"platform": "windows"`) |
| `catch2` (v3) | 键位状态机、配置校验、日志脱敏单元测试 | `BSL-1.0` | ✅ | Tests（与 PRD §5.2 及 AGENTS.md 一致） |
| `react`, `react-dom`, `vite`, `@vitejs/plugin-react`, `tailwindcss` v4, `@tailwindcss/vite` | WebView2 设置页前端构建 | `MIT` | ✅ | `frontend/` |
| `typescript` | 前端类型检查 | `Apache-2.0` | ✅ | `frontend/` |
| `lucide-react` | 设置页矢量图标 | `ISC` | ✅ | `frontend/` |

- **分层 Target 设计（`CMakeLists.txt`）**：
  1. `sundeck_keymap_core`（`STATIC` 纯 C++20 库，不依赖 `<windows.h>`）：包含 `VirtualKeys`、`KeymapConfig`、`KeymapEngine`、`Redactor`，使状态机逻辑 100% 确定性且可脱离 GUI 独立单测。
  2. `sundeck_win_tests`（Catch2 v3 可执行文件）：链接 `sundeck_keymap_core` + `Catch2::Catch2WithMain`，通过 `catch_discover_tests` 注册至 CTest。
  3. `SunDeckWinCompanion`（`WIN32` GUI 可执行文件，在 `if(WIN32)` 下构建）：链接 `sundeck_keymap_core`、`spdlog`、`WIL`、`WebView2`（兼容 `unofficial-webview2` 与原生 `find_path`/`find_library` 查找）及原生 Win32 系统库（`user32`, `shell32`, `ole32`, `shlwapi`, `advapi32`, `dwmapi`）；嵌入 Per-Monitor V2 DPI 感知清单（`app.manifest`）；构建后自动复制 `WebView2Loader.dll` 与 `frontend/dist/` 至输出目录。

---

### 2.2 `WH_KEYBOARD_LL` 独立钩子线程、微秒级回调与优雅卸载

```mermaid
sequenceDiagram
    participant UI as 主线程 (Win32 Tray / WebView2)
    participant Hook as 钩子线程 (std::thread, HIGHEST)
    participant OS as Windows win32k / User32
    participant Log as spdlog 异步写线程

    UI->>Hook: Start() 启动 std::thread
    Hook->>Hook: PeekMessageW 创建消息队列
    Hook->>OS: SetWindowsHookExW(WH_KEYBOARD_LL, ...)
    Hook->>OS: SetWinEventHook(EVENT_SYSTEM_FOREGROUND, ...)
    Hook->>OS: GetForegroundWindow() 初始化焦点状态
    Hook-->>UI: promise 回传 hookThreadId 与启动结果

    loop Win32 消息循环 (GetMessageW / DispatchMessageW)
        OS->>Hook: LowLevelKeyboardProc(nCode, wParam, lParam)
        alt dwExtraInfo == 0x53554E44 或 !isMoonlightFocused
            Hook-->>OS: 立即 CallNextHookEx (亚微秒返回)
        else Moonlight 聚焦的物理按键
            Hook->>Hook: KeymapEngine::ProcessKey() (栈上固定数组, 零堆分配)
            opt 需要改写或吞掉
                Hook->>OS: KeyInjector 混合投递（PostMessage 修饰键 + SendInput 普通键）
                Hook-->>OS: return 1 (吞掉原始事件)
            end
        end
        OS->>Hook: WinEventProc(EVENT_SYSTEM_FOREGROUND)
        Hook->>Hook: QueryFullProcessImageNameW 检测 Moonlight.exe
        opt 焦点 true -> false
            Hook->>OS: 遍历 injectedKeys[256]，KeyInjector 批量释放
            Hook->>Log: 非阻塞异步队列入队 (overrun_oldest)
            Hook->>UI: PostMessageW(WM_SUNDECK_STATE_CHANGED)
        end
    end

    UI->>Hook: Stop() -> PostThreadMessageW(hookThreadId, WM_QUIT, 0, 0)
    Hook->>OS: 释放残余 injectedKeys -> UnhookWinEvent -> UnhookWindowsHookEx
    UI->>Hook: hookThread.join()
```

- **微秒级回调硬约束**：
  - `LowLevelKeyboardProc` 路径中**严禁**任何磁盘 I/O、同步日志落盘、阻塞互斥锁、COM/WebView2 调用或堆内存分配（`KeyDecision` 使用栈上固定容量 `std::array<InjectedKeyEvent, 8>`）。
  - `AsyncLogger` 采用 `spdlog::async_logger` + `4096` 槽位环形队列 + **`spdlog::async_overflow_policy::overrun_oldest`**（队列满时覆盖最旧日志，绝不阻塞钩子线程）；高频普通按键不打日志，仅记录生命周期、焦点切换、模式热切换与异常事件。
  - **无锁配置热更新**：主线程修改模式或暂停状态时，将新配置写入线程安全待应用槽后通过 `PostThreadMessageW(hookThreadId_, WM_SUNDECK_APPLY_CONFIG, 0, 0)` 通知钩子线程在消息循环间隙应用（切换前先批量释放当前未抬起注入键），避免与回调争锁触发 Windows 300ms 低级钩子超时静默卸载。
- **单线程串行化收益**：`WH_KEYBOARD_LL` 与 `SetWinEventHook(WINEVENT_OUTOFCONTEXT)` 同驻钩子线程消息循环，保证 `LowLevelKeyboardProc` 与 `WinEventProc` 严格串行访问 `KeymapEngine` 与 `injectedKeys`，杜绝跨线程竞态。
- **优雅卸载**：`Stop()` 调用 `PostThreadMessageW(hookThreadId_, WM_QUIT, 0, 0)` 唤醒 `GetMessageW` 退出循环，钩子线程依次执行“释放所有残余注入键 → `UnhookWinEvent` → `UnhookWindowsHookEx`”，随后主线程 `join()` 回收。

---

### 2.3 `SendInput` 固定魔数 `kSunDeckExtraInfo = 0x53554E44` 防无限递归

- 定义全局常量：`constexpr std::uintptr_t kSunDeckExtraInfo = 0x53554E44;`（ASCII `"SUND"`）。
- **钩子入口首行放行**：
  ```cpp
  if (nCode != HC_ACTION || lParam == 0) {
      return CallNextHookEx(nullptr, nCode, wParam, lParam);
  }
  const auto* kb = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
  if (kb->dwExtraInfo == static_cast<ULONG_PTR>(kSunDeckExtraInfo)) {
      return CallNextHookEx(nullptr, nCode, wParam, lParam);
  }
  ```
- **混合投递规范（`KeyInjector`）**：
  - 修饰键通过 `PostMessageW` 直接发往当前 Moonlight 前台窗口；普通键通过 `SendInput` 进入 Moonlight 的原始输入路径。二者不能混用“全 PostMessage”（普通键不会进入串流输入路径）或“全 SendInput”（Win 组合键会被本地 Shell 抢占）。
  - 每条 `SendInput` 的 `INPUT` 均填充 `wVk`、`wScan = MapVirtualKeyW(wVk, MAPVK_VK_TO_VSC)`、`dwExtraInfo = kSunDeckExtraInfo`；修饰键的 `PostMessageW` 使用相同扫描码构造 `lParam`。
  - **扩展键标志**：`SendInput` 对 `VK_DELETE`、方向键、翻页键等扩展键附带 `KEYEVENTF_EXTENDEDKEY`；`PostMessageW` 对修饰键设置 `lParam` bit 24，防止 Moonlight 误判左右修饰键或丢弃 `Command`。
  - **Windows 开始菜单弹出抑制**：修饰键只经 `PostMessageW` 投递，Windows Shell 的逻辑输入状态不包含合成 `LWin`，因此单点也不会触发开始菜单。引擎仍生成 `0xE8` 掩码事件以保持状态机契约，`KeyInjector` 会过滤该不再需要的掩码。

---

### 2.4 焦点感知 (`SetWinEventHook`) 与失焦批量防卡键 (`injectedKeys[256]`)

- **焦点判定（`FocusMonitor`）**：
  - 监听 `EVENT_SYSTEM_FOREGROUND`（钩子启动瞬间同时对 `GetForegroundWindow()` 做初始状态同步）。
  - 收到前台窗口 `HWND`（锁屏/UAC 时为 `nullptr` → 直接判 `false`）后，通过 `GetWindowThreadProcessId` + `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid)` + `QueryFullProcessImageNameW` 获取进程映像路径，大小写不敏感比对文件名是否为 `Moonlight.exe`（仅查内核进程信息，不向目标窗口发送消息，永不因目标进程挂起而阻塞）。
  - 结果写入 `std::atomic<bool> isMoonlightFocused_{false}`（钩子高频读使用 `memory_order_relaxed`，切换写与 UI 跨线程读使用 `release/acquire`）。
- **失焦防卡键兜底（`true → false`）**：
  - 当 `isMoonlightFocused_` 从 `true` 变为 `false`（点击任务栏、Alt+Tab、锁屏 `Win+L`、UAC 弹窗等）时，立即调用 `KeymapEngine::OnFocusLost()`：
    1. 遍历 `std::array<bool, 256> injectedKeys_`：先为所有仍为 `true` 的**普通键**生成释放事件，再为所有仍为 `true` 的**修饰键**生成释放事件（若含 `VK_LWIN` 则保留引擎侧 `0xE8` 掩码契约），并将对应位清零。
    2. 清空 `physicalDown_`、进行中的组合键重写表与 `Alt+Tab` 锁存状态。
    3. 交由 `KeyInjector` 在同一批次混合释放：普通键 `SendInput(KEYEVENTF_KEYUP)`，修饰键 `PostMessageW(WM_KEYUP)`，杜绝修饰键或字母键卡死。
- **非 Moonlight 焦点零干扰**：当 `isMoonlightFocused_ == false` 时，`LowLevelKeyboardProc` 入口直接 `CallNextHookEx` 放行，确保在记事本、桌面、浏览器中 `Win` 键和 `Ctrl+C/V` 100% 原生行为。

---

### 2.5 三种可热切换的键位状态机与 Catch2 v3 单元测试

完整对齐 `SunDeck_PRD.md`（§6.2.2–§6.2.3）与 `keymap.schema.json`：

| 模式 ID | 名称 | 核心映射与状态机逻辑 |
| :--- | :--- | :--- |
| `uu_office`（默认） | **UU 办公习惯模式** | 1. `LWin` → 拦截并重注入 `VK_LWIN`（由混合投递层抑制本地开始菜单，供 Mac 作为 `⌘ Command`；`Win+Space` 触发 Mac 聚焦搜索）；`LAlt` → `⌥ Option`；`LCtrl` → `⌃ Control`。<br>2. **12 组常用办公快捷键重写**：`LCtrl + {C, V, X, Z, A, S, F, W, T, R, N, P}` → 临时抬起远程 `LCtrl`，注入 `LWin + 目标键`（支持同时按住 `Shift` 如 `Ctrl+Shift+P/F/Z/T/N/V` 透传为 `Cmd+Shift+...`）；松开目标键时恢复仍处于物理按下状态的 `LCtrl`；支持**乱序松键**（先松 `LCtrl` 再松 `C`）与长按连发无卡键。<br>3. **重做重写**：`LCtrl + Y` → 临时抬起 `LCtrl`，注入 `LWin + LShift + Z`。<br>4. **应用切换**：`intercept_system_keys = true` 时，`LAlt + Tab` → 临时抬起 `LAlt` 并**锁存** `LWin` 按下 + 注入 `Tab`，支持按住 `LAlt` 连续多次按 `Tab` 切换 Mac 应用，松开 `LAlt` 时统一释放 `LWin`。<br>5. **保留原生能力**：`LCtrl + Tab` 保留 `⌃ Control + Tab`（切标签页）；`RCtrl + C` 保留原生 `Control + C`（终端 SIGINT）；`VK_DELETE` / `VK_BACK` 原样透传。 |
| `mac_physical` | **Mac 物理键位对齐** | 交换 `LAlt` (`VK_LMENU`) ↔ `LWin` (`VK_LWIN`)：`LAlt` 紧邻空格键输出 `VK_LWIN`（`⌘ Command`，由混合投递层抑制本地开始菜单），`LWin` 输出 `VK_LMENU`（`⌥ Option`）；`LCtrl` 组合键**不重写**。 |
| `bypass` | **直通模式 (Bypass)** | 关闭全部映射与系统键拦截，直接放行给 Moonlight 原生处理（仅保留模式热切换快捷键，便于切回）。 |

- **全局热切换与临时暂停快捷键**（Moonlight 聚焦时生效，也可随时通过托盘菜单 / WebView2 设置页切换）：
  - `Right Ctrl + Right Shift + M`：循环切换 `uu_office → mac_physical → bypass → uu_office`，切换前自动释放未抬起注入键，并弹出 Win32 托盘轻提示通知。
  - `Right Ctrl + Right Shift + P`：一键暂停 / 恢复键位引擎（不改变当前选中的 `active_profile`，方便在终端中临时密集使用 `Ctrl+C/D/Z`）。

---

## 3. 拟新增与修改文件清单

### Component 1: 构建与依赖配置（`apps/win-companion/` & `scripts/`）
- `[MODIFY]` `apps/win-companion/vcpkg.json`：精简为 Milestone 2 白名单依赖（`nlohmann-json`, `spdlog`, `catch2` + Windows 专属 `webview2`, `wil`）。
- `[MODIFY]` `apps/win-companion/CMakeLists.txt`：定义 `sundeck_keymap_core`、`sundeck_win_tests`、`SunDeckWinCompanion` 三个 Target，配置 C++20、`/W4 /utf-8`、WebView2 查找兼容与构建后自动复制 `WebView2Loader.dll` / `ui/`。
- `[NEW]` `apps/win-companion/CMakePresets.json`：提供 `win-msvc-debug` 与 `win-msvc-release` 一键预设。
- `[NEW]` `apps/win-companion/src/app.manifest`：Per-Monitor V2 DPI 感知与 Windows 10/11 兼容性清单。
- `[MODIFY]` `scripts/build-win.ps1`：封装前端构建、CMake Release 配置/编译、CTest 运行与产物校验。

### Component 2: 纯 C++20 键位映射引擎与配置层（`apps/win-companion/src/keymap/`）
- `[NEW]` `src/keymap/VirtualKeys.hpp`：`kSunDeckExtraInfo = 0x53554E44`、`kMenuMaskVk = 0xE8`、平台无关 VK 常量、扩展键/修饰键判定与 `VirtualKeyToken` 双向解析。
- `[NEW]` `src/keymap/KeymapConfig.hpp` / `.cpp`：三模式内置配置、`keymap.schema.json` 规范校验与 JSON 编解码、原子写回 `%LOCALAPPDATA%\SunDeck\keymap_profiles.json`。
- `[NEW]` `src/keymap/KeymapEngine.hpp` / `.cpp`：确定性零堆分配热路径状态机、`physicalDown_[256]`、`injectedKeys_[256]`、组合键重写、`Alt+Tab` 锁存与 `OnFocusLost()` 批量释放。

### Component 3: 异步脱敏日志模块（`apps/win-companion/src/logging/`）
- `[NEW]` `src/logging/Redactor.hpp` / `.cpp`：脱敏 Bearer Token、6 位 PIN、`SUNDECK1.*` License Key。
- `[NEW]` `src/logging/AsyncLogger.hpp` / `.cpp`：`spdlog::async_logger`（`overrun_oldest` + 5 MiB × 3 轮转）写入 `%LOCALAPPDATA%\SunDeck\logs\win-companion.log`。

### Component 4: Windows 底层键盘钩子与焦点监控（`apps/win-companion/src/hook/`）
- `[NEW]` `src/hook/FocusMonitor.hpp` / `.cpp`：`QueryFullProcessImageNameW` 精准判定前台进程是否为 `Moonlight.exe`。
- `[NEW]` `src/hook/KeyInjector.hpp` / `.cpp`：混合投递引擎输出；修饰键使用带扫描码的 `PostMessageW`，普通键使用栈上构造的 `INPUT` 批次（含 `dwExtraInfo = kSunDeckExtraInfo` 与扩展键标志）调用 `SendInput`。
- `[NEW]` `src/hook/KeyboardHookService.hpp` / `.cpp`：独立 `std::thread`、`WH_KEYBOARD_LL` + `SetWinEventHook`、无锁热切换消息与 `PostThreadMessageW(WM_QUIT)` 优雅卸载。

### Component 5: 原生 Win32 系统托盘与 WebView2 设置页（`apps/win-companion/src/ui/` & `src/main.cpp`）
- `[NEW]` `src/ui/AppMessages.hpp`：自定义 Win32 消息 ID。
- `[NEW]` `src/ui/TrayController.hpp` / `.cpp`：系统托盘图标、动态右键菜单、`NIF_INFO` 轻提示与 `TaskbarCreated` 恢复。
- `[NEW]` `src/ui/SettingsWindow.hpp` / `.cpp`：Edge WebView2 设置窗口、`SetVirtualHostNameToFolderMapping` 本地静态资源映射、Fallback 页面与 JSON `PostMessage` 双向 Bridge。
- `[MODIFY]` `src/main.cpp`：单实例互斥锁、COM 初始化、隐藏消息窗口、模块装配与 `WM_ENDSESSION` 优雅回收。

### Component 6: WebView2 前端设置页（`apps/win-companion/frontend/`）
- `[NEW]` `frontend/package.json`、`vite.config.ts`、`tsconfig.json`、`index.html`、`src/bridge.ts`、`src/App.tsx`、`src/index.css`、`src/main.tsx`：React 19 + TypeScript + Tailwind CSS v4 实时状态与键位模式设置界面。

### Component 7: Catch2 v3 单元测试（`apps/win-companion/tests/`）
- `[NEW]` `tests/KeymapConfigTests.cpp`：Schema 校验、默认三模式、非法 Token/字段拒绝、JSON 往返。
- `[NEW]` `tests/KeymapEngineTests.cpp`：未聚焦零干扰、`uu_office` 全部 12 组办公键 + `LCtrl+Shift+*` + `LCtrl+Y` + `LAlt+Tab` 锁存连按 + `LCtrl+Tab` + `RCtrl+C` + `Delete/Backspace` + 单点 `LWin` 掩码 + `LWin+Space` + 乱序松键 + 连发、`mac_physical`、`bypass`、热切换/暂停、**失焦遍历 `injectedKeys[256]` 批量释放零残留**。
- `[NEW]` `tests/RedactorTests.cpp`：日志敏感信息脱敏测试。

---

## 4. 编译命令与验证计划

> [!NOTE]
> **Windows 编译前置环境**：Visual Studio 2022（含“使用 C++ 的桌面开发”与 MSVC v143）、CMake ≥ 3.24、Ninja、vcpkg（已设置 `VCPKG_ROOT` 环境变量）、Node.js ≥ 20、Edge WebView2 Runtime（Win11 已内置）。

### 4.1 Windows CMake + vcpkg 编译与自动化单元测试命令

在 **Developer PowerShell for VS 2022**（x64）中执行：

```powershell
# 1. 构建 WebView2 设置页前端 (React 19 + TypeScript + Tailwind CSS v4)
cd apps\win-companion\frontend
npm install
npm run build
cd ..\..

# 2. CMake 配置（vcpkg Manifest 模式自动安装白名单依赖）
cmake -S apps/win-companion -B apps/win-companion/build `
  -G "Ninja" `
  -DCMAKE_BUILD_TYPE=Release `
  -DCMAKE_TOOLCHAIN_FILE="$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" `
  -DVCPKG_TARGET_TRIPLET=x64-windows

# 3. 编译主程序与 Catch2 v3 单元测试
cmake --build apps/win-companion/build --config Release

# 4. 运行 Catch2 v3 全部单元测试
ctest --test-dir apps/win-companion/build --output-on-failure
```

（或直接运行封装好上述流程的一键脚本：`.\scripts\build-win.ps1`。）

### 4.2 手工验收步骤（严格对应 PRD §7 Milestone 2 DoD #1–#4）

> [!WARNING]
> **2026-11-28 真机验收阻断（Moonlight 6.2.0，尚未通过 DoD）**：捕获开启时，SunDeck 的低级钩子与 Raw Input 均收不到物理 Ctrl 按下，只见到字母和 Ctrl 抬起；捕获关闭时，输入检测恢复，但统一 `SendInput` 的 `Win+A` 被 Windows 本地“快速设置”抢占。现有混合投递（`PostMessage` 修饰键 + `SendInput` 普通键）则只写入普通字母；有界同步 `SendMessageTimeoutW` 同样无效且可能超时。前台、活动和焦点窗口已确认都是同一个 `SDL_app` HWND，排除投错子窗口。必须重新评估 Moonlight 输入集成边界，不能把切换“捕获系统快捷键”当作解决方案。

1. **启动与系统托盘 / WebView2 设置页检查**：
   - 运行 `apps\win-companion\build\SunDeckWinCompanion.exe`（确认同目录已自动复制 `WebView2Loader.dll` 与 `ui\index.html`）。
   - 右下角任务栏托盘出现 SunDeck 图标；双击打开 WebView2 设置页，确认正常渲染、显示当前为 `UU 办公习惯模式`、钩子运行中、`Moonlight.exe` 未聚焦。
   - 检查 `%LOCALAPPDATA%\SunDeck\logs\win-companion.log` 已正常生成结构化异步日志。
2. **DoD #1 — 非 Moonlight 焦点零干扰**：
   - 切焦点至记事本（Notepad）或桌面：按 `LWin` 正常弹出开始菜单；`Ctrl+C/V/Z` 100% 正常无延迟。
3. **DoD #2 — Moonlight 聚焦时 `LWin` 防穿透与 `Command` 生效**：
   - 切焦点至 `Moonlight.exe`：单点 `LWin` 不弹出 Windows 开始菜单；按 `LWin + Space` 正常呼出 Mac 聚焦搜索（Spotlight）。
4. **DoD #3 — UU 办公模式组合键重写 & 保留快捷键**：
   - 在 Mac 端备忘录/VS Code/浏览器按 `LCtrl+A/C/V/Z/Y`：准确执行全选、复制、粘贴、撤销、重做（`Cmd+Shift+Z`）。
   - 按 `LCtrl+Tab`：保持浏览器/IDE 原生切标签页；按住 `LAlt` 连按 `Tab`：Mac 应用切换器连续切换，松开 `LAlt` 确认。
   - 在 Mac 终端按 `RCtrl+C`：正常发送原生 `SIGINT`。
5. **DoD #4 — 失焦防卡键验证**：
   - 在 Moonlight 窗口内持续按住 `LCtrl`（或 `LCtrl+C` / `LWin`）不松手，用鼠标点击任务栏或副屏记事本切出焦点后再松手：本地与远程均无卡键，日志可见 `focus_lost_released_keys` 记录。
6. **热切换与优雅退出验证**：
   - 按 `RCtrl + RShift + M` 依次循环切换 `UU 办公习惯模式 → Mac 物理键位对齐 → 直通模式 → UU 办公习惯模式`（托盘弹出提示，验证 `Mac 物理键位对齐` 下 `LAlt+C` 复制、`LCtrl+C` 不重写）；按 `RCtrl + RShift + P` 验证一键暂停/恢复。
   - 托盘右键点击 `退出 SunDeck`：进程干净退出无残留，日志记录钩子线程通过 `PostThreadMessageW(WM_QUIT)` 优雅卸载。

---

## 5. 已确认决策（Confirmed Decisions）

1. **单元测试框架（已确认）**：统一采用 **Catch2 v3**（`BSL-1.0`），与 `SunDeck_PRD.md` §5.2 和 `AGENTS.md` 保持一致，并通过 `catch_discover_tests` 接入 CTest。
2. **M2 `vcpkg.json` 最小白名单范围（已确认）**：Milestone 2 将 `apps/win-companion/vcpkg.json` 精简为本阶段实际使用的 5 个商业友好依赖（`nlohmann-json`、`spdlog`、`catch2`，以及 Windows 专属 `"platform": "windows"` 的 `webview2`、`wil`）；暂不引入 M3/M4 才使用的 `boost-beast`、`openssl`、`libsodium`，以控制编译体积并严格遵守里程碑隔离原则。
3. **`LCtrl + Shift + {C,V,X,Z,A,S,F,W,T,R,N,P}` 办公组合键扩展（已确认）**：在 `uu_office` 模式下保留该增强行为——同时按住 `Shift` 时透传 `Shift`，将 `LCtrl + Shift + 目标键`（如 `Ctrl+Shift+P/F/Z/T/N/V`）自然映射为 `Cmd + Shift + 目标键`（`LWin + Shift + 目标键`），松键与失焦均须完整清理无残留。

---

## 6. 架构演进：方案 B2（Mac 端原生输入引擎与光标防消失守护）

> [!IMPORTANT]
> 经 `MILESTONE_2_INPUT_RESEARCH.md` 公开能力边界调研与 2026-11-28 本机真机探针实测，Milestone 2 输入集成正式定型为 **方案 B2**。

### 6.1 两端职责分工（零冲突、保留 Moonlight 原生体验）
- **Windows 端（Moonlight + `apps/win-companion`）**：
  - 用户在 Moonlight PC 客户端开启原生 **“捕获系统快捷键（Capture system keyboard shortcuts）”**，直传 `LWin` / `LAlt` / `LCtrl` / `RCtrl` 等原生键码，不再由 `SunDeckWinCompanion` 在 Windows 侧与 Moonlight 争抢 `WH_KEYBOARD_LL` 钩子链。
  - `apps/win-companion` 既有 C++20 底座、WebView2 设置页及 59/59 Catch2 测试基线完整保留，留作 M3（剪贴板/文件直传）与 M4（Onboarding/离线授权）以及未来本地模式使用。
- **Mac 端（`apps/mac-companion`）**：
  - 承接 **方案 B2 原生 `CGEventTap` 键位引擎**：仅拦截 `eventSourceUnixProcessID` 属于 `Sunshine` 进程的键盘事件（Mac 本机物理键盘 `pid == 0` 零干扰），并完整保留 `LCtrl(0x3B)` vs `RCtrl(0x3E)` 区分。
  - 承接 **远程光标防消失守护（Cursor Visibility Guard）**：针对 macOS AppKit 打字/输入法选词（1–9）/`Delete` 调用 `setHiddenUntilMouseMoves` 导致的远程光标滞留隐藏痛点，在非拖拽状态下检测到 `CGCursorIsVisible() == false` 且收到 Sunshine 鼠标移动时，异步派发 **E2 动态 Dock 瞬触归位**（约 15ms），若全屏等极端场景 E2 后仍不可见则自动启用 **E3 点击穿透光标浮层** 兜底。

### 6.2 Mac 端新增模块清单（`apps/mac-companion`）
- `[MODIFY]` `apps/mac-companion/Package.swift`：为 `SunDeckCore` 补充链接 `AppKit`、`ApplicationServices`、`Carbon` 系统框架（零第三方依赖）。
- `[NEW]` `apps/mac-companion/Core/Input/MacKeymapEngine.swift`：纯 Swift 确定性键位状态机（`uu_office` / `mac_physical` / `bypass`、左右修饰键位、终端应用自动直通、乱序松键与连发去重、`releaseAllSyntheticKeys()`）与 `~/Library/Application Support/SunDeck/mac_input_config.json` 原子持久化。
- `[NEW]` `apps/mac-companion/Core/Input/SunshineProcessTracker.swift`：基于 `proc_name` 的进程 PID 缓存识别（仅匹配 `Sunshine`）与辅助功能权限检测辅助。
- `[NEW]` `apps/mac-companion/Core/Input/CursorVisibilityGuard.swift`：E2 动态 Dock 方位适配（`bottom`/`left`/`right`）+ 非阻塞异步瞬触归位 + E3 无焦点光标浮层自动兜底。
- `[NEW]` `apps/mac-companion/Core/Input/MacInputInterceptor.swift`：独立高优先级 `Thread` + `CFRunLoop` + `CGEvent.tapCreate(.cgSessionEventTap, .headInsertEventTap, .defaultTap)`、`0x53554E44` 防递归、前台应用 Bundle ID 监听、会话结束与超时禁用防卡键清理。
- `[MODIFY]` `apps/mac-companion/UI/SunDeckApp.swift`：接入 `MacInputInterceptor`，在菜单栏增加输入引擎状态、辅助功能权限引导、三模式切换、一键暂停、终端自动直通及远程光标守护开关。
- `[NEW]` `apps/mac-companion/Tests/SunDeckCoreTests/MacKeymapEngineTests.swift` & `CursorVisibilityGuardTests.swift`：XCTest 自动化单测覆盖。

### 6.3 方案 B2 真机 DoD 验收步骤（替代原 §4.2 阻断状态）
1. **权限与启动检查**：
   - 构建并运行 `SunDeckMacCompanion`，在 macOS **系统设置 → 隐私与安全性 → 辅助功能** 授予权限；菜单栏显示 `Input Engine: UU 办公习惯模式`、`Terminal Auto-Bypass` 与 `Remote Cursor Guard` 已开启。
2. **DoD #1 — Windows 本地零干扰 & Mac 物理键盘零干扰**：
   - Windows 侧确保 Moonlight 开启“捕获系统快捷键”，暂时退出旧版 Windows 钩子；Windows 切到记事本时 `Win`、`Ctrl+C/V` 100% 原生；在 Mac 本机物理键盘上按 `LCtrl+A/C` 保持原生 `Control` 行为不被 B2 改写。
3. **DoD #2 — Moonlight 聚焦时 `LWin` 防穿透与 `Command` 生效**：
   - 聚焦 Windows `Moonlight.exe`：单点 `LWin` 不弹 Windows 开始菜单；`LWin+Space` 呼出 Mac Spotlight。
4. **DoD #3 — UU 办公模式完整快捷键、终端自动直通与保留键**：
   - 在 Mac 备忘录 / VS Code / 浏览器中按 `LCtrl+A/C/V/X/Z/S/F/W/T/R/N/P`（含 `LCtrl+Shift+*`）与 `LCtrl+Y`，Mac 端准确执行对应 `Cmd` 操作（含乱序先松 `LCtrl` 不卡键）。
   - `LCtrl+Tab` 保持切标签页；按住 `LAlt` 连按 `Tab` 连续切换 Mac 应用、松开 `LAlt` 确认。
   - 切至 Mac 终端（`Terminal` / `iTerm2` 等）执行 `sleep 5` 后按 `LCtrl+C` 或 `RCtrl+C`，均直接发送 `SIGINT` 中断，不被改写为复制。
5. **DoD #4 — 热切换、暂停、切出与断连防卡键**：
   - `Ctrl+Alt+K`（或全尺寸键盘 `RCtrl+RShift+M`）循环切换三种模式（验证 `Mac 物理键位对齐` 下 `LAlt+C` 复制、`LCtrl+C` 不重写）；`Ctrl+Alt+P`（或 `RCtrl+RShift+P`）一键暂停/恢复。
   - 持续按住 `LCtrl` 时按 `Ctrl+Alt+Shift+Z` 切出 Moonlight 或断开串流（触发 `session_stop`），Mac 端无卡键残留。
6. **DoD #5 — 中文输入法 / 数字选词 / Delete 远程光标防消失**：
   - 在 Mac 空白备忘录/TextEdit 中切换中文输入法打字、按 `1/2/3/4` 选词或按 `Delete` 确认光标隐藏后，在 Moonlight 窗口内轻移鼠标（不滑到 Dock 栏），光标在 ~16ms 内自动恢复可见，且拖选文字流畅不中断。
