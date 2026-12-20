# Mac 端虚拟屏与 Sunshine 生命周期对齐方案（v3）

> **状态**：实施中（用户已拍板全部 3 项决策，前置只读真机核验已通过）  
> **审查记录**：已通过两轮 Codex（GPT）只读深度复审（会话 `codex:01a29409-28af-7ba0-9bcd-058fcd5671ff`），全部事实出入、高风险与中低风险均已逐条回仓库代码及本机 macOS SDK 核实并闭环吸收。  
> **相关约束**：[AGENTS.md](../AGENTS.md)、[SunDeck_PRD.md](./SunDeck_PRD.md)、[PROTOCOL.md](./PROTOCOL.md)、[MILESTONE_1_PLAN.md](./MILESTONE_1_PLAN.md)、[stream-matrix.md](./baseline/stream-matrix.md)、[recovery.md](./baseline/recovery.md)

---

## 一、问题背景与本机实测证据

### 1.1 问题现象
在 macOS 端，官方 Sunshine 必须在 SunDeck 创建常驻待命虚拟屏**之后**启动（且 SunDeck 重启、权限刷新重开或虚拟屏重建后 Sunshine 需同步重启），虚拟屏才能正常工作。若 Sunshine 启动早于当前虚拟屏，或虚拟屏重建后未同步重启 Sunshine，客户端串流会出现：
- 画面比例异常 / 分辨率错乱；
- 远程鼠标无法正常移动，卡在左上角 `(0, 0)`。

当前 Mac 端既没有启动顺序校验与对齐机制，也没有在 SunDeck 重启/重建虚拟屏后保障 Sunshine 状态同步，导致用户频繁连到异常画面。

### 1.2 技术边界与已核实事实
- **`CGVirtualDisplay` 强绑定宿主进程**：虚拟屏句柄由常驻进程 `SunDeckMacCompanion` 持有（`apps/mac-companion/Core/VirtualDisplay/VirtualDisplayManager.swift`、`apps/mac-companion/Bridge/CGVirtualDisplayBridge.m`），进程退出即销毁。
- **不能仅凭 `CGDirectDisplayID` 变化判断重建**：当前桥接使用固定 `vendorID` / `productID` / `serialNum`，Apple `CGDirectDisplayID` 文档亦表明显示 ID 可跨进程保持，重建后可能分配新 ID，也可能复用同 ID。
- **Sunshine 缓存显示掩码的黑盒边界**：[MILESTONE_1_PLAN.md](./MILESTONE_1_PLAN.md) §2.5 已记录官方 macOS Sunshine 启动时缓存 OpenGL（`CGL`）显示掩码，运行时热插拔新屏会导致零帧死锁/崩溃。至于 Sunshine 内部是否缓存坐标空间及鼠标卡在 `(0, 0)` 的确切内部机理，严格遵守 GPL-3.0 源码隔离红线，不查阅 Sunshine 源码，按真机黑盒现象建模。

### 1.3 本机实测证据摘要
1. **`Sunshine.app` 多层嵌套父子进程链**：本机 `/Applications/Sunshine.app`（版本 `2026.914.233613`，可执行文件名大写 `Sunshine`）存在多层重启遗留父子链，只有最新叶子进程实际监听管理端口 TCP `47990`：

   | PID | 父 PID | 启动时间（JST） | 监听 TCP 47990 |
   |---:|---:|---|---|
   | `91928` | `1` | `2026-12-17 10:56:08` | 否 |
   | `94485` | `91928` | `2026-12-17 11:36:58` | 否 |
   | `95587` | `94485` | `2026-12-17 11:52:09` | 否 |
   | `87703` | `95587` | `2026-12-19 13:07:22` | 否 |
   | `89006` | `87703` | `2026-12-19 13:20:51` | 否 |
   | `52958` | `89006` | `2026-12-20 21:51:50` | **是** |

   对比最近待命屏 ID `70` 创建于 `2026-12-19 17:22:15`：若误取最老祖先进程 `91928`，会得出与实际监听进程 `52958` 完全相反的时序结论。
2. **启动待命屏偶发超时**：本机 `~/Library/Logs/SunDeck/companion.log` 历史上记录了 **9 次** `virtual_display.standby_failed`，均为等待虚拟屏上线及存在可用模式超时（`DisplayTopologyManager.swift:125-134`）。

---

## 二、现有代码缺口清单（全部经代码核实）

