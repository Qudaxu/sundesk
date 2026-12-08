import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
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

private enum PairingPathTab: String, CaseIterable, Identifiable {
    case anyMoonlight
    case windowsCompanion

    var id: String { rawValue }
}

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let selectedStepModel = OnboardingStepState()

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
    @State private var sessionBaselinePairedIds: Set<String> = []
    @State private var didAutoMarkOnboarding = false
    @State private var liveSunshineDevices: [SunshineRecognizedDevice]?
    @State private var isPollingSunshineDevices = false
    @State private var copiedHint: String?
    @State private var showAdvancedRollback = false
    @State private var rollbackFeedback: String?
    @State private var scheduledPermissionAdvance = false
    @State private var pairingPath: PairingPathTab = .anyMoonlight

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
        .onAppear {
            if autoSetupStatusText.isEmpty {
                autoSetupStatusText = t("Preparing to check your Mac streaming environment…", zh: "准备检查本机远程环境…")
            }
            delegate.refreshSyncState()
            sessionBaselinePairedIds = Set(model.syncState.pairedClients.map(\.id))
            didAutoMarkOnboarding = false
            if stepState.step == .autoSetup && !setupStartedOnce {
                startAutoSetupPipeline()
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
            copiedHint = nil
            scheduledPermissionAdvance = false
            sessionBaselinePairedIds = Set(model.syncState.pairedClients.map(\.id))
            didAutoMarkOnboarding = false
            liveSunshineDevices = nil
            if stepState.step == .autoSetup {
                startAutoSetupPipeline()
            } else if stepState.step == .pairing {
                ensurePairingStepReady()
            }
        }
        .onChange(of: stepState.step) { newStep in
            scheduledPermissionAdvance = false
            if newStep == .autoSetup && !setupStartedOnce {
                startAutoSetupPipeline()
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
                Spacer()
                Text(t(
                    "Step \(stepState.step.rawValue + 1) of \(OnboardingStep.allCases.count)",
                    zh: "第 \(stepState.step.rawValue + 1) / \(OnboardingStep.allCases.count) 步"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { item in
                    let isCurrent = item == stepState.step
                    let isPassed = item.rawValue < stepState.step.rawValue
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isCurrent || isPassed ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(height: 4)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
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
                Text(t("SunDeck configures optimal HiDPI virtual display and Sunshine settings automatically.", zh: "SunDeck 会自动帮你配好最佳画面参数，全程无需折腾复杂设置。"))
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
                    subtitle: t("Connect back to this Mac seamlessly from anywhere", zh: "在家里与外出时均可随时连回这台 Mac"),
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
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(10)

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
                        .buttonStyle(.borderedProminent)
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
                        .buttonStyle(.borderedProminent)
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
                        .buttonStyle(.borderedProminent)
                        .disabled(existingUser.isEmpty || existingPass.isEmpty)
                        Button(t("Skip for Now", zh: "暂时跳过")) {
                            finishAutoSetup(t(
                                "Display preset saved. You can enter Sunshine credentials later.",
                                zh: "本机画面配置已写入，远程服务凭据可稍后补充。"
                            ))
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(10)

            case .needsManualRestart:
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Settings have been written and backed up safely. Restart Sunshine below so they take effect immediately.", zh: "画面参数已自动写入并安全备份。请点击下方按钮重新启动远程画面服务以立即生效。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(t("Restart Sunshine", zh: "重新启动远程画面服务")) {
                            Task { await retryRestartSunshine() }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(t("Already Restarted", zh: "已重启，继续下一步")) {
                            finishAutoSetup(t("Sunshine configuration verified.", zh: "远程画面配置已通过检查。"))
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
                    .buttonStyle(.borderedProminent)
                }

            case .idle:
                Button(t("Run Auto Setup Again", zh: "重新自动准备")) {
                    startAutoSetupPipeline()
                }
                .buttonStyle(.borderedProminent)

            default:
                EmptyView()
            }

            DisclosureGroup(t("Advanced & Diagnostics (Config Backup / Restore)", zh: "高级与诊断（配置备份与还原）"), isExpanded: $showAdvancedRollback) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Your original Sunshine configuration is backed up automatically before any change and can be restored anytime.", zh: "修改前已自动保留原始配置备份，随时可一键还原。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(t("Restore Original Config from Backup", zh: "从备份还原原设置")) {
                        do {
                            try delegate.restoreSunshineBackup()
                            autoSetupPhase = .idle
                            autoSetupProgress = 0
                            autoSetupStatusText = t("Original config restored. You can run Auto Setup again.", zh: "已还原原设置，可重新自动准备。")
                            rollbackFeedback = t("Original configuration restored.", zh: "已成功还原原配置。")
                        } catch {
                            rollbackFeedback = error.localizedDescription
                        }
                    }
                    .disabled(autoSetupBusy || !model.diagnostics.configAudit.backupExists)
                    if let rollbackFeedback {
                        Text(rollbackFeedback)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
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
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if !perms.screenRecordingGranted {
                            Button(t("Reset Screen Recording Entry", zh: "清理录屏旧记录")) {
                                delegate.resetAndOpenScreenRecordingSettings()
                            }
                            .controlSize(.small)
                        }
                        if !perms.accessibilityGranted {
                            Button(t("Reset Accessibility Entry", zh: "清理辅助功能旧记录")) {
                                delegate.resetAndOpenAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                        Button(t("Relaunch SunDeck", zh: "重启 SunDeck 刷新权限")) {
                            delegate.relaunchApplication()
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(10)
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

    // MARK: - Step 4: Connect Your Device (Split Path: Any Moonlight Device vs Windows Companion)

    private var pairingStepView: some View {
        let sync = model.syncState
        let candidates = sync.candidateAddresses
        let preferredAddress = candidates.first(where: { $0.kind == .lanIPv4 }) ?? candidates.first
        let pairingURI = preferredAddress.flatMap { addr in
            sync.activePin.map { pin in
                NetworkAddressDiscovery.buildPairingURI(
                    host: addr.address,
                    port: sync.listenPort,
                    pin: pin,
                    certSHA256: sync.certSHA256
                )
            }
        }

        let sunshineDevices = liveSunshineDevices ?? model.diagnostics.configAudit.recognizedDevices
        let deviceStatuses = DevicePairingStatusResolver.resolve(
            sunshineDevices: sunshineDevices,
            pairedClients: sync.pairedClients,
            connectedClientIds: sync.connectedClientIds
        )

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Connect Your First Device", zh: "连接你的第一台设备"))
                    .font(.headline)
                Text(t("SunDeck works with every official Moonlight client out of the box — plus includes a free Windows Companion.", zh: "一份 SunDeck 通吃所有官方 Moonlight 客户端，同时免费附赠 Windows 生产力伴侣。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("", selection: $pairingPath) {
                Text(t("Any Moonlight Device", zh: "任意 Moonlight 设备")).tag(PairingPathTab.anyMoonlight)
                Text(t("Windows Companion (Free)", zh: "Windows 伴侣（免费附赠）")).tag(PairingPathTab.windowsCompanion)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if pairingPath == .anyMoonlight {
                anyMoonlightPathView(
                    sunshineDevices: sunshineDevices,
                    deviceStatuses: deviceStatuses
                )
            } else {
                windowsCompanionPathView(
                    sync: sync,
                    pairingURI: pairingURI,
                    sunshineDevices: sunshineDevices,
                    deviceStatuses: deviceStatuses
                )
            }
        }
    }

    private func anyMoonlightPathView(
        sunshineDevices: [SunshineRecognizedDevice],
        deviceStatuses: [RecognizedDevicePairingStatus]
    ) -> some View {
        let isStreamingDisplay = model.displayState.activeDisplayId != nil && !model.displayState.isStandby
        return VStack(alignment: .leading, spacing: 12) {
            // Built-in 4-digit Sunshine PIN approval box (zero Sunshine WebUI)
            SunshinePinApprovalCard(model: model, delegate: delegate, compact: true) {
                refreshSunshineClientsIfNeeded()
                if !didAutoMarkOnboarding {
                    didAutoMarkOnboarding = true
                    delegate.markOnboardingCompleted()
                }
            }

            // Live HiDPI Virtual Display verification strip
            HStack(spacing: 10) {
                Image(systemName: isStreamingDisplay ? "checkmark.circle.fill" : "display")
                    .font(.system(size: 15))
                    .foregroundStyle(isStreamingDisplay ? SDTheme.success : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(VirtualDisplayStatusFormatter.menuBarStatusLine(for: model.displayState, language: lang))
                        .font(.caption.weight(.medium))
                    Text(isStreamingDisplay
                         ? t("Dynamic HiDPI virtual display is live and matched to your Moonlight client.", zh: "动态 HiDPI 虚拟屏已生效并自动匹配你的 Moonlight 设备。")
                         : t("Start a stream in Moonlight (iPad / Steam Deck / MacBook / Apple TV / Android) to verify automatic HiDPI virtual display creation.", zh: "在任意 Moonlight 客户端发起串流，此处会实时亮绿灯显示动态 HiDPI 虚拟屏规格。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(isStreamingDisplay ? SDTheme.success.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
            .cornerRadius(10)

            recognizedDevicesCard(
                sunshineDevices: sunshineDevices,
                deviceStatuses: deviceStatuses,
                showWindowsHint: false
            )
        }
    }

    private func windowsCompanionPathView(
        sync: SyncServerSnapshot,
        pairingURI: String?,
        sunshineDevices: [SunshineRecognizedDevice],
        deviceStatuses: [RecognizedDevicePairingStatus]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(remoteIntent
                 ? t("Open SunDeck for Windows (free bonus companion) to unlock the floating dock, bidirectional clipboard, 4 GiB file transfer, and auto 120Hz/4:4:4 preset — over LAN or Tailscale.", zh: "在 Windows 上打开免费附赠的 SunDeck 伴侣（悬浮控制坞、双向剪贴板/4 GiB 文件互传、120Hz/4:4:4 自动预设），支持同 Wi-Fi 或外出远程配对一次即可。")
                 : t("Open SunDeck for Windows on the same Wi-Fi — it discovers this Mac automatically. Enter the 6-digit code below or paste the one-click pairing link.", zh: "在同 Wi-Fi 下打开 Windows 端 SunDeck 会自动发现这台 Mac，输入下方 6 位数字或粘贴一键配对口令即可完成配对。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                if let pin = sync.activePin {
                    Text(pin)
                        .font(.system(size: 32, weight: .semibold, design: .monospaced))
                        .tracking(6)
                } else {
                    Text("------")
                        .font(.system(size: 32, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Button(t("Refresh Code", zh: "刷新配对码")) {
                        delegate.refreshPairingPin()
                    }
                    .controlSize(.small)

                    if let pairingURI {
                        Button(t("Copy Pairing Link", zh: "复制一键配对口令")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(pairingURI, forType: .string)
                            copiedHint = t("Copied one-click pairing link", zh: "已复制一键配对口令")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if let copiedHint {
                    Text(copiedHint)
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(10)

            if let pairingURI, let qrImage = generateQRCode(from: pairingURI) {
                HStack(spacing: 14) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 88, height: 88)
                        .background(Color.white)
                        .cornerRadius(6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t("Not auto-discovered on Wi-Fi?", zh: "若同 Wi-Fi 下未能自动发现"))
                            .font(.caption.weight(.medium))
                        Text(t("Click \"Copy Pairing Link\" above and paste it into SunDeck on Windows for TLS-pinned pairing.", zh: "可点击上方“复制一键配对口令”，粘贴到 Windows 端即可安全配对。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            recognizedDevicesCard(
                sunshineDevices: sunshineDevices,
                deviceStatuses: deviceStatuses,
                showWindowsHint: true
            )
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if stepState.step != .intent {
                Button(t("Back", zh: "上一步")) {
                    if let prev = OnboardingStep(rawValue: stepState.step.rawValue - 1) {
                        stepState.step = prev
                    }
                }
            }

            if stepState.step == .permissions {
                Button(t("Later", zh: "稍后处理")) {
                    delegate.skipOnboarding()
                    onCloseWindow()
                }
            } else if stepState.step != .pairing {
                Button(t("Skip Setup", zh: "跳过向导")) {
                    delegate.skipOnboarding()
                    onCloseWindow()
                }
            }

            Spacer()

            if stepState.step == .pairing {
                Button(t("Done", zh: "完成")) {
                    delegate.markOnboardingCompleted()
                    onCloseWindow()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button(t("Next", zh: "下一步")) {
                    if let next = OnboardingStep(rawValue: stepState.step.rawValue + 1) {
                        stepState.step = next
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(stepState.step == .autoSetup &&
                    (autoSetupPhase != .ready || !model.diagnostics.configAudit.isOfficePresetComplete))
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    // MARK: - Automation Pipeline & Polling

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

        if case .existingUserCredentialsRequired = credResult {
            autoSetupPhase = .needsExistingCredentials
            autoSetupStatusText = t("Please enter your existing Sunshine credentials once.", zh: "需要输入一次您此前设置的画面服务密码")
            return
        }

        autoSetupProgress = 0.9
        if applyResult.changedKeys.isEmpty && diag.isRunning {
            switch await delegate.sunshineAPIClient.probeAuthState() {
            case .authenticated:
                finishAutoSetup(t("Your Mac is configured and ready!", zh: "本机已自动配置完成！"))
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

        let restartRes = await delegate.sunshineAPIClient.restartSunshine()
        switch restartRes {
        case .success:
            finishAutoSetup(t("Your Mac is configured and ready!", zh: "本机已自动配置完成！"))
        case .failure(let error):
            if !error.error.retryable {
                presentExistingCredentialEntry(error.error.message)
            } else {
                autoSetupPhase = .needsManualRestart
                autoSetupStatusText = t("Waiting for Sunshine restart confirmation. Please try again.", zh: "远程画面服务还未确认重启，请重试。")
            }
        }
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
                await retryRestartSunshine()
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
        let res = await delegate.sunshineAPIClient.restartSunshine()
        switch res {
        case .success:
            finishAutoSetup(t("Sunshine restarted and configuration verified.", zh: "远程画面服务已接收重启请求，配置已通过检查。"))
        case .failure(let error):
            if !error.error.retryable {
                presentExistingCredentialEntry(error.error.message)
            } else {
                autoSetupPhase = .needsManualRestart
                autoSetupStatusText = t("Could not restart Sunshine automatically. Confirm it is running and retry.", zh: "未能自动重启服务，请确认服务正在运行后重试。")
            }
        }
    }

    @MainActor
    private func finishAutoSetup(_ message: String) {
        delegate.refreshDiagnostics()
        let audit = model.diagnostics.configAudit
        guard audit.isOfficePresetComplete else {
            let keys = audit.presetItems.filter(\.needsChange).map(\.key).joined(separator: ", ")
            autoSetupStatusText = t("Display preset check incomplete", zh: "画面配置尚未通过检查")
            autoSetupPhase = .failed(t("Please re-apply preset. Pending keys: \(keys)", zh: "请重新应用预设。待检查的配置项：\(keys)"))
            return
        }
        autoSetupPhase = .ready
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
            if model.syncState.activePin == nil && model.syncState.pairingLockedUntil == nil {
                delegate.refreshPairingPin()
            }
            refreshSunshineClientsIfNeeded()
            let currentPairedIds = Set(model.syncState.pairedClients.map(\.id))
            if !currentPairedIds.subtracting(sessionBaselinePairedIds).isEmpty && !didAutoMarkOnboarding {
                didAutoMarkOnboarding = true
                delegate.markOnboardingCompleted()
            }
        default:
            break
        }
    }

    private func ensurePairingStepReady() {
        if model.syncState.activePin == nil && model.syncState.pairingLockedUntil == nil {
            delegate.refreshPairingPin()
        }
        refreshSunshineClientsIfNeeded()
    }

    private func refreshSunshineClientsIfNeeded() {
        guard !isPollingSunshineDevices else { return }
        guard model.diagnostics.sunshine.isRunning else {
            liveSunshineDevices = nil
            return
        }
        isPollingSunshineDevices = true
        Task { @MainActor in
            defer { isPollingSunshineDevices = false }
            switch await delegate.sunshineAPIClient.listPairedClients() {
            case .success(let devices):
                if liveSunshineDevices != devices {
                    liveSunshineDevices = devices
                }
            case .failure:
                if liveSunshineDevices != nil {
                    liveSunshineDevices = nil
                }
            }
        }
    }

    // MARK: - Subviews

    private func recognizedDevicesCard(
        sunshineDevices: [SunshineRecognizedDevice],
        deviceStatuses: [RecognizedDevicePairingStatus],
        showWindowsHint: Bool
    ) -> some View {
        let recognizedCount = deviceStatuses.filter(\.recognizedBySunshine).count
        let unpairedSunshineCount = deviceStatuses.filter { $0.recognizedBySunshine && !$0.sunDeckState.isPaired }.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("Recognized Moonlight & SunDeck Devices", zh: "当前 Sunshine 已识别设备与 SunDeck 配对情况"))
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(recognizedCount == 0
                     ? t("No Sunshine devices yet", zh: "Sunshine 暂无设备")
                     : t("\(recognizedCount) recognized", zh: "Sunshine 已识别 \(recognizedCount) 台"))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if deviceStatuses.isEmpty {
                Text(showWindowsHint
                     ? t("No paired devices yet. Open SunDeck on Windows and enter the 6-digit code above.", zh: "当前 Sunshine 尚未识别到配对设备。请在控制端打开 SunDeck 输入上方 6 位配对码完成配对。")
                     : t("No Moonlight devices paired yet. Approve your first 4-digit Moonlight PIN above.", zh: "当前 Sunshine 尚未识别到配对设备。请在上方审批你的第一个 Moonlight 4 位配对码。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(deviceStatuses) { item in
                        recognizedDeviceRow(item)
                    }
                }

                if showWindowsHint && unpairedSunshineCount > 0 {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(t("Recognized by Sunshine, not yet paired with Windows Companion. Enter the 6-digit code above on Windows if needed.", zh: "Sunshine 画面服务已识别上述未配对设备，但尚未完成 SunDeck 配对；请在对应设备上输入上方 6 位配对码。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    private func recognizedDeviceRow(_ item: RecognizedDevicePairingStatus) -> some View {
        let statusVisual = sunDeckStatusPresentation(for: item.sunDeckState)

        return HStack(spacing: 10) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 13))
                .foregroundStyle(statusVisual.color)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.recognizedBySunshine
                     ? t("Paired in Sunshine", zh: "Sunshine 已识别")
                     : t("Pending first Moonlight stream", zh: "Sunshine 待首次串流配对"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: statusVisual.icon)
                    .font(.caption2)
                Text(statusVisual.label)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(statusVisual.color)
            .background(statusVisual.color.opacity(0.12))
            .clipShape(Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
        .cornerRadius(8)
    }

    private func sunDeckStatusPresentation(
        for state: SunDeckDevicePairState
    ) -> (label: String, icon: String, color: Color) {
        switch state {
        case .unpaired:
            return (t("Moonlight Only", zh: "仅 Moonlight"), "display", .secondary)
        case .pairedConnected:
            return (t("Companion · Online", zh: "SunDeck 已配对 · 在线"), "checkmark.circle.fill", .green)
        case .pairedOffline:
            return (t("Companion · Offline", zh: "SunDeck 已配对 · 未在线"), "checkmark.circle", .accentColor)
        }
    }

    private func choiceRow(title: String, subtitle: String, selected: Bool, onSelect: @escaping () -> Void) -> some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(selected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    private func statusLine(label: String, ready: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dotted")
                .foregroundStyle(ready ? .green : .secondary)
            Text(label)
                .font(.caption)
            Spacer()
            Text(ready ? t("Ready", zh: "已就绪") : t("Waiting", zh: "等待中"))
                .font(.caption2)
                .foregroundStyle(ready ? .green : .secondary)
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
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text(t("Granted", zh: "已授权"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button(buttonTitle, action: onAction)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    private func generateQRCode(from text: String) -> NSImage? {
        SDQRCodeGenerator.makeImage(from: text, size: 140)
    }
}
