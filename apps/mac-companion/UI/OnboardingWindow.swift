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

    var title: String {
        switch self {
        case .intent: return "使用场景"
        case .autoSetup: return "自动准备"
        case .permissions: return "系统权限"
        case .pairing: return "连接电脑"
        }
    }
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

        if let existing = window {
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
        win.title = "欢迎使用 SunDeck"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 520, height: 560))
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
    @State private var autoSetupStatusText: String = "准备检查本机远程环境…"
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

    private let pollTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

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
        .frame(width: 520, height: 560)
        .onAppear {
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
                Text("配置这台 Mac")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                Text("第 \(stepState.step.rawValue + 1) / \(OnboardingStep.allCases.count) 步")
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
                Text("你主要怎么使用远程桌面？")
                    .font(.headline)
                Text("SunDeck 会自动帮你配好最佳画面参数，全程无需折腾复杂设置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("画面偏好")
                    .font(.subheadline.weight(.medium))
                choiceRow(
                    title: "办公 / 写代码（文字超清晰）",
                    subtitle: "优先保证代码与文档边缘锐利，适合日常办公",
                    selected: qualityPreset == .office
                ) {
                    qualityPreset = .office
                    SunDeckMacPreferences.setQualityPreset(.office)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                }
                choiceRow(
                    title: "影音 / 省流量（更流畅）",
                    subtitle: "降低带宽占用，弱网或移动网络下更顺滑",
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
                Text("使用范围")
                    .font(.subheadline.weight(.medium))
                choiceRow(
                    title: "只在家里 / 同一 Wi-Fi",
                    subtitle: "局域网直连，最低延迟，无需额外安装跨网工具",
                    selected: !remoteIntent
                ) {
                    remoteIntent = false
                    SunDeckMacPreferences.setRemoteAccessIntent(false)
                    setupStartedOnce = false
                    autoSetupPhase = .idle
                    tailscaleStatus = nil
                }
                choiceRow(
                    title: "在公司 / 外出远程连",
                    subtitle: "在家里与外出时均可随时连回这台 Mac",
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
                Text("正在自动优化 Mac 远程画面…")
                    .font(.headline)
                Text("自动装配官方画面组件并备份原设置，稍等片刻即可完成。")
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
                    Text("自动下载未完成，请在浏览器下载官方原版安装程序。安装完成后此处会自动亮绿灯继续。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("在浏览器打开官方下载页") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("重新检测") {
                            if model.diagnostics.sunshine.installed {
                                continueAfterSunshineReady()
                            }
                        }
                    }
                }

            case .waitingTailscaleLogin:
                VStack(alignment: .leading, spacing: 8) {
                    Text("请在打开的 Tailscale 中完成登录，登录后将自动继续。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("打开 Tailscale") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Tailscale.app"))
                        }
                        .buttonStyle(.borderedProminent)
                        Button("下载官方 Tailscale") {
                            NSWorkspace.shared.open(DependencyInstaller.tailscaleMacDownloadWeb)
                        }
                    }
                }

            case .needsExistingCredentials:
                VStack(alignment: .leading, spacing: 8) {
                    Text("检测到这台 Mac 之前已单独配置过画面服务密码。请输入一次以便 SunDeck 自动完成后续配置与无感配对（密码仅加密保存在本机钥匙串）：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("用户名", text: $existingUser)
                        .textFieldStyle(.roundedBorder)
                    SecureField("密码", text: $existingPass)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("保存并继续") {
                            Task { await saveExistingCredsAndContinue() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(existingUser.isEmpty || existingPass.isEmpty)
                        Button("暂时跳过") {
                            finishAutoSetup("本机画面配置已写入，远程服务凭据可稍后补充。")
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(10)

            case .needsManualRestart:
                VStack(alignment: .leading, spacing: 8) {
                    Text("画面参数已自动写入并安全备份。请点击下方按钮重新启动远程画面服务以立即生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("重新启动远程画面服务") {
                            Task { await retryRestartSunshine() }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("已重启，继续下一步") {
                            finishAutoSetup("远程画面配置已通过检查。")
                        }
                        Button("重新输入凭据") {
                            presentExistingCredentialEntry("请重新输入 Sunshine 管理凭据。")
                        }
                    }
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("重试自动准备") {
                        startAutoSetupPipeline()
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .idle:
                Button("重新自动准备") {
                    startAutoSetupPipeline()
                }
                .buttonStyle(.borderedProminent)

            default:
                EmptyView()
            }

            DisclosureGroup("高级与诊断（配置备份与还原）", isExpanded: $showAdvancedRollback) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("修改前已自动保留原始配置备份，随时可一键还原。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("从备份还原原设置") {
                        do {
                            try delegate.restoreSunshineBackup()
                            autoSetupPhase = .idle
                            autoSetupProgress = 0
                            autoSetupStatusText = "已还原原设置，可重新自动准备。"
                            rollbackFeedback = "已成功还原原配置。"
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
            statusLine(label: "远程画面基础组件", ready: sunInstalled)
            if remoteIntent {
                statusLine(label: "外出跨网加密通道（Tailscale）", ready: tailscaleStatus?.isReady ?? false)
            }
            statusLine(label: "超清低延迟画面与分辨率联动", ready: presetDone)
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
                Text("开启两项 macOS 系统权限")
                    .font(.headline)
                Text("辅助功能权限勾选后立即生效（自动启用改键与鼠标防隐藏）；屏幕录制权限在系统设置勾选后，需点击下方“重启 SunDeck 刷新权限”生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            permissionCard(
                title: "画面共享权限",
                subtitle: "允许远程显示 Mac 画面（系统设置 → 屏幕录制 / 录屏与系统录音）",
                granted: perms.screenRecordingGranted,
                buttonTitle: "前往开启"
            ) {
                delegate.openScreenRecordingSettings()
            }

            permissionCard(
                title: "键盘顺手权限",
                subtitle: "启用 Windows 顺手改键与远程鼠标防隐藏保护（系统设置 → 辅助功能 / 设备控制和数据访问）",
                granted: perms.accessibilityGranted,
                buttonTitle: "前往开启"
            ) {
                delegate.openAccessibilitySettings()
            }

            if perms.accessibilityGranted && model.inputState.tapRunning && !perms.screenRecordingGranted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("键盘改键与鼠标防隐藏保护已实时生效。")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if !perms.allGranted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已开启但仍显示未授权？")
                        .font(.caption.weight(.medium))
                    Text("屏幕录制需点击重启生效；若「录屏与系统录音」或「辅助功能 / 设备控制和数据访问」开关已开却未亮绿灯，通常是系统缓存了旧版签名，请先点下方对应清理按钮后重开开关。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if !perms.screenRecordingGranted {
                            Button("清理录屏旧记录") {
                                delegate.resetAndOpenScreenRecordingSettings()
                            }
                            .controlSize(.small)
                        }
                        if !perms.accessibilityGranted {
                            Button("清理辅助功能旧记录") {
                                delegate.resetAndOpenAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                        Button("重启 SunDeck 刷新权限") {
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
                    Text("权限已全部就绪，正在进入最后一步…")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
        }
    }

    // MARK: - Step 4: Pairing Code & QR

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
                Text("在 Windows 上打开 SunDeck 完成配对")
                    .font(.headline)
                Text(remoteIntent
                     ? "支持同 Wi-Fi 直连或外出远程加密连接，配对一次即可。"
                     : "同一 Wi-Fi 下 Windows 会自动发现这台 Mac，直接输入下方 6 位数字即可。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            recognizedDevicesCard(
                sunshineDevices: sunshineDevices,
                deviceStatuses: deviceStatuses
            )

            VStack(spacing: 10) {
                if let pin = sync.activePin {
                    Text(pin)
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .tracking(6)
                } else {
                    Text("------")
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Button("刷新配对码") {
                        delegate.refreshPairingPin()
                    }
                    .controlSize(.small)

                    if let pairingURI {
                        Button("复制一键配对口令") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(pairingURI, forType: .string)
                            copiedHint = "已复制一键配对口令"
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
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(10)

            if let pairingURI, let qrImage = generateQRCode(from: pairingURI) {
                HStack(spacing: 14) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .background(Color.white)
                        .cornerRadius(6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("若同 Wi-Fi 下未能自动发现")
                            .font(.caption.weight(.medium))
                        Text("可点击上方“复制一键配对口令”，粘贴到 Windows 端即可安全配对。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if stepState.step != .intent {
                Button("上一步") {
                    if let prev = OnboardingStep(rawValue: stepState.step.rawValue - 1) {
                        stepState.step = prev
                    }
                }
            }

            if stepState.step == .permissions {
                Button("稍后处理") {
                    delegate.skipOnboarding()
                    onCloseWindow()
                }
            } else if stepState.step != .pairing {
                Button("跳过向导") {
                    delegate.skipOnboarding()
                    onCloseWindow()
                }
            }

            Spacer()

            if stepState.step == .pairing {
                Button("完成") {
                    delegate.markOnboardingCompleted()
                    onCloseWindow()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("下一步") {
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
            autoSetupStatusText = "正在检测并准备远程画面组件…"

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
                    autoSetupStatusText = "已打开官方安装程序，请在弹出的安装向导中完成安装…"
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
            autoSetupStatusText = "正在准备外出跨网加密通道（Tailscale）…"
            let ts = await delegate.dependencyInstaller.detectTailscaleStatus()
            tailscaleStatus = ts
            if !ts.isReady {
                _ = await delegate.dependencyInstaller.installOrLaunchTailscale { msg in
                    Task { @MainActor in
                        autoSetupStatusText = msg
                    }
                }
                autoSetupPhase = .waitingTailscaleLogin
                autoSetupStatusText = "请登录 Tailscale 账号，完成后此处会自动继续…"
                return
            }
        }
        await runSilentHostConfiguration()
    }

    @MainActor
    private func runSilentHostConfiguration() async {
        autoSetupPhase = .configuringHost
        autoSetupProgress = 0.72
        autoSetupStatusText = "正在自动优化 Mac 远程画面与分辨率…"

        let diag = SystemDiagnostics.detectSunshineInstallation()
        let credResult = await delegate.sunshineConfigManagerInstance.initializeCredentialsIfNeeded(
            sunshineBinaryPath: diag.binaryPath
        )

        let applyResult: SunshineConfigApplyResult
        do {
            applyResult = try delegate.applySunshinePreset(qualityPreset)
        } catch {
            autoSetupPhase = .failed("自动写入画面预设失败：\(error.localizedDescription)")
            return
        }

        _ = await delegate.sunshineConfigManagerInstance.launchSunshineIfNeeded(diagnostics: diag)
        delegate.refreshDiagnostics()

        if case .existingUserCredentialsRequired = credResult {
            autoSetupPhase = .needsExistingCredentials
            autoSetupStatusText = "需要输入一次您此前设置的画面服务密码"
            return
        }

        autoSetupProgress = 0.9
        if applyResult.changedKeys.isEmpty && diag.isRunning {
            switch await delegate.sunshineAPIClient.probeAuthState() {
            case .authenticated:
                finishAutoSetup("本机已自动配置完成！")
                return
            case .unauthorized:
                presentExistingCredentialEntry("本机 Sunshine 管理凭据校验未通过，请重新授权。")
                return
            case .unconfigured:
                presentExistingCredentialEntry("Sunshine 尚未完成初始化，请先确认管理凭据。")
                return
            case .unreachable:
                break
            }
        }

        let restartRes = await delegate.sunshineAPIClient.restartSunshine()
        switch restartRes {
        case .success:
            finishAutoSetup("本机已自动配置完成！")
        case .failure(let error):
            if !error.error.retryable {
                presentExistingCredentialEntry(error.error.message)
            } else {
                autoSetupPhase = .needsManualRestart
                autoSetupStatusText = "远程画面服务还未确认重启，请重试。"
            }
        }
    }

    @MainActor
    private func saveExistingCredsAndContinue() async {
        let credentials = SunshineCredentials(username: existingUser, password: existingPass)
        autoSetupPhase = .configuringHost
        autoSetupStatusText = "正在验证 Sunshine 管理凭据…"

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
            presentExistingCredentialEntry("Sunshine 管理凭据校验未通过，请检查用户名和密码后重试。")
        case .unconfigured:
            presentExistingCredentialEntry("Sunshine 尚未完成初始化，请先打开 Sunshine Web 完成设置后重试。")
        case .unreachable:
            presentExistingCredentialEntry("无法连接本机 Sunshine 服务，请确认其正在运行后重试。")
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
        autoSetupStatusText = "正在重新启动远程画面服务…"
        let res = await delegate.sunshineAPIClient.restartSunshine()
        switch res {
        case .success:
            finishAutoSetup("远程画面服务已接收重启请求，配置已通过检查。")
        case .failure(let error):
            if !error.error.retryable {
                presentExistingCredentialEntry(error.error.message)
            } else {
                autoSetupPhase = .needsManualRestart
                autoSetupStatusText = "未能自动重启服务，请确认服务正在运行后重试。"
            }
        }
    }

    @MainActor
    private func finishAutoSetup(_ message: String) {
        delegate.refreshDiagnostics()
        let audit = model.diagnostics.configAudit
        guard audit.isOfficePresetComplete else {
            let keys = audit.presetItems.filter(\.needsChange).map(\.key).joined(separator: "、")
            autoSetupStatusText = "画面配置尚未通过检查"
            autoSetupPhase = .failed("请重新应用预设。待检查的配置项：\(keys)")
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
        deviceStatuses: [RecognizedDevicePairingStatus]
    ) -> some View {
        let recognizedCount = deviceStatuses.filter(\.recognizedBySunshine).count
        let unpairedSunshineCount = deviceStatuses.filter { $0.recognizedBySunshine && !$0.sunDeckState.isPaired }.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("当前 Sunshine 已识别设备与 SunDeck 配对情况")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(recognizedCount == 0 ? "Sunshine 暂无设备" : "Sunshine 已识别 \(recognizedCount) 台")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if deviceStatuses.isEmpty {
                Text("当前 Sunshine 尚未识别到配对设备。请在控制端打开 SunDeck 输入下方 6 位配对码完成配对。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(deviceStatuses) { item in
                        recognizedDeviceRow(item)
                    }
                }

                if unpairedSunshineCount > 0 {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("Sunshine 画面服务已识别上述未配对设备，但尚未完成 SunDeck 配对；请在对应设备上输入下方 6 位配对码。")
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
                Text(item.recognizedBySunshine ? "Sunshine 已识别" : "Sunshine 待首次串流配对")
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
            return ("SunDeck 未配对", "exclamationmark.circle.fill", .orange)
        case .pairedConnected:
            return ("SunDeck 已配对 · 在线", "checkmark.circle.fill", .green)
        case .pairedOffline:
            return ("SunDeck 已配对 · 未在线", "checkmark.circle", .accentColor)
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
            Text(ready ? "已就绪" : "等待中")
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
                Text("已授权")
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