| 模块 / 文件 | 已核实缺口 |
|---|---|
| `UI/SunDeckApp.swift` | 启动后异步调用 `ensureStandbyDisplay()`，但未检测已有更早启动的 Sunshine；`relaunchApplication()`（目前仅用于向导权限刷新按钮）未联动 Sunshine；`manager.onStateChange` 为单闭包（承载合成键释放、HUD 关闭、`SyncServer` 广播与 UI 更新），协调器不能直接覆盖。 |
| `Core/VirtualDisplay/VirtualDisplayManager.swift` | `ensureStandbyDisplay()` 返回 `Void`，启动超时后无短周期退避重试（仅有每小时/唤醒授权复查间歇补建）；`sessionStart` 重建分支、`sessionStop` 回退待命失败清空句柄、`handleSystemTermination` 均未发布结构化生命周期原因与代际信息；`sunshineRestartHint` 仅在 `sessionStart` 替换且 ID 变化时写入，且所有 UI 均未消费；`isStreamingSession` 为私有字段且混入了菜单栏 `createTestDisplay()`；`handleSystemTermination` 仅比对 `displayID`。 |
| `Core/VirtualDisplay/DisplayTopologyManager.swift` | `waitForMatchingMode()` 返回值被忽略；稳定等待（0.5s）仅比较逻辑宽高且超时后仍继续返回，可能把回退模式或错误 HiDPI 判为成功；`isDisplayHealthy()` 将“在线”与“当前模式可读”合并，唤醒瞬间可能误判离线。 |
| `Core/Sunshine/SunshineAPIClient.swift` & `SystemDiagnostics.swift` | 存在 `restartSunshine()` 与 `restartSunshineViaLocalREST()` 两套重启实现；`restartSunshine()` 在 HTTP `2xx` 后立即返回成功，断连验证也仅以认证恢复判成功（未验证新进程启动时间）；管理端口硬编码 `https://127.0.0.1:47990`，且未校验监听端口是否归属目标 Sunshine 进程；`sysctl` 失败返回空数组，无法区分“无进程”与“探测失败”；安装检测与进程匹配未建立对应关系；未排除 `sunshine --creds` 等短命子命令。 |
| `Core/Setup/DependencyInstaller.swift` | `DefaultCommandRunner` 超时后仅发送 `terminate()`，随后仍无界等待 `waitUntilExit()` 与管道 EOF，无法保证 10 秒硬超时。 |
| `UI/OnboardingWindow.swift` | `runSilentHostConfiguration()` 在启动 Sunshine 后继续沿用写配置前采集的旧 `diag` 快照，且未区分「配置变更需重启」与「显示时序未对齐需重启」；`continuePreparation()` 命中持久化 `preparedPreset` 缓存时会跳过检查直接标完成；「暂时跳过」「已重启，继续下一步」也会绕过实测直接进入 `finishAutoSetup()`；正常配置/重新授权/手动重试均直接调用 `restartSunshine()`，绕过协调器。 |
| `UI/SettingsWindow.swift` / `UI/HostStatusViews.swift` / `UI/SunDeckMenuBarView.swift` | 「重置虚拟屏」仅调用 `destroyVirtualDisplay()` 且无活动屏时直接禁用（建屏失败后无法恢复）；试用到期未禁用破坏性重置；`PairingSettingsView` 出现时及约每 3 秒调用 `listPairedClients()` 发送 Basic Auth；菜单 `notice`、设置窗标题与「远程显示」胶囊缺少统一的未对齐/歧义/失败状态映射。 |
| `scripts/test-m1-mac.sh` | 仅设置 `SUNDECK_DISABLE_WATCHDOG=1` 与 `SUNDECK_PERSISTENT_DISPLAY=0`，未设置 `SUNDECK_DISABLE_ONBOARDING_AUTO=1` 与协调器隔离开关；若测试机保留未完成向导步骤，可能自动执行 `--creds`、写入 `sunshine.conf` 并启动真实 Sunshine。 |

---

## 三、GPL-3.0 开源合规与安全红线

1. **严格源码隔离**：严禁引入、修改、编译、捆绑、注入或 Hook 任何 Sunshine 源码、头文件、静态/动态库或二进制。
2. **仅限进程级合规接口**：
   - 读写公开配置 `~/.config/sunshine/sunshine.conf`（必须先原子备份 `sunshine.conf.bak`，再同目录临时写入 + `fsync` + `rename(2)`）；
   - 调用官方 Sunshine 本地 REST 接口（如 `/api/config`、`/api/apps`、`/api/restart`）；
   - 调用官方 `brew services restart sunshine`（**仅限** `~/Library/LaunchAgents/homebrew.mxcl.sunshine.plist` 已存在且运行实例来自 Homebrew 路径时，严禁替手动运行用户隐式注册开机自启）；
   - 调用标准 macOS 内核只读查询（`sysctl`、`proc_pidpath`、`proc_pidinfo`、`proc_pidfdinfo`）与标准应用生命周期 API（`NSRunningApplication`、`NSWorkspace`）。
3. **协议冻结边界**：本阶段不改动冻结的 G2 跨端协议 Schema（`packages/protocol-schemas/g2/`），也不改动 `packages/protocol-schemas/ipc.schema.json`。
4. **凭据与日志脱敏**：严禁将 Basic Auth、管理密码、PIN、License Key、外部命令完整 `stdout`/`stderr`、完整命令行参数或 HTTP 响应正文写入日志或 `restartFailed` UI 文案。

---

## 四、核心架构设计（v3 完整版）

