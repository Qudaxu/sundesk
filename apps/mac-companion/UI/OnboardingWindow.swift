import AppKit
import Combine
import SunDeckCore
import SwiftUI

public enum OnboardingStep: Int, CaseIterable, Identifiable {
    case intent = 0
    case autoSetup = 1
    case permissions = 2
    case pairing = 3

    public var id: Int { rawValue }

    func title(language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .intent: return SunDeckL10n.t("Usage", zh: "使用场景", language: language)
        case .autoSetup: return SunDeckL10n.t("Auto Setup", zh: "自动准备", language: language)
        case .permissions: return SunDeckL10n.t("Permissions", zh: "系统权限", language: language)
        case .pairing: return SunDeckL10n.t("Connect", zh: "连接设备", language: language)
        }
    }
}

private enum FirstPictureStep: String {
    case pair
    case test
    case confirmed
}

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let selectedStepModel = OnboardingStepState()
    private static let resumeStepKey = "SunDeckOnboardingResumeStep"

    static func savedStep() -> OnboardingStep {
        OnboardingStep(rawValue: UserDefaults.standard.integer(forKey: resumeStepKey)) ?? .intent
    }

    static func saveStep(_ step: OnboardingStep) {
        UserDefaults.standard.set(step.rawValue, forKey: resumeStepKey)
    }

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate, initialStep: OnboardingStep = .intent) {
        selectedStepModel.step = initialStep
        selectedStepModel.sessionNonce &+= 1
        selectedStepModel.isWindowVisible = true
        delegate.refreshDiagnostics()
        delegate.refreshSyncState()

        let lang = model.languagePreference.resolve()
        let title = SunDeckL10n.t("Welcome to SunDeck", zh: "欢迎使用 SunDeck", language: lang)

        if let existing = window {
            existing.title = title
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OnboardingWindowView(
            model: model,
            delegate: delegate,
            stepState: selectedStepModel,
            onCloseWindow: { [weak self] in
                self?.selectedStepModel.isWindowVisible = false
                self?.window?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = title
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 540, height: 590))
        win.center()
        win.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.selectedStepModel.isWindowVisible = false
            }
        }
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func updateTitle(language: SunDeckResolvedLanguage) {
        window?.title = SunDeckL10n.t("Welcome to SunDeck", zh: "欢迎使用 SunDeck", language: language)
    }

    func close() {
        window?.close()
        window = nil
    }
}

@MainActor
private final class OnboardingStepState: ObservableObject {
    @Published var step: OnboardingStep = .intent
    @Published var sessionNonce: Int = 0
    @Published var isWindowVisible: Bool = false
}

private enum AutoSetupPhase: Equatable {
    case idle
    case installingSunshine
    case waitingSunshineBrowserInstall(URL)
    case installingTailscale
    case waitingTailscaleLogin
    case configuringHost
    case needsExistingCredentials
    case needsManualRestart
    case ready
    case failed(String)
}

