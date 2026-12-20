import AppKit
import SunDeckCore
import SwiftUI

extension MacKeymapMode {
    func hostLabel(language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .uuOffice: return SunDeckL10n.t("Windows shortcuts", zh: "Windows 快捷键", language: language)
        case .macPhysical: return SunDeckL10n.t("Mac layout", zh: "Mac 键位", language: language)
        case .bypass: return SunDeckL10n.t("Direct input", zh: "原样输入", language: language)
        }
    }
}

extension SunDeckCompanionModel {
    var hostName: String {
        Host.current().localizedName ?? "Mac"
    }

    var hostEntitlementLabel: String {
        let language = languagePreference.resolve()
        switch licenseState.trialState {
        case .licensed:
            return licenseState.payload?.isPerpetual == false
                ? SunDeckL10n.t("Host Pro · Active", zh: "Host Pro · 已激活", language: language)
                : SunDeckL10n.t("Host Pro · Lifetime", zh: "Host Pro · 永久授权", language: language)
        case .expired:
            return SunDeckL10n.t("Trial expired", zh: "试用已到期", language: language)
        case .active(let days, _), .reminder(let days, _):
            return SunDeckL10n.t(
                days == 1 ? "Trial · 1 day left" : "Trial · \(days) days left",
                zh: "试用剩余 \(days) 天",
                language: language
            )
        }
    }

    var hasSessionDisplay: Bool {
        displayState.activeDisplayId != nil && !displayState.isStandby
    }

    var showsVideoActivity: Bool {
        hasSessionDisplay || syncState.viewingClientId != nil
    }

    var shouldCheckVideo: Bool {
        showsVideoActivity || syncState.videoStatusUnverified || syncState.remoteDataPaused
    }

    var canReclaim: Bool {
        syncState.isListening && !syncState.remoteDataPaused &&
            (showsVideoActivity || hasFileActivity || syncState.clipboardClientId != nil)
    }

    func activityDeviceName(_ id: String) -> String {
        let name = syncState.pairedClients.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.clientName
        return name.map { "\($0) · \(id.suffix(8).uppercased())" } ?? String(id.suffix(8).uppercased())
    }

    var hasFileActivity: Bool {
        !syncState.fileTransferClientIds.isEmpty
    }

    var activityHeadline: String {
        let language = languagePreference.resolve()
        if syncState.remoteDataPaused {
            return SunDeckL10n.t("Data stopped · Check video", zh: "数据已停止 · 画面待确认", language: language)
        }
        if let viewer = syncState.viewingClientId {
            let device = activityDeviceName(viewer)
            return SunDeckL10n.t("Viewing · \(device)", zh: "正在观看 · \(device)", language: language)
        }
        if shouldCheckVideo {
            return SunDeckL10n.t("Video status unverified", zh: "画面状态待确认", language: language)
        }
        if hasFileActivity {
            return SunDeckL10n.t("File transfer active", zh: "正在传输文件", language: language)
        }
        if !syncState.isListening {
            return SunDeckL10n.t("Companion service offline", zh: "伴侣服务未上线", language: language)
        }
        return SunDeckL10n.t("On standby", zh: "在线待命", language: language)
    }
}