```mermaid
flowchart TD
    subgraph Triggers["统一触发入口"]
        T1["启动建屏 / 退避重试"]
        T2["唤醒健康复查（宽限窗口）"]
        T3["sessionStart 异常重建"]
        T4["手动重置虚拟屏 / 重试建屏"]
        T5["Onboarding 配置完成"]
        T6["手动一键重启 / 外部恢复复检"]
    end

    subgraph Core["Mac 核心层"]
        VDM["VirtualDisplayManager\n(displayGeneration / displayCreatedAt / sessionEpoch)"]
        DTM["DisplayTopologyManager\n(严格模式校验 + 区分离线与暂时不可读)"]
        ER["SunshineEndpointResolver\n(UID / 路径 / 参数 / 端口归属核验)"]
        CFG["SunshineConfigManager\n(解析 port / output_name)"]
        COORD["SunshineLifecycleCoordinator\n(多维正交状态机 + 共享操作账本 + 两阶段执行)"]
        API["SunshineAPIClient\n(统一 restart 入口 + 硬超时命令执行器)"]
    end

    subgraph UI["Mac UI（全状态一致映射）"]
        MB["SunDeckMenuBarView"]
        EO["EngineOverviewView"]
        SW["SettingsWindow / Diagnostics"]
        OW["OnboardingWindow"]
    end

    Triggers --> COORD
    VDM -- "结构化生命周期事件" --> COORD
    DTM --> VDM
    CFG --> ER
    ER --> API
    ER --> COORD
    COORD -- "阶段 A 复核 CoordinationToken\n阶段 B 承担停服恢复责任" --> API
    COORD --> MB
    COORD --> EO
    COORD --> SW
    COORD --> OW
```

### 模块 A：虚拟屏代际与会话纪元追踪（`VirtualDisplayManager` & `DisplayTopologyManager`）
1. **独立代际与会话计数**：
   - `displayGeneration: UInt64`：单调递增；仅在真正创建/重建 `CGVirtualDisplay` 实例时 `+1`（涵盖启动待命屏、`sessionStart` 旧屏离线/原地切换失败/画布不足重建、`handleSystemTermination` 后补建、唤醒异常重建、手动重置重建）。原地 `applySettings:` 切换分辨率**不变**。
   - `displayCreatedAt: Date`：在虚拟屏上线并完成模式配置后记录，仅随 `displayGeneration` 更新。
   - `sessionEpoch: UInt64`：每次 `sessionStart` / `sessionStop`（含 `createTestDisplay()`）均 `+1`，用于防止“同一块屏原地新开会话但代际未变”的竞态。
   - `SessionOrigin`：显式区分 `.ipcStream` 与 `.localMenuTest`。`VirtualDisplayStateSnapshot` 暴露只读 `displayGeneration`、`displayCreatedAt`、`sessionEpoch`、`isStreamingSession`（并明确注释 `isStreamingSession` 仅代表本地活跃记录，不等同于全局空闲证明）。
2. **显式建屏结果与生命周期事件**：
   - `ensureStandbyDisplay()` 返回 `StandbyEnsureResult`（`.created(generation, displayID)` / `.alreadyReady` / `.blockedByEntitlement` / `.standbyDisabled` / `.failed(reasonCode)`）。
   - 发布 `VirtualDisplayLifecycleEvent(kind, displayGeneration, sessionEpoch, reason, allowAutoSunshineSync)`；`kind` 区分 `created`、`reconfiguredInPlace`、`stoppedToStandby`、`clearedAfterRevertFailure`、`destroyedForReset`、`destroyedForShutdown`、`terminatedBySystem`、`createFailed`。
   - **不覆盖既有回调**：通过多播观察者或由 `SunDeckAppDelegate` 唯一总控分发给合成键释放、HUD 关闭、`SyncServer` 广播与 `SunshineLifecycleCoordinator`。
3. **契约保留与异步防阻塞**：
   - `sessionStop` 退回待命失败仍保留清空句柄的既有契约（`IPCServerTests.swift:437-463`），上层监听 `clearedAfterRevertFailure` 后在授权允许时异步补建，并显式传入 `allowAutoSunshineSync = false`（彻底堵死停止后间接自动重启路径）。
   - `handleSystemTermination` 绑定具体句柄实例或 `displayGeneration`，避免旧回调误杀新句柄。
   - 启动 `ensureStandbyDisplay()` 失败后在**独立后台任务**按 `1s → 2s → 4s` 退避重试（最多 3 次）；同时将耗时的 WindowServer 等待与轻量 `status` IPC 查询解耦，避免长时间阻塞与 IPC 共用的串行队列而触发 `sundeck-cli` 3000ms 超时。
4. **严格模式稳定校验与唤醒宽限检查**：
   - `DisplayTopologyManager` 在稳定等待中同时核对实际生效模式的**逻辑宽高、物理像素宽高（HiDPI）与刷新率容差**，不再忽略 `waitForMatchingMode()` 返回值，避免把回退模式判为正常。
   - 唤醒健康检查拆分「明确离线（`CGDisplayIsOnline == 0`）」与「暂时模式不可读（在线但 `CGDisplayCopyDisplayMode == nil`）」，引入宽限复查（如连续 3 次、间隔 1 秒均异常才判定失效）；且清理重建前必须再次核对 `virtualDisplayCreationAllowed()` 与当前无活跃会话，严禁误拆正在恢复的显示或试用到期后拆毁唯一画面。

