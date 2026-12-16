import AppKit
import Combine
import SunDeckCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case pairing
    case preferences
    case license

    var id: String { rawValue }

    func title(language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .general: return SunDeckL10n.t("Engine Overview", zh: "引擎概览", language: language)
        case .pairing: return SunDeckL10n.t("Devices & Security", zh: "设备与安全", language: language)
        case .preferences: return SunDeckL10n.t("Mac Preferences", zh: "本机偏好", language: language)
        case .license: return SunDeckL10n.t("License & Diagnostics", zh: "授权与诊断", language: language)
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "rectangle.grid.2x2"
        case .pairing: return "shield"
        case .preferences: return "slider.horizontal.3"
        case .license: return "checkmark.seal"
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
        let windowTitle = SunDeckL10n.t("SunDeck · Engine Hub", zh: "SunDeck · 引擎中枢", language: lang)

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
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.contentMinSize = NSSize(width: 680, height: 500)
        win.setContentSize(NSSize(width: 760, height: 540))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func updateTitle(language: SunDeckResolvedLanguage) {
        window?.title = SunDeckL10n.t("SunDeck · Engine Hub", zh: "SunDeck · 引擎中枢", language: language)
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
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(model.hostName, systemImage: "macwindow")
                        .font(.headline)
                        .lineLimit(2)
                        .help(model.hostName)
                    Text(model.hostEntitlementLabel)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)

                List(SettingsTab.allCases, selection: $navState.selectedTab) { tab in
                    Label(tab.title(language: lang), systemImage: tab.systemImage)
                        .tag(tab)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)

                HostActivityView(model: model, delegate: delegate)
                    .padding(.horizontal, 14)
            }
            .padding(.vertical, 16)
            .frame(width: 220)
            .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(navState.selectedTab.title(language: lang))
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    detailContent
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(navState.selectedTab)
            .background(SDTheme.canvas)
        }
        .frame(minWidth: 680, minHeight: 500)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch navState.selectedTab {
        case .general:
            EngineOverviewView(model: model, delegate: delegate, select: { navState.selectedTab = $0 })
        case .pairing:
            PairingSettingsView(model: model, delegate: delegate)
        case .preferences:
            MacPreferencesView(model: model, delegate: delegate)
        case .license:
            LicenseSettingsView(model: model, delegate: delegate)
            DisclosureGroup(SunDeckL10n.t("Advanced & Diagnostics", zh: "高级与诊断", language: lang)) {
                AdvancedDiagnosticsSettingsView(model: model, delegate: delegate)
                    .padding(.top, 8)
            }
        }
    }
}

// MARK: - Mac preferences