/// Prototype A Sidebar bottom activity & reclaim card (.brief).
struct HostActivityView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    @State private var verifyVideo = false

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: model.languagePreference.resolve())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    SDStatusDot(color: statusDotColor)
                    Text(model.activityHeadline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SDTheme.ink)
                        .lineLimit(2)
                }
                Text(activityDetails)
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help("\(model.activityHeadline)\n\(videoStatus)\n\(fileStatus)\n\(clipboardStatus)")

            if model.syncState.remoteDataPaused {
                Button(t("Resume remote data", zh: "恢复远程数据")) {
                    delegate.resumeRemoteData()
                }
                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true, fullWidth: true))
            } else if model.canReclaim {
                Button(model.showsVideoActivity
                    ? t("Reclaim Mac", zh: "收回本机")
                    : t("Stop remote data access", zh: "停止数据访问")) {
                    delegate.reclaimRemoteData()
                }
                .buttonStyle(SDToneButtonStyle(role: .destructive, compact: true, fullWidth: true))
            }

            if model.shouldCheckVideo {
                Button(t("Check video status", zh: "核对画面")) {
                    verifyVideo = true
                }
                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true, fullWidth: true))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
        .alert(t("Check the video in Moonlight", zh: "在 Moonlight 中核对画面"), isPresented: $verifyVideo) {
            Button(t("OK", zh: "好"), role: .cancel) {}
        } message: {
            Text(t(
                "Open the device playing this Mac’s desktop. Disconnect that session in Moonlight and check whether the picture has stopped.",
                zh: "在正在播放这台 Mac 桌面的设备上打开 Moonlight，手动断开该会话并确认画面已停止。"
            ))
        }
    }

    private var statusDotColor: Color {
        if model.syncState.remoteDataPaused || (model.shouldCheckVideo && !model.showsVideoActivity) {
            return SDTheme.warning
        }
        if !model.syncState.isListening {
            return SDTheme.danger
        }
        return SDTheme.success
    }

    private var activityDetails: String {
        if model.syncState.remoteDataPaused { return t("Verify video in Moonlight", zh: "请在 Moonlight 核对画面") }
        if model.shouldCheckVideo || model.hasFileActivity || model.syncState.clipboardClientId != nil {
            return [fileStatus, clipboardStatus].joined(separator: "\n")
        }
        let pairedCount = model.syncState.pairedClients.count
        if pairedCount > 0 {
            return t("\(pairedCount) paired device(s)", zh: "已配对 \(pairedCount) 台设备")
        }
        return t("Add your first device", zh: "添加首台设备")
    }

    private var videoStatus: String {
        if let viewer = model.syncState.viewingClientId {
            let device = model.activityDeviceName(viewer)
            return t("Video · \(device)", zh: "画面 · \(device)")
        }
        if model.shouldCheckVideo { return t("Video · viewer unverified", zh: "画面 · 观看者待确认") }
        return t("Video · no confirmed viewer", zh: "画面 · 无已确认观看者")
    }

    private var fileStatus: String {
        let clients = model.syncState.fileTransferClientIds.sorted().map(model.activityDeviceName)
        guard !clients.isEmpty else { return t("Files · idle", zh: "文件 · 待命") }
        let names = clients.joined(separator: ", ")
        return t("Files · \(names)", zh: "文件 · \(names)")
    }

    private var clipboardStatus: String {
        if model.syncState.remoteDataPaused || !model.syncState.clipboardSyncEnabled
            || !model.licenseState.entitlements.isFullAccessUnlocked {
            return t("Clipboard · paused", zh: "剪贴板 · 已暂停")
        }
        if let controller = model.syncState.clipboardClientId {
            let device = model.activityDeviceName(controller)
            return t("Clipboard · \(device)", zh: "剪贴板 · \(device)")
        }
        return t("Clipboard · no confirmed controller", zh: "剪贴板 · 无已确认控制端")
    }
}

