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

    @Namespace private var sidebarNavNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    var body: some View {
        HStack(spacing: 0) {
            // Prototype A Native Split Sidebar (224pt)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    SDIconBadge(systemImage: "externaldrive.fill", solidBrand: true, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.hostName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(SDTheme.ink)
                            .lineLimit(2)
                        Text(model.hostEntitlementLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.inkMuted)
                            .lineLimit(1)
                    }
                }
                .help(model.hostName)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SettingsTab.allCases) { tab in
                        let selected = navState.selectedTab == tab
                        Button {
                            withAnimation(reduceMotion ? nil : SDTheme.spring) {
                                navState.selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: tab.systemImage)
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(width: 18)
                                Text(tab.title(language: lang))
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                            }
                            .foregroundStyle(selected ? SDTheme.ink : SDTheme.inkSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous)
                                        .fill(SDTheme.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous)
                                                .stroke(SDTheme.borderDefault, lineWidth: 1)
                                        )
                                        .shadow(color: SDTheme.shadowCard, radius: 3, y: 1)
                                        .matchedGeometryEffect(id: "sidebar-active-tab", in: sidebarNavNamespace)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .animation(reduceMotion ? nil : SDTheme.spring, value: navState.selectedTab)

                Spacer(minLength: 8)

                HostActivityView(model: model, delegate: delegate)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 18)
            .frame(width: 224)
            .frame(maxHeight: .infinity)
            .background(SDTheme.subtle)

            Rectangle()
                .fill(SDTheme.borderSubtle)
                .frame(width: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(detailTitle)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(SDTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    detailContent
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(navState.selectedTab)
            .background(SDTheme.canvas)
        }
        .frame(minWidth: 680, minHeight: 500)
    }

    private var detailTitle: String {
        guard navState.selectedTab == .general else {
            return navState.selectedTab.title(language: lang)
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
                return t("Unable to verify Sunshine status", zh: "无法确认 Sunshine 状态")
            }
            switch sync.operationState {
            case .restarting:
                return t("Synchronizing Sunshine…", zh: "正在同步重启 Sunshine…")
            case .restartUnverified:
                return t("Confirm Sunshine restart status", zh: "Sunshine 重启结果待确认")
            case .restartFailed:
                return t("Sunshine sync restart failed", zh: "Sunshine 同步重启失败")
            case .idle:
                break
            }
            if sync.alignment == .sunshineOlderThanDisplay {
                return t("Restart Sunshine to align display", zh: "需要同步重启 Sunshine")
            }
            if sync.alignment == .sunshineNotRunning {
                return t("Sunshine is not running", zh: "Sunshine 未运行")
            }
        }
        if model.syncState.remoteDataPaused || (model.shouldCheckVideo && !model.showsVideoActivity) {
            return t("Confirm remote picture status", zh: "请确认远程画面状态")
        }
        if model.licenseState.trialState.isExpired {
            return t("Trial ended", zh: "试用已结束")
        }
        if model.showsVideoActivity {
            return t("Remote session active", zh: "远程工作中")
        }
        if model.syncState.pairedClients.isEmpty && model.diagnostics.configAudit.recognizedDevices.isEmpty {
            return t("Connect your first device", zh: "连接第一台设备")
        }
        return t("This Mac is ready", zh: "这台 Mac 已就绪")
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
            SDSurfaceGroup {
                DisclosureGroup(t("Advanced & Diagnostics", zh: "高级与诊断")) {
                    AdvancedDiagnosticsSettingsView(model: model, delegate: delegate)
                        .padding(.top, 10)
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(SDTheme.ink)
                .padding(14)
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
        VStack(alignment: .leading, spacing: 16) {
            SDSurfaceGroup {
                preferenceSwitchRow(
                    title: t("Launch at Login", zh: "登录时启动"),
                    subtitle: t("Start SunDeck silently in the menu bar", zh: "开机后在菜单栏静默运行"),
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { delegate.setLaunchAtLogin($0) }
                    )
                )

                SDDivider()

                preferenceSwitchRow(
                    title: t("Keep awake when idle", zh: "空闲时保持唤醒"),
                    subtitle: t("Keep the Mac awake between sessions (uses more power)", zh: "两次会话之间保持唤醒（可能增加耗电）"),
                    isOn: Binding(
                        get: { model.powerState.idleKeepAwakeEnabled },
                        set: { _ in delegate.toggleIdleKeepAwake() }
                    )
                )

                SDDivider()

                preferenceSwitchRow(
                    title: t("Keep Ctrl in terminals", zh: "终端保留 Ctrl"),
                    subtitle: t("Preserve Ctrl+C interrupt shortcuts inside terminal apps", zh: "在终端应用中保留 Ctrl+C 中断命令"),
                    isOn: Binding(
                        get: { model.inputState.terminalBypassEnabled },
                        set: { _ in delegate.toggleTerminalBypass() }
                    ),
                    disabled: !model.licenseState.entitlements.keymapEnabled
                )

                SDDivider()

                preferenceSwitchRow(
                    title: t("Keep the remote pointer visible", zh: "远程指针可见性保护"),
                    subtitle: t("Help restore the macOS pointer after typing ends", zh: "输入结束后帮助恢复远程鼠标指针"),
                    isOn: Binding(
                        get: { model.inputState.cursorGuardEnabled },
                        set: { _ in delegate.toggleCursorGuard() }
                    ),
                    disabled: !model.licenseState.entitlements.keymapEnabled
                )

                SDDivider()

                preferenceSwitchRow(
                    title: t("0ms local hardware cursor (Experimental)", zh: "0ms 原生本地硬件光标（实验）"),
                    subtitle: t(
                        "Off by default. When paired with a Windows companion that confirms readiness, hides the host pointer in stream and syncs macOS cursor bitmaps over /api/v1/cursor/ws. Brief dual cursor remains expected over the Dock.",
                        zh: "默认关闭。与已确认就绪的 Windows 控制伴侣配合时，隐藏视频流内宿主机光标并通过 /api/v1/cursor/ws 同步 Mac 光标样式（底部 Dock 区域仍可能出现短暂双光标）。"
                    ),
                    isOn: Binding(
                        get: { model.localCursorSyncEnabled },
                        set: { delegate.setLocalCursorSyncEnabled($0) }
                    ),
                    disabled: !model.licenseState.entitlements.keymapEnabled
                )

                SDDivider()

                preferenceSwitchRow(
                    title: t("Auto-restart Sunshine when idle state is unknown", zh: "无法确认空闲时仍自动同步重启 Sunshine"),
                    subtitle: t(
                        "Advanced: disabled by default. If turned on, restarting SunDeck during an active unverified remote session may interrupt your stream.",
                        zh: "高级选项（默认关闭）。开启后若无法确认当前无串流，重启 SunDeck 时可能会中断正在进行的远程画面。"
                    ),
                    isOn: Binding(
                        get: { model.allowAutoRestartWhenStreamUnknown },
                        set: { delegate.setAllowAutoRestartWhenStreamUnknown($0) }
                    )
                )

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("Language", zh: "界面语言"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(SDTheme.ink)
                        Text(t("Follow macOS or choose English / Chinese", zh: "跟随系统语言或手动指定英文 / 中文"))
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.inkSecondary)
                    }
                    Spacer()
                    SDToneSegmentedPicker(
                        selection: Binding(
                            get: { model.languagePreference },
                            set: { delegate.setLanguagePreference($0) }
                        ),
                        options: SunDeckLanguagePreference.allCases
                    ) { pref in
                        pref == .system ? t("System", zh: "跟随系统") : pref.displayLabel
                    }
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("Appearance", zh: "外观"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(SDTheme.ink)
                        Text(t("Follow macOS appearance or choose Light / Dark", zh: "跟随系统或固定浅色 / 深色外观"))
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.inkSecondary)
                    }
                    Spacer()
                    SDToneSegmentedPicker(
                        selection: Binding(
                            get: { model.appearancePreference },
                            set: { delegate.setAppearancePreference($0) }
                        ),
                        options: SunDeckAppearancePreference.allCases
                    ) { pref in
                        appearanceLabel(pref)
                    }
                }
                .padding(14)
            }

            RemoteShortcutHint(language: lang)
        }
    }

    private func preferenceSwitchRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(SDTheme.ink)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkSecondary)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(SDToneToggleStyle())
                .disabled(disabled)
        }
        .padding(14)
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
            HStack(spacing: 12) {
                Text(t(
                    "Manage companion permissions and Sunshine screen pairing separately.",
                    zh: "画面配对与伴侣访问可分别管理。"
                ))
                .font(.system(size: 13))
                .foregroundStyle(SDTheme.inkSecondary)
                Spacer()
                Button(t("Add device", zh: "添加设备")) {
                    pairingDevice = .windows
                    addingDevice = true
                }
                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(t("Authorized SunDeck Companions", zh: "已授权的 SunDeck 伴侣"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SDTheme.ink)
                    Spacer()
                    Button(t("Refresh", zh: "刷新")) {
                        delegate.refreshDiagnostics()
                        delegate.refreshSyncState()
                        refreshSunshineClientsIfNeeded(force: true)
                    }
                    .buttonStyle(SDToneButtonStyle(role: .ghost, compact: true))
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
                                icon: "laptopcomputer",
                                name: client.clientName,
                                id: client.id,
                                status: online ? t("Connected", zh: "已连接") : t("Offline", zh: "离线"),
                                action: t("Revoke Access", zh: "撤销授权"),
                                removal: .companion(client)
                            )
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Sunshine Screen Pairings", zh: "Sunshine 画面配对"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)

                if sunshineDevices.isEmpty {
                    noDevices(t("No Moonlight pairings found.", zh: "尚未找到 Moonlight 画面配对。"))
                } else {
                    SDSurfaceGroup {
                        ForEach(Array(sunshineDevices.enumerated()), id: \.offset) { index, device in
                            if index > 0 { SDDivider() }
                            pairedDeviceRow(
                                icon: "display",
                                name: device.name,
                                id: device.uuid,
                                status: "Moonlight",
                                action: t("Remove Pairing", zh: "移除配对"),
                                removal: device.uuid.map { .moonlight(name: device.name, id: $0) }
                            )
                        }
                    }
                }

                if let deviceActionFeedback {
                    Text(deviceActionFeedback)
                        .font(.system(size: 12.5))
                        .foregroundStyle(SDTheme.inkSecondary)
                }
            }

            SharedFolderSettingsView(model: model, delegate: delegate)

            SDSurfaceGroup {
                Toggle(isOn: Binding(
                    get: { model.syncState.clipboardSyncEnabled },
                    set: { enabled in
                        if enabled != model.syncState.clipboardSyncEnabled {
                            delegate.toggleClipboardSync()
                        }
                    }
                )) {
                    HStack(spacing: 12) {
                        SDIconBadge(systemImage: "clipboard")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t("Allow clipboard sync on this Mac", zh: "此 Mac 允许剪贴板同步"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(SDTheme.ink)
                            Text(model.syncState.remoteDataPaused
                                ? t("Remote data is paused. Clipboard sync is unavailable.", zh: "远程数据已暂停，剪贴板暂不传输。")
                                : t("Sync the clipboard with the active controller.", zh: "与当前控制端同步剪贴板内容。"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                        }
                        Spacer(minLength: 8)
                    }
                }
                .toggleStyle(SDToneToggleStyle())
                .disabled(!model.syncState.isListening)
                .padding(14)
            }

            SDSurfaceGroup {
                HStack(spacing: 12) {
                    SDIconBadge(systemImage: "lock")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("Lock Mac after a stream ends", zh: "画面结束时锁定 Mac"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(SDTheme.ink)
                        Text(t(
                            "Unavailable in this version. Lock this Mac manually if needed.",
                            zh: "当前版本暂不支持自动锁屏，需要时请手动锁定 Mac。"
                        ))
                        .font(.system(size: 12.5))
                        .foregroundStyle(SDTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(t(
                "In Moonlight: Ctrl+Alt+K switches keymap, Ctrl+Alt+P pauses.",
                zh: "直连时 Ctrl+Alt+K 切换键位，Ctrl+Alt+P 暂停。"
            ))
            .font(.system(size: 12))
            .foregroundStyle(SDTheme.inkMuted)
        }
        .sheet(isPresented: $addingDevice) {
            VStack(alignment: .leading, spacing: 14) {
                Text(t("Add device", zh: "添加设备"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                ConnectionDevicePicker(device: $pairingDevice, language: lang)
                if pairingDevice == .windows {
                    WindowsPairingCodeView(model: model, delegate: delegate)
                    DisclosureGroup(t("Moonlight showing a four-digit code?", zh: "Moonlight 显示了四位码？")) {
                        SunshinePinApprovalCard(model: model, delegate: delegate, compact: true, focusesPIN: true) {
                            refreshSunshineClientsIfNeeded(force: true)
                        }
                    }
                } else {
                    SunshinePinApprovalCard(model: model, delegate: delegate, compact: true, focusesPIN: true) {
                        refreshSunshineClientsIfNeeded(force: true)
                    }
                }
                HStack {
                    Spacer()
                    Button(t("Done", zh: "完成")) { addingDevice = false }
                        .buttonStyle(SDToneButtonStyle(role: .secondary))
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
            .background(SDTheme.canvas)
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
                .font(.system(size: 13))
                .foregroundStyle(SDTheme.inkSecondary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func pairedDeviceRow(
        icon: String,
        name: String,
        id: String?,
        status: String,
        action: String,
        removal: DeviceRemoval?
    ) -> some View {
        HStack(spacing: 12) {
            SDIconBadge(systemImage: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(SDTheme.ink)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkSecondary)
                if let id {
                    Text(id)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(SDTheme.inkMuted)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if let removal {
                Button(action) { pendingRemoval = removal }
                    .buttonStyle(SDToneButtonStyle(role: .destructive, compact: true))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func removalNotice(_ removal: DeviceRemoval) -> String {
        let impact: String
        switch removal {
        case .companion:
            impact = t(
                "Disconnects this companion and stops its file and clipboard access. Sunshine screen pairing stays available.",
                zh: "将断开此伴侣并停止其文件及剪贴板访问。Sunshine 画面配对仍可使用。"
            )
        case .moonlight:
            impact = t(
                "Removes Sunshine authorization for this Moonlight device. SunDeck companion authorization stays available.",
                zh: "将移除此 Moonlight 设备的 Sunshine 画面配对。SunDeck 伴侣授权仍可使用。"
            )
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
        if let resolver = delegate.endpointResolver {
            guard case .verified = resolver.resolveVerifiedEndpoint() else {
                if force { liveSunshineDevices = nil }
                return
            }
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
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                SDIconBadge(systemImage: "checkmark.seal.fill", solidBrand: model.licenseState.isPro, size: 36)

                Text(model.hostEntitlementLabel)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)

                if model.licenseState.isPro && model.licenseState.payload?.isPerpetual != false {
                    Text(t(
                        "Perpetual license stored on this Mac · works with multiple Windows, iPad, and Mac controllers.",
                        zh: "本机永久授权 · 可使用多台控制设备。"
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(SDTheme.inkSecondary)
                } else {
                    Text(t(
                        "License is stored on this Mac. The Windows controller companion is free.",
                        zh: "授权保存在这台 Mac，Windows 控制伴侣免费。"
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(SDTheme.inkSecondary)
                }

                if let expiresAt {
                    Text(model.licenseState.trialState.isExpired
                        ? t("Expired on \(expiresAt.formatted())", zh: "已于 \(expiresAt.formatted()) 到期")
                        : t("Valid until \(expiresAt.formatted())", zh: "有效期至 \(expiresAt.formatted())"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(SDTheme.inkMuted)
                }

                if model.licenseState.trialState.isExpired {
                    Text(t(
                        "Pairings remain available. Activate this Mac here or from a paired Windows controller. Moonlight’s native video route stays available.",
                        zh: "配对仍可使用。可在此处或通过已配对的 Windows 控制伴侣激活这台 Mac。Sunshine 原有画面连接仍可使用。"
                    ))
                    .font(.system(size: 12.5))
                    .foregroundStyle(SDTheme.inkSecondary)
                }

                if !model.licenseState.isPro {
                    HStack(spacing: 12) {
                        Link(t("Get Host Pro", zh: "购买 Host Pro"), destination: URL(string: "https://sundeck.app")!)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SDTheme.ink)
                            .underline()
                    }
                    DisclosureGroup(t("I have an activation code", zh: "我已有激活码"), isExpanded: $showActivation) {
                        VStack(alignment: .leading, spacing: 8) {
                            SecureField(t("Paste activation code", zh: "粘贴激活码"), text: $licenseInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 13, design: .monospaced))
                                .padding(.top, 6)
                                .onSubmit(activate)
                            Button(t("Activate this Mac", zh: "激活这台 Mac"), action: activate)
                                .buttonStyle(SDToneButtonStyle(role: .primary))
                                .disabled(licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SDTheme.ink)
                }

                if let feedback {
                    Text(feedback)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SDTheme.ink)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                    .stroke(SDTheme.borderSubtle, lineWidth: 1)
            )
            .shadow(color: SDTheme.shadowCard, radius: 6, y: 2)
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
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("SunDeck \(SunDeckVersion.current)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(SDTheme.inkMuted)
                Spacer()
                Button(t("Resume setup…", zh: "继续配置向导…")) {
                    delegate.openOnboardingWindow()
                }
                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
            }

            VStack(alignment: .leading, spacing: 0) {
                DisclosureGroup(t("Network Service & Certificate Fingerprint", zh: "网络服务与证书指纹"), isExpanded: $showNetworkDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(t("Sync Port", zh: "同步端口"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text("\(model.syncState.listenPort)")
                                .font(.system(size: 12.5, design: .monospaced))
                            Button(t("Switch to \(SyncProtocolConstants.fallbackPort)", zh: "切换备用 \(SyncProtocolConstants.fallbackPort)")) {
                                let target: UInt16 = model.syncState.listenPort == SyncProtocolConstants.defaultPort
                                    ? SyncProtocolConstants.fallbackPort
                                    : SyncProtocolConstants.defaultPort
                                delegate.changeSyncPort(target)
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(t("TLS Certificate Fingerprint (SHA-256)", zh: "TLS 证书指纹 (SHA-256)"))
                                .font(.system(size: 12))
                                .foregroundStyle(SDTheme.inkSecondary)
                            HStack {
                                Text(model.syncState.certSHA256)
                                    .font(.system(size: 12, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(t("Copy", zh: "复制")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(model.syncState.certSHA256, forType: .string)
                                    actionFeedback = t("Certificate fingerprint copied.", zh: "已复制证书指纹。")
                                }
                                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            }
                        }

                        if !model.syncState.candidateAddresses.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t("Available Local Addresses", zh: "本机可用地址"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(SDTheme.inkSecondary)
                                ForEach(model.syncState.candidateAddresses) { addr in
                                    Text("\(addr.interfaceName) · \(addr.address) (\(addr.kind.displayLabel))")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(SDTheme.inkMuted)
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.vertical, 10)

                SDDivider()

                DisclosureGroup(t("Sunshine Diagnostics & Version", zh: "Sunshine 运行诊断与版本"), isExpanded: $showSunshineDiagnostics) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(t("Installed Version", zh: "当前版本"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text(model.diagnostics.sunshine.detectedVersion ?? (model.diagnostics.sunshine.installed
                                ? t("Detected (version unknown)", zh: "已安装（版本未知）")
                                : t("Not installed", zh: "未安装")))
                                .font(.system(size: 12, design: .monospaced))
                        }

                        HStack {
                            Text("ping_timeout")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text(model.diagnostics.configAudit.currentPingTimeout.map { "\($0) ms" }
                                ?? t("Not set (preset: \(SunshineConfigManager.recommendedPingTimeoutMs) ms)", zh: "未设置（预设 \(SunshineConfigManager.recommendedPingTimeoutMs) ms）"))
                                .font(.system(size: 12, design: .monospaced))
                        }

                        if let outputName = model.diagnostics.configAudit.outputName, !outputName.isEmpty {
                            Text(t(
                                "Warning: fixed output_name=\"\(outputName)\" in sunshine.conf may prevent capturing the virtual display.",
                                zh: "提示：sunshine.conf 固定了 output_name=\"\(outputName)\"，可能会影响虚拟屏捕获。"
                            ))
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.warningInk)
                        }

                        SDDivider()

                        HStack {
                            Text(t("Virtual Display", zh: "虚拟屏实例"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text(displayInstanceSummary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .multilineTextAlignment(.trailing)
                        }

                        HStack {
                            Text(t("Active Sunshine", zh: "活跃 Sunshine"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text(sunshineInstanceSummary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .multilineTextAlignment(.trailing)
                        }

                        HStack {
                            Text(t("Startup Alignment", zh: "启动时序对齐"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(SDTheme.inkSecondary)
                            Spacer()
                            Text(alignmentSummary)
                                .font(.system(size: 12, weight: .medium))
                            Button(t("Re-check", zh: "重新检查")) {
                                delegate.recheckSunshineSync()
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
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
                                .font(.system(size: 12))
                                .foregroundStyle(SDTheme.successInk)
                            case .updateRecommended(_, let message, let releaseURL),
                                 .checkRecommended(let message, let releaseURL):
                                Text(message)
                                    .font(.system(size: 12))
                                    .foregroundStyle(SDTheme.inkSecondary)
                                Button(t("Open Official Sunshine Releases", zh: "打开官方 Sunshine 发布页")) {
                                    NSWorkspace.shared.open(releaseURL)
                                }
                                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            }
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.vertical, 10)

                SDDivider()

                DisclosureGroup(t("Maintenance, Config Rollback & Logs", zh: "维护、配置回滚与日志"), isExpanded: $showMaintenance) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Button(t("Restart setup…", zh: "重开向导…")) {
                                delegate.openOnboardingWindow(initialStep: .intent)
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))

                            Button(t("Restore Sunshine config…", zh: "恢复配置…")) {
                                confirmRestore = true
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            .disabled(!model.diagnostics.configAudit.backupExists)
                        }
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

                        HStack(spacing: 8) {
                            if model.displayState.activeDisplayId == nil && model.licenseState.entitlements.virtualDisplayEnabled {
                                Button(t("Retry virtual display", zh: "重试创建虚拟屏")) {
                                    delegate.retryCreateStandbyDisplay()
                                    actionFeedback = t("Requested standby virtual display creation.", zh: "已请求重新创建待命虚拟屏。")
                                }
                                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            } else {
                                Button(t("Reset virtual display…", zh: "重置虚拟屏…")) { confirmReset = true }
                                    .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                                    .disabled(!model.licenseState.entitlements.virtualDisplayEnabled)
                                    .alert(t("Reset the virtual display and sync Sunshine?", zh: "重置虚拟屏并同步重启 Sunshine？"), isPresented: $confirmReset) {
                                        Button(t("Cancel", zh: "取消"), role: .cancel) {}
                                        Button(t("Reset & Restart", zh: "重置并重启"), role: .destructive) {
                                            delegate.resetVirtualDisplayAndSyncSunshine()
                                            actionFeedback = t("Display reset and Sunshine sync requested. Check the picture on your client.", zh: "已请求重建虚拟屏并同步重启 Sunshine，请在客户端核对画面。")
                                        }
                                    } message: {
                                        Text(t(
                                            "The current picture will be interrupted while the virtual display is recreated and Sunshine restarts. Make sure you can reach this Mac locally.",
                                            zh: "重建虚拟屏并重启 Sunshine 会中断当前画面。请确认可以在本机操作这台 Mac 后再继续。"
                                        ))
                                    }
                            }

                            Button(t("Restart keymap", zh: "重启键盘引擎")) {
                                delegate.retryInputInterceptor()
                                actionFeedback = t("Keymap engine restart requested.", zh: "已请求重启键盘引擎。")
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))

                            Button(t("Redacted logs…", zh: "脱敏日志…")) {
                                delegate.openHostHelp(.logs)
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.vertical, 10)
            }

            if let actionFeedback {
                Text(actionFeedback)
                    .font(.system(size: 12.5))
                    .foregroundStyle(SDTheme.inkSecondary)
            }
        }
    }

    private var displayInstanceSummary: String {
        let state = model.displayState
        guard let id = state.activeDisplayId else {
            return t("Inactive", zh: "未激活")
        }
        let timeStr = state.displayCreatedAt.map { $0.formatted(date: .omitted, time: .standard) } ?? "-"
        return "#\(id) · gen \(state.displayGeneration) · \(timeStr)"
    }

    private var sunshineInstanceSummary: String {
        switch model.sunshineSyncState.sunshineInstance {
        case .notRunning:
            return t("Not running", zh: "未运行")
        case .singleActive(let proc):
            let timeStr = proc.startTime.formatted(date: .omitted, time: .standard)
            return "PID \(proc.pid) · \(proc.installKind.rawValue) · \(timeStr)"
        case .ambiguous(let count, let pids):
            let list = pids.map(String.init).joined(separator: ",")
            return t("Ambiguous (\(count)): \(list)", zh: "多实例冲突(\(count)): \(list)")
        case .unknown(let code):
            return t("Unknown (\(code))", zh: "未知(\(code))")
        }
    }

    private var alignmentSummary: String {
        let sync = model.sunshineSyncState
        if sync.isDisabledForTesting {
            return t("Disabled (test)", zh: "测试模式已禁用")
        }
        switch sync.operationState {
        case .restarting:
            return t("Restarting…", zh: "同步重启中…")
        case .restartUnverified(_, let code):
            return t("Unverified (\(code))", zh: "待确认(\(code))")
        case .restartFailed(_, let code, _):
            return t("Failed (\(code))", zh: "失败(\(code))")
        case .idle:
            break
        }
        switch sync.alignment {
        case .aligned:
            return t("Aligned", zh: "已对齐")
        case .sunshineOlderThanDisplay:
            return t("Restart needed", zh: "需重启 Sunshine")
        case .sunshineNotRunning:
            return t("Sunshine stopped", zh: "Sunshine 未运行")
        case .notApplicable:
            return t("N/A", zh: "不适用")
        case .unknown:
            return t("Unknown", zh: "未知")
        }
    }
}