### 模块 B：精准进程识别与统一本地服务地址解析（`SystemDiagnostics` & `SunshineEndpointResolver`）
1. **基于本机 SDK 核实字段的进程采样**：
   - 使用 `sysctl(CTL_KERN, KERN_PROC, KERN_PROC_ALL)` 读取 `kinfo_proc`，Swift 中访问已核实底层字段：
     - `kp_proc.p_pid`
     - `kp_eproc.e_ppid`
     - `kp_eproc.e_pcred.p_ruid`
     - `kp_proc.p_un.__p_starttime`（注：`p_starttime` 在 SDK `sys/proc.h:101` 为 C 宏）
     - `kp_proc.p_comm`（大小写不敏感匹配 `"sunshine"`）
   - 若 `sysctl` 整体失败，明确返回 `.unknown`，严禁返回空数组伪装成 `.notRunning`。
2. **严谨的实例识别与失败保守原则**：
   1. 过滤 `p_ruid == getuid()`（仅匹配与当前 SunDeck 同属一个 macOS 用户的进程；同时可读取 `SCDynamicStoreCopyConsoleUser` 记录快速用户切换诊断提示）。
   2. 调用 `proc_pidpath` 识别完整可执行路径及安装形态（`.app` / Homebrew / 其他），配合 `KERN_PROCARGS2` 读取参数，排除含 `--creds`、`--help`、`--version` 等短命 CLI 子命令。
   3. **部分失败保守降级**：若任意存活候选 PID 的 `proc_pidpath` 或参数读取失败（且非采样竞态下的 `ESRCH` 进程已退出），整体降级返回 `.unknown`，绝不静默过滤导致多实例误判为单实例。
   4. 按 `(安装形态 / 可执行路径归一化根)` 分组：存在多个独立根进程树 → `.ambiguous(count)`，禁止自动及一键盲目重启。
   5. 单一谱系内剔除作为同组其他存活进程父进程的包装节点取叶子；若同谱系出现多叶子，使用内核只读 `proc_pidinfo(PROC_PIDLISTFDS)` + `proc_pidfdinfo(PROC_PIDFDSOCKETINFO)` 定位实际监听管理端口的叶子进程；仍无法唯一确定则标 `.ambiguous`。
3. **共享 `SunshineEndpointResolver`（消灭固化 `baseURL` 与凭据误发）**：
   - 统一供 `SunshineAPIClient`、`SunshineWatchdog`、`SyncServer` PIN 提交、`PairingSettingsView` 与 `SunshineLifecycleCoordinator` 动态解析当前目标地址，端口变更后所有使用方同步生效。
   - 优先解析目标 Sunshine 进程实参中的自定义配置文件路径；配置文件存在但读取失败时返回 `.unverifiedEndpoint`（不静默视为空配置）。
   - 解析 `port`（未设置默认 `47989`，校验范围合法性）计算 Web 管理端口 `webPort = port + 1`（默认 `47990`），若 `webPort` 与 SunDeck `SyncServer` 当前监听端口冲突（如 `port = 48099` → `webPort = 48100`），直接返回 `.unverifiedEndpoint` 拒绝发送凭据。
   - **发送任何 Basic Auth 之前**（包含 `PairingSettingsView` 每 3 秒的 `listPairedClients()`、`submitPairingPin()`、`restartSunshine()` 及即时安全探测），必须通过 `PROC_PIDFDSOCKETINFO` 校验 `webPort` 确实由当前已识别的目标 Sunshine 进程监听；归属不明时一律拒绝发凭据。
   - 后台周期性时序检查完全不发送任何 HTTP Basic Auth 请求，仅做只读内核进程检查。

### 模块 C：多维正交状态模型（`SunshineCoordinationSnapshot`）
取代原单一 5 态枚举，拆分 5 个正交维度，各维度均显式允许 `.unknown`：

| 维度 | 枚举取值 |
|---|---|
| `displayStatus` | `.ready(generation, displayID, createdAt)` / `.pausedByEntitlement` / `.standbyDisabled` / `.createFailed(reasonCode)` / `.inactive` |
| `sunshineInstance` | `.notRunning` / `.singleActive(SunshineProcessInfo)` / `.ambiguous(count)` / `.unknown` |
| `alignment` | `.aligned` / `.sunshineOlderThanDisplay` / `.sunshineNotRunning` / `.notApplicable` / `.unknown` |
| `streamSafety` | `.confirmedIdle(checkedAt)` / `.confirmedStreaming` / `.unknown` |
| `operationState` | `.idle` / `.restarting(generation, strategy)` / `.restartUnverified(generation, reasonCode)` / `.restartFailed(generation, reasonCode, requiresCredentials)` |

- **`streamSafety` 严格短路优先级（防止高级开关覆盖活跃证据）**：
  1. **最高优先**：任一来源存在活跃证据（本地 `isStreamingSession == true`，或认证接口返回 `active_sessions > 0`，或返回非空 `current_app`）→ 直接 `.confirmedStreaming`。**任何情况下均阻止自动重启。**
  2. **次优先**：无任何活跃证据，且仅在检测到未对齐需要做自动决策时，通过 `SunshineEndpointResolver` 核实端口归属后执行**一次即时安全探测**，明确返回 `active_sessions == 0` 且无 `current_app` → `.confirmedIdle(checkedAt)`（短 TTL ≤ 5 秒，仅对本次决策有效）。
  3. **默认兜底**：其余所有情况（无凭据、端口未核实、接口不可达、响应不含 `active_sessions` 字段等）→ `.unknown`。