@MainActor
private struct OnboardingWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    @ObservedObject var stepState: OnboardingStepState
    let onCloseWindow: () -> Void

    @State private var qualityPreset: MacQualityPreset = SunDeckMacPreferences.qualityPreset()
    @State private var remoteIntent: Bool = SunDeckMacPreferences.remoteAccessIntent()
    @State private var autoSetupPhase: AutoSetupPhase = .idle
    @State private var autoSetupStatusText: String = ""
    @State private var autoSetupProgress: Double = 0.08
    @State private var tailscaleStatus: MacTailscaleStatus?
    @State private var existingUser: String = ""
    @State private var existingPass: String = ""
    @State private var setupStartedOnce = false
    @State private var showAdvancedRollback = false
    @State private var confirmRollback = false
    @AppStorage("SunDeckOnboardingPreparedPreset") private var preparedPreset = ""
    @State private var rollbackFeedback: String?
    @State private var scheduledPermissionAdvance = false
    @AppStorage("SunDeckOnboardingDevice") private var connectionDevice: ConnectionDevice = .windows
    @AppStorage("SunDeckOnboardingPictureStep") private var pictureStep: FirstPictureStep = .pair
    @AppStorage("SunDeckOnboardingOffNetworkVerified") private var offNetworkVerified = false
    @State private var pictureTestFailed = false
    @State private var companionPairingBaseline: Set<String> = []
    @State private var confirmRelaunchForPermissions = false
    @AppStorage("SunDeckOnboardingUsesScreenSharing") private var useAppleScreenSharing = false

    private let pollTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    private var autoSetupBusy: Bool {
        switch autoSetupPhase {
        case .installingSunshine, .installingTailscale, .configuringHost:
            return true
        default:
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            stepContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footerBar
        }
        .frame(width: 540, height: 590)
        .background(SDTheme.canvas)
        .onAppear {
            if autoSetupStatusText.isEmpty {
                autoSetupStatusText = t("Preparing to check your Mac streaming environment…", zh: "准备检查本机远程环境…")
            }
            delegate.refreshSyncState()
            companionPairingBaseline = Set(model.syncState.pairedClients.map(\.id))
            if stepState.step == .autoSetup && !setupStartedOnce {
                continuePreparation()
            } else if stepState.step == .pairing {
                ensurePairingStepReady()
            }
        }
        .onChange(of: stepState.sessionNonce) { _ in
            delegate.refreshSyncState()
            qualityPreset = SunDeckMacPreferences.qualityPreset()
            remoteIntent = SunDeckMacPreferences.remoteAccessIntent()
            setupStartedOnce = false
            autoSetupPhase = .idle
            autoSetupStatusText = t("Preparing to check your Mac streaming environment…", zh: "准备检查本机远程环境…")
            tailscaleStatus = nil
            rollbackFeedback = nil
            scheduledPermissionAdvance = false
            companionPairingBaseline = Set(model.syncState.pairedClients.map(\.id))
            if stepState.step == .autoSetup {
                continuePreparation()
            } else if stepState.step == .pairing {
                ensurePairingStepReady()
            }
        }
        .onChange(of: stepState.step) { newStep in
            guard stepState.isWindowVisible else { return }
            OnboardingWindowController.saveStep(newStep)
            scheduledPermissionAdvance = false
            if newStep == .autoSetup && !setupStartedOnce {
                continuePreparation()
            } else if newStep == .pairing {
                ensurePairingStepReady()
            }
        }
        .onReceive(pollTimer) { _ in
            guard stepState.isWindowVisible else { return }
            delegate.refreshDiagnostics()
            delegate.refreshSyncState()
            handlePollingTick()
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("Set Up This Mac", zh: "配置这台 Mac"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                Spacer()
                Text(t(
                    "Step \(stepState.step.rawValue + 1) of \(OnboardingStep.allCases.count)",
                    zh: "\(stepState.step.rawValue + 1) / \(OnboardingStep.allCases.count)"
                ))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(SDTheme.inkMuted)
                .monospacedDigit()
            }

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { item in
                    let isCurrent = item == stepState.step
                    let isPassed = item.rawValue < stepState.step.rawValue
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(isCurrent || isPassed ? SDTheme.primary : SDTheme.borderSubtle)
                        .frame(height: 4)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .background(SDTheme.subtle)
    }

    @ViewBuilder
    private var stepContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch stepState.step {
                case .intent:
                    intentStepView
                case .autoSetup:
                    autoSetupStepView
                case .permissions:
                    permissionsStepView
                case .pairing:
                    pairingStepView
                }
            }
            .padding(24)
        }
    }

    // MARK: - Step 1: Usage Scenario & Network Intent

    private var intentStepView: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("How do you plan to stream from this Mac?", zh: "你主要怎么使用远程桌面？"))
                    .font(.headline)
                Text(t("Choose the display preset and how this Mac should be reachable.", zh: "选择画面预设以及连接这台 Mac 的方式。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let start = model.licenseState.trialState.firstLaunchAt, !model.licenseState.trialState.isExpired {
                let end = start.addingTimeInterval(Double(TrialState.trialDurationDays) * TrialState.secondsPerDay).formatted()
                Text(t("7-day trial on this Mac ends \(end). Windows is free.", zh: "本机 7 天试用至 \(end)，Windows 控制伴侣免费。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Display Quality Preset", zh: "画面偏好"))
                    .font(.subheadline.weight(.medium))
                choiceRow(
                    title: t("Work & Code (Razor-Sharp Text)", zh: "办公 / 写代码（文字超清晰）"),
                    subtitle: t("Prioritize crisp code, documents, and Retina HiDPI scaling", zh: "优先保证代码与文档边缘锐利，适合日常办公"),
                    selected: qualityPreset == .office
                ) {
                    qualityPreset = .office
                    SunDeckMacPreferences.setQualityPreset(.office)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                }
                choiceRow(
                    title: t("Media & Low Bandwidth (Smoother)", zh: "影音 / 省流量（更流畅）"),
                    subtitle: t("Lower bandwidth usage for smoother remote or cellular connections", zh: "降低带宽占用，弱网或移动网络下更顺滑"),
                    selected: qualityPreset == .smooth
                ) {
                    qualityPreset = .smooth
                    SunDeckMacPreferences.setQualityPreset(.smooth)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Connection Scope", zh: "使用范围"))
                    .font(.subheadline.weight(.medium))
                choiceRow(
                    title: t("Home / Same Wi-Fi Only", zh: "只在家里 / 同一 Wi-Fi"),
                    subtitle: t("Direct LAN streaming with lowest latency — no extra tunnel needed", zh: "局域网直连，最低延迟，无需额外安装跨网工具"),
                    selected: !remoteIntent
                ) {
                    remoteIntent = false
                    SunDeckMacPreferences.setRemoteAccessIntent(false)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                    tailscaleStatus = nil
                }
                choiceRow(
                    title: t("Home + Away / Office Remote Access", zh: "在公司 / 外出远程连"),
                    subtitle: t("Set up a private network and verify access from another network", zh: "设置私有网络，再从另一网络验证连接"),
                    selected: remoteIntent
                ) {
                    remoteIntent = true
                    SunDeckMacPreferences.setRemoteAccessIntent(true)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                    tailscaleStatus = nil
                }
            }
        }
    }

    // MARK: - Step 2: Automatic Dependency & Silent Optimization

    private var autoSetupStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Optimizing your Mac for Moonlight streaming…", zh: "正在自动优化 Mac 远程画面…"))
                    .font(.headline)
                Text(t("Checking official Sunshine components, backing up your config, and wiring dynamic HiDPI virtual displays.", zh: "自动装配官方画面组件并备份原设置，稍等片刻即可完成。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: autoSetupProgress, total: 1.0)
                    .progressViewStyle(.linear)
                HStack(spacing: 8) {
                    if case .ready = autoSetupPhase {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if case .failed = autoSetupPhase {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else if autoSetupBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(autoSetupStatusText)
                        .font(.subheadline)
                }
            }
            .padding(14)
            .background(SDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                    .stroke(SDTheme.borderSubtle, lineWidth: 1)
            )

            autoSetupChecklist

            switch autoSetupPhase {
            case .waitingSunshineBrowserInstall(let url):
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Automatic download did not complete. Please download and install official Sunshine from your browser — this wizard will continue automatically once installed.", zh: "自动下载未完成，请在浏览器下载官方原版安装程序。安装完成后此处会自动亮绿灯继续。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(t("Open Official Download Page", zh: "在浏览器打开官方下载页")) {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                        Button(t("Re-check", zh: "重新检测")) {
                            if model.diagnostics.sunshine.installed {
                                continueAfterSunshineReady()
                            }
                        }
                    }
                }

            case .waitingTailscaleLogin:
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Sign in to Tailscale to enable encrypted remote access. Setup will resume automatically.", zh: "请在打开的 Tailscale 中完成登录，登录后将自动继续。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(t("Open Tailscale", zh: "打开 Tailscale")) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Tailscale.app"))
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                        Button(t("Download Official Tailscale", zh: "下载官方 Tailscale")) {
                            NSWorkspace.shared.open(DependencyInstaller.tailscaleMacDownloadWeb)
                        }
                    }
                }

            case .needsExistingCredentials:
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Existing Sunshine credentials were detected on this Mac. Enter them once so SunDeck can apply settings and approve Moonlight PINs without opening Sunshine WebUI (stored encrypted in your macOS Keychain):", zh: "检测到这台 Mac 之前已单独配置过画面服务密码。请输入一次以便 SunDeck 自动完成后续配置与无感配对（密码仅加密保存在本机钥匙串）："))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(t("Username", zh: "用户名"), text: $existingUser)
                        .textFieldStyle(.roundedBorder)
                    SecureField(t("Password", zh: "密码"), text: $existingPass)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button(t("Save & Continue", zh: "保存并继续")) {
                            Task { await saveExistingCredsAndContinue() }
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                        .disabled(existingUser.isEmpty || existingPass.isEmpty)
                        Button(t("Skip for Now", zh: "暂时跳过")) {
                            Task { @MainActor in
                                await delegate.sunshineCoordinator?.recheckNow(allowAutoRestart: false)
                                finishAutoSetup(t(
                                    "Display preset saved. You can enter Sunshine credentials later.",
                                    zh: "本机画面配置已写入，远程服务凭据可稍后补充。"
                                ), requireAlignedTiming: false)
                            }
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                    }
                }
                .padding(14)
                .background(SDTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                        .stroke(SDTheme.borderSubtle, lineWidth: 1)
                )

            case .needsManualRestart:
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Settings have been written and backed up safely. Restart Sunshine below so they take effect immediately.", zh: "画面参数已自动写入并安全备份。请点击下方按钮重新启动远程画面服务以立即生效。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(t("Restart Sunshine", zh: "重新启动远程画面服务")) {
                            Task { await retryRestartSunshine() }
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                        Button(t("Already Restarted", zh: "已重启，继续下一步")) {
                            Task { @MainActor in
                                await delegate.sunshineCoordinator?.recheckNow(allowAutoRestart: false)
                                let snap = delegate.sunshineCoordinator?.currentSnapshot()
                                finishAutoSetup(
                                    t("Sunshine configuration checked.", zh: "已重新检查远程画面配置与启动顺序。"),
                                    requireAlignedTiming: true,
                                    verifiedSyncSnapshot: snap
                                )
                            }
                        }
                        Button(t("Re-enter Credentials", zh: "重新输入凭据")) {
                            presentExistingCredentialEntry(t("Please re-enter your Sunshine admin credentials.", zh: "请重新输入 Sunshine 管理凭据。"))
                        }
                    }
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button(t("Retry Auto Setup", zh: "重试自动准备")) {
                        startAutoSetupPipeline()
                    }
                    .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                }

            case .idle:
                Button(t("Run Auto Setup Again", zh: "重新自动准备")) {
                    startAutoSetupPipeline()
                }
                .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))

            default:
                EmptyView()
            }

            DisclosureGroup(t("Advanced & Diagnostics (Config Backup / Restore)", zh: "高级与诊断（配置备份与还原）"), isExpanded: $showAdvancedRollback) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Your original Sunshine configuration is backed up automatically before any change and can be restored anytime.", zh: "修改前已自动保留原始配置备份，随时可一键还原。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(t("Restore configuration…", zh: "恢复配置…")) { confirmRollback = true }
                        .disabled(autoSetupBusy || !model.diagnostics.configAudit.backupExists)
                        .alert(t("Restore the Sunshine backup?", zh: "恢复 Sunshine 备份？"), isPresented: $confirmRollback) {
                            Button(t("Cancel", zh: "取消"), role: .cancel) {}
                            Button(t("Restore", zh: "恢复"), role: .destructive) { restoreSetupBackup() }
                        } message: {
                            Text(t(
                                "Changes made after the backup will be replaced. Check that you can reach this Mac locally.",
                                zh: "备份之后的更改将被覆盖。请确认可以在本机操作这台 Mac。"
                            ))
                        }
                    if let rollbackFeedback {
                        Text(rollbackFeedback)
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.inkMuted)
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var autoSetupChecklist: some View {
        let sunInstalled = model.diagnostics.sunshine.installed
        let presetDone = model.diagnostics.configAudit.isOfficePresetComplete
        return VStack(alignment: .leading, spacing: 8) {
            statusLine(label: t("Official Sunshine Host", zh: "远程画面基础组件"), ready: sunInstalled)
            if remoteIntent {
                statusLine(label: t("Encrypted Remote Tunnel (Tailscale)", zh: "外出跨网加密通道（Tailscale）"), ready: tailscaleStatus?.isReady ?? false)
            }
            statusLine(label: t("HiDPI Virtual Display & Low-Latency Preset", zh: "超清低延迟画面与分辨率联动"), ready: presetDone)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
    }

    // MARK: - Step 3: System Permissions (1.5s Silent Polling)

    private var permissionsStepView: some View {
        let perms = model.diagnostics.permissions
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Enable Two macOS Permissions", zh: "开启两项 macOS 系统权限"))
                    .font(.headline)
                Text(t("Accessibility takes effect immediately (keymapping & headless cursor guard). After granting Screen Recording, click \"Relaunch SunDeck\" below to activate.", zh: "辅助功能权限勾选后立即生效（自动启用改键与鼠标防隐藏）；屏幕录制权限在系统设置勾选后，需点击下方“重启 SunDeck 刷新权限”生效。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            permissionCard(
                title: t("Screen Recording", zh: "画面共享权限"),
                subtitle: t("Allows virtual display streaming (System Settings → Privacy & Security → Screen Recording)", zh: "允许远程显示 Mac 画面（系统设置 → 屏幕录制 / 录屏与系统录音）"),
                granted: perms.screenRecordingGranted,
                buttonTitle: t("Open Settings", zh: "前往开启")
            ) {
                delegate.openScreenRecordingSettings()
            }

            permissionCard(
                title: t("Accessibility", zh: "键盘顺手权限"),
                subtitle: t("Enables Windows Shortcuts (Ctrl ↔ ⌘) and headless cursor visibility guard", zh: "启用 Windows 办公快捷键 (Ctrl ↔ ⌘) 与远程鼠标防隐藏保护（系统设置 → 辅助功能）"),
                granted: perms.accessibilityGranted,
                buttonTitle: t("Open Settings", zh: "前往开启")
            ) {
                delegate.openAccessibilitySettings()
            }

            if perms.accessibilityGranted && model.inputState.tapRunning && !perms.screenRecordingGranted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(t("Keymap engine and cursor visibility guard are active.", zh: "键盘改键与鼠标防隐藏保护已实时生效。"))
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if !perms.allGranted {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Already enabled but still showing not granted?", zh: "已开启但仍显示未授权？"))
                        .font(.caption.weight(.medium))
                    Text(t("Screen Recording requires a quick relaunch. If a toggle is already on but stays orange, macOS may have cached an older signature — reset the entry below and re-enable it.", zh: "屏幕录制需点击重启生效；若「录屏与系统录音」或「辅助功能」开关已开却未亮绿灯，通常是系统缓存了旧版签名，请先点下方对应清理按钮后重开开关。"))
                        .font(.system(size: 12))
                        .foregroundStyle(SDTheme.inkSecondary)
                    HStack(spacing: 8) {
                        if !perms.screenRecordingGranted {
                            Button(t("Reset Screen Recording Entry", zh: "清理录屏旧记录")) {
                                delegate.resetAndOpenScreenRecordingSettings()
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                        }
                        if !perms.accessibilityGranted {
                            Button(t("Reset Accessibility Entry", zh: "清理辅助功能旧记录")) {
                                delegate.resetAndOpenAccessibilitySettings()
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                        }
                        Button(t("Relaunch SunDeck", zh: "重启 SunDeck 刷新权限")) {
                            confirmRelaunchForPermissions = true
                        }
                        .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                        .alert(t("Relaunch SunDeck now?", zh: "立即重启 SunDeck？"), isPresented: $confirmRelaunchForPermissions) {
                            Button(t("Cancel", zh: "取消"), role: .cancel) {}
                            Button(t("Relaunch", zh: "重启 SunDeck")) {
                                delegate.relaunchApplication()
                            }
                        } message: {
                            Text(t(
                                "Relaunching SunDeck recreates its virtual display. If Sunshine is already running, you may need to restart Sunshine afterward to keep display scaling and mouse input aligned.",
                                zh: "重启 SunDeck 会重建虚拟屏。若 Sunshine 正在运行，重启后可能需要同步重启 Sunshine 以确保画面比例与鼠标正常。"
                            ))
                        }
                        Spacer()
                    }
                }
                .padding(14)
                .background(SDTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                        .stroke(SDTheme.borderSubtle, lineWidth: 1)
                )
            }

            if perms.allGranted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(t("All permissions granted! Moving to the final step…", zh: "权限已全部就绪，正在进入最后一步…"))
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
        }
    }

    // MARK: - Step 4: Connect your device

    private var pairingStepView: some View {
        VStack(alignment: .center, spacing: 14) {
            if pictureStep == .pair {
                SDIconBadge(systemImage: "ipad.and.iphone", size: 64)
                    .padding(.top, 4)

                VStack(spacing: 4) {
                    Text(t("Which device are you connecting from?", zh: "从哪里连接这台 Mac？"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(SDTheme.ink)
                    Text(t(
                        "Choose the device in front of you and follow its pairing step.",
                        zh: "选择手边的设备，使用对应的配对方式。"
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(SDTheme.inkSecondary)
                }
                .multilineTextAlignment(.center)

                ConnectionDevicePicker(device: $connectionDevice, language: lang)
                    .onChange(of: connectionDevice) { _ in
                        pictureStep = .pair
                        pictureTestFailed = false
                        offNetworkVerified = false
                        useAppleScreenSharing = false
                        ensurePairingStepReady()
                    }

                if connectionDevice == .windows {
                    WindowsPairingCodeView(model: model, delegate: delegate, centered: true)
                    if !model.syncState.pairedClients.isEmpty {
                        Button(t("This Windows controller is already paired", zh: "这台 Windows 控制伴侣已配对")) {
                            pictureStep = .test
                        }
                        .buttonStyle(SDToneButtonStyle(role: .primary, fullWidth: true))
                    }
                } else {
                    SunshinePinApprovalCard(model: model, delegate: delegate, compact: true, focusesPIN: true) {
                        pictureStep = .test
                    }
                    Button(t("This Moonlight device is already paired", zh: "这台 Moonlight 设备已配对")) {
                        pictureStep = .test
                    }
                    .buttonStyle(SDToneButtonStyle(role: .secondary, fullWidth: true))
                }

                if connectionDevice == .macBook {
                    Button(t("Use Apple Screen Sharing on the same network", zh: "在同一网络使用 Apple 屏幕共享")) {
                        useAppleScreenSharing = true
                        pictureStep = .test
                    }
                    .buttonStyle(SDToneButtonStyle(role: .ghost, compact: true))
                }

                Text(t(
                    "Test on your local network first. Test on a phone hotspot before relying on access away from home.",
                    zh: "请先在局域网内测试画面。外出前，建议用手机热点试连一次。"
                ))
                .font(.system(size: 12))
                .foregroundStyle(SDTheme.inkMuted)
                .multilineTextAlignment(.center)
            } else if pictureStep == .test {
                firstPictureTest
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Label(t("Picture checked by you", zh: "你已确认画面"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SDTheme.successInk)
                    if !useAppleScreenSharing {
                        Toggle(t(
                            "I also checked the picture on another network",
                            zh: "我已在另一网络验证画面"
                        ), isOn: $offNetworkVerified)
                        .font(.system(size: 13))
                        Text(t(
                            "Try connecting through a phone hotspot before relying on this Mac away from home.",
                            zh: "外出使用前，请先用手机热点试连一次。"
                        ))
                        .font(.system(size: 12.5))
                        .foregroundStyle(SDTheme.inkSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if connectionDevice != .windows {
                SDSurfaceGroup {
                    DisclosureGroup(t("Direct connection guide", zh: "直连指南")) {
                        DirectConnectionGuide(language: lang, device: connectionDevice)
                            .padding(.top, 8)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SDTheme.ink)
                    .padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var firstPictureTest: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Check your first picture", zh: "验证首个画面")).font(.headline)
            if useAppleScreenSharing {
                Text(t(
                    "Open Screen Sharing on your MacBook, connect to this Mac, and check that you can read and interact with the desktop.",
                    zh: "在 MacBook 上打开「屏幕共享」并连接这台 Mac，确认桌面可读且可以操作。"
                ))
            } else {
                Text(connectionDevice == .windows
                     ? t("Open this Mac from your Windows controller. If Moonlight asks for four digits, approve them below.", zh: "在 Windows 控制伴侣中打开这台 Mac。若 Moonlight 显示四位码，请在下方审批。")
                     : t("Open this Mac in Moonlight and start Desktop. Check that text is readable and the desktop responds.", zh: "在 Moonlight 中打开这台 Mac 并启动 Desktop，确认文字清晰、桌面可以操作。"))
                if connectionDevice == .windows {
                    DisclosureGroup(t("Approve Moonlight’s four-digit code", zh: "审批 Moonlight 四位码")) {
                        SunshinePinApprovalCard(model: model, delegate: delegate, compact: true, focusesPIN: true)
                            .padding(.top, 7)
                    }
                }
            }

            if pictureTestFailed {
                Text(t(
                    "Check that the client can reach this Mac and that Sunshine is running for Moonlight. Fix any missing Screen Recording permissions and retry this picture check.",
                    zh: "检查客户端能否访问这台 Mac。使用 Moonlight 时确认 Sunshine 正在运行，修复缺少的屏幕录制权限后重试画面。"
                ))
                .foregroundStyle(.secondary)
                Button(t("Check permissions", zh: "检查权限")) { stepState.step = .permissions }
            }

            ViewThatFits(in: .horizontal) {
                HStack { pictureTestButtons }
                VStack(alignment: .leading) { pictureTestButtons }
            }
        }
    }

    @ViewBuilder
    private var pictureTestButtons: some View {
        Button(t("Picture is clear and responsive", zh: "画面清晰且可以操作")) {
            pictureStep = .confirmed
        }
        .buttonStyle(SDToneButtonStyle(role: .primary))
        Button(t("Troubleshoot picture", zh: "排查画面问题")) {
            delegate.refreshDiagnostics()
            pictureTestFailed = true
        }
        .buttonStyle(SDToneButtonStyle(role: .secondary))
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if stepState.step != .intent {
                Button(t("Back", zh: "上一步")) {
                    if stepState.step == .pairing && pictureStep != .pair {
                        companionPairingBaseline = Set(model.syncState.pairedClients.map(\.id))
                        pictureStep = .pair
                        pictureTestFailed = false
                        useAppleScreenSharing = false
                        ensurePairingStepReady()
                    } else if let prev = OnboardingStep(rawValue: stepState.step.rawValue - 1) {
                        stepState.step = prev
                    }
                }
                .buttonStyle(SDToneButtonStyle(role: .ghost))
            }

            if stepState.step == .permissions || stepState.step == .pairing {
                Button(t("Continue later", zh: "稍后继续")) {
                    OnboardingWindowController.saveStep(stepState.step)
                    onCloseWindow()
                }
                .buttonStyle(SDToneButtonStyle(role: .ghost))
            } else if stepState.step != .pairing {
                Button(t("Skip Setup", zh: "跳过向导")) {
                    delegate.skipOnboarding()
                    onCloseWindow()
                }
                .buttonStyle(SDToneButtonStyle(role: .ghost))
            }

            Spacer()

            if stepState.step == .pairing {
                Button(t("Done", zh: "完成")) {
                    delegate.markOnboardingCompleted()
                    onCloseWindow()
                }
                .buttonStyle(SDToneButtonStyle(role: .primary))
                .disabled(pictureStep != .confirmed)
            } else {
                Button(t("Next", zh: "下一步")) {
                    if let next = OnboardingStep(rawValue: stepState.step.rawValue + 1) {
                        stepState.step = next
                    }
                }
                .buttonStyle(SDToneButtonStyle(role: .primary))
                .disabled(stepState.step == .autoSetup &&
                    (autoSetupPhase != .ready || !model.diagnostics.configAudit.isOfficePresetComplete))
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(SDTheme.subtle)
    }

    // MARK: - Automation Pipeline & Polling

    private var preparationSelection: String {
        "\(qualityPreset.rawValue):\(remoteIntent)"
    }

    private func continuePreparation() {
        guard preparedPreset == preparationSelection,
              model.diagnostics.configAudit.isOfficePresetComplete,
              model.diagnostics.sunshine.isRunning,
              model.sunshineSyncState.alignment != .sunshineOlderThanDisplay else {
            startAutoSetupPipeline()
            return
        }

        setupStartedOnce = true
        if remoteIntent {
            autoSetupPhase = .installingTailscale
            Task { @MainActor in
                let status = await delegate.dependencyInstaller.detectTailscaleStatus()
                tailscaleStatus = status
                if status.isReady {
                    await delegate.sunshineCoordinator?.recheckNow(allowAutoRestart: false)
                    let snap = delegate.sunshineCoordinator?.currentSnapshot()
                    finishAutoSetup(t("Mac preparation is complete.", zh: "本机准备已完成。"), requireAlignedTiming: true, verifiedSyncSnapshot: snap)
                } else {
                    autoSetupPhase = .idle
                    startAutoSetupPipeline()
                }
            }
        } else {
            Task { @MainActor in
                await delegate.sunshineCoordinator?.recheckNow(allowAutoRestart: false)
                let snap = delegate.sunshineCoordinator?.currentSnapshot()
                finishAutoSetup(t("Mac preparation is complete.", zh: "本机准备已完成。"), requireAlignedTiming: true, verifiedSyncSnapshot: snap)
            }
        }
    }

    private func restoreSetupBackup() {
        do {
            try delegate.restoreSunshineBackup()
            preparedPreset = ""
            autoSetupPhase = .idle
            autoSetupProgress = 0
            autoSetupStatusText = t("Configuration restored. Run setup again to reapply the preset.", zh: "已恢复原配置。如需重新应用预设，可再次运行配置向导。")
            rollbackFeedback = t("Configuration restored.", zh: "已恢复配置。")
        } catch {
            rollbackFeedback = t("Restore failed. Check the log preview in Engine Hub.", zh: "恢复失败，请在引擎中枢查看日志预览。")
        }
    }

    private func startAutoSetupPipeline() {
        guard !autoSetupBusy else { return }
        setupStartedOnce = true
        rollbackFeedback = nil
        autoSetupPhase = .installingSunshine
        Task { @MainActor in
            autoSetupProgress = 0.2
            autoSetupStatusText = t("Checking official Sunshine components…", zh: "正在检测并准备远程画面组件…")

            if !model.diagnostics.sunshine.installed {
                let outcome = await delegate.dependencyInstaller.installSunshine(
                    isAlreadyInstalled: false
                ) { msg in
                    Task { @MainActor in
                        autoSetupStatusText = msg
                    }
                }
                switch outcome {
                case .alreadyInstalled, .brewInstalled:
                    break
                case .installerLaunched:
                    autoSetupPhase = .waitingSunshineBrowserInstall(DependencyInstaller.sunshineReleasesWeb)
                    autoSetupStatusText = t("Official installer opened. Complete the installation wizard to continue…", zh: "已打开官方安装程序，请在弹出的安装向导中完成安装…")
                    return
                case .fallbackToBrowser(let url, let reason):
                    autoSetupPhase = .waitingSunshineBrowserInstall(url)
                    autoSetupStatusText = reason
                    return
                }
            }
            await continueAfterSunshineReadyAsync()
        }
    }

    private func continueAfterSunshineReady() {
        Task { @MainActor in
            await continueAfterSunshineReadyAsync()
        }
    }

    @MainActor
    private func continueAfterSunshineReadyAsync() async {
        delegate.refreshDiagnostics()
        if remoteIntent {
            autoSetupPhase = .installingTailscale
            autoSetupProgress = 0.45
            autoSetupStatusText = t("Preparing encrypted remote tunnel (Tailscale)…", zh: "正在准备外出跨网加密通道（Tailscale）…")
            let ts = await delegate.dependencyInstaller.detectTailscaleStatus()
            tailscaleStatus = ts
            if !ts.isReady {
                _ = await delegate.dependencyInstaller.installOrLaunchTailscale { msg in
                    Task { @MainActor in
                        autoSetupStatusText = msg
                    }
                }
                autoSetupPhase = .waitingTailscaleLogin
                autoSetupStatusText = t("Please sign in to Tailscale. Setup will continue automatically…", zh: "请登录 Tailscale 账号，完成后此处会自动继续…")
                return
            }
        }
        await runSilentHostConfiguration()
    }

    @MainActor
    private func runSilentHostConfiguration() async {
        autoSetupPhase = .configuringHost
        autoSetupProgress = 0.72
        autoSetupStatusText = t("Applying HiDPI virtual display and Sunshine presets…", zh: "正在自动优化 Mac 远程画面与分辨率…")

        let diag = SystemDiagnostics.detectSunshineInstallation()
        let credResult = await delegate.sunshineConfigManagerInstance.initializeCredentialsIfNeeded(
            sunshineBinaryPath: diag.binaryPath
        )

        let applyResult: SunshineConfigApplyResult
        do {
            applyResult = try delegate.applySunshinePreset(qualityPreset)
        } catch {
            autoSetupPhase = .failed(t("Failed to write display preset: \(error.localizedDescription)", zh: "自动写入画面预设失败：\(error.localizedDescription)"))
            return
        }

        _ = await delegate.sunshineConfigManagerInstance.launchSunshineIfNeeded(diagnostics: diag)
        delegate.refreshDiagnostics()
        let latestDiag = SystemDiagnostics.detectSunshineInstallation()
        await delegate.sunshineCoordinator?.recheckNow(allowAutoRestart: false)
        let syncSnap = delegate.sunshineCoordinator?.currentSnapshot() ?? delegate.model.sunshineSyncState

        if case .existingUserCredentialsRequired = credResult {
            autoSetupPhase = .needsExistingCredentials
            autoSetupStatusText = t("Please enter your existing Sunshine credentials once.", zh: "需要输入一次您此前设置的画面服务密码")
            return
        }

        autoSetupProgress = 0.9
        let configChanged = !applyResult.changedKeys.isEmpty
        let needsTimingRestart = (syncSnap.alignment == .sunshineOlderThanDisplay)
        let needsRestart = configChanged || needsTimingRestart

        if !needsRestart && latestDiag.isRunning {
            switch await delegate.sunshineAPIClient.probeAuthState() {
            case .authenticated:
                finishAutoSetup(t("Your Mac is configured and ready!", zh: "本机已自动配置完成！"), requireAlignedTiming: true, verifiedSyncSnapshot: syncSnap)
                return
            case .unauthorized:
                presentExistingCredentialEntry(t("Local Sunshine credentials were rejected. Please re-authorize.", zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"))
                return
            case .unconfigured:
                presentExistingCredentialEntry(t("Sunshine is not initialized yet. Please confirm admin credentials.", zh: "Sunshine 尚未完成初始化，请先确认管理凭据。"))
                return
            case .unreachable:
                break
            }
        }

        // Automated pipeline MUST respect streamSafety (confirmedIdle) and never force-cut an active stream.
        guard let coordinator = delegate.sunshineCoordinator else {
            autoSetupPhase = .needsManualRestart
            autoSetupStatusText = t("Coordinator unavailable. Please restart Sunshine manually.", zh: "协调服务暂不可用，请手动重启 Sunshine。")
            return
        }
        let autoOutcome = await coordinator.requestAutoRestartIfSafe(forceEvenIfAligned: configChanged)
        handleOnboardingRestartOutcome(autoOutcome.snapshot, requireVerifiedRestart: needsRestart, didVerifyRestart: autoOutcome.didVerifyRestart)
    }

    @MainActor
    private func saveExistingCredsAndContinue() async {
        let credentials = SunshineCredentials(username: existingUser, password: existingPass)
        autoSetupPhase = .configuringHost
        autoSetupStatusText = t("Verifying Sunshine admin credentials…", zh: "正在验证 Sunshine 管理凭据…")

        switch await delegate.sunshineAPIClient.probeAuthState(credentials: credentials) {
        case .authenticated:
            do {
                try KeychainSunshineCredentialStore().saveCredentials(credentials)
                existingPass = ""
                if let coordinator = delegate.sunshineCoordinator {
                    let autoOutcome = await coordinator.requestAutoRestartIfSafe(forceEvenIfAligned: true)
                    handleOnboardingRestartOutcome(autoOutcome.snapshot, requireVerifiedRestart: true, didVerifyRestart: autoOutcome.didVerifyRestart)
                } else {
                    autoSetupPhase = .needsManualRestart
                    autoSetupStatusText = t("Coordinator unavailable. Please restart Sunshine manually.", zh: "协调服务暂不可用，请手动重启 Sunshine。")
                }
            } catch {
                autoSetupPhase = .failed(error.localizedDescription)
            }
        case .unauthorized:
            presentExistingCredentialEntry(t("Invalid Sunshine credentials. Check username & password and try again.", zh: "Sunshine 管理凭据校验未通过，请检查用户名和密码后重试。"))
        case .unconfigured:
            presentExistingCredentialEntry(t("Sunshine is not initialized yet. Complete initial setup in Sunshine first.", zh: "Sunshine 尚未完成初始化，请先打开 Sunshine Web 完成设置后重试。"))
        case .unreachable:
            presentExistingCredentialEntry(t("Unable to reach local Sunshine service. Confirm it is running and retry.", zh: "无法连接本机 Sunshine 服务，请确认其正在运行后重试。"))
        }
    }

    @MainActor
    private func presentExistingCredentialEntry(_ status: String) {
        if existingUser.isEmpty {
            existingUser = KeychainSunshineCredentialStore().loadCredentials()?.username ?? ""
        }
        existingPass = ""
        autoSetupPhase = .needsExistingCredentials
        autoSetupStatusText = status
    }

    @MainActor
    private func retryRestartSunshine() async {
        autoSetupPhase = .configuringHost
        autoSetupStatusText = t("Restarting Sunshine…", zh: "正在重新启动远程画面服务…")
        guard let coordinator = delegate.sunshineCoordinator else {
            autoSetupPhase = .needsManualRestart
            autoSetupStatusText = t("Coordinator unavailable. Please restart Sunshine manually.", zh: "协调服务暂不可用，请手动重启 Sunshine。")
            return
        }
        await coordinator.requestManualRestart(forceEvenIfAligned: true)
        let snap = coordinator.currentSnapshot()
        delegate.refreshDiagnostics()
        handleOnboardingRestartOutcome(snap, requireVerifiedRestart: true, didVerifyRestart: snap.operationState == .idle && snap.alignment == .aligned)
    }

    @MainActor
    private func handleOnboardingRestartOutcome(
        _ snap: SunshineCoordinationSnapshot,
        requireVerifiedRestart: Bool = false,
        didVerifyRestart: Bool = false
    ) {
        delegate.refreshDiagnostics()
        switch snap.operationState {
        case .idle:
            if snap.alignment == .aligned && (!requireVerifiedRestart || didVerifyRestart) {
                finishAutoSetup(
                    t("Sunshine restarted and configuration verified.", zh: "远程画面服务已重启并通过校验。"),
                    requireAlignedTiming: true,
                    verifiedSyncSnapshot: snap
                )
            } else {
                autoSetupPhase = .needsManualRestart
                autoSetupStatusText = t(
                    "Sunshine restart was skipped or could not be verified yet. Please confirm there is no active stream and restart Sunshine manually.",
                    zh: "为避免中断当前画面，尚未自动重启 Sunshine。请确认无活跃远程会话后点击下方手动重启。"
                )
            }
        case .restartFailed(_, _, let requiresCredentials) where requiresCredentials:
            presentExistingCredentialEntry(t("Local Sunshine admin credentials are required or rejected.", zh: "需要重新输入本机 Sunshine 管理凭据。"))
        case .restartUnverified, .restartFailed, .restarting:
            autoSetupPhase = .needsManualRestart
            autoSetupStatusText = t("Sunshine restart could not be confirmed yet. Please check status before retrying.", zh: "尚未确认 Sunshine 完成重启，请确认状态后再重试。")
        }
    }

    @MainActor
    private func finishAutoSetup(
        _ message: String,
        requireAlignedTiming: Bool = false,
        verifiedSyncSnapshot: SunshineCoordinationSnapshot? = nil
    ) {
        delegate.refreshDiagnostics()
        let audit = model.diagnostics.configAudit
        guard audit.isOfficePresetComplete else {
            let keys = audit.presetItems.filter(\.needsChange).map(\.key).joined(separator: ", ")
            autoSetupStatusText = t("Display preset check incomplete", zh: "画面配置尚未通过检查")
            autoSetupPhase = .failed(t("Please re-apply preset. Pending keys: \(keys)", zh: "请重新应用预设。待检查的配置项：\(keys)"))
            return
        }
        let sync = verifiedSyncSnapshot ?? delegate.sunshineCoordinator?.currentSnapshot() ?? model.sunshineSyncState
        if requireAlignedTiming && !sync.isDisabledForTesting && sync.alignment != .aligned {
            autoSetupPhase = .needsManualRestart
            autoSetupStatusText = t(
                "Sunshine is not yet aligned with the current virtual display (\(String(describing: sync.alignment))). Restart Sunshine to align display and mouse input.",
                zh: "Sunshine 尚未与当前虚拟屏对齐，请先重启 Sunshine 并确认状态后再继续。"
            )
            return
        }
        autoSetupPhase = .ready
        if requireAlignedTiming {
            preparedPreset = preparationSelection
        }
        autoSetupProgress = 1.0
        autoSetupStatusText = message
    }

    private func handlePollingTick() {
        switch stepState.step {
        case .autoSetup:
            if autoSetupPhase == .ready && !model.diagnostics.configAudit.isOfficePresetComplete {
                finishAutoSetup(autoSetupStatusText)
            } else if case .waitingSunshineBrowserInstall = autoSetupPhase, model.diagnostics.sunshine.installed {
                continueAfterSunshineReady()
            } else if case .waitingTailscaleLogin = autoSetupPhase {
                Task { @MainActor in
                    let ts = await delegate.dependencyInstaller.detectTailscaleStatus()
                    tailscaleStatus = ts
                    if ts.isReady && autoSetupPhase == .waitingTailscaleLogin {
                        await runSilentHostConfiguration()
                    }
                }
            }
        case .permissions:
            if model.diagnostics.permissions.accessibilityGranted && !model.inputState.tapRunning {
                delegate.ensureInputInterceptorStarted()
            }
            if model.diagnostics.permissions.allGranted && !scheduledPermissionAdvance {
                scheduledPermissionAdvance = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    scheduledPermissionAdvance = false
                    if stepState.step == .permissions && model.diagnostics.permissions.allGranted {
                        stepState.step = .pairing
                    }
                }
            }
        case .pairing:
            let pairedIds = Set(model.syncState.pairedClients.map(\.id))
            if connectionDevice == .windows, pictureStep == .pair,
               !pairedIds.subtracting(companionPairingBaseline).isEmpty {
                pictureStep = .test
            }
        default:
            break
        }
    }

    private func ensurePairingStepReady() {
        delegate.refreshSyncState()
        companionPairingBaseline = Set(model.syncState.pairedClients.map(\.id))
    }

    // MARK: - Subviews

    private func choiceRow(title: String, subtitle: String, selected: Bool, onSelect: @escaping () -> Void) -> some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? SDTheme.ink : SDTheme.inkMuted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(SDTheme.ink)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(SDTheme.inkSecondary)
                }
                Spacer()
            }
            .padding(12)
            .background(selected ? SDTheme.surface : SDTheme.subtle)
            .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous)
                    .stroke(selected ? SDTheme.primary : SDTheme.borderSubtle, lineWidth: selected ? 1.5 : 1)
            )
            .shadow(color: selected ? SDTheme.shadowCard : .clear, radius: 4, y: 1)
        }
        .buttonStyle(.plain)
    }

    private func statusLine(label: String, ready: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dotted")
                .font(.system(size: 13))
                .foregroundStyle(ready ? SDTheme.successInk : SDTheme.inkMuted)
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(SDTheme.ink)
            Spacer()
            Text(ready ? t("Ready", zh: "已就绪") : t("Waiting", zh: "等待中"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ready ? SDTheme.successInk : SDTheme.inkMuted)
        }
    }

    private func permissionCard(
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        onAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.system(size: 18))
                .foregroundStyle(granted ? SDTheme.successInk : SDTheme.warningInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(SDTheme.ink)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkSecondary)
            }
            Spacer()
            if granted {
                SDStatusPill(text: t("Granted", zh: "已授权"), tone: .good)
            } else {
                Button(buttonTitle, action: onAction)
                    .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
            }
        }
        .padding(14)
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
    }

}
