import AppKit
import Combine
import SunDeckCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case pairing
    case input
    case files
    case license
    case advanced

    var id: String { rawValue }

    func title(language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .general: return SunDeckL10n.t("General & Display", zh: "通用与显示", language: language)
        case .pairing: return SunDeckL10n.t("Device Pairing", zh: "设备配对", language: language)
        case .input: return SunDeckL10n.t("Keymap & Input", zh: "键位与输入", language: language)
        case .files: return SunDeckL10n.t("Files & Clipboard", zh: "文件与剪贴板", language: language)
        case .license: return SunDeckL10n.t("License", zh: "授权", language: language)
        case .advanced: return SunDeckL10n.t("Advanced & Diagnostics", zh: "高级与诊断", language: language)
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "display"
        case .pairing: return "qrcode"
        case .input: return "keyboard"
        case .files: return "arrow.left.arrow.right"
        case .license: return "checkmark.seal"
        case .advanced: return "wrench.and.screwdriver"
        }
    }
}

@MainActor
private final class SettingsNavigationState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let navState = SettingsNavigationState()

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate, tab: SettingsTab = .general) {
        navState.selectedTab = tab
        delegate.refreshDiagnostics()
        let lang = model.languagePreference.resolve()
        let windowTitle = SunDeckL10n.t("SunDeck Settings", zh: "SunDeck 设置", language: lang)

        if let existing = window {
            existing.title = windowTitle
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsWindowView(model: model, delegate: delegate, navState: navState)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = windowTitle
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 660, height: 500))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func updateTitle(language: SunDeckResolvedLanguage) {
        window?.title = SunDeckL10n.t("SunDeck Settings", zh: "SunDeck 设置", language: language)
    }

    func close() {
        window?.close()
    }
}

private struct SettingsWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    @ObservedObject var navState: SettingsNavigationState

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $navState.selectedTab) { tab in
                Label(tab.title(language: lang), systemImage: tab.systemImage)
                    .font(.system(size: 13))
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(182)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailContent
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(SDTheme.canvas)
        }
        .frame(width: 660, height: 500)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch navState.selectedTab {
        case .general:
            GeneralDisplaySettingsView(model: model, delegate: delegate)
        case .pairing:
            PairingSettingsView(model: model, delegate: delegate)
        case .input:
            InputSettingsView(model: model, delegate: delegate)
        case .files:
            FilesClipboardSettingsView(model: model, delegate: delegate)
        case .license:
            LicenseSettingsView(model: model, delegate: delegate)
        case .advanced:
            AdvancedDiagnosticsSettingsView(model: model, delegate: delegate)
        }
    }
}

// MARK: - Tab 1: General & Display