- **配置审计补漏**：`SunshineConfigManager.auditCurrentConfig()` 额外解析并暴露 `output_name` 与 `port`；若检测到用户配置了非空 `output_name`，在诊断页与排查提示中明确提醒“检测到固定输出屏幕 `output_name`，可能影响虚拟屏捕获”。

### 模块 D：统一生命周期协调器 `SunshineLifecycleCoordinator`
1. **统一入口收口**：
   - 启动待命屏上线、唤醒异常重建、`sessionStart` 异常重建、手动「重置虚拟屏」、Onboarding 配置完成、手动「立即重启 Sunshine」全部经协调器串行调度。
   - 收口 `SystemDiagnostics.restartSunshineViaLocalREST()` 与 `SunshineAPIClient.restartSunshine()` 为同一实现。
   - 修复 `UI/OnboardingWindow.swift`：`runSilentHostConfiguration()` 在启动 Sunshine 后重新采集诊断快照，并独立判断「配置变更（`changedKeys` 非空）需重启」与「显示时序未对齐需重启」；`continuePreparation()` 命中 `preparedPreset` 缓存时仍复查时序对齐与 `sunshineInstance`；「暂时跳过」「已重启，继续下一步」不再绕过状态实测直接标为完全对齐。
2. **零误断流护栏与复合令牌**：
   - **彻底取消 `session_stop` 后自动补重启**。
   - 默认仅在 `streamSafety == .confirmedIdle` 且 `allowAutoSunshineSync == true` 时静默自动重启。
   - 高级开关「允许在无法确认空闲时自动同步重启 Sunshine」（默认**关闭**）**仅覆盖 `.unknown`，绝不覆盖 `.confirmedStreaming`**，开关文案明确说明风险。
   - 异步操作持有复合令牌 `CoordinationToken(displayGeneration, sessionEpoch, targetPID, targetStartTime)`，覆盖“同屏原地新开会话但代际未变”及“目标实例已在外部重启”的竞态。
   - **共享操作账本 + 单调时钟冷却**：自动与手动操作共用同一状态记录（使用 `ProcessInfo.processInfo.systemUptime`），防止手动重启超时后后台立即自动补刀；同一代际最多自动重启 1 次，且全局最小自动重启间隔（如 30 秒，单调时钟，可在真机验收后微调）。
3. **两阶段执行边界（单策略不降级 + 防停服）**：
   - **单次操作最多选定并执行 1 种重启策略**，失败或超时绝不在同次操作内自动衔接第二种策略，防止把刚恢复的连接再切一次。
   - **阶段 A（尚未发送退出/重启前）**：最后检查点重新复核 `CoordinationToken` 全部字段与授权状态，任一变化即安全取消。
   - **阶段 B（已向目标发送退出/重启后）**：进入不可因显示换代而丢弃的**恢复责任阶段**。例如 `.app` 策略一旦发出退出请求，即使等待期间虚拟屏换代也必须继续完成重新拉起 `Sunshine.app`，拉起后再按最新代际重新评估，绝不让无头 Mac 陷入永久停服。
   - **硬超时命令执行器**：针对 `brew services restart sunshine` 路径提供 10 秒硬超时执行器（超时后终止等待并返回未确认，不复用会无界阻塞管道的 `DefaultCommandRunner`）。
   - **多轮验证窗口与 `restartUnverified` 清除规则**：发起重启后在总上限（如 10 秒）内持续轮询，先确认新活跃叶子持续存活且 `startTime >= restartRequestedAt && startTime >= displayCreatedAt`；若走 REST 策略，再在端口归属核实后轮询 `GET /api/config == 200`（允许服务启动期间多次探测，而非单次失败即判死）。超时则进入 `restartUnverified`，支持点击「重新检查状态」或后续确认服务已重启且健康时清除告警。
4. **前置真机验证门控**：
   - 在将「优雅退出重开 `/Applications/Sunshine.app`」纳入自动/默认执行路径前，**必须先**在隔离环境实测 `NSRunningApplication.terminate()` 对 `Sunshine.app` v2026.914 多层父子链的实际退出效果（是否能退出实际监听子进程、是否遗留僵尸父进程）。若 `terminate()` 不可靠，则该路径降为仅手动指引或经验证有效的安全方案后再启用。

### 模块 E：UI 全状态一致映射与破坏性操作护栏
所有状态同时在 4 处保持一致，杜绝“一边告警一边显示已就绪”：