private struct MacPreferencesView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
                    Picker(t("Language", zh: "界面语言"), selection: Binding(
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
                    Picker(t("Appearance", zh: "外观"), selection: Binding(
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
                    Toggle(t("Launch at Login", zh: "登录时启动"), isOn: Binding(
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
                        Text(t("Keep awake when idle", zh: "空闲时保持唤醒"))
                            .font(.system(size: 13, weight: .medium))
                        Text(t("Keep the system awake between sessions", zh: "两次会话之间保持系统唤醒"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(t("Keep awake when idle", zh: "空闲时保持唤醒"), isOn: Binding(
                        get: { model.powerState.idleKeepAwakeEnabled },
                        set: { _ in delegate.toggleIdleKeepAwake() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(t("Keep Ctrl in terminals", zh: "终端保留 Ctrl"), isOn: Binding(
                        get: { model.inputState.terminalBypassEnabled },
                        set: { _ in delegate.toggleTerminalBypass() }
                    ))
                    Toggle(t("Keep the remote pointer visible", zh: "远程指针可见性保护"), isOn: Binding(
                        get: { model.inputState.cursorGuardEnabled },
                        set: { _ in delegate.toggleCursorGuard() }
                    ))
                }
                .toggleStyle(.switch)
                .disabled(!model.licenseState.entitlements.keymapEnabled)
                .padding(14)
            }
            RemoteShortcutHint(language: lang)
        }
    }

    private func appearanceLabel(_ pref: SunDeckAppearancePreference) -> String {
        switch pref {
        case .system: return t("System", zh: "跟随系统")
        case .light: return t("Light", zh: "浅色")
        case .dark: return t("Dark", zh: "深色")
        }
    }
}

private struct PairingSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var addingDevice = false
    @State private var pairingDevice: ConnectionDevice = .windows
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

    private var sunshineDevices: [SunshineRecognizedDevice] {
        liveSunshineDevices ?? model.diagnostics.configAudit.recognizedDevices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t(
                "Manage companion permissions and Sunshine screen pairing separately.",
                zh: "分别管理伴侣权限和 Sunshine 画面配对。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)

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

            SharedFolderSettingsView(model: model, delegate: delegate)

            Button(t("Add device…", zh: "添加设备…")) {
                pairingDevice = .windows
                addingDevice = true
            }
            Button(t("Approve Moonlight code…", zh: "审批 Moonlight 配对码…")) {
                pairingDevice = .iPad
                addingDevice = true
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("Lock Mac after a stream ends", zh: "画面结束时锁定 Mac"))
                        .font(.callout.weight(.semibold))
                    Text(t(
                        "Unavailable until this host can verify the last stream ended normally.",
                        zh: "此基座能确认最后一路串流正常结束后，才可使用自动锁屏。"
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    if model.syncState.remoteDataPaused {
                        Button(t("Resume remote data", zh: "恢复远程数据")) { delegate.resumeRemoteData() }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $addingDevice) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("Add device", zh: "添加设备")).font(.title2.weight(.semibold))
                    ConnectionDevicePicker(device: $pairingDevice, language: lang)
                    if pairingDevice == .windows {
                        WindowsPairingCodeView(model: model, delegate: delegate)
                    } else {
                        SunshinePinApprovalCard(model: model, delegate: delegate, compact: true, focusesPIN: true) {
                            refreshSunshineClientsIfNeeded(force: true)
                        }
                    }
                    Button(t("Done", zh: "完成")) { addingDevice = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(18)
                .frame(width: 450)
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
            refreshSunshineClientsIfNeeded(force: true)
        }
        .onReceive(timer) { tick in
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

}

// MARK: - License and diagnostics

private struct LicenseSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var licenseInput = ""
    @State private var feedback: String?
    @State private var showActivation = false

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    private var expiresAt: Date? {
        if model.licenseState.isPro, let expiry = model.licenseState.payload?.expiresAt {
            return Date(timeIntervalSince1970: TimeInterval(expiry))
        }
        return model.licenseState.trialState.firstLaunchAt.map {
            $0.addingTimeInterval(Double(TrialState.trialDurationDays) * TrialState.secondsPerDay)
        }
    }

    var body: some View {
        SDSurfaceGroup {
            VStack(alignment: .leading, spacing: 10) {
                Label(model.hostEntitlementLabel, systemImage: "checkmark.seal")
                    .font(.headline)

                if let expiresAt {
                    Text(model.licenseState.trialState.isExpired
                         ? t("Expired on \(expiresAt.formatted())", zh: "已于 \(expiresAt.formatted()) 到期")
                         : t("Valid until \(expiresAt.formatted())", zh: "有效期至 \(expiresAt.formatted())"))
                        .foregroundStyle(.secondary)
                }

                if model.licenseState.trialState.isExpired {
                    Text(t(
                        "Pairings are still available. Activate this Mac here or from its paired Windows controller. Sunshine’s existing video route remains available.",
                        zh: "配对仍可使用。可在此处或通过已配对的 Windows 控制伴侣激活这台 Mac。Sunshine 原有的画面连接仍可使用。"
                    ))
                    .font(.callout)
                }

                if !model.licenseState.isPro {
                    Link(t("Get Host Pro", zh: "购买 Host Pro"), destination: URL(string: "https://sundeck.app")!)
                    DisclosureGroup(t("I have an activation code", zh: "我已有激活码"), isExpanded: $showActivation) {
                        SecureField(t("Paste activation code", zh: "粘贴激活码"), text: $licenseInput)
                            .textFieldStyle(.roundedBorder)
                            .padding(.vertical, 6)
                            .onSubmit(activate)
                        Button(t("Activate this Mac", zh: "激活这台 Mac"), action: activate)
                            .buttonStyle(.borderedProminent)
                            .disabled(licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let feedback { Text(feedback).font(.callout) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func activate() {
        guard !licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch delegate.importLicenseKey(licenseInput) {
        case .activated:
            licenseInput = ""
            showActivation = false
            feedback = t("Host Pro is active on this Mac.", zh: "这台 Mac 已激活 Host Pro。")
        case .storageFailed:
            feedback = t("Could not save the license. Check disk access and retry.", zh: "无法保存授权，请检查磁盘权限后重试。")
        case .rejected:
            feedback = t("This code could not be activated. Check the code and retry.", zh: "无法激活此激活码，请检查后重试。")
        }
    }
}

private struct AdvancedDiagnosticsSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var showNetworkDetails = false
    @State private var showSunshineDiagnostics = false
    @State private var showMaintenance = false
    @State private var confirmRestore = false
    @State private var confirmReset = false
    @State private var actionFeedback: String?

    private var lang: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("SunDeck \(SunDeckVersion.current)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(t("Resume setup…", zh: "继续配置向导…")) { delegate.openOnboardingWindow() }
                    .controlSize(.small)
            }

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
                        Button(t("Restart setup from the beginning…", zh: "从头打开配置向导…")) {
                            delegate.openOnboardingWindow(initialStep: .intent)
                        }

                        Button(t("Restore Sunshine configuration…", zh: "恢复 Sunshine 配置…")) {
                            confirmRestore = true
                        }
                        .disabled(!model.diagnostics.configAudit.backupExists)
                        .alert(t("Restore the Sunshine backup?", zh: "恢复 Sunshine 备份？"), isPresented: $confirmRestore) {
                            Button(t("Cancel", zh: "取消"), role: .cancel) {}
                            Button(t("Restore", zh: "恢复"), role: .destructive) {
                                do {
                                    try delegate.restoreSunshineBackup()
                                    actionFeedback = t("Restored Sunshine configuration from backup.", zh: "已从备份恢复 Sunshine 配置。")
                                } catch {
                                    actionFeedback = t("Restore failed. Check the log preview and retry.", zh: "恢复失败。请检查日志预览后重试。")
                                }
                            }
                        } message: {
                            Text(t(
                                "Settings changed after the backup was made will be replaced. Make sure you can reach this Mac locally before restoring.",
                                zh: "备份之后修改的设置将被覆盖。恢复前请确保可以在本机操作这台 Mac。"
                            ))
                        }

                        Button(t("Reset virtual display…", zh: "重置虚拟屏…")) { confirmReset = true }
                            .disabled(model.displayState.activeDisplayId == nil)
                            .alert(t("Reset the virtual display?", zh: "重置虚拟屏？"), isPresented: $confirmReset) {
                                Button(t("Cancel", zh: "取消"), role: .cancel) {}
                                Button(t("Reset", zh: "重置"), role: .destructive) {
                                    delegate.destroyVirtualDisplay()
                                    actionFeedback = t("Display reset requested. Check the picture on your client.", zh: "已请求重置显示。请在客户端检查画面。")
                                }
                            } message: {
                                Text(t("The current picture may be interrupted.", zh: "当前画面可能会中断。"))
                            }

                        Button(t("Restart keymap engine", zh: "重启键盘引擎")) {
                            delegate.retryInputInterceptor()
                            actionFeedback = t("Keymap engine restart requested.", zh: "已请求重启键盘引擎。")
                        }
                        Button(t("Preview redacted logs…", zh: "预览脱敏日志…")) { delegate.openHostHelp(.logs) }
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