private struct GeneralDisplaySettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("General & Display", zh: "通用与显示"))
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Language", zh: "界面语言"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Follow macOS system language or choose English / Chinese", zh: "默认跟随系统语言，也可手动指定英文或中文"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { model.languagePreference },
                        set: { delegate.setLanguagePreference($0) }
                    )) {
                        ForEach(SunDeckLanguagePreference.allCases) { pref in
                            Text(pref == .system ? t("System", zh: "跟随系统") : pref.displayLabel).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Appearance", zh: "外观"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Follow macOS appearance or lock to Light / Dark", zh: "自动跟随系统或指定浅色/深色外观"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { model.appearancePreference },
                        set: { delegate.setAppearancePreference($0) }
                    )) {
                        ForEach(SunDeckAppearancePreference.allCases) { pref in
                            Text(appearanceLabel(pref)).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Launch at Login", zh: "登录时自动启动"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Run silently in the menu bar so your Mac is always ready", zh: "开机后在菜单栏静默运行，随时接受远程连接"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { delegate.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Keep Mac Awake", zh: "保持 Mac 不休眠"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Prevent display/system sleep from dropping remote streams", zh: "避免合盖或长时间无操作后断开远程画面"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.powerState.idleKeepAwakeEnabled },
                        set: { _ in delegate.toggleIdleKeepAwake() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(t("Virtual Display Scaling", zh: "远程画面清晰度"))
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(VirtualDisplayStatusFormatter.settingsDisplaySummary(for: model.displayState, language: lang))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        scaleModeButton(title: t("Auto (HiDPI)", zh: "自动推荐"), mode: .auto)
                        scaleModeButton(title: t("Retina 2x", zh: "超清 2x"), mode: .hidpi2x)
                        scaleModeButton(title: t("Balanced 1.5x", zh: "适中 1.5x"), mode: .hidpi1_5x)
                        scaleModeButton(title: t("Native 1x", zh: "原生 1x"), mode: .native1x)
                    }
                }
                .padding(14)
            }
        }
    }

    private func appearanceLabel(_ pref: SunDeckAppearancePreference) -> String {
        switch pref {
        case .system: return t("System", zh: "跟随系统")
        case .light: return t("Light", zh: "浅色")
        case .dark: return t("Dark", zh: "深色")
        }
    }

    private func scaleModeButton(title: String, mode: ScaleMode) -> some View {
        let isSelected = model.displayState.scaleMode == mode
        let isLocked = (mode != .native1x && !model.licenseState.entitlements.dynamicHiDPI)
        return Button {
            if !isLocked {
                delegate.setDisplayScaleMode(mode)
            }
        } label: {
            HStack(spacing: 4) {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? .white : (isLocked ? .secondary : .primary))
            .background(isSelected ? SDTheme.accent : SDTheme.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Tab 2: Device Pairing

private struct PairingSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var now = Date()
    @State private var copiedHint = false
    @State private var liveSunshineDevices: [SunshineRecognizedDevice]?
    @State private var isPollingSunshineDevices = false
    @State private var deviceActionFeedback: String?
    @State private var pendingRemoval: DeviceRemoval?

    private enum DeviceRemoval {
        case companion(PairedClientSummary)
        case moonlight(name: String, id: String)

        var name: String {
            switch self {
            case .companion(let client): return client.clientName
            case .moonlight(let name, _): return name
            }
        }

        var id: String {
            switch self {
            case .companion(let client): return client.id
            case .moonlight(_, let id): return id
            }
        }
    }
    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    private var primaryCandidate: CandidateNetworkAddress? {
        model.syncState.candidateAddresses.first
    }

    private var pairingURI: String? {
        guard let candidate = primaryCandidate, let pin = model.syncState.activePin else { return nil }
        return NetworkAddressDiscovery.buildPairingURI(
            host: candidate.address,
            port: model.syncState.listenPort,
            pin: pin,
            certSHA256: model.syncState.certSHA256
        )
    }

    private var sunshineDevices: [SunshineRecognizedDevice] {
        liveSunshineDevices ?? model.diagnostics.configAudit.recognizedDevices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("Device Pairing", zh: "设备配对"))
                .font(.system(size: 17, weight: .semibold))

            // Path A: Any Moonlight Device (4-digit Sunshine PIN, zero WebUI)
            SunshinePinApprovalCard(model: model, delegate: delegate, compact: true) {
                refreshSunshineClientsIfNeeded(force: true)
            }

            // Path B: Windows Companion (Free Bonus) — 6-digit PIN & QR
            VStack(alignment: .leading, spacing: 8) {
                Text(t("Windows Companion (Free Bonus)", zh: "Windows 免费伴侣配对"))
                    .font(.system(size: 13, weight: .semibold))

                SDSurfaceGroup {
                    HStack(alignment: .center, spacing: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(t("6-Digit One-Time Pairing Code", zh: "6 位一次性配对码"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)

                            Text(formattedPin(model.syncState.activePin))
                                .font(.system(size: 28, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .tracking(3)

                            HStack(spacing: 10) {
                                Text(countdownText)
                                    .font(.system(size: 11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Button(t("Refresh Code", zh: "刷新配对码")) {
                                    delegate.refreshPairingPin()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SDTheme.accent)
                            }

                            if let uri = pairingURI {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(uri, forType: .string)
                                    copiedHint = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                        copiedHint = false
                                    }
                                } label: {
                                    Label(
                                        copiedHint
                                            ? t("Copied Pairing Link", zh: "已复制一键配对口令")
                                            : t("Copy Pairing Link", zh: "复制一键配对口令"),
                                        systemImage: copiedHint ? "checkmark" : "link"
                                    )
                                    .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(SDTheme.accent)
                                .controlSize(.small)
                            }
                        }

                        Spacer()

                        if let uri = pairingURI, let qr = SDQRCodeGenerator.makeImage(from: uri, size: 120) {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 120, height: 120)
                                .padding(8)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(16)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(t("Authorized SunDeck Companions", zh: "已授权的 SunDeck 伴侣"))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button(t("Refresh", zh: "刷新")) {
                        delegate.refreshDiagnostics()
                        delegate.refreshSyncState()
                        refreshSunshineClientsIfNeeded(force: true)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SDTheme.accent)
                }

                let companions = model.syncState.pairedClients
                if companions.isEmpty {
                    noDevices(t("No companions authorized.", zh: "尚未授权伴侣。"))
                } else {
                    SDSurfaceGroup {
                        ForEach(Array(companions.enumerated()), id: \.element.id) { index, client in
                            if index > 0 { SDDivider() }
                            let online = model.syncState.connectedClientIds.contains(client.id)
                            pairedDeviceRow(
                                name: client.clientName, id: client.id,
                                status: online ? t("Connected", zh: "已连接") : t("Offline", zh: "离线"),
                                action: t("Revoke Access", zh: "撤销授权"), removal: .companion(client))
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Sunshine Screen Pairings", zh: "Sunshine 画面配对"))
                    .font(.system(size: 13, weight: .semibold))

                if sunshineDevices.isEmpty {
                    noDevices(t("No Moonlight pairings found.", zh: "尚未找到 Moonlight 画面配对。"))
                } else {
                    SDSurfaceGroup {
                        ForEach(Array(sunshineDevices.enumerated()), id: \.offset) { index, device in
                            if index > 0 { SDDivider() }
                            pairedDeviceRow(
                                name: device.name, id: device.uuid,
                                status: t("Moonlight", zh: "Moonlight"),
                                action: t("Remove Pairing", zh: "移除配对"),
                                removal: device.uuid.map { .moonlight(name: device.name, id: $0) })
                        }
                    }
                }

                if let deviceActionFeedback {
                    Text(deviceActionFeedback)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alert(t("Remove Device Access?", zh: "移除此设备的访问权限？"), isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { removal in
            Button(t("Cancel", zh: "取消"), role: .cancel) {}
            Button(t("Remove", zh: "移除"), role: .destructive) { removeDevice(removal) }
        } message: { removal in
            Text(removalNotice(removal))
        }
        .onAppear {
            delegate.refreshSyncState()
            if model.syncState.activePin == nil && model.syncState.pairingLockedUntil == nil {
                delegate.refreshPairingPin()
            }
            refreshSunshineClientsIfNeeded(force: true)
        }
        .onReceive(timer) { tick in
            now = tick
            if model.syncState.activePin == nil && model.syncState.pairingLockedUntil == nil {
                delegate.refreshPairingPin()
            }
            if Int(tick.timeIntervalSinceReferenceDate) % 3 == 0 {
                refreshSunshineClientsIfNeeded(force: false)
            }
        }
    }

    private func noDevices(_ message: String) -> some View {
        SDSurfaceGroup {
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(14)
        }
    }

    private func pairedDeviceRow(
        name: String, id: String?, status: String, action: String, removal: DeviceRemoval?
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let id {
                    Text(id)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if let removal {
                Button(action) { pendingRemoval = removal }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SDTheme.danger)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func removalNotice(_ removal: DeviceRemoval) -> String {
        let impact: String
        switch removal {
        case .companion:
            impact = t(
                "Disconnects this companion and stops its file and clipboard access. Sunshine screen pairing stays available.",
                zh: "将断开此伴侣并停止其文件及剪贴板访问。Sunshine 画面配对仍可使用。")
        case .moonlight:
            impact = t(
                "Removes Sunshine authorization for this Moonlight device. SunDeck companion authorization stays available.",
                zh: "将移除此 Moonlight 设备的 Sunshine 画面配对。SunDeck 伴侣授权仍可使用。")
        }
        return "\(removal.name)\n\(removal.id)\n\n\(impact)"
    }

    private func removeDevice(_ removal: DeviceRemoval) {
        deviceActionFeedback = nil
        switch removal {
        case .companion(let client):
            delegate.revokePairedClient(clientId: client.id)
        case .moonlight(let name, let id):
            Task { @MainActor in
                switch await delegate.sunshineAPIClient.unpairClient(uuid: id) {
                case .failure(let error):
                    deviceActionFeedback = error.error.message
                case .success:
                    deviceActionFeedback = t("Removed \(name) from Sunshine.", zh: "已从 Sunshine 移除「\(name)」。")
                }
                delegate.refreshDiagnostics()
                refreshSunshineClientsIfNeeded(force: true)
            }
        }
    }

    private func refreshSunshineClientsIfNeeded(force: Bool) {
        guard !isPollingSunshineDevices else { return }
        guard model.diagnostics.sunshine.isRunning else {
            if force { liveSunshineDevices = nil }
            return
        }
        isPollingSunshineDevices = true
        Task { @MainActor in
            defer { isPollingSunshineDevices = false }
            if case .success(let devices) = await delegate.sunshineAPIClient.listPairedClients() {
                if liveSunshineDevices != devices {
                    liveSunshineDevices = devices
                }
            }
        }
    }

    private func formattedPin(_ pin: String?) -> String {
        guard let pin, pin.count == 6 else { return "------" }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    private var countdownText: String {
        guard let exp = model.syncState.pinExpiresAt else { return t("Generating…", zh: "等待生成") }
        let remain = max(0, Int(exp.timeIntervalSince(now)))
        let mm = remain / 60
        let ss = String(format: "%02d", remain % 60)
        return t("Refreshes in \(mm):\(ss)", zh: "\(mm):\(ss) 后自动刷新")
    }
}

// MARK: - Tab 3: Input & Keymap

private struct InputSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("Keymap & Input", zh: "键位与输入"))
                .font(.system(size: 17, weight: .semibold))

            if !model.inputState.accessibilityTrusted {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SDTheme.warning)
                    Text(t("Grant Accessibility permission to enable seamless keymapping", zh: "需要开启“辅助功能”权限以启用键盘顺手转换"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Button(t("Open Settings", zh: "前往开启")) {
                        delegate.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(SDTheme.warning.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            SDSurfaceGroup {
                modeRow(
                    title: t("Windows Shortcuts (Ctrl ↔ ⌘)", zh: "Windows 办公快捷键 (Ctrl ↔ ⌘)"),
                    subtitle: t("Use Ctrl+C/V to copy & paste and Alt+Tab to switch macOS apps", zh: "Ctrl+C/V 直接复制粘贴，Alt+Tab 切换 macOS 应用"),
                    mode: .uuOffice
                )
                SDDivider()
                modeRow(
                    title: t("Mac Physical Layout", zh: "Mac 键盘手感"),
                    subtitle: t("Map Alt to Command to match a physical Mac keyboard", zh: "Alt 作为 Command，贴近 Mac 物理布局"),
                    mode: .macPhysical
                )
                SDDivider()
                modeRow(
                    title: t("Direct Passthrough", zh: "原始直通"),
                    subtitle: t("No key remapping — best for games or troubleshooting", zh: "不做转换，适合游戏或排查按键"),
                    mode: .bypass
                )
            }

            SDSurfaceGroup {
                toggleRow(
                    title: t("Pause Keymap Remapping", zh: "暂停键位转换"),
                    subtitle: t("Press Ctrl+Alt+P anytime to pause or resume", zh: "快捷键 Ctrl+Alt+P 随时暂停或恢复"),
                    isOn: Binding(
                        get: { model.inputState.isPaused },
                        set: { _ in delegate.togglePauseInput() }
                    )
                )
                SDDivider()
                toggleRow(
                    title: t("Keep Raw Ctrl in Terminals", zh: "终端应用自动保留原始 Ctrl"),
                    subtitle: t("Preserve Ctrl+C interrupt in Terminal / iTerm2 / Warp / Ghostty", zh: "在 Terminal / iTerm2 等终端中保留 Ctrl+C 中断命令"),
                    isOn: Binding(
                        get: { model.inputState.terminalBypassEnabled },
                        set: { _ in delegate.toggleTerminalBypass() }
                    )
                )
                SDDivider()
                toggleRow(
                    title: t("Prevent Remote Cursor Hiding", zh: "防止远程鼠标光标消失"),
                    subtitle: t("Keep the macOS cursor visible on headless Macs and display switches", zh: "无头 Mac 或切屏移动鼠标时自动保持光标可见"),
                    isOn: Binding(
                        get: { model.inputState.cursorGuardEnabled },
                        set: { _ in delegate.toggleCursorGuard() }
                    )
                )
            }

            Text(t("Shortcuts: Ctrl+Alt+K cycle keymap mode · Ctrl+Alt+P pause/resume", zh: "快捷键：Ctrl+Alt+K 切换键位模式 · Ctrl+Alt+P 暂停/恢复"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private func modeRow(title: String, subtitle: String, mode: MacKeymapMode) -> some View {
        let selected = model.inputState.activeMode == mode
        let locked = (mode == .uuOffice && !model.licenseState.entitlements.uuOfficeKeymap)
        return Button {
            if !locked { delegate.setKeymapMode(mode) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? SDTheme.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        if locked {
                            Text(t("Locked", zh: "需激活"))
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(SDTheme.warning.opacity(0.16))
                                .foregroundStyle(SDTheme.warning)
                                .clipShape(Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(14)
    }
}

// MARK: - Tab 4: Files & Clipboard

private struct FilesClipboardSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("Files & Clipboard", zh: "文件与剪贴板"))
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("SunDeck Inbox Folder", zh: "SunDeck 接收文件夹"))
                            .font(.system(size: 13, weight: .medium))
                        Text(model.syncState.inboxPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(t("Open Folder", zh: "打开文件夹")) {
                        delegate.openInboxFolder()
                    }
                    .controlSize(.small)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Bidirectional Clipboard Sync", zh: "双向剪贴板同步"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Sync text and screenshots with the confirmed companion. If the session is unknown, reconnect from the companion to verify it.",
                               zh: "仅与已确认的伴侣同步文本与截图。会话归属不明时，请在伴侣端重新连接以核实。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.syncState.clipboardSyncEnabled },
                        set: { _ in delegate.toggleClipboardSync() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Screen-Edge Quick File Drop Strip", zh: "屏幕边缘快速发文件条"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Show a subtle drag-and-drop edge strip when Windows is connected", zh: "连接 Windows 时在屏幕边缘展示可拖放文件的隐身小条"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.fileDropDockEnabled },
                        set: { _ in delegate.toggleFileDropDock() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)
            }

            if !model.syncState.recentFiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Recently Received Files", zh: "最近接收文件"))
                        .font(.system(size: 13, weight: .semibold))
                    SDSurfaceGroup {
                        ForEach(Array(model.syncState.recentFiles.prefix(5).enumerated()), id: \.element.id) { idx, record in
                            if idx > 0 { SDDivider() }
                            HStack {
                                Text(record.savedName)
                                    .font(.system(size: 12.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(record.sizeBytes), countStyle: .file))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Button(t("Reveal", zh: "定位")) {
                                    delegate.revealReceivedFile(record)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SDTheme.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Tab 5: License

private struct LicenseSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var licenseInput = ""
    @State private var feedback: String?
    @State private var isError = false

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    private var statusTitle: String {
        switch model.licenseState.trialState {
        case .licensed:
            return t("SunDeck Lifetime License", zh: "SunDeck 永久授权")
        case .active(let daysRemaining, _):
            return t("7-Day Full Trial (\(daysRemaining)d left)", zh: "7 天全功能试用中（剩余 \(daysRemaining) 天）")
        case .reminder(let daysRemaining, _):
            return t("Trial Ending Soon (\(daysRemaining)d left)", zh: "试用即将到期（剩余 \(daysRemaining) 天）")
        case .expired:
            return t("7-Day Trial Ended", zh: "7 天试用已结束")
        }
    }

    private var statusIconName: String {
        switch model.licenseState.trialState {
        case .licensed:
            return "checkmark.seal.fill"
        case .active, .reminder:
            return "clock.badge.checkmark"
        case .expired:
            return "exclamationmark.triangle"
        }
    }

    private var statusIconColor: Color {
        switch model.licenseState.trialState {
        case .licensed:
            return SDTheme.success
        case .active:
            return SDTheme.accent
        case .reminder, .expired:
            return SDTheme.warning
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("License", zh: "授权"))
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack(spacing: 12) {
                    Image(systemName: statusIconName)
                        .font(.system(size: 22))
                        .foregroundStyle(statusIconColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusTitle)
                            .font(.system(size: 14, weight: .semibold))
                        Text(model.licenseState.statusSummaryText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(16)
            }

            if case .reminder(let daysRemaining, _) = model.licenseState.trialState {
                SDSurfaceGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(t(
                            "Enjoying SunDeck? \(daysRemaining) day\(daysRemaining == 1 ? "" : "s") left in your trial.",
                            zh: "喜欢 SunDeck 吗？你的全功能试用还剩 \(daysRemaining) 天。"
                        ))
                        .font(.system(size: 12.5, weight: .semibold))
                        Text(t(
                            "Unlock lifetime offline access with a one-time $19 Early Bird purchase (regular $29) — no subscription, no account, includes the free Windows Companion.",
                            zh: "早鸟买断仅需 $19（原价 $29 / ¥68）即可永久离线解锁，无订阅、零账号、免费附赠 Windows 生产力伴侣。"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    .padding(14)
                }
            }

            if model.licenseState.trialState.isExpired {
                SDSurfaceGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(t(
                            "Virtual display creation, keymap remapping, and Windows sync are paused. Your Sunshine configuration is never locked — restore your original backup or uninstall cleanly anytime.",
                            zh: "虚拟屏创建、键位映射与同步服务已暂停；SunDeck 绝不会锁死或破坏您的 Sunshine 配置，您可随时一键还原原始配置或无痛卸载。"
                        ))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                        if model.diagnostics.configAudit.backupExists {
                            Button(t(
                                "Restore Original Sunshine Config (sunshine.conf.bak)",
                                zh: "一键还原 Sunshine 原配置 (sunshine.conf.bak)"
                            )) {
                                do {
                                    try delegate.restoreSunshineBackup()
                                    feedback = t("Restored original Sunshine configuration.", zh: "已还原 Sunshine 原始配置。")
                                    isError = false
                                } catch {
                                    feedback = t("Restore failed: \(error.localizedDescription)", zh: "还原失败：\(error.localizedDescription)")
                                    isError = true
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(16)
                }
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("Offline License Key", zh: "离线激活码"))
                        .font(.system(size: 13, weight: .medium))
                    TextField(t("Paste SUNDECK1... license key", zh: "粘贴 SUNDECK1... 激活码"), text: $licenseInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))

                    HStack(spacing: 10) {
                        Button(t("Activate", zh: "激活")) {
                            let res = delegate.importLicenseKey(licenseInput)
                            switch res {
                            case .activated:
                                licenseInput = ""
                                feedback = t(
                                    "Host Pro is active on this Mac.",
                                    zh: "此 Mac 已激活 Host Pro。"
                                )
                                isError = false
                            case .storageFailed:
                                feedback = t("Could not save license. Check disk access and retry.", zh: "无法保存授权，请检查磁盘权限后重试。")
                                isError = true
                            case .rejected(let reason):
                                feedback = t("Activation failed: \(reason)", zh: "激活失败：\(reason)")
                                isError = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SDTheme.accent)
                        .controlSize(.small)
                        .disabled(licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if model.licenseState.hasStoredKey {
                            Button(t("Remove Local License", zh: "移除本地授权")) {
                                delegate.clearLicense()
                                feedback = t("Local license removed.", zh: "已移除本地授权。")
                                isError = false
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.danger)
                        }
                    }

                    if let feedback {
                        Text(feedback)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isError ? SDTheme.danger : SDTheme.success)
                    }
                }
                .padding(16)
            }
        }
    }
}

// MARK: - Tab 6: Advanced & Diagnostics (Collapsed by Default)

private struct AdvancedDiagnosticsSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var showNetworkDetails = false
    @State private var showSunshineDiagnostics = false
    @State private var showMaintenance = false
    @State private var actionFeedback: String?

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(t("Advanced & Diagnostics", zh: "高级与诊断"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("v\(SunDeckVersion.current)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text(t("These options are for troubleshooting or custom network setups. Daily use requires no changes.", zh: "以下选项仅用于排障或高级网络环境配置，日常使用无需修改。"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            SDSurfaceGroup {
                DisclosureGroup(t("Network Service & Certificate Fingerprint", zh: "网络服务与证书指纹"), isExpanded: $showNetworkDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(t("Sync Port", zh: "同步端口"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(model.syncState.listenPort)")
                                .font(.system(size: 12, design: .monospaced))
                            Button(t("Switch to \(SyncProtocolConstants.fallbackPort)", zh: "切换备用 \(SyncProtocolConstants.fallbackPort)")) {
                                let target: UInt16 = model.syncState.listenPort == SyncProtocolConstants.defaultPort
                                    ? SyncProtocolConstants.fallbackPort
                                    : SyncProtocolConstants.defaultPort
                                delegate.changeSyncPort(target)
                            }
                            .controlSize(.mini)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(t("TLS Certificate Fingerprint (SHA-256)", zh: "TLS 证书指纹 (SHA-256)"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            HStack {
                                Text(model.syncState.certSHA256)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(t("Copy", zh: "复制")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(model.syncState.certSHA256, forType: .string)
                                    actionFeedback = t("Certificate fingerprint copied.", zh: "已复制证书指纹。")
                                }
                                .controlSize(.mini)
                            }
                        }

                        if !model.syncState.candidateAddresses.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t("Available Local Addresses", zh: "本机可用地址"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                ForEach(model.syncState.candidateAddresses) { addr in
                                    Text("\(addr.interfaceName) · \(addr.address) (\(addr.kind.displayLabel))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(14)

                SDDivider()

                DisclosureGroup(t("Sunshine Diagnostics & Version", zh: "Sunshine 运行诊断与版本"), isExpanded: $showSunshineDiagnostics) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(t("Installed Version", zh: "当前版本"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(model.diagnostics.sunshine.detectedVersion ?? (model.diagnostics.sunshine.installed
                                ? t("Detected (version unknown)", zh: "已安装（版本未知）")
                                : t("Not installed", zh: "未安装")))
                                .font(.system(size: 11.5, design: .monospaced))
                        }

                        HStack {
                            Text("ping_timeout")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(model.diagnostics.configAudit.currentPingTimeout.map { "\($0) ms" }
                                ?? t("Not set (apply preset for \(SunshineConfigManager.recommendedPingTimeoutMs) ms)", zh: "未设置（应用预设将写入 \(SunshineConfigManager.recommendedPingTimeoutMs) ms）"))
                                .font(.system(size: 11.5, design: .monospaced))
                        }

                        if let hint = SunshineVersionAdvisor.evaluateUpdateHint(
                            installed: model.diagnostics.sunshine.installed,
                            detectedVersion: model.diagnostics.sunshine.detectedVersion,
                            language: lang
                        ) {
                            switch hint {
                            case .upToDate(let version):
                                Text(t(
                                    "Official Sunshine v\(version) is up to date for IPv6 and weak-network streaming.",
                                    zh: "官方 Sunshine v\(version) 已适配 IPv6 与弱网抗断流。"
                                ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(SDTheme.success)
                            case .updateRecommended(_, let message, let releaseURL),
                                 .checkRecommended(let message, let releaseURL):
                                Text(message)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Button(t("Open Official Sunshine Releases", zh: "打开官方 Sunshine 发布页")) {
                                    NSWorkspace.shared.open(releaseURL)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(14)

                SDDivider()

                DisclosureGroup(t("Maintenance, Config Rollback & Logs", zh: "维护、配置回滚与日志"), isExpanded: $showMaintenance) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Button(t("Re-run Setup Wizard", zh: "重新运行配置向导")) {
                                delegate.openOnboardingWindow(initialStep: .intent)
                            }
                            .controlSize(.small)

                            Button(t("Restore Sunshine Config Backup", zh: "还原原画面配置备份")) {
                                do {
                                    try delegate.restoreSunshineBackup()
                                    actionFeedback = t("Restored original Sunshine config from backup.", zh: "已从备份还原配置。")
                                } catch {
                                    actionFeedback = t("Restore failed: \(error.localizedDescription)", zh: "还原失败：\(error.localizedDescription)")
                                }
                            }
                            .controlSize(.small)
                            .disabled(!model.diagnostics.configAudit.backupExists)
                        }

                        HStack(spacing: 8) {
                            Button(t("Reset Virtual Display", zh: "重置虚拟屏")) {
                                delegate.destroyVirtualDisplay()
                                actionFeedback = t("Sent virtual display reset command.", zh: "已发送虚拟屏重置指令。")
                            }
                            .controlSize(.small)
                            .disabled(model.displayState.activeDisplayId == nil)

                            Button(t("Restart Keymap Engine", zh: "重启键盘引擎")) {
                                delegate.retryInputInterceptor()
                                actionFeedback = t("Attempted to restart keymap engine.", zh: "已尝试重启键盘引擎。")
                            }
                            .controlSize(.small)

                            Button(t("Open Logs Folder", zh: "打开日志文件夹")) {
                                delegate.openLogsFolder()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(14)
            }

            if let actionFeedback {
                Text(actionFeedback)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