/// Prototype A Engine Overview panel.
struct EngineOverviewView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    let select: (SettingsTab) -> Void
    @State private var confirmRestartSunshine = false

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    private var syncBanner: (message: String, tone: SDStatusPillTone, action: SyncBannerAction)? {
        let sync = model.sunshineSyncState
        guard !sync.isDisabledForTesting else { return nil }
        if case .createFailed = sync.displayStatus {
            return (
                t("Virtual display creation failed. Retry creation before starting a remote stream.", zh: "虚拟屏创建失败。请重试创建后再开始远程串流。"),
                .warning,
                .retryDisplay
            )
        }
        if case .ambiguous(let count, _) = sync.sunshineInstance {
            return (
                t("Detected \(count) separate Sunshine instances. Automatic and one-click restart are disabled to avoid affecting the wrong service — check running processes manually.", zh: "检测到 \(count) 个独立的 Sunshine 实例。为避免误操作，已禁用自动及一键重启，请手动核对运行中的进程。"),
                .warning,
                .recheck
            )
        }
        if case .unknown(let code) = sync.sunshineInstance, code != "not_checked" {
            return (
                t("Unable to verify the local Sunshine process state (\(code)). Re-check after permissions settle.", zh: "无法确认本机 Sunshine 进程状态（\(code)），请稍后重新检查。"),
                .warning,
                .recheck
            )
        }
        switch sync.operationState {
        case .restarting:
            return (
                t("Restarting Sunshine to synchronize with the virtual display…", zh: "正在同步重启 Sunshine 以对齐虚拟屏…"),
                .neutral,
                .none
            )
        case .restartUnverified:
            return (
                t("Sunshine restart could not be confirmed yet. Re-check status before retrying to avoid interrupting a recovering stream.", zh: "尚未确认 Sunshine 完成重启。请先重新检查状态，避免中断正在恢复的画面。"),
                .warning,
                .recheckAndRestart
            )
        case .restartFailed(_, _, let requiresCreds):
            return (
                requiresCreds
                    ? t("Unable to restart Sunshine automatically because local admin credentials are missing or rejected. Restart manually or update credentials in Setup.", zh: "未能自动重启 Sunshine（缺少或被拒绝本机管理凭据）。请手动重启或前往向导补配凭据。")
                    : t("Automatic Sunshine restart failed. Re-check status or restart Sunshine manually.", zh: "自动同步重启 Sunshine 失败。请重新检查状态或手动重启 Sunshine。"),
                .warning,
                .recheckAndRestart
            )
        case .idle:
            break
        }
        if sync.alignment == .sunshineOlderThanDisplay {
            return (
                t("Sunshine started before the current virtual display. Streaming now may cause wrong aspect ratio or a cursor stuck at the top-left corner.", zh: "Sunshine 早于当前虚拟屏启动。现在串流可能导致画面比例异常或鼠标卡在左上角。"),
                .warning,
                .restart
            )
        }
        if let outputWarning = sync.configOutputNameWarning {
            return (outputWarning, .warning, .recheck)
        }
        return nil
    }

    private enum SyncBannerAction {
        case none
        case restart
        case recheck
        case recheckAndRestart
        case retryDisplay
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let banner = syncBanner {
                HStack(spacing: 12) {
                    SDAlertBanner(message: banner.message, tone: banner.tone)
                    switch banner.action {
                    case .restart:
                        Button(t("Restart Sunshine", zh: "立即重启")) {
                            confirmRestartSunshine = true
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                    case .recheck:
                        Button(t("Re-check", zh: "重新检查")) {
                            delegate.recheckSunshineSync()
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    case .recheckAndRestart:
                        VStack(spacing: 6) {
                            Button(t("Re-check", zh: "重新检查")) {
                                delegate.recheckSunshineSync()
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            if case .singleActive = model.sunshineSyncState.sunshineInstance {
                                Button(t("Restart", zh: "重试重启")) {
                                    confirmRestartSunshine = true
                                }
                                .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                            }
                        }
                    case .retryDisplay:
                        if model.licenseState.entitlements.virtualDisplayEnabled {
                            Button(t("Retry Display", zh: "重试建屏")) {
                                delegate.retryCreateStandbyDisplay()
                            }
                            .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                        }
                    case .none:
                        EmptyView()
                    }
                }
            } else if model.syncState.remoteDataPaused || (model.shouldCheckVideo && !model.showsVideoActivity) {
                SDAlertBanner(
                    message: !model.syncState.remoteDataPaused
                        ? t("Video status is unknown. Check Moonlight separately.", zh: "画面状态待确认，请在 Moonlight 中核对。")
                        : t(
                        "Files and clipboard are stopped. Confirm that video has disconnected in Moonlight.",
                        zh: "文件与剪贴板已停止，尚未确认画面已断开。"
                    ),
                    tone: .warning
                )
            } else if model.licenseState.trialState.isExpired {
                HStack(spacing: 12) {
                    SDAlertBanner(
                        message: t(
                            "Trial expired. Pairings are preserved — activate here or from Windows.",
                            zh: "试用已到期。配对已保留，可在这里或 Windows 上激活。"
                        ),
                        tone: .warning
                    )
                    Button(t("Activate this Mac", zh: "激活这台 Mac")) {
                        select(.license)
                    }
                    .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                }
            } else if model.controllerUpdateNeeded {
                SDAlertBanner(
                    message: t(
                        "Update the Windows controller to use this Mac’s companion service.",
                        zh: "请更新 Windows 控制伴侣以使用这台 Mac 的伴侣服务。"
                    ),
                    tone: .warning
                )
            } else if model.syncState.pairedClients.isEmpty && model.diagnostics.configAudit.recognizedDevices.isEmpty {
                HStack {
                    Text(t("Connect your first Windows, iPad, or MacBook client.", zh: "连接第一台 Windows、iPad 或 MacBook 设备。"))
                        .font(.system(size: 13))
                        .foregroundStyle(SDTheme.inkSecondary)
                    Spacer()
                    Button(t("Add device", zh: "添加设备")) { select(.pairing) }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                }
            } else {
                Text(overviewSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(SDTheme.inkSecondary)
            }

            SDSurfaceGroup {
                row(t("Remote display", zh: "远程显示"), icon: "display", result: displayResult, pill: displayPill) {
                    if !model.diagnostics.permissions.screenRecordingGranted {
                        Button(t("Fix permission…", zh: "修复权限…")) {
                            delegate.openOnboardingWindow(initialStep: .permissions)
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    } else if !model.diagnostics.sunshine.isRunning || !model.diagnostics.configAudit.hasSunDeckPrepCommand {
                        Button(t("Open setup…", zh: "打开配置向导…")) {
                            delegate.openOnboardingWindow(initialStep: .autoSetup)
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    }
                }
                SDDivider()
                row(t("Keyboard & pointer", zh: "键盘与指针"), icon: "keyboard", result: inputResult, pill: inputPill) {
                    if !model.diagnostics.permissions.accessibilityGranted {
                        Button(t("Fix permission…", zh: "修复权限…")) {
                            delegate.openOnboardingWindow(initialStep: .permissions)
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    } else if model.inputState.lastError != nil && model.licenseState.entitlements.keymapEnabled {
                        Button(t("Retry", zh: "重试")) { delegate.retryInputInterceptor() }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    }
                }
                SDDivider()
                row(t("Files & clipboard", zh: "文件与剪贴板"), icon: "folder", result: dataResult, pill: dataPill) {
                    Button(t("Manage access", zh: "管理")) { select(.pairing) }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                }
                SDDivider()
                row(t("Sleep prevention", zh: "防止休眠"), icon: "power", result: powerResult, pill: powerPill) {
                    if model.powerState.lastError != nil {
                        Button(t("Check preferences", zh: "检查偏好")) { select(.preferences) }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    }
                }
            }

            Button {
                delegate.openHostHelp(.guide)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13))
                    Text(t(
                        "Ctrl+Alt+K switches keymap · Ctrl+Alt+P pauses",
                        zh: "Ctrl+Alt+K 切换模式 · Ctrl+Alt+P 暂停"
                    ))
                    .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(SDTheme.ink)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .alert(t("Restart Sunshine now?", zh: "立即重启 Sunshine？"), isPresented: $confirmRestartSunshine) {
            Button(t("Cancel", zh: "取消"), role: .cancel) {}
            Button(t("Restart Sunshine", zh: "重启 Sunshine"), role: .destructive) {
                delegate.requestManualSunshineRestart(forceEvenIfAligned: false)
            }
        } message: {
            Text(t(
                "Restarting Sunshine will briefly interrupt any active remote stream. Confirm you can reach this Mac locally before continuing.",
                zh: "重启 Sunshine 会短暂中断当前正在进行的远程画面，请确认可以在本机操作这台 Mac 后再继续。"
            ))
        }
    }

    private var overviewSubtitle: String {
        if let viewer = model.syncState.viewingClientId {
            let name = model.activityDeviceName(viewer)
            return t("Adapting the remote desktop for \(name).", zh: "正在为 \(name) 适配远程桌面。")
        }
        return t("Automatically adapts display scaling when a device connects.", zh: "下次连接时会自动适配设备屏幕。")
    }

    private func row<Action: View>(
        _ title: String,
        icon: String,
        result: String,
        pill: (String, SDStatusPillTone)? = nil,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            SDIconBadge(systemImage: icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                Text(result)
                    .font(.system(size: 12.5))
                    .foregroundStyle(SDTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
            if let pill {
                SDStatusPill(text: pill.0, tone: pill.1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var displayResult: String {
        if !model.diagnostics.permissions.screenRecordingGranted {
            return t("Needs Screen Recording permission", zh: "需要屏幕录制权限")
        }
        let sync = model.sunshineSyncState
        if !sync.isDisabledForTesting {
            if case .createFailed = sync.displayStatus {
                return t("Virtual display creation failed", zh: "虚拟屏创建失败")
            }
            if case .ambiguous = sync.sunshineInstance {
                return t("Multiple Sunshine instances detected", zh: "检测到多个 Sunshine 实例")
            }
            if case .unknown(let code) = sync.sunshineInstance, code != "not_checked" {
                return t("Sunshine state could not be verified", zh: "无法确认 Sunshine 状态")
            }
            switch sync.operationState {
            case .restarting:
                return t("Restarting Sunshine to align virtual display…", zh: "正在同步重启 Sunshine…")
            case .restartUnverified:
                return t("Sunshine restart pending confirmation", zh: "Sunshine 重启待确认")
            case .restartFailed:
                return t("Sunshine sync restart failed", zh: "Sunshine 同步重启失败")
            case .idle:
                break
            }
            if sync.alignment == .sunshineOlderThanDisplay {
                return t("Restart Sunshine to enable the current virtual display", zh: "需重启 Sunshine 以启用当前虚拟屏")
            }
            if sync.alignment == .sunshineNotRunning {
                return t("Sunshine is not running", zh: "Sunshine 未运行")
            }
        }
        if model.hasSessionDisplay {
            return VirtualDisplayStatusFormatter.settingsDisplaySummary(for: model.displayState, language: lang)
        }
        if !model.licenseState.entitlements.virtualDisplayEnabled {
            return t("New virtual displays paused", zh: "已暂停新建虚拟显示")
        }
        if !model.diagnostics.sunshine.isRunning || !model.diagnostics.configAudit.hasSunDeckPrepCommand {
            return t("Needs Sunshine display setup", zh: "需要配置 Sunshine 画面")
        }
        return t("Matches the client display automatically", zh: "自动匹配屏幕")
    }

    private var displayPill: (String, SDStatusPillTone)? {
        if !model.diagnostics.permissions.screenRecordingGranted {
            return nil
        }
        let sync = model.sunshineSyncState
        if !sync.isDisabledForTesting {
            if case .createFailed = sync.displayStatus {
                return (t("Failed", zh: "创建失败"), .warning)
            }
            if case .ambiguous = sync.sunshineInstance {
                return (t("Conflict", zh: "有冲突"), .warning)
            }
            if case .unknown(let code) = sync.sunshineInstance, code != "not_checked" {
                return (t("Unknown", zh: "状态未知"), .warning)
            }
            switch sync.operationState {
            case .restarting:
                return (t("Syncing", zh: "同步中"), .warning)
            case .restartUnverified:
                return (t("Verify", zh: "待确认"), .warning)
            case .restartFailed:
                return (t("Failed", zh: "重启失败"), .warning)
            case .idle:
                break
            }
            if sync.alignment == .sunshineOlderThanDisplay {
                return (t("Restart Needed", zh: "需重启"), .warning)
            }
            if sync.alignment == .sunshineNotRunning {
                return (t("Stopped", zh: "未启动"), .warning)
            }
        }
        if !model.diagnostics.sunshine.isRunning
            || !model.diagnostics.configAudit.hasSunDeckPrepCommand {
            return nil
        }
        if model.shouldCheckVideo && !model.showsVideoActivity {
            return (t("Verify", zh: "待确认"), .warning)
        }
        if !model.licenseState.entitlements.virtualDisplayEnabled {
            return (t("Paused", zh: "已暂停"), .warning)
        }
        if model.hasSessionDisplay {
            return (t("In use", zh: "使用中"), .good)
        }
        return (t("Standby", zh: "待命"), .good)
    }

    private var inputResult: String {
        let input = model.inputState
        if !model.licenseState.entitlements.keymapEnabled || input.isPaused {
            return t("Direct passthrough", zh: "按键保持原样")
        }
        if !model.diagnostics.permissions.accessibilityGranted {
            return t("Needs Accessibility permission", zh: "需要辅助功能权限")
        }
        if !input.tapRunning {
            return t("Keymap engine inactive", zh: "键位引擎未运行")
        }
        let suffix = input.terminalBypassEnabled ? t(" · Ctrl kept in terminals", zh: " · 终端保留 Ctrl") : ""
        return input.activeMode.hostLabel(language: lang) + suffix
    }

    private var inputPill: (String, SDStatusPillTone)? {
        if !model.diagnostics.permissions.accessibilityGranted
            || (model.inputState.lastError != nil && model.licenseState.entitlements.keymapEnabled) {
            return nil
        }
        if !model.licenseState.entitlements.keymapEnabled || model.inputState.isPaused {
            return (t("Paused", zh: "已暂停"), .warning)
        }
        if !model.inputState.tapRunning { return (t("Inactive", zh: "未运行"), .warning) }
        return (t("Ready", zh: "就绪"), .good)
    }

    private var dataResult: String {
        if model.syncState.remoteDataPaused {
            return t("Remote data stopped", zh: "远程数据已停止")
        }
        if !model.syncState.isListening {
            return t("Companion service offline", zh: "伴侣服务未上线")
        }
        if model.licenseState.trialState.isExpired {
            return t("New file and clipboard access paused", zh: "已暂停新的文件和剪贴板访问")
        }
        let folderName = delegate.sharedFolderStatus()?.name
        let folderText = folderName.map { t("Shared: \($0)", zh: "共享：\($0)") } ?? t("No folder shared", zh: "未共享目录")
        let clipText = model.syncState.clipboardSyncEnabled ? (model.syncState.clipboardClientId == nil ? t("Clipboard on standby", zh: "剪贴板待命") : t("Clipboard enabled for controller", zh: "已允许当前控制端同步剪贴板")) : t("Clipboard paused", zh: "剪贴板暂停")
        return "\(folderText) · \(clipText)"
    }

    private var dataPill: (String, SDStatusPillTone)? {
        if model.licenseState.trialState.isExpired || model.syncState.remoteDataPaused {
            return (t("Paused", zh: "已暂停"), .warning)
        }
        return nil
    }

    private var powerResult: String {
        let power = model.powerState
        if power.lastError != nil { return t("Sleep prevention needs attention", zh: "防止休眠发生异常") }
        if power.sessionAssertionActive { return t("Keeping this Mac awake for the session", zh: "串流期间保持唤醒") }
        if power.idleKeepAwakeEnabled { return t("Keeping this Mac awake when idle", zh: "空闲时保持唤醒") }
        return t("Follows macOS sleep settings", zh: "遵循系统设置")
    }

    private var powerPill: (String, SDStatusPillTone)? {
        if model.powerState.lastError != nil { return nil }
        if model.powerState.sessionAssertionActive || model.powerState.idleKeepAwakeEnabled {
            return (t("On", zh: "开启"), .good)
        }
        return (t("Standby", zh: "待命"), .good)
    }
}
