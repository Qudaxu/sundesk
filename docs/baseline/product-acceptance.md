# #26 · V1 双端产品验收台账

**产品放行仍受阻。** 本台账覆盖 [#11 故事 1–34](archive/issue-11-r3.txt)。已登记同版测试包、原生 Windows 回归和局域网双向实传。仍缺安装后交互、会话归属、升级与恢复等真机证据。产品验收与签名、公证、收款、发码和上线各自放行。当前记录不能触发发售。 [发售手册](../RELEASE_SIGNING_AND_LICENSING.md)

[Windows 交互实测与待现场核对步骤](windows-interactive-acceptance.md)覆盖独立配置下的主控台、首次配对、双栏、队列和收回反馈。未替换现用程序，仍需安装后复核。

## 候选与环境

| 项 | 已知值与待登记值 |
|---|---|
| 台账取证起点 | 集成提交 `3b8ff56` 已接通 G2 四入口并清退旧传输入口。`40d997d` 合入收回提示、编号冲突提交保护和双栏路径修复。 `a84b481` 加入编号预览和对预览路径的排他提交。以下自动化结果注明取证范围。 |
| Mac 候选 | 本地测试包 `a8efef1c783195162570c8592debff8c6636900a`，1.0.0-beta.1 / 2026121402，DMG SHA-256 `305144d32e654954b03b6ec0c4d8bf2da05d7b32a45ec9b6ab74b61f693044c5`。SunDeck Local Dev 签名，未公证。 |
| Windows 候选 | 同一提交 `a8efef1`，Release x64，1.0.0-beta.1，安装包 SHA-256 `04ba151e666247ac3b73c85ea6c86a64dc18e6280a339e4f19a50802741c6a94`，未签名。 |
| 自动化宿主 | 本机使用 macOS 27.2.1 (26B131) arm64、Apple Swift 6.4.2、Node 20.20.2。 |
| Mac 历史真机 | 无头 macOS 27.2.1 (26B131) arm64，SunDeck 1.0.0-beta.1，Sunshine `2026.914.233613`。取样时有活动虚拟屏。 |
| Windows 历史真机 | 用户由 Windows 控制伴侣启动 Moonlight 6.2.0。Windows 系统、控制伴侣版本及串流目标均待核对。 |
| V2 定版 | `657d87b047101cbe6a6082adc1d9c98b26592ceb`。原型 `Studio.tsx` SHA-256 为 `31c2799952a62ff8050cb75a2909debb6b1aae0b7fbd8551b1efc819194391de`。 [复核命令](history.md#唯一设计交接) |

记录候选时，两个包应来自同一冻结源码树。保存每端实际提交、构建号、SHA-256、系统和上游版本。每次操作登记时间与时区、故事号、设备代号、显示与网络初态、步骤、预期、实际、恢复结果及脱敏证据位置。使用代号区分同名设备。依赖时序时给双端记录对时。按[恢复手册](recovery.md)预留可用的本机恢复路径。

## 自动化复核

| 边界 | 候选复跑入口 | 候选结果与证据 |
|---|---|---|
| Mac Swift，含实际回环 TLS/WSS | `SUNDECK_LOG_DIR="$(mktemp -d)" swift test --package-path apps/mac-companion`。单独复核线上回归可追加 `--filter SyncServerIntegrationTests`。 | `6958338` 全量发现 119 项，118 项通过，4 GiB 项按需运行。启用 4 GiB 项后，`1cdc0d4` 全量 118 项通过，测试包括真实 TLS/WSS。 |
| CLI 参数和 Unix Socket | `SUNDECK_LOG_DIR="$(mktemp -d)" swift test --package-path apps/mac-cli`。实际显示创建、停止和崩溃恢复在隔离 Mac 执行 `SUNDECK_DISABLE_ONBOARDING_AUTO=1 SUNDECK_LOG_DIR="$(mktemp -d)" bash scripts/test-m1-mac.sh`。 | CLI 3 项通过。历史 M1 脚本等待 IPC 失败，独立显示诊断亦失败。 [T01 记录](verification.md) · [T02 诊断](stream-matrix.md#m1) |
| C++ 客户端实际回环 TLS/WSS | Windows 原生 `SyncHttpClientTests.cpp` 用例含指纹、代际、激活、文件与 WSS 重连。Mac 临时适配运行的结果须标明替换的路由、凭据和测试夹具。 | `a84b481` 在 Mac 用临时路由和内存凭据适配器运行 C++ 真实回环，9 项及 173 条断言通过。 |
| Windows 原生 C++ / Catch2 v3 | 安装前端依赖后，在仓库根执行 `powershell -File scripts/build-win.ps1 -SkipInstall`。另记录 WebView2 与 Win32 手动验收。 [原生环境要求](verification.md) | Windows 原生 CTest 112 项中通过 111，跳过 1，失败 0。窗口和焦点仍待交互验收。 |
| 可移植 Catch2 v3 | 使用 vcpkg 准备原生依赖，CMake 配置与构建 `apps/win-companion`，在构建目录执行 `ctest --output-on-failure`。记录具体 triplet 和 CMake 选项。 | `a84b481` 在 arm64-osx vcpkg、Debug 构建下 75 项通过。 |
| Windows 前端 | 在 `apps/win-companion/frontend` 执行 `npm ci`、`npm run build` 和 `node --test tests/*.mjs`。 | `a84b481` 前端构建和 Node 13 项通过。双栏浏览使用 Chromium 和模拟 WebView 消息桥复核。 |
| Draft 2020-12 Schema 与公钥预检 | 仓库根运行 `uv run --with jsonschema==4.26.0 scripts/verify-protocol.py`。Mac 公钥检查按发售手册执行。 | 19 个 Schema，全部引用与 59 个正反样例通过。 [协议和样例](../PROTOCOL.md#错误与复跑) |

历史结果按来源提交复核。前序基线 `0b4508a` 为 Mac 114 项、CLI 3 项，混版和激活 `febc9ef` / `4284581` 为 Swift 116 项，会话和剪贴板 `1c98d71` 为 Swift 120 项、可移植 Catch2 64 项、Node 9 项。迁移 `39447f7` 随后的 Mac C++ 回环为 7 项、1409 条断言。Mac 中枢前序记录为 Swift 121 项、CLI 3 项，Windows 主控台前序记录为可移植 Catch2 64 项、Node 12 项且构建成功。原始环境、限制和命令见 [beta 基线](verification.md)、[升级与激活](g2-activation.md)、[会话与剪贴板](session-and-clipboard.md)、[Mac 中枢](mac-engine-hub-verification.md)、[Windows 主控台](windows-dashboard-verification.md)、[指定目录](shared-folder-verification.md)。

#23 同名文件、坏摘要及提交期竞争复核使用 `testGrantedBinaryTransfersKeepBothAndDoNotCommitFailedUploads`。修订后的收回用例验证 WSS 仍可认证重连并读到暂停状态，未提交的上传已清理，配对仍有效。切换用例 `testPairedClipboardSurvivesFileCutoverAndLegacyInboxIsUntouched` 检查旧 files 路由返回 404，拒绝旧文件消息，原收件文件、配对与剪贴板 Blob 保留。

Mac 的 4 GiB 回环使用 Python 客户端和测试账户，上传、提交并下载 **4,294,967,296** 字节。下载 SHA-256 为 `124e808a28154d5510e7085adb321bc073185f55c706b2bd3514bc0227a86555`，与测试源相同。复跑命令为 `SUNDECK_LOG_DIR="$(mktemp -d)" SUNDECK_G2_SOAK_CLIENT="$PWD/scripts/test-g2-4gib-client.py" swift test --package-path apps/mac-companion --filter testLoopbackTransfersExactlyFourGiB`。该回环覆盖 Mac 服务读写路径和长度边界，Windows 原生实传见末节。

## 逐故事证据

「历史通过」限定到本表指向的前序环境。「有回归」指可在源码检出复跑的用例。每项真机预期均需在冻结候选上补实测。Swift 测试位于 [SunDeckCoreTests](../../apps/mac-companion/Tests/SunDeckCoreTests/)，Windows C++ 用例位于 [Catch2](../../apps/win-companion/tests/)，前端用例位于 [Node](../../apps/win-companion/frontend/tests/)。下表的 S 指 `SyncServerIntegrationTests`，W 指 `SyncHttpClientTests.cpp`，N 指 `onboarding-tailscale.test.mjs`。测试名可用 `rg -F` 从对应目录定位。

| # | 操作与预期 | 已有实际及证据 | 候选真机缺口 |
|---:|---|---|---|
| 1 | 轮流只保活、看画面、访问文件及使用剪贴板，Mac 分开显示各活动及对象。 | S `testSessionIntentWithoutEvidenceStaysUnknownAndOnlyItsBearerCanRequery` 及 `testClipboardIsExchangedOnlyWithTheConfirmedSameNameCompanion`。历史通过未知、注入确认身份的用例。 [会话记录](session-and-clipboard.md) | 两个 Windows 与直连同时在线，分辨真实活动。 |
| 2 | 在 Mac 收回后先停相关数据、保留配对、报告画面确证状态，无锁屏。 | S `testLocalReclaimReportsUnknownAndPausesDataUntilLocalResume` 有回归。历史手动退出保留配对，独立于收回。 [串流矩阵](stream-matrix.md) | 真机收回、重查、手动结束、配对复连。 |
| 3 | 无头且用户启用锁屏时，确认最后一路正常结束后仅锁一次。 | `PowerAssertionManagerTests.testVirtualDisplayLifecycleWatchdogAndShutdownReleaseAssertions` 检查电源释放。末路、正常结束及锁屏无真机证据。 [串流矩阵](stream-matrix.md) | 自动锁屏保持关闭。需验证两路、重连及重复/丢失 Undo。 |
| 4 | 打开 Mac 中枢，查看四个引擎及权益，并从缺权限状态修复。 | Mac 中枢前序构建和自动化通过。`MacInputInterceptorTests.testAutoStartsTapWhenAccessibilityPermissionBecomesGranted` 与 `LocalizationAndUXTests.testVirtualDisplayStatusFormatterEnAndZh` 可复跑。 [Mac 中枢记录](mac-engine-hub-verification.md) | 四引擎实际状态、系统权限修复和 A 版视觉。 |
| 5 | 首次选择 Windows、iPad 或 Mac，单步失败后从原进度重试，实际看到可操作画面。 | N「address pairing stays available with a discovered Mac and with no discovery result (EN & ZH)」与 `SunshineConfigManagerTests.testOnboardingPolicySuppressesAutoPresentAfterCompleteOrSkip`。 [双端界面记录](windows-dashboard-verification.md) | 三条首次路径及次日回连，逐项记录成功步骤。 |
| 6 | 六位码完成 SunDeck 伴侣配对，四位码在 Moonlight/Sunshine 路径审批，分别核对设备。 | `PairingManagerTests.testPinExpirySingleUseRateLimitAndSHA256TokenStorage`、`LocalizationAndUXTests.testSunshinePinValidatorSanitizesAndValidates`，以及 `ProtocolMessagesTests.cpp` 的 `SunshinePairRequest and SunshinePairResponse validate strictly`。 | 两类码走各自入口、重复和过期、两类配对分别验证。 |
| 7 | 试用走到第八天，核实截止、剩余天数与具名激活。 | S `testDayEightColdStartActivationAndReadbackOverTLS` 和 `LicenseVerifierTests.testTrialStateActiveReminderExpiredAndImmediateLicenseRecovery`。历史通过回环。 [升级与激活](g2-activation.md) | 双端试用显示、错误目标保护与激活确认。 |
| 8 | 分别调整共享、Mac 偏好、当前会话和 Windows 剪贴板，确认写入方唯一。 | `RemoteControlAndScaleTests.testLiveRemoteControlBridgeCombinedUpdateIsAllOrNothingOnFallibleErrors` 与 N「session panel shares the local clipboard switch and hides legacy controls」。 [设置归属](../V1_UX_AND_DESIGN_SPEC.md) | 双端同时操作，验旧送文件入口和旧偏好已退出。 |
| 9 | 直连发送 Ctrl+Alt+K/P，观察正确屏上的 1.5 秒 HUD，确保焦点与本机键不受影响。 | `MacInputInterceptorTests.testOnlySunshineHotkeyEmitsRemoteFeedback`、`MacKeymapEngineTests.testLaptopHotkeysCtrlAltKAndPWorkAcrossAllModesIncludingMacPhysical`。历史使用合成输入回归。 [Mac 中枢记录](mac-engine-hub-verification.md) | 双屏、真实输入、HUD 消失时间与焦点。 |
| 10 | 次日从 B 版主控台回到同一 Mac，核对路由、权益、画面与文件主动作。 | N「dashboard keeps the picture first through data loss and hides stale entitlement」。前序 Node、前端构建通过。 [Windows 主控台记录](windows-dashboard-verification.md) | 次日回连、两类主动作、真实路由及 #25 文件入口。 |
| 11 | 切换两台 Mac，每台只显示自己的权益，控制伴侣新装无需本地授权槽。 | S `testPairAndStatusNeverExposeSignedLicense`，W「Activation transmits only to the reviewed host and rejects another Mac's status」。历史回环覆盖同名异机。 [迁移记录](g2-activation.md#windows-迁移复跑) | Windows 新装及两台 Mac 来回切换。 |
| 12 | Windows 连接冷启动已到期无头 Mac，在没有画面时激活明确指定的目标。 | S `testDayEightColdStartActivationAndReadbackOverTLS`。历史回环覆盖权限、错机、坏码、存储失败及成功回读。 [升级与激活](g2-activation.md) | 同版双端对真实到期无头 Mac 激活，记录画面前后状态。 |
| 13 | 全屏用控制坞直达带任务数的文件窗口，会话页单独切换剪贴板。 | N「the dock exposes the seven approved actions in order」及「the WebView bridge keeps transfer, clipboard, and picture actions distinct」。 [Windows 主控台记录](windows-dashboard-verification.md) | 全屏角标变化、托盘与会话开关一致、#25 同版四入口。 |
| 14 | 触发 Mac 收回，Windows 明示状态并等待用户操作。 | S `testLocalReclaimReportsUnknownAndPausesDataUntilLocalResume` 有回归。保守产品路径使用手动核对。 [串流矩阵](stream-matrix.md) | 原生控制伴侣核实无自动重启、无关闭错误窗口。 |
| 15 | 跨会话和跨 Mac 切换。仅确认归属时恢复该机缩放、键位，直连恢复默认基线。 | `RemoteControlAndScaleTests.testAvailableScaleModesAndInPlaceApplyScaleMode` 和 `ProtocolMessagesTests.cpp` 的 `session state applies only to the matching launch identity`。 | 实际归属及下一位直连用户，自动恢复保持门控。 |
| 16 | 从主控台、控制坞、托盘、通知反复打开同一 A 窗，保留原路径、设备、队列，纯数据可用。 | #24 `95ea682` / `3de52b2` 原生桥接与 `FloatingDockLayoutTests.cpp` 焦点用例。切换前的内部集成证据。 | #25 同版完整四入口与纯数据场景，旧通知不得改投。 |
| 17 | 全屏中收起、关闭或按 Esc 隐藏，任务继续。焦点回到仍匹配的来源，Alt+Tab 后保持现状。 | `FloatingDockLayoutTests.cpp` 的 `file window returns focus only to the still-current origin` 有可移植回归。 | Win32/WebView2 两显示器、桌面来源、Alt+Tab、编辑和弹层。 |
| 18 | 两端浏览、新建目录，双向传零字节、4 GiB、超限与特殊名称文件。 | S `testGrantedBinaryTransfersKeepBothAndDoNotCommitFailedUploads`。W `G2 upload sends fixed-length raw bytes, base64url metadata and a zero-byte receipt`、`G2 download sends a revision and hides incomplete or cancelled files`。共享目录历史使用稀疏超限项。 [目录记录](shared-folder-verification.md) | 原生客户端已双向实传 4,294,967,296 字节并校验长度与摘要。待安装包交互、中文长名和保留名复测。 |
| 19 | 预设保留两者，跳过有回执，覆盖须二次确认并复核变化。 | S 文件回环和 `FsTransferFileTests.cpp` 的 `Atomic download keeps a racing target and handles a long Chinese name`，`FileTransferQueueTests.cpp` 的 `An unresolved conflict serializes the queue and skip has a local receipt`。 | Windows 真实测试确认目录异型和目标改写保护；已修复目录租约下的共享冲突，跨机单文件覆盖通过。Mac 明确覆盖仍未开放。批量保留两者和跳过已实现，仍需真机回归。 |
| 20 | 两台同名设备只有获准身份可访问指定共享目录。验证路径和敏感项拒绝。 | S `testSharedFolderRequiresExplicitGrantAndNeverFollowsLinks`。历史 TLS 验证显式授权、重新配对、旧根及链接。 [目录记录](shared-folder-verification.md) | 原生 Windows 访问目标、Mac TCC 拒绝、共享根更换。 |
| 21 | 在 iPad 用官方 Moonlight 独立完成四位审批、触控、软件键盘、退出与外接键盘。 | 引导随 Mac 构建，使用上游文档。 [iPad 取证项](mac-engine-hub-verification.md#hardware-checks-still-required) | iPadOS、Moonlight 与输入设备版本，完整实操未测。 |
| 22 | 在 MacBook 分别验证 LAN 屏幕共享和私网 Moonlight，记录原样输入及适配。 | Mac 帮助提供路径。 [MacBook 取证项](mac-engine-hub-verification.md#hardware-checks-still-required) | 两条真实连接均待验，按系统与客户端版本限定支持。 |
| 23 | LAN 切热点并观察中继，再回 LAN，界面显示实际路径和失败步骤，包长恢复。 | `EndpointSelectorTests.cpp` 的 `Stream selection requires a Sunshine response and prefers a restored LAN`，`TailscaleStatusParserTests.cpp` 的 `TailscaleStatusParser distinguishes Direct P2P CurAddr vs DERP Relay and finds peers`，`MoonlightPresetLogicTests.cpp` 的 `PacketSize toggles 0 on LAN vs 1024 on P2P/DERP and DERP applies weak-net cap`。 | 实际 LAN、P2P、DERP、回 LAN 与注册表包长恢复。 |
| 24 | Windows A/B 同时在线，只有确认所有者可写会话及双向传文本、图片。 | S `testClipboardIsExchangedOnlyWithTheConfirmedSameNameCompanion` 使用注入归属。可移植 `ClipboardAntiLoopTests.cpp` 覆盖图片回环和敏感文本滤除。 [会话记录](session-and-clipboard.md) | 双 Windows 系统剪贴板、归属门控、不补发及敏感项不外发。 |
| 25 | 给同名设备分别配对，按身份撤销其中一台，另一台及其数据授权不受影响。 | S `testSharedFolderRequiresExplicitGrantAndNeverFollowsLinks`、`testWebSocketDisconnectAndUnpairImmediatelyEmitUpdatedSnapshots`。 [目录记录](shared-folder-verification.md) | 实际同名 A/B，双端重连及两类配对核对。 |
| 26 | 保持画面与在传文件跨过到期，停止尚未开传任务。接着完成激活。 | WSS / S 到期回归见 [会话记录](session-and-clipboard.md)，`FileTransferQueueTests.cpp` 的 `Expiry allows only the already streaming file to finish` 有可移植回归。 | 同版双端实际画面、已接纳流与待确认队列跨时点，主动撤权优先。 |
| 27 | 任意一端先升级或回退，显示应更新端。成组恢复后配对、文件和可恢复旧码仍在。 | S `testNegotiationRejectsOldClientsBeforeBusinessParsing`，W「saved pairing survives Mac rollback and the next WSS upgrade negotiates again」。 [协议矩阵](../PROTOCOL.md#先探测再配对或恢复连接) | 安装包升级及回退，含真实旧版、首次配对、旧存量、两个顺序。 |
| 28 | 选择旧码要激活的 Mac，模拟丢回包，目标成功回读前保留旧副本。 | W「Legacy activation checks the reviewed Mac and only removes acknowledged, read-back copies」。N「activation review is specific to the connection, target Mac and encrypted copy」。历史回环通过。 [迁移记录](g2-activation.md#windows-迁移复跑) | 原生 DPAPI、误选同名设备、安装迁移中断与成组回退。 |
| 29 | 终止待确认时看到手动核对。只以真实画面及上游状态判断是否已经结束。 | S `testSessionIntentWithoutEvidenceStaysUnknownAndOnlyItsBearerCanRequery`。历史用户手动退出后画面消失且配对仍在。 [串流矩阵](stream-matrix.md) | 对时验证应用存续、仍在更新的画面、上游会话及目标窗口。 |
| 30 | 断网、取消、盘满或改源导致失败，显示原因与目的地，从头重试，目标原文件无损。 | S `testGrantedBinaryTransfersKeepBothAndDoNotCommitFailedUploads`，W G2 下载用例，`FsTransferFileTests.cpp` 的 `Incomplete download leaves no temporary file and a zero-byte reserved name can commit`。 | 原生真实网络与磁盘故障，检查临时文件、失败原因、重试及定位。 |
| 31 | 中英文、深浅色、键盘、读屏及混合 DPI 下可完成各页动作。 | `FloatingDockLayoutTests.cpp` 的 `file window fits small and negative-coordinate monitor work areas`，N 文案与动作顺序覆盖。 | 五页原生端逐页对照，双屏 125% / 150% / 200%、焦点、可访问名称及 4.5∶1 普通文本对比度。 |
| 32 | 传输中收窄或撤权，受影响流中止并清空过期视图，独立结束视频可保留获准任务。 | S `testSharedFolderRequiresExplicitGrantAndNeverFollowsLinks`，#23 `0aa549d` 将文件范围通知与视频状态分开。 [G2 范围约定](../PROTOCOL.md#指定目录与普通文件) | 两个真实控制端持旧列表并同时传输，核验目标与清理。 |
| 33 | 连接丢失显示未知，已知到期才提供激活。恢复连接重新读取。 | N「dock distinguishes unknown file entitlement from expired trial」及「dashboard keeps the picture first through data loss and hides stale entitlement」。 [Windows 主控台记录](windows-dashboard-verification.md) | 断开伴侣数据而保留实际画面，重连时核对按钮和权益。 |
| 34 | 预览脱敏诊断，备份后恢复配置，保留文件及可远程恢复的路径。 | `SunshineConfigManagerTests.testAtomicBackupPreservesCommentsCustomKeysAndMergesPrepCmdIdempotently`、`IPCServerTests.testStructuredLoggerRedactsSensitiveData` 与 Windows `RedactorTests.cpp`。 [beta 复核](verification.md) | 隔离机执行配置恢复和显示重置，复核两端诊断及 #25 前后已有用户数据。 |

## 支持与阻断矩阵

| 组合或能力 | 证据范围 | 当前可交付行为或阻断项 |
|---|---|---|
| 无头 beta Mac × Windows 控制伴侣 × Moonlight 6.2.0 | 用户成功断开、重连，快捷键退出后原配对仍在。只读 Mac 采样、管理接口 401 及实际版本见 [#13 串流矩阵](stream-matrix.md)。两类配对未分别确认。 | 可提示用户在对应 Moonlight 窗口手动核对或退出。自动接管、关窗和锁屏保持禁用。 |
| G2 Mac × Windows，可达时的管理与激活 | Mac 与客户端真实 TLS/WSS 回环，以及注入身份和可移植测试。 | 回环支持测试进入下一轮。原生 DPAPI、真实 TLS 线路、隔夜及到期远程激活须以候选实机记录放行。 |
| G2 同版，授权目录内双向普通文件 | Mac 实际 TLS 4 GiB 回环，C++ 可移植队列，#25 切换协议回归。现有目标可比较路径、大小及修改时间，预览编号后保留两者或跳过。预览名被占用会重新确认。批量保留两者和跳过已实现。Windows NTFS 单文件覆盖通过原生回归，Mac 明确覆盖仍未开放。 | 目标上限为双方协商较小值且含 4 GiB。必须完成真机实字节双向、权限变化、中断恢复及四入口切换才可承诺。 |
| G2 同版，画面归属、定向结束与剪贴板 | 注入归属的回环验证。历史实际串流缺少单次身份与官方终止证据。 | 归属待确认时仅显示已观察到的数据/伴侣状态与画面待核对，禁用会话写入和双向剪贴板。先停数据再手动核对画面。 |
| 实机回收、最后一路正常结束、显示恢复 | `#13` 部分无头证据和隔离显示诊断失败。 | #13 的自动化放权依据仍缺失。错误窗口、误锁风险或无法恢复远程访问时冻结候选。 |
| 混版、旧码迁移或故障回退 | 历史真实回环及兼容矩阵。 | 依 [协议](../PROTOCOL.md#先探测再配对或恢复连接) 指明升级端。两种顺序、混版回退、存量凭据和文件需实机安装包验证。 |
| 有屏 Mac、Windows A/B、iPad、MacBook、跨网 | 本台账没有完整候选真机证据。 | 仅提供官方连接指南及手动检查。不得宣称已通过跨网、触控键盘、双屏焦点、真实图片或显示恢复。未验证的支持声明须删减或阻断。 |

## V2 定版逐页对照

先用 [定版核验](history.md#唯一设计交接)校验原型标识，再从实际应用依次打开各页，按 [V1 规范](../V1_UX_AND_DESIGN_SPEC.md)逐项操作。下表状态针对原生候选。记录每种语言及主题的脱敏截图、键盘或读屏操作记录，以及窗口大小和显示缩放。

| 页面 | 版式与主要测点 | 已有证据与候选缺口 |
|---|---|---|
| 双端首次连接 | A。选设备，区分伴侣与画面配对，保留成功步骤，失败可单步重试。 | Mac/Windows 前序构建与回归。候选逐页截图和首次实机流程待验。 |
| Mac 引擎中枢 | A。常驻左栏身份、权益、活动和四页导航。右栏独立滚动。 | 前序 Mac 构建。候选 680×500 pt、四页、权限、诊断及读屏待验。 |
| Windows 主控台 | B。所选 Mac、任务、路径、刷新率、文件行动和权益。 | 前序 Node 动作和数据掉线回归。候选 540×580、原生 WebView2、跨设备与近期开启状态待验。 |
| 串流与控制坞 | A。右边七项顺序，文件直开，会话单独控制剪贴板。 | 前序 Node 验证顺序与桥接。全屏与混合 DPI、跨屏与正确键盘焦点待验。 |
| 双栏文件传输器 | A。左本机右 Mac、双向按钮、底部队列、冲突在队列内处理。 | #22–24 内部集成与可移植回归。#25 四入口、原生 WebView2 隐藏续传、队列与目标路径保留待验。 |

从 Windows B 主控台进入 A 控制坞或 A 双栏，从控制坞进同一个双栏并返回 B，期间在原目标留一项在传或待确认任务。关闭窗口、由托盘或通知重开并检查所选 Mac、单次会话、双端目录和原队列。跨组再测切换至同名设备、新通知与旧通知、Alt+Tab 和屏幕变化。只有退回同一有效来源且用户未切换前台时才可还焦点。

## 真机顺序与签收

1. 冻结清单中的同一对安装包，准备有屏 Mac 与无头 Mac、Windows A/B、iPad 和 MacBook。用测试账号、普通测试文件、可确认的独立本机恢复路径。复跑上述自动化并留存摘要。
2. 先跑新装、首次操作与次日回连，再跑 LAN → 热点实测 DERP → LAN。采集伴侣与 Moonlight 实际路线，两端日志按时对齐。记录实际和恢复的包长。分开确认画面与数据。
3. 按 [#13 串流矩阵](stream-matrix.md)跑本机收回、直连与控制伴侣、Desktop 与单应用、Windows A/B 同名，核查另一设备和窗口。覆盖正常断开、主动收回、重连、重复或丢失 Undo 与崩溃。以实际画面、已核实的上游状态与会话身份核查结束，另记应用存续、两类配对、显示、合成键、电源与锁屏。
4. 在双屏执行 V2、键盘焦点和图片剪贴板验收。双向实传 4 GiB 各一次并核对原始与目标大小、SHA-256。补零字节、上限加一、长中文名、保留名、冲突、源变化、断网、盘满、取消和授权收窄。逐次检查既有目标保留、临时文件清理与可重试状态。
5. 执行两种升级顺序与回退、迁移中断、到期冷启激活、带画面和在传任务跨到期、收回及显示恢复。核对 #25 切换后旧用户文件、Blob、配对和可恢复旧码。确认旧入口、监听、文件路由与消息无读写能力。
6. 错机、误撤、误锁、误关、隐私泄漏、静默覆盖或不可恢复均阻断。修复后重建一对候选，复跑受影响场景和全量回归。待验故事登记保守行为、删减承诺或标明阻断。产品负责人按同版证据签收后，独立发售流程才接手。 [恢复手册](recovery.md)

## Windows 原生覆盖后端复核

Windows agent 在独立检出上测试了提交 `e0fde7075a36dc78b68df9333d278c260c6b5f59`。Windows 11 26H2、MSVC 19.51、CMake 4.3.2，本地 NTFS 临时目录。构建成功，完整 CTest 共 106 项，104 项通过、2 项跳过、0 项失败。上一轮失败的四项普通下载测试均通过。单独执行 `[overwrite]` 得到 3 个通过用例、2 个跳过用例，74 条断言通过。

符号链接替换分段由于缺少创建符号链接的权限而跳过。非事务文件系统测试由于没有可写测试卷而跳过。报告未覆盖应用界面和两端实际传输，后续界面接通后仍须复测。

来源是 Windows agent 的《SunDeck-NTFS-overwrite-validation-e0fde70.md》，完整日志保存在该机器的独立测试目录旁。

## 遗留问题 · 双向明确覆盖

Windows 11 上，候选 `7fb905d2471de294e456a5b727883a4cf074ce8b` 的真实 Mac → Windows 普通文件覆盖在确认后回到待确认，原文件保留。应用诊断为 `stage=rename_target win32_error=32`，目录租约回归在 Windows 失败。目标在确认期间改写时会重新审核，目录异型和取消保护通过。测试报告位于用户提供的本机共享目录 `sundeckshare/sundeck-win-overwrite-1cdfdee-1711/SunDeck-7fb905d-test-report.md`。

Windows 上传到 Mac 的明确覆盖仍由 Mac 安全拒绝。两端可使用保留两者或跳过。2026-12-14 用户确认先记录并继续其他工作；故事 19 和 #23 的覆盖验收保持未通过。后续修复须保留目标版本复核、授权撤销、目录约束与用户文件，在同版双端复测普通覆盖及并发变化。

## 2026-12-14 集成分支复跑

源码提交 `0972f84` 在 macOS 27.2.1 arm64 上执行。Swift 全量 119 项中 118 项通过、1 项跳过，跳过的是需显式启用的 4 GiB 回环。首次与其他回环测试并行运行时，剪贴板集成测试因端口占用失败，串行重跑通过。CLI 3 项、可移植 Catch2 85 项、前端 14 项及构建、19 个 Schema 的 59 个样例均通过。使用 Mac 临时路由与内存凭据适配器的 C++ TLS/WSS 回环 9 项、171 条断言通过。上述不代替 Windows 原生和双端真机验收。

## 2026-12-14 · 收回回归和 Mac 测试包 a9424c4

- #18、#19：C++ 回环复现了暂停快照先到时仍允许旧会话交换剪贴板的情况，修复前四条断言失败。修复后先暂停、迟到确认、重新开放数据均不能恢复原会话权限，另一会话独立确认后可用。使用测试对端提供确认，未改变真实 Sunshine 归属判断。Mac 上使用临时路由、内存凭据等适配的 TLS/WSS 测试共 9 项 184 条断言通过，相关单项另连续三次各 22 条断言通过。
- 前端 15 项及构建通过。收回优先于历史画面状态，已连上基座但归属未知时提示核对。数据重连期间保留既有画面入口。暂停时不显示剪贴板同步中，不开放键位和缩放写入。实际 WebView2 和原生控制坞仍待验。
- Swift 全量同时设置 `SUNDECK_TEST_CLI` 和 `SUNDECK_G2_SOAK_CLIENT` 后 120 项通过，无跳过。4 GiB 上传及下载均为 4,294,967,296 字节，摘要与上文一致。CLI 3 项、Mac 可移植 Catch2 85 项、19 个 Schema 的 59 个样例通过。DMG 校验、只读挂载后的应用签名检查均通过。使用镜像内 Release CLI 复跑[隔离 IPC 场景](stream-matrix.md)通过。未安装替换运行中的基座。
- 当时 Windows SSH 在 TCP 连接阶段超时，后续已连通，结果见下节。下一次从相同提交独立检出，在 Windows 运行前端、MSVC Release 和完整 CTest，单独核实 `[overwrite]` 与目录保护，再构建安装包并核对摘要。#13、#23、#26 仍未签收。

## 2026-12-14 · a8efef1 双端测试包与原生实传

Windows 11 构建 26300、MSVC 19.51.36244 x64 Release、NTFS、Inno Setup 6.7.3。独立检出执行 npm ci、前端 15 项、build-win.ps1 -SkipInstall、package-win.ps1 -SkipBuild。原生 CTest 111 通过，0 失败。仅非事务卷场景跳过，测试机可写盘均为 NTFS。Mac 可移植 Catch2 85 项、CLI 3 项、19 个 Schema 的 59 个样例均通过。DMG 校验、只读挂载与应用签名检查通过。两端包未安装到现用环境。

Windows 文件浏览器持有目录租约时，原版普通下载和确认覆盖在重命名时均可复现失败。改用[同目录简单文件名重命名](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/ntifs/ns-ntifs-_file_rename_information)，不再按完整路径重新打开目标目录。保留目录及祖先防改名保护、版本复核、排他创建和事务回滚。测试覆盖新文件、并发占名、旧版目标、重解析点及目录保护。Mac 对已存在文件的覆盖仍安全拒绝，故事 19 保持开放。

Windows 原生 SyncHttpClient 经局域网直接连接隔离的 Swift SyncServer，使用临时配对、证书指纹和已授权临时目录。SSH 只传测试配置和结果。依次上传和下载 0、1,024 和 4,294,967,296 字节，1,024 字节项明确覆盖已复核的 Windows 测试文件。独立运行和全量复跑各通过 26 条断言。全量使用只读挂载的 DMG 内 CLI 和仓库的 SSH 脚本，Swift 120 项全部通过，跨机用例耗时 133.324 秒。4 GiB 项下载 SHA-256 为 `124e808a28154d5510e7085adb321bc073185f55c706b2bd3514bc0227a86555`，与生成的源数据一致。测试没有操作 WebView2，未覆盖点击确认流程。

复跑前在 Windows 独立目录构建原生测试，确认目标 SSH 主机密钥与两端可用空间。示例中的别名、路径和地址按测试环境替换。测试凭据仅经标准输入传递。

```sh
SUNDECK_TEST_SSH=win-test SUNDECK_TEST_WIN_DIR='D:\sundesk' \
SUNDECK_TEST_MAC_IP=192.168.1.10 SUNDECK_LOG_DIR="$(mktemp -d)" \
SUNDECK_G2_SOAK_CLIENT="$PWD/scripts/test-g2-windows-lan.py" \
swift test --package-path apps/mac-companion --filter testLoopbackTransfersExactlyFourGiB
```

## 2026-12-15/16 · Windows Session 1 真实入口与跨版本/到期/崩溃复核

`2026-12-15 23:47 – 2026-12-16 00:10 +08:00`（Mac `00:47 – 01:10 +09:00`），在 Windows 11 家庭版 `10.0.26300`（Session 1 解锁交互桌面、单屏 `3120×2080` 200% DPI、NTFS C:/D:、Moonlight `6.2.0.0`）上复核候选 `a8efef1`：

- **正式安装与到期提示**：确认 `D:\sundeckapp\SunDeck\SunDeckWinCompanion.exe`（SHA-256 `30f90035ccacc18f576578797e71d4e1777bb03fb3200e3396337a18180d3d28`）与 `a8efef1` 构建产物一致，安装包 SHA-256 与 `dist/spec11-a8efef1/SHA256SUMS` 一致。原地升级后 `strict-license.enforced` 已清除，许可声明齐全，原 DPAPI `sync_credentials.dat` 与配置保留。真实鼠标右键正式实例系统托盘图标打开主控台，面对已到期且暂停数据的实机 Mac（`1.0.0-beta.1` / `2026121402`），准确显示「试用已到期」「激活这台 Mac」「Mac 已停止远程数据访问」「共享目录暂不可用」并禁用主控台文件传输按钮。
- **真实托盘、冲突重试、焦点与崩溃恢复**：隔离 `a8efef1` 实例经真实 DPAPI 与局域网 TLS/WSS 连接隔离 Swift SyncServer，验证了真实鼠标右键托盘重开待确认冲突窗口（同句柄、同设备、同目录、原冲突保留）、取消并从头重试、保留两者不覆盖原文件、清理已结束、记事本前台时不抢焦点，以及强杀重启后无 `.tmp` 残留并自动凭 DPAPI 重连。原生 Windows Catch2 `[dpapi],[license],[devices],[overwrite]` 复跑 15 通过、1 跳过（无非 TxF 卷）、153 断言全通过。
- **跨版本协议探测**：隔离 `a8efef1` Windows 实例连接模拟 1 代协议 Mac，主控台提示「更新这台 Mac 上的 SunDeck」并声明保留已有配对，验证 `sync_credentials.dat` SHA-256 未变。
- **剩余受阻与待现场项**：系统完成通知横幅点击因 Windows 11 午夜勿扰模式（`NIIF_RESPECT_QUIET_TIME`）受阻；真实 Moonlight Desktop 串流、全屏控制坞、双屏混合 DPI（125%/150%/200%）、双端剪贴板隔离、本机收回画面核对、LAN ↔ 手机热点切网、次日回连与同名设备撤权仍待用户现场完成，详表见 [Windows 交互验收](windows-interactive-acceptance.md)。产品放行仍保持受阻。

## 2026-12-16 · Mac 公钥更新构建 `b10503b`（`2026121601`）

为启用 `origin/codex/spec-11`（`1f54224` / `863c432`）中的新 Ed25519 验签公钥（`b05a9a24...`）以完成实机 PRO 激活与后续现场验收，合入 `1f54224` 后单独登记 Mac 构建（`apps/win-companion` 无代码变更，Windows 端继续使用 `a8efef1` 正式安装实例）：

- **提交**：`b10503b0178355d9be8fd8e6306ff377f81bb2e2`
- **版本 / 构建号**：`1.0.0-beta.1` / `2026121601`（`SunDeck Local Dev` 签名，未公证）
- **DMG SHA-256**：`f1338029655edc167f593ee10ee7678982f9d817e01235d0dbda628f738d1af7`
- **二进制 `SunDeckMacCompanion` SHA-256**：`a85b424691d0f7b60537681f27e51de8c9d234be7c0bb35714f3caae51a45468`
- **预检**：`scripts/verify-mac-license-pubkey.py` 通过，`LicenseVerifierTests` 7/7 通过，已安装至 `/Applications/SunDeck.app`。按交接规范，此前 `a8efef1` 构建的 Mac 证据不自动外推至本次新构建。
- **实机 Pro 与现场更新（2026-12-16 01:32 – 2026-12-17 00:30 +09:00）**：
  - Mac 经新公钥验证离线授权后进入 `Host Pro` 并恢复 B2 键位引擎；Windows 自动重连并读回 `Host Pro` 与共享目录。
  - 现场依次验证并通过：**第 1 项（关闭勿扰后系统完成通知横幅点击重开）**、**第 2 项（真实 Moonlight Desktop 串流、全屏悬浮控制坞 7 项动作含显示缩放/键位/画质/双向剪贴板/文件传输/切回 Windows ↔ 返回远程桌面/二次确认结束串流、`Alt+Tab` 不抢焦点）**、**第 3 项（Mac 本机收回立即隐藏控制坞、暂停并释放 B2 键位无 Ctrl 粘连、停数据保留配对、Mac 菜单栏一键恢复远程数据、Windows 主控台与托盘自动还原为「返回远程桌面/返回远程画面」）**。
  - 本轮实机验收共定位并修复 6 项跨端/Windows 缺陷（`Dashboard.tsx` 再次连接入口、`ShouldShowFloatingDock` 控制坞可见性、`BuildStateJson` 画质字段、`switch_to_windows`/`return_to_remote`/`disconnect_moonlight` 闭环、Mac `SyncServer` 单活伴侣控制权与收回暂停键位、Mac 菜单栏恢复入口及 Windows 恢复自动重发 `BeginStreamIntent` 与托盘文案）；最终实机运行 Mac `2026121702`（SHA-256 `46b69089f45807953cde16e61f535cd3aa2b833804862ec520c0411322b11eed`）与 Windows `SunDeckWinCompanion.exe`（SHA-256 `59ec3b01948d43fa3d9b5287591d2305a48dd49e4696ad624cf0b11375fde328`），前端 17/17、Windows 原生 CTest 112 通过 / 1 跳过 / 0 失败、Swift 相关回归全通过。
  - **仅余环境受限项**：第 4 项（LAN ↔ 手机热点 ↔ LAN 切网与 DERP）、次日回连、非 TxF 卷覆盖、双屏混合 DPI、第二台同名 Windows、iPad/MacBook 直连，以及基于最新修复提交重打一对冻结安装包（DMG + Inno Setup）与正式签名公证。