| 场景状态 | `SettingsWindowView.detailTitle` | `EngineOverviewView` 横幅与「远程显示」胶囊 | `SunDeckMenuBarView` `notice` 与动作 | 一键重启按钮 |
|---|---|---|---|---|
| `.aligned` | 这台 Mac 已就绪 / 远程工作中 | 正常（无告警）· 胶囊「待命」/「使用中」 | 无异常提示 | 可选（诊断页提供） |
| `.sunshineNotRunning` | Sunshine 未运行 | 提示未运行 · 胶囊「未启动」 | 提示「Sunshine 未运行」· 提供「启动 Sunshine」 | 变为「启动 Sunshine」 |
| `.sunshineOlderThanDisplay` | 需要同步重启 Sunshine | 警告横幅（说明比例/鼠标风险）· 胶囊「需重启」 | 提示「需重启 Sunshine 以启用虚拟屏」· 提供「立即重启」 | 启用（带确认框） |
| `.restarting` | 正在同步重启 Sunshine… | 进度提示 · 胶囊「同步中」 | 提示「正在同步重启 Sunshine…」 | 禁用 |
| `.restartUnverified` | Sunshine 重启结果待确认 | 警告横幅 · 胶囊「待确认」 | 提示「Sunshine 重启待确认」 | 提供「重新检查」/ 确认后重试 |
| `.restartFailed` | Sunshine 同步重启失败 | 警告横幅（受控原因 + 凭据入口）· 胶囊「重启失败」 | 提示「Sunshine 同步重启失败」 | 按原因启用重试 / 引导 |
| `sunshineInstance == .ambiguous` | 检测到多个 Sunshine 实例 | 警告横幅（请手动核对冲突实例）· 胶囊「有冲突」 | 提示「检测到多个 Sunshine 实例」 | **禁用**（避免误杀） |
| `sunshineInstance == .unknown` | 无法确认 Sunshine 状态 | 警告横幅 · 胶囊「状态未知」 | 提示「无法确认 Sunshine 状态」 | **禁用**（改为重查） |
| `displayStatus == .createFailed` | 虚拟屏创建失败 | 警告横幅 · 胶囊「创建失败」 | 提示「虚拟屏创建失败」 | 提供「重试创建虚拟屏」 |

- **破坏性操作护栏**：
  - 试用到期（`virtualDisplayCreationAllowed() == false`）时：**禁用**「重置虚拟屏」，严守 PRD B1 保护已有工作画面；
  - 无活动屏（`activeDisplayId == nil`）且授权允许时：按钮变为「重试创建虚拟屏」（不再禁用）；
  - 有活动屏且授权允许时：「重置虚拟屏并同步重启 Sunshine」前置中断确认弹窗（提醒将中断画面并确认有本机恢复路径，且点击确认后再次复核状态）；
  - 「重启 SunDeck 刷新权限」（`relaunchApplication()`）：增加确认提示，说明会重建虚拟屏且可能需同步重启 Sunshine；
  - 菜单栏与引擎概览「立即重启 Sunshine」：前置确认弹窗明确提示若正在远程操作将短暂中断画面；
  - 本机偏好（`MacPreferencesView`）新增开关「允许在无法确认空闲时自动同步重启 Sunshine」（默认**关闭**，标注风险说明）。

### 模块 F：测试隔离改造
1. 当 `SUNDECK_PERSISTENT_DISPLAY=0` 或新增环境变量 `SUNDECK_DISABLE_SUNSHINE_COORDINATION=1` 时，`SunshineLifecycleCoordinator` 自动禁用，不发起进程管理或重启。
2. 同步修改 `scripts/test-m1-mac.sh:58`，补齐 `SUNDECK_DISABLE_ONBOARDING_AUTO=1` 与 `SUNDECK_DISABLE_SUNSHINE_COORDINATION=1`，彻底阻断隔离测试恢复旧向导步骤、执行 `--creds`、写入 `sunshine.conf` 或启动真实 Sunshine。

---

## 五、拟改动文件清单（实施蓝图）

| 文件 | 变更类型 | 职责 |
|---|---|---|
| `apps/mac-companion/Core/VirtualDisplay/DisplayTopologyManager.swift` | 修改 | 严格模式校验（逻辑/物理/刷新率）、区分“明确离线”与“模式暂时不可读” |
| `apps/mac-companion/Core/VirtualDisplay/VirtualDisplayManager.swift` | 修改 | 新增 `displayGeneration`/`displayCreatedAt`/`sessionEpoch`/`SessionOrigin`、`StandbyEnsureResult`、`VirtualDisplayLifecycleEvent`、多播或安全转发、绑定句柄终止回调、唤醒宽限检查、解耦轻量 `status` 查询 |
| `apps/mac-companion/Core/Sunshine/SystemDiagnostics.swift` | 修改 | 新增 `SunshineProcessInfo`（`sysctl` + `proc_pidpath` + `KERN_PROCARGS2` + `PROC_PIDFDSOCKETINFO`）、收口移除重复 `restartSunshineViaLocalREST()` |
| `apps/mac-companion/Core/Sunshine/SunshineEndpointResolver.swift` | 新增 | 统一解析自定义配置文件/`port`/`webPort`、排除 `SyncServer` 端口冲突、发送 Basic Auth 前核验端口归属 |
| `apps/mac-companion/Core/Sunshine/SunshineConfigManager.swift` | 修改 | `auditCurrentConfig()` 补解析暴露 `output_name` 与 `port` |
| `apps/mac-companion/Core/Sunshine/SunshineAPIClient.swift` | 修改 | 接入 `SunshineEndpointResolver`、修复 `restartSunshine()` 强制多轮验证新进程启动时间与端口可达、仅在归属核实后发 Basic Auth |
| `apps/mac-companion/Core/VirtualDisplay/SunshineWatchdog.swift` | 修改 | 接入 `SunshineEndpointResolver` 动态地址解析与端口归属核验 |
| `apps/mac-companion/Core/Sunshine/SunshineLifecycleCoordinator.swift` | 新增 | 多维正交状态模型、`streamSafety` 短路判定、复合令牌、共享操作账本、单调时钟冷却、两阶段执行与恢复责任、硬超时命令执行器 |
| `apps/mac-companion/UI/SunDeckApp.swift` | 修改 | 接入协调器与事件总控转发、唤醒复查、隔离环境判定、权限刷新前置确认 |
| `apps/mac-companion/UI/SunDeckMenuBarView.swift` | 修改 | 全状态一致 `notice` 与「立即重启 Sunshine」确认动作 |
| `apps/mac-companion/UI/HostStatusViews.swift` | 修改 | 引擎概览横幅与「远程显示」胶囊全状态映射 |
| `apps/mac-companion/UI/SettingsWindow.swift` | 修改 | `detailTitle` 全状态映射、偏好高级开关、诊断面板（代际/PID/路径/启动时间/`output_name`）、维护按钮分流、设备页轮询接入端口归属核验 |
| `apps/mac-companion/UI/OnboardingWindow.swift` | 修改 | 修复旧 `diag` 快照与 `continuePreparation()` 缓存跳过、区分配置变更与时序未对齐、统一走协调器入口 |
| `scripts/test-m1-mac.sh` | 修改 | 补齐 `SUNDECK_DISABLE_ONBOARDING_AUTO=1` 与 `SUNDECK_DISABLE_SUNSHINE_COORDINATION=1` |
| `apps/mac-companion/Tests/SunDeckCoreTests/*` | 新增/修改 | 新增协调器/进程识别/端点解析/代际竞态单元测试；更新 `SunshineAutoSetupTests.swift:398-465` 既有 3 个断言；保持 `IPCServerTests.swift:437-463` 契约 |

---

## 六、验证计划（单元测试 + 隔离真机验收矩阵）

### 6.1 单元测试（`swift test`）
- **进程识别**：大小写匹配 `Sunshine`、UID 过滤、排除 `--creds`/`--help`/`--version`、单 PID 读取失败降级 `.unknown`、`sysctl` 失败降级 `.unknown`、多根树 `.ambiguous`、同谱系父子链与多叶子端口归属筛选。
- **端点解析与凭据保护**：自定义配置文件读取失败不回退默认、自定义 `port` → `port + 1`、`SyncServer` 端口冲突拒发凭据、非 Sunshine 进程监听 `webPort` 拒发凭据、端口变更后客户端/看门狗/PIN/设备列表同步生效。
- **代际与会话竞态**：同 `displayID` 不同 `displayGeneration`、原地 `sessionStart` 改变 `sessionEpoch` 取消阶段 A 任务、阶段 B 已发退出后显示换代仍完成重新拉起、`sessionStop` 回退待命失败补建不触发自动重启（保持 `IPCServerTests.swift:437-463`）、退避重试不阻塞轻量 `status` IPC。
- **协调器安全门控**：`streamSafety` 短路优先级（本地活跃或 `current_app` 非空绝对阻止自动重启，高级 `unknown` 开关不可覆盖）、取消 `session_stop` 自动补重启、单策略不自动链式降级、手动与自动共享单调时钟冷却、10 秒硬超时命令执行、`restartUnverified` 恢复清除、`SUNDECK_DISABLE_SUNSHINE_COORDINATION=1` 旁路。
- **既有断言更新**：同步更新 `SunshineAutoSetupTests.swift:398-465` 三个断连重启测试用例，分别覆盖“新进程启动时间确认成功”与“同 PID/空 PID 未确认”。
- **配置解析**：`output_name` 与 `port` 解析及冲突提示。

### 6.2 隔离真机验收矩阵（对齐 [stream-matrix.md](./baseline/stream-matrix.md)）
1. **前置门控实测（部分已完成）**：
   - ✅ **已完成（只读）**：纯 Swift 内核 API（`sysctl(KERN_PROC_ALL)`、`kp_proc.p_un.__p_starttime`、`kp_eproc.e_ppid`、`kp_eproc.e_pcred.p_ruid`、`proc_pidpath`、`KERN_PROCARGS2`、`proc_pidinfo(PROC_PIDLISTFDS)`、`proc_pidfdinfo(PROC_PIDFDSOCKETINFO)`）在当前 Mac 无额外权限全部通过，准确区分出监听 `[47984, 47989, 47990, 48010]` 的叶子进程 `52958` 与 5 个无监听祖先进程；
   - ✅ **已完成（只读）**：`NSRunningApplication.runningApplications(withBundleIdentifier: "dev.lizardbyte.app.Sunshine")` 可见全部 6 个进程；
   - ⏳ **待部署后实测（避免开发期间打断活跃会话）**：`NSRunningApplication.terminate()` 对本机 `Sunshine.app` `2026.914.233613` 多层父子链的实际退出表现，以及当前版本已认证 Sunshine REST 接口是否真实返回 `active_sessions`。
2. **启动与重启时序场景**：先启 Sunshine 后启 SunDeck（有凭据空闲 vs 无凭据 unknown）、运行中退出重开 SunDeck、权限刷新 `relaunchApplication()`、手动重置虚拟屏、外部手动重启 Sunshine 自动转绿。
3. **误断流边界场景**：正在串流时重启 SunDeck、旧 Undo 迟到、多客户端、直连、应用排除全局 Prep 命令。
4. **异常与恢复场景**：试用到期禁破坏性重置、建屏失败「重试创建虚拟屏」、唤醒短暂模式不可读宽限复查、无头 Mac 恢复、REST 已生效但验证超时不二次降级、`output_name` 冲突提示、自定义 `port` 校验、Homebrew LaunchAgent 托管与手动运行区分。

---

## 七、用户已拍板决策

1. **自动同步重启门槛**：**已选推荐方案** — 默认仅在 `streamSafety == .confirmedIdle` 时静默自动重启；`unknown` / `confirmedStreaming` 仅告警并由用户确认一键重启；「本机偏好」提供默认关闭的高级开关「允许在无法确认空闲时自动同步重启 Sunshine」（仅覆盖 `unknown`，绝不覆盖 `confirmedStreaming`）。
2. **单次重启策略优先级**：**已选方案 A** — 有 Keychain 凭据 → 官方 REST `POST /api/restart`；无凭据且由 Homebrew LaunchAgent 托管 → `brew services restart sunshine`；无凭据且为 `/Applications/Sunshine.app` → 优雅退出重开 `.app`；其余 → 手动指引。单次操作最多 1 种策略，禁止链式降级。
3. **跨端协议范围**：**已选仅改 Mac 端** — 不动冻结的 G2 跨端协议 Schema 与 `ipc.schema.json`，不改动 Windows 控制伴侣。

---

## 附录：两轮 Codex（GPT）审查关键问题闭环对照

| 轮次 | 级别 | Codex 审查发现（已核实） | v3 闭环落点 |
|---|---|---|---|
| 第 1 轮 | 高 | 无法可靠证明空闲，默认自动重启可能切断真实串流 | `streamSafety` 三态 + 默认 Fail-Closed |
| 第 1 轮 | 高 | `session_stop` 无会话 ID，自动补重启可能误杀新连接 | 彻底取消 `session_stop` 自动补重启 |
| 第 1 轮 | 高 | 重置/权限刷新本身先断画面，试用到期无法重建 | 试用到期禁重置、建屏失败改为重试、前置确认 |
| 第 1 轮 | 高 | 同名最新叶子 PID 可能误选 `--creds` 或其他安装实例 | `p_ruid` + `proc_pidpath` + `KERN_PROCARGS2` + 多根 `.ambiguous` |
| 第 1 轮 | 高 | 重启超时后自动降级可能连续执行两次实际重启 | 单次操作最多 1 种策略，禁止链式降级 |
| 第 1 轮 | 高 | 后台高频 Basic Auth 与硬编码 `47990` 放大凭据误发风险 | 后台纯内核检查 + `SunshineEndpointResolver` 动态端口 |
| 第 1 轮 | 中 | 重建可能复用 `displayID`，回调不可覆盖，测试可能误触真实服务 | `displayGeneration`、不覆盖 `onStateChange`、隔离环境标志 |
| 第 2 轮 | 高 | 高级 `unknown` 开关可能覆盖已知活跃证据（如 `current_app`/本地状态） | `streamSafety` 严格短路优先级，活跃证据绝不可被覆盖 |
| 第 2 轮 | 高 | 原地新开会话不改 `displayGeneration`，存在会话竞态 | 增加 `sessionEpoch` + `CoordinationToken` 复合复核 |
| 第 2 轮 | 高 | 自定义 `port` 或固定配置文件仍可能把 Basic Auth 发给错误服务（如 `48100`） | `PROC_PIDFDSOCKETINFO` 归属核验 + 排除 `SyncServer` 端口 + 覆盖 `PairingSettingsView` |
| 第 2 轮 | 高 | 唤醒时 `isDisplayHealthy()` 把暂时模式不可读判离线，可能误拆屏幕 | 拆分离线与暂时不可读 + 宽限复查 + 授权/会话复核 |
| 第 2 轮 | 高 | `.app` 已发退出后若因换代丢弃回调会永久停服 | 阶段 A（可取消）/ 阶段 B（必须完成恢复拉起）两阶段边界 |
| 第 2 轮 | 高 | M1 测试未禁用向导自动恢复，仍可能执行 `--creds` / 改配置 | `scripts/test-m1-mac.sh` 补 `SUNDECK_DISABLE_ONBOARDING_AUTO=1` 与协调器隔离开关 |
| 第 2 轮 | 中 | `sessionStop` 退回待命失败补建可能间接自动重启 | 生命周期事件显式携带 `allowAutoSunshineSync = false` |
| 第 2 轮 | 中 | `DefaultCommandRunner` 无界等待、向导缓存路径、`getuid()` 语义、UI 缺状态、旧测试断言 | 硬超时执行器、`continuePreparation()` 修复、ConsoleUser 诊断注记、全状态 UI 表、更新 `SunshineAutoSetupTests.swift:398-465` |
